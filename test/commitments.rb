require "tmpdir"
require "minitest/autorun"
require_relative "../app"

class CommitmentsTest < Minitest::Test
  def setup
    @dir=Dir.mktmpdir
    @path=File.join(@dir,"test.sqlite")
    @db=Database.new(@path)
    @db.setup
    @db.rows("INSERT INTO books VALUES ('001','9780000000002','P1','Prueba','Autora',1000,500)")
    @db.rows("INSERT INTO stock VALUES ('001','Sala',1)")
    @db.rows("INSERT INTO stock VALUES ('001','Bodega',0)")
    @cashier=actor("caja")
    @manager=actor("gerencia")
    @shift=write(@cashier,"turnos/abrir",{"opening"=>0})["turno"]["id"]
  end
  def teardown
    @db.close
    FileUtils.remove_entry(@dir)
  end
  def actor(role,location="Sala",db=@db)
    Store.new(db,{"operator"=>role,"role"=>role,"location"=>location})
  end
  def write(store,route,body,key=SecureRandom.uuid)
    store.write(route,key,body)
  end
  def hold(q=1)
    {"customer_ref"=>"cliente-ficticio","expires_at"=>(Time.now.utc+3600).iso8601,"lines"=>[{"book"=>"001","quantity"=>q}]}
  end
  def sale(q=1)
    {"shift"=>@shift,"items"=>[{"book"=>"001","quantity"=>q,"price"=>1000}],"payments"=>{"efectivo"=>1000*q}}
  end
  def receive(q,ref="albaran-prueba",unit_due=600)
    write(@manager,"consignaciones/recibir",{"book"=>"001","supplier"=>"editorial ficticia","reference"=>ref,"unit_due"=>unit_due,"quantity"=>q})
  end
  def test_lot_event_sort_is_numeric_across_pages_and_scoped
    id=receive(2).fetch("id")
    53.times do |i|
      @db.rows("INSERT INTO consignment_events(id,lot,kind,source,reference,operator,at,quantity) VALUES(?,?,?,?,?,?,?,?)",
               "fixture-"+i.to_s,id,"recepcion","muestra","folio-"+i.to_s,"Ensayo","2026-02-01T12:00:00Z",i-25)
    end
    args={"ordenar"=>"quantity","direccion"=>"desc"}
    rows=@manager.lot_events(id,0,args)+@manager.lot_events(id,50,args)
    assert_equal 54,rows.map{|r|r["id"]}.uniq.size
    assert_equal ((-25..27).to_a+[2]).sort.reverse,rows.map{|r|r["quantity"]}
    assert_raises(Invalid){@manager.lot_events(id,0,{"ordenar"=>"unknown"})}
    assert_raises(Invalid){@manager.lot_events(id,0,{"direccion"=>"unknown"})}
    assert_raises(Invalid){actor("gerencia","Bodega").lot_events(id,0,args)}
  end
  def ledger_quantity
    @db.one("SELECT quantity FROM stock WHERE book='001' AND location='Sala'")["quantity"]
  end
  def test_hold_protects_stock_operations_and_fulfills_exactly_once
    body=hold
    key=SecureRandom.uuid
    h=write(@cashier,"apartados",body,key)
    assert_equal h,write(@cashier,"apartados",body,key)
    assert_equal [1,0],@cashier.catalog("P1").first.values_at("physical_quantity","quantity")
    assert_equal [h["id"]],@manager.list_holds(0).map { |r| r["id"] }
    assert_raises(Invalid) { actor("caja","Bodega").hold_detail(h["id"]) }
    assert_raises(Invalid) { write(@cashier,"ventas",sale) }
    assert_raises(Invalid) { write(@cashier,"apartados",hold) }
    assert_raises(Invalid) { write(@manager,"inventario/documentos",{"kind"=>"traslado","reference"=>"ref","reason"=>"traslado","destination"=>"Bodega","lines"=>[{"book"=>"001","quantity"=>1}]}) }
    assert_equal 1,ledger_quantity
    assert_raises(Invalid) { write(@cashier,"apartados/entregar",sale(2).merge("hold"=>h["id"])) }
    assert_raises(Invalid) { write(@cashier,"apartados/entregar",sale.merge("hold"=>h["id"],"payments"=>{"efectivo"=>0})) }
    assert_equal "activo",@cashier.hold_detail(h["id"])["state"]
    sale_key=SecureRandom.uuid
    fulfill=sale.merge("hold"=>h["id"])
    ticket=write(@cashier,"apartados/entregar",fulfill,sale_key)
    assert_equal ticket,write(@cashier,"apartados/entregar",fulfill,sale_key)
    assert_equal [ticket["id"],"entregado","caja"],@cashier.hold_detail(h["id"]).values_at("sale","state","closed_by")
    assert_raises(Invalid) { write(@cashier,"apartados/liberar",{"hold"=>h["id"]}) }
    assert_equal 0,ledger_quantity
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM movements WHERE source_kind='venta'")["n"]
  end
  def test_release_and_expiry_make_stock_available
    h=write(@cashier,"apartados",hold)
    id=h["id"]
    assert_equal "liberado",write(@cashier,"apartados/liberar",{"hold"=>id})["state"]
    assert_equal 1,@cashier.catalog("P1").first["quantity"]
    h=write(@cashier,"apartados",hold)
    # Advance the shop clock beyond the saved cutoff to test expiration without a job.
    @cashier.define_singleton_method(:now) { (Time.now.utc+7200).iso8601(6) }
    assert_equal "vencido",@cashier.hold_detail(h["id"])["state"]
    assert_equal 1,@cashier.catalog("P1").first["quantity"]
    assert_raises(Invalid) { write(@cashier,"apartados/entregar",sale.merge("hold"=>h["id"])) }
    assert write(@cashier,"ventas",sale)["id"]
    assert_equal "vencido",write(@cashier,"apartados/liberar",{"hold"=>h["id"]})["state"]
  end
  def test_hold_and_cashier_race_for_last_copy
    reader,writer=IO.pipe
    jobs=[["apartados",hold],["ventas",sale]]
    pids=jobs.map do |route,body|
      fork do
        writer.close
        db=Database.new(@path)
        store=actor("caja","Sala",db)
        reader.read(1)
        begin
          write(store,route,body)
          exit!(0)
        rescue Invalid
          exit!(1)
        end
      end
    end
    reader.close
    writer.write("xx")
    writer.close
    assert_equal [0,1],pids.map { |p| Process.wait2(p)[1].exitstatus }.sort
    assert_equal 0,@cashier.catalog("P1").first["quantity"]
  end
  def test_consignment_from_multiple_lots_with_refund_after_settlement
    first=receive(2)
    second=receive(1,"otro-albaran",720)
    assert_equal 4,ledger_quantity
    assert_raises(Invalid) { receive(2) }
    assert_raises(Forbidden) { @cashier.lot_detail(first["id"]) }
    assert_raises(Invalid) { actor("almacen","Bodega").lot_detail(first["id"]) }
    assert_equal 2,@manager.list_lots(0).size
    sale_key=SecureRandom.uuid
    ticket=write(@cashier,"ventas",sale(4),sale_key)
    assert_equal ticket,write(@cashier,"ventas",sale(4),sale_key)
    assert_equal [0,2,1200],@manager.lot_detail(first["id"]).values_at("on_hand","net_sold","pending_cents")
    assert_equal [0,1,720],@manager.lot_detail(second["id"]).values_at("on_hand","net_sold","pending_cents")
    assert_raises(Invalid) { write(@manager,"consignaciones/liquidar",{"lot"=>first["id"],"quantity"=>3,"reference"=>"abono"}) }
    settle={"lot"=>second["id"],"quantity"=>1,"reference"=>"liquidacion-1"}
    assert_equal 720,write(@manager,"consignaciones/liquidar",settle)["settlement_cents"]
    refund={"shift"=>@shift,"sale"=>ticket["id"],"book"=>"001","quantity"=>2,"payments"=>{"efectivo"=>2000},"reason"=>"regreso"}
    key=SecureRandom.uuid
    assert_equal write(@cashier,"devoluciones",refund,key),write(@cashier,"devoluciones",refund,key)
    assert_equal [1,0,-720],@manager.lot_detail(second["id"]).values_at("on_hand","net_sold","pending_cents")
    assert_equal [1,1,600],@manager.lot_detail(first["id"]).values_at("on_hand","net_sold","pending_cents")
    credit=settle.merge("quantity"=>-1,"reference"=>"nota-1")
    assert_equal [-720,0],write(@manager,"consignaciones/liquidar",credit).values_at("settlement_cents","pending_cents")
    issue={"kind"=>"devolucion_proveedor","reference"=>"ref","reason"=>"salida","lines"=>[{"book"=>"001","quantity"=>1}]}
    assert_raises(Invalid) { write(@manager,"inventario/documentos",issue) }
    h=write(@cashier,"apartados",hold(2))
    ret={"lot"=>first["id"],"reference"=>"devolucion-1","quantity"=>1}
    assert_raises(Invalid) { write(@manager,"consignaciones/devolver",ret) }
    assert_equal 1,@manager.lot_detail(first["id"])["on_hand"]
    write(@cashier,"apartados/liberar",{"hold"=>h["id"]})
    return_key=SecureRandom.uuid
    result=write(@manager,"consignaciones/devolver",ret,return_key)
    assert_equal result,write(@manager,"consignaciones/devolver",ret,return_key)
    assert_equal 1,ledger_quantity
    assert_equal 0,result["on_hand"]
    events=@manager.lot_events(first["id"],0)
    assert_equal %w[devolucion_cliente devolucion_proveedor recepcion venta],events.map { |e| e["kind"] }.sort
    assert_equal ticket["id"],events.find { |e| e["kind"]=="venta" }["source"]
    assert_equal result["document"],events.find { |e| e["kind"]=="devolucion_proveedor" }["source"]
  end

  def test_regular_sale_uses_owned_stock_then_oldest_supplier_lot
    first=receive(2)
    second=receive(2,"segundo")
    write(@cashier,"ventas",sale)
    assert_equal [2,2],[first,second].map { |l| @manager.lot_detail(l["id"])["on_hand"] }
    write(@cashier,"ventas",sale)
    assert_equal [1,2],[first,second].map { |l| @manager.lot_detail(l["id"])["on_hand"] }
    assert_equal 3,ledger_quantity
  end
end
