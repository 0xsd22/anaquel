# Compare the web download with the original Solución Factible sandbox response.
# The first sandbox sale predates invoice_requests. Add the request and its verified
# document link only to a private disposable copy, without instantiating a PAC client.
require "tmpdir"
require "stringio"
require "open3"
require "rbconfig"
require "sqlite3"
require "nokogiri"
require "base64"
require_relative "../app"

class SandboxCancellationDownload
  UUID="7FCA0DCF-CA11-45D7-AD03-FAC61A87FD08"
  ORIGINAL_SHA="7282f92db4497e4a922326dd9b867d72aba909d23287152ce29bf9bb6684c52d"
  STAMPED_SHA="91fe476a3f2a1d12eacbc32996712d1d2123c023048e0b70286ed80a92168c14"
  ACK_SHA="85d39ce19b2184be6a2e31a4884cd88a35ba3ab90b4b84f7ca6b6bf5b89b69c7"

  def check(value,message)
    raise message unless value
  end

  def copy_evidence(directory,target)
    source=SQLite3::Database.new(File.join(directory,"venta-ensayo.sqlite"),readonly:true)
    source.results_as_hash=true
    row=source.get_first_row(<<~SQL,UUID)
      SELECT i.*,t.location,s.total FROM fiscal_test_invoices i
      JOIN sales s ON i.sale=s.id JOIN shifts t ON s.shift=t.id WHERE i.uuid=?
    SQL
    check(row && row.values_at("state","xml_sha","location","total")==["cancelado",ORIGINAL_SHA,"Ensayo fiscal",12000],"Expediente de ensayo distinto")
    original,@stamped,stored_ack=row.values_at("original_b64","stamped_b64","ack_b64").map{|b|Base64.strict_decode64(b)}
    @ack=File.binread(File.join(directory,"acuse-cancelacion-directa.xml"))
    check([original,@stamped,@ack].map{|b|Digest::SHA256.hexdigest(b)}==[ORIGINAL_SHA,STAMPED_SHA,ACK_SHA] && stored_ack==@ack,"Los originales o el acuse guardado difieren")
    signed,stamped,receipt=[original,@stamped,@ack].map{|b|Nokogiri::XML(b){|o|o.strict.nonet}}
    ns={"c"=>"http://www.sat.gob.mx/cfd/4","t"=>"http://www.sat.gob.mx/TimbreFiscalDigital"}
    mark=stamped.at_xpath("/c:Comprobante/c:Complemento/t:TimbreFiscalDigital",ns)
    @sale=row.fetch("sale")
    check(mark && mark["UUID"]==UUID && mark["SelloCFD"]==signed.root["Sello"] && stamped.root["Sello"]==signed.root["Sello"] &&
      signed.root["Folio"]==@sale.delete("-").upcase && Rational(signed.root["Total"])*100==row.fetch("total"),"El timbre no corresponde al ticket o a su original")
    check(receipt.xpath("//*[local-name()='Folios']/*[local-name()='UUID']").map(&:text)==[UUID] &&
      receipt.xpath("//*[local-name()='Folios']/*[local-name()='EstatusUUID']").map(&:text)==["202"],"El acuse no confirma el UUID del expediente")
    receiver=signed.at_xpath("/c:Comprobante/c:Receptor",ns)
    @receiver=%w[Rfc Nombre DomicilioFiscalReceptor RegimenFiscalReceptor UsoCFDI].map{|key|receiver[key]}
    dest=SQLite3::Database.new(target)
    backup=SQLite3::Backup.new(dest,"main",source,"main")
    check(backup.step(-1)==SQLite3::Constants::ErrorCode::DONE,"Copia privada incompleta")
  ensure
    backup&.finish
    dest&.close
    source&.close
  end

  def read_web(route,key=nil)
    auth=key ? "Authorization: Bearer "+key+"\r\n" : ""
    request=WEBrick::HTTPRequest.new(WEBrick::Config::HTTP)
    request.parse(StringIO.new("GET /api/v1/facturacion/solicitudes/#{@folio}#{route} HTTP/1.1\r\nHost: localhost\r\n"+auth+"\r\n"))
    response=WEBrick::HTTPResponse.new(WEBrick::Config::HTTP)
    @app.call(request,response)
    response
  end

  def test_agent_downloads(db,directory,tokens,actors,audit)
    old_events=db.rows("SELECT * FROM fiscal_test_events ORDER BY id")
    check(!old_events.empty?,"Falta el historial fiscal original")
    keys={}
    %w[contabilidad caja].each do |role|
      owner=Digest::SHA256.hexdigest(tokens.fetch(role))
      keys[role]=AgentKeys.new(db,owner,actors.fetch(owner)).create({"nombre"=>"Comparar XML","alcance"=>"lectura"},SecureRandom.uuid)
    end
    ready=Queue.new
    server=WEBrick::HTTPServer.new(BindAddress:"127.0.0.1",Port:0,AccessLog:[],Logger:WEBrick::Log.new(File::NULL),StartCallback:proc{ready << true})
    server.mount_proc("/"){|req,res|@app.call(req,res)}
    thread=Thread.new{server.start}
    ready.pop
    download=lambda do |role,kind,file|
      env={"ANAQUEL_API_URL"=>"http://127.0.0.1:"+server.listeners.first.addr[1].to_s,"ANAQUEL_API_KEY"=>keys.fetch(role).fetch("clave")}
      Open3.capture3(env,RbConfig.ruby,File.expand_path("../bin/anaquel",__dir__),"invoice-download",@folio,kind,"--output",file,umask:0022)
    end
    {"xml"=>[@stamped,STAMPED_SHA],"acuse"=>[@ack,ACK_SHA]}.each do |kind,(bytes,sha)|
      path=File.join(directory,kind+".xml")
      out,err,exit_status=download.call("contabilidad",kind,path)
      check(exit_status.success? && err.empty?,"Falló la descarga por CLI de "+kind)
      check(JSON.parse(out)=={"sha256"=>sha,"bytes"=>bytes.bytesize} &&
        File.binread(path)==bytes && (File.stat(path).mode & 0777)==0600,"Huella, contenido o permisos incorrectos en "+kind)
    end
    events=audit.string.lines.map{|line|JSON.parse(line)}.select{|event|event["clave_agente"]==keys.fetch("contabilidad").fetch("id")}
    check(events.map{|event|event.values_at("solicitud","huella_xml")}.sort==[[@folio,ACK_SHA],[@folio,STAMPED_SHA]].sort,"Rastro de descarga del agente incorrecto")
    existing=File.join(directory,"xml.xml")
    _,_,exit_status=download.call("contabilidad","acuse",existing)
    check(!exit_status.success? && File.binread(existing)==@stamped,"Se reemplazó el XML timbrado por el acuse")
    denied_path=File.join(directory,"denegado.xml")
    _,_,exit_status=download.call("caja","acuse",denied_path)
    check(exit_status.exitstatus==3 && !File.exist?(denied_path),"Una clave delegada de caja obtuvo el acuse")
    check(db.rows("SELECT * FROM fiscal_test_events ORDER BY id")==old_events,"Las descargas alteraron el historial fiscal")
  ensure
    server&.shutdown
    thread&.join
  end

  def run(directory,target)
    copy_evidence(directory,target)
    db=Database.new(target)
    db.setup
    roles=%w[contabilidad gerencia caja almacen otra]
    tokens=roles.to_h{|role|[role,SecureRandom.hex(24)]}
    actors=roles.to_h do |role|
      [Digest::SHA256.hexdigest(tokens.fetch(role)),{"role"=>role=="otra" ? "contabilidad" : role,
        "location"=>role=="otra" ? "Otra ubicación de ensayo" : "Ensayo fiscal","operator"=>"Prueba "+role}]
    end
    @folio=SecureRandom.uuid
    db.rows("INSERT INTO invoice_requests(id,sale,location,created_at,created_by,rfc,nombre,cp,regimen,uso) VALUES(?,?,?,?,?,?,?,?,?,?)",
      @folio,@sale,"Ensayo fiscal",Time.now.utc.iso8601,"Ensayo",*@receiver)
    db.rows("INSERT INTO invoice_request_documents(request_id,xml_sha) VALUES(?,?)",@folio,ORIGINAL_SHA)
    audit=StringIO.new
    @app=App.new(target,actors,fiscal_audit:audit)
    %w[contabilidad gerencia].each do |role|
      detail=read_web("",tokens.fetch(role))
      check(detail.status==200 && JSON.parse(detail.body).values_at("uuid","estado","acuse_disponible")==[UUID,"cancelado",true],"Solicitud de ensayo sin acuse disponible")
      response=read_web("/acuse",tokens.fetch(role))
      filename='attachment; filename="acuse-cancelacion-'+UUID+'.xml"'
      check(response.status==200 && response["content-type"]=="application/xml" && response["content-disposition"]==filename,"Descarga del acuse para "+role)
      check(response.body.b==@ack && response["content-digest"]=="sha-256=:"+Base64.strict_encode64(Digest::SHA256.digest(@ack))+":","El acuse entregado o su huella difieren del original")
    end
    stamped_response=read_web("/xml",tokens.fetch("contabilidad"))
    check(stamped_response.body.b==@stamped && stamped_response["content-digest"]=="sha-256=:"+Base64.strict_encode64(Digest::SHA256.digest(@stamped))+":","El CFDI entregado o su huella difieren del original")
    [[nil,401],["caja",403],["almacen",403],["otra",409]].each do |role,status|
      response=read_web("/acuse",role && tokens.fetch(role))
      check(response.status==status && !response.body.include?(UUID),"Permisos de descarga incorrectos")
    end
    test_agent_downloads(db,File.dirname(target),tokens,actors,audit)
    db.rows("UPDATE invoice_request_documents SET xml_sha=? WHERE request_id=?","0"*64,@folio)
    denied=read_web("/acuse",tokens.fetch("contabilidad"))
    check(denied.status==409 && !denied.body.include?(UUID),"Se entregó un acuse con el vínculo alterado")
    events=audit.string.lines.map{|line|JSON.parse(line)}
    check(events.count{|event|!event["clave_agente"] && event["accion"]=="facturacion.descargar_acuse" && event["huella_xml"]==ACK_SHA && event["solicitud"]==@folio}==2,"Faltan huellas de descarga autorizada")
    puts JSON.generate(uuid:UUID,estatus_uuid:"202",bytes_acuse:@ack.bytesize,acuse_sha256:ACK_SHA,bytes_timbrados:@stamped.bytesize,
      roles_con_acceso:%w[contabilidad gerencia],descargas_cli_verificadas:2,solicitud_creada_en_copia:true)
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  abort "Uso: ruby test/acuse_cancelacion_pac.rb DIRECTORIO_PRIVADO_DEL_ENSAYO" unless ARGV.size==1
  File.umask(0077)
  Dir.mktmpdir("anaquel-acuse-pac-"){|dir|SandboxCancellationDownload.new.run(ARGV.first,File.join(dir,"copia.sqlite"))}
end
