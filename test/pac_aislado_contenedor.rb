# Run only in the disposable web container of ensayo_contenedor.rb.
require "base64"
require "json"
require "net/http"
require "openssl"
require "securerandom"

module IsolatedPacFixture
  ISSUER="AAA010101AAA"
  RECEIVER={"rfc"=>"URE180429TM6","nombre"=>"RECEPTOR CORREGIDO DE ENSAYO","cp"=>"86991","regimen"=>"601","uso"=>"G01"}.freeze
  SERIAL="30001000000500003416"
  PREDOMINANT_PAYMENT_FORM="28"
  STATE="/tmp/anaquel-ensayo-pac-aislado.json"
  module_function

  def signed_xml(sale)
    raise "Identificador del ticket ficticio inválido" unless /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/.match?(sale)
    key=OpenSSL::PKey::RSA.new(2048)
    cert=OpenSSL::X509::Certificate.new
    cert.version=2
    cert.serial=SERIAL.unpack1("H*").to_i(16)
    cert.subject=OpenSSL::X509::Name.parse("/CN=Ensayo de red aislada/serialNumber="+ISSUER)
    cert.issuer=cert.subject
    cert.public_key=key.public_key
    cert.not_before=Time.now-60
    cert.not_after=Time.now+3600
    cert.sign(key,OpenSSL::Digest::SHA256.new)
    folio=sale.delete("-").upcase
    fecha=Time.now.getlocal("-06:00").strftime("%Y-%m-%dT%H:%M:%S")
    buyer=RECEIVER
    words=["4.0",folio,fecha,PREDOMINANT_PAYMENT_FORM,SERIAL,"15.00","MXN","15.00","I","01","PUE","86991",ISSUER,"EMISOR FICTICIO","601",
           buyer["rfc"],buyer["nombre"],buyer["cp"],buyer["regimen"],buyer["uso"],"14111514","1","H87","Cuaderno ficticio","15.00","15.00","01"]
    chain="||"+words.join("|")+"||"
    seal=key.sign(OpenSSL::Digest::SHA256.new,chain)
    raise "Firma ficticia incorrecta" unless cert.public_key.verify(OpenSSL::Digest::SHA256.new,seal,chain)
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <cfdi:Comprobante xmlns:cfdi="http://www.sat.gob.mx/cfd/4" Version="4.0" Folio="#{folio}" Fecha="#{fecha}" FormaPago="#{PREDOMINANT_PAYMENT_FORM}" NoCertificado="#{SERIAL}" Certificado="#{Base64.strict_encode64(cert.to_der)}" Sello="#{Base64.strict_encode64(seal)}" SubTotal="15.00" Moneda="MXN" Total="15.00" TipoDeComprobante="I" Exportacion="01" MetodoPago="PUE" LugarExpedicion="86991">
        <cfdi:Emisor Rfc="#{ISSUER}" Nombre="EMISOR FICTICIO" RegimenFiscal="601"/>
        <cfdi:Receptor Rfc="#{buyer['rfc']}" Nombre="#{buyer['nombre']}" DomicilioFiscalReceptor="#{buyer['cp']}" RegimenFiscalReceptor="#{buyer['regimen']}" UsoCFDI="#{buyer['uso']}"/>
        <cfdi:Conceptos><cfdi:Concepto ClaveProdServ="14111514" Cantidad="1" ClaveUnidad="H87" Descripcion="Cuaderno ficticio" ValorUnitario="15.00" Importe="15.00" ObjetoImp="01"/></cfdi:Conceptos>
      </cfdi:Comprobante>
    XML
  end

  def request(path,body=nil,key=nil)
    http=Net::HTTP.new("127.0.0.1",8080,nil)
    http.open_timeout=2
    http.read_timeout=5
    headers={"Authorization"=>"Bearer "+ENV.fetch("TEST_ACCOUNT_TOKEN")}
    route="/api/v1/"+path
    response=if body
      http.post(route,JSON.generate(body),headers.merge("Content-Type"=>"application/json","Idempotency-Key"=>key))
    else
      http.get(route,headers)
    end
    raise "Falló la operación HTTP de ensayo (#{response.code})" unless response.code=="200"
    JSON.parse(response.body)
  end

  # A recovery may hold a short lease while staff refresh these read-only views.
  def uncertain_record
    deadline=Process.clock_gettime(Process::CLOCK_MONOTONIC)+8
    loop do
      record=yield
      return record unless record["estado"]=="timbrado_pendiente"
      raise "No finalizó la consulta al PAC aislado" if Process.clock_gettime(Process::CLOCK_MONOTONIC)>=deadline
      sleep 0.1
    end
  end

  def run(mode)
    member=request("sesion")
    unless ENV["ANAQUEL_FACTURA_ENSAYO"]=="1" && member.values_at("role","location")==["contabilidad","Prueba local"]
      raise "Se requiere la cuenta contable de ensayo"
    end
    case mode
    when "preparar"
      page=request("facturacion/solicitudes?estado=pendientes")
      raise "Se requiere una única solicitud sintética" unless page.fetch("filas").size==1 && !page.fetch("siguiente")
      folio=page.fetch("filas").first.fetch("folio")
      detail=request("facturacion/solicitudes/"+folio)
      raise "Solicitud de ensayo incorrecta" unless detail.values_at("receptor","total","estado","preparacion_habilitada")==[RECEIVER,1500,"pendiente",true]
      sale=detail.fetch("venta")
      body={"folio"=>folio,"xml_base64"=>Base64.strict_encode64(signed_xml(sale))}
      key=SecureRandom.uuid
      File.open(STATE,File::WRONLY|File::CREAT|File::EXCL,0600){|file|file.write(JSON.generate("venta"=>sale,"body"=>body,"key"=>key))}
      prepared=request("facturacion/solicitudes/preparar",body,key)
      raise "No se admitió el XML ficticio" unless prepared.values_at("folio","venta","total","estado","uuid")==[folio,sale,1500,"preparado",nil]
    when "verificar"
      state=JSON.parse(File.binread(STATE))
      body=state.fetch("body")
      folio=body.fetch("folio")
      sale=state.fetch("venta")
      [state.fetch("key"),SecureRandom.uuid].each do |key|
        after=request("facturacion/solicitudes/preparar",body,key)
        raise "La repetición perdió la solicitud original" unless after.values_at("folio","venta","total","uuid")==[folio,sale,1500,nil]
      end
      listing=uncertain_record do
        rows=request("facturacion/solicitudes?estado=en_proceso").fetch("filas")
        raise "Solicitud duplicada o ausente en contabilidad" unless rows.size==1
        rows.first
      end
      raise "La bandeja de contabilidad perdió el seguimiento" unless listing.values_at("folio","venta","estado")==[folio,sale,"timbrado_por_verificar"]
      detail=uncertain_record { request("facturacion/solicitudes/"+folio) }
      raise "Estado fiscal o comprobante inesperado" unless detail.values_at("estado","uuid","documento_disponible","receptor")==["timbrado_por_verificar",nil,false,RECEIVER]
      nested=uncertain_record do
        ticket=request("facturacion/tickets/"+sale)
        raise "El importe del ticket cambió" unless ticket.values_at("venta","total")==[sale,1500]
        ticket.fetch("solicitud")
      end
      raise "El ticket no conserva su solicitud" unless nested.values_at("folio","estado","uuid")==[folio,"timbrado_por_verificar",nil]
    else
      raise "Acción de ensayo desconocida"
    end
  end
end

IsolatedPacFixture.run(ARGV.fetch(0)) if $PROGRAM_NAME==__FILE__
