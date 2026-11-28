require_relative "ensayo_pac"

if __FILE__ == $PROGRAM_NAME
  File.umask(0077)
  command, work, kit = ARGV
  abort "Uso: ensayo_timeout.rb comprobar CARPETA_ENSAYO ZIP_SAT" unless command == "comprobar" && work && kit
  begin
    fixture = SatPublicFixture.new(kit)
    # Open the existing rehearsal database read-only; no new checkout or PAC write.
    require "sqlite3"
    db = SQLite3::Database.new(File.join(work, "venta-ensayo.sqlite"), readonly: true)
    db.results_as_hash = true
    rows = db.execute("SELECT s.id,s.at,f.original_b64,f.stamped_b64,f.xml_sha,f.uuid FROM sales s JOIN fiscal_test_invoices f ON s.id=f.sale")
    raise "Se requiere una única venta timbrada" unless rows.size == 1 && rows.first["uuid"]
    row = rows.first
    original = Base64.strict_decode64(row.fetch("original_b64"))
    manifest = JSON.parse(File.read(File.join(work, "xslt", "transform.json")))
    expected = fixture.signed_xml(row, File.join(work, "xslt", manifest.fetch("raiz")))
    raise "Origen del comprobante ajeno al ensayo" unless original == expected.b && Digest::SHA256.hexdigest(original) == row.fetch("xml_sha")
    soap = Fiscal::TestSoap.new(*SatPublicFixture.public_login(File.join(work, "timbrado-doc.html")))
    pac = Fiscal::TestPac.new(soap)
    returned = soap.call("getEstatusCFDI", {"cfdi"=>Base64.strict_encode64(original)})
    code = pac.status(returned)
    payload = %w[uuid cfdiTimbrado selloSAT certificadoSAT fechaTimbrado].to_h { |name| [name,!pac.field(returned,name).to_s.strip.empty?] }
    message = pac.field(returned,"mensaje").to_s
    terms = %w[registrado certificado timbrado previamente cancelado].select { |term| message.match?(/\b#{term}\b/i) }
    puts JSON.generate(codigo_pac:code,campos_presentes:payload,terminos_diagnostico:terms)
    raise Fiscal::ProviderError,code unless [202,307].include?(code) && payload["uuid"] && payload["cfdiTimbrado"]
    uuid, bytes = pac.stamped_document(returned)
    validated = Fiscal::Worker.new(nil, nil, SatPublicFixture::ISSUER, SatPublicFixture::RECIPIENT)
    root = validated.document(bytes)
    stamps = root.xpath("./c:Complemento/t:TimbreFiscalDigital", "c"=>Fiscal::Worker::CFDI, "t"=>Fiscal::Worker::TFD)
    raise "XML recuperado incompatible" unless uuid == row.fetch("uuid") && stamps.size == 1 && stamps.first["UUID"].to_s.upcase == uuid && stamps.first["SelloCFD"] == validated.document(original)["Sello"] && root["Sello"] == stamps.first["SelloCFD"]
    puts JSON.generate(operacion:"getEstatusCFDI", uuid_coincide:true, sello_coincide:true, xml_identico:bytes == Base64.strict_decode64(row.fetch("stamped_b64")))
  rescue Fiscal::ContractError, Fiscal::ProviderError => e
    warn e.message
    exit 1
  rescue StandardError => e
    warn "Ensayo detenido (#{e.class}, #{e.backtrace.first.to_s.split("/").last.split(":in").first})"
    exit 1
  ensure
    db.close if db
  end
end
