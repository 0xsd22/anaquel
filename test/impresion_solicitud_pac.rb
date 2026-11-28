# Read-only PAC evidence, copied into a disposable local SQLite database.
# All HTTP calls stay on loopback. This script never creates a sale, signs an XML or runs a fiscal worker.
require_relative "../fiscal/impresion_cfdi"
require "stringio"

class RequestPrintProof < InvoicePrintRun
  STAMPED="e2afc2abc1f2c47b1fc95d4988c5b8f44db3a1bd4abceb9a57ded27f34b8d207"
  ORIGINAL="e79a2c6b2f5933af7a24cd12e0fb4d9b93eeffe3ee507624c832381d6294c4a8"
  UUID="38104663-3DFA-4F66-BDC1-F9DFD5B0730B"
  OFFICE="Ensayo fiscal"
  NS=PrintedTestInvoice::NS

  def check(ok,label)
    raise label unless ok
  end

  def copy_fixture(path,private_db)
    source=SQLite3::Database.new(path,readonly:true)
    source.results_as_hash=true
    rows=source.execute(<<~SQL)
      SELECT r.id AS folio,r.location,r.sale,s.total,p.xml_sha,i.original_b64,i.stamped_b64,i.uuid,i.state
      FROM invoice_requests r JOIN sales s ON s.id=r.sale JOIN invoice_request_documents p ON p.request_id=r.id
      JOIN fiscal_test_invoices i ON i.sale=s.id AND i.xml_sha=p.xml_sha
    SQL
    check(rows.one?,"Se requiere el expediente de la solicitud sintética de ensayo")
    row=rows.first
    @folio,@sale=row.values_at("folio","sale")
    check(row.values_at("location","total","xml_sha","uuid","state")==[OFFICE,12000,ORIGINAL,UUID,"timbrado"],"El expediente no corresponde al ensayo conocido")
    @stamped=Base64.strict_decode64(row.fetch("stamped_b64"))
    signed_bytes=Base64.strict_decode64(row.fetch("original_b64"))
    check(Digest::SHA256.hexdigest(@stamped)==STAMPED && Digest::SHA256.hexdigest(signed_bytes)==ORIGINAL,"Huella fiscal distinta en la fuente del ensayo")
    @xml=Nokogiri::XML(@stamped){|o|o.strict.nonet}
    signed=Nokogiri::XML(signed_bytes){|o|o.strict.nonet}
    root=@xml.root
    stamp=root.at_xpath("c:Complemento/t:TimbreFiscalDigital",NS)
    check(stamp && stamp["UUID"]==UUID && root["Sello"]==signed.root["Sello"] && stamp["SelloCFD"]==root["Sello"] &&
      root["Folio"].delete("-").casecmp(@sale.delete("-")).zero? && Rational(root["Total"])*100==row.fetch("total"),"El timbre no corresponde a la venta y su original sellado")
    dest=SQLite3::Database.new(private_db)
    backup=SQLite3::Backup.new(dest,"main",source,"main")
    check(backup.step(-1)==SQLite3::Constants::ErrorCode::DONE,"Copia privada de SQLite incompleta")
  ensure
    backup&.finish
    dest&.close
    source&.close
  end

  def with_app(path)
    tokens=%i[office cash other].to_h{|id|[id,SecureRandom.hex(24)]}
    actors=tokens.to_h do |role,token|
      [Digest::SHA256.hexdigest(token),{"role"=>role==:cash ? "caja" : "contabilidad","location"=>role==:other ? "Otro ensayo" : OFFICE,"operator"=>"Prueba "+role.to_s}]
    end
    require_relative "../app"
    app=App.new(path,actors,fiscal_audit:StringIO.new)
    server=WEBrick::HTTPServer.new(BindAddress:"127.0.0.1",Port:0,AccessLog:[],Logger:WEBrick::Log.new(File::NULL))
    server.mount_proc("/"){|req,res|app.call(req,res)}
    @port=server.listeners.first.addr[1]
    @base="http://127.0.0.1:"+@port.to_s
    @route="/api/v1/facturacion/solicitudes/"+@folio
    thread=Thread.new{server.start}
    yield tokens
  ensure
    server&.shutdown
    thread&.join
  end

  def get(suffix,token,code="200")
    http=Net::HTTP.new("127.0.0.1",@port,nil)
    http.open_timeout=3;http.read_timeout=10
    res=http.get(@route+suffix,token ? {"Authorization"=>"Bearer "+token} : {})
    check(Array(code).include?(res.code),"HTTP #{res.code} inesperado en la consulta fiscal "+suffix)
    res
  end

  def verify_preview(html)
    doc=Nokogiri::HTML(html)
    root=@xml.root
    concepts=root.xpath("c:Conceptos/c:Concepto",NS)
    rows=doc.css("section.items tbody tr")
    check(rows.size==concepts.size,"Número de conceptos distinto del XML")
    rows.zip(concepts).each do |row,item|
      cells=row.xpath("./td")
      check(cells.size==4 && [cells[0],cells[2],cells[3]].map{|c|Rational(c.text.strip)}==
        %w[Cantidad ValorUnitario Importe].map{|k|Rational(item[k])} &&
        %w[Descripcion ClaveProdServ ClaveUnidad ObjetoImp].all?{|k|cells[1].text.include?(item[k])},
        "Cantidad, valor unitario, importe o descripción distinta del concepto fiscal")
    end
    lines=doc.css(".amounts p").map{|p|p.text.gsub(/[[:space:]]+/,"")}
    check(lines.include?("Subtotal"+root["SubTotal"]) && lines.include?("Total"+root["Total"]+root["Moneda"]),"Los renglones de subtotal y total difieren del XML")
  end

  def inspect_pdf(pdf_path,temp,reader,page)
    raster=File.join(temp,"carta.png")
    info,_,status=Open3.capture3("/usr/bin/osascript","-l","JavaScript",File.expand_path("../fiscal/verificar_pdf.js",__dir__),pdf_path,raster)
    check(status.success?,"PDFKit no pudo verificar y rasterizar una página carta")
    pdf=JSON.parse(info)
    text=pdf.fetch("text").gsub(/[[:space:]]+/,"")
    root=@xml.root
    stamp=root.at_xpath("c:Complemento/t:TimbreFiscalDigital",NS)
    issuer=root.at_xpath("c:Emisor",NS)
    recipient=root.at_xpath("c:Receptor",NS)
    chain="||"+%w[Version UUID FechaTimbrado RfcProvCertif Leyenda SelloCFD NoCertificadoSAT].map{|key|stamp[key]}.compact.join("|")+"||"
    expected=[UUID,chain,root["Sello"],stamp["SelloSAT"],"Este documento es una representación impresa de un CFDI.","SIN VALIDEZ FISCAL","Timbrado de ensayo"]
    [[root,%w[Serie Folio Fecha FormaPago NoCertificado SubTotal Moneda Total MetodoPago LugarExpedicion]],
     [stamp,%w[NoCertificadoSAT FechaTimbrado RfcProvCertif]],[issuer,%w[Rfc Nombre RegimenFiscal]],
     [recipient,%w[Rfc Nombre DomicilioFiscalReceptor RegimenFiscalReceptor UsoCFDI]]].each do |node,keys|
      expected.concat(keys.map{|key|node[key]})
    end
    root.xpath("c:Conceptos/c:Concepto",NS).each{|c|expected.concat(%w[ClaveProdServ Cantidad ClaveUnidad Descripcion ValorUnitario Importe ObjetoImp].map{|k|c[k]})}
    root.xpath("c:Impuestos/c:Traslados/c:Traslado",NS).each{|t|expected.concat(%w[Base Impuesto TipoFactor].map{|k|t[k]})}
    expected.each_with_index{|v,i|check(v && text.include?(v.gsub(/[[:space:]]+/,"")),"Dato del XML ausente en el texto PDF (#{i+1})")}
    qr=decode(page,reader,raster)
    url=URI.parse(qr.fetch("value"))
    vals=URI.decode_www_form(url.query)
    args=vals.to_h
    check(url.scheme=="https" && url.host=="verificacfdi.facturaelectronica.sat.gob.mx" && url.path.downcase=="/default.aspx" &&
      vals.size==5 && args.keys.sort==%w[fe id re rr tt] &&
      args.values_at("id","re","rr","fe")==[UUID,issuer["Rfc"],recipient["Rfc"],root["Sello"][-8,8]] &&
      Rational(args.fetch("tt"))==Rational(root["Total"]) && qr.fetch("sideMm")>=27.5,"La lectura independiente del QR no coincide con el timbre")
    {paginas:pdf.fetch("pages"),puntos:[pdf.fetch("width"),pdf.fetch("height")],lado_qr_mm:qr.fetch("sideMm").round(1),
      campos_xml_verificados:expected.size,qr_sin_consulta_externa:true}
  end

  def inspect_states(db_path,office)
    db=SQLite3::Database.new(db_path)
    {"cancelado"=>"cancelado","cancelacion_por_verificar"=>"sin confirmar"}.each do |state,label|
      db.execute("UPDATE fiscal_test_invoices SET state=? WHERE sale=?",state,@sale)
      check(JSON.parse(get("",office).body).fetch("estado")==state,"La solicitud no refleja el estado de prueba")
      html=Nokogiri::HTML(get("/impresion",office).body)
      banner=html.at_css("#estado-fiscal")
      check(banner && banner["data-estado"]==state && banner.text.downcase.include?(label),"La representación no distingue "+state)
      check(get("/xml",office).body.b==@stamped,"El estado alteró el XML original")
    end
    db.execute("UPDATE fiscal_test_invoices SET state='timbrado_por_verificar',uuid=NULL,stamped_b64=NULL WHERE sale=?",@sale)
    detail=JSON.parse(get("",office).body)
    check(!detail.fetch("documento_disponible"),"Un envío sin timbre aparece como imprimible")
    get("/impresion",office,%w[404 409]);get("/xml",office,%w[404 409])
  ensure
    db&.close
  end

  def run_request(path,runtime,output)
    FileUtils.mkdir_p(output,mode:0700)
    Dir.mktmpdir("anaquel-imprimir-") do |temp|
      fixture=File.join(temp,"solicitud.sqlite")
      copy_fixture(path,fixture)
      # Install schema updates only in the disposable copy. No worker or PAC service is instantiated.
      fixture_db=Database.new(fixture)
      begin
        fixture_db.setup
      ensure
        fixture_db.close
      end
      reader=qr_tools(runtime,temp)
      with_app(fixture) do |tokens|
        office=tokens.fetch(:office)
        detail=JSON.parse(get("",office).body)
        check(detail.values_at("folio","venta","uuid","estado","total","documento_disponible")==[@folio,@sale,UUID,"timbrado",12000,true],"Entrega web no vinculada a la solicitud del PAC")
        check(get("/xml",office).body.b==@stamped,"La descarga autenticada difiere del XML original timbrado")
        document=get("/impresion",office)
        check(document.content_type=="text/html","La representación no es HTML")
        verify_preview(document.body)
        [nil,tokens[:cash],tokens[:other]].each{|token|get("/impresion",token,%w[401 403 404 409])}
        page=PipeDriver.new(File::NULL)
        begin
          version=page.open(ENV.fetch("CHROMIUM_BINARY"),File.join(temp,"chromium"))
          page.command("Network.enable")
          page.command("Network.setBlockedURLs",{urls:["https://*"]})
          page.go(@base+"/app/facturacion?solicitud="+@folio)
          page.until_js("acceso contable","return !document.querySelector('#signin')?.hidden && !!document.querySelector('#key')")
          page.type("#key",office+BrowserRehearsal::ENTER)
          page.until_js("solicitud con hoja imprimible","return !!document.querySelector('#invoice-print')")
          page.click("#invoice-print")
          page.until_js("vista previa fiscal","return !!document.querySelector('#invoice-print-frame')?.srcdoc && !document.querySelector('#invoice-print-confirm')?.disabled")
          check(page.js(<<~'JS'),"Los estilos de impresión no llegaron a la vista previa del personal")
            const frame=document.querySelector('#invoice-print-frame');
            const code=frame.contentDocument.querySelector('.qr');
            return !!code && Math.abs(parseFloat(frame.contentWindow.getComputedStyle(code).width)-40*96/25.4)<1;
          JS
          html=page.js("return document.querySelector('#invoice-print-frame').srcdoc")
          check(html.b==document.body.b,"La vista previa del personal difiere de la solicitud")
          # Printing the preview frame through CDP produces a PDF from that exact HTML,
          # without invoking a local printer or including the surrounding management page.
          page.go("about:blank")
          frame=page.command("Page.getFrameTree").fetch("frameTree").fetch("frame").fetch("id")
          page.command("Page.setDocumentContent",{frameId:frame,html:html})
          page.until_js("timbre en la hoja","return document.readyState==='complete' && !!document.querySelector('#estado-fiscal')")
          data=page.command("Page.printToPDF",{preferCSSPageSize:true,displayHeaderFooter:false,printBackground:true}).fetch("data")
          pdf=File.join(temp,"solicitud-carta.pdf")
          File.binwrite(pdf,Base64.strict_decode64(data))
          facts=inspect_pdf(pdf,temp,reader,page)
          inspect_states(fixture,office)
          target=Dir.mktmpdir("solicitud-carta-",output)
          FileUtils.cp(pdf,File.join(target,"solicitud-carta.pdf"))
          result=facts.merge(sha256_xml:STAMPED,sha256_pdf:Digest::SHA256.file(pdf).hexdigest,total_centavos:12000,
            navegador:version,vista_previa_autenticada:true,cancelacion_simulada:true,pendiente_sin_timbre_comprobado:true)
          File.write(File.join(target,"verificacion.json"),JSON.pretty_generate(result)+"\n")
          puts JSON.generate(result.merge(carpeta:target))
        ensure
          page.close if page
        end
      end
    end
  end
end

if $PROGRAM_NAME==__FILE__
  abort "Uso: ruby test/impresion_solicitud_pac.rb SQLITE_SOLICITUD HERRAMIENTAS_QR CARPETA_PRIVADA_SALIDA" unless ARGV.size==3
  File.umask(0077)
  RequestPrintProof.new.run_request(*ARGV.map{|arg|File.expand_path(arg)})
end
