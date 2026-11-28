# Requiere el mismo kit público de prueba del SAT que test/firma_ensayo.rb.
# Todo el tráfico del PAC se simula en memoria.
require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../fiscal/cola"
require_relative "../fiscal/generar_global"
require_relative "../fiscal/preparar_firma_ensayo"

class GlobalQueueTest < Minitest::Test
  class LostReply
    UUID="EEEEEEEE-0000-4000-A000-000000000015"
    attr_reader :sent,:read,:stamped
    attr_accessor :mutate
    def initialize
      @sent=[]
      @read=[]
    end
    def stamp(xml)
      @sent << xml
      seal=Nokogiri::XML(xml).root["Sello"]
      tfd=%(<cfdi:Complemento><t:TimbreFiscalDigital xmlns:t="http://www.sat.gob.mx/TimbreFiscalDigital" Version="1.1" UUID="#{UUID}" FechaTimbrado="2026-11-27T12:00:00" RfcProvCertif="SAT970701NN3" NoCertificadoSAT="30001000000500000000" SelloCFD="#{seal}" SelloSAT="U0FU"/></cfdi:Complemento>)
      @stamped=xml.sub("</cfdi:Comprobante>",tfd+"</cfdi:Comprobante>")
      raise Net::ReadTimeout
    end
    def recover(xml)
      @read << xml
      raise Fiscal::ContractError,"Todavía sin timbre" unless @sent==[xml]
      [UUID,mutate ? mutate.call(@stamped) : @stamped,"timbrado"]
    end
  end

  def setup
    @dir=Dir.mktmpdir("global-simulada-")
    @path=File.join(@dir,"temporal.sqlite")
    signing=File.join(@dir,"firma")
    Dir.mkdir(signing,0700)
    kit=ENV.fetch("ANAQUEL_KIT_SAT_PRUEBA","/private/tmp/anaquel-runtime/sat-test-csd.zip")
    styles=ENV.fetch("ANAQUEL_XSLT_PRUEBA","/private/tmp/anaquel-fiscal-public-test/xslt")
    Fiscal::SandboxSigner.prepare(signing,kit,styles)
    signer=Fiscal::SandboxSigner.new(signing)
    @now=Time.utc(2026,11,27,19)
    @day="2026-11-27"
    @db=Database.new(@path);@db.setup
    Fiscal::Queue.setup_schema(@db)
    @db.rows("INSERT INTO shifts VALUES('t','Persona ficticia','Prueba',?,0,?,100)",@now.iso8601,@now.iso8601)
    @db.rows("INSERT INTO books(id,code,title,author) VALUES('b','001','Ensayo','')")
    @batch=SecureRandom.uuid
    @a,@b=Array.new(2){SecureRandom.uuid}
    rows=[[@a,500,100,400,"debito"],[@b,1000,0,1000,"credito"]]
    rows.each do |id,total,cash,card,kind|
      @db.rows("INSERT INTO sales VALUES(?,'t',?,?)",id,@now.iso8601,total)
      @db.rows("INSERT INTO payments VALUES(?,'efectivo',?)",id,cash) if cash>0
      @db.rows("INSERT INTO payments VALUES(?,'tarjeta',?)",id,card)
      @db.rows("INSERT INTO sale_card_types VALUES(?,'tarjeta',?)",id,kind)
    end
    tickets=rows.map{|id,total,*|{id:id,total_centavos:total,lines:[{total_centavos:total,iva:"16"}]}}
    xml=Fiscal::GlobalGenerator.new(issuer:signer.issuer,issued_at:@now).build(id:@batch,day:@day,forma_pago:"04",tickets:tickets)
    @xml=signer.seal_global(xml).b
    @db.rows(<<~SQL,@batch,@day,@now.iso8601,Digest::SHA256.hexdigest(@xml),Base64.strict_encode64(@xml))
      INSERT INTO fiscal_test_globals(id,location,day,forma_pago,reference,operator,at,total,xml_sha,original_b64,state)
      VALUES(?,'Prueba',?,'04','CG-01','Persona ficticia',?,1500,?,?,'preparado')
    SQL
    @db.rows("INSERT INTO fiscal_test_global_sales VALUES(?,?,500,100,400,0)",@a,@batch)
    @db.rows("INSERT INTO fiscal_test_global_sales VALUES(?,?,1000,0,0,1000)",@b,@batch)
    @pac=LostReply.new
    worker_and_queue
    @queue.enqueue(@batch)
  end

  def worker_and_queue
    @worker=Fiscal::GlobalWorker.new(@db,@pac)
    @queue=Fiscal::GlobalQueue.new(@db,@worker,clock: ->{@now})
  end

  def refund
    @db.rows("INSERT INTO refunds VALUES(?,'t',?,'b',1,100,?,'Ensayo')",SecureRandom.uuid,@a,@now.iso8601)
  end

  def advance
    @now+=1000
  end

  def teardown
    @db&.close
    FileUtils.remove_entry(@dir) if @dir
  end

  def test_lost_reply_restart_and_mutated_stamp
    assert_equal @xml,@worker.verified_original_bytes(@batch)
    assert_nil @worker.record(@batch)["uuid"]
    assert_equal "consulta_pendiente",@queue.process_one.fetch("estado")
    assert_equal "timbrado_por_verificar",@worker.record(@batch)["state"]
    assert_equal [@xml],@pac.sent
    assert_nil @queue.process_one
    assert_raises(Fiscal::ContractError){@worker.verified_stamped_bytes(@batch)}
    @db.close
    @db=Database.new(@path);worker_and_queue
    refund
    [
      ->(xml){xml.sub(@a,SecureRandom.uuid)},
      ->(xml){xml.sub('Descripcion="Venta"','Descripcion="Cambiada"')},
      ->(xml){xml.sub('Version="1.1"','Version="1.0"')},
      ->(xml){xml.sub('SelloSAT="U0FU"','SelloSAT="*"')},
      ->(xml){xml.sub('RfcProvCertif="SAT970701NN3"','RfcProvCertif=""')},
      ->(xml){xml.sub('NoCertificadoSAT="30001000000500000000"','NoCertificadoSAT="0"')}
    ].each do |change|
      advance;@pac.mutate=change
      assert_equal "consulta_pendiente",@queue.process_one.fetch("estado")
      assert_equal ["timbrado_por_verificar",nil],@worker.record(@batch).values_at("state","stamped_b64")
    end
    @pac.mutate=nil;advance
    assert_equal "timbrado",@queue.process_one.fetch("estado")
    assert_equal [@xml],@pac.sent
    assert_equal [@xml]*7,@pac.read
    assert_equal @xml,@worker.verified_original_bytes(@batch)
    assert_equal @pac.stamped,@worker.verified_stamped_bytes(@batch)
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM fiscal_test_global_events WHERE operation='timbrar' AND result='envio'").fetch("n")
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM fiscal_test_global_events WHERE result='confirmado'").fetch("n")
    assert_nil @queue.process_one
    @db.rows("UPDATE fiscal_test_globals SET stamped_b64=?",Base64.strict_encode64(@pac.stamped.sub(@a,@b)))
    assert_raises(Fiscal::ContractError){@worker.verified_stamped_bytes(@batch)}
  end

  def test_parallel_reservation_expires_without_double_dispatch
    reservation=@queue.reserve
    other=Database.new(@path)
    second=Fiscal::GlobalQueue.new(other,Fiscal::GlobalWorker.new(other,@pac),clock: ->{@now})
    assert_equal @batch,reservation.fetch("global_id")
    assert_nil second.process_one
    assert_empty @pac.sent
    advance
    assert_equal "consulta_pendiente",second.process_one.fetch("estado")
    assert_equal [@xml],@pac.sent
    assert_nil @queue.process_one
    advance
    assert_equal "timbrado",@queue.process_one.fetch("estado")
    assert_equal [@xml],@pac.sent
    assert_equal [@xml],@pac.read
  ensure
    other&.close
  end

  def test_rejects_changed_membership_and_public_certificate_on_saved_original
    original=@xml
    wrong_cert=Base64.strict_encode64("Certificado alterno")
    [
      ->(xml){xml.sub(/Certificado="[^"]+"/, 'Certificado="'+wrong_cert+'"')},
      ->(xml){xml.sub(/Sello="[^"]+"/,'Sello="U0FU"')},
      ->(xml){xml.sub(/Folio="[^"]+"/,'Folio="OTRO"')},
      ->(xml){xml.sub("XAXX010101000","URE180429TM6")},
      ->(xml){xml.sub(@a,@b)},
      ->(xml){xml.sub('NoIdentificacion="'+@a+'"','NoIdentificacion="'+SecureRandom.uuid+'"')}
    ].each do |modify|
      bytes=modify.call(original)
      refute_equal original,bytes
      @db.rows("UPDATE fiscal_test_globals SET original_b64=?,xml_sha=?",Base64.strict_encode64(bytes),Digest::SHA256.hexdigest(bytes))
      assert_raises(Fiscal::ContractError){@worker.stamp(@batch)}
      assert_equal "preparado",@worker.record(@batch)["state"]
    end
    assert_empty @pac.sent
  end

  def test_crashed_lease_never_reissues_even_if_pac_did_not_receive_bytes
    @db.rows("UPDATE fiscal_test_globals SET state='timbrado_pendiente',issue_lease=?,lease_until=?",SecureRandom.uuid,(Time.now.utc+100).iso8601)
    assert_equal "consulta_pendiente",@queue.process_one.fetch("estado")
    assert_empty @pac.read
    @db.rows("UPDATE fiscal_test_globals SET lease_until=?",(Time.now.utc-1).iso8601)
    advance
    assert_equal "consulta_pendiente",@queue.process_one.fetch("estado")
    assert_equal [@xml],@pac.read
    assert_empty @pac.sent
  end

  def test_validates_first_send_scope_and_retains_original_on_later_refund
    xml=@xml.sub("XAXX010101000","URE180429TM6").sub('Total="15.00"','Total="5.00"')
    individual=Fiscal::Worker.new(@db,@pac,Fiscal::SandboxSigner::ISSUER.fetch("rfc"),"URE180429TM6")
    assert_raises(Fiscal::ContractError){individual.register(@a,xml)}
    @db.rows("UPDATE shifts SET location='Otra' WHERE id='t'")
    assert_raises(Fiscal::ContractError){@worker.stamp(@batch)}
    @db.rows("UPDATE shifts SET location='Prueba' WHERE id='t'")
    @db.rows("UPDATE payments SET amount=5 WHERE sale=? AND method='efectivo'",@a)
    assert_raises(Fiscal::ContractError){@worker.verified_original_bytes(@batch)}
    @db.rows("UPDATE payments SET amount=100 WHERE sale=? AND method='efectivo'",@a)
    refund
    assert_raises(Fiscal::ContractError){@worker.stamp(@batch)}
    assert_equal "preparado",@worker.record(@batch).fetch("state")
    assert_equal @xml,@worker.verified_original_bytes(@batch)
    assert_empty @pac.sent
  end
end
