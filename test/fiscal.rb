require "minitest/autorun"
require "tmpdir"
require "timeout"
require_relative "../fiscal/worker"

class FiscalWorkerTest < Minitest::Test
  UUID="EEE00000-0000-4000-A000-000000000001"
  TX="EEE00000-0000-4000-A000-000000000002"
  RAW='<cfdi:Comprobante xmlns:cfdi="http://www.sat.gob.mx/cfd/4" Version="4.0" TipoDeComprobante="I" MetodoPago="PUE" FormaPago="01" Moneda="MXN" Total="10.00" Sello="sello-ficticio" Certificado="certificado-ficticio" NoCertificado="prueba"><cfdi:Emisor Rfc="AAA010101AAA"/><cfdi:Receptor Rfc="XAXX010101000"/></cfdi:Comprobante>'
  STAMP=RAW.sub("</cfdi:Comprobante>",'<cfdi:Complemento><t:TimbreFiscalDigital xmlns:t="http://www.sat.gob.mx/TimbreFiscalDigital" UUID="'+UUID+'" SelloCFD="sello-ficticio"/></cfdi:Complemento></cfdi:Comprobante>')
  class FakeSoap
    attr_reader :calls
    attr_accessor :lose_issue,:lose_cancel,:refused,:cancelled,:bad_stamp,:bad_lookup
    def initialize
      @calls=[]
    end
    def call(op,params)
      @calls<<[op,params]
      body=case op
      when "timbrar"
        @accepted=params["cfdi"] unless @refused
        if @lose_issue
          @lose_issue=false
          raise Net::ReadTimeout
        end
        '<status>200</status><resultados><status>'+(@refused ? "302" : "200")+'</status><uuid>'+UUID+'</uuid><cfdiTimbrado>'+Base64.strict_encode64(@bad_stamp ? STAMP.sub("sello-ficticio","otro-sello") : STAMP)+'</cfdiTimbrado></resultados>'
      when "getEstatusCFDI"
        if params["cfdi"]==@accepted
          "<status>307</status><uuid>"+UUID+"</uuid><cfdiTimbrado>"+Base64.strict_encode64(STAMP)+"</cfdiTimbrado>"
        else
          "<status>401</status>"
        end
      when "cancelarAsincrono"
        raise Net::ReadTimeout if @lose_cancel
        "<status>200</status><mensaje>"+TX+"</mensaje>"
      when "getStatusCancelacionAsincrona"
        if @cancelled
          "<status>200</status><acuseSAT>"+Base64.strict_encode64("<Acuse><Folios><UUID>"+UUID+"</UUID></Folios></Acuse>")+"</acuseSAT>"
        else
          "<status>211</status>"
        end
      when "buscar"
        "<status>200</status><cfdis><uuid>"+UUID+"</uuid><emisorRFC>"+(@bad_lookup ? "OTRO" : "AAA010101AAA")+"</emisorRFC><cancelado>"+(@cancelled ? "true" : "false")+"</cancelado></cfdis>"
      end
      Nokogiri::XML("<return>"+body+"</return>").root
    end
  end
  def setup
    @dir=Dir.mktmpdir
    @db=Database.new(File.join(@dir,"ensayo.sqlite"))
    @db.setup
    @db.rows("INSERT INTO shifts VALUES('t','op','Sala','2026',0,NULL,NULL)")
    @db.rows("INSERT INTO sales VALUES('v','t','2026',1000)")
    @db.rows("INSERT INTO payments VALUES('v','efectivo',1000)")
    @soap=FakeSoap.new
    @worker=Fiscal::Worker.new(@db,Fiscal::TestPac.new(@soap),"AAA010101AAA","XAXX010101000")
    @worker.setup
  end
  def teardown
    @db.close
    FileUtils.remove_entry(@dir)
  end
  def test_issuance_retry_keeps_original_xml_and_one_uuid
    first=@worker.register("v",RAW)
    assert_equal first,@worker.register("v",RAW)
    assert_raises(Fiscal::ContractError) { @worker.register("v",RAW.sub("10.00","10.01")) }
    assert_raises(Fiscal::ContractError) { @worker.register("v",RAW.sub("sello-ficticio","otro")) }
    assert_raises(Fiscal::ContractError) { @worker.register("v",STAMP) }
    @soap.lose_issue=true
    assert_raises(Net::ReadTimeout) { @worker.stamp("v") }
    assert_equal "timbrado_por_verificar",@worker.record("v")["state"]
    confirmed=@worker.stamp("v")
    assert_equal UUID,confirmed["uuid"]
    assert_equal confirmed,@worker.stamp("v")
    assert_equal [["timbrar",RAW],["getEstatusCFDI",RAW]],@soap.calls.map { |op,p| [op,Base64.strict_decode64(p["cfdi"])] }
    assert_equal [["timbrar","envio"],["timbrar","sin_confirmacion"],["recuperar","consulta"],["recuperar","confirmado"]],
      @db.rows("SELECT operation,result FROM fiscal_test_events WHERE operation<>'preparar' ORDER BY rowid").map(&:values)
    r=@worker.record("v")
    assert_equal RAW,Base64.strict_decode64(r["original_b64"])
    assert_equal STAMP,Base64.strict_decode64(r["stamped_b64"])
    assert_equal "vigente",@worker.status("v")["estado_pac"]
  end
  def test_validation_and_provider_status_are_checked
    assert_raises(Fiscal::ContractError) { @worker.register("v",RAW.sub("AAA010101AAA","OTRO")) }
    @worker.register("v",RAW)
    @soap.refused=true
    e=assert_raises(Fiscal::ProviderError) { @worker.stamp("v") }
    assert_equal 302,e.code
    @soap.refused=false
    2.times { assert_raises(Fiscal::ProviderError) { @worker.stamp("v") } }
    assert_nil @worker.record("v")["uuid"]
    assert_equal %w[timbrar getEstatusCFDI getEstatusCFDI],@soap.calls.map(&:first)
  end
  def test_malformed_stamp_is_recovered_without_submitting_again
    @worker.register("v",RAW)
    @soap.bad_stamp=true
    assert_raises(Fiscal::ContractError) { @worker.stamp("v") }
    assert_nil @worker.record("v")["uuid"]
    @soap.bad_stamp=false
    @worker.stamp("v")
    @soap.bad_lookup=true
    assert_equal "sin_resultado",@worker.status("v")["estado_pac"]
  end
  def test_read_only_recovery_after_provider_commits_and_the_stamp_reply_is_lost
    calls=[]
    issued={}
    client=Object.new
    client.define_singleton_method(:call) do |op,params|
      original=Base64.strict_decode64(params.fetch("cfdi"))
      calls << [op,original]
      if op=="timbrar"
        issued[original]=[UUID,STAMP]
        raise Net::ReadTimeout
      end
      raise "Operación imprevista" unless op=="getEstatusCFDI"
      uuid,xml=issued.fetch(original)
      Nokogiri::XML("<return><status>307</status><uuid>"+uuid+"</uuid><cfdiTimbrado>"+Base64.strict_encode64(xml)+"</cfdiTimbrado></return>").root
    end
    worker=Fiscal::Worker.new(@db,Fiscal::TestPac.new(client),"AAA010101AAA","XAXX010101000")
    worker.register("v",RAW)
    assert_raises(Fiscal::ContractError) { worker.stamp("v",recover_only:true) }
    assert_raises(Net::ReadTimeout) { worker.stamp("v") }
    assert_nil worker.record("v")["uuid"]
    recovered=worker.stamp("v",recover_only:true)
    assert_equal UUID,recovered["uuid"]
    assert_equal STAMP,Base64.strict_decode64(worker.record("v")["stamped_b64"])
    assert_equal recovered,worker.stamp("v",recover_only:true)
    assert_equal [["timbrar",RAW],["getEstatusCFDI",RAW]],calls
    assert_equal 1,issued.size
  end
  def test_killed_worker_leaves_an_intent_and_ordinary_retry_only_recovers
    @worker.register("v",RAW)
    accepted=File.join(@dir,"accepted")
    pid=fork do
      child_db=Database.new(File.join(@dir,"ensayo.sqlite"))
      dying_pac=Object.new
      dying_pac.define_singleton_method(:stamp) do |bytes|
        File.open(accepted,"wb",0600) { |f| f.write(bytes); f.flush; f.fsync }
        Process.kill("KILL",Process.pid)
      end
      Fiscal::Worker.new(child_db,dying_pac,"AAA010101AAA","XAXX010101000").stamp("v")
      exit! 1
    end
    _,status=Process.wait2(pid)
    assert_equal Signal.list["KILL"],status.termsig
    assert_equal RAW,File.binread(accepted)
    assert_equal "timbrado_pendiente",@worker.record("v")["state"]
    assert_raises(Fiscal::ContractError) { @worker.stamp("v") }
    assert_empty @soap.calls
    @db.rows("UPDATE fiscal_test_invoices SET lease_until=? WHERE sale='v'",(Time.now.utc-1).iso8601(6))
    observed=[]
    read_only_pac=Object.new
    read_only_pac.define_singleton_method(:recover) do |bytes|
      observed << bytes
      raise "El original difiere del recibido" unless bytes==File.binread(accepted)
      [UUID,STAMP,"timbrado"]
    end
    restarted=Fiscal::Worker.new(@db,read_only_pac,"AAA010101AAA","XAXX010101000")
    restored=restarted.stamp("v")
    assert_equal UUID,restored["uuid"]
    assert_equal restored,restarted.stamp("v",recover_only:true)
    assert_equal [RAW],observed
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM fiscal_test_events WHERE operation='timbrar' AND result='envio'")["n"]
    assert_equal STAMP,Base64.strict_decode64(restarted.record("v")["stamped_b64"])
  end

  def test_process_dies_before_network_and_no_lookup_match_cannot_trigger_issuance
    @worker.register("v",RAW)
    pid=fork do
      child_db=Database.new(File.join(@dir,"ensayo.sqlite"))
      child=Fiscal::Worker.new(child_db,@soap,"AAA010101AAA","XAXX010101000")
      # stamp validates the signed original after committing its lease and
      # before calling the PAC. Stop the process exactly at that boundary.
      child.define_singleton_method(:validate_transport_original) { |_,_| Process.kill("KILL",Process.pid) }
      child.stamp("v")
      exit! 1
    end
    _,status=Process.wait2(pid)
    assert_equal Signal.list["KILL"],status.termsig
    @db.rows("UPDATE fiscal_test_invoices SET lease_until=? WHERE sale='v'",(Time.now.utc-1).iso8601(6))
    [false,true,false].each do |explicit|
      assert_raises(Fiscal::ProviderError) { @worker.stamp("v",recover_only:explicit) }
      assert_nil @worker.record("v")["uuid"]
    end
    assert_equal %w[getEstatusCFDI getEstatusCFDI getEstatusCFDI],@soap.calls.map(&:first)
    assert_equal "timbrado_por_verificar",@worker.record("v")["state"]
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM fiscal_test_events WHERE operation='timbrar' AND result='envio'")["n"]
  end

  def test_competing_worker_cannot_send_or_overwrite_recovered_state
    @worker.register("v",RAW)
    entered,release=Queue.new,Queue.new
    calls=[]
    pac=Object.new
    pac.define_singleton_method(:stamp) do |original|
      calls << ["timbrar",original]
      entered << true
      release.pop
      raise Net::ReadTimeout
    end
    pac.define_singleton_method(:recover) do |original|
      calls << ["recuperar",original]
      [UUID,STAMP,"cancelado"]
    end
    other=Database.new(File.join(@dir,"ensayo.sqlite"))
    slow=Fiscal::Worker.new(other,pac,"AAA010101AAA","XAXX010101000")
    contender=Fiscal::Worker.new(@db,pac,"AAA010101AAA","XAXX010101000")
    thread=Thread.new { assert_raises(Net::ReadTimeout) { slow.stamp("v") } }
    begin
      Timeout.timeout(5) { entered.pop }
      assert_raises(Fiscal::ContractError) { contender.stamp("v") }
      @db.rows("UPDATE fiscal_test_invoices SET lease_until=? WHERE sale='v'",(Time.now.utc-1).iso8601(6))
      assert_equal "cancelado",contender.stamp("v")["state"]
    ensure
      release << true
      Timeout.timeout(5) { thread.value }
      other.close
    end
    assert_equal "cancelado",contender.stamp("v")["state"]
    assert_equal [["timbrar",RAW],["recuperar",RAW]],calls
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM fiscal_test_events WHERE result='envio'")["n"]
  end

  def test_changed_stored_original_is_never_sent_to_recovery
    @worker.register("v",RAW)
    @soap.lose_issue=true
    assert_raises(Net::ReadTimeout) { @worker.stamp("v") }
    @db.rows("UPDATE fiscal_test_invoices SET original_b64=? WHERE sale='v'",Base64.strict_encode64(RAW.sub("10.00","11.00")))
    assert_raises(Fiscal::ContractError) { @worker.stamp("v") }
    assert_equal ["timbrar"],@soap.calls.map(&:first)
    assert_nil @worker.record("v")["uuid"]
  end

  def test_cancellation_status_preserves_receipt_and_transaction_id
    @worker.register("v",RAW)
    @worker.stamp("v")
    assert_raises(ArgumentError) { @worker.cancel("v","01") }
    assert_equal TX,@worker.cancel("v","02")["transaction_id"]
    assert_equal "cancelacion_en_proceso",@worker.cancel("v","02")["state"]
    assert_equal TX,@soap.calls.find { |op,_| op=="getStatusCancelacionAsincrona" }[1]["consulta"]
    assert_raises(Fiscal::ContractError) { @worker.cancel("v","03") }
    @soap.cancelled=true
    assert_equal "cancelado",@worker.status("v")["state"]
    assert_includes Base64.strict_decode64(@worker.record("v")["ack_b64"]),UUID
    assert_equal 1,@soap.calls.count { |op,_| op=="cancelarAsincrono" }
  end
  def test_unknown_cancellation_polls_instead_of_sending_another_request
    @worker.register("v",RAW)
    @worker.stamp("v")
    @soap.lose_cancel=true
    assert_raises(Net::ReadTimeout) { @worker.cancel("v","02") }
    assert_equal "cancelacion_por_verificar",@worker.record("v")["state"]
    assert_equal "cancelacion_en_proceso",@worker.cancel("v","02")["state"]
    assert_equal 1,@soap.calls.count { |op,_| op=="cancelarAsincrono" }
  end

  def test_cancel_rejection_reports_only_whitelisted_field_names
    client=Object.new
    client.define_singleton_method(:call) do |_,params|
      raise "Faltan los campos de prueba" unless params.values_at("csdCer","csdKey","csdPassword")==%w[cer-simulado llave-simulada clave-simulada]
      Nokogiri::XML("<return><status>611</status><mensaje>Falta emailNotifica; datos privados clave-simulada</mensaje></return>").root
    end
    pac=Fiscal::TestPac.new(client,cancellation_fields:{"csdCer"=>"cer-simulado","csdKey"=>"llave-simulada","csdPassword"=>"clave-simulada"})
    failure=assert_raises(Fiscal::ProviderError) { pac.cancel(UUID,"AAA010101AAA","02",nil) }
    assert_equal "Código PAC 611 (emailNotifica)",failure.message
  end
end

class FiscalSoapContractTest < Minitest::Test
  WSDL=<<~XML
    <definitions xmlns="http://schemas.xmlsoap.org/wsdl/" xmlns:w="urn:test" xmlns:x="http://www.w3.org/2001/XMLSchema" xmlns:s="http://schemas.xmlsoap.org/wsdl/soap/">
      <types><x:schema targetNamespace="urn:test" elementFormDefault="qualified"><x:element name="getStatusCancelacionAsincrona"><x:complexType><x:sequence>
      <x:element name="user"/><x:element name="pass"/><x:element name="uuid"/><x:element name="properties" minOccurs="0"/></x:sequence></x:complexType></x:element></x:schema></types>
      <message name="Consulta"><part name="p" element="w:getStatusCancelacionAsincrona"/></message>
      <portType name="Cancelacion"><operation name="getStatusCancelacionAsincrona"><input message="w:Consulta"/></operation></portType>
      <binding name="TestSoap" type="w:Cancelacion"><operation name="getStatusCancelacionAsincrona"><s:operation soapAction="urn:getStatusCancelacionAsincrona"/></operation></binding>
    </definitions>
  XML
  def test_live_contract_names_order_namespace_and_action
    client=Fiscal::TestSoap.new("usuario-simulado","clave<&")
    xml,action=client.envelope(client.xml(WSDL),"getStatusCancelacionAsincrona",{"consulta"=>"transaccion"})
    content=client.xml(xml).at_xpath("//*[local-name()='getStatusCancelacionAsincrona']")
    assert_equal "urn:getStatusCancelacionAsincrona",action
    assert_equal %w[user pass uuid],content.element_children.map(&:name)
    assert_equal ["usuario-simulado","clave<&","transaccion"],content.element_children.map(&:text)
    assert content.element_children.all? { |c| c.namespace.href=="urn:test" }
    assert_raises(Fiscal::ContractError) { client.envelope(client.xml(WSDL),"otro",{}) }
    assert_raises(Fiscal::ContractError) { client.envelope(client.xml(WSDL),"getStatusCancelacionAsincrona",{"campo_no_definido"=>"valor"}) }
  end
  def test_wrapped_lookup_uses_schema_namespace_of_each_type
    types='<x:element name="request" type="w:RequestBuscar"/>'
    nested='<x:complexType name="RequestBuscar"><x:sequence><x:element name="usuario"/><x:element name="password"/><x:element name="parametros" type="w:ParametrosBuscar"/></x:sequence></x:complexType><x:complexType name="ParametrosBuscar"><x:sequence><x:element name="emisorRFC"/><x:element name="uuid"/></x:sequence></x:complexType>'
    contract=WSDL.gsub("getStatusCancelacionAsincrona","buscar").sub(/<x:element name="user"\/>.*?<\/x:sequence>/,types+"</x:sequence>").sub("</x:schema>",nested+"</x:schema>")
    client=Fiscal::TestSoap.new("prueba","clave")
    bytes,=client.envelope(client.xml(contract),"buscar",{"parametros"=>{"uuid"=>"folio","emisorRFC"=>"emisor"}})
    doc=client.xml(bytes)
    assert_equal ["prueba","clave","emisor","folio"],doc.xpath("//*[local-name()='request']//*[not(*)]").map(&:text)
  end
end
