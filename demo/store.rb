require "cgi"
require_relative "../store"
require_relative "../fiscal/cola"

# Only DemoServer constructs this class. Production validation and PAC code
# remain untouched. Outputs use a demo namespace and are never valid CFDIs.
class DemoStore < Store
  def authorize_invoice_generation!
    allow("gerencia","contabilidad")
  end

  def invoice_generation_enabled?(row)
    row.fetch("estado")=="pendiente"
  end

  def invoice_request_detail(folio)
    super.merge("preparacion_habilitada"=>false,"simulacion"=>true)
  end

  def generate_invoice_request(body,replay:false)
    allow("gerencia","contabilidad")
    raise Invalid,"Indique folio y revisión" unless body.keys.sort==%w[folio revision]
    request=locked_invoice_request(body.fetch("folio"))
    revision=db.one("SELECT revision FROM invoice_request_revisions WHERE request_id=?",request.fetch("id"))
    raise Invalid,"La solicitud cambió. Vuelva a abrirla." unless body["revision"]==(revision ? revision.fetch("revision") : 1)
    existing=db.one("SELECT 1 FROM invoice_request_documents WHERE request_id=?",request.fetch("id"))
    return invoice_request_summary(request.fetch("id")) if existing
    sale=invoice_sale(request.fetch("sale"))
    uuid=SecureRandom.uuid
    xml=<<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <demostracion xmlns="urn:anaquel:demo" sin_validez_fiscal="true">
        <aviso>SIMULACIÓN. No es un CFDI. No se envió al SAT ni a un PAC.</aviso>
        <folio>#{CGI.escapeHTML(request.fetch("id"))}</folio>
        <identificador>#{uuid}</identificador>
        <receptor>#{CGI.escapeHTML(request.fetch("nombre"))}</receptor>
        <total_centavos>#{sale.fetch("total")}</total_centavos>
      </demostracion>
    XML
    sha=Digest::SHA256.hexdigest(xml);encoded=Base64.strict_encode64(xml)
    db.rows("INSERT INTO fiscal_test_invoices(sale,xml_sha,original_b64,state,uuid,stamped_b64) VALUES(?,?,?,'timbrado',?,?)",sale.fetch("id"),sha,encoded,uuid,encoded)
    db.rows("INSERT INTO invoice_request_documents(request_id,xml_sha) VALUES(?,?)",request.fetch("id"),sha)
    invoice_request_summary(request.fetch("id"))
  end

  def invoice_request_print(folio)
    allow("gerencia","contabilidad")
    row=invoice_request_summary(folio)
    artifact=invoice_request_xml(folio)
    title="Anaquel · Comprobante de demostración"
    html=<<~HTML
      <!doctype html><html lang="es-MX"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>#{title}</title><link rel="stylesheet" href="/guia.css"></head>
      <body><main><h1>#{title}</h1><h2>SIMULACIÓN · SIN VALIDEZ FISCAL</h2>
      <p>No es un CFDI. No se envió al SAT ni a un proveedor de timbrado.</p>
      <p>Folio: #{CGI.escapeHTML(folio)}</p><p>Venta: #{CGI.escapeHTML(row.fetch("venta"))}</p>
      <p>Total: $#{format('%.2f',row.fetch("total")/100.0)} MXN</p><p>Utiliza la opción de imprimir de tu navegador para guardar un PDF.</p></main></body></html>
    HTML
    {html:html,uuid:artifact.fetch(:uuid),sha256:Digest::SHA256.hexdigest(html)}
  end
end
