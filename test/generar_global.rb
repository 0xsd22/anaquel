require "minitest/autorun"
require_relative "../fiscal/generar_global"
require "securerandom"

class GlobalGeneratorTest < Minitest::Test
  NS=Fiscal::SandboxSigner::CFDI
  def generate(tickets,**overrides)
    generator=Fiscal::GlobalGenerator.new(issuer:Fiscal::SandboxSigner::ISSUER,issued_at:Time.new(2026,3,2,10,30))
    generator.build(**{id:SecureRandom.uuid,day:"2026-02-28",forma_pago:"28",tickets:tickets}.merge(overrides))
  end

  def ticket(lines)
    {id:SecureRandom.uuid,total_centavos:lines.sum{|line|line[:total_centavos]},lines:lines}
  end

  def test_multiple_tickets_with_discount_exemption_zero_and_non_taxable_sales
    first=ticket([{iva:"16",lista_centavos:13920,total_centavos:11600},{iva:"exento",total_centavos:5000}])
    second=ticket([{iva:"0",total_centavos:2500},{iva:"no_objeto",total_centavos:7500}])
    root=generate([second,first]).root
    assert_equal %w[270.00 20.00 266.00 28],%w[SubTotal Descuento Total FormaPago].map{|key|root[key]}
    global=root.at_xpath("./c:InformacionGlobal",NS)
    assert_equal %w[01 02 2026],%w[Periodicidad Meses Año].map{|key|global[key]}
    concepts=root.xpath("./c:Conceptos/c:Concepto",NS)
    assert_equal [first[:id],second[:id]].sort,concepts.map{|x|x["NoIdentificacion"]}
    assert concepts.all?{|x|x["Descripcion"]=="Venta" && x["ObjetoImp"]=="02"}
    taxes=root.xpath("./c:Impuestos/c:Traslados/c:Traslado",NS)
    assert_equal [["0.000000","25.00","0.00"],["0.160000","100.00","16.00"],[nil,"50.00",nil]],taxes.map{|x|%w[TasaOCuota Base Importe].map{|key|x[key]}}
    assert_equal "16.00",root.at_xpath("./c:Impuestos",NS)["TotalImpuestosTrasladados"]
  end

  def test_implicit_tax_is_never_added_and_fractional_cent_tax_is_rounded_after_aggregation
    exempt=generate([ticket([{iva:"no_objeto",total_centavos:100}])]).root
    assert_equal "01",exempt.at_xpath(".//c:Concepto",NS)["ObjetoImp"]
    assert_empty exempt.xpath(".//c:Impuestos",NS)
    root=generate(Array.new(3){ticket([{iva:"16",total_centavos:1}])}).root
    assert_equal "0.03",root["Total"]
    assert_equal "0.00",root.at_xpath("./c:Impuestos",NS)["TotalImpuestosTrasladados"]
  end

  def test_inconsistent_sources_fail_before_signature
    row=ticket([{iva:"exento",total_centavos:100}])
    [[],[row,row],[row.merge(total_centavos:99)],[ticket([{iva:"desconocido",total_centavos:100}])],
      [ticket([{iva:"16",lista_centavos:10,total_centavos:100}])]].each do |bad|
      assert_raises(Fiscal::GlobalGenerator::Invalid){generate(bad)}
    end
    assert_raises(Fiscal::GlobalGenerator::Invalid){generate([row],day:"2026-02-31")}
    assert_raises(Fiscal::GlobalGenerator::Invalid){generate([row],day:"2026-03-03")}
    assert_raises(Fiscal::GlobalGenerator::Invalid){generate([row],forma_pago:"99")}
  end
end
