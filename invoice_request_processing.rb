require "base64"

module InvoiceRequestProcessing
  XML_BYTES_LIMIT = 512 * 1024
  XML_BASE64_LIMIT = ((XML_BYTES_LIMIT + 2) / 3) * 4

  def self.setup(db)
    return unless ENV["ANAQUEL_FACTURA_ENSAYO"] == "1"
    require_relative "fiscal/cola"
    Fiscal::Queue.new(db,nil).setup
  end

  # Web boot already owns the core schema transaction.
  def self.setup_schema(db)
    require_relative "fiscal/cola"
    Fiscal::Queue.setup_schema(db)
  end

  def authorize_invoice_preparation!
    allow("gerencia", "contabilidad")
    raise Forbidden unless ENV["ANAQUEL_FACTURA_ENSAYO"] == "1"
    if %w[SF_TEST_ISSUER SF_TEST_RECIPIENT].any? { |name| ENV[name].to_s.strip.empty? }
      raise Invalid, "Configure el emisor y receptor del ensayo fiscal"
    end
  end

  def prepare_invoice_request(body)
    authorize_invoice_preparation!
    unless body.keys.sort == %w[folio xml_base64] && body["folio"].is_a?(String) && body["folio"].bytesize.between?(1, 100)
      raise Invalid, "Indique el folio de la solicitud y el XML sellado"
    end
    request = locked_invoice_request(body.fetch("folio"))
    require_relative "fiscal/cola"
    bytes = decode_invoice_attachment(body["xml_base64"])
    register_invoice_xml(request, bytes)
    invoice_request_summary(request.fetch("id"))
  end

  def locked_invoice_request(folio)
    query = <<~SQL
      SELECT r.* FROM invoice_requests r
      WHERE r.id=? AND r.location=? AND EXISTS (
        SELECT 1 FROM sales s JOIN shifts t ON s.shift=t.id WHERE s.id=r.sale AND t.location=r.location
      )
    SQL
    db.one(query + db.lock, folio, location) || raise(Invalid,"Solicitud de factura no encontrada")
  end
  private :locked_invoice_request

  def authorize_invoice_generation!
    authorize_invoice_preparation!
    require_relative "fiscal/firma_ensayo"
    raise Invalid,"La generación de facturas de ensayo no está configurada." unless Fiscal::SandboxSigner.configured?
  end

  def generate_invoice_request(body,replay:false)
    authorize_invoice_generation!
    unless body.keys.sort==%w[folio revision] && invoice_uuid?(body["folio"])
      raise Invalid,"Indique el folio y la revisión de la solicitud"
    end
    expected=integer(body["revision"],1)
    request=locked_invoice_request(body.fetch("folio"))
    sale=request.fetch("sale")
    db.one("SELECT id FROM sales WHERE id=?"+db.lock,sale)
    revision=db.one("SELECT revision FROM invoice_request_revisions WHERE request_id=?",request.fetch("id"))
    raise Invalid,"La solicitud cambió. Vuelva a consultar los datos fiscales." unless expected==(revision ? revision.fetch("revision") : 1)

    proof=db.one("SELECT xml_sha FROM invoice_request_documents WHERE request_id=?",request.fetch("id"))
    original=db.one("SELECT xml_sha,original_b64,state FROM fiscal_test_invoices WHERE sale=?"+db.lock,sale)
    if original || proof
      unless proof && original && proof.fetch("xml_sha")==original.fetch("xml_sha") &&
          Digest::SHA256.hexdigest(decode_invoice_attachment(original.fetch("original_b64")))==proof.fetch("xml_sha")
        raise Invalid,"Hay un XML previo sin vínculo comprobado con esta solicitud. Revise el original en Facturación."
      end
      return invoice_request_summary(request.fetch("id")) if replay || original.fetch("state")!="revisar_pago"
    end
    raise Invalid,"La solicitud ya no conserva el original del intento previo" if replay
    raise Invalid,"El receptor de la solicitud difiere del receptor configurado para el ensayo." unless request.fetch("rfc")==ENV["SF_TEST_RECIPIENT"]
    generate_and_register_invoice(request)
    invoice_request_summary(request.fetch("id"))
  end

  def invoice_generation_enabled?(row)
    return false unless ENV["ANAQUEL_FACTURA_ENSAYO"]=="1" && %w[pendiente revisar_pago].include?(row.fetch("estado")) &&
      row.fetch("rfc")==ENV["SF_TEST_RECIPIENT"] && invoice_fiscal_table?
    require_relative "fiscal/firma_ensayo"
    return false unless Fiscal::SandboxSigner.configured?
    return true if row.fetch("estado")=="revisar_pago"
    !db.one("SELECT 1 FROM fiscal_test_invoices WHERE sale=? UNION ALL SELECT 1 FROM invoice_request_documents WHERE request_id=? LIMIT 1",row.fetch("venta"),row.fetch("folio"))
  end

  def authorize_credit_preparation!(refund)
    authorize_invoice_preparation!
    unless refund.is_a?(String) && refund.bytesize.between?(1,100) && db.one(<<~SQL,refund,location)
      SELECT r.id FROM refunds r JOIN shifts a ON a.id=r.shift JOIN sales s ON s.id=r.sale
      JOIN shifts b ON b.id=s.shift AND b.location=a.location WHERE r.id=? AND a.location=?
    SQL
      raise Invalid,"Devolución no encontrada"
    end
  end

  def prepare_refund_credit_note(body)
    refund = body["devolucion"]
    authorize_credit_preparation!(refund)
    raise Invalid,"Indique la devolución y el XML sellado" unless body.keys.sort==%w[devolucion xml_base64]
    require_relative "fiscal/cola"
    register_refund_credit_xml(refund,decode_invoice_attachment(body["xml_base64"]))
    refund_credit_note_summary(refund)
  end

  def generate_refund_credit_note(body,replay:false)
    require_relative "fiscal/generar_egreso"
    require_relative "fiscal/credit_worker"
    authorize_invoice_generation!
    refund=body["devolucion"]
    unless body.keys.sort==%w[devolucion uuid_ingreso] && invoice_uuid?(refund) && invoice_uuid?(body["uuid_ingreso"])
      raise Invalid,"Indique el folio de la devolución y el UUID de la factura original."
    end
    worker=refund_credit_worker
    worker.lock_refund(refund,location)
    summary=refund_credit_note_summary(refund)
    raise Invalid,"La factura original cambió. Vuelva a consultar la devolución." unless summary.fetch("uuid_ingreso").casecmp?(body.fetch("uuid_ingreso"))

    existing=db.one("SELECT original_b64,xml_sha FROM fiscal_test_credit_notes WHERE refund=?",refund)
    if existing
      bytes=decode_invoice_attachment(existing.fetch("original_b64"))
      raise Invalid,"El XML original de la nota cambió." unless Digest::SHA256.hexdigest(bytes)==existing.fetch("xml_sha")
      credit_xml_root(bytes,summary)
      return summary
    end
    raise Invalid,"La devolución ya no conserva la nota del intento previo." if replay
    source=worker.source(refund,location)
    raise Invalid,"La factura original cambió. Vuelva a consultar la devolución." unless source.fetch("source_uuid").casecmp?(body.fetch("uuid_ingreso"))
    doc=Fiscal::CreditGenerator.build(db:db,refund:refund,source:source,issued_at:Time.now.getlocal)
    bytes=Fiscal::SandboxSigner.from_env.sign_credit(doc)
    unless bytes.is_a?(String) && bytes.bytesize.between?(1,XML_BYTES_LIMIT)
      raise Invalid,"El CFDI generado excede el máximo de 512 KiB."
    end
    register_refund_credit_xml(refund,bytes)
    refund_credit_note_summary(refund)
  rescue Fiscal::CreditGenerator::Invalid,Fiscal::ContractError=>e
    raise Invalid,e.message
  rescue Fiscal::SandboxSigner::Invalid
    raise Invalid,"No se pudo sellar la nota con la configuración privada del ensayo."
  end

  private

  def generate_and_register_invoice(request)
    require_relative "fiscal/cola"
    require_relative "fiscal/generar_ingreso"
    signer=Fiscal::SandboxSigner.from_env
    mappings=fiscal_mappings_for_sale(request.fetch("sale")) { signer.mappings(location) }
    doc=Fiscal::IncomeGenerator.build(db:db,request:request,mappings:mappings,
      issuer:signer.issuer,issued_at:Time.now.getlocal)
    bytes=signer.seal(doc)
    raise Invalid,"El CFDI generado excede el máximo de 512 KiB." unless bytes.is_a?(String) && bytes.bytesize.between?(1,XML_BYTES_LIMIT)
    register_invoice_xml(request,bytes)
  rescue Fiscal::IncomeGenerator::Invalid=>error
    raise Invalid,error.message
  rescue Fiscal::SandboxSigner::Invalid
    raise Invalid,"No se pudo sellar el CFDI con la configuración privada del ensayo."
  end

  def refund_credit_worker
    require_relative "fiscal/cola"
    Fiscal::CreditWorker.new(db,nil,ENV.fetch("SF_TEST_ISSUER"),ENV.fetch("SF_TEST_RECIPIENT"))
  end

  def register_refund_credit_xml(refund,bytes)
    worker=refund_credit_worker
    worker.register_in_transaction(refund,bytes,location:location) { |root| validate_invoice_certificate(root) }
    Fiscal::CreditQueue.new(db,worker).enqueue_in_transaction(refund)
  rescue Fiscal::ContractError=>e
    raise Invalid,e.message
  rescue Nokogiri::XML::SyntaxError
    raise Invalid,"XML fiscal ilegible"
  end

  def register_invoice_xml(request, bytes)
    worker = Fiscal::Worker.new(db, nil, ENV.fetch("SF_TEST_ISSUER"), ENV.fetch("SF_TEST_RECIPIENT"))
    sale = request.fetch("sale")
    request_id = request.fetch("id")
    invoice = worker.register_in_transaction(sale, bytes, request_id:request_id) do |root|
      validate_invoice_binding(root, request)
      validate_invoice_certificate(root)
    end
    sha = invoice.fetch("xml_sha")
    db.rows("INSERT INTO invoice_request_documents(request_id,xml_sha) VALUES(?,?) ON CONFLICT(request_id) DO NOTHING", request_id, sha)
    proof = db.one("SELECT xml_sha FROM invoice_request_documents WHERE request_id=?" + db.lock, request_id)
    raise Invalid, "La solicitud ya está vinculada a otro XML" unless proof && proof.fetch("xml_sha") == sha
    Fiscal::Queue.new(db, worker).enqueue_in_transaction(sale)
  rescue Fiscal::ContractError => e
    raise Invalid, e.message
  rescue Nokogiri::XML::SyntaxError
    raise Invalid, "XML fiscal ilegible"
  end

  def decode_invoice_attachment(encoded)
    unless encoded.is_a?(String) && encoded.bytesize.between?(1, XML_BASE64_LIMIT)
      raise Invalid, "Adjunte un XML de hasta 512 KiB en base64 compacto"
    end
    xml = Base64.strict_decode64(encoded)
    unless xml.bytesize.between?(1, XML_BYTES_LIMIT) && Base64.strict_encode64(xml) == encoded
      raise Invalid, "Adjunte un XML de hasta 512 KiB en base64 compacto"
    end
    xml
  rescue ArgumentError
    raise Invalid, "El XML requiere base64 compacto válido"
  end

  def validate_invoice_binding(root, request)
    sale = request.fetch("sale")
    unless Fiscal::TestPac::UUID.match?(sale) && [sale, sale.delete("-").upcase].include?(root["Folio"])
      raise Invalid, "El folio del XML difiere de la venta de la solicitud"
    end
    ns = {"c" => Fiscal::Worker::CFDI}
    issuer = root.xpath("./c:Emisor", ns)
    recipient = root.xpath("./c:Receptor", ns)
    fields = {"Rfc" => "rfc", "Nombre" => "nombre", "DomicilioFiscalReceptor" => "cp",
              "RegimenFiscalReceptor" => "regimen", "UsoCFDI" => "uso"}
    unless issuer.size == 1 && recipient.size == 1 && fields.all? { |attribute, key| recipient.first[attribute] == request.fetch(key) }
      raise Invalid, "Los datos fiscales del receptor difieren de la solicitud"
    end
  end

  # Verify the embedded certificate, issuer identifier, SAT serial and size of
  # the RSA signature. The PAC verifies the seal against the SAT cadena original.
  def validate_invoice_certificate(root)
    der = Base64.strict_decode64(root["Certificado"])
    signature = Base64.strict_decode64(root["Sello"])
    certificate = OpenSSL::X509::Certificate.new(der)
    serial = root["NoCertificado"]
    issuer = ENV.fetch("SF_TEST_ISSUER")
    match_issuer = certificate.subject.to_a.any? do |_name, value, _type|
      value.to_s.split(/[\s\/]+/).include?(issuer)
    end
    valid = certificate.to_der == der && serial.match?(/\A[0-9]{20}\z/) &&
            certificate.serial.to_i == serial.unpack1("H*").to_i(16) && match_issuer &&
            certificate.public_key.is_a?(OpenSSL::PKey::RSA) &&
            signature.bytesize == certificate.public_key.n.num_bytes
    raise Invalid, "El certificado, su número o el sello difieren del formato de ensayo" unless valid
  rescue OpenSSL::OpenSSLError, ArgumentError
    raise Invalid, "El certificado o el sello del CFDI no se pudo leer"
  end
end
