require "open3"
require_relative "worker"
require_relative "../store"

# This fixture accepts the exact SAT public testing kit, never arbitrary keys or XML.
class SatPublicFixture
  KIT_SHA = "23563077528c1fefcf5d57ad5e2eed9fa51956fe821c97a5d4c54f32f2ebeb8a"
  ISSUER = "EKU9003173C9"
  RECIPIENT = "URE180429TM6"
  SERIAL = "30001000000500003416"
  TITLE = "Libro sintetico para pruebas"
  attr_reader :cert

  def initialize(kit)
    @kit = kit
    raise "Paquete de prueba SAT incorrecto" unless Digest::SHA256.file(kit).hexdigest == KIT_SHA
    stem = "*CSD_Sucursal_1_EKU9003173C9_20230517_223850"
    @cert = OpenSSL::X509::Certificate.new(member(stem + ".cer"))
    actual_serial = [@cert.serial.to_i.to_s(16)].pack("H*")
    raise "Certificado ajeno al ensayo" unless actual_serial == SERIAL && @cert.subject.to_s.include?(ISSUER)
    raise "Certificado de ensayo fuera de vigencia" unless Time.now.utc.between?(@cert.not_before, @cert.not_after)
    @encrypted = member(stem + ".key")
    pem = "-----BEGIN ENCRYPTED PRIVATE KEY-----\n" + Base64.encode64(@encrypted) + "-----END ENCRYPTED PRIVATE KEY-----\n"
    @password = member("*Contrase*.txt").b.strip.split(/\s+/).last
    @key = OpenSSL::PKey.read(pem, @password)
    raise "El sello de ensayo no coincide" unless @cert.check_private_key(@key)
  end

  def member(name)
    bytes, _, status = Open3.capture3("/usr/bin/unzip", "-p", @kit, name)
    raise "Falta archivo de prueba SAT" unless status.success? && !bytes.empty?
    bytes
  end

  def cancellation_fields
    {"csdCer" => Base64.strict_encode64(@cert.to_der), "csdKey" => Base64.strict_encode64(@encrypted), "csdPassword" => @password}
  end

  def synthetic_sale(db)
    store = Store.new(db, {"operator" => "ensayo-pac", "location" => "Ensayo fiscal", "role" => "gerencia"})
    book = store.write("catalogo/alta", "ensayo-pac-catalogo", {"code" => "ENSAYO-PAC", "title" => TITLE, "author" => "Pruebas", "price" => 12000}).fetch("id")
    store.write("inventario/documentos", "ensayo-pac-stock", {"kind" => "recepcion", "reason" => "Ensayo", "reference" => "ENSAYO", "lines" => [{"book" => book, "quantity" => 1}]})
    shift = store.write("turnos/abrir", "ensayo-pac-turno", {"opening" => 0}).fetch("turno").fetch("id")
    store.write("ventas", "ensayo-pac-venta", {"shift" => shift, "items" => [{"book" => book, "price" => 12000, "quantity" => 1}], "payments" => {"efectivo" => 12000}})
  end

  def cadena(xslt, bytes)
    text, _, status = Open3.capture3("/usr/bin/xsltproc", "--nonet", xslt, "-", stdin_data: bytes)
    raise "Falló la transformación de cadena del SAT" unless status.success? && text.start_with?("||4.0|") && text.end_with?("||")
    text
  end

  def signed_xml(sale, xslt)
    ENV["TZ"] = "America/Mexico_City"
    fecha = Time.iso8601(sale.fetch("at")).getlocal.strftime("%Y-%m-%dT%H:%M:%S")
    folio = sale.fetch("id").delete("-").upcase
    raise "Identificador de venta inválido" unless folio.match?(/\A[A-F0-9]{32}\z/)
    xml = Nokogiri::XML(<<~XML) { |o| o.strict.nonet }
      <cfdi:Comprobante xmlns:cfdi="http://www.sat.gob.mx/cfd/4" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="http://www.sat.gob.mx/cfd/4 http://www.sat.gob.mx/sitio_internet/cfd/4/cfdv40.xsd" Version="4.0" Serie="ENSAYO" Folio="#{folio}" Fecha="#{fecha}" Sello="pendiente" FormaPago="01" NoCertificado="#{SERIAL}" Certificado="#{Base64.strict_encode64(@cert.to_der)}" SubTotal="120.00" Moneda="MXN" Total="120.00" TipoDeComprobante="I" Exportacion="01" MetodoPago="PUE" LugarExpedicion="42501">
        <cfdi:Emisor Rfc="#{ISSUER}" Nombre="ESCUELA KEMPER URGATE" RegimenFiscal="601"/>
        <cfdi:Receptor Rfc="#{RECIPIENT}" Nombre="UNIVERSIDAD ROBOTICA ESPAÑOLA" DomicilioFiscalReceptor="86991" RegimenFiscalReceptor="601" UsoCFDI="G01"/>
        <cfdi:Conceptos><cfdi:Concepto ClaveProdServ="55101500" Cantidad="1" ClaveUnidad="H87" Descripcion="#{TITLE}" ValorUnitario="120.00" Importe="120.00" ObjetoImp="02">
          <cfdi:Impuestos><cfdi:Traslados><cfdi:Traslado Base="120.00" Impuesto="002" TipoFactor="Exento"/></cfdi:Traslados></cfdi:Impuestos>
        </cfdi:Concepto></cfdi:Conceptos>
        <cfdi:Impuestos><cfdi:Traslados><cfdi:Traslado Base="120.00" Impuesto="002" TipoFactor="Exento"/></cfdi:Traslados></cfdi:Impuestos>
      </cfdi:Comprobante>
    XML
    seal(xml,xslt)
  end

  def seal(xml,xslt)
    original = cadena(xslt, xml.to_xml(encoding: "UTF-8"))
    signature = @key.sign(OpenSSL::Digest::SHA256.new, original)
    xml.root["Sello"] = Base64.strict_encode64(signature)
    final = xml.to_xml(encoding: "UTF-8")
    raise "No se pudo verificar el sello" unless @cert.public_key.verify(OpenSSL::Digest::SHA256.new, signature, cadena(xslt, final))
    final
  end

  def self.public_login(html)
    doc = Nokogiri::HTML(File.binread(html))
    labels = doc.xpath("//li").map { |item| item.text.strip }
    fields = ["Usuario", "Contraseña"].map do |label|
      matches = labels.map { |text| /\A#{label}:\s*(\S+)\s*\z/i.match(text)&.[](1) }.compact
      raise "Datos públicos de ensayo no identificados" unless matches.uniq.size == 1
      matches.first
    end
    fields
  end
end

if __FILE__ == $PROGRAM_NAME
  File.umask(0077)
  command, work, kit = ARGV
  abort "Uso: ensayo_pac.rb preparar|timbrar|consultar|cancelar CARPETA_PRIVADA ZIP_SAT" unless %w[preparar timbrar consultar cancelar].include?(command) && work && kit
  begin
    fixture = SatPublicFixture.new(kit)
    manifest = JSON.parse(File.read(File.join(work, "xslt", "transform.json")))
    xslt = File.join(work, "xslt", manifest.fetch("raiz"))
    db = Database.new(File.join(work, "venta-ensayo.sqlite"))
    db.setup
    sale = fixture.synthetic_sale(db)
    soap = if command != "preparar"
      Fiscal::TestSoap.new(*SatPublicFixture.public_login(File.join(work, "timbrado-doc.html")))
    end
    worker = Fiscal::Worker.new(db, Fiscal::TestPac.new(soap, cancellation_fields: fixture.cancellation_fields), SatPublicFixture::ISSUER, SatPublicFixture::RECIPIENT)
    worker.setup
    id = sale.fetch("id")
    result = worker.register(id, fixture.signed_xml(sale, xslt))
    case command
    when "timbrar" then result = worker.stamp(id)
    when "consultar" then result = worker.status(id)
    when "cancelar" then result = worker.cancel(id, "02")
    end
    puts JSON.generate(result.merge("operacion" => command, "importe_centavos" => sale.fetch("total"), "sello_verificado" => true, "acuse_guardado" => !worker.record(id)["ack_b64"].nil?))
  rescue Fiscal::ContractError, Fiscal::ProviderError => e
    warn e.message
    exit 1
  rescue StandardError => e
    # External XML, encrypted keys and credentials must never appear in diagnostic output.
    warn "Ensayo detenido (#{e.class}, #{e.backtrace.first.to_s.split("/").last.split(":in").first})"
    exit 1
  ensure
    db.close if db
  end
end
