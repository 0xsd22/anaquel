require "minitest/autorun"
require "tmpdir"
require_relative "../fiscal/ensayo_cancelacion"

class DirectCancellationTest < Minitest::Test
  UUID="10000000-0000-4000-8000-000000000001"
  class Soap < Fiscal::TestSoap
    attr_reader :sends
    attr_accessor :outcome
    def initialize
      @sends=[]
      @outcome=211
    end
    def call(op,params)
      case op
      when "getStatusCancelacionAsincrona"
        xml("<return><status>702</status></return>").root
      when "buscar"
        xml("<return><status>200</status><cfdis><emisorRFC>#{SatPublicFixture::ISSUER}</emisorRFC><uuid>#{UUID}</uuid><cancelado>#{@sends.any? && @outcome==200}</cancelado></cfdis></return>").root
      when "cancelar"
        @sends<<params
        raise Net::ReadTimeout if @outcome==:timeout
        receipt=@outcome==200 ? "<acuseSat>"+Base64.strict_encode64("<Acuse><Folio UUID='#{UUID}'/></Acuse>")+"</acuseSat>" : ""
        xml("<return><status>#{@outcome}</status>#{receipt}</return>").root
      else
        raise "Operación imprevista"
      end
    end
  end

  def setup
    @dir=Dir.mktmpdir
    @db=Database.new(File.join(@dir,"ensayo.sqlite"))
    @db.setup
    @db.rows("INSERT INTO shifts VALUES('t','ensayo','local','2026',0,NULL,NULL)")
    @db.rows("INSERT INTO sales VALUES('s','t','2026',100)")
    @db.rows("INSERT INTO payments VALUES('s','efectivo',100)")
    @soap=Soap.new
    pac=Fiscal::TestPac.new(@soap)
    @worker=Fiscal::Worker.new(@db,pac,SatPublicFixture::ISSUER,SatPublicFixture::RECIPIENT)
    @worker.setup
    raw="<c:Comprobante xmlns:c='http://www.sat.gob.mx/cfd/4' Version='4.0' Moneda='MXN' TipoDeComprobante='I' MetodoPago='PUE' FormaPago='01' Sello='ensayo' Certificado='ensayo' NoCertificado='ensayo' Total='1.00'><c:Emisor Rfc='#{SatPublicFixture::ISSUER}'/><c:Receptor Rfc='#{SatPublicFixture::RECIPIENT}'/></c:Comprobante>"
    @worker.register("s",raw)
    stamped=raw.sub("</c:Comprobante>","<c:Complemento><t:TimbreFiscalDigital xmlns:t='http://www.sat.gob.mx/TimbreFiscalDigital' SelloCFD='ensayo' UUID='#{UUID}'/></c:Complemento></c:Comprobante>")
    @db.rows("UPDATE fiscal_test_invoices SET state='cancelacion_no_registrada',reason='02',uuid=?,stamped_b64=? WHERE sale='s'",UUID,Base64.strict_encode64(stamped))
    @worker.note("s","cancelar","611")
    fixture=Struct.new(:cancellation_fields).new({"csdCer"=>"certificado-ficticio","csdKey"=>"llave-ficticia","csdPassword"=>"clave-ficticia"})
    @direct=DirectCancellation.new(@worker,@db,pac,@soap,fixture,"s",@dir)
  end

  def teardown
    @db.close
    FileUtils.remove_entry(@dir)
  end

  def test_211_keeps_pending_state_and_reentry_cannot_send_again
    capture_io { @direct.request }
    assert_equal "cancelacion_en_proceso",@worker.record("s")["state"]
    assert_equal "#{UUID}|02|",@soap.sends.first.fetch("uuids")
    refute @soap.sends.first.key?("emailNotifica")
    assert_raises(Fiscal::ContractError) { @direct.request }
    assert_equal 1,@soap.sends.size
  end

  def test_receipt_matches_uuid_and_independent_lookup_confirms_cancellation
    @soap.outcome=200
    capture_io { @direct.request }
    row=@worker.record("s")
    assert_equal "cancelado",row["state"]
    assert_equal "<Acuse><Folio UUID='#{UUID}'/></Acuse>",Base64.strict_decode64(row["ack_b64"])
    assert_equal 1,@soap.sends.size
  end

  def test_uncertain_result_cannot_trigger_a_repeat
    @soap.outcome=:timeout
    assert_raises(Net::ReadTimeout) { @direct.request }
    assert_equal "cancelacion_directa_por_verificar",@worker.record("s")["state"]
    assert_raises(Fiscal::ContractError) { @direct.request }
    assert_equal 1,@soap.sends.size
  end

  def elapsed!
    @db.rows("UPDATE fiscal_test_events SET at=? WHERE operation='cancelar_directo' AND result='envio'",(Time.now.utc-311).iso8601(6))
    @db.rows("UPDATE fiscal_test_events SET at=? WHERE operation='cancelar_directo' AND result='Código PAC 211'",(Time.now.utc-310).iso8601(6))
  end

  def test_single_completion_requires_the_211_and_the_five_minute_delay
    assert_raises(Fiscal::ContractError) { @direct.complete }
    capture_io { @direct.request }
    assert_raises(Fiscal::ContractError) { @direct.complete }
    elapsed!
    @soap.outcome=200
    capture_io { @direct.complete }
    assert_equal "cancelado",@worker.record("s")["state"]
    assert_equal [@soap.sends.first,@soap.sends.first],@soap.sends
    assert_raises(Fiscal::ContractError) { @direct.complete }
    assert_equal 2,@soap.sends.size
  end

  def test_tampered_uuid_and_timeout_cannot_trigger_another_completion
    capture_io { @direct.request }
    elapsed!
    @db.rows("UPDATE fiscal_test_invoices SET uuid=? WHERE sale='s'",UUID.sub("10000000","20000000"))
    assert_raises(Fiscal::ContractError) { @direct.complete }
    @db.rows("UPDATE fiscal_test_invoices SET uuid=? WHERE sale='s'",UUID)
    @soap.outcome=:timeout
    assert_raises(Net::ReadTimeout) { @direct.complete }
    assert_raises(Fiscal::ContractError) { @direct.complete }
    assert_equal 2,@soap.sends.size
  end
end
