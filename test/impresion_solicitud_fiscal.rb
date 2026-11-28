require "minitest/autorun"
require "tmpdir"
require "stringio"
require_relative "../app"
require_relative "../fiscal/worker"
require_relative "../fiscal/impresion_solicitud"
require_relative "fixtures/factura_impresa"

class RequestedInvoicePrintTest < Minitest::Test
  def setup
    @tmp=Dir.mktmpdir("factura-impresa")
    target=File.join(@tmp,"ensayo.sqlite")
    @db=Database.new(target);@db.setup
    Fiscal::Worker.new(@db,nil,"EKU9003173C9","URE180429TM6").setup
    @uuid=SecureRandom.uuid.upcase;@sale=SecureRandom.uuid;@request=SecureRandom.uuid
    @receiver={"rfc"=>"URE180429TM6","nombre"=>"<&script> RECEPTOR PRIVADO","cp"=>"86991","regimen"=>"601","uso"=>"G01"}
    @original=PrintedInvoiceFixture.original(sale:@sale,receiver:@receiver,seal:Base64.strict_encode64("Sello ilustrativo"),certificate:"Y2VydA==")
    @stamped=PrintedInvoiceFixture.stamped(@original,uuid:@uuid)
    @db.rows("INSERT INTO shifts(id,cashier,location,opened,opening) VALUES('turno','Caja','A','2026-11-23',0)")
    @db.rows("INSERT INTO sales(id,shift,at,total) VALUES(?,'turno','2026-11-23',12000)",@sale)
    @db.rows("INSERT INTO invoice_requests(id,sale,location,created_at,created_by,rfc,nombre,cp,regimen,uso) VALUES(?,?,'A','2026-11-23','Caja',?,?,?,?,?)",@request,@sale,*@receiver.values_at(*InvoiceRequests::RECEIVER_FIELDS))
    @db.rows("INSERT INTO fiscal_test_invoices(sale,xml_sha,original_b64,state,uuid,stamped_b64) VALUES(?,?,?,'timbrado',?,?)",@sale,Digest::SHA256.hexdigest(@original),Base64.strict_encode64(@original),@uuid,Base64.strict_encode64(@stamped))
    @db.rows("INSERT INTO invoice_request_documents VALUES(?,?)",@request,Digest::SHA256.hexdigest(@original))
    actors=%w[gerencia contabilidad caja almacen otra].to_h{|r|[Digest::SHA256.hexdigest(r),{"role"=>r=="otra" ? "gerencia" : r,"location"=>r=="otra" ? "B" : "A","operator"=>"Ensayo"}]}
    @log=StringIO.new;@app=App.new(target,actors,fiscal_audit:@log)
  end
  def teardown
    @db.close;FileUtils.remove_entry(@tmp)
  end
  def get(path="impresion",role="contabilidad",status=200)
    req=WEBrick::HTTPRequest.new(WEBrick::Config::HTTP)
    req.parse(StringIO.new("GET /api/v1/facturacion/solicitudes/"+@request+(path.empty? ? "" : "/"+path)+" HTTP/1.1\r\nHost: local\r\nAuthorization: Bearer "+role+"\r\n\r\n"))
    res=WEBrick::HTTPResponse.new(WEBrick::Config::HTTP);@app.call(req,res)
    assert_equal status,res.status
    res
  end
  def test_render_offline_original_tax_values_and_csp
    assert JSON.parse(get("").body)["impresion_disponible"]
    response=get;assert_match(/text\/html/,response["Content-Type"]);assert_equal "no-store",response["Cache-Control"]
    doc=Nokogiri::HTML(response.body)
    assert_equal @uuid,doc.at_css(".uuid").text
    assert_equal @receiver["nombre"],doc.css(".party-name").last.text
    assert_empty doc.css("script,iframe,form,img,link,a,object,base,[src],[href],[onclick]")
    assert_equal 1,doc.css("svg.qr").size
    assert_match(/sha256-#{Regexp.escape(Base64.strict_encode64(Digest::SHA256.digest(doc.at_css("style").text)))}/,response["Content-Security-Policy"])
    assert_includes doc.at_css('meta[http-equiv="Content-Security-Policy"]')["content"],Fiscal::InvoicePrint::STYLE_HASH
    assert_match(/ENSAYO · SIN VALIDEZ FISCAL/,doc.text)
    assert_match(/Subtotal\s*110\.00/,doc.text)
    assert_match(/Impuestos trasladados\s*10\.00/,doc.text)
    assert_match(/Tasa o cuota 0\.160000/,doc.text);assert_match(/Exento/,doc.text)
    assert_includes doc.text,"||1.1|"+@uuid+"|2026-11-23T12:02:03|SAT970701NN3|"
    assert_equal @stamped.b,get("xml","gerencia").body
    assert_equal %w[facturacion.imprimir facturacion.descargar_xml],@log.string.lines.map{|line|JSON.parse(line)["accion"]}
    refute_includes @log.string,@receiver["rfc"];refute_includes @log.string,"Sello"
  end
  def test_roles_status_scope_and_proof
    %w[almacen caja].each{|r|get("impresion",r,403);get("xml",r,403)}
    get("impresion","otra",409);get("xml","otra",409);get("impresion","invalida",401)
    InvoiceRequests::PRINT_STATES.each do |state|
      @db.rows("UPDATE fiscal_test_invoices SET state=?",state)
      el=Nokogiri::HTML(get.body).at_css("#estado-fiscal");assert_equal state,el["data-estado"]
      assert_equal Fiscal::InvoicePrint::STATES.fetch(state),el.text
    end
    @db.rows("UPDATE fiscal_test_invoices SET state='preparado'")
    refute JSON.parse(get("").body)["impresion_disponible"];get("impresion","gerencia",409)
    @db.rows("DELETE FROM invoice_request_documents")
    refute JSON.parse(get("").body)["documento_disponible"];get("xml","gerencia",409)
  end
  def test_discount_and_withholding_keep_source_amounts_and_exact_tax_scope
    source=Nokogiri::XML(@original)
    root=source.root
    root["Descuento"]="5.00";root["Total"]="103.00";root["MetodoPago"]="PPD";root["FormaPago"]="99"
    ns=Fiscal::InvoicePrint::NS
    first=root.at_xpath("./c:Conceptos/c:Concepto",ns)
    first["Descuento"]="5.00"
    tax=first.at_xpath("./c:Impuestos",ns)
    tax.add_child('<c:Retenciones><c:Retencion Impuesto="001" Base="60.00" TipoFactor="Tasa" TasaOCuota="0.200000" Importe="12.00"/></c:Retenciones>')
    all=root.at_xpath("./c:Impuestos",ns)
    all["TotalImpuestosRetenidos"]="12.00"
    all.add_child('<c:Retenciones><c:Retencion Impuesto="001" Importe="12.00"/></c:Retenciones>')
    original=source.to_xml
    record=@receiver.merge("sale"=>@sale,"uuid"=>@uuid,"total"=>10300,"state"=>"timbrado","original_b64"=>Base64.strict_encode64(original),"xml_sha"=>Digest::SHA256.hexdigest(original))
    pdf=Fiscal::InvoicePrint.new(record,PrintedInvoiceFixture.stamped(original,uuid:@uuid))
    text=Nokogiri::HTML(pdf.html).text
    assert_match(/Impuestos retenidos\s*12.00/,text)
    assert_match(/Descuento\s*5.00/,text)
    assert_includes text,"Retención 001 · Tasa · Base 60.00 · Tasa o cuota 0.200000 · Importe 12.00"
    assert_includes text,"Método de pago PPD";refute_includes text,"Efectivo"
    args=URI.decode_www_form(URI.parse(pdf.qr_value).query).to_h
    assert_equal({"id"=>@uuid,"re"=>"EKU9003173C9","rr"=>@receiver.fetch("rfc"),"tt"=>"103","fe"=>root["Sello"][-8,8]},args)
  end

  def test_mismatched_or_unsupported_documents_are_never_rendered
    [@stamped.sub("Cuaderno","Otro"),@stamped.sub('SelloCFD="','SelloCFD="Q'),@stamped.sub(@uuid,SecureRandom.uuid),
     @stamped.sub("2026-11-23T12:02:03","fecha inválida"),@stamped.sub("SelloSAT=", "SinSello=")].each do |changed|
      @db.rows("UPDATE fiscal_test_invoices SET stamped_b64=?",Base64.strict_encode64(changed))
      response=get("impresion","gerencia",409);refute_includes response.body,@receiver["rfc"]
    end
    [@original.sub("<c:Conceptos>",'<c:InformacionGlobal/><c:Conceptos>'),
     @original.sub("110.00","99.00"),@original.sub("TotalImpuestosTrasladados=\"10.00\"","TotalImpuestosTrasladados=\"9.00\"")].each do |changed|
      sha=Digest::SHA256.hexdigest(changed)
      @db.rows("UPDATE fiscal_test_invoices SET xml_sha=?,original_b64=?,stamped_b64=?",sha,Base64.strict_encode64(changed),Base64.strict_encode64(PrintedInvoiceFixture.stamped(changed,uuid:@uuid)))
      @db.rows("UPDATE invoice_request_documents SET xml_sha=?",sha)
      get("impresion","gerencia",409)
    end
    @db.rows("UPDATE fiscal_test_invoices SET original_b64=?",Base64.strict_encode64("documento alterado"))
    get("impresion","gerencia",409)
  end
end
