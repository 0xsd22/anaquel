# Exercise the native HTTP handoff using only the SAT public test kit and the PAC sandbox.
require_relative "ensayo_pac"
require_relative "cola"
require_relative "../app"
require "stringio"

class InvoiceHandoffRehearsal
  BRANCH="Ensayo fiscal"
  RECIPIENT={"rfc"=>SatPublicFixture::RECIPIENT,"nombre"=>"UNIVERSIDAD ROBOTICA ESPAÑOLA","cp"=>"86991","regimen"=>"601","uso"=>"G01"}.freeze

  def initialize(database,reference,kit)
    @path,@reference=database,reference
    @fixture=SatPublicFixture.new(kit)
    @actors={}
    @cash=identity("ensayo-pac","caja",BRANCH)
    @office=identity("Contabilidad ficticia","contabilidad",BRANCH)
    @other=identity("Otra sucursal ficticia","contabilidad","Otro ensayo")
  end

  def identity(name,role,location)
    token=SecureRandom.hex(32)
    @actors[Digest::SHA256.hexdigest(token)]={"operator"=>name,"role"=>role,"location"=>location}
    token
  end

  def with_web
    app=App.new(@path,@actors,fiscal_audit:StringIO.new)
    server=WEBrick::HTTPServer.new(BindAddress:"127.0.0.1",Port:0,AccessLog:[],Logger:WEBrick::Log.new(File::NULL))
    server.mount_proc("/") { |req,res| app.call(req,res) }
    @port=server.listeners.first.addr[1]
    thread=Thread.new { server.start }
    yield
  ensure
    server&.shutdown
    thread&.join
  end

  def request(actor,path,body:nil,key:nil,denied:false,raw:false)
    http=Net::HTTP.new("127.0.0.1",@port,nil)
    route="/api/v1/facturacion/"+path
    req=body ? Net::HTTP::Post.new(route) : Net::HTTP::Get.new(route)
    req["Authorization"]="Bearer "+actor
    if body
      req["Idempotency-Key"]=key
      req["Content-Type"]="application/json"
      req.body=JSON.generate(body)
    end
    res=http.request(req)
    if denied
      raise "Acceso indebido en el ensayo" unless %w[403 404 409].include?(res.code)
      return
    end
    raise "HTTP #{res.code} en el ensayo" unless res.code=="200"
    return JSON.parse(res.body) unless raw
    raise "Descarga inesperada" unless res["Content-Type"].to_s.start_with?("application/xml") && res["Content-Disposition"].to_s.start_with?("attachment")
    res.body.b
  end

  def run
    ENV.update("ANAQUEL_FACTURA_ENSAYO"=>"1","SF_TEST_ISSUER"=>SatPublicFixture::ISSUER,"SF_TEST_RECIPIENT"=>SatPublicFixture::RECIPIENT)
    db=Database.new(@path)
    db.setup
    sale=@fixture.synthetic_sale(db)
    id=sale.fetch("id")
    manifest=JSON.parse(File.read(File.join(@reference,"xslt","transform.json")))
    styles=File.join(@reference,"xslt",manifest.fetch("raiz"))
    original=@fixture.signed_xml(sale,styles)
    soap=Fiscal::TestSoap.new(*SatPublicFixture.public_login(File.join(@reference,"timbrado-doc.html")))
    worker=Fiscal::Worker.new(db,Fiscal::TestPac.new(soap),SatPublicFixture::ISSUER,SatPublicFixture::RECIPIENT)
    queue=Fiscal::Queue.new(db,worker)
    queue.setup
    with_web do
      form={"venta"=>id,"receptor"=>RECIPIENT}
      posted=request(@cash,"solicitudes",body:form,key:"solicitud-caja-ensayo")
      folio=posted.fetch("folio")
      replay=request(@cash,"solicitudes",body:form,key:"repetir-solicitud-ensayo")
      raise "Folio duplicado" unless replay.fetch("folio")==folio
      route="solicitudes/"+folio
      detail=request(@office,route)
      raise "Datos de solicitud diferentes" unless detail.fetch("receptor")==RECIPIENT && detail.fetch("preparacion_habilitada")
      request(@other,route,denied:true)
      xml={"folio"=>folio,"xml_base64"=>Base64.strict_encode64(original)}
      request(@office,"solicitudes/preparar",body:xml,key:"preparar-xml-ensayo")
      request(@office,"solicitudes/preparar",body:xml,key:SecureRandom.uuid)
      queue.process_one
      doc=worker.record(id)
      sends=db.one("SELECT COUNT(*) AS n FROM fiscal_test_events WHERE sale=? AND operation='timbrar' AND result='envio'",id).fetch("n")
      raise "El trabajador conserva un resultado pendiente para el mismo envío" unless doc["uuid"] && doc["stamped_b64"]
      raise "Cantidad de envíos al PAC distinta de uno" unless sends==1
      ticket=request(@cash,"tickets/"+id)
      state=ticket.fetch("solicitud")
      raise "Estado del ticket distinto del PAC" unless state.values_at("folio","uuid","estado")==[folio,doc["uuid"],doc["state"]]
      request(@cash,route+"/xml",denied:true)
      request(@other,route+"/xml",denied:true)
      bytes=request(@office,route+"/xml",raw:true)
      raise "Cambió el XML de origen o el timbrado" unless Base64.strict_decode64(doc.fetch("original_b64"))==original.b && bytes==Base64.strict_decode64(doc.fetch("stamped_b64"))
      root=worker.document(bytes)
      signature=Base64.strict_decode64(root["Sello"])
      raise "Firma distinta en la descarga" unless @fixture.cert.public_key.verify(OpenSSL::Digest::SHA256.new,signature,@fixture.cadena(styles,bytes))
      puts JSON.generate(importe_centavos:sale.fetch("total"),solicitud:folio,uuid:doc["uuid"],estado:state["estado"],envios:sends,
        bytes_timbrados:bytes.bytesize,sha256_descarga:Digest::SHA256.hexdigest(bytes),sello_verificado:true,acceso_sucursal_verificado:true)
    end
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  mode,directory,reference,kit=ARGV
  abort "Uso: ensayo_solicitud.rb --ensayar CARPETA_PRIVADA CARPETA_RECURSOS_PAC ZIP_PUBLICO_SAT" unless ARGV.size==4 && mode=="--ensayar"
  st=File.stat(directory)
  abort "Se requiere un directorio privado" unless st.directory? && st.uid==Process.uid && (st.mode&0077).zero?
  File.open(File.join(directory,"solicitud-ensayo.lock"),File::RDWR|File::CREAT,0600) do |lock|
    abort "Ensayo ya en curso" unless lock.flock(File::LOCK_EX|File::LOCK_NB)
    InvoiceHandoffRehearsal.new(File.join(directory,"solicitud-ensayo.sqlite"),reference,kit).run
  end
end
