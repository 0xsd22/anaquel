# Browser + private SQLite data; the only fiscal provider is an in-process test double.
require_relative "facturacion_navegador"
require_relative "../fiscal/cola"

class RefundCreditBrowser < InvoiceDeskBrowser
  ORIGINAL_UUID="BBBB0000-0000-4000-A000-000000000101"
  CREDIT_UUID="EEEE0000-0000-4000-A000-000000000102"

  class TestPac
    attr_reader :bytes,:sent
    def stamp(original)
      raise "El ensayo admite sólo un egreso" if @sent
      @sent=original
      @bytes=RefundCreditBrowser.stamped(original,CREDIT_UUID)
      [CREDIT_UUID,@bytes,"timbrado"]
    end
  end

  def self.stamped(original,uuid)
    seal=Nokogiri::XML(original).root["Sello"]
    mark=%(<cfdi:Complemento><t:TimbreFiscalDigital xmlns:t="#{Fiscal::Worker::TFD}" Version="1.1" UUID="#{uuid}" SelloCFD="#{seal}"/></cfdi:Complemento>)
    original.sub("</cfdi:Comprobante>",mark+"</cfdi:Comprobante>")
  end

  def transactions(db)
    counts=%w[sales payments refunds refund_payments movements].map do |table|
      db.one("SELECT COUNT(*) AS n FROM "+table).fetch("n").to_i
    end
    counts+[db.one("SELECT quantity FROM stock WHERE location='Sala de ensayo'").fetch("quantity")]
  end

  def upload(path)
    node=@web.command("DOM.getDocument",{}).fetch("root").fetch("nodeId")
    file_input=@web.command("DOM.querySelector",{nodeId:node,selector:"#credit-refund-file"}).fetch("nodeId")
    @web.command("DOM.setFileInputFiles",{nodeId:file_input,files:[path]})
    @web.click("#credit-refund-prepare")
  end

  def seed(db)
    manager=Store.new(db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
    create=->(action,body){manager.write(action,SecureRandom.uuid,body)}
    book=create.call("catalogo/alta",{"code"=>"NC-ENS","title"=>"Libro de ensayo","price"=>12000}).fetch("id")
    create.call("inventario/documentos",{"kind"=>"recepcion","reference"=>"NC-01","reason"=>"Ensayo","lines"=>[{"book"=>book,"quantity"=>3}]})
    shift=create.call("turnos/abrir",{"opening"=>0}).fetch("turno").fetch("id")
    sale_body={"shift"=>shift,"items"=>[{"book"=>book,"quantity"=>1,"price"=>12000}],"payments"=>{"efectivo"=>12000}}
    sale,other_sale=2.times.map{create.call("ventas",sale_body).fetch("id")}
    folio=create.call("facturacion/solicitudes",{"venta"=>sale,"receptor"=>RECEIVER}).fetch("folio")
    original=xml(sale);sha=Digest::SHA256.hexdigest(original)
    Fiscal::Queue.setup_schema(db)
    db.rows("INSERT INTO fiscal_test_invoices(sale,xml_sha,original_b64,state,uuid,stamped_b64) VALUES(?,?,?,'timbrado',?,?)",
            sale,sha,Base64.strict_encode64(original),ORIGINAL_UUID,Base64.strict_encode64(self.class.stamped(original,ORIGINAL_UUID)))
    db.rows("INSERT INTO invoice_request_documents(request_id,xml_sha) VALUES(?,?)",folio,sha)
    refund,other_refund=[sale,other_sale].map do |s|
      create.call("devoluciones",{"sale"=>s,"shift"=>shift,"book"=>book,"quantity"=>1,"payments"=>{"efectivo"=>12000},"reason"=>"Ensayo"}).fetch("id")
    end
    [sale,folio,refund,other_refund,original]
  end

  def signed_credit(refund)
    credit=xml(refund).sub('TipoDeComprobante="I"','TipoDeComprobante="E"').sub('UsoCFDI="G01"','UsoCFDI="G02"')
    credit.sub("<cfdi:Emisor",%(<cfdi:CfdiRelacionados TipoRelacion="01"><cfdi:CfdiRelacionado UUID="#{ORIGINAL_UUID}"/></cfdi:CfdiRelacionados><cfdi:Emisor))
  end

  def exercise
    db=Database.new(@dbfile)
    sale,folio,refund,other_refund,original=seed(db)
    before=transactions(db)
    @web.viewport(1280,800);@web.go(@origin+"/app/facturacion");@web.type("#key",@accounting+ENTER)
    @web.until_js("enlace para devoluciones de caja","return !!document.querySelector('#credit-refunds-open')")
    @web.click("#credit-refunds-open")
    @web.until_js("sólo se ofrece la devolución con factura timbrada",<<~'JS',refund,other_refund)
      const list=document.getElementById('credit-refund-list');return list?.querySelectorAll('tbody tr').length===1 &&
        list.querySelector('tbody a').textContent===arguments[0] && !list.textContent.includes(arguments[1]);
    JS
    @web.click("#credit-refund-list [data-sort=total]")
    @web.until_js("orden por importe","return !!document.querySelector('#credit-refund-list [aria-sort=ascending] [data-sort=total]')")
    @web.type("#credit-refund-search",sale[0,10]+ENTER)
    @web.until_js("resultados filtrados por el ticket","return new URL(location.href).searchParams.get('q')===arguments[0] && !!document.querySelector('#credit-refund-list tbody a')",sale[0,10])
    @web.viewport(390,844);@web.click("#credit-refund-list tbody a")
    @web.until_js("nota sin timbre vinculada a devolución y factura",<<~'JS',refund,folio,ORIGINAL_UUID)
      const d=document.getElementById('credit-refund-detail'), link=document.getElementById('credit-refund-invoice');
      return d?.textContent.includes(arguments[0]) && d.textContent.includes(arguments[2]) && d.textContent.includes('$120.00') &&
        d.textContent.includes('Libro de ensayo') && d.textContent.includes('Por preparar') && link?.search===('?solicitud='+arguments[1]) &&
        !!document.getElementById('credit-refund-file') && !document.getElementById('credit-refund-download') &&
        document.documentElement.scrollWidth<=innerWidth;
    JS
    wrong=File.join(@tmp,"ingreso.xml");File.binwrite(wrong,original)
    upload(wrong)
    @web.until_js("un ingreso no se prepara como nota","const f=document.getElementById('credit-refund-file');return f && !f.disabled && !!document.querySelector('#credit-refund-status').textContent")
    credit=signed_credit(refund)
    attachment=File.join(@tmp,"egreso.xml");File.binwrite(attachment,credit)
    @web.js(<<~'JS')
      const originalFetch=window.fetch;window.creditWrites=0;
      window.fetch=async function(input,options){
        const response=await originalFetch.apply(this,arguments);
        if(new URL(input,location.href).pathname.endsWith('/notas-credito/preparar') && options?.method==='POST' && response.ok && ++window.creditWrites===1)
          throw new TypeError('Pérdida simulada de respuesta');
        return response;
      };
    JS
    upload(attachment)
    @web.until_js("preparación recuperada tras perder la respuesta",<<~'JS')
      return window.creditWrites===1 && document.querySelector('#credit-refund-state')?.textContent==='Preparado para timbrar' &&
        !document.querySelector('#credit-refund-file') && !document.querySelector('#credit-refund-download');
    JS
    pac=TestPac.new
    queue=Fiscal::CreditQueue.new(db,Fiscal::CreditWorker.new(db,pac,ISSUER,RECEIVER["rfc"]))
    queue.process_one
    assert(pac.sent==credit.b,"un único XML entregado al proveedor ficticio")
    @web.click("#credit-refund-refresh")
    @web.until_js("nota timbrada disponible", "return document.querySelector('#credit-refund-state')?.textContent==='Timbrado' && !!document.querySelector('#credit-refund-download') && !document.querySelector('#credit-refund-prepare')")
    @web.js(<<~'JS')
      const request=window.fetch;window.fetch=function(input,opts){const u=new URL(input,location.href);
        if(u.pathname.endsWith('/xml'))window.creditRead={path:u.pathname,query:u.search,bearer:!!new Headers(opts.headers).get('Authorization')};
        return request.apply(this,arguments)};
      const create=URL.createObjectURL;let blob;URL.createObjectURL=file=>{blob=file;return create.call(URL,file)};
      HTMLAnchorElement.prototype.click=function(){const name=this.download;blob.text().then(text=>window.creditDownload={name,text})};
    JS
    @web.click("#credit-refund-download");@web.until_js("descarga privada exacta","return !!window.creditDownload")
    xml_download=@web.js("return window.creditDownload")
    assert(xml_download["name"]=="nota-credito-"+CREDIT_UUID+".xml" && xml_download["text"].b==pac.bytes.b,"descarga de los bytes timbrados de egreso")
    assert(@web.js("const r=window.creditRead;return r.bearer && !r.query && r.path==='/api/v1/facturacion/notas-credito/'+arguments[0]+'/xml'",refund),"la descarga usa autorización del operador")
    assert(@web.js("return [sessionStorage,localStorage].every(s=>Object.values(s).every(v=>!v.includes('xml_base64')&&!v.includes(arguments[0])&&!v.includes(arguments[1])))",RECEIVER["rfc"],Base64.strict_encode64(credit)),"XML y datos fiscales fuera del almacenamiento web")
    assert(transactions(db)==before,"el trámite conserva venta, devolución, pagos y existencias")
    @web.click("#account");@web.click("#signout")
    @web.until_js("salida elimina el comprobante", "return !document.querySelector('#signin').hidden && !document.querySelector('#credit-refund-detail')")
    puts "Devolución facturada verificada a 390 y 1280 px: selección, consulta, ingreso rechazado, egreso recuperado, timbre simulado y descarga exacta sin duplicar movimientos."
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-nota-credito-"){|tmp|RefundCreditBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
