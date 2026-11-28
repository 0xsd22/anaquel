require "minitest/autorun"
require_relative "../store"

class CardTypeTest < Minitest::Test
  def setup
    @db=Database.new(":memory:")
    @db.setup
    @cashier=actor("caja","Caja A")
    @manager=actor("gerencia","Gerencia")
    @db.rows("INSERT INTO books VALUES('libro',NULL,'A','Libro de ensayo','Autor',100,NULL)")
    @db.rows("INSERT INTO stock VALUES('libro','Sala',100)")
    @shift=write(@cashier,"turnos/abrir",{"opening"=>1000})["turno"]["id"]
  end
  def teardown
    @db.close
  end
  def actor(role,operator,location="Sala")
    Store.new(@db,{"role"=>role,"operator"=>operator,"location"=>location})
  end
  def write(store,action,data,key=SecureRandom.uuid)
    store.write(action,key,data)
  end
  def cart(q,pay,card=nil)
    data={"shift"=>@shift,"items"=>[{"book"=>"libro","quantity"=>q,"price"=>100}],"payments"=>pay}
    data["tarjeta_tipo"]=card if card
    data
  end

  def test_debit_credit_unknown_returns_and_retries
    body=cart(3,{"efectivo"=>100,"tarjeta"=>200},"debito")
    key=SecureRandom.uuid
    debit=write(@cashier,"ventas",body,key)
    assert_equal debit,write(@cashier,"ventas",body,key)
    assert_equal debit,@cashier.receipt(debit["id"])
    assert_equal [{"method"=>"efectivo","amount"=>100},{"method"=>"tarjeta","amount"=>200,"tarjeta_tipo"=>"debito"}],debit["payments"]
    assert_raises(Invalid) { write(@cashier,"ventas",body.merge("tarjeta_tipo"=>"credito"),key) }
    write(@cashier,"ventas",cart(4,{"tarjeta"=>400},"credito"))
    unknown=write(@cashier,"ventas",cart(2,{"tarjeta"=>200}))
    assert_equal [{"method"=>"tarjeta","amount"=>200}],unknown["payments"]
    write(@cashier,"turnos/cerrar",{"shift"=>@shift,"counted"=>1100})
    second=actor("caja","Caja B")
    next_shift=write(second,"turnos/abrir",{"opening"=>500})["turno"]["id"]
    refund={"sale"=>debit["id"],"book"=>"libro","quantity"=>1,"shift"=>next_shift,"reason"=>"Ensayo","payments"=>{"tarjeta"=>100}}
    refkey=SecureRandom.uuid
    response=write(second,"devoluciones",refund,refkey)
    assert_equal "debito",response["tarjeta_tipo"]
    assert_equal response,write(second,"devoluciones",refund,refkey)
    assert_equal [{"method"=>"tarjeta","amount"=>100,"tarjeta_tipo"=>"debito"}],@manager.report_source("devolucion",response["id"],0)["payments"]
    assert_raises(Invalid) { write(second,"devoluciones",refund.merge("tarjeta_tipo"=>"credito")) }
    cash=write(second,"devoluciones",refund.merge("payments"=>{"efectivo"=>100}))
    refute cash.key?("tarjeta_tipo")
    untyped=write(second,"devoluciones",refund.merge("sale"=>unknown["id"]))
    refute untyped.key?("tarjeta_tipo")
    closed=@manager.report_source("turno",@shift,0)
    assert_equal 800,closed["pagos"]["tarjeta"]
    assert_equal({"debito"=>200,"credito"=>400,"sin_tipo"=>200},closed["tarjeta_detalle"]["pagos"])
    assert_equal 0,closed["diferencia"]
    current=second.summary
    assert_equal({"efectivo"=>100,"tarjeta"=>200},current["devoluciones"])
    assert_equal({"debito"=>100,"credito"=>0,"sin_tipo"=>100},current["tarjeta_detalle"]["devoluciones"])
    assert_equal 400,current["esperado"]
    card_entries=@manager.report("ventas",{},0).select{|r|r["medio"]=="tarjeta"}
    assert_equal [-100,200],card_entries.select{|r|r["tarjeta_tipo"]=="debito"}.map{|r|r["centavos"]}.sort
    period=@manager.sales_totals({})
    assert_equal [0,600,100,400,100,600,7],period.values_at("efectivo","tarjeta","debito","credito","tarjeta_sin_tipo","neto","partidas")
    other=actor("contabilidad","Contabilidad","Bodega")
    assert_equal [0]*7,other.sales_totals({}).values
    assert_equal 2,@db.one("SELECT COUNT(*) AS n FROM sale_card_types")["n"]
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM audit_events WHERE request_key=?",key)["n"]
  end

  def test_hold_sale_uses_the_same_classification_and_validation
    hold=write(@cashier,"apartados",{"customer_ref"=>"ENSAYO","expires_at"=>(Time.now.utc+1800).iso8601,
                                   "lines"=>[{"book"=>"libro","quantity"=>1}]})
    data=cart(1,{"tarjeta"=>100},"credito").merge("hold"=>hold["id"])
    assert_raises(Invalid) { write(@cashier,"apartados/entregar",data.merge("tarjeta_tipo"=>"otro")) }
    assert_equal "activo",@cashier.hold_detail(hold["id"])["state"]
    receipt=write(@cashier,"apartados/entregar",data)
    assert_equal [{"method"=>"tarjeta","amount"=>100,"tarjeta_tipo"=>"credito"}],receipt["payments"]
    assert_equal "entregado",@cashier.hold_detail(hold["id"])["state"]
  end

  def test_upgrade_preserves_old_three_column_payments_and_defaults_to_unknown
    @db.rows("DROP TABLE sale_card_types")
    at=Time.now.utc.iso8601(6)
    @db.rows("INSERT INTO sales VALUES(?,?,?,?)","v1",@shift,at,300)
    @db.rows("INSERT INTO payments VALUES(?,?,?)","v1","tarjeta",300)
    @db.rows("INSERT INTO refunds VALUES(?,?,?,?,?,?,?,?)","d1",@shift,"v1","libro",1,100,at,"Ensayo")
    @db.rows("INSERT INTO refund_payments VALUES(?,?,?)","d1","tarjeta",100)
    2.times { @db.setup }
    assert_equal [{"method"=>"tarjeta","amount"=>300}],@cashier.receipt("v1")["payments"]
    assert_equal [{"method"=>"tarjeta","amount"=>100}],@manager.report_source("devolucion","d1",0)["payments"]
    totals=@manager.sales_totals({})
    assert_equal [200,0,0,200],totals.values_at("tarjeta","debito","credito","tarjeta_sin_tipo")
    assert_equal({"pagos"=>{"debito"=>0,"credito"=>0,"sin_tipo"=>300},"devoluciones"=>{"debito"=>0,"credito"=>0,"sin_tipo"=>100}},@cashier.summary["tarjeta_detalle"])
  end

  def test_invalid_inputs_rollback_and_allow_clean_retry
    key=SecureRandom.uuid
    [cart(1,{"efectivo"=>100},"debito"),cart(1,{"efectivo"=>100,"tarjeta"=>0},"credito"),
     cart(1,{"tarjeta"=>100},"otro"),cart(1,{"tarjeta"=>100}).merge("tarjeta_tipo"=>nil)].each do |data|
      assert_raises(Invalid) { write(@cashier,"ventas",data,key) }
    end
    assert_equal 0,@db.one("SELECT COUNT(*) AS n FROM sales")["n"]
    assert_equal 100,@db.one("SELECT quantity FROM stock")["quantity"]
    receipt=write(@cashier,"ventas",cart(1,{"tarjeta"=>100},"credito"),key)
    assert_equal "credito",receipt["payments"][0]["tarjeta_tipo"]
  end
  def test_voucher_is_independent_for_each_operation_and_safe_to_retry
    key=SecureRandom.uuid
    data=cart(4,{"efectivo"=>100,"tarjeta"=>300}).merge("referencia_terminal"=>"000000000023")
    ticket=write(@cashier,"ventas",data,key)
    assert_equal [{"method"=>"efectivo","amount"=>100},{"method"=>"tarjeta","amount"=>300,"referencia_terminal"=>"000000000023"}],ticket.fetch("payments")
    assert_equal ticket,@manager.receipt(ticket.fetch("id"))
    assert_equal ticket,write(@cashier,"ventas",data,key)
    assert_raises(Invalid){write(@cashier,"ventas",data.merge("referencia_terminal"=>"Otro"),key)}
    assert_raises(Forbidden){write(actor("almacen","Caja A"),"ventas",data,key)}
    assert_raises(Forbidden){write(actor("caja","Caja A","Otra"),"ventas",data,key)}
    write(@cashier,"turnos/cerrar",{"shift"=>@shift,"counted"=>1100})
    second=actor("caja","Caja B")
    next_shift=write(second,"turnos/abrir",{"opening"=>500}).fetch("turno").fetch("id")
    refund={"shift"=>next_shift,"sale"=>ticket.fetch("id"),"book"=>"libro","quantity"=>1,
            "payments"=>{"efectivo"=>25,"tarjeta"=>75},"reason"=>"Ensayo"}
    ids=[]
    ["#00-7/10","DEV 002",nil].each do |folio|
      entry=folio ? refund.merge("referencia_terminal"=>folio) : refund
      retry_key=SecureRandom.uuid
      saved=write(second,"devoluciones",entry,retry_key)
      if folio
        assert_equal folio,saved.fetch("referencia_terminal")
      else
        refute saved.key?("referencia_terminal")
      end
      assert_equal saved,write(second,"devoluciones",entry,retry_key)
      assert_raises(Invalid){write(second,"devoluciones",entry.merge("referencia_terminal"=>"Otro"),retry_key)}
      assert_raises(Forbidden){write(actor("caja","Caja B","Otra"),"devoluciones",entry,retry_key)}
      ids << saved.fetch("id")
    end
    pairs=@db.rows("SELECT refund,referencia FROM refund_terminal_refs").to_h { |row| row.values_at("refund","referencia") }
    assert_equal({ids[0]=>"#00-7/10",ids[1]=>"DEV 002"},pairs)
    assert_equal 3,@db.one("SELECT COUNT(*) AS n FROM refunds").fetch("n")
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM sale_terminal_refs").fetch("n")
    assert_equal ticket,@cashier.receipt(ticket.fetch("id"))
  end

  def test_invalid_voucher_rollback_then_hold_delivery_and_refund
    hold=write(@cashier,"apartados",{"customer_ref"=>"ENSAYO","expires_at"=>(Time.now.utc+1800).iso8601,
                                   "lines"=>[{"book"=>"libro","quantity"=>3}]})
    key=SecureRandom.uuid
    data=cart(3,{"tarjeta"=>300},"credito").merge("hold"=>hold.fetch("id"))
    ["",nil,{},42," "," .","-.-","al fin "," al inicio","A\tB","A\nB","A\u00a0B","A$1","Z"*65,
     "REF 4000 0000 0000 0002","12:3456/7890#123"].each do |invalid|
      assert_raises(Invalid){write(@cashier,"apartados/entregar",data.merge("referencia_terminal"=>invalid),key)}
    end
    [cart(3,{"efectivo"=>300}),cart(3,{"efectivo"=>300,"tarjeta"=>0})].each do |cash|
      assert_raises(Invalid){write(@cashier,"ventas",cash.merge("referencia_terminal"=>"vale"),key)}
    end
    assert_equal "activo",@cashier.hold_detail(hold.fetch("id")).fetch("state")
    assert_equal 0,@db.one("SELECT COUNT(*) AS n FROM requests WHERE request_key=?",key).fetch("n")
    assert_equal 0,@db.one("SELECT COUNT(*) AS n FROM sales").fetch("n")
    valid="Ó."+"0A"*30+"XX"
    assert_equal 64,valid.size
    data=data.merge("referencia_terminal"=>valid)
    saved=write(@cashier,"apartados/entregar",data,key)
    assert_equal valid,saved.fetch("payments").first.fetch("referencia_terminal")
    assert_equal saved,write(@cashier,"apartados/entregar",data,key)
    ref_key=SecureRandom.uuid
    refund={"shift"=>@shift,"sale"=>saved.fetch("id"),"book"=>"libro","quantity"=>1,
            "payments"=>{"tarjeta"=>100},"reason"=>"Ensayo","referencia_terminal"=>"0123"}
    [[{"efectivo"=>100},"0001"],[{"tarjeta"=>100},"16-0000-0000-0000-00"]].each do |pay,voucher|
      assert_raises(Invalid){write(@cashier,"devoluciones",refund.merge("payments"=>pay,"referencia_terminal"=>voucher),ref_key)}
    end
    assert_equal 0,@db.one("SELECT COUNT(*) AS n FROM refunds").fetch("n")
    assert_equal 97,@db.one("SELECT quantity FROM stock").fetch("quantity")
    assert_equal "0123",write(@cashier,"devoluciones",refund,ref_key).fetch("referencia_terminal")
    assert_equal 98,@db.one("SELECT quantity FROM stock").fetch("quantity")
  end

  def test_voucher_schema_adds_no_default_values_to_old_tickets
    @db.rows("DROP TABLE sale_terminal_refs")
    @db.rows("DROP TABLE refund_terminal_refs")
    now=Time.now.utc.iso8601(6)
    @db.rows("INSERT INTO sales VALUES('previa',?,?,100)",@shift,now)
    @db.rows("INSERT INTO payments VALUES('previa','efectivo',100)")
    @db.rows("INSERT INTO refunds VALUES('dev',?,'previa','libro',1,100,?,'Ensayo')",@shift,now)
    @db.rows("INSERT INTO refund_payments VALUES('dev','efectivo',100)")
    2.times { @db.setup }
    assert_equal [{"method"=>"efectivo","amount"=>100}],@cashier.receipt("previa").fetch("payments")
    assert_raises(SQLite3::ConstraintException){@db.rows("INSERT INTO sale_terminal_refs(sale,referencia) VALUES('previa','X')")}
    assert_raises(SQLite3::ConstraintException){@db.rows("INSERT INTO refund_terminal_refs(refund,referencia) VALUES('dev','Y')")}
  end
end
