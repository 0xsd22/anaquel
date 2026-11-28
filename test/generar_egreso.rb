require "minitest/autorun"
require_relative "../store"
require_relative "../fiscal/generar_egreso"
require_relative "fixtures/factura_impresa"

class GeneratedCreditTest < Minitest::Test
  NS=Fiscal::CreditGenerator::NS
  TRANSFER="c:Impuestos/c:Traslados/c:Traslado"
  def setup
    @db=Database.new(":memory:")
    @db.rows("CREATE TABLE sale_lines(sale TEXT,book TEXT,code TEXT)")
    @db.rows("CREATE TABLE refunds(id TEXT,sale TEXT,book TEXT,quantity INTEGER)")
    @db.rows("CREATE TABLE fiscal_test_credit_notes(refund TEXT,sale TEXT,source_uuid TEXT,xml_sha TEXT,original_b64 TEXT)")
    @sale=SecureRandom.uuid
    @uuid=SecureRandom.uuid.upcase
    @refund=SecureRandom.uuid
    @time=Time.iso8601("2026-11-27T12:01:00-06:00")
    @receiver={"rfc"=>"URE180429TM6","nombre"=>"RECEPTOR","cp"=>"86991","regimen"=>"601","uso"=>"G01"}
    @original=PrintedInvoiceFixture.original(sale:@sale,receiver:@receiver,seal:Base64.strict_encode64("Sello de prueba"),certificate:"Y2VydA==")
    @db.rows("INSERT INTO sale_lines VALUES(?,?,?)",@sale,"A","A-01")
  end
  def teardown
    @db.close
  end

  # The first of two different sale concepts is discounted and bears 16% IVA.
  def credit(qty:1,sold:3,unit_cents:11600,other_refunds:[],vat:"16",unit:"125.00",amount:"375.00",discount:"75.00",tax:"48.00")
    @db.rows("DELETE FROM refunds")
    @db.rows("INSERT INTO refunds VALUES(?,?,?,?)",@refund,@sale,"A",qty)
    other_refunds.each{|n|@db.rows("INSERT INTO refunds VALUES(?,?,?,?)",SecureRandom.uuid,@sale,"A",n)}
    doc=Nokogiri::XML(@original)
    root=doc.root
    line=root.at_xpath("c:Conceptos/c:Concepto",NS)
    line["Cantidad"]=sold.to_s;line["NoIdentificacion"]="A-01"
    line["ValorUnitario"]=unit;line["Importe"]=amount
    line["Descuento"]=discount if discount
    second=line.next_element;second["NoIdentificacion"]="B-01"
    base=Rational(amount)-Rational(discount || "0")
    tr=line.at_xpath(TRANSFER,NS)
    head=root.at_xpath(TRANSFER,NS)
    if vat=="no_objeto"
      line["ObjetoImp"]="01";tr.parent.parent.remove;head.remove
    elsif vat=="exento"
      tr["TipoFactor"]="Exento";tr.remove_attribute("TasaOCuota");tr.remove_attribute("Importe");tr["Base"]=base.to_f.to_s
      head.remove
      root.at_xpath(TRANSFER,NS)["Base"]=format("%.2f",(base+Rational("47.50")).round(2))
    else
      [tr,head].each{|t|t["TasaOCuota"]=vat=="0" ? "0.000000" : "0.160000"}
      tr["Base"]=format("%.6f",base);tr["Importe"]=tax
      head["Base"]=format("%.2f",base.round(2));head["Importe"]=format("%.2f",Rational(tax).round(2))
    end
    header_tax=root.at_xpath("c:Impuestos",NS)
    if %w[exento no_objeto].include?(vat)
      header_tax.remove_attribute("TotalImpuestosTrasladados")
    else
      header_tax["TotalImpuestosTrasladados"]=format("%.2f",Rational(tax).round(2))
    end
    root["SubTotal"]=format("%.2f",(Rational(amount)+Rational("47.50")).round(2))
    root["Descuento"]=format("%.2f",Rational(discount).round(2)) if discount
    root["Total"]=format("%.2f",Rational(root["SubTotal"])-Rational(root["Descuento"] || "0")+Rational(header_tax["TotalImpuestosTrasladados"] || "0"))
    yield doc if block_given?
    xml=doc.to_xml
    @source=@receiver.merge("sale"=>@sale,"state"=>"timbrado","total"=>(Rational(root["Total"])*100).to_i,"original_b64"=>Base64.strict_encode64(xml),
      "stamped_b64"=>Base64.strict_encode64(PrintedInvoiceFixture.stamped(xml,uuid:@uuid)),"source_xml_sha"=>Digest::SHA256.hexdigest(xml),
      "source_uuid"=>@uuid,"book"=>"A","code"=>"A-01","sold_quantity"=>sold,"quantity"=>qty,"price"=>unit_cents,"amount"=>qty*unit_cents)
    build
  end
  def build
    Fiscal::CreditGenerator.build(db:@db,refund:@refund,source:@source,issued_at:@time).root
  end
  def test_partial_discounted_mixed_tax_income_and_repeated_returns
    note=credit(other_refunds:[1])
    assert_equal %w[E ENSAYONC G02 01], [note["TipoDeComprobante"],note["Serie"],note.at_xpath("c:Receptor",NS)["UsoCFDI"],note.at_xpath("c:CfdiRelacionados",NS)["TipoRelacion"]]
    assert_equal [@refund.delete("-").upcase,@uuid,"03","125.00","25.00","116.00"],
      [note["Folio"],note.at_xpath("c:CfdiRelacionados/c:CfdiRelacionado",NS)["UUID"],note["FormaPago"],note["SubTotal"],note["Descuento"],note["Total"]]
    lines=note.xpath("c:Conceptos/c:Concepto",NS)
    assert_equal 1,lines.size
    assert_equal ["A-01","1","125.00","125.00","25.00"],%w[NoIdentificacion Cantidad ValorUnitario Importe Descuento].map{|k|lines.first[k]}
    assert_equal ["100.00","16.00","0.160000"],%w[Base Importe TasaOCuota].map{|k|lines.first.at_xpath(TRANSFER,NS)[k]}
    assert_equal "16.00",note.at_xpath("c:Impuestos",NS)["TotalImpuestosTrasladados"]
    assert_nil note.at_xpath("c:Complemento",NS)
    assert_nil note["Sello"]
    assert_equal note.to_xml,build.to_xml
    whole=credit(qty:3)
    assert_equal %w[375.00 75.00 348.00],%w[SubTotal Descuento Total].map{|k|whole[k]}
  end

  def test_no_tax_zero_and_exempt_preserve_original_treatment
    %w[0 exento no_objeto].each do |vat|
      note=credit(sold:2,vat:vat,unit_cents:1000,unit:"10.00",amount:"20.00",discount:nil,tax:"0")
      assert_equal "10.00",note["Total"]
      assert_nil note["Descuento"]
      group=note.at_xpath(TRANSFER,NS)
      if vat=="no_objeto"
        assert_nil group
        assert_nil note.at_xpath("c:Conceptos/c:Concepto/c:Impuestos",NS)
      elsif vat=="exento"
        assert_equal "Exento",group["TipoFactor"]
        assert_nil group["Importe"]
        assert_nil note.at_xpath("c:Impuestos",NS)["TotalImpuestosTrasladados"]
      else
        assert_equal %w[Tasa 0.000000 0.00],%w[TipoFactor TasaOCuota Importe].map{|k|group[k]}
      end
    end
  end

  def test_reject_duplicated_code_and_unverifiable_original
    assert_raises(Fiscal::CreditGenerator::Invalid){credit{|d|d.xpath("//c:Concepto",NS).last["NoIdentificacion"]="A-01"}}
    credit
    @source["stamped_b64"]=Base64.strict_encode64(Base64.strict_decode64(@source["stamped_b64"]).sub("Cuaderno","Otro"))
    assert_raises(Fiscal::CreditGenerator::Invalid){build}
    @db.rows("INSERT INTO sale_lines VALUES(?,?,?)",@sale,"otro","A-01")
    assert_raises(Fiscal::CreditGenerator::Invalid){credit}
  end

  def test_unsupported_fiscal_treatment_and_payment_method_need_review
    assert_raises(Fiscal::CreditGenerator::Invalid){credit{|doc|doc.root["MetodoPago"]="PPD"}}
    assert_raises(Fiscal::CreditGenerator::Invalid){credit{|doc|doc.root["FormaPago"]="99"}}
    err=assert_raises(Fiscal::CreditGenerator::Invalid) do
      credit do |doc|
        [doc.root.at_xpath(TRANSFER,NS),doc.root.at_xpath("c:Conceptos/c:Concepto/"+TRANSFER,NS)].each{|row|row["Impuesto"]="003"}
      end
    end
    assert_match(/tratamiento fiscal/,err.message)
    assert_raises(Fiscal::CreditGenerator::Invalid){credit(tax:"48.01")}
  end

  def test_individually_refunded_books_cannot_exceed_shared_income_tax_group
    # Three $1.00 books, each carrying IVA of $0.137931. The stamped group
    # is $0.41; a third separately rounded credit would bring it to $0.42.
    note=credit(qty:1,sold:1,unit_cents:100,unit:"0.862069",amount:"0.862069",discount:nil,tax:"0.137931") do |doc|
      root=doc.root
      first=root.at_xpath("c:Conceptos/c:Concepto",NS)
      first.next_element.remove
      %w[B C].each do |book|
        copy=first.dup;copy["NoIdentificacion"]=book+"-01";first.parent.add_child(copy)
      end
      group=root.at_xpath(TRANSFER,NS)
      group.next_element.remove
      group["Base"]="2.59";group["Importe"]="0.41";root.at_xpath("c:Impuestos",NS)["TotalImpuestosTrasladados"]="0.41"
      root["SubTotal"]="2.59";root["Total"]="3.00"
    end
    %w[B C].each do |book|
      bytes=note.document.to_xml
      assert_equal ["1.00","0.14"],[note["Total"],note.at_xpath(TRANSFER,NS)["Importe"]]
      @db.rows("INSERT INTO fiscal_test_credit_notes VALUES(?,?,?,?,?)",@refund,@sale,@uuid,Digest::SHA256.hexdigest(bytes),Base64.strict_encode64(bytes))
      @refund=SecureRandom.uuid
      code=book+"-01"
      @db.rows("INSERT INTO refunds VALUES(?,?,?,?)",@refund,@sale,book,1)
      @db.rows("INSERT INTO sale_lines VALUES(?,?,?)",@sale,book,code)
      @source.merge!("book"=>book,"code"=>code)
      if book=="B"
        note=build
      else
        err=assert_raises(Fiscal::CreditGenerator::Invalid){build}
        assert_equal Fiscal::CreditGenerator::ROUNDING,err.message
      end
    end
  end

  def test_detect_partial_rounding_even_when_refunds_match_gross_cents
    # Three refunds of $1.00 would each show 14 cents of IVA. The income only carried 41.
    options={sold:3,unit_cents:100,unit:"0.862069",amount:"2.586207",discount:nil,tax:"0.413793"}
    err=assert_raises(Fiscal::CreditGenerator::Invalid){credit(**options,other_refunds:[1])}
    assert_equal Fiscal::CreditGenerator::ROUNDING,err.message
    assert_equal "3.00",credit(**options,qty:3)["Total"]
    assert_raises(Fiscal::CreditGenerator::Invalid){credit(unit_cents:11500)}
    assert_raises(Fiscal::CreditGenerator::Invalid){credit(qty:2,other_refunds:[2])}
  end
end
