require "minitest/autorun"
require "tmpdir"
require "stringio"
require_relative "../app"
require_relative "../fiscal/cola"

class InvoiceQueueHandoffTest < Minitest::Test
  ACTION = "facturacion/solicitudes/preparar"
  ISSUER = "EKU9003173C9"
  RECIPIENT = "URE180429TM6"
  SERIAL = "30001000000500003416"
  RECEIVER = {"rfc"=>RECIPIENT, "nombre"=>"UNIVERSIDAD ROBOTICA ESPAÑOLA", "cp"=>"86991", "regimen"=>"601", "uso"=>"G01"}.freeze

  # Local PAC double accepts one document, loses the reply and returns the
  # stamped bytes only to a lookup using the identical original file.
  class Pac
    attr_reader :sent, :read, :stamped, :cancelled
    UUID = "EEEEEEEE-1000-4000-A000-000000000001"
    TX = "EEEEEEEE-2000-4000-A000-000000000001"

    def initialize
      @sent, @read, @cancelled = [], [], []
    end

    def stamp(bytes)
      @sent << bytes
      seal = Nokogiri::XML(bytes).root["Sello"]
      mark = %(<cfdi:Complemento><t:TimbreFiscalDigital xmlns:t="#{Fiscal::Worker::TFD}" UUID="#{UUID}" SelloCFD="#{seal}"/></cfdi:Complemento>)
      @stamped = bytes.sub("</cfdi:Comprobante>", mark + "</cfdi:Comprobante>")
      raise Net::ReadTimeout
    end

    def recover(original)
      @read << original
      raise "El original cambió" unless @sent == [original]
      [UUID, @stamped, "timbrado"]
    end

    def cancel(uuid, issuer, reason, replacement)
      raise "Solicitud incorrecta" unless [uuid, issuer, reason, replacement] == [UUID, ISSUER, "02", nil]
      @cancelled << uuid
      [200, TX]
    end

    def cancellation_status(tx)
      raise "Transacción incorrecta" unless tx == TX
      [200, "<Acuse><UUID>#{UUID}</UUID></Acuse>"]
    end

    def certificate_status(uuid, issuer)
      raise "Emisor o UUID incorrecto" unless issuer == ISSUER && uuid == UUID
      @cancelled.empty? ? "vigente" : "cancelado"
    end
  end

  def self.signer
    @signer ||= begin
      key = OpenSSL::PKey::RSA.new(2048)
      cert = OpenSSL::X509::Certificate.new
      cert.version = 2
      cert.serial = SERIAL.unpack1("H*").to_i(16)
      cert.subject = OpenSSL::X509::Name.parse("/CN=Ensayo/serialNumber=#{ISSUER}")
      cert.issuer = cert.subject
      cert.public_key = key.public_key
      cert.not_before = Time.now - 60
      cert.not_after = Time.now + 3600
      cert.sign(key, OpenSSL::Digest::SHA256.new)
      [key, cert]
    end
  end

  def setup
    @env = %w[ANAQUEL_FACTURA_ENSAYO SF_TEST_ISSUER SF_TEST_RECIPIENT].to_h { |name| [name, ENV[name]] }
    ENV.update("ANAQUEL_FACTURA_ENSAYO"=>"1", "SF_TEST_ISSUER"=>ISSUER, "SF_TEST_RECIPIENT"=>RECIPIENT)
    @dir = Dir.mktmpdir
    @target = File.join(@dir, "ensayo.sqlite")
    @db = Database.new(@target)
    @db.setup
    @account = actor("contabilidad")
    @manager = actor("gerencia","Sucursal de ensayo","gerente de ensayo")
    @sale = synthetic_sale
    @req = request_for(@sale)
  end

  def teardown
    @env.each { |k,v| v ? ENV[k]=v : ENV.delete(k) }
    @db.close
    FileUtils.remove_entry(@dir)
  end

  def actor(role, location="Sucursal de ensayo", operator="cuenta de ensayo")
    Store.new(@db, {"role"=>role, "operator"=>operator, "location"=>location})
  end

  def synthetic_sale
    book = @manager.write("catalogo/alta", "ensayo-catalogo-001", {"code"=>"ENSAYO", "title"=>"Artículo de ensayo", "price"=>12000}).fetch("id")
    @manager.write("inventario/documentos", "ensayo-entrada-001", {"kind"=>"recepcion", "reason"=>"Ensayo", "reference"=>"A001", "lines"=>[{"book"=>book,"quantity"=>2}]})
    @shift = @manager.write("turnos/abrir", "ensayo-turno-001", {"opening"=>0}).fetch("turno").fetch("id")
    @purchase = {"shift"=>@shift,"items"=>[{"book"=>book,"price"=>12000,"quantity"=>1}],"payments"=>{"efectivo"=>12000}}
    @manager.write("ventas", "ensayo-venta-001", @purchase).fetch("id")
  end

  def request_for(sale)
    @manager.write("facturacion/solicitudes", SecureRandom.uuid, {"venta"=>sale, "receptor"=>RECEIVER.dup}).fetch("folio")
  end

  def signed_xml(folio=@sale.delete("-").upcase)
    key, cert = self.class.signer
    # This test checks encoding/ownership locally. Only the PAC can certify.
    signature = key.sign(OpenSSL::Digest::SHA256.new, "fixture-#{folio}")
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <cfdi:Comprobante xmlns:cfdi="#{Fiscal::Worker::CFDI}" Version="4.0" TipoDeComprobante="I" MetodoPago="PUE" FormaPago="01" Moneda="MXN" Total="120.00" Folio="#{folio}" Sello="#{Base64.strict_encode64(signature)}" Certificado="#{Base64.strict_encode64(cert.to_der)}" NoCertificado="#{SERIAL}">
        <cfdi:Emisor Rfc="#{ISSUER}"/>
        <cfdi:Receptor Rfc="#{RECIPIENT}" Nombre="#{RECEIVER["nombre"]}" DomicilioFiscalReceptor="86991" RegimenFiscalReceptor="601" UsoCFDI="G01"/>
      </cfdi:Comprobante>
    XML
  end

  def submit(bytes=signed_xml, folio:@req, key:"ensayo-preparar-001", store:@account)
    store.write(ACTION, key, {"folio"=>folio, "xml_base64"=>Base64.strict_encode64(bytes)})
  end

  def count(table)
    @db.one("SELECT COUNT(*) AS n FROM #{table}").fetch("n")
  end

  def test_single_sale_timeout_recovery_restart_and_cancel
    refute @db.one("SELECT 1 FROM fiscal_test_jobs")
    original = signed_xml
    response = submit(original)
    assert_equal "preparado", response.fetch("estado")
    assert_equal @sale, response.fetch("venta")
    assert_equal @req, response.fetch("folio")
    assert_equal response, submit(original)
    assert_equal response, submit(original, key:"ensayo-preparar-002", store:@manager)
    assert_equal 1, count("fiscal_test_jobs")
    assert_equal 1, count("fiscal_test_events")
    assert_equal 1, count("fiscal_test_invoices")
    request_json = @db.rows("SELECT response FROM requests WHERE request_key LIKE 'ensayo-preparar-%'")
    refute_match(/<(?:cfdi|\?xml)|xml_base64|Certificado|#{Regexp.escape(RECEIVER["nombre"])}|#{Regexp.escape(Base64.strict_encode64(original))}/, request_json.to_json)
    assert_equal 2, @db.one("SELECT COUNT(*) AS n FROM audit_events WHERE action=?", ACTION)["n"]

    pac = Pac.new
    connection = Database.new(@target)
    now = Time.now.utc + 1
    worker = Fiscal::Worker.new(connection, pac, ISSUER, RECIPIENT)
    queue = Fiscal::Queue.new(connection, worker, clock: -> { now })
    pending = queue.process_one
    assert_equal "consulta_pendiente", pending.fetch("estado")
    refute worker.record(@sale)["uuid"]
    submit(original,key:"ensayo-preparar-003")
    refute queue.process_one

    connection.close
    connection = Database.new(@target)
    worker = Fiscal::Worker.new(connection, pac, ISSUER, RECIPIENT)
    queue = Fiscal::Queue.new(connection, worker, clock: -> { now })
    now = Time.iso8601(pending.fetch("proxima_revision")) + 1
    assert_equal "timbrado", queue.process_one.fetch("estado")
    refute queue.process_one
    submit(original,key:"ensayo-preparar-004")
    refute queue.process_one
    row = worker.record(@sale)
    detail = @account.invoice_request_detail(@req)
    refute detail.fetch("acuse_disponible")
    assert_raises(Invalid){@account.invoice_request_receipt(@req)}
    assert_equal true, detail.fetch("documento_disponible")
    assert_equal "timbrado", detail.fetch("estado")
    assert_equal Pac::UUID, row.fetch("uuid")
    assert_equal original.b, Base64.strict_decode64(row.fetch("original_b64"))
    assert_equal Digest::SHA256.hexdigest(original), row.fetch("xml_sha")
    assert_equal pac.stamped.b, Base64.strict_decode64(row.fetch("stamped_b64"))
    assert_equal [original.b], pac.sent
    assert_equal [original.b], pac.read
    assert_equal 1, count("sales")
    assert_equal 1, count("payments")
    assert_equal 1, @db.one("SELECT COUNT(*) AS n FROM movements WHERE source_id=? AND source_kind='venta'", @sale)["n"]
    assert_equal "vigente", worker.status(@sale).fetch("estado_pac")
    assert_equal "cancelacion_solicitada", worker.cancel(@sale, "02").fetch("state")
    queue.enqueue(@sale)
    assert_equal "cancelado", queue.process_one.fetch("estado")
    assert_equal [Pac::UUID], pac.cancelled
    assert_equal "<Acuse><UUID>#{Pac::UUID}</UUID></Acuse>", Base64.strict_decode64(worker.record(@sale).fetch("ack_b64"))
    assert_equal "cancelado", worker.cancel(@sale, "02").fetch("state")
    assert_equal [Pac::UUID], pac.cancelled
    refute queue.process_one
  ensure
    connection&.close
  end

  def test_receipt_must_match_only_the_linked_invoice_before_download
    original=signed_xml
    stamp_legacy(original)
    submit(original)
    valid="<Acuse><Folios><UUID>#{Pac::UUID}</UUID></Folios></Acuse>"
    @db.rows("UPDATE fiscal_test_invoices SET state='cancelacion_en_proceso',ack_b64=? WHERE sale=?",Base64.strict_encode64(valid),@sale)
    assert @account.invoice_request_detail(@req).fetch("acuse_disponible")
    assert_equal valid.b,@account.invoice_request_receipt(@req).fetch(:bytes)
    assert_equal "cancelacion_en_proceso",@account.invoice_request_summary(@req).fetch("estado")
    [nil,"!",Base64.strict_encode64("<Acuse>"),Base64.strict_encode64(valid.sub(Pac::UUID,Pac::TX)),
      Base64.strict_encode64(valid.sub("</Acuse>","<Folios><UUID>#{Pac::TX}</UUID></Folios></Acuse>"))].each do |bad|
      @db.rows("UPDATE fiscal_test_invoices SET ack_b64=? WHERE sale=?",bad,@sale)
      refute @account.invoice_request_detail(@req).fetch("acuse_disponible")
      assert_raises(Invalid){@account.invoice_request_receipt(@req)}
    end
  end

  def test_settled_ticket_rejects_mismatched_payment_terms_before_queueing
    original=signed_xml
    [[%q{MetodoPago="PUE"},%q{MetodoPago="PPD"}],[%q{FormaPago="01"},%q{FormaPago="99"}],
     [%q{FormaPago="01"},%q{FormaPago="04"}],[%q{MetodoPago="PUE"},""],[%q{FormaPago="01"},""]].each do |from,to|
      assert_raises(Invalid){submit(original.sub(from,to))}
    end
    assert_equal [0,0,0],%w[invoice_request_documents fiscal_test_invoices fiscal_test_jobs].map{|t|count(t)}
    submit(original)
    assert_equal 1,count("fiscal_test_jobs")
  end

  def test_signed_payment_choice_must_match_a_verified_largest_tender
    @db.rows("UPDATE payments SET amount=6000 WHERE sale=?",@sale)
    @db.rows("INSERT INTO payments VALUES(?,'tarjeta',6000)",@sale)
    original=signed_xml
    card=original.sub('FormaPago="01"','FormaPago="28"')
    assert_match(/voucher/,assert_raises(Invalid){submit(card)}.message)
    @db.rows("INSERT INTO sale_card_types(sale,tarjeta_tipo) VALUES(?,'debito')",@sale)
    assert_raises(Invalid){submit(card.sub('FormaPago="28"','FormaPago="04"'))}
    # The attachment supplies the choice between the two equally large payments.
    submit(card)
    assert_equal Digest::SHA256.hexdigest(card),@db.one("SELECT xml_sha FROM invoice_request_documents").fetch("xml_sha")
  end

  def test_voucher_confirms_existing_unsent_card_xml_without_changing_closed_ticket
    sale=@manager.write("ventas",SecureRandom.uuid,@purchase.merge("payments"=>{"tarjeta"=>12000},"referencia_terminal"=>"00071")).fetch("id")
    request=request_for(sale)
    @manager.write("turnos/cerrar",SecureRandom.uuid,{"shift"=>@shift,"counted"=>12000,"terminal_total"=>12000})
    original=signed_xml(sale.delete("-").upcase).sub('FormaPago="01"','FormaPago="28"').b
    sha=Digest::SHA256.hexdigest(original)
    @db.rows("INSERT INTO fiscal_test_invoices(sale,xml_sha,original_b64,state) VALUES(?,?,?,'preparado')",sale,sha,Base64.strict_encode64(original))
    @db.rows("INSERT INTO invoice_request_documents(request_id,xml_sha) VALUES(?,?)",request,sha)
    pac=Pac.new
    worker=Fiscal::Worker.new(@db,pac,ISSUER,RECIPIENT)
    clock=Time.now.utc+5
    queue=Fiscal::Queue.new(@db,worker,clock: ->{clock})
    queue.enqueue(sale)
    assert_equal "revisar_pago",queue.process_one.fetch("estado")
    assert_empty pac.sent
    before=%w[shifts payments sale_card_types sale_terminal_refs shift_terminal_batches cash_entries movements].to_h{|t|[t,@db.rows("SELECT * FROM "+t)]}
    pending=@account.invoice_request_detail(request).fetch("comprobacion_tarjeta")
    assert_equal 12000,pending.fetch("importe_tarjeta")
    assert_equal [nil,"00071",nil,nil],pending.values_at("tarjeta_tipo","referencia_terminal","actor","at")
    body={"folio"=>request,"tarjeta_tipo"=>"debito","referencia_terminal"=>"00071"}
    confirm=->(b,store=@account,key=SecureRandom.uuid){store.write(InvoiceRequests::CARD_EVIDENCE,key,b)}
    assert_raises(Forbidden){confirm.call(body,actor("caja"))}
    assert_raises(Invalid){confirm.call(body,actor("gerencia","Ajena"))}
    ["71","1234567890123456",""].each{|wrong|assert_raises(Invalid){confirm.call(body.merge("referencia_terminal"=>wrong))}}
    assert_raises(Invalid){confirm.call(body.merge("folio"=>@req))}
    key=SecureRandom.uuid
    assert_equal "revisar_pago",confirm.call(body,@account,key).fetch("estado")
    assert_equal "revisar_pago",confirm.call(body,@account,key).fetch("estado")
    assert_equal "revisar_pago",confirm.call(body,@manager).fetch("estado")
    assert_raises(Invalid){confirm.call(body.merge("tarjeta_tipo"=>"credito"))}
    proof=@account.invoice_request_detail(request).fetch("comprobacion_tarjeta")
    assert_equal ["debito","00071",@account.operator],proof.values_at("tarjeta_tipo","referencia_terminal","actor")
    assert Time.iso8601(proof.fetch("at"))
    assert_equal 12000,proof.fetch("importe_tarjeta")
    assert_raises(Invalid){submit(original.sub('FormaPago="28"','FormaPago="04"'),folio:request)}
    assert_equal "preparado",submit(original,folio:request).fetch("estado")
    assert_equal 0,count("fiscal_test_superseded_inputs")
    assert_equal "preparado",worker.register(sale,original).fetch("state")
    assert_equal "consulta_pendiente",queue.process_one.fetch("estado")
    clock+=60
    assert_equal "timbrado",queue.process_one.fetch("estado")
    assert_equal [original],pac.sent
    assert_equal [original],pac.read
    assert_equal proof,@account.invoice_request_detail(request).fetch("comprobacion_tarjeta")
    assert_equal 1,count("invoice_request_card_evidence")
    assert_equal before,before.keys.to_h{|t|[t,@db.rows("SELECT * FROM "+t)]}
    refute_includes @db.rows("SELECT response FROM requests WHERE request_key=?",key).to_json,"00071"
  end

  def test_evidence_requires_leading_unknown_card_and_unsubmitted_bound_ticket
    @db.rows("UPDATE payments SET amount=9000 WHERE sale=?",@sale)
    @db.rows("INSERT INTO payments VALUES(?,'tarjeta',3000)",@sale)
    action=InvoiceRequests::CARD_EVIDENCE
    body={"folio"=>@req,"tarjeta_tipo"=>"credito","referencia_terminal"=>"REF-002"}
    assert_nil @account.invoice_request_detail(@req)["comprobacion_tarjeta"]
    assert_raises(Invalid){@account.write(action,SecureRandom.uuid,body)}
    @db.rows("UPDATE payments SET amount=6000 WHERE sale=?",@sale)
    assert_nil @account.invoice_request_detail(@req).fetch("comprobacion_tarjeta").fetch("referencia_terminal")
    @db.rows("INSERT INTO sale_card_types(sale,tarjeta_tipo) VALUES(?,'debito')",@sale)
    assert_raises(Invalid){@account.write(action,SecureRandom.uuid,body)}
    @db.rows("DELETE FROM sale_card_types WHERE sale=?",@sale)
    original=signed_xml.b
    sha=seed_prepared_original(original)
    @db.rows("DELETE FROM invoice_request_documents WHERE request_id=?",@req)
    assert_raises(Invalid){@account.write(action,SecureRandom.uuid,body)}
    @db.rows("INSERT INTO invoice_request_documents(request_id,xml_sha) VALUES(?,?)",@req,sha)
    worker=Fiscal::Worker.new(@db,Pac.new,ISSUER,RECIPIENT)
    worker.note(@sale,"timbrar","envio")
    assert_nil @account.invoice_request_detail(@req)["comprobacion_tarjeta"]
    assert_raises(Invalid){@account.write(action,SecureRandom.uuid,body)}
    assert_equal 0,count("invoice_request_card_evidence")
  end

  def test_global_reservation_excludes_individual_card_confirmation
    @db.rows("UPDATE payments SET method='tarjeta' WHERE sale=?",@sale)
    @db.rows(<<~SQL,"global-ficticia",@manager.location,Time.now.utc.iso8601,"0"*64)
      INSERT INTO fiscal_test_globals(id,location,day,forma_pago,reference,operator,at,total,xml_sha,original_b64,state)
      VALUES(?,?,'2025-01-01','04','ENSAYO','Gerencia',?,12000,?,'dGVzdA==','preparado')
    SQL
    @db.rows("INSERT INTO fiscal_test_global_sales(sale,global_id,total,efectivo,debito,credito) VALUES(?,'global-ficticia',12000,0,0,12000)",@sale)
    assert_nil @account.invoice_request_detail(@req).fetch("comprobacion_tarjeta")
    assert_raises(Invalid){@account.write(InvoiceRequests::CARD_EVIDENCE,SecureRandom.uuid,{"folio"=>@req,"tarjeta_tipo"=>"credito","referencia_terminal"=>"0010"})}
    assert_equal 0,count("invoice_request_card_evidence")
  end

  def test_external_xml_accepts_a_recorded_credit_card_as_dominant_payment
    @db.rows("UPDATE payments SET amount=2000 WHERE sale=?",@sale)
    @db.rows("INSERT INTO payments VALUES(?,'tarjeta',10000)",@sale)
    original=signed_xml
    assert_match(/voucher/,assert_raises(Invalid){submit(original)}.message)
    @db.rows("INSERT INTO sale_card_types(sale,tarjeta_tipo) VALUES(?,'credito')",@sale)
    assert_raises(Invalid){submit(original)}
    assert_raises(Invalid){submit(original.sub('FormaPago="01"','FormaPago="28"'))}
    assert_equal "preparado",submit(original.sub('FormaPago="01"','FormaPago="04"')).fetch("estado")
  end

  def seed_prepared_original(original)
    sha=Digest::SHA256.hexdigest(original)
    @db.rows("INSERT INTO fiscal_test_invoices(sale,xml_sha,original_b64,state) VALUES(?,?,?,'preparado')",
      @sale,sha,Base64.strict_encode64(original))
    @db.rows("INSERT INTO invoice_request_documents(request_id,xml_sha) VALUES(?,?)",@req,sha)
    sha
  end

  def test_old_prepared_payment_stops_until_accounting_replaces_original
    correct=signed_xml.b
    old=correct.sub('MetodoPago="PUE" FormaPago="01"','MetodoPago="PPD" FormaPago="99"')
    pac=Pac.new
    worker=Fiscal::Worker.new(@db,pac,ISSUER,RECIPIENT)
    assert_raises(Fiscal::ContractError){worker.register(@sale,old)}
    previous=seed_prepared_original(old)
    now=Time.now.utc+2
    queue=Fiscal::Queue.new(@db,worker,clock: ->{now})
    queue.enqueue(@sale)
    assert_equal "revisar_pago",queue.process_one.fetch("estado")
    assert_nil queue.process_one
    assert_equal "revisar_pago",@account.invoice_request_detail(@req).fetch("estado")
    assert_equal "sin_envio",@db.one("SELECT result FROM fiscal_test_events WHERE operation='revisar_pago'").fetch("result")
    assert_empty pac.sent
    assert_empty pac.read
    assert_raises(Invalid){submit(old)}
    assert_raises(Forbidden){submit(correct,store:actor("caja"))}
    assert_raises(Fiscal::ContractError){worker.register(@sale,correct)}
    assert_equal 0,count("fiscal_test_superseded_inputs")
    # A claimant completing after the correction may not swallow the new job.
    @db.rows("UPDATE fiscal_test_jobs SET claim='anterior',expires=?,next_at=? WHERE sale=?",now.iso8601,now.iso8601,@sale)
    assert_equal "preparado",submit(correct).fetch("estado")
    assert_equal "preparado",submit(correct).fetch("estado")
    job=@db.one("SELECT * FROM fiscal_test_jobs WHERE sale=?",@sale)
    assert_nil job.fetch("claim")
    assert_equal 0,job.fetch("attempts")
    assert_equal Digest::SHA256.hexdigest(correct),@db.one("SELECT xml_sha FROM invoice_request_documents WHERE request_id=?",@req).fetch("xml_sha")
    archived=@db.one("SELECT * FROM fiscal_test_superseded_inputs")
    assert_equal [previous,@sale,old],[archived["xml_sha"],archived["sale"],Base64.strict_decode64(archived["original_b64"])]
    assert_equal "consulta_pendiente",queue.process_one.fetch("estado")
    now+=60
    assert_equal "timbrado",queue.process_one.fetch("estado")
    assert_equal [correct],pac.sent
    assert_equal [correct],pac.read
    assert_equal 1,count("payments")
  end

  def test_already_submitted_legacy_payment_recovers_using_exact_original
    old=signed_xml.sub('MetodoPago="PUE" FormaPago="01"','MetodoPago="PPD" FormaPago="99"').b
    seed_prepared_original(old)
    pac=Pac.new
    assert_raises(Net::ReadTimeout){pac.stamp(old)}
    worker=Fiscal::Worker.new(@db,pac,ISSUER,RECIPIENT)
    worker.note(@sale,"timbrar","envio")
    @db.rows("UPDATE fiscal_test_invoices SET state='timbrado_por_verificar' WHERE sale=?",@sale)
    assert_raises(Invalid){submit(signed_xml)}
    assert_equal Pac::UUID,worker.stamp(@sale,recover_only:true).fetch("uuid")
    assert_equal [old],pac.sent
    assert_equal [old],pac.read
    assert_equal 0,count("fiscal_test_superseded_inputs")
  end

  def test_recovery_rejects_returned_stamp_with_modified_payment
    original=signed_xml.b
    pac=Pac.new
    worker=Fiscal::Worker.new(@db,pac,ISSUER,RECIPIENT)
    submit(original)
    assert_raises(Net::ReadTimeout){worker.stamp(@sale)}
    changed=pac.stamped.sub('FormaPago="01"','FormaPago="04"')
    pac.define_singleton_method(:recover){|_|[Pac::UUID,changed,"timbrado"]}
    assert_raises(Fiscal::ContractError){worker.stamp(@sale,recover_only:true)}
    assert_nil worker.record(@sale)["uuid"]
    assert_equal "timbrado_por_verificar",worker.record(@sale)["state"]
    assert_equal [original],pac.sent
  end

  def test_validation_and_rollback_before_fiscal_queue
    valid = signed_xml(@sale)
    other_sale = @manager.write("ventas", "ensayo-venta-002", @purchase).fetch("id")
    other_request = request_for(other_sale)
    assert_raises(Invalid) { submit(valid, folio:other_request) }
    assert_raises(Invalid) { submit(valid, folio:SecureRandom.uuid) }
    {
      'Total="120.00"'=>'Total="120.01"', ISSUER=>"AAA010101AAA", RECIPIENT=>"XAXX010101000", 'Nombre="UNIVERSIDAD'=>'Nombre="OTRA',
      'DomicilioFiscalReceptor="86991"'=>'DomicilioFiscalReceptor="11111"', 'RegimenFiscalReceptor="601"'=>'RegimenFiscalReceptor="620"',
      'UsoCFDI="G01"'=>'UsoCFDI="G02"', SERIAL=>"30001000000500003417", 'Sello="'=>'Sello="!', 'Certificado="'=>'Certificado="!'
    }.each { |before, after| assert_raises(Invalid) { submit(valid.sub(before, after)) } }
    assert_raises(Invalid) { submit(valid.sub("</cfdi:Comprobante>", '<t:TimbreFiscalDigital xmlns:t="http://www.sat.gob.mx/TimbreFiscalDigital"/></cfdi:Comprobante>')) }
    assert_raises(Invalid) { submit("<?xml customer-private>") }
    ["YA==\n","!","=","",Base64.strict_encode64("a"*(512*1024+1))].each do |value|
      assert_raises(Invalid) { @account.write(ACTION, "ensayo-preparar-001", {"folio"=>@req,"xml_base64"=>value}) }
    end
    assert_equal 0, count("fiscal_test_invoices")
    @db.rows("CREATE TRIGGER stop_job BEFORE INSERT ON fiscal_test_jobs BEGIN SELECT RAISE(ABORT, 'ensayo de rollback'); END")
    assert_raises(SQLite3::ConstraintException) { submit(valid) }
    assert_equal 0, count("fiscal_test_events")
    assert_equal 0, count("fiscal_test_invoices")
    assert_equal 0, count("invoice_request_documents")
    refute @db.one("SELECT 1 FROM requests WHERE request_key='ensayo-preparar-001'")
    @db.rows("DROP TRIGGER stop_job")
    submit(valid)
    assert_raises(Invalid) { submit(valid+"\n") }
    assert_raises(Invalid) { submit(valid+"\n", key:"ensayo-preparar-otro") }
    assert_equal 1, count("fiscal_test_invoices")
    assert_equal 1, count("fiscal_test_jobs")
    assert_equal 1, count("fiscal_test_events")
  end

  def stamp_legacy(original)
    pac = Pac.new
    worker = Fiscal::Worker.new(@db, pac, ISSUER, RECIPIENT)
    worker.register(@sale, original)
    assert_raises(Net::ReadTimeout) { worker.stamp(@sale) }
    assert_equal Pac::UUID, worker.stamp(@sale, recover_only:true).fetch("uuid")
    pac
  end

  def get_request_xml
    actor = {"role"=>@account.role, "operator"=>@account.operator, "location"=>@account.location}
    app = App.new(@target, {Digest::SHA256.hexdigest("prueba")=>actor}, fiscal_audit:StringIO.new)
    request = WEBrick::HTTPRequest.new(WEBrick::Config::HTTP)
    request.parse(StringIO.new("GET /api/v1/facturacion/solicitudes/#{@req}/xml HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer prueba\r\n\r\n"))
    response = WEBrick::HTTPResponse.new(WEBrick::Config::HTTP)
    app.call(request, response)
    response
  end

  def assert_hidden_legacy_document
    refute @account.invoice_request_summary(@req).fetch("uuid")
    refute @account.invoice_request_detail(@req).fetch("documento_disponible")
    response = get_request_xml
    assert_equal 409, response.status
    refute_includes response.body, Pac::UUID
    refute_includes response.body, "Comprobante"
  end

  def test_legacy_invoice_for_other_receiver_cannot_be_exposed_or_replaced
    matching = signed_xml
    mismatched = matching.sub(RECEIVER.fetch("nombre"), "OTRO RECEPTOR")
    pac = stamp_legacy(mismatched)
    assert_hidden_legacy_document
    assert_raises(Invalid) { submit(mismatched) }
    assert_raises(Invalid) { submit(matching) }
    assert_equal 0, count("invoice_request_documents")
    assert_equal 0, count("fiscal_test_jobs")
    assert_equal [mismatched.b], pac.sent
    assert_hidden_legacy_document
  end

  def test_adopt_legacy_stamp_only_with_exact_validated_original
    original = signed_xml
    pac = stamp_legacy(original)
    assert_hidden_legacy_document
    assert_raises(Invalid) { submit(original+"\n") }
    assert_equal 0, count("invoice_request_documents")
    assert_equal Pac::UUID, submit(original).fetch("uuid")
    assert_equal Pac::UUID, submit(original,key:"ensayo-reintento-adoptar").fetch("uuid")
    assert_equal Digest::SHA256.hexdigest(original), @db.one("SELECT xml_sha FROM invoice_request_documents WHERE request_id=?", @req).fetch("xml_sha")
    assert_equal 1, count("invoice_request_documents")
    assert_equal 0, count("fiscal_test_jobs")
    response = get_request_xml
    assert_equal 200, response.status
    assert_equal pac.stamped.b, response.body.b
    assert_equal [original.b], pac.sent
  end

  def test_scope_config_and_cache_gate
    original = signed_xml
    submit(original)
    assert_raises(Forbidden) { submit(original, store:actor("caja")) }
    assert_raises(Forbidden) { submit(original, store:actor("almacen")) }
    assert_raises(Invalid) { submit(original, store:actor("gerencia", "Otra sucursal")) }
    assert_raises(Invalid) { submit(original, store:actor("gerencia", "Otra sucursal"), key:"ensayo-sucursal-002") }
    ENV.delete("ANAQUEL_FACTURA_ENSAYO")
    assert_raises(Forbidden) { submit(original) }
    ENV["ANAQUEL_FACTURA_ENSAYO"]="1"
    ENV.delete("SF_TEST_RECIPIENT")
    assert_raises(Invalid) { submit(original) }
    assert_equal 1, count("fiscal_test_jobs")
  end
end
