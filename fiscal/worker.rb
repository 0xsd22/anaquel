require_relative "../db"
require_relative "solucion_factible"
require_relative "formas_ingreso"
require "digest"
require "securerandom"
require "time"

module Fiscal
  class Worker
    class IncomePaymentMismatch < ContractError; end
    INVOICES="fiscal_test_invoices"
    EVENTS="fiscal_test_events"
    KEY="sale"
    KIND="I"
    CFDI="http://www.sat.gob.mx/cfd/4"
    TFD="http://www.sat.gob.mx/TimbreFiscalDigital"
    def initialize(db,pac,issuer,recipient)
      @db,@pac,@issuer,@recipient=db,pac,issuer,recipient
      raise ArgumentError,"Configure emisor y receptor de pruebas" if [issuer,recipient].any? { |s| s.to_s.strip.empty? }
    end
    def setup
      @db.with_schema_setup do
        @db.rows("SELECT id FROM sales LIMIT 0")
        self.class.setup_schema(@db)
      end
    end
    def self.table?(db,name)
      if db.postgres
        db.one("SELECT to_regclass(?) IS NOT NULL AS ok","public."+name).fetch("ok")
      else
        !db.one("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?",name).nil?
      end
    end

    def self.setup_schema(db)
      db.rows(<<~SQL)
        CREATE TABLE IF NOT EXISTS fiscal_test_invoices (
          sale TEXT PRIMARY KEY REFERENCES sales, xml_sha TEXT NOT NULL UNIQUE, original_b64 TEXT NOT NULL,
          state TEXT NOT NULL, uuid TEXT UNIQUE, stamped_b64 TEXT, reason TEXT, replacement TEXT,
          transaction_id TEXT, ack_b64 TEXT, issue_lease TEXT, lease_until TEXT
        )
      SQL
      db.rows(<<~SQL)
        CREATE TABLE IF NOT EXISTS fiscal_test_events (
          id TEXT PRIMARY KEY, sale TEXT NOT NULL REFERENCES fiscal_test_invoices,
          at TEXT NOT NULL, operation TEXT NOT NULL, result TEXT NOT NULL
        )
      SQL
      db.rows(<<~SQL)
        CREATE TABLE IF NOT EXISTS fiscal_test_superseded_inputs (
          xml_sha TEXT PRIMARY KEY, sale TEXT NOT NULL REFERENCES fiscal_test_invoices(sale),
          original_b64 TEXT NOT NULL, replaced_at TEXT NOT NULL
        )
      SQL
    end
    def document(bytes)
      xml=Nokogiri::XML(bytes) { |config| config.strict.nonet }
      root=xml.root
      raise ContractError,"Se requiere CFDI 4.0 de prueba" unless !xml.internal_subset && root && root.namespace&.href==CFDI && root.name=="Comprobante" && root["Version"]=="4.0"
      issuer=root.at_xpath("./c:Emisor","c"=>CFDI)&.[]("Rfc")
      recipient=root.at_xpath("./c:Receptor","c"=>CFDI)&.[]("Rfc")
      raise ContractError,"El RFC no coincide con el configurado en pruebas" unless issuer==@issuer && recipient==@recipient
      raise ContractError,"Se requiere un CFDI #{self.class::KIND} MXN previamente sellado" unless root["Moneda"]=="MXN" && root["TipoDeComprobante"]==self.class::KIND && %w[Sello Certificado NoCertificado].all? { |name| !root[name].to_s.empty? }
      root
    end
    def note(sale,operation,result)
      @db.rows("INSERT INTO #{self.class::EVENTS} VALUES(?,?,?,?,?)",SecureRandom.uuid,sale,Time.now.utc.iso8601(6),operation,result)
    end
    def record(sale,lock=false)
      row=@db.one("SELECT * FROM #{self.class::INVOICES} WHERE #{self.class::KEY}=?"+(lock ? @db.lock : ""),sale)
      raise ArgumentError,"Venta sin comprobante de ensayo" unless row
      row
    end
    def public_state(row)
      row.select { |k,_| (k==self.class::KEY || %w[state uuid xml_sha transaction_id].include?(k)) }
    end
    def register(sale,bytes)
      @db.transaction { register_in_transaction(sale,bytes) }
    end
    # The caller holds the write transaction; optional validations see the exact
    # same XML tree whose bytes are fingerprinted and saved below.
    def register_in_transaction(sale,bytes,request_id:nil)
      root=document(bytes)
      raise ContractError,"El XML ya incluye timbre" unless root.xpath(".//t:TimbreFiscalDigital","t"=>TFD).empty?
      yield root if block_given?
      fingerprint=Digest::SHA256.hexdigest(bytes)
      s=@db.one("SELECT id,total FROM sales WHERE id=?"+@db.lock,sale)
      raise ArgumentError,"No existe la venta de ensayo" unless s
      # The legacy CLI can also prepare an individual invoice. Its sale lock
      # serializes this check against the native global batch reservation.
      if self.class.table?(@db,"fiscal_test_global_sales") && @db.one("SELECT 1 FROM fiscal_test_global_sales WHERE sale=?",sale)
        raise ContractError,"El ticket ya pertenece a una factura global de ensayo."
      end
      cents=amount_cents(root)
      raise ContractError,"El importe del CFDI difiere de la venta" unless cents==s["total"]
      @db.rows("INSERT INTO fiscal_test_invoices(sale,xml_sha,original_b64,state) VALUES(?,?,?,'preparado') ON CONFLICT DO NOTHING",sale,fingerprint,Base64.strict_encode64(bytes))
      row=record(sale,true)
      if row["state"]=="revisar_pago"
        validate_income_payment(root,sale,s.fetch("total"),request_id:request_id)
        return replace_unsubmitted_income(row,bytes,fingerprint,request_id)
      end
      raise ContractError,"La venta ya tiene otro XML" unless row["xml_sha"]==fingerprint
      if row["state"]=="preparado"
        validate_income_payment(root,sale,s.fetch("total"),request_id:request_id || bound_income_request(row))
      end
      note(sale,"preparar",fingerprint) unless @db.one("SELECT id FROM fiscal_test_events WHERE sale=? LIMIT 1",sale)
      public_state(row)
    end
    def self.issue_evidence?(db,row)
      %w[uuid stamped_b64 issue_lease lease_until reason replacement transaction_id ack_b64].any?{|key|row[key]} ||
        db.one("SELECT 1 FROM fiscal_test_events WHERE sale=? AND operation NOT IN ('preparar','revisar_pago','reemplazar_pago','confirmar_pago') LIMIT 1",row.fetch("sale"))
    end

    def replace_unsubmitted_income(row,bytes,fingerprint,request_id)
      sale=row.fetch("sale")
      raise ContractError,"El XML tiene un intento de timbrado previo." if Worker.issue_evidence?(@db,row)
      previous=row.fetch("xml_sha")
      raise ContractError,"El original guardado cambió." unless Digest::SHA256.hexdigest(Base64.strict_decode64(row.fetch("original_b64")))==previous
      same_input=fingerprint==previous
      raise ContractError,"Adjunte un XML corregido." if same_input && !request_id
      if self.class.table?(@db,"invoice_request_documents")
        proof=@db.one("SELECT d.request_id,d.xml_sha FROM invoice_request_documents d JOIN invoice_requests r ON r.id=d.request_id WHERE r.sale=?",sale)
        if proof
          unless proof["request_id"]==request_id && proof["xml_sha"]==previous
            raise ContractError,"El original está vinculado a otra solicitud. Revise el folio en Facturación."
          end
          @db.rows("UPDATE invoice_request_documents SET xml_sha=? WHERE request_id=? AND xml_sha=?",fingerprint,request_id,previous)
        end
      end
      now=Time.now.utc.iso8601(6)
      unless same_input
        @db.rows("INSERT INTO fiscal_test_superseded_inputs(xml_sha,sale,original_b64,replaced_at) VALUES(?,?,?,?)",previous,sale,row.fetch("original_b64"),now)
      end
      @db.rows("UPDATE fiscal_test_invoices SET xml_sha=?,original_b64=?,state='preparado' WHERE sale=?",fingerprint,Base64.strict_encode64(bytes),sale)
      if self.class.table?(@db,"fiscal_test_jobs")
        # Fence a queue claimant finishing the review while accounting replaces the input.
        @db.rows("UPDATE fiscal_test_jobs SET objetivo='timbrado',next_at=?,claim=NULL,expires=NULL,attempts=0,last_result='en_cola' WHERE sale=?",now,sale)
      end
      note(sale,same_input ? "confirmar_pago" : "reemplazar_pago",previous)
      public_state(record(sale))
    end
    private :replace_unsubmitted_income

    def amount_cents(root)
      # MXN amounts must be exactly representable in cents; trailing decimal
      # zeroes from the emitter preserve the same monetary amount.
      value=/\A(\d+)(?:\.(\d{1,2})0*)?\z/.match(root["Total"].to_s)
      value && value[1].to_i*100+value[2].to_s.ljust(2,"0").to_i
    end
    def validate_income_payment(root,sale,total,request_id:nil)
      raise IncomePaymentMismatch,"El ticket se liquidó en caja. El XML de ingreso debe indicar el método de pago PUE." unless root["MetodoPago"]=="PUE"
      forms=IncomePayments.predominant(@db,sale,total,request_id:request_id)
      form=root["FormaPago"]
      return if form && forms.include?(form)
      if forms.include?(nil)
        raise IncomePaymentMismatch,"El ticket no identifica el tipo de tarjeta del pago principal. Revise el ticket y el voucher."
      end
      raise IncomePaymentMismatch,"La forma de pago del XML difiere del pago principal del ticket. Revise los cobros registrados."
    rescue IncomePayments::Invalid=>e
      raise IncomePaymentMismatch,e.message
    end

    def bound_income_request(row)
      return unless self.class.table?(@db,"invoice_request_card_evidence")
      request=@db.one("SELECT r.id FROM invoice_request_documents d JOIN invoice_requests r ON r.id=d.request_id WHERE r.sale=? AND d.xml_sha=?",row.fetch("sale"),row.fetch("xml_sha"))
      request && request["id"]
    end
    private :bound_income_request

    def validate_issue_intent(row)
      bytes=Base64.strict_decode64(row.fetch("original_b64"))
      raise ContractError,"El original guardado cambió" unless Digest::SHA256.hexdigest(bytes)==row.fetch("xml_sha")
      root=document(bytes)
      total=@db.one("SELECT total FROM sales WHERE id=?",row.fetch("sale")).fetch("total")
      raise ContractError,"El importe del CFDI difiere de la venta" unless amount_cents(root)==total
      validate_income_payment(root,row.fetch("sale"),total,request_id:bound_income_request(row))
    end
    def validate_transport_original(source,row)
    end
    def validate_stamped_binding(source,result,row,uuid)
      unless %w[MetodoPago FormaPago].all?{|attribute|source[attribute]==result[attribute]}
        raise ContractError,"El medio o método de pago del timbre difiere del XML original."
      end
    end
    def stamp(sale,recover_only:false)
      operation=nil
      lease=SecureRandom.uuid
      row=@db.transaction do
        r=record(sale,true)
        unless r["uuid"]
          raise ContractError,"Solicitud en curso" if r["lease_until"] && Time.iso8601(r["lease_until"])>Time.now.utc
          # Commit the choice and lease before any network call. Once an issue
          # intent exists, even a process killed before sending can only poll.
          case r["state"]
          when "preparado"
            if self.class::INVOICES==Worker::INVOICES && Worker.issue_evidence?(@db,r)
              operation="recuperar"
            else
              raise ContractError,"La venta carece de un intento de timbrado previo" if recover_only
              begin
                validate_issue_intent(r)
              rescue IncomePaymentMismatch
                @db.rows("UPDATE fiscal_test_invoices SET state='revisar_pago' WHERE sale=?",sale)
                note(sale,"revisar_pago","sin_envio")
                next record(sale)
              end
              operation="timbrar"
            end
          when "revisar_pago"
            next r
          when "timbrado_pendiente","timbrado_por_verificar"
            operation="recuperar"
          else
            raise ContractError,"Estado incompatible con el timbrado"
          end
          @db.rows("UPDATE #{self.class::INVOICES} SET state='timbrado_pendiente',issue_lease=?,lease_until=? WHERE #{self.class::KEY}=?",lease,(Time.now.utc+120).iso8601(6),sale)
          note(sale,operation,operation=="timbrar" ? "envio" : "consulta")
        end
        r
      end
      return public_state(row) unless operation
      begin
        original=Base64.strict_decode64(row["original_b64"])
        source=document(original)
        raise ContractError,"El original guardado cambió" unless Digest::SHA256.hexdigest(original)==row["xml_sha"]
        validate_transport_original(source,row)
        uuid,stamped,recovered_state=operation=="timbrar" ? @pac.stamp(original) : @pac.recover(original)
        raise ContractError,"Estado de timbre inesperado" unless [nil,"timbrado","cancelado"].include?(recovered_state)
        result=document(stamped)
        stamps=result.xpath("./c:Complemento/t:TimbreFiscalDigital","c"=>CFDI,"t"=>TFD)
        matches=stamps.size==1 && stamps.first["UUID"].to_s.upcase==uuid && stamps.first["SelloCFD"]==source["Sello"]
        raise ContractError,"Timbrado no corresponde al documento" unless matches && result["Sello"]==source["Sello"] && result["Total"]==source["Total"]
        validate_stamped_binding(source,result,row,uuid)
        @db.transaction do
          r=record(sale,true)
          raise ContractError,"El original guardado cambió durante el timbrado" unless r["xml_sha"]==row["xml_sha"] && r["original_b64"]==row["original_b64"]
          raise ContractError,"UUID distinto al previamente recibido" if r["uuid"] && r["uuid"]!=uuid
          unless r["uuid"]
            raise ContractError,"Solicitud en curso" unless r["issue_lease"]==lease
            @db.rows("UPDATE #{self.class::INVOICES} SET state=?,uuid=?,stamped_b64=?,issue_lease=NULL,lease_until=NULL WHERE #{self.class::KEY}=?",recovered_state || "timbrado",uuid,Base64.strict_encode64(stamped),sale)
            note(sale,operation,"confirmado")
          end
          public_state(record(sale))
        end
      rescue StandardError => e
        @db.transaction do
          @db.rows("UPDATE #{self.class::INVOICES} SET state='timbrado_por_verificar',issue_lease=NULL,lease_until=NULL WHERE #{self.class::KEY}=? AND issue_lease=?",sale,lease)
          note(sale,operation,e.is_a?(ProviderError) ? e.code.to_s : "sin_confirmacion")
        end
        raise
      end
    end
    def cancel(sale,reason,replacement=nil)
      replacement=replacement&.upcase
      valid=%w[01 02 03 04].include?(reason) && (reason=="01" ? replacement.to_s.match?(TestPac::UUID) : replacement.nil?)
      raise ArgumentError,"Motivo o UUID de sustitución inválido" unless valid
      send_request=false
      row=@db.transaction do
        r=record(sale,true)
        raise ContractError,"La venta requiere timbre" unless r["uuid"]
        document(Base64.strict_decode64(r["original_b64"]))
        raise ContractError,"El UUID de sustitución debe ser distinto" if replacement==r["uuid"]
        if r["reason"]
          raise ContractError,"Motivo de cancelación en conflicto" unless r["reason"]==reason && r["replacement"]==replacement
        end
        if !r["reason"] || r["state"]=="cancelacion_no_registrada"
          send_request=true
          @db.rows("UPDATE fiscal_test_invoices SET state='cancelacion_por_verificar',reason=?,replacement=? WHERE sale=?",reason,replacement,sale)
          note(sale,"cancelar","envio")
        end
        r
      end
      return status(sale) unless send_request
      begin
        code,tx=@pac.cancel(row["uuid"],@issuer,reason,replacement)
      rescue ProviderError=>e
        @db.transaction do
          if [303,305,306,308,601,602,603,604,605,611,620,621,633].include?(e.code)
            @db.rows("UPDATE fiscal_test_invoices SET state='cancelacion_no_registrada' WHERE sale=? AND state='cancelacion_por_verificar'",sale)
          end
          note(sale,"cancelar",e.code.to_s)
        end
        raise
      end
      @db.transaction do
        @db.rows("UPDATE fiscal_test_invoices SET transaction_id=?,state=CASE WHEN state='cancelado' THEN state ELSE 'cancelacion_solicitada' END WHERE sale=?",tx,sale)
        note(sale,"cancelar",code.to_s)
        public_state(record(sale))
      end
    end
    def status(sale,transaction_id=nil)
      row=record(sale)
      document(Base64.strict_decode64(row["original_b64"]))
      return public_state(row) unless row["uuid"]
      if transaction_id && (!row["reason"] || !transaction_id.match?(TestPac::UUID))
        raise ArgumentError,"ID de transacción de cancelación inválido"
      end
      code,ack=nil,nil
      if row["reason"]
        tx=transaction_id || row["transaction_id"] || row["uuid"]
        code,ack=@pac.cancellation_status(tx)
        if ack
          xml=Nokogiri::XML(ack) { |o| o.strict.nonet }
          ids=xml.xpath("//*[local-name()='UUID']").map { |n| n.text.strip.upcase }
          ids+=xml.xpath("//@*[local-name()='UUID']").map { |n| n.value.upcase }
          raise ContractError,"Acuse sin el UUID esperado" if xml.internal_subset || !ids.include?(row["uuid"])
        end
      end
      current=@pac.certificate_status(row["uuid"],@issuer)
      @db.transaction do
        # Concurrent polls may finish out of order. An observed cancellation is final.
        r=record(sale,true)
        state=if current=="cancelado" || r["state"]=="cancelado"
          "cancelado"
        elsif [204,213].include?(code)
          "cancelacion_rechazada"
        elsif code==211
          "cancelacion_en_proceso"
        else
          r["state"]
        end
        @db.rows("UPDATE fiscal_test_invoices SET state=?,ack_b64=COALESCE(?,ack_b64) WHERE sale=?",state,ack && Base64.strict_encode64(ack),sale)
        note(sale,"consultar",[code,current].compact.join("/"))
        public_state(record(sale)).merge("estado_pac"=>current,"codigo_consulta_cancelacion"=>code)
      end
    end
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  command,sale,arg,extra=ARGV
  abort "Uso: preparar VENTA XML | timbrar VENTA | recuperar VENTA | consultar VENTA [TRANSACCION] | cancelar VENTA MOTIVO [SUSTITUCION]" unless %w[preparar timbrar recuperar consultar cancelar].include?(command) && sale
  db=Database.new(ENV.fetch("ANAQUEL_PAC_TEST_DATABASE"))
  begin
    soap=Fiscal::TestSoap.new(ENV.fetch("SF_TEST_USER"),ENV.fetch("SF_TEST_PASSWORD"))
    worker=Fiscal::Worker.new(db,Fiscal::TestPac.new(soap),ENV.fetch("SF_TEST_ISSUER"),ENV.fetch("SF_TEST_RECIPIENT"))
    worker.setup
    result=case command
    when "preparar" then worker.register(sale,File.binread(arg))
    when "timbrar" then worker.stamp(sale)
    when "recuperar" then worker.stamp(sale,recover_only:true)
    when "consultar" then worker.status(sale,arg)
    when "cancelar" then worker.cancel(sale,arg,extra)
    end
    puts JSON.pretty_generate(result)
  rescue StandardError=>e
    # Parser and database exceptions can contain parts of XML inputs.
    warn(e.is_a?(Fiscal::ProviderError) || e.is_a?(Fiscal::ContractError) ? e.message : "Error del trabajador de pruebas (#{e.class})")
    exit 1
  ensure
    db.close
  end
end
