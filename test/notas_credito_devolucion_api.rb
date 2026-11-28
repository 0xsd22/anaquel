# Isolated HTTP contract for native refunds. The provider is never contacted.
require "minitest/autorun"
require "tmpdir"
require "stringio"
require_relative "../app"
require_relative "../fiscal/cola"
require_relative "fixtures/factura_impresa"

class NativeCreditNoteApiTest < Minitest::Test
  BASE="/api/v1/facturacion/notas-credito"
  ISSUER="EKU9003173C9"
  RECEIVER={"rfc"=>"URE180429TM6","nombre"=>"RECEPTOR FICTICIO","cp"=>"86991","regimen"=>"601","uso"=>"G01"}.freeze
  Request=Struct.new(:path,:request_method,:body,:query,:headers) do
    def [](key); headers[key]; end
  end
  class Response < Hash
    attr_accessor :status,:body
    def initialize; super; @status=200; end
  end

  def setup
    @old=%w[ANAQUEL_FACTURA_ENSAYO SF_TEST_ISSUER SF_TEST_RECIPIENT].to_h{|key|[key,ENV[key]]}
    ENV.update("ANAQUEL_FACTURA_ENSAYO"=>"1","SF_TEST_ISSUER"=>ISSUER,"SF_TEST_RECIPIENT"=>RECEIVER["rfc"])
    @dir=Dir.mktmpdir("anaquel-notas-api-")
    @path=File.join(@dir,"tienda.sqlite")
    @db=Database.new(@path)
    @db.setup
    actors={};@tokens={}
    %w[contabilidad gerencia almacen caja otra].each do |name|
      key=@tokens[name]=SecureRandom.hex(24)
      actors[Digest::SHA256.hexdigest(key)]={"operator"=>"Cuenta de ensayo","role"=>name=="otra" ? "contabilidad" : name,
        "location"=>name=="otra" ? "Otra sucursal" : "Sala"}
    end
    @audit=StringIO.new
    @app=App.new(@path,actors,fiscal_audit:@audit)
    @manager=Store.new(@db,actors.fetch(Digest::SHA256.hexdigest(@tokens.fetch("gerencia"))))
    @book=write("catalogo/alta",{"code"=>"0007","title"=>"Libro de ensayo","price"=>12000}).fetch("id")
    write("inventario/documentos",{"kind"=>"recepcion","reference"=>"Prueba","reason"=>"Ensayo","lines"=>[{"book"=>@book,"quantity"=>80}]})
    @shift=write("turnos/abrir",{"opening"=>0}).fetch("turno").fetch("id")
  end

  def teardown
    @db.close
    FileUtils.remove_entry(@dir)
    @old.each{|key,value|value ? ENV[key]=value : ENV.delete(key)}
  end

  def write(action,body)
    @manager.write(action,SecureRandom.uuid,body)
  end

  def request(suffix="",role:"contabilidad",query:{},payload:nil,key:SecureRandom.uuid,expected:200)
    headers={"authorization"=>"Bearer "+@tokens.fetch(role),"idempotency-key"=>key,"content-type"=>"application/json"}
    req=Request.new(BASE+suffix,payload ? "POST" : "GET",payload && JSON.generate(payload),query,headers)
    res=Response.new
    @app.call(req,res)
    assert_equal expected,res.status,res.body.to_s[0,240]
    assert_equal "no-store",res["Cache-Control"]
    res
  end

  def data(*args,**kwargs); JSON.parse(request(*args,**kwargs).body); end

  def sale_and_refunds(count,proof:true)
    sale=write("ventas",{"shift"=>@shift,"items"=>[{"book"=>@book,"price"=>12000,"quantity"=>count}],"payments"=>{"efectivo"=>12000*count}}).fetch("id")
    request_id=write("facturacion/solicitudes",{"venta"=>sale,"receptor"=>RECEIVER}).fetch("folio")
    uuid=SecureRandom.uuid.upcase
    income=credit_file(sale).sub('TipoDeComprobante="E"','TipoDeComprobante="I"').sub('UsoCFDI="G02"','UsoCFDI="G01"')
    income=income.sub('Total="120.00"','Total="'+(count*120).to_s+'.00"') if count!=1
    sha=Digest::SHA256.hexdigest(income)
    @db.rows("INSERT INTO fiscal_test_invoices(sale,xml_sha,original_b64,state,uuid,stamped_b64) VALUES(?,?,?,'timbrado',?,?)",
      sale,sha,Base64.strict_encode64(income),uuid,Base64.strict_encode64(PrintedInvoiceFixture.stamped(income,uuid:uuid)))
    @db.rows("INSERT INTO invoice_request_documents(request_id,xml_sha) VALUES(?,?)",request_id,sha) if proof
    refunds=count.times.map{write("devoluciones",{"sale"=>sale,"shift"=>@shift,"book"=>@book,"quantity"=>1,"reason"=>"Prueba","payments"=>{"efectivo"=>12000}}).fetch("id")}
    [sale,request_id,uuid,refunds]
  end

  def credit_file(id,uuid=nil)
    unless @cert
      key=OpenSSL::PKey::RSA.new(2048)
      cert=OpenSSL::X509::Certificate.new
      cert.version=2;cert.serial="30001000000500003416".unpack1("H*").to_i(16)
      cert.issuer=cert.subject=OpenSSL::X509::Name.parse("/CN="+ISSUER)
      cert.public_key=key.public_key;cert.not_before=Time.now-60;cert.not_after=Time.now+3600
      cert.sign(key,OpenSSL::Digest::SHA256.new);@cert=cert;@key=key
    end
    bytes=PrintedInvoiceFixture.original(sale:id,receiver:RECEIVER.merge("uso"=>"G02"),
      seal:Base64.strict_encode64(@key.sign(OpenSSL::Digest::SHA256.new,id)),certificate:Base64.strict_encode64(@cert.to_der))
    bytes=bytes.sub('TipoDeComprobante="I"','TipoDeComprobante="E"')
    uuid ? bytes.sub('<c:Emisor',%(<c:CfdiRelacionados TipoRelacion="01"><c:CfdiRelacionado UUID="#{uuid}"/></c:CfdiRelacionados><c:Emisor)) : bytes
  end

  def test_queue_scope_search_pagination_and_no_public_receiver
    sale,folio,uuid,refunds=sale_and_refunds(51)
    other=sale_and_refunds(1,proof:false).last.first
    page=data(query:{"q"=>uuid[0,10].downcase,"ordenar"=>"devolucion","direccion"=>"asc"})
    assert page["siguiente"]
    assert_equal refunds.sort.first(50),page.fetch("filas").map{|r|r["devolucion"]}
    last=data(query:{"q"=>sale,"ordenar"=>"devolucion","direccion"=>"asc","offset"=>"50"})
    refute last["siguiente"]
    assert_equal [refunds.sort.last],last["filas"].map{|r|r["devolucion"]}
    row=data("/"+refunds.first,role:"gerencia")
    assert_equal [sale,folio,uuid,12000,@book,"0007","Libro de ensayo",1,"pendiente",nil,false,true],
      row.values_at("venta","solicitud","uuid_ingreso","total","articulo","codigo","titulo","cantidad","estado","uuid","documento_disponible","preparacion_habilitada")
    refute_match(/#{RECEIVER['rfc']}|original_b64|stamped_b64|xml_sha/,page.to_json+row.to_json)
    assert_empty data(query:{"q"=>"%"})["filas"]
    assert_empty data(role:"otra")["filas"]
    request("/"+refunds.first,role:"otra",expected:409)
    request("/"+other,expected:409)
    request("/"+refunds.first+"/xml",expected:409)
    %w[caja almacen].each do |role|
      request(role:role,expected:403)
      request("/"+refunds.first,role:role,expected:403)
      request("/"+refunds.first+"/xml",role:role,expected:403)
      request("/preparar",role:role,payload:{},expected:403)
    end
    request(query:{"estado"=>"desconocido"},expected:409)
    request(query:{"ordenar"=>"rfc"},expected:409)
    @db.rows("UPDATE fiscal_test_invoices SET state='cancelado' WHERE sale=?",sale)
    assert_empty data["filas"]
  end

  def test_no_tables_and_disabled_preparation
    @db.rows("DROP TABLE fiscal_test_credit_notes") if @db.one("SELECT 1 FROM sqlite_master WHERE type='table' AND name='fiscal_test_credit_notes'")
    ENV.delete("ANAQUEL_FACTURA_ENSAYO")
    assert_equal({"filas"=>[],"siguiente"=>false,"offset"=>0,"preparacion_habilitada"=>false},data)
    request("/preparar",payload:{"devolucion"=>SecureRandom.uuid},expected:403)
  end

  def test_preparation_replay_refresh_and_bound_original_download
    sale,request_id,source_uuid,refunds=sale_and_refunds(1)
    refund=refunds.first
    xml=credit_file(refund,source_uuid)
    payload={"devolucion"=>refund,"xml_base64"=>Base64.strict_encode64(xml)}
    key=SecureRandom.uuid
    request("/preparar",payload:payload.merge("xml_base64"=>Base64.strict_encode64(xml.sub(source_uuid,SecureRandom.uuid.upcase))),expected:409)
    request("/preparar",payload:payload.merge("csdPassword"=>"clave-ficticia"),expected:409)
    prepared=data("/preparar",key:key,payload:payload)
    assert_equal [refund,request_id,"preparado",false],prepared.values_at("devolucion","solicitud","estado","documento_disponible")
    assert_equal prepared,data("/preparar",key:key,payload:payload)
    request("/preparar",key:key,payload:payload,role:"otra",expected:409)
    request("/preparar",key:key,payload:payload,role:"caja",expected:403)
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM fiscal_test_credit_jobs")["n"]
    assert_equal [refund],data(query:{"estado"=>"en_proceso"})["filas"].map{|r|r["devolucion"]}
    credit_uuid=SecureRandom.uuid.upcase
    stored=PrintedInvoiceFixture.stamped(xml,uuid:credit_uuid)
    @db.rows("UPDATE fiscal_test_credit_notes SET state='timbrado',uuid=?,stamped_b64=? WHERE refund=?",credit_uuid,Base64.strict_encode64(stored),refund)
    @db.rows("UPDATE fiscal_test_invoices SET state='cancelado' WHERE sale=?",sale)
    ready=data("/"+refund)
    assert_equal ["timbrado",credit_uuid,false,true],ready.values_at("estado","uuid","preparacion_habilitada","documento_disponible")
    assert_equal 1,data(query:{"estado"=>"finalizadas"})["filas"].size
    file=request("/"+refund+"/xml",role:"gerencia")
    assert_equal stored.b,file.body.b
    assert_equal "application/xml",file["Content-Type"]
    assert_includes file["Content-Disposition"],credit_uuid+".xml"
    assert_includes @audit.string,Digest::SHA256.hexdigest(stored)
    log=@audit.string+@db.rows("SELECT response FROM requests").to_json
    refute_match(/#{RECEIVER['rfc']}|<c:|clave-ficticia|xml_base64/,log)
    refute_includes log,payload.fetch("xml_base64")
    ENV.delete("ANAQUEL_FACTURA_ENSAYO")
    assert_equal stored.b,request("/"+refund+"/xml").body.b
    ENV["ANAQUEL_FACTURA_ENSAYO"]="1"
    saved_sha=@db.one("SELECT source_xml_sha FROM fiscal_test_credit_notes WHERE refund=?",refund).fetch("source_xml_sha")
    @db.rows("UPDATE fiscal_test_credit_notes SET source_xml_sha=? WHERE refund=?","d"*64,refund)
    request("/"+refund,expected:409)
    request("/"+refund+"/xml",expected:409)
    @db.rows("UPDATE fiscal_test_credit_notes SET source_xml_sha=? WHERE refund=?",saved_sha,refund)
    [stored.sub(source_uuid,SecureRandom.uuid.upcase),stored.sub("Cuaderno &amp; papel","Concepto ajeno"),stored.sub(RECEIVER["rfc"],ISSUER)].each do |altered|
      refute_equal stored,altered
      @db.rows("UPDATE fiscal_test_credit_notes SET stamped_b64=? WHERE refund=?",Base64.strict_encode64(altered),refund)
      request("/"+refund+"/xml",expected:409)
    end
    @db.rows("UPDATE invoice_request_documents SET xml_sha=? WHERE request_id=?","b"*64,request_id)
    request("/"+refund+"/xml",expected:409)
    request("/preparar",key:key,payload:payload,expected:409)
    assert_empty data["filas"]
  end
end
