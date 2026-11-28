# Normal register-to-accounting workflow in an isolated SQLite store. PAC is an in-process double.
require_relative "../bin/ensayo_navegador"
require_relative "../store"
require_relative "../fiscal/worker"
require "openssl"

class InvoiceDeskBrowser < BrowserRehearsal
  RECEIVER={"rfc"=>"URE180429TM6","nombre"=>"RECEPTOR FICTICIO DE ENSAYO","cp"=>"86991","regimen"=>"601","uso"=>"G01"}.freeze
  ISSUER="EKU9003173C9"
  def initialize(tmp,output)
    super
    @accounting=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@accounting)]={operator:"Contabilidad ficticia",role:"contabilidad",location:"Sala de ensayo"}
  end
  def start(env,log,*argv)
    super(env.merge("ANAQUEL_FACTURA_ENSAYO"=>"1","SF_TEST_ISSUER"=>ISSUER,"SF_TEST_RECIPIENT"=>RECEIVER["rfc"]),log,*argv)
  end
  def check_private
    assert(@web.js(<<~'JS',RECEIVER.values_at("rfc","nombre")),"sin identificación fiscal en los almacenes del navegador")
      const values=[localStorage,sessionStorage].flatMap(area=>Object.values(area));
      return arguments[0].every(term=>values.every(v=>!v.includes(term)));
    JS
  end
  # Self-signed local fixture, never sent to a third party. The browser exercises
  # the upload, persisted bytes and the worker's binding between original and stamp.
  def xml(id,form:"01")
    key=OpenSSL::PKey::RSA.new(2048)
    cert=OpenSSL::X509::Certificate.new
    serial="30001000000500003416"
    cert.version=2;cert.serial=serial.unpack1("H*").to_i(16)
    cert.issuer=cert.subject=OpenSSL::X509::Name.parse("/CN="+ISSUER)
    cert.public_key=key.public_key;cert.not_before=Time.now-60;cert.not_after=Time.now+3600
    cert.sign(key,OpenSSL::Digest::SHA256.new)
    @seal=Base64.strict_encode64(key.sign(OpenSSL::Digest::SHA256.new,id))
    <<~XML
      <cfdi:Comprobante xmlns:cfdi="http://www.sat.gob.mx/cfd/4" Version="4.0" Serie="ENSAYO" Folio="#{id}" Moneda="MXN" TipoDeComprobante="I" MetodoPago="PUE" FormaPago="#{form}" SubTotal="120.00" Total="120.00" Certificado="#{Base64.strict_encode64(cert.to_der)}" NoCertificado="30001000000500003416" Sello="#{@seal}">
        <cfdi:Emisor Rfc="#{ISSUER}"/><cfdi:Receptor Rfc="#{RECEIVER["rfc"]}" Nombre="#{RECEIVER["nombre"]}" DomicilioFiscalReceptor="#{RECEIVER["cp"]}" RegimenFiscalReceptor="#{RECEIVER["regimen"]}" UsoCFDI="#{RECEIVER["uso"]}"/>
        <cfdi:Conceptos><cfdi:Concepto ClaveProdServ="55101500" Cantidad="1" ClaveUnidad="H87" Descripcion="Libro de prueba" ValorUnitario="120.00" Importe="120.00"/></cfdi:Conceptos>
      </cfdi:Comprobante>
    XML
  end
  class LocalPac
    UUID="EEE00000-0000-4000-A000-000000000001"
    attr_reader :sends,:reads
    def initialize(seal)
      @sends=@reads=0;@seal=seal
    end
    def stamp(xml)
      @sends+=1;@original=xml;raise Net::ReadTimeout
    end
    def recover(xml)
      raise "El original cambió" unless xml==@original
      @reads+=1
      mark='<cfdi:Complemento><t:TimbreFiscalDigital xmlns:t="http://www.sat.gob.mx/TimbreFiscalDigital" UUID="'+UUID+'" SelloCFD="'+@seal+'"/></cfdi:Complemento>'
      [UUID,xml.sub("</cfdi:Comprobante>",mark+"</cfdi:Comprobante>"),"timbrado"]
    end
  end
  def check_manual_voucher(db,shift,book)
    cashier=Store.new(db,{"operator"=>"Caja ficticia","role"=>"caja","location"=>"Sala de ensayo"})
    ticket=cashier.write("ventas",SecureRandom.uuid,{"shift"=>shift,"items"=>[{"book"=>book,"price"=>12000,"quantity"=>1}],"payments"=>{"tarjeta"=>12000}})
    folio=cashier.write("facturacion/solicitudes",SecureRandom.uuid,{"venta"=>ticket.fetch("id"),"receptor"=>RECEIVER}).fetch("folio")
    @web.go(@origin+"/app/facturacion?solicitud="+folio)
    @web.until_js("folio de voucher por capturar","const ref=document.querySelector('#invoice-card-ref');return ref && !ref.readOnly && ref.value===''")
    @web.js("document.querySelector('#invoice-card-type').value='credito'")
    @web.type("#invoice-card-ref","0000000000000000");@web.click(".invoice-voucher-form [type=submit]")
    @web.until_js("validación del folio de terminal","return document.querySelector('.invoice-voucher-form [role=status]')?.textContent.includes('Omita números de tarjeta')")
    assert(db.one("SELECT COUNT(*) AS n FROM invoice_request_card_evidence WHERE request_id=?",folio)["n"]==0,"una referencia inválida queda fuera del expediente")
    @web.type("#invoice-card-ref","0015-PRUEBA");@web.click(".invoice-voucher-form [type=submit]")
    @web.until_js("comprobación manual de crédito en escritorio","const v=document.querySelector('.invoice-voucher');return !v?.querySelector('form') && v?.textContent.includes('120.00') && v.textContent.includes('Tarjeta de crédito') && v.textContent.includes('0015-PRUEBA')")
    assert(db.one("SELECT COUNT(*) AS n FROM sale_terminal_refs WHERE sale=?",ticket.fetch("id"))["n"]==0,"la comprobación conserva el ticket sin referencia original")
  end
  def exercise
    db=Database.new(@dbfile)
    manager=Store.new(db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
    book=manager.write("catalogo/alta",SecureRandom.uuid,{"code"=>"SOL-01","title"=>"Libro de prueba","price"=>12000}).fetch("id")
    manager.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reason"=>"Ensayo","reference"=>"ENS-01","lines"=>[{"book"=>book,"quantity"=>2}]})
    @web.go(@origin+"/app/caja");@web.until_js("entrada de caja","return !document.querySelector('#token').disabled && !document.querySelector('#login').hidden")
    @web.type("#token",@cash+ENTER);@web.until_js("abrir turno","return !document.querySelector('#workspace').hidden")
    @web.type("#cash","0"+ENTER);@web.until_js("turno de caja vigente","return !document.querySelector('#checkout').hidden")
    @web.type("#q","SOL-01"+ENTER)
    @web.until_js("partida de ensayo","return document.querySelector('#itemCount').textContent==='1 ejemplar'")
    @web.click("#modeSplit");@web.type("#card","70");@web.type("#tendered","50")
    @web.type("#saleSlipReference","0007-ENS")
    @web.type("#charge",ENTER,clear:false)
    @web.until_js("solicitar desde un ticket confirmado","return !!document.querySelector('#invoice-request')")
    sale=db.one("SELECT id FROM sales").fetch("id")
    assert(@web.js("return !document.querySelector('#nav-main a[href=\"/app/facturacion\"]')"),"la caja no tiene acceso a la bandeja")
    @web.viewport(390,844);@web.click("#invoice-request")
    @web.type("#invoice-rfc","XX")
    assert(@web.js("return !document.querySelector('#invoice-rfc').validity.valid"),"RFC incompleto detectado antes de enviar")
    RECEIVER.merge("cp"=>"86990").each{|key,value|@web.type("#invoice-"+key,value)}
    check_private
    @web.js(<<~'JS')
      const real=window.fetch;window.invoiceSends=0;
      window.fetch=async function(input,init){
        const r=await real.apply(this,arguments);
        if(String(input).endsWith('/facturacion/solicitudes') && init?.method==='POST' && ++window.invoiceSends===1 && r.ok)
          throw new TypeError('Respuesta de ensayo interrumpida');
        return r;
      };
    JS
    @web.click("#invoice-form-dialog [type=submit]")
    @web.until_js("solicitud recuperada después de perder la confirmación","return document.querySelector('#invoice-ticket-status')?.textContent.startsWith('Solicitud ') && !document.querySelector('#invoice-form-dialog')")
    assert(@web.js("return window.invoiceSends===1 && document.documentElement.scrollWidth<=innerWidth"),"un único envío en pantalla móvil")
    label=@web.js("return document.querySelector('#invoice-ticket-status').textContent")
    folio=label.split(" ").fetch(1)
    check_private
    @web.emulate("Emulation.setEmulatedMedia",{media:"print"})
    assert(@web.js("return !document.querySelector('#invoiceTicket').getClientRects().length && getComputedStyle(document.querySelector('#paper')).display!=='none'"),"el ticket impreso excluye datos de facturación")
    @web.emulate("Emulation.setEmulatedMedia",{media:"screen"})
    @web.go(@origin+"/app/caja")
    @web.until_js("folio conservado al volver al ticket","return document.querySelector('#invoice-ticket-status')?.textContent===arguments[0]",label)
    @web.click("#registerTools summary");@web.click("#findTicket summary");@web.type("#folio",sale+ENTER)
    @web.until_js("consulta del folio por ticket recuperado","return document.querySelector('#invoice-ticket-status')?.textContent===arguments[0]",label)
    @web.click("#logout");@web.until_js("acceso de contabilidad","return !!document.querySelector('#signin') && !document.querySelector('#signin').hidden")
    @web.viewport(1280,900);@web.type("#key",@accounting+ENTER)
    nav="#nav-main a[href='/app/facturacion']"
    @web.until_js("bandeja del puesto contable","return !!document.querySelector(arguments[0])?.getClientRects().length",nav);@web.click(nav)
    @web.until_js("solicitud en bandeja","return document.querySelector('.invoice-list tbody a')?.textContent===arguments[0]",folio)
    assert(@web.js("return !document.querySelector('.invoice-list').textContent.includes(arguments[0])",RECEIVER["rfc"]),"lista sin datos de receptor")
    @web.js("let e=document.querySelector('#invoice-state');e.value='pendientes';e.dispatchEvent(new Event('change'))")
    @web.until_js("filtro contable","return location.search.includes('pendientes') && !!document.querySelector('.invoice-list tbody a')")
    @web.type("#invoice-search",folio+ENTER);@web.until_js("consulta por folio","return location.search.includes('q=') && !!document.querySelector('.invoice-list tbody a')")
    @web.click(".invoice-list [data-sort=total]")
    @web.until_js("orden por importe","return location.search.includes('ordenar=total') && document.querySelector('th[aria-sort=ascending] [data-sort=total]') && document.querySelector('.invoice-list tbody a')")
    @web.click(".invoice-list tbody a")
    @web.until_js("receptor consultable en detalle","return document.querySelector('.invoice-detail')?.textContent.includes(arguments[0]) && !!document.querySelector('#invoice-xml')",RECEIVER["rfc"])
    assert(@web.js("return document.querySelector('.invoice-voucher .invoice-facts dd')?.textContent.includes('70.00') && document.querySelector('#invoice-card-ref')?.value==='0007-ENS' && document.querySelector('#invoice-card-ref').readOnly && document.querySelector('#invoice-card-type').value===''"),"contabilidad ve el folio de caja sin suponer el tipo de tarjeta")
    @web.viewport(390,844);assert(@web.js("return document.documentElement.scrollWidth<=innerWidth"),"detalle fiscal móvil")
    @web.click("#invoice-correct")
    assert(@web.js("return document.querySelector('#invoice-cp').value==='86990'"),"receptor actual antes de corregir")
    @web.type("#invoice-cp",RECEIVER["cp"]);@web.click("#invoice-form-dialog [type=submit]")
    @web.until_js("misma solicitud con domicilio corregido","return !document.querySelector('#invoice-form-dialog') && document.querySelector('.invoice-detail')?.textContent.includes(arguments[0]) && document.querySelector('.invoice-detail h2')?.textContent.includes(arguments[1])",RECEIVER['cp'],folio)
    @web.js("document.querySelector('#invoice-card-type').value='debito'")
    @web.js(<<~'JS')
      const real=window.fetch;
      window.fetch=async function(input,init){
        const r=await real.apply(this,arguments);
        if(String(input).endsWith('/facturacion/solicitudes/comprobar-tarjeta') && init?.method==='POST' && r.ok)
          throw new TypeError('Confirmación del voucher interrumpida');
        return r;
      };
    JS
    @web.click(".invoice-voucher-form [type=submit]")
    @web.until_js("comprobación recuperada después de perder la respuesta","const v=document.querySelector('.invoice-voucher');return !document.querySelector('#invoice-card-type') && v?.textContent.includes('Tarjeta de débito') && v.textContent.includes('0007-ENS') && v.textContent.includes('Contabilidad ficticia')")
    assert(db.one("SELECT COUNT(*) AS n FROM sale_card_types WHERE sale=?",sale)["n"]==0,"el ticket conserva el tipo de tarjeta de origen")
    assert(db.one("SELECT COUNT(*) AS n FROM invoice_request_card_evidence WHERE request_id=?",folio)["n"]==1,"un voucher por solicitud")
    if @web.js("const option=document.querySelector('.invoice-upload-option');return !!option && !option.open")
      @web.click(".invoice-upload-option summary")
    end
    correct=xml(sale,form:"28")
    outdated=correct.sub('FormaPago="28"','FormaPago="01"')
    attach=lambda do |name,contents|
      path=File.join(@tmp,name)
      File.write(path,contents)
      dom=@web.command("DOM.getDocument",{}).fetch("root").fetch("nodeId")
      node=@web.command("DOM.querySelector",{nodeId:dom,selector:"#invoice-xml"}).fetch("nodeId")
      @web.command("DOM.setFileInputFiles",{nodeId:node,files:[path]})
      @web.click(".invoice-prepare [type=submit]")
    end
    attach.call("forma-incorrecta.xml",outdated)
    @web.until_js("forma de pago distinta detectada","return document.querySelector('#invoice-detail-status').textContent.includes('pago principal')")
    assert(db.one("SELECT COUNT(*) AS n FROM fiscal_test_invoices")["n"]==0,"la forma incorrecta queda fuera de la cola")
    # A previously prepared original can now be reviewed in the same request.
    sha=Digest::SHA256.hexdigest(outdated)
    db.transaction do
      db.rows("INSERT INTO fiscal_test_invoices(sale,xml_sha,original_b64,state) VALUES(?,?,?,'preparado')",sale,sha,Base64.strict_encode64(outdated))
      db.rows("INSERT INTO invoice_request_documents(request_id,xml_sha) VALUES(?,?)",folio,sha)
    end
    review_worker=Fiscal::Worker.new(db,nil,ISSUER,RECEIVER["rfc"])
    assert(review_worker.stamp(sale).fetch("state")=="revisar_pago","el original previo requiere revisión")
    @web.click("#invoice-refresh")
    @web.until_js("contabilidad puede corregir la forma","return document.querySelector('.invoice-detail')?.textContent.includes('Revisar forma de pago') && !!document.querySelector('#invoice-xml')")
    attach.call("cfdi-de-ensayo.xml",correct)
    @web.until_js("preparación de ensayo aceptada","return document.querySelector('.invoice-detail')?.textContent.includes('Preparado para timbrar') && !document.querySelector('#invoice-download')")
    pac=LocalPac.new(@seal)
    worker=Fiscal::Worker.new(db,pac,ISSUER,RECEIVER["rfc"])
    begin
      worker.stamp(sale)
    rescue Net::ReadTimeout
      worker.stamp(sale,recover_only:true)
    end
    assert(pac.sends==1 && pac.reads==1,"un envío fiscal y recuperación por consulta")
    @web.go(@web.js("return location.href"));@web.until_js("archivo timbrado disponible","return !!document.querySelector('#invoice-download')")
    @web.js(<<~'JS')
      const create=URL.createObjectURL,click=HTMLAnchorElement.prototype.click;let blob;
      URL.createObjectURL=function(value){blob=value;return create.call(URL,value)};
      HTMLAnchorElement.prototype.click=function(){const name=this.download;blob.text().then(text=>window.invoiceResult={name,text});
        HTMLAnchorElement.prototype.click=click;URL.createObjectURL=create;};
    JS
    @web.click("#invoice-download");@web.until_js("descarga por folio","return !!window.invoiceResult")
    result=@web.js("return window.invoiceResult")
    original=worker.record(sale)
    assert(result.fetch("name")=="cfdi-"+LocalPac::UUID+".xml" && result.fetch("text")==Base64.strict_decode64(original.fetch("stamped_b64")).force_encoding("UTF-8"),"XML entregado byte por byte y con su UUID")
    @web.viewport(1280,900)
    assert(@web.js("const v=document.querySelector('.invoice-voucher');return v?.textContent.includes('Tarjeta de débito') && !v.querySelector('form') && document.documentElement.scrollWidth<=innerWidth"),"la factura timbrada conserva el voucher en escritorio")
    check_manual_voucher(db,db.one("SELECT shift FROM sales WHERE id=?",sale).fetch("shift"),book)
    check_private
    @web.click("#account");@web.click("#signout");@web.until_js("salida borra datos del receptor","return !document.querySelector('#signin')?.hidden && !document.body.textContent.includes(arguments[0])",RECEIVER["nombre"])
    puts "Caja y contabilidad verificadas a 390 y 1280 px. Vouchers de débito y crédito comprobados, respuesta perdida recuperada, un timbre simulado y XML íntegro."
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-facturacion-web-"){|tmp|InvoiceDeskBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
