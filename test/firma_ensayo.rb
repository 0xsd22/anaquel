require "minitest/autorun"
require "tmpdir"
require_relative "../fiscal/preparar_firma_ensayo"

class SandboxSignerTest < Minitest::Test
  def test_fixed_test_issuer_scoped_catalog_and_offline_chain
    kit=ENV.fetch("ANAQUEL_KIT_SAT_PRUEBA","/private/tmp/anaquel-runtime/sat-test-csd.zip")
    styles=ENV.fetch("ANAQUEL_XSLT_PRUEBA","/private/tmp/anaquel-fiscal-public-test/xslt")
    env=%w[ANAQUEL_FACTURA_ENSAYO ANAQUEL_FIRMA_ENSAYO_DIR SF_TEST_ISSUER SF_TEST_RECIPIENT].to_h{|key|[key,ENV[key]]}
    Dir.mktmpdir("firma-ensayo-") do |dir|
      signer=Fiscal::SandboxSigner
      signer.prepare(dir,kit,styles)
      ENV.update("ANAQUEL_FACTURA_ENSAYO"=>"1","ANAQUEL_FIRMA_ENSAYO_DIR"=>dir,"SF_TEST_ISSUER"=>SatPublicFixture::ISSUER,"SF_TEST_RECIPIENT"=>SatPublicFixture::RECIPIENT)
      ref=SatPublicFixture.new(kit)
      xml=ref.signed_xml({"at"=>Time.now.utc.iso8601,"id"=>"f737f318-4fd1-4f4f-ad02-b7bf89195bce"},File.join(styles,signer::ROOT_XSLT))
      xml=Nokogiri::XML(xml){|config|config.strict.nonet}
      expected=xml.root["Sello"]
      %w[NoCertificado Certificado Sello].each{|attr|xml.root.remove_attribute(attr)}
      File.write(File.join(dir,"catalogo.json"),JSON.generate("Sucursal A"=>{"001"=>{"iva"=>"0"}}))
      instance=signer.from_env
      assert_equal({"001"=>{"iva"=>"0"}},instance.mappings("Sucursal A"))
      assert_equal({},instance.mappings("Sucursal B"))
      path=File.join(dir,"catalogo.json")
      File.write(path,"{")
      assert_raises(signer::Invalid){instance.mappings("Sucursal A")}
      File.write(path,JSON.generate("Sucursal A"=>[]))
      assert_raises(signer::Invalid){instance.mappings("Sucursal A")}
      File.unlink(path)
      assert signer.configured?
      assert_equal({},signer.from_env.mappings("Sucursal A"))
      assert_equal expected,Nokogiri::XML(instance.seal(xml)).root["Sello"]
      assert_raises(signer::Invalid){instance.sign_credit(xml)}
      credit=xml.dup
      credit.root["TipoDeComprobante"]="E"
      credit.root["Serie"]="ENSAYONC"
      credit.at_xpath("//c:Receptor",signer::CFDI)["UsoCFDI"]="G02"
      group=Nokogiri::XML::Node.new("CfdiRelacionados",credit)
      group.namespace=credit.root.namespace
      group["TipoRelacion"]="01"
      related=Nokogiri::XML::Node.new("CfdiRelacionado",credit)
      related.namespace=credit.root.namespace
      related["UUID"]="061986A3-E5A8-40CE-8453-513F79E9B34A"
      group.add_child(related)
      credit.at_xpath("//c:Emisor",signer::CFDI).add_previous_sibling(group)
      signed_credit=instance.sign_credit(credit)
      signed_root=Nokogiri::XML(signed_credit).root
      assert ref.cert.public_key.verify(OpenSSL::Digest::SHA256.new,Base64.strict_decode64(signed_root["Sello"]),
        ref.cadena(File.join(styles,signer::ROOT_XSLT),signed_credit))
      assert_raises(signer::Invalid){instance.seal(credit)}
      wrong_receiver=credit.dup
      wrong_receiver.at_xpath("//c:Receptor",signer::CFDI)["Rfc"]="XAXX010101000"
      assert_raises(signer::Invalid){instance.sign_credit(wrong_receiver)}
      group.add_child(related.dup)
      assert_raises(signer::Invalid){instance.sign_credit(credit)}
      xml.at_xpath("//c:Receptor",signer::CFDI)["Rfc"]="XAXX010101000"
      assert_raises(signer::Invalid){instance.seal(xml)}
      ENV["SF_TEST_ISSUER"]="OTRO";refute signer.configured?
      ENV["SF_TEST_ISSUER"]=SatPublicFixture::ISSUER
      ENV["ANAQUEL_FACTURA_ENSAYO"]="0";assert_raises(signer::Invalid){signer.from_env}
      ENV["ANAQUEL_FACTURA_ENSAYO"]="1"
      File.open(File.join(dir,"xslt",signer::ROOT_XSLT),"ab"){|f|f.write(" ")}
      assert_raises(signer::Invalid){signer.from_env}
      File.write(File.join(dir,"csd.cer"),"otro certificado")
      assert_raises(signer::Invalid){signer.from_env}
    end
  ensure
    env&.each{|key,value|ENV[key]=value}
  end
end
