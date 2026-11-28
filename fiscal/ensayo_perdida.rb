require_relative "ensayo_pac"

# The service has acknowledged stamping. Lose its response before the worker sees it.
class DropStampResponse < Fiscal::TestSoap
  class InjectedTimeout < Net::ReadTimeout; end
  def call(operation, params)
    raise Fiscal::ContractError,"Se esperaba un único timbrado" unless operation == "timbrar"
    result = super
    pac = Fiscal::TestPac.new(self)
    rows = result.xpath("./*[local-name()='resultados']")
    raise Fiscal::ProviderError,pac.status(result) unless pac.status(result) == 200
    raise Fiscal::ContractError,"El PAC no confirmó la partida" unless rows.size == 1 && pac.status(rows.first) == 200
    raise InjectedTimeout
  end
end

if __FILE__ == $PROGRAM_NAME
  File.umask(0077)
  command, work, kit = ARGV
  abort "Uso: ensayo_perdida.rb perder|recuperar CARPETA_ENSAYO ZIP_SAT" unless %w[perder recuperar].include?(command) && work && kit
  begin
    fixture = SatPublicFixture.new(kit)
    manifest = JSON.parse(File.read(File.join(work, "xslt", "transform.json")))
    xslt = File.join(work, "xslt", manifest.fetch("raiz"))
    lock = File.open(File.join(work,"respuesta-perdida.lock"), File::RDWR | File::CREAT, 0600)
    raise "Ensayo en curso" unless lock.flock(File::LOCK_EX | File::LOCK_NB)
    trial_path = File.join(work, "respuesta-perdida.sqlite")
    raise "Falta el envío de ensayo" if command == "recuperar" && !File.file?(trial_path)
    db = Database.new(trial_path)
    db.setup
    sale = fixture.synthetic_sale(db)
    id = sale.fetch("id")
    args = SatPublicFixture.public_login(File.join(work, "timbrado-doc.html"))
    soap = (command == "perder" ? DropStampResponse : Fiscal::TestSoap).new(*args)
    pac = Fiscal::TestPac.new(soap)
    worker = Fiscal::Worker.new(db,pac,SatPublicFixture::ISSUER,SatPublicFixture::RECIPIENT)
    worker.setup
    original = fixture.signed_xml(sale, xslt)
    worker.register(id, original)
    sends = -> { db.one("SELECT COUNT(*) AS n FROM fiscal_test_events WHERE sale=? AND operation='timbrar' AND result='envio'",id).fetch("n") }
    if command == "perder"
      raise Fiscal::ContractError,"El envío único ya se intentó. Continúe con recuperar" unless sends.call.zero?
      begin
        worker.stamp(id)
        raise Fiscal::ContractError,"La respuesta llegó al trabajador"
      rescue DropStampResponse::InjectedTimeout
        row = worker.record(id)
        raise Fiscal::ContractError,"El trabajador recibió el comprobante" unless row["state"] == "timbrado_por_verificar" && !row["uuid"] && !row["stamped_b64"]
        puts JSON.generate(envios:sends.call,acuse_pac_observado:true,respuesta_descartada:true,estado:row["state"],uuid_guardado:false,xml_timbrado_guardado:false)
      end
    else
      raise Fiscal::ContractError,"Se esperaba un intento de timbrado" unless sends.call == 1
      state = worker.stamp(id,recover_only:true)
      root = worker.document(original)
      filters = {"emisorRFC"=>SatPublicFixture::ISSUER, "receptorRFC"=>SatPublicFixture::RECIPIENT, "serie"=>root["Serie"], "folio"=>root["Folio"], "limit"=>"2"}
      found = soap.call("buscar",{"parametros"=>filters})
      raise Fiscal::ProviderError,pac.status(found) unless pac.status(found) == 200
      matches = found.xpath("./*[local-name()='cfdis']")
      verified = matches.size == 1 && %w[emisorRFC receptorRFC serie folio].all? { |field| pac.field(matches.first,field) == filters[field] } &&
        pac.field(matches.first,"selloDigital") == root["Sello"] && pac.field(matches.first,"uuid").to_s.upcase == state["uuid"]
      raise Fiscal::ContractError,"La búsqueda del PAC todavía no confirma un único UUID y sello" unless verified
      row = worker.record(id)
      stamped = Base64.strict_decode64(row.fetch("stamped_b64"))
      valid_signature = fixture.cert.public_key.verify(OpenSSL::Digest::SHA256.new, Base64.strict_decode64(root["Sello"]), fixture.cadena(xslt,stamped))
      raise Fiscal::ContractError,"La firma no cubre el contenido recuperado" unless valid_signature
      puts JSON.generate(envios:sends.call,estado:state["state"],uuid:state["uuid"],original_sha:row["xml_sha"],xml_timbrado_bytes:stamped.bytesize,coincidencias_pac:matches.size,sello_cotejado:true)
    end
  rescue Fiscal::ContractError, Fiscal::ProviderError => e
    warn e.message
    exit 1
  rescue StandardError => e
    warn "Ensayo detenido (#{e.class}, #{e.backtrace.first.to_s.split("/").last.split(":in").first})"
    exit 1
  ensure
    db.close if db
    lock.close if lock
  end
end
