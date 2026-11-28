require "date"
require_relative "credit_worker"
require_relative "firma_ensayo"

module Fiscal
  # A daily batch is sealed by the application. Only one issue intent is allowed;
  # later attempts consult the public test PAC with those identical sealed bytes.
  class GlobalWorker < Worker
    INVOICES = "fiscal_test_globals"
    EVENTS = "fiscal_test_global_events"
    KEY = "id"
    NS = CreditWorker::NS
    GENERIC = "XAXX010101000"
    undef_method :register, :register_in_transaction, :cancel, :status

    def initialize(db,pac=nil)
      super(db,pac,SandboxSigner::ISSUER.fetch("rfc"),GENERIC)
    end

    def self.setup_schema(db)
      # An older core without global batches can keep processing its individual queue.
      return unless table?(db,INVOICES)
      db.rows(<<~SQL)
        CREATE TABLE IF NOT EXISTS fiscal_test_global_events (
          id TEXT PRIMARY KEY, global_id TEXT NOT NULL REFERENCES fiscal_test_globals(id),
          at TEXT NOT NULL, operation TEXT NOT NULL, result TEXT NOT NULL)
      SQL
      db.rows(<<~SQL)
        CREATE TABLE IF NOT EXISTS fiscal_test_global_jobs (
          global_id TEXT PRIMARY KEY REFERENCES fiscal_test_globals(id), objetivo TEXT NOT NULL,
          next_at TEXT, claim TEXT, expires TEXT, attempts INTEGER NOT NULL, last_result TEXT NOT NULL)
      SQL
      db.rows("CREATE INDEX IF NOT EXISTS fiscal_global_due ON fiscal_test_global_jobs(next_at,global_id)")
    end

    def verified_original_bytes(id)
      original_bytes(record(id))
    end

    def verified_stamped_bytes(id)
      row=record(id)
      raise ContractError,"La factura global no tiene un timbre confirmado." unless %w[timbrado cancelado].include?(row["state"])
      source=document(original_bytes(row))
      bytes=Base64.strict_decode64(row["stamped_b64"].to_s)
      stamped=document(bytes)
      validate_stamped_binding(source,stamped,row,row["uuid"])
      bytes
    rescue ArgumentError, Nokogiri::XML::SyntaxError
      raise ContractError,"No se pudo verificar el XML timbrado de la global."
    end

    def validate_issue_intent(row)
      # Refunds and individual preparations lock the same sale. A subsequent
      # refund does not prevent recovery of an issue already sent to the PAC.
      id=row.fetch("id")
      @db.rows("SELECT s.id FROM sales s JOIN fiscal_test_global_sales m ON m.sale=s.id WHERE m.global_id=? ORDER BY s.id"+
        (@db.postgres ? " FOR UPDATE OF s" : ""),id)
      original_bytes(row)
      conflict=@db.one(<<~SQL,id)
        SELECT 1 FROM fiscal_test_global_sales m WHERE m.global_id=? AND (
          EXISTS (SELECT 1 FROM refunds r WHERE r.sale=m.sale) OR
          EXISTS (SELECT 1 FROM invoice_requests q WHERE q.sale=m.sale) OR
          EXISTS (SELECT 1 FROM fiscal_test_invoices i WHERE i.sale=m.sale)) LIMIT 1
      SQL
      raise ContractError,"Un ticket de la global tiene una devolución o una factura individual." if conflict
    end

    def validate_transport_original(root,row)
      verify_batch(root,row)
    end

    def validate_stamped_binding(original,stamped,row,uuid)
      stamp=stamped.xpath("./c:Complemento/t:TimbreFiscalDigital",NS)
      complement=stamped.xpath("./c:Complemento",NS)
      valid=TestPac::UUID.match?(uuid.to_s) && stamp.size==1 && stamped.xpath(".//t:TimbreFiscalDigital",NS).one? &&
        complement.one? && complement.first.element_children.size==1 && complement.first.attribute_nodes.empty? &&
        stamp.first["Version"]=="1.1" && stamp.first["UUID"].to_s.upcase==uuid && stamp.first["SelloCFD"]==original["Sello"] &&
        /\A[0-9]{20}\z/.match?(stamp.first["NoCertificadoSAT"].to_s) &&
        /\A[A-Z&Ñ]{3}[0-9]{6}[A-Z0-9]{3}\z/.match?(stamp.first["RfcProvCertif"].to_s) &&
        /\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\z/.match?(stamp.first["FechaTimbrado"].to_s) &&
        !Base64.strict_decode64(stamp.first["SelloSAT"].to_s).empty? &&
        CreditWorker.same_fiscal_content?(original,stamped)
      raise ContractError,"El timbre y el original de la factura global no coinciden." unless valid
    rescue ArgumentError
      raise ContractError,"El timbre de la factura global está incompleto."
    end

    private

    def valid_issuer_seal?(root)
      cert=Base64.strict_decode64(root["Certificado"].to_s)
      return false unless Digest::SHA256.hexdigest(cert)==SandboxSigner::CERT_SHA
      public_key=OpenSSL::X509::Certificate.new(cert).public_key
      public_key.is_a?(OpenSSL::PKey::RSA) && Base64.strict_decode64(root["Sello"].to_s).bytesize==public_key.n.num_bytes
    rescue ArgumentError, OpenSSL::OpenSSLError
      false
    end

    def original_bytes(row)
      bytes=Base64.strict_decode64(row.fetch("original_b64"))
      raise ContractError,"La huella del XML de la global cambió." unless Digest::SHA256.hexdigest(bytes)==row.fetch("xml_sha")
      verify_batch(document(bytes),row)
      bytes
    rescue ArgumentError, Nokogiri::XML::SyntaxError
      raise ContractError,"No se pudo verificar el XML original de la global."
    end

    def amount(value)
      raise ContractError,"Importe inválido en la factura global." unless /\A\d{1,18}(?:\.\d{1,6})?\z/.match?(value.to_s)
      Rational(value)
    end

    def concept_total(item)
      transferred=item.xpath("./c:Impuestos/c:Traslados/c:Traslado",NS).sum do |tax|
        tax["TipoFactor"]=="Exento" && tax["Importe"].nil? ? 0 : amount(tax["Importe"])
      end
      value=amount(item["Importe"])-amount(item["Descuento"] || "0")+transferred
      (value*100).round
    end

    def verify_batch(root,row)
      id=row.fetch("id")
      day=Date.iso8601(row.fetch("day"))
      issuer=root.xpath("./c:Emisor",NS)
      receiver=root.xpath("./c:Receptor",NS)
      info=root.xpath("./c:InformacionGlobal",NS)
      cp=SandboxSigner::ISSUER.fetch("cp")
      validate = TestPac::UUID.match?(id) && root["Serie"]=="ENSAYOGLOBAL" && root["Folio"]==id.delete("-").upcase &&
        root["FormaPago"]==row.fetch("forma_pago") && root["MetodoPago"]=="PUE" && root["LugarExpedicion"]==cp &&
        root["NoCertificado"]==SandboxSigner::SERIAL && valid_issuer_seal?(root) && root.xpath("./c:Complemento|.//t:TimbreFiscalDigital",NS).empty? &&
        issuer.one? && issuer.first["Nombre"]==SandboxSigner::ISSUER.fetch("nombre") &&
        issuer.first["RegimenFiscal"]==SandboxSigner::ISSUER.fetch("regimen") &&
        receiver.one? && receiver.first["Nombre"]=="PUBLICO EN GENERAL" && receiver.first["RegimenFiscalReceptor"]=="616" &&
        receiver.first["UsoCFDI"]=="S01" && receiver.first["DomicilioFiscalReceptor"]==cp &&
        info.one? && info.first["Periodicidad"]=="01" && info.first["Meses"]==day.strftime("%m") && info.first["Año"]==day.year.to_s &&
        amount_cents(root)==row.fetch("total")
      raise ContractError,"El XML no acredita esta global diaria de ensayo." unless validate
      members=@db.rows(<<~SQL,id)
        SELECT m.sale,m.total,m.efectivo,m.debito,m.credito,s.total AS cobrado,s.at,t.location,t.closed,
          e.amount AS efectivo_pagado,c.amount AS tarjeta_pagada,k.tarjeta_tipo
        FROM fiscal_test_global_sales m
        LEFT JOIN sales s ON s.id=m.sale LEFT JOIN shifts t ON t.id=s.shift
        LEFT JOIN payments e ON e.sale=s.id AND e.method='efectivo'
        LEFT JOIN payments c ON c.sale=s.id AND c.method='tarjeta'
        LEFT JOIN sale_card_types k ON k.sale=s.id AND k.method='tarjeta'
        WHERE m.global_id=?
      SQL
      original={}
      members.each do |m|
        card=m["tarjeta_pagada"].to_i
        matched= m["location"]==row.fetch("location") && m["closed"] && m["at"] && Time.iso8601(m["at"]).getlocal.to_date==day &&
          m.fetch("total")==m["cobrado"] && m.fetch("efectivo")==m["efectivo_pagado"].to_i &&
          (card.zero? || %w[debito credito].include?(m["tarjeta_tipo"])) &&
          m.fetch("debito")==(m["tarjeta_tipo"]=="debito" ? card : 0) && m.fetch("credito")==(m["tarjeta_tipo"]=="credito" ? card : 0)
        raise ContractError,"Cambió el ticket, turno o medio registrado en la global." unless matched
        original[m.fetch("sale")]=m.fetch("total")
      end
      highest=members.map{|m|m.fetch("total")}.max
      tender={"01"=>"efectivo","04"=>"credito","28"=>"debito"}[row.fetch("forma_pago")]
      valid_tender=tender && members.any? do |m|
        m.fetch("total")==highest && m.fetch(tender)==m.values_at("efectivo","debito","credito").max
      end
      raise ContractError,"La forma de pago no corresponde a los tickets de mayor importe." unless valid_tender
      concepts=root.xpath("./c:Conceptos/c:Concepto",NS)
      matched=concepts.size.between?(1,200) && concepts.size==original.size && original.values.sum==row.fetch("total")
      raise ContractError,"Faltan tickets en la factura global." unless matched
      concepts.each do |item|
        sale=item["NoIdentificacion"]
        expected=original.delete(sale)
        valid=expected && item["ClaveProdServ"]=="01010101" && item["ClaveUnidad"]=="ACT" && amount(item["Cantidad"])==1 &&
          item.xpath("./c:Impuestos/c:Retenciones",NS).empty? && concept_total(item)==expected
        raise ContractError,"El importe o el folio de una operación difiere del ticket." unless valid
      end
      true
    end
  end
end
