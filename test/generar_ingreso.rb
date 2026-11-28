require "minitest/autorun"
require_relative "../store"
require_relative "../fiscal/generar_ingreso"

class TestGeneratedIncome < Minitest::Test
  C={"c"=>Fiscal::IncomeGenerator::CFDI}.freeze
  RECEIVER={"rfc"=>"URE180429TM6","nombre"=>"RECEPTOR DE ENSAYO","cp"=>"86991","regimen"=>"601","uso"=>"G01"}.freeze
  ISSUER={"rfc"=>"EKU9003173C9","nombre"=>"EMISOR DE ENSAYO","regimen"=>"601","cp"=>"42501"}.freeze
  TIME=Time.iso8601("2026-11-27T16:30:06-06:00")
  INVALID=Fiscal::IncomeGenerator::Invalid

  def setup
    @db=Database.new(":memory:")
    @db.setup
    @store=Store.new(@db,{"role"=>"gerencia","location"=>"Ensayo","operator"=>"Encargada de ensayo"})
    @shift=write("turnos/abrir",{"opening"=>0}).fetch("turno").fetch("id")
    @map={}
  end
  def teardown
    @db.close
  end
  def write(action,body)
    @store.write(action,SecureRandom.uuid,body)
  end

  def item(id,vat,charged,qty=1,list:nil)
    @db.rows("INSERT INTO books(id,code,title,author,price) VALUES(?,?,?,'',?)",id,"SKU-"+id,"Libro <"+id+"> & papel",list||charged)
    @db.rows("INSERT INTO stock(book,location,quantity) VALUES(?,'Ensayo',?)",id,qty)
    if list
      # Native checkout reads currently applicable promotions and saves both prices.
      @db.rows("INSERT INTO discounts VALUES(?,?,'Ensayo',?,'2000','2100','Promoción','Gerente','2026')",SecureRandom.uuid,id,charged)
    end
    @map[id]={"clave_prod_serv"=>"55101500","clave_unidad"=>"H87","unidad"=>"Pieza","iva"=>vat}
    {"book"=>id,"price"=>charged,"quantity"=>qty}
  end

  def checkout(items,payments=nil,card:nil)
    payments||={"efectivo"=>items.sum{|i|i.fetch("price")*i.fetch("quantity")}}
    body={"shift"=>@shift,"items"=>items,"payments"=>payments}
    body["tarjeta_tipo"]=card if card
    @sale=write("ventas",body).fetch("id")
    id=write("facturacion/solicitudes",{"venta"=>@sale,"receptor"=>RECEIVER}).fetch("folio")
    @request=@db.one("SELECT * FROM invoice_requests WHERE id=?",id)
  end

  def build(**kwargs)
    options={db:@db,request:@request,issuer:ISSUER,mappings:@map,issued_at:TIME}
    Fiscal::IncomeGenerator.build(**options.merge(kwargs))
  end
  def attrs(node)
    node.attributes.transform_values(&:value)
  end
  def line(root,sku)
    root.at_xpath("./c:Conceptos/c:Concepto[@NoIdentificacion='SKU-"+sku+"']",C)
  end

  def test_native_checkout_snapshots_discount_four_tax_treatments_and_mixed_tender
    checkout([item("A","16",11600,2,list:14500),item("B","0",500,2),item("C","exento",1500),item("D","no_objeto",2900)],
             {"efectivo"=>6600,"tarjeta"=>22000},card:"debito")
    @db.rows("UPDATE books SET title='Título actualizado',code='OTRO-'||id,price=1")
    @db.rows("UPDATE discounts SET price=1")
    doc=build
    root=doc.root
    assert_equal Fiscal::IncomeGenerator::CFDI,root.namespace.href
    assert_equal ["I","4.0","MXN","28","PUE","01",@sale.delete("-").upcase,"2026-11-27T16:30:06","304.00","50.00","286.00","42501"],
      %w[TipoDeComprobante Version Moneda FormaPago MetodoPago Exportacion Folio Fecha SubTotal Descuento Total LugarExpedicion].map{|k|root[k]}
    refute root["Certificado"]
    refute root["Sello"]
    assert_equal RECEIVER.values, %w[Rfc Nombre DomicilioFiscalReceptor RegimenFiscalReceptor UsoCFDI].map{|k|root.at_xpath("c:Receptor",C)[k]}
    concepts=root.xpath("c:Conceptos/c:Concepto",C)
    assert_equal %w[SKU-A SKU-B SKU-C SKU-D],concepts.map{|r|r["NoIdentificacion"]}
    assert_equal ["2","125.00","250.00","50.00","Libro <A> & papel","H87","Pieza","02"],
      attrs(line(root,"A")).values_at("Cantidad","ValorUnitario","Importe","Descuento","Descripcion","ClaveUnidad","Unidad","ObjetoImp")
    transfer="c:Impuestos/c:Traslados/c:Traslado"
    assert_equal ["200.00","002","Tasa","0.160000","32.00"],attrs(line(root,"A").at_xpath(transfer,C)).values_at("Base","Impuesto","TipoFactor","TasaOCuota","Importe")
    assert_equal ["10.00","0.000000","0.00"],attrs(line(root,"B").at_xpath(transfer,C)).values_at("Base","TasaOCuota","Importe")
    assert_equal({"Base"=>"15.00","Impuesto"=>"002","TipoFactor"=>"Exento"},attrs(line(root,"C").at_xpath(transfer,C)))
    assert_equal "01",line(root,"D")["ObjetoImp"]
    assert_nil line(root,"D").at_xpath("c:Impuestos",C)
    assert_equal 3,root.xpath(transfer,C).size
    assert_equal "32.00",root.at_xpath("c:Impuestos",C)["TotalImpuestosTrasladados"]
    assert_equal doc.to_xml,build.to_xml
    assert_equal 0,@db.one("SELECT COUNT(*) n FROM invoice_request_documents")["n"]
  end

  def test_group_rounding_and_large_quantity_six_decimals
    checkout([item("A","16",1,9999),item("B","16",99,3)])
    root=build.root
    amounts=root.xpath("c:Conceptos/c:Concepto",C).map{|r|Rational(r["Importe"])}
    assert_equal [Rational(9999,116).round(6),Rational(297,116).round(6)],amounts
    unit=Rational(line(root,"A")["ValorUnitario"])
    assert_equal Rational(1,116).round(6),unit
    assert_equal Rational(10296,100),Rational(root["Total"])
    group=root.xpath("c:Impuestos/c:Traslados/c:Traslado",C)
    assert_equal 1,group.size
    assert_equal amounts.sum.round(2),Rational(group.first["Base"])
    assert_equal (Rational(root["SubTotal"])+Rational(group.first["Importe"])),Rational(root["Total"])
  end

  def test_tax_rounds_after_grouping_instead_of_per_line
    checkout([item("A","16",4),item("B","16",4)])
    root=build.root
    tax=root.at_xpath("c:Impuestos",C)
    assert_equal ["0.07","0.08","0.01"],[root["SubTotal"],root["Total"],tax["TotalImpuestosTrasladados"]]
    local=root.xpath("c:Conceptos/c:Concepto/c:Impuestos/c:Traslados/c:Traslado",C)
    assert_equal [Rational(1,100),Rational(1,100)],local.map{|n|Rational(n["Importe"]).round(2)}
    assert_equal Rational(1,100),local.sum{|n|Rational(n["Importe"])}.round(2)
  end

  def test_zero_rate_is_express_while_non_object_has_no_tax_node
    checkout([item("A","0",199),item("B","no_objeto",100)])
    root=build.root
    tax=root.at_xpath("c:Impuestos",C)
    assert_equal "0.00",tax["TotalImpuestosTrasladados"]
    grouped=tax.xpath("c:Traslados/c:Traslado",C)
    assert_equal 1,grouped.size
    assert_equal ["1.99","Tasa","0.000000","0.00"],attrs(grouped.first).values_at("Base","TipoFactor","TasaOCuota","Importe")
    assert_nil line(root,"B").at_xpath("c:Impuestos",C)
  end

  def test_largest_payment_card_uncertainty_and_inconsistent_tickets
    checkout([item("A","exento",100)],{"tarjeta"=>80,"efectivo"=>20},card:"credito")
    root=build.root
    assert_equal "04",root["FormaPago"]
    assert_nil root.at_xpath("c:Impuestos",C)["TotalImpuestosTrasladados"]
    @db.rows("UPDATE payments SET amount=50 WHERE sale=?",@sale)
    assert_match(/empatan/,assert_raises(INVALID){build}.message)
    @db.rows("DELETE FROM sale_card_types WHERE sale=?",@sale)
    @db.rows("UPDATE payments SET amount=CASE method WHEN 'tarjeta' THEN 70 ELSE 30 END WHERE sale=?",@sale)
    assert_match(/débito o crédito/,assert_raises(INVALID){build}.message)
    @db.rows("UPDATE payments SET amount=CASE method WHEN 'tarjeta' THEN 20 ELSE 80 END WHERE sale=?",@sale)
    assert_equal "01",build.root["FormaPago"]
    @db.rows("UPDATE payments SET amount=0 WHERE sale=?",@sale)
    assert_match(/pagos registrados/,assert_raises(INVALID){build}.message)
    @db.rows("UPDATE sales SET total=200 WHERE id=?",@sale)
    assert_match(/partidas/,assert_raises(INVALID){build}.message)
  end

  def test_rejects_bad_mapping_request_and_zero_item
    checkout([item("A","no_objeto",100)])
    assert_nil build.root.at_xpath("c:Impuestos",C)
    assert_raises(INVALID){build(mappings:{})}
    assert_raises(INVALID){build(mappings:{"A"=>@map["A"].merge("iva"=>"depende")})}
    assert_raises(INVALID){build(mappings:{"A"=>@map["A"].merge("clave_prod_serv"=>"123")})}
    assert_raises(INVALID){build(mappings:{"A"=>@map["A"].merge("clave_unidad"=>"")})}
    assert_raises(INVALID){build(request:@request.merge("sale"=>SecureRandom.uuid))}
    assert_raises(INVALID){build(request:@request.merge("nombre"=>"Otro receptor"))}
    assert_raises(INVALID){build(request:@request.merge("location"=>"Otra sucursal"))}
    @db.rows("UPDATE sale_lines SET price=0 WHERE sale=?",@sale)
    assert_match(/precio cobrado/,assert_raises(INVALID){build}.message)
  end

  def test_fails_when_group_rounding_cannot_reproduce_paid_total
    checkout([item("A","16",1,1,list:4)])
    assert_match(/redondeo fiscal/,assert_raises(INVALID){build}.message)
  end
end
