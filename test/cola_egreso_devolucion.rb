require_relative "solicitud_cola_fiscal"

class InvoiceQueueHandoffTest
  CREDIT_ACTION = "facturacion/notas-credito/preparar"

  class CreditPacDouble < Pac
    CREDIT_UUID = "EEEEEEEE-3000-4000-A000-000000000003"
    attr_accessor :tamper
    def stamp(bytes)
      begin
        super
      rescue Net::ReadTimeout
        @stamped = @stamped.sub(Pac::UUID + '" SelloCFD', CREDIT_UUID + '" SelloCFD')
        raise
      end
    end
    def recover(original)
      _,bytes,state=super
      [CREDIT_UUID, tamper ? bytes.sub('UsoCFDI="G02"', 'UsoCFDI="G01"') : bytes,state]
    end
  end

  def refund_sale
    @manager.write("devoluciones",SecureRandom.uuid,{"shift"=>@shift,"sale"=>@sale,"book"=>@purchase["items"][0]["book"],
      "quantity"=>1,"payments"=>{"efectivo"=>12000},"reason"=>"Ensayo de devolución"}).fetch("id")
  end

  def credit_bytes(refund)
    rel=%(<cfdi:CfdiRelacionados TipoRelacion="01"><cfdi:CfdiRelacionado UUID="#{Pac::UUID}"/></cfdi:CfdiRelacionados>)
    signed_xml(refund.delete("-").upcase).sub('TipoDeComprobante="I"','TipoDeComprobante="E"')
      .sub('UsoCFDI="G01"','UsoCFDI="G02"').sub("<cfdi:Emisor",rel+"<cfdi:Emisor")
  end

  def submit_credit(refund,bytes,store:@account,key:SecureRandom.uuid)
    store.write(CREDIT_ACTION,key,{"devolucion"=>refund,"xml_base64"=>Base64.strict_encode64(bytes)})
  end

  def credit_worker(connection,pac)
    Fiscal::CreditWorker.new(connection,pac,ISSUER,RECIPIENT)
  end

  def test_refund_note_recovery_and_bound_original
    income=signed_xml
    stamp_legacy(income)
    submit(income)
    original_income=@db.one("SELECT * FROM fiscal_test_invoices WHERE sale=?",@sale)
    refund=refund_sale
    xml=credit_bytes(refund)
    key=SecureRandom.uuid
    assert_equal "preparado",submit_credit(refund,xml,key:key).fetch("estado")
    assert_equal "preparado",submit_credit(refund,xml,key:key).fetch("estado")
    assert_equal "preparado",submit_credit(refund,xml).fetch("estado")
    assert_raises(Invalid){submit_credit(refund,xml+"\n")}
    assert_raises(Invalid){submit_credit(refund,xml,store:actor("contabilidad","Otra sucursal"),key:key)}
    assert_raises(Forbidden){submit_credit(refund,xml,store:actor("caja"),key:key)}
    assert_equal 1,count("fiscal_test_credit_jobs")
    pac=CreditPacDouble.new
    now=Time.now.utc+1
    connection=Database.new(@target)
    queue=Fiscal::CreditQueue.new(connection,credit_worker(connection,pac),clock: ->{now})
    interrupted=queue.process_one
    assert_equal "consulta_pendiente",interrupted.fetch("estado")
    assert_nil @db.one("SELECT uuid FROM fiscal_test_credit_notes WHERE refund=?",refund)["uuid"]
    connection.close
    connection=Database.new(@target)
    worker=credit_worker(connection,pac)
    queue=Fiscal::CreditQueue.new(connection,worker,clock: ->{now})
    now=Time.iso8601(interrupted.fetch("proxima_revision"))+1
    pac.tamper=true
    mismatch=queue.process_one
    assert_equal "consulta_pendiente",mismatch.fetch("estado")
    assert_nil worker.record(refund)["uuid"]
    pac.tamper=false
    now=Time.iso8601(mismatch.fetch("proxima_revision"))+1
    assert_equal "timbrado",queue.process_one.fetch("estado")
    refute queue.process_one
    assert_equal [xml.b],pac.sent
    assert_equal [xml.b,xml.b],pac.read
    note=worker.record(refund)
    assert_equal @req,note.fetch("request_id")
    assert_equal Pac::UUID,note.fetch("source_uuid")
    assert_equal Digest::SHA256.hexdigest(income),note.fetch("source_xml_sha")
    assert_equal CreditPacDouble::CREDIT_UUID,note.fetch("uuid")
    assert_equal xml.b,Base64.strict_decode64(note.fetch("original_b64"))
    assert_equal pac.stamped.b,Base64.strict_decode64(note.fetch("stamped_b64"))
    assert_equal original_income,@db.one("SELECT * FROM fiscal_test_invoices WHERE sale=?",@sale)
    assert_equal 1,count("refunds")
    assert_equal 1,count("refund_payments")
    assert_equal 1,count("fiscal_test_credit_notes")
    assert_equal "timbrado",submit_credit(refund,xml).fetch("estado")
    refute queue.process_one
  ensure
    connection&.close
  end

  def test_concurrent_stamp_and_income_change_after_lost_response
    income=signed_xml
    stamp_legacy(income)
    submit(income)
    refund=refund_sale
    file=credit_bytes(refund)
    submit_credit(refund,file)
    pac=CreditPacDouble.new
    second=Database.new(@target)
    worker=credit_worker(@db,pac)
    other=credit_worker(second,pac)
    # Interleave a second connection during the PAC call, after the first
    # transaction has committed its send intent but before the reply arrives.
    testcase=self
    competing=->(bytes) do
      testcase.assert_raises(Fiscal::ContractError){other.stamp(refund)}
      testcase.assert_raises(Fiscal::ContractError){other.stamp(refund,recover_only:true)}
      pac.send(:real_stamp,bytes)
    end
    pac.singleton_class.alias_method(:real_stamp,:stamp)
    pac.define_singleton_method(:stamp,&competing)
    assert_raises(Net::ReadTimeout){worker.stamp(refund)}
    @db.rows("UPDATE fiscal_test_invoices SET state='cancelado' WHERE sale=?",@sale)
    assert_equal "timbrado",other.stamp(refund).fetch("state")
    assert_equal "timbrado",other.stamp(refund).fetch("state")
    assert_equal [file.b],pac.sent
    assert_equal [file.b],pac.read
    assert_equal CreditPacDouble::CREDIT_UUID,submit_credit(refund,file).fetch("uuid")
  ensure
    second&.close
  end

  def test_refund_preconditions_and_no_dispatch_after_income_cancellation
    income=signed_xml
    refund=refund_sale
    xml=credit_bytes(refund)
    assert_raises(Invalid){submit_credit(refund,xml)}
    stamp_legacy(income)
    assert_raises(Invalid){submit_credit(refund,xml)}
    submit(income)
    mutations={
      refund.delete("-").upcase=>@sale.delete("-").upcase, 'TipoDeComprobante="E"'=>'TipoDeComprobante="I"',
      'Moneda="MXN"'=>'Moneda="USD"', 'Total="120.00"'=>'Total="120.01"', 'UsoCFDI="G02"'=>'UsoCFDI="G01"',
      'TipoRelacion="01"'=>'TipoRelacion="03"', Pac::UUID=>SecureRandom.uuid, 'Nombre="UNIVERSIDAD'=>'Nombre="OTRA',
      '</cfdi:CfdiRelacionados>'=>'<cfdi:CfdiRelacionado UUID="'+Pac::UUID+'"/></cfdi:CfdiRelacionados>',
      '<cfdi:Emisor'=>'<cfdi:CfdiRelacionados TipoRelacion="01"/><cfdi:Emisor', 'Sello="'=>'Sello="!', SERIAL=>'30001000000500003417'
    }
    mutations.each{|before,after| assert_raises(Invalid,before){submit_credit(refund,xml.sub(before,after))}}
    assert_equal 0,count("fiscal_test_credit_notes")
    @db.rows("CREATE TRIGGER stop_credit BEFORE INSERT ON fiscal_test_credit_jobs BEGIN SELECT RAISE(ABORT,'rollback'); END")
    assert_raises(SQLite3::ConstraintException){submit_credit(refund,xml)}
    assert_equal 0,count("fiscal_test_credit_notes")
    assert_equal 0,count("fiscal_test_credit_events")
    @db.rows("DROP TRIGGER stop_credit")
    submit_credit(refund,xml)
    @db.rows("UPDATE fiscal_test_invoices SET state='cancelado' WHERE sale=?",@sale)
    pac=CreditPacDouble.new
    assert_raises(Fiscal::ContractError){credit_worker(@db,pac).stamp(refund)}
    assert_empty pac.sent
    assert_equal "preparado",credit_worker(@db,pac).record(refund)["state"]
  end
end
