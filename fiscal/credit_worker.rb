require_relative "worker"

module Fiscal
  # One signed test credit note per posted refund. Reuses the income worker's
  # persisted-before-send lease and exact-original read-only PAC recovery.
  class CreditWorker < Worker
    INVOICES = "fiscal_test_credit_notes"
    EVENTS = "fiscal_test_credit_events"
    KEY = "refund"
    KIND = "E"
    NS = {"c"=>CFDI, "t"=>TFD}.freeze
    RECEIVER_FIELDS = {"Rfc"=>"rfc", "Nombre"=>"nombre", "DomicilioFiscalReceptor"=>"cp",
                       "RegimenFiscalReceptor"=>"regimen"}.freeze
    undef_method :cancel, :status, :register

    def self.setup_schema(db)
      db.rows(<<~SQL)
        CREATE TABLE IF NOT EXISTS fiscal_test_credit_notes (
          refund TEXT PRIMARY KEY REFERENCES refunds(id), sale TEXT NOT NULL REFERENCES sales(id),
          request_id TEXT NOT NULL REFERENCES invoice_requests(id), source_uuid TEXT NOT NULL,
          source_xml_sha TEXT NOT NULL, xml_sha TEXT NOT NULL UNIQUE, original_b64 TEXT NOT NULL,
          state TEXT NOT NULL, uuid TEXT UNIQUE, stamped_b64 TEXT, issue_lease TEXT, lease_until TEXT,
          CHECK(uuid IS NULL OR uuid<>source_uuid)
        )
      SQL
      db.rows(<<~SQL)
        CREATE TABLE IF NOT EXISTS fiscal_test_credit_events (
          id TEXT PRIMARY KEY, refund TEXT NOT NULL REFERENCES fiscal_test_credit_notes(refund),
          at TEXT NOT NULL, operation TEXT NOT NULL, result TEXT NOT NULL
        )
      SQL
      db.rows(<<~SQL)
        CREATE TABLE IF NOT EXISTS fiscal_test_credit_jobs (
          refund TEXT PRIMARY KEY REFERENCES fiscal_test_credit_notes(refund),
          objetivo TEXT NOT NULL, next_at TEXT, claim TEXT, expires TEXT, attempts INTEGER NOT NULL,
          last_result TEXT NOT NULL
        )
      SQL
      db.rows("CREATE INDEX IF NOT EXISTS fiscal_credit_due ON fiscal_test_credit_jobs(next_at,refund)")
    end

    def lock_refund(refund,location)
      sql="SELECT r.id FROM refunds r JOIN shifts h ON h.id=r.shift WHERE r.id=? AND h.location=?"
      sql+=" FOR UPDATE OF r" if @db.postgres
      raise ContractError,"Devolución no encontrada" unless @db.one(sql,refund,location)
    end

    def register_in_transaction(refund, bytes, location:)
      raise ContractError,"Seleccione una devolución válida." unless TestPac::UUID.match?(refund.to_s) && !location.to_s.empty?
      lock_refund(refund,location)
      root = document(bytes)
      raise ContractError,"El XML ya incluye timbre" unless root.xpath(".//t:TimbreFiscalDigital",NS).empty?
      yield root
      sha = Digest::SHA256.hexdigest(bytes)
      existing = @db.one("SELECT * FROM fiscal_test_credit_notes WHERE refund=?" + @db.lock, refund)
      if existing
        raise ContractError,"La devolución ya tiene otro XML" unless existing["xml_sha"] == sha && existing["original_b64"] == Base64.strict_encode64(bytes)
        return public_state(existing)
      end
      original = source(refund,location)
      validate_credit(root,refund,original)
      args = [refund,original.fetch("sale"),original.fetch("request_id"),original.fetch("source_uuid"),original.fetch("source_xml_sha"),sha,Base64.strict_encode64(bytes)]
      @db.rows(<<~SQL,*args)
        INSERT INTO fiscal_test_credit_notes(refund,sale,request_id,source_uuid,source_xml_sha,xml_sha,original_b64,state)
        VALUES(?,?,?,?,?,?,?,'preparado')
      SQL
      note(refund,"preparar",sha)
      public_state(record(refund))
    end

    def validate_issue_intent(row)
      # Lock and check the original again when reserving the first stamp. An
      # already-ambiguous issue must still be looked up if the income is canceled.
      original = source(row.fetch("refund"))
      %w[sale request_id source_uuid source_xml_sha].each do |key|
        raise ContractError,"Cambió el ingreso relacionado" unless original.fetch(key) == row.fetch(key)
      end
      bytes = Base64.strict_decode64(row.fetch("original_b64"))
      raise ContractError,"Cambió el egreso guardado" unless Digest::SHA256.hexdigest(bytes)==row.fetch("xml_sha")
      validate_credit(document(bytes),row.fetch("refund"),original)
    end

    def validate_stamped_binding(original,stamped,row,uuid)
      unless TestPac::UUID.match?(uuid.to_s) && uuid!=row.fetch("source_uuid") &&
             stamped.xpath(".//t:TimbreFiscalDigital",NS).one? &&
             self.class.same_fiscal_content?(original,stamped)
        raise ContractError,"El egreso timbrado difiere del original de la devolución"
      end
    end

    private

    # The PAC may introduce namespace declarations, schemaLocation and the
    # Timbre itself. All remaining fiscal fields, order and amounts must match.
    def self.same_fiscal_content?(original,stamped)
      xml_content(original)==xml_content(stamped)
    end

    def self.xml_content(node)
      return if node.namespace&.href==TFD && node.name=="TimbreFiscalDigital"
      children=node.element_children.map { |child| xml_content(child) }.compact
      return if node.namespace&.href==CFDI && node.name=="Complemento" && children.empty?
      attributes=node.attribute_nodes.reject { |a| a.namespace&.href=="http://www.w3.org/2001/XMLSchema-instance" && a.name=="schemaLocation" }
      fields=attributes.map { |a| [a.namespace&.href.to_s,a.name,a.value] }.sort
      [node.namespace&.href,node.name,fields,node.children.select(&:text?).map(&:text).join.strip,children]
    end

    private_class_method :xml_content

    def source(refund,location=nil,lock:true)
      sql=<<~SQL
        SELECT r.sale,r.amount,r.quantity,r.book,l.price,l.quantity AS sold_quantity,l.code,l.title,s.total,q.id AS request_id,q.rfc,q.nombre,q.cp,q.regimen,q.uso,
               sft.location,f.uuid AS source_uuid,f.xml_sha AS source_xml_sha,f.original_b64,f.stamped_b64,f.state,
               (SELECT SUM(p.amount) FROM refund_payments p WHERE p.refund=r.id) AS reembolsado
        FROM refunds r JOIN shifts rft ON rft.id=r.shift JOIN sales s ON s.id=r.sale
        JOIN shifts sft ON sft.id=s.shift AND sft.location=rft.location
        JOIN sale_lines l ON l.sale=s.id AND l.book=r.book
        JOIN invoice_requests q ON q.sale=s.id AND q.location=sft.location
        JOIN invoice_request_documents d ON d.request_id=q.id
        JOIN fiscal_test_invoices f ON f.sale=s.id AND f.xml_sha=d.xml_sha WHERE r.id=?
      SQL
      # Only the income can change its state. Lock that row, not sale/shift
      # rows, so another document in the same shift never inverts lock order.
      sql += " FOR UPDATE OF f" if lock && @db.postgres
      row = @db.one(sql,refund)
      unless row && (!location || row["location"]==location) && row["state"]=="timbrado" &&
             TestPac::UUID.match?(row["source_uuid"].to_s) && row["amount"].positive? &&
             row["amount"]==row["price"]*row["quantity"] && row["amount"]==row["reembolsado"].to_i
        raise ContractError,"Se requiere una devolución pagada con una factura de ingreso timbrada."
      end
      income = Worker.new(@db,nil,@issuer,@recipient)
      bytes=Base64.strict_decode64(row.fetch("original_b64"))
      raise ContractError,"Cambió el XML del ingreso" unless Digest::SHA256.hexdigest(bytes)==row["source_xml_sha"]
      original=income.document(bytes)
      stamped=income.document(Base64.strict_decode64(row.fetch("stamped_b64")))
      stamps=stamped.xpath("./c:Complemento/t:TimbreFiscalDigital",NS)
      valid=stamps.size==1 && stamped.xpath(".//t:TimbreFiscalDigital",NS).one? && stamps.first["UUID"].to_s.upcase==row["source_uuid"] && stamps.first["SelloCFD"]==original["Sello"] &&
            self.class.same_fiscal_content?(original,stamped) && folio_matches?(original,row["sale"]) &&
            amount_cents(original)==row["total"] && recipient_matches?(original,row,row["uso"])
      raise ContractError,"El ingreso guardado no acredita la factura de la venta" unless valid
      row
    rescue ArgumentError,TypeError,Nokogiri::XML::SyntaxError
      raise ContractError,"El ingreso guardado no se pudo verificar"
    end

    public :source

    def folio_matches?(root,id)
      [id,id.delete("-").upcase].include?(root["Folio"])
    end

    def recipient_matches?(root,row,use)
      receiver=root.xpath("./c:Receptor",NS)
      root.xpath("./c:Emisor",NS).one? && receiver.one? && receiver.first["UsoCFDI"]==use &&
        RECEIVER_FIELDS.all? { |attr,key| receiver.first[attr]==row.fetch(key) }
    end

    def validate_credit(root,refund,row)
      raise ContractError,"El folio del egreso debe identificar la devolución" unless folio_matches?(root,refund)
      raise ContractError,"El total del egreso difiere del reembolso" unless amount_cents(root)==row["amount"]
      raise ContractError,"Los datos del receptor del egreso difieren del ensayo" unless recipient_matches?(root,row,"G02")
      groups=root.xpath("./c:CfdiRelacionados",NS)
      relations=groups.size==1 ? groups.first.xpath("./c:CfdiRelacionado",NS) : []
      unless groups.size==1 && groups.first["TipoRelacion"]=="01" && relations.size==1 &&
             relations.first["UUID"].to_s.upcase==row.fetch("source_uuid")
        raise ContractError,"El egreso debe relacionar únicamente el UUID del ingreso con el tipo 01"
      end
    end
  end
end
