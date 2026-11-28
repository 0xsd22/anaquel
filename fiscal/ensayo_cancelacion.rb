require_relative "ensayo_pac"

class DirectCancellation
  def initialize(worker, db, pac, soap, fixture, sale, directory)
    @worker,@db,@pac,@soap,@fixture,@sale,@dir = worker,db,pac,soap,fixture,sale,directory
  end

  def read_state(detail:false)
    row=@worker.record(@sale)
    additional={}
    if detail
      result=@worker.status(@sale)
      remote=result["estado_pac"]
      additional["consulta_transaccion"]=result["codigo_consulta_cancelacion"]
      uuid,bytes,state=@pac.recover(Base64.strict_decode64(row.fetch("original_b64")))
      raise Fiscal::ContractError,"Otro timbre en la consulta de estado" unless uuid==row["uuid"] && @worker.document(bytes)["Sello"]==@worker.document(Base64.strict_decode64(row["original_b64"]))["Sello"]
      additional["estado_por_original"]=state
    else
      remote=@pac.certificate_status(row.fetch("uuid"),SatPublicFixture::ISSUER)
    end
    @db.transaction do
      if remote=="cancelado"
        @db.rows("UPDATE fiscal_test_invoices SET state='cancelado' WHERE sale=?",@sale)
      end
      @worker.note(@sale,"consultar_directo",remote)
      {"estado_pac"=>remote,"estado_local"=>@worker.record(@sale)["state"],"acuse_guardado"=>!@worker.record(@sale)["ack_b64"].nil?}.merge(additional)
    end
  end

  def params(uuid)
    csd=@fixture.cancellation_fields
    {"rfcEmisor"=>SatPublicFixture::ISSUER,"uuids"=>uuid+"|02|","derCertCSD"=>csd.fetch("csdCer"),
     "derKeyCSD"=>csd.fetch("csdKey"),"contrasenaCSD"=>csd.fetch("csdPassword")}
  end

  def request
    # The original asynchronous operation explicitly rejected this UUID. Recheck both services.
    current=@worker.status(@sale)
    unless current["estado_pac"]=="vigente" && current["codigo_consulta_cancelacion"]==702
      raise Fiscal::ContractError,"El PAC no confirma vigente y sin transacción asíncrona"
    end
    uuid=@db.transaction do
      row=@worker.record(@sale,true)
      sent=@db.one("SELECT id FROM fiscal_test_events WHERE sale=? AND operation='cancelar_directo' AND result='envio'",@sale)
      raise Fiscal::ContractError,"La solicitud directa ya se intentó. Continúe con consultar" if sent
      rejected=@db.one("SELECT id FROM fiscal_test_events WHERE sale=? AND operation='cancelar' AND result='611'",@sale)
      raise Fiscal::ContractError,"Falta rechazo previo del ensayo" unless rejected && row["state"]=="cancelacion_no_registrada" && row["reason"]=="02" && !row["transaction_id"]
      @worker.note(@sale,"cancelar_directo","envio")
      @db.rows("UPDATE fiscal_test_invoices SET state='cancelacion_directa_por_verificar' WHERE sale=?",@sale)
      row.fetch("uuid")
    end
    send_cancellation(uuid,"cancelar_directo")
  end

  def complete
    uuid=@db.transaction do
      row=@worker.record(@sale,true)
      events=@db.rows("SELECT operation,result,at FROM fiscal_test_events WHERE sale=? AND operation IN ('cancelar_directo','completar_directo') ORDER BY at",@sale)
      exact=events.map { |e| [e["operation"],e["result"]] }==[["cancelar_directo","envio"],["cancelar_directo","Código PAC 211"]]
      raise Fiscal::ContractError,"Se requiere un solo envío previo con respuesta 211 y sin seguimiento enviado" unless exact
      raise Fiscal::ContractError,"El PAC requiere cinco minutos desde el código 211" unless Time.now.utc-Time.iso8601(events.last["at"])>=300
      raise Fiscal::ContractError,"La cancelación pendiente ha cambiado" unless row["state"]=="cancelacion_en_proceso" && row["reason"]=="02" && !row["replacement"] && !row["transaction_id"] && !row["ack_b64"]
      original=Base64.strict_decode64(row.fetch("original_b64"))
      source=@worker.document(original)
      stamped=@worker.document(Base64.strict_decode64(row.fetch("stamped_b64")))
      marks=stamped.xpath("./c:Complemento/t:TimbreFiscalDigital","c"=>Fiscal::Worker::CFDI,"t"=>Fiscal::Worker::TFD)
      valid=Digest::SHA256.hexdigest(original)==row["xml_sha"] && marks.size==1 && marks.first["UUID"].to_s.upcase==row["uuid"] && marks.first["SelloCFD"]==source["Sello"] && stamped["Sello"]==source["Sello"]
      raise Fiscal::ContractError,"El timbre y el XML original no corresponden al expediente" unless valid
      @worker.note(@sale,"completar_directo","envio")
      row.fetch("uuid")
    end
    send_cancellation(uuid,"completar_directo")
  end

  def send_cancellation(uuid,operation)
    result=@soap.call("cancelar",params(uuid))
    code=@pac.status(result)
    if ![200,211].include?(code)
      # Keep only ordinary diagnostic vocabulary. Neither supplied values nor unknown strings can pass.
      vocabulary=%w[el la los las un una se requiere requieren recibido recibidos es son fue ha ha sido al de del para con por en sin y o no
        campo campos parametro parámetros parametros parámetro valor datos entrada operación solicitud comprobante cancelar cancelacion cancelación
        usuario cuenta permiso autorizado password contraseña certificado certificados csd sello llave privada formato vacío vacio vacía vacia faltante
        falta obligatorio obligatorios válido valido inválido invalido incorrecto incorrectos incompletos corresponde esperado esperados
        identificador folio folios fiscal uuid uuids motivo sustitución emisor receptor rfc rfcemisor correo email emailnotifica
        dercertcsd derkeycsd contrasenacsd csdcer csdkey csdpassword servidor pruebas documento]
      words=@pac.field(result,"mensaje").to_s.downcase.scan(/[[:alpha:]]+/).first(120)
      selected=words.map { |word| vocabulary.include?(word) ? word : "…" }.join(" ").gsub(/(?:… )+…/,"…")
      File.write(File.join(@dir,"diagnostico-cancelacion-directa.txt"),"#{code} #{selected}\n")
    end
    # This operation's WSDL declares acuseSat as base64Binary.
    encoded=@pac.field(result,"acuseSat").to_s.gsub(/\s+/,"")
    receipt=Base64.strict_decode64(encoded) unless encoded.empty?
    if receipt
      # Retain the PAC receipt outside the repository even if its structure is unfamiliar.
      File.binwrite(File.join(@dir,"acuse-cancelacion-directa.xml"),receipt)
      xml=@soap.xml(receipt)
      ids=xml.xpath("//*[local-name()='UUID']").map { |element| element.text.strip.upcase }
      ids+=xml.xpath("//@*[local-name()='UUID']").map { |a| a.value.upcase }
      raise Fiscal::ContractError,"Acuse directo sin el UUID esperado" unless ids.include?(uuid)
    end
    # Log only explicit PAC status and known diagnostic field names, never a payload.
    error=Fiscal::ProviderError.new(code,@pac.field(result,"mensaje"))
    @db.transaction do
      @worker.note(@sale,operation,error.message)
      next_state={200=>"cancelacion_directa_solicitada",211=>"cancelacion_en_proceso",204=>"cancelacion_rechazada",213=>"cancelacion_rechazada"}[code]
      @db.rows("UPDATE fiscal_test_invoices SET state=COALESCE(?,state),ack_b64=COALESCE(?,ack_b64) WHERE sale=?",next_state,receipt && Base64.strict_encode64(receipt),@sale)
    end
    observation=read_state
    puts JSON.generate(observation.merge("codigo_pac"=>code,"diagnostico"=>error.message,"acuse_bytes"=>receipt.to_s.bytesize))
    raise Fiscal::ProviderError.new(code,@pac.field(result,"mensaje")) unless [200,211].include?(code)
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  command,work,kit=ARGV
  abort "Uso: ensayo_cancelacion.rb contrato|solicitar|consultar|completar CARPETA_PRIVADA ZIP_SAT" unless %w[contrato solicitar consultar completar].include?(command) && work && kit
  begin
    fixture=SatPublicFixture.new(kit)
    path=File.join(work,"venta-ensayo.sqlite")
    raise Fiscal::ContractError,"Falta la venta de ensayo existente" unless File.file?(path)
    db=Database.new(path)
    sales=db.rows("SELECT s.id,s.at,f.original_b64,f.xml_sha,f.uuid FROM sales s JOIN fiscal_test_invoices f ON s.id=f.sale")
    raise Fiscal::ContractError,"Se esperaba un solo CFDI de pruebas timbrado" unless sales.size==1 && sales.first["uuid"].to_s.match?(Fiscal::TestPac::UUID)
    row=sales.first
    original=Base64.strict_decode64(row.fetch("original_b64"))
    manifest=JSON.parse(File.read(File.join(work,"xslt","transform.json")))
    xslt=File.join(work,"xslt",manifest.fetch("raiz"))
    raise Fiscal::ContractError,"La venta no coincide con el ensayo sintético" unless fixture.signed_xml(row,xslt).b==original && Digest::SHA256.hexdigest(original)==row["xml_sha"]
    soap=Fiscal::TestSoap.new(*SatPublicFixture.public_login(File.join(work,"timbrado-doc.html")))
    pac=Fiscal::TestPac.new(soap)
    worker=Fiscal::Worker.new(db,pac,SatPublicFixture::ISSUER,SatPublicFixture::RECIPIENT)
    drill=DirectCancellation.new(worker,db,pac,soap,fixture,row["id"],work)
    case command
    when "contrato"
      wsdl=soap.xml(File.binread(File.join(work,"cancelacion.wsdl")))
      body,action=soap.envelope(wsdl,"cancelar",drill.params(row["uuid"]))
      wrapper=soap.xml(body).at_xpath("/e:Envelope/e:Body/*",Fiscal::TestSoap::NS)
      puts JSON.generate(accion:action,campos:wrapper.element_children.map(&:name),motivo_02:wrapper.element_children.find { |n| n.name=="uuids" }.text==row["uuid"]+"|02|")
    when "consultar" then puts JSON.generate(drill.read_state(detail:true))
    when "solicitar" then drill.request
    when "completar" then drill.complete
    end
  rescue Fiscal::ProviderError,Fiscal::ContractError=>e
    warn e.message
    exit 1
  rescue StandardError=>e
    warn "Ensayo detenido (#{e.class}, #{e.backtrace.first.to_s.split("/").last.split(":in").first})"
    exit 1
  ensure
    db.close if db
  end
end
