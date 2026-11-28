require "minitest/autorun"
require "tmpdir"
require_relative "../app"

class TerminalBatchTest < Minitest::Test
  Request=Struct.new(:body,:key) do
    def request_method; "POST"; end
    def path; "/api/v1/turnos/cerrar"; end
    def [](header)
      {"authorization"=>"Bearer ensayo","content-type"=>"application/json","idempotency-key"=>key}[header]
    end
  end
  class Response < Hash
    attr_accessor :status,:body
  end

  def setup
    @dir=Dir.mktmpdir
    @path=File.join(@dir,"terminal.sqlite")
    @db=Database.new(@path)
    @db.setup
    @cash=actor("Caja A","caja")
    @manager=actor("Contabilidad","contabilidad")
    @db.rows("INSERT INTO books VALUES ('libro',NULL,'A','Libro de ensayo','',500,NULL)")
    @db.rows("INSERT INTO stock VALUES ('libro','Sala',20)")
    @shift=open_shift(@cash)
  end
  def teardown; @db.close; FileUtils.remove_entry(@dir); end
  def actor(name,role,location="Sala"); Store.new(@db,{"operator"=>name,"role"=>role,"location"=>location}); end
  def write(store,action,data,key=SecureRandom.uuid); store.write(action,key,data); end
  def open_shift(store); write(store,"turnos/abrir",{"opening"=>1000}).fetch("turno").fetch("id"); end
  def sale
    write(@cash,"ventas",{"shift"=>@shift,"items"=>[{"book"=>"libro","price"=>500,"quantity"=>2}],
      "payments"=>{"efectivo"=>200,"tarjeta"=>800},"tarjeta_tipo"=>"debito"})
  end
  def refund(cashier,shift,id)
    write(cashier,"devoluciones",{"shift"=>shift,"sale"=>id,"book"=>"libro","quantity"=>1,"payments"=>{"tarjeta"=>500},"reason"=>"Ensayo"})
  end

  def test_close_freezes_net_cards_and_keeps_cash_comparison_independent
    ticket=sale
    refund(@cash,@shift,ticket["id"])
    key=SecureRandom.uuid
    body={"shift"=>@shift,"counted"=>1200,"terminal_total"=>350,"terminal_referencia"=>"  Lote 2-A/4  "}
    closed=write(@cash,"turnos/cerrar",body,key)
    expected={"reportado"=>350,"esperado"=>300,"diferencia"=>50,"referencia"=>"Lote 2-A/4"}
    assert_equal 0,closed["diferencia"]
    assert_equal expected,closed["terminal"]
    assert_equal closed,write(@cash,"turnos/cerrar",body,key)
    assert_raises(Invalid) { write(@cash,"turnos/cerrar",body.merge("terminal_total"=>0),key) }
    assert_equal expected,@manager.report_source("turno",@shift,0)["terminal"]
    report=@manager.report("caja",{},0).first
    assert_equal [350,300,50,"Lote 2-A/4"],report.values_at("terminal_reportado","terminal_esperado","terminal_diferencia","terminal_referencia")
    assert_raises(Invalid) {actor("Contabilidad","contabilidad","Otra").report_source("turno",@shift,0)}
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM shift_terminal_batches")["n"]
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM audit_events WHERE request_key=?",key)["n"]
    # Simulate a later ledger correction in this disposable DB. The agreed closing comparison is immutable.
    @db.rows("UPDATE payments SET amount=700 WHERE method='tarjeta'")
    assert_equal expected,@manager.report_source("turno",@shift,0)["terminal"]
  end

  def test_cashier_count_survives_retry_and_reopen
    pieces={"500"=>2,"20"=>2,"10"=>1,"5"=>1}
    key=SecureRandom.uuid
    body={"shift"=>@shift,"counted"=>1055,"desglose_efectivo"=>pieces}
    closed=write(@cash,"turnos/cerrar",body,key)
    assert_equal pieces,closed["desglose_efectivo"]
    assert_equal 55,closed["diferencia"]
    assert_equal closed,write(@cash,"turnos/cerrar",body,key)
    @db.close
    @db=Database.new(@path)
    assert_equal pieces,actor("Caja A","caja").last_closed_shift.fetch("desglose_efectivo")
    assert_equal pieces,actor("Gerencia","gerencia").report_source("turno",@shift,0).fetch("desglose_efectivo")
    assert_equal 1,@db.one("SELECT count(*) AS n FROM shift_cash_counts").fetch("n")
    assert_nil actor("Caja B","caja").last_closed_shift.fetch("turno")
  end

  def test_invalid_counts_are_atomic_and_an_explicit_empty_drawer_is_distinct_from_manual_entry
    [nil,[],{"01"=>1},{"100"=>0},{"100"=>-1},{"100"=>"1"},{"100"=>0.5},{"5"=>999_999_999},{"1000"=>1}].each do |bad|
      assert_raises(Invalid){write(@cash,"turnos/cerrar",{"shift"=>@shift,"counted"=>0,"desglose_efectivo"=>bad})}
      assert_equal @shift,@cash.current_shift["id"]
    end
    assert_equal 0,@db.one("SELECT count(*) AS n FROM shift_cash_counts").fetch("n")
    write(@cash,"turnos/cerrar",{"shift"=>@shift,"counted"=>0,"desglose_efectivo"=>{}})
    assert_equal({},@cash.last_closed_shift.fetch("desglose_efectivo"))
    next_shift=open_shift(@cash)
    write(@cash,"turnos/cerrar",{"shift"=>next_shift,"counted"=>0})
    refute @cash.last_closed_shift.key?("desglose_efectivo")
  end

  def test_refund_from_an_earlier_shift_can_make_both_totals_negative
    prior=sale
    write(@cash,"turnos/cerrar",{"shift"=>@shift,"counted"=>1200})
    other=actor("Caja B","caja"); next_shift=open_shift(other)
    refund(other,next_shift,prior["id"])
    actual=write(other,"turnos/cerrar",{"shift"=>next_shift,"counted"=>1000,"terminal_total"=>-540})
    assert_equal({"reportado"=>-540,"esperado"=>-500,"diferencia"=>-40,"referencia"=>nil},actual["terminal"])
    assert_equal 0,actual["diferencia"]
    assert_nil @manager.report_source("turno",@shift,0)["terminal"]
  end

  def test_old_shifts_are_unreported_and_zero_is_preserved_for_new_closes
    @db.rows("DROP TABLE shift_terminal_batches")
    @db.rows("INSERT INTO shifts VALUES('historico','Caja anterior','Sala','2020',0,'2020',0)")
    2.times{ @db.setup }
    assert_nil @manager.report_source("turno","historico",0)["terminal"]
    assert_nil @cash.summary["terminal"]
    zero=write(@cash,"turnos/cerrar",{"shift"=>@shift,"counted"=>1000,"terminal_total"=>0})
    assert_equal({"reportado"=>0,"esperado"=>0,"diferencia"=>0,"referencia"=>nil},zero["terminal"])
  end

  def test_invalid_or_incomplete_batch_data_leaves_shift_open_and_same_key_reusable
    key=SecureRandom.uuid
    body={"shift"=>@shift,"counted"=>1000}
    [{"terminal_referencia"=>"LOT"}, {"terminal_total"=>nil}, {"terminal_total"=>1.2}, {"terminal_total"=>"0"}, {"terminal_total"=>1_000_000_000},
     {"terminal_total"=>0,"terminal_referencia"=>" "},{"terminal_total"=>0,"terminal_referencia"=>"a"*41},
     {"terminal_total"=>0,"terminal_referencia"=>"AB-1111-2222-3333-4444"},{"terminal_total"=>0,"terminal_referencia"=>"x@example.invalid"}].each do |invalid|
      assert_raises(Invalid){write(@cash,"turnos/cerrar",body.merge(invalid),key)}
    end
    assert_nil @cash.current_shift["closed"]
    @db.rows("CREATE TRIGGER simulate_failure BEFORE INSERT ON shift_terminal_batches BEGIN SELECT RAISE(ABORT,'ensayo'); END")
    assert_raises(SQLite3::ConstraintException){write(@cash,"turnos/cerrar",body.merge("terminal_total"=>0),key)}
    assert_nil @cash.current_shift["closed"]
    assert_nil @db.one("SELECT * FROM requests WHERE request_key=?",key)
    @db.rows("DROP TRIGGER simulate_failure")
    assert_equal 0,write(@cash,"turnos/cerrar",body.merge("terminal_total"=>0),key).dig("terminal","reportado")
  end

  def test_changed_preview_refuses_close_and_an_updated_preview_can_reuse_the_key
    key=SecureRandom.uuid
    body={"shift"=>@shift,"counted"=>1200,"terminal_total"=>300,"expected_cash"=>1000,"expected_card"=>0}
    ticket=sale
    assert_raises(ShiftChanged) { write(@cash,"turnos/cerrar",body,key) }
    assert_nil @cash.current_shift["closed"]
    assert_nil @db.one("SELECT * FROM requests WHERE request_key=?",key)
    assert_nil @db.one("SELECT * FROM shift_terminal_batches WHERE shift=?",@shift)
    refund(@cash,@shift,ticket["id"])
    assert_raises(ShiftChanged) { write(@cash,"turnos/cerrar",body.merge("expected_cash"=>1200,"expected_card"=>800),key) }
    result=write(@cash,"turnos/cerrar",body.merge("expected_cash"=>1200,"expected_card"=>300),key)
    assert_equal 0,result.dig("terminal","diferencia")
    assert_equal 0,result["diferencia"]
  end

  def test_preview_independent_of_terminal_entry_and_signed_values
    first=sale
    write(@cash,"turnos/cerrar",{"shift"=>@shift,"counted"=>1200})
    other=actor("Caja B","caja"); next_shift=open_shift(other)
    refund(other,next_shift,first["id"])
    write(other,"turnos/efectivo",{"shift"=>next_shift,"direction"=>"salida","amount"=>1000,"reason"=>"Retiro de ensayo"})
    assert_raises(ShiftChanged){write(other,"turnos/cerrar",{"shift"=>next_shift,"counted"=>0,"expected_cash"=>1000})}
    assert_raises(ShiftChanged){write(other,"turnos/cerrar",{"shift"=>next_shift,"counted"=>0,"expected_card"=>0})}
    result=write(other,"turnos/cerrar",{"shift"=>next_shift,"counted"=>0,"expected_cash"=>0,"expected_card"=>-500})
    assert_nil result["terminal"]
    assert_equal 0,result["diferencia"]
  end

  def test_stale_preview_http_returns_a_structured_conflict_for_the_cashier
    sale
    key=SecureRandom.uuid
    member={"operator"=>"Caja A","role"=>"caja","location"=>"Sala"}
    application=App.new(@path,{Digest::SHA256.hexdigest("ensayo")=>member})
    body={"shift"=>@shift,"counted"=>1200,"expected_card"=>0,"terminal_total"=>800}
    resp=Response.new
    application.call(Request.new(JSON.generate(body),key),resp)
    assert_equal 409,resp.status
    assert_equal true,JSON.parse(resp.body)["turno_modificado"]
    assert_nil @db.one("SELECT * FROM requests WHERE request_key=?",key)
    corrected=Response.new
    application.call(Request.new(JSON.generate(body.merge("expected_card"=>800)),key),corrected)
    assert_equal 0,JSON.parse(corrected.body).dig("terminal","diferencia")
  end

  def test_latest_close_is_own_identity_and_location_only_and_includes_legacy_summary
    assert_equal({"turno"=>nil},@cash.last_closed_shift)
    stamp="2001-01-01T18:00:00.000000Z"
    [["antiguo-a","Caja A","Sala",stamp],["antiguo-b","Caja A","Sala",stamp],
     ["otro-local","Caja A","Bodega","2099"],["ajeno","Caja B","Sala","2099"]].each do |id,user,loc,at|
      @db.rows("INSERT INTO shifts VALUES(?,?,?,?,?,?,?)",id,user,loc,"2000",100,at,100)
    end
    assert_equal "antiguo-b",@cash.last_closed_shift.dig("turno","id")
    assert_nil @cash.last_closed_shift["terminal"]
    assert_equal({"turno"=>nil},actor("Gerente","gerencia").last_closed_shift)
    assert_equal "antiguo-b",actor("Caja A","gerencia").last_closed_shift.dig("turno","id")
    %w[almacen contabilidad compras_agente].each do |role|
      assert_raises(Forbidden) {actor("Caja A",role).last_closed_shift}
    end
    closed=write(@cash,"turnos/cerrar",{"shift"=>@shift,"counted"=>1000,"terminal_total"=>0})
    open_shift(@cash)
    assert_equal closed,@cash.last_closed_shift
  end

  def test_latest_close_http_does_not_accept_an_operator_or_location_override
    member={"operator"=>"Caja A","role"=>"caja","location"=>"Sala"}
    warehouse=member.merge("role"=>"almacen")
    actors={"ensayo"=>member,"almacen"=>warehouse}.to_h { |key,value| [Digest::SHA256.hexdigest(key),value] }
    app=App.new(@path,actors)
    @db.rows("INSERT INTO shifts VALUES('ajeno','Caja B','Bodega','2026',0,'2026',0)")
    headers={"authorization"=>"Bearer ensayo"}
    req=Struct.new(:request_method,:path,:query) { define_method(:[]) { |key| headers[key] } }.new("GET","/api/v1/turnos/ultimo-cierre",{"operator"=>"Caja B","location"=>"Bodega"})
    res=Response.new
    app.call(req,res)
    assert_equal({"turno"=>nil},JSON.parse(res.body))
    headers["authorization"]="Bearer almacen"
    app.call(req,res)
    assert_equal 403,res.status
  end

  def test_existing_csv_headers_are_preserved_for_page_and_full_exports
    write(@cash,"turnos/cerrar",{"shift"=>@shift,"counted"=>1000,"terminal_total"=>0})
    records=@manager.report("caja",{},0)
    app=App.new(":memory:",{})
    expected=%w[turno cajero apertura cierre fondo ventas_efectivo ventas_tarjeta devolucion_efectivo devolucion_tarjeta otros_movimientos esperado contado diferencia]
    [false,true].each do |full|
      original=CSV.generate { |csv| app.write_report_csv(csv,records,"caja",true,full:full) }
      assert_equal expected,CSV.parse(original).first
      enriched=CSV.parse(CSV.generate { |csv| app.write_report_csv(csv,records,"caja",true,full:full,terminal:true) },headers:true)
      assert_equal expected+%w[terminal_reportado terminal_esperado terminal_diferencia terminal_referencia],enriched.headers
      assert_equal "0",enriched.first["terminal_reportado"]
    end
  end
end
