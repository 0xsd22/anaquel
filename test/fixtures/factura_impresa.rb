require "cgi"
require "base64"
require "nokogiri"

module PrintedInvoiceFixture
  module_function
  def original(sale:,receiver:,seal:,certificate:)
    attr=->(val){CGI.escapeHTML(val)}
    <<~XML
      <c:Comprobante xmlns:c="http://www.sat.gob.mx/cfd/4" Version="4.0" Serie="ENSAYO" Folio="#{attr.call(sale)}" Fecha="2026-11-23T12:01:00" NoCertificado="30001000000500003416" Certificado="#{attr.call(certificate)}" Sello="#{attr.call(seal)}" Moneda="MXN" TipoDeComprobante="I" Exportacion="01" LugarExpedicion="42501" MetodoPago="PUE" FormaPago="03" SubTotal="110.00" Total="120.00">
        <c:Emisor Rfc="EKU9003173C9" Nombre="Emisor de ensayo" RegimenFiscal="601"/>
        <c:Receptor Rfc="#{attr.call(receiver.fetch("rfc"))}" Nombre="#{attr.call(receiver.fetch("nombre"))}" DomicilioFiscalReceptor="#{attr.call(receiver.fetch("cp"))}" RegimenFiscalReceptor="#{attr.call(receiver.fetch("regimen"))}" UsoCFDI="#{attr.call(receiver.fetch("uso"))}"/>
        <c:Conceptos>
          <c:Concepto ClaveProdServ="55101500" ClaveUnidad="H87" ObjetoImp="02" Cantidad="1" Descripcion="Cuaderno &amp; papel" ValorUnitario="62.50" Importe="62.50"><c:Impuestos><c:Traslados><c:Traslado Base="62.50" Impuesto="002" TipoFactor="Tasa" TasaOCuota="0.160000" Importe="10.00"/></c:Traslados></c:Impuestos></c:Concepto>
          <c:Concepto ClaveProdServ="55101500" ClaveUnidad="H87" ObjetoImp="02" Cantidad="1" Descripcion="Libro de ensayo" ValorUnitario="47.50" Importe="47.50"><c:Impuestos><c:Traslados><c:Traslado Base="47.50" Impuesto="002" TipoFactor="Exento"/></c:Traslados></c:Impuestos></c:Concepto>
        </c:Conceptos>
        <c:Impuestos TotalImpuestosTrasladados="10.00"><c:Traslados><c:Traslado Base="62.50" Impuesto="002" TipoFactor="Tasa" TasaOCuota="0.160000" Importe="10.00"/><c:Traslado Base="47.50" Impuesto="002" TipoFactor="Exento"/></c:Traslados></c:Impuestos>
      </c:Comprobante>
    XML
  end
  def stamped(original,uuid:)
    seal=Nokogiri::XML(original).root["Sello"]
    mark=%(<c:Complemento><t:TimbreFiscalDigital xmlns:t="http://www.sat.gob.mx/TimbreFiscalDigital" Version="1.1" UUID="#{CGI.escapeHTML(uuid)}" FechaTimbrado="2026-11-23T12:02:03" RfcProvCertif="SAT970701NN3" SelloCFD="#{CGI.escapeHTML(seal)}" NoCertificadoSAT="30001000000500000001" SelloSAT="#{Base64.strict_encode64("Sello ficticio del PAC")}"/></c:Complemento>)
    original.sub("</c:Comprobante>",mark+"</c:Comprobante>")
  end
end
