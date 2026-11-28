require "minitest/autorun"
require "tmpdir"
require_relative "../store"

class OpenPriceTest < Minitest::Test
  PG_MODE=!!ARGV.delete("--postgres")
  ACTION=Pricing::OPEN_PRICE_ACTION
  def setup
    @tmp=Dir.mktmpdir("anaquel-precios-",File.realpath("/tmp"))
    @target=File.join(@tmp,"ensayo.sqlite")
    if PG_MODE
      require_relative "../bin/ensayo_postgres"
      @pg=PostgresRehearsal.new(@tmp)
      @cluster=File.join(@tmp,"cluster")
      @pg.pg("initdb","-D",@cluster,"--auth-local=trust","--auth-host=reject","--locale=C","--encoding=UTF8")
      File.open(File.join(@cluster,"postgresql.conf"),"a"){|f|f.puts "listen_addresses=''","unix_socket_directories='#{@tmp}/socket'","unix_socket_permissions=0700","port=55439"}
      @pg.pg("pg_ctl","-D",@cluster,"-l",File.join(@tmp,"postgres.log"),"-w","start")
      @pg.pg("createdb","prueba_precios")
      @target=@pg.uri_for("prueba_precios")
    end
    @db=Database.new(@target);@db.setup
    @manager=actor("gerencia")
    @cash=actor("caja")
    @book=@manager.write("catalogo/alta",SecureRandom.uuid,{"code"=>"ABI-01","title"=>"Papel de ensayo","price"=>800,"cost"=>300}).fetch("id")
    @manager.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reference"=>"R1","reason"=>"Ensayo","lines"=>[{"book"=>@book,"quantity"=>10}]})
    @shift=@cash.write("turnos/abrir",SecureRandom.uuid,{"opening"=>0}).fetch("turno").fetch("id")
  end
  def teardown
    @db&.close
    @pg.pg("pg_ctl","-D",@cluster,"-m","fast","-w","stop") if @pg && File.exist?(File.join(@cluster,"postmaster.pid"))
    FileUtils.remove_entry(@tmp) if @tmp
  end
  def actor(role,branch="Sala",db=@db)
    Store.new(db,{"operator"=>"Persona","role"=>role,"location"=>branch})
  end
  def policy(active=true,revision=0)
    {"articulo"=>@book,"activo"=>active,"revision"=>revision,"motivo"=>"Resolución de ensayo"}
  end
  def charge(price,quantity=1,version:nil)
    item={"book"=>@book,"price"=>price,"quantity"=>quantity}
    item["precio_abierto_revision"]=version unless version.nil?
    {"shift"=>@shift,"items"=>[item],"payments"=>{"efectivo"=>price.is_a?(Integer) ? price*quantity : 1}}
  end
  def balance
    @db.one("SELECT quantity FROM stock WHERE book=? AND location='Sala'",@book).fetch("quantity")
  end
  def test_manager_revision_history_and_scope
    first=@manager.open_price_review({"articulo"=>@book})
    assert_equal [false,0,false,false,[]],first.values_at("activo","revision","precio_abierto","promocion_vigente","historial")
    key=SecureRandom.uuid
    %w[caja almacen contabilidad compras_agente].each do |role|
      assert_raises(Forbidden){actor(role).open_price_review({"articulo"=>@book})}
      assert_raises(Forbidden){actor(role).write(ACTION,key,policy)}
    end
    assert_raises(Invalid){actor("gerencia","Otra").write(ACTION,key,policy)}
    assert_raises(Invalid){@manager.write(ACTION,key,policy(false))}
    [nil,"","  ","ca\nmbio","x"*241].each{|m|assert_raises(Invalid){@manager.write(ACTION,key,policy.merge("motivo"=>m))}}
    assert_raises(Invalid){@manager.write(ACTION,key,policy.merge("activo"=>1))}
    before=@manager.write(ACTION,key,policy)
    assert_equal [true,1,true,false],before.values_at("activo","revision","precio_abierto","promocion_vigente")
    assert_equal [false,true,"Resolución de ensayo","Persona"],before.dig("historial",0).values_at("anterior","activo","motivo","operador")
    assert Time.iso8601(before.dig("historial",0,"fecha")).utc?
    assert_raises(Invalid){@manager.write(ACTION,SecureRandom.uuid,policy(false,0))}
    assert_raises(Invalid){@manager.write(ACTION,key,policy(false,1))}
    assert_raises(Invalid){actor("gerencia","Otra").write(ACTION,key,policy)}
    assert_raises(Forbidden){actor("caja").write(ACTION,key,policy)}
    assert_equal [true,1],@cash.catalog("ABI-01").first.values_at("precio_abierto","precio_abierto_revision")
    assert_equal [true,1],@cash.catalog_product(@book).values_at("precio_abierto","precio_abierto_revision")
    assert_equal [true,1],@cash.product_suggestions("ABI-01",{}).first.values_at("precio_abierto","precio_abierto_revision")
    @db.rows("INSERT INTO stock(book,location,quantity) VALUES(?,'Otra',4)",@book)
    assert_equal [false,0],actor("caja","Otra").catalog_product(@book).values_at("precio_abierto","precio_abierto_revision")
    second=@manager.write(ACTION,SecureRandom.uuid,policy(false,1))
    assert_equal [false,2],second.values_at("activo","revision")
    assert_equal [2,1],second.fetch("historial").map{|r|r.fetch("revision")}
    assert_equal [true,false],second.dig("historial",0).values_at("anterior","activo")
    assert_equal [1],@manager.open_price_review({"articulo"=>@book,"antes_de"=>"2"}).fetch("historial").map{|row|row["revision"]}
    assert_equal before,@manager.write(ACTION,key,policy)
    assert_equal 2,@db.one("SELECT COUNT(*) n FROM audit_events WHERE action=?",ACTION)["n"]
  end
  def test_open_sale_receipt_replay_partial_refund_margin_and_unchanged_prices
    assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,charge(1235))}
    assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,charge(800,version:1))}
    @manager.write(ACTION,SecureRandom.uuid,policy)
    assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,charge(800))}
    assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,charge(800,version:0))}
    [0,-1,1_000_000_000,"1235",100.5].each{|price|assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,charge(price,version:1))}}
    high=charge(500_000_000,2,version:1).merge("payments"=>{"efectivo"=>500_000_000,"tarjeta"=>500_000_000})
    assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,high)}
    invalid=charge(1235,2,version:1)
    invalid["payments"]={"efectivo"=>2469}
    assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,invalid)}
    repeated=charge(1235,version:1)
    repeated["items"]<<charge(1300,version:1).dig("items",0)
    assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,repeated)}
    assert_equal 10,balance
    assert_equal 0,@db.one("SELECT COUNT(*) n FROM sale_open_prices")["n"]
    key=SecureRandom.uuid;body=charge(1235,2,version:1)
    ticket=@cash.write("ventas",key,body);id=ticket.fetch("id")
    assert_equal 2470,ticket.fetch("total")
    assert_equal [1235,2,true,1,800],ticket.dig("lines",0).values_at("price","quantity","precio_abierto","precio_abierto_revision","precio_catalogo")
    assert_equal [1235,800,1,"Persona","Sala"],@db.one("SELECT * FROM sale_open_prices WHERE sale=?",id).values_at("unit_price","catalog_price","revision","operator","location")
    assert_equal 800,@db.one("SELECT price FROM books WHERE id=?",@book)["price"]
    @manager.write(ACTION,SecureRandom.uuid,policy(false,1))
    @manager.write("catalogo/precios",SecureRandom.uuid,{"book"=>@book,"previous"=>800,"price"=>900,"reason"=>"Ensayo"})
    assert_equal ticket,@cash.write("ventas",key,body)
    assert_equal ticket,@cash.receipt(id)
    assert_equal 8,balance
    returned=@cash.write("devoluciones",SecureRandom.uuid,{"shift"=>@shift,"sale"=>id,"book"=>@book,"quantity"=>1,"reason"=>"Ensayo","payments"=>{"efectivo"=>1235}})
    assert_equal 1235,returned.fetch("reembolso")
    [ticket.fetch("lines").first,@cash.receipt(id).fetch("lines").first,@cash.refund_receipt(returned.fetch("id"))].each do |item|
      refute item.key?("discount")
      refute item.key?("list_price")
    end
    assert_equal 9,balance
    day=Time.now.strftime("%F")
    margin=@manager.margin_summary({"desde"=>day,"hasta"=>day})
    assert_equal [1235,300,935],margin.values_at("ingreso_neto_centavos","costo_conocido_centavos","utilidad_conocida_centavos")
    fixed=@cash.write("ventas",SecureRandom.uuid,charge(900))
    refute fixed.dig("lines",0).key?("precio_abierto")
    assert_equal 1,@db.one("SELECT COUNT(*) n FROM sale_open_prices")["n"]
  end
  def test_fixed_promotion_takes_precedence_in_branch_and_permits_regular_sale
    @manager.write(ACTION,SecureRandom.uuid,policy)
    t=Time.now.utc
    @manager.write("catalogo/descuentos",SecureRandom.uuid,{"book"=>@book,"price"=>500,"reason"=>"Ensayo","starts"=>(t-3600).iso8601,"ends"=>(t+3600).iso8601})
    assert_equal [true,false,true],@manager.open_price_review({"articulo"=>@book}).values_at("activo","precio_abierto","promocion_vigente")
    assert_equal [false,1,500,800],@cash.catalog_product(@book).values_at("precio_abierto","precio_abierto_revision","price","list_price")
    refute @cash.product_suggestions("ABI-01",{}).first.fetch("precio_abierto")
    [500,800,1500].each{|v|assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,charge(v,version:1))}}
    assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,charge(800))}
    ticket=@cash.write("ventas",SecureRandom.uuid,charge(500))
    assert_equal 500,ticket.fetch("total")
    refute ticket.dig("lines",0).key?("precio_abierto")
    assert_equal 800,@db.one("SELECT list_price FROM sale_discounts WHERE sale=?",ticket.fetch("id"))["list_price"]
  end

  def test_promotion_start_and_end_while_checkout_waits_for_the_product
    @manager.write(ACTION,SecureRandom.uuid,policy)
    starts=Time.now.utc+60
    ends=starts+600
    @manager.write("catalogo/descuentos",SecureRandom.uuid,{"book"=>@book,"price"=>500,"reason"=>"Ensayo","starts"=>starts.iso8601(6),"ends"=>ends.iso8601(6)})
    # Simulate crossing the boundary while the DB obtains the SKU lock,
    # without timing the test on thread scheduling or wall-clock sleeps.
    checkout_at_boundary=lambda do |boundary,body|
      locked=false
      read=@db.method(:rows)
      after_lock=lambda do |sql,*args|
        result=read.call(sql,*args)
        locked=true if sql.start_with?("SELECT * FROM books WHERE id")
        result
      end
      clock=-> { (locked ? boundary : boundary-1).iso8601(6) }
      @db.stub(:rows,after_lock) do
        @cash.stub(:now,clock){@cash.write("ventas",SecureRandom.uuid,body)}
      end
    end
    assert_raises(Invalid){checkout_at_boundary.call(starts,charge(1200,version:1))}
    assert_equal 10,balance
    promoted=checkout_at_boundary.call(starts,charge(500))
    assert_equal [500,starts.iso8601(6)],promoted.values_at("total","at")
    assert_raises(Invalid){checkout_at_boundary.call(ends,charge(500))}
    manual=checkout_at_boundary.call(ends,charge(1200,version:1))
    assert_equal [1200,ends.iso8601(6)],manual.values_at("total","at")
    assert_equal 8,balance
    assert_equal [promoted["id"]],@db.rows("SELECT sale FROM sale_discounts").map{|r|r["sale"]}
    assert_equal [manual["id"]],@db.rows("SELECT sale FROM sale_open_prices").map{|r|r["sale"]}
  end

  def test_captured_price_in_daily_candidates_and_original_individual_cfdi
    require_relative "../fiscal/generar_ingreso"
    @manager.write(ACTION,SecureRandom.uuid,policy)
    @manager.write(FiscalProductReviews::ACTION,SecureRandom.uuid,{"articulo"=>@book,"revision"=>0,"estado"=>"aprobada","referencia"=>"Clasificación de ensayo",
      "clasificacion"=>{"clave_prod_serv"=>"55101500","clave_unidad"=>"H87","iva"=>"16"}})
    sale=@cash.write("ventas",SecureRandom.uuid,charge(580,2,version:1))
    @cash.write("turnos/cerrar",SecureRandom.uuid,{"shift"=>@shift,"counted"=>1160})
    @manager.write(ACTION,SecureRandom.uuid,policy(false,1))
    @manager.write("catalogo/precios",SecureRandom.uuid,{"book"=>@book,"previous"=>800,"price"=>900,"reason"=>"Ensayo"})
    day=Time.iso8601(sale.fetch("at")).getlocal.to_date.iso8601
    daily=@manager.daily_global_review({"dia"=>day,"grupo"=>"candidatos"})
    assert_equal [[sale["id"],1160,1160]],daily.fetch("filas").map{|r|r.values_at("venta","total_centavos","efectivo_centavos")}
    assert_equal [true,0],daily.fetch("conciliacion").values_at("cuadra","diferencia_centavos")
    receiver={"rfc"=>"URE180429TM6","nombre"=>"RECEPTOR DE ENSAYO","cp"=>"86991","regimen"=>"601","uso"=>"G01"}
    issuer={"rfc"=>"EKU9003173C9","nombre"=>"EMISOR DE ENSAYO","regimen"=>"601","cp"=>"42501"}
    folio=@manager.write("facturacion/solicitudes",SecureRandom.uuid,{"venta"=>sale["id"],"receptor"=>receiver}).fetch("folio")
    document=@db.transaction do
      request=@db.one("SELECT * FROM invoice_requests WHERE id=?",folio)
      mappings=@manager.send(:fiscal_mappings_for_sale,sale["id"]){flunk "Falta la clasificación aprobada"}
      Fiscal::IncomeGenerator.build(db:@db,request:request,issuer:issuer,mappings:mappings,issued_at:Time.now.getlocal)
    end
    root=document.root
    assert_equal [sale["id"].delete("-").upcase,"I","MXN","PUE","01","11.60","10.00",nil],
      %w[Folio TipoDeComprobante Moneda MetodoPago FormaPago Total SubTotal Descuento].map{|key|root[key]}
    ns={"c"=>Fiscal::IncomeGenerator::CFDI}
    line=root.at_xpath("./c:Conceptos/c:Concepto",ns)
    assert_equal ["ABI-01","2",nil],%w[NoIdentificacion Cantidad Descuento].map{|key|line[key]}
    assert_equal [5,10],%w[ValorUnitario Importe].map{|key|Rational(line[key])}
    assert_equal "1.60",root.at_xpath("./c:Impuestos",ns)["TotalImpuestosTrasladados"]
    assert_equal 8,balance
  end
  def test_missing_list_and_hold_fulfilment_preserve_stock_and_authorization
    @db.rows("UPDATE books SET price=NULL WHERE id=?",@book)
    assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,charge(100))}
    @manager.write(ACTION,SecureRandom.uuid,policy)
    hold=@cash.write("apartados",SecureRandom.uuid,{"customer_ref"=>"Recoge en caja","expires_at"=>(Time.now.utc+3600).iso8601,
      "lines"=>[{"book"=>@book,"quantity"=>10}]})
    assert_equal [nil,true,1],hold.dig("lines",0).values_at("price","precio_abierto","precio_abierto_revision")
    assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,charge(500,version:1))}
    body=charge(500,10,version:1).merge("hold"=>hold.fetch("id"))
    assert_raises(Invalid){@cash.write("apartados/entregar",SecureRandom.uuid,body.merge("payments"=>{"efectivo"=>4999}))}
    assert_equal ["activo",10],[@cash.hold_detail(hold.fetch("id"))["state"],balance]
    key=SecureRandom.uuid
    done=@cash.write("apartados/entregar",key,body)
    assert_equal done,@cash.write("apartados/entregar",key,body)
    assert_equal [5000,hold.fetch("id")],done.values_at("total","apartado")
    assert_nil done.dig("lines",0).fetch("precio_catalogo")
    assert_equal 0,balance
    assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,charge(500,version:1))}
    @db.rows("UPDATE stock SET quantity=-10 WHERE book=?",@book)
    assert_raises(Invalid){@cash.write("ventas",SecureRandom.uuid,charge(500,version:1))}
    assert_equal(-10,balance)
  end
  def race(operations)
    start,signal=IO.pipe
    jobs=operations.map do |action,key,body|
      incoming,outgoing=IO.pipe
      pid=fork do
        signal.close;incoming.close
        conn=Database.new(@target)
        start.read(1)
        begin
          answer=actor(action==ACTION ? "gerencia" : "caja","Sala",conn).write(action,key,body)
          outgoing.write(JSON.generate(answer))
        rescue Invalid
          outgoing.write("null")
        end
        outgoing.close;conn.close;exit! 0
      end
      outgoing.close
      [pid,incoming]
    end
    start.close;signal.write("x"*jobs.size);signal.close
    jobs.map do |pid,reader|
      bytes=reader.read;reader.close;Process.waitpid(pid)
      raise "Falló la petición del ensayo" unless $?.success?
      JSON.parse(bytes)
    end
  end
  def test_competing_managers_last_copy_and_lost_response
    reviewed=race(2.times.map{[ACTION,SecureRandom.uuid,policy]})
    assert_equal [1],reviewed.compact.map{|d|d["revision"]}
    @db.rows("UPDATE stock SET quantity=1 WHERE book=?",@book)
    key=SecureRandom.uuid;b=charge(355,version:1)
    responses=race([["ventas",key,b],["ventas",key,b],["ventas",SecureRandom.uuid,b]])
    success=responses.compact
    assert_equal 1,success.map{|t|t.fetch("id")}.uniq.size
    assert_equal 1,@db.one("SELECT COUNT(*) n FROM sales")["n"]
    assert_equal 1,@db.one("SELECT COUNT(*) n FROM sale_open_prices")["n"]
    assert_equal 1,@db.one("SELECT COUNT(*) n FROM movements WHERE source_kind='venta'")["n"]
    assert_equal 0,balance
  end
end
