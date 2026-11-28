require "minitest/autorun"
require "tmpdir"
require_relative "../app"
require_relative "inventory_file_reader"

class InventoryOwnershipTest < Minitest::Test
  POSTGRES=!!ARGV.delete("--postgres")
  Request=Struct.new(:request_method,:path,:query,:body,:headers){def [](key);headers[key];end}
  Response=Struct.new(:status,:body){def []=(key,value);end}
  def setup
    @tmp=Dir.mktmpdir("anaquel-modalidad-",File.realpath(Dir.exist?("/private/tmp") ? "/private/tmp" : Dir.tmpdir))
    @path=File.join(@tmp,"prueba.sqlite")
    if POSTGRES
      require_relative "../bin/ensayo_postgres"
      @runner=PostgresRehearsal.new(@tmp)
      cluster=File.join(@tmp,"cluster")
      @runner.pg("initdb","-D",cluster,"--auth-local=trust","--auth-host=reject","--locale=C","--encoding=UTF8")
      File.open(File.join(cluster,"postgresql.conf"),"a") do |cfg|
        cfg.puts "listen_addresses = ''","unix_socket_directories = '#{File.join(@tmp,"socket")}'","unix_socket_permissions = 0700","port = 55439"
      end
      @runner.pg("pg_ctl","-D",cluster,"-l",File.join(@tmp,"pg.log"),"-w","start")
      @started=true
      @runner.pg("createdb","modalidad_ensayo")
      @path=@runner.uri_for("modalidad_ensayo")
    end
    @db=Database.new(@path)
    @db.setup
    # A typed copy of the publication projection, solely in the synthetic test database.
    @db.rows("CREATE TABLE pilot_hist_abasto_articulos(location TEXT,articulo TEXT,modalidad TEXT,hay_sin_clasificar BOOLEAN,PRIMARY KEY(location,articulo))")
    @roles={"gerencia"=>"A","almacen"=>"A","contabilidad"=>"A","caja"=>"A","compras_agente"=>"A","otra"=>"B"}
    actors=@roles.to_h do |role,location|
      [Digest::SHA256.hexdigest(role),{"role"=>role=="otra" ? "gerencia" : role,"location"=>location,"operator"=>"Operador de ensayo"}]
    end
    @app=App.new(@path,actors)
    @store=Store.new(@db,actors.fetch(Digest::SHA256.hexdigest("gerencia")))
  end
  def teardown
    @db&.close
    @runner.pg("pg_ctl","-D",File.join(@tmp,"cluster"),"-m","fast","-w","stop") if @started
    FileUtils.remove_entry(@tmp)
  end
  def call(role,route,query={},body:nil,key:SecureRandom.uuid,expected:200)
    req=Request.new(body ? "POST" : "GET","/api/v1/"+route,query,body && JSON.generate(body),
      {"authorization"=>"Bearer "+role,"content-type"=>"application/json","idempotency-key"=>key})
    response=Response.new(200);@app.call(req,response)
    data=JSON.parse(response.body)
    assert_equal expected,response.status,data.inspect
    data
  end
  def book(id,units,mode:nil,partial:false,location:"A",price:100,cost:50)
    @db.rows("INSERT INTO books VALUES(?,NULL,?,?,?, ?,?)",id,"000"+id,"Título "+id,"Autora",price,cost)
    @db.rows("INSERT INTO stock VALUES(?,?,?)",id,location,units) unless units.nil?
    if mode
      flag=@db.postgres ? partial : (partial ? 1 : 0)
      @db.rows("INSERT INTO pilot_hist_abasto_articulos VALUES(?,?,?,?)",location,id,mode,flag)
    end
  end
  def ownership(id,role="gerencia")
    call(role,"catalogo/producto",{"id"=>id}).fetch("propiedad")
  end
  def totals(mode,params={},role:"gerencia")
    call(role,"inventario/propiedad",params.merge("modalidad"=>mode))
  end
  def classify(id,counts,revision,**opts)
    args={"articulo"=>id,"consignacion"=>counts[0],"firme"=>counts[1],"revision"=>revision,"referencia"=>"Control físico con documento de prueba"}
    call(opts.delete(:role)||"gerencia","inventario/propiedad/revisar",{},body:args,**opts)
  end
  def import(mode,id,units,ref,rate:nil)
    bytes=SupplierFileFixture.xlsx([["Código","Título","Cantidad"],["000"+id,"Título "+id,units]])
    draft=call("almacen","inventario/importaciones/previsualizar",{},body:{"tipo"=>"recepcion","nombre"=>ref+".xlsx","contenido"=>Base64.strict_encode64(bytes)})
    line={"linea"=>1,"book"=>id,"cantidad"=>units}
    line["importe_proveedor_unitario"]=rate if rate
    call("almacen","inventario/importaciones/confirmar",{},body:{"id"=>draft.fetch("id"),"revision"=>0,"proveedor"=>"Proveedor de prueba","referencia"=>ref,"modalidad"=>mode,"filas"=>[line]})
  end

  def test_published_modes_unknown_and_nonpositive_balances_are_conserved_and_branch_scoped
    book("D",4,mode:"deposito")
    book("F",3,mode:"en_firme",cost:nil)
    book("M",5,mode:"mixto")
    book("I",2,mode:"en_firme",partial:true)
    book("U",2,price:nil)
    book("Z",0)
    book("N",-2)
    book("EX",20,mode:"deposito",location:"B")
    book("CAT",nil)
    @db.rows("INSERT INTO stock VALUES('D','B',19)")
    @db.rows("INSERT INTO pilot_hist_abasto_articulos VALUES('B','D','en_firme',FALSE)")
    expected={"D"=>["consignacion",4,0,0],"F"=>["firme",0,3,0],"M"=>["mixto",0,0,5],"I"=>["firme",0,0,2],
              "U"=>["por_revisar",0,0,2],"Z"=>["sin_clasificar",0,0,0],"N"=>["por_revisar",0,0,0]}
    expected.each do |id,values|
      got=ownership(id)
      assert_equal values,got.values_at("clasificacion","consignacion","firme","pendientes"),id
      physical=@db.one("SELECT quantity FROM stock WHERE book=? AND location='A'",id).fetch("quantity")
      assert_equal [0,physical].max,got.values_at("consignacion","firme","pendientes").sum
      assert_match(/\A[0-9a-f]{64}\z/,got["revision"])
    end
    firm=totals("firme")
    assert_equal %w[F I M],firm["filas"].map{|r|r["id"]}.sort
    assert_equal [3,300,0,3,0],firm["totales"].values_at("unidades","valor_lista_centavos","valor_costo_centavos","unidades_sin_costo","unidades_sin_precio")
    deposited=totals("consignacion",{},role:"almacen")
    assert_equal %w[D M],deposited["filas"].map{|r|r["id"]}.sort
    assert_equal [4,400,200],deposited["totales"].values_at("unidades","valor_lista_centavos","valor_costo_centavos")
    pending=totals("por_revisar",{},role:"contabilidad")
    assert_equal %w[I M N U Z],pending["filas"].map{|r|r["id"]}.sort
    assert_equal [9,2],pending["totales"].values_at("unidades","unidades_sin_precio")
    assert_equal [19,0],ownership("D","otra").values_at("firme","consignacion")
    assert_empty totals("consignacion",{"articulo"=>"EX"})["filas"]
    assert_empty totals("por_revisar",{"articulo"=>"CAT"})["filas"]
    %w[caja compras_agente].each{|role|call(role,"inventario/propiedad",{"modalidad"=>"firme"},expected:403)}
    call("almacen","inventario/propiedad",{"modalidad"=>"indefinida"},expected:409)
  end

  def test_confirmed_mode_on_zero_stock_and_negative_balances
    book("D0",0,mode:"deposito")
    book("F0",0,mode:"en_firme")
    book("FN",-4,mode:"en_firme")
    deposit=totals("consignacion")
    firm=totals("firme")
    assert_equal ["D0"],deposit["filas"].map{|r|r["id"]}
    assert_equal %w[F0 FN],firm["filas"].map{|r|r["id"]}.sort
    assert_equal [0,0],[deposit["totales"]["unidades"],firm["totales"]["unidades"]]
    assert_empty totals("firme",{"saldo"=>"positivo"})["filas"]
    assert_empty totals("consignacion",{"saldo"=>"positivo"})["filas"]
    call("almacen","inventario/propiedad",{"modalidad"=>"firme","saldo"=>"negativo"},expected:409)
    assert_equal ["FN"],totals("por_revisar",{"saldo"=>"todos"})["filas"].map{|r|r["id"]}
    classify("D0",[0,0],ownership("D0")["revision"],expected:409)
    classify("FN",[0,0],ownership("FN")["revision"],expected:409)
  end

  def test_inventory_facets_global_pagination_and_rating_coverage
    53.times do |i|
      id="%03d"%i
      book(id,i+1,mode:"en_firme",cost:12,price:i.even? ? 100 : nil)
      @db.rows("INSERT INTO book_publishers VALUES(?, 'EU', 'Editorial de prueba'),(?, 'EU2', 'Editorial de prueba')",id,id)
      @db.rows("INSERT INTO book_categories VALUES(?,'C1','Narrativa')",id)
      @db.rows("INSERT INTO book_distributors VALUES(?,'D','Distribución')",id)
      @db.rows("INSERT INTO book_business_source VALUES(?,'libreria','Novela','Ensayo')",id)
    end
    filters={"editorial"=>"Editorial de prueba","distribuidor"=>"Distribución","autor"=>"Autora","area"=>"libreria",
             "subcategoria"=>"Novela","categoria"=>"Narrativa","ordenar"=>"unidades","direccion"=>"desc"}
    first=totals("firme",filters);last=totals("firme",filters.merge("offset"=>"50"));all=first["filas"]+last["filas"]
    assert_equal [50,nil],[first["siguiente"],last["siguiente"]]
    assert_equal 53,all.map{|r|r["id"]}.uniq.size
    assert_equal (1..53).to_a.reverse,all.map{|r|r["unidades"]}
    assert_equal [53,1431,72900,17172,702],first["totales"].values_at("productos","unidades","valor_lista_centavos","valor_costo_centavos","unidades_sin_precio")
    assert_equal first["totales"],last["totales"]
    assert_equal 1,totals("firme",filters.merge("q"=>"000005"))["totales"]["productos"]
    assert_empty totals("firme",filters.merge("categoria"=>"Otra"))["filas"]
    %w[titulo codigo unidades valor_lista_centavos valor_costo_centavos].each do |col|
      assert_equal 53,totals("firme",filters.merge("ordenar"=>col))["totales"]["productos"]
    end
    call("gerencia","inventario/propiedad",{"modalidad"=>"firme","ordenar"=>"clave"},expected:409)
  end

  def test_agreed_value_is_scoped_to_remaining_covered_lots_and_keeps_zero_and_missing_distinct
    %w[A C Z].each{|id|book(id,0)}
    book("H",5,mode:"deposito",cost:75)
    import("consignacion","A",3,"C-100",rate:100)
    import("consignacion","A",2,"C-175",rate:175)
    import("consignacion","H",2,"C-90",rate:90)
    import("consignacion","Z",1,"C-0",rate:0)
    import("consignacion","C",1,"C-20",rate:20)
    import("consignacion","C",3,"C-40",rate:40)
    # Two recorded rates, four units in the native lots, only one physical copy.
    @db.rows("UPDATE stock SET quantity=1 WHERE book='C' AND location='A'")
    book("O",3,mode:"deposito")
    fields=%w[valor_pactado_centavos unidades_con_valor_pactado unidades_sin_tarifa unidades_en_conflicto unidades_lote_excedentes]
    expected={"A"=>[650,5,0,0,0],"H"=>[180,2,5,0,0],"Z"=>[0,1,0,0,0],"C"=>[nil,0,0,1,3],"O"=>[nil,0,3,0,0]}
    report=totals("consignacion")
    lots=call("contabilidad","panel/consignaciones",{"articulo"=>"A"})
    assert_equal 2,lots.fetch("filas").size
    assert_equal 2,lots.fetch("estados").sum{|state|state.fetch("registros")}
    assert_equal ["C-100","C-175"],lots.fetch("filas").map{|row|row.fetch("referencia").split(" · ").last}.sort
    assert_empty call("otra","panel/consignaciones",{"articulo"=>"A"}).fetch("filas")
    assert_empty call("almacen","panel/consignaciones",{"articulo"=>"A","q"=>"C-90"}).fetch("filas")
    call("caja","panel/consignaciones",{"articulo"=>"A"},expected:403)
    assert_equal [830,8,8,1,3],report.fetch("totales").values_at(*fields)
    assert_equal [17,1700,1025],report.fetch("totales").values_at("unidades","valor_lista_centavos","valor_costo_centavos")
    assert_equal expected,report.fetch("filas").to_h{|r|[r["id"],r.values_at(*fields)]}
    %w[almacen contabilidad gerencia].each do |role|
      expected.each{|id,values|assert_equal values,ownership(id,role).values_at(*fields)}
    end
    %w[caja compras_agente].each{|role|assert_empty fields & ownership("A",role).keys}
    assert_equal [nil,0,0,0,0],totals("consignacion",{"articulo"=>"A"},role:"otra").fetch("totales").values_at(*fields)
    assert_equal [nil,0,3,0,0],totals("consignacion",{"articulo"=>"O"}).fetch("totales").values_at(*fields)
    assert_equal [0,1,0,0,0],totals("consignacion",{"articulo"=>"Z"}).fetch("totales").values_at(*fields)
    assert_empty fields & totals("firme").fetch("totales").keys
    # Settlement is driven by sold units. Only sale, stock returns and customer refunds change on-hand value.
    shift=@store.write("turnos/abrir",SecureRandom.uuid,{"opening"=>0}).dig("turno","id")
    sale=@store.write("ventas",SecureRandom.uuid,{"shift"=>shift,"items"=>[{"book"=>"A","quantity"=>4,"price"=>100}],"payments"=>{"efectivo"=>400}})
    assert_equal [175,1,0,0,0],ownership("A").values_at(*fields)
    lot=@db.one("SELECT id FROM consignment_lots WHERE reference='C-175'").fetch("id")
    @store.write("consignaciones/liquidar",SecureRandom.uuid,{"lot"=>lot,"quantity"=>1,"reference"=>"Pago de ensayo"})
    assert_equal 175,ownership("A")["valor_pactado_centavos"]
    @store.write("devoluciones",SecureRandom.uuid,{"shift"=>shift,"sale"=>sale["id"],"book"=>"A","quantity"=>1,"payments"=>{"efectivo"=>100},"reason"=>"Regreso"})
    assert_equal [350,2,0,0,0],ownership("A").values_at(*fields)
    @store.write("consignaciones/devolver",SecureRandom.uuid,{"lot"=>lot,"quantity"=>2,"reference"=>"De vuelta al proveedor"})
    assert_equal [nil,0,0,0,0],ownership("A").values_at(*fields)
    @db.rows("UPDATE stock SET quantity=0 WHERE book='C' AND location='A'")
    assert_equal [nil,0,0,0,4],ownership("C").values_at(*fields)
  end

  def test_global_agreed_value_order_and_full_population_totals
    52.times do |i|
      id="L%02d"%i
      book(id,1,mode:"deposito")
      next if i==27
      @db.rows("INSERT INTO consignment_lots VALUES(?,?,?,?,?,?,?,1,1,0,0)",id,"A","Proveedor","Entrega",id,i,"2026-01-01")
    end
    options={"ordenar"=>"valor_pactado_centavos","direccion"=>"desc","saldo"=>"positivo","autor"=>"Autora"}
    first=totals("consignacion",options);last=totals("consignacion",options.merge("offset"=>"50"))
    all=first.fetch("filas")+last.fetch("filas")
    assert_equal (0..51).to_a.reverse.reject{|i|i==27}+[nil],all.map{|r|r["valor_pactado_centavos"]}
    assert_equal [50,nil], [first["siguiente"], last["siguiente"]]
    assert_equal [1299,51,1],first.fetch("totales").values_at("valor_pactado_centavos","unidades_con_valor_pactado","unidades_sin_tarifa")
    assert_equal first.fetch("totales"),last.fetch("totales")
    assert_equal [51,nil],totals("consignacion",options.merge("direccion"=>"asc","offset"=>"50")).fetch("filas").map{|r|r["valor_pactado_centavos"]}
    call("contabilidad","inventario/propiedad",options.merge("modalidad"=>"firme"),expected:409)
  end

  def test_receipts_customer_movements_and_review_revisions
    book("A",5,mode:"mixto")
    old=ownership("A")
    assert_equal [0,0,5],old.values_at("consignacion","firme","pendientes")
    import("en_firme","A",3,"E-1")
    import("consignacion","A",2,"C-1",rate:88)
    first=ownership("A")
    assert_equal [2,3,5],first.values_at("consignacion","firme","pendientes")
    classify("A",[5,5],old["revision"],expected:409)
    classify("A",[1,9],first["revision"],expected:409)
    classify("A",[3,2],first["revision"],expected:409)
    classify("A",[5,5],first["revision"],role:"contabilidad",expected:403)
    key=SecureRandom.uuid
    clear=classify("A",[5,5],first["revision"],role:"almacen",key:key)
    assert_equal [5,5,0,false],clear.values_at("consignacion","firme","pendientes","por_revisar")
    assert_equal clear,classify("A",[5,5],first["revision"],role:"almacen",key:key)
    classify("A",[5,5],first["revision"],role:"caja",key:key,expected:403)
    classify("A",[5,5],first["revision"],role:"otra",key:key,expected:409)
    classify("A",[4,6],first["revision"],expected:409)
    %w[caja contabilidad compras_agente].each do |role|
      facts=ownership("A",role)
      assert_equal [5,5,0],facts.values_at("consignacion","firme","pendientes")
      refute facts.key?("revision"),role
      refute facts.key?("referencia_revision"),role
    end
    assert_equal clear,ownership("A")
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM inventory_ownership_reviews")["n"]
    assert_equal 2,@db.one("SELECT COUNT(*) AS n FROM movements")["n"]
    shift=@store.write("turnos/abrir",SecureRandom.uuid,{"opening"=>0}).dig("turno","id")
    ticket=@store.write("ventas",SecureRandom.uuid,{"shift"=>shift,"items"=>[{"book"=>"A","quantity"=>9,"price"=>100}],"payments"=>{"efectivo"=>900}})
    assert_equal [1,0,0],ownership("A").values_at("consignacion","firme","pendientes")
    @store.write("devoluciones",SecureRandom.uuid,{"shift"=>shift,"sale"=>ticket["id"],"book"=>"A","quantity"=>1,"payments"=>{"efectivo"=>100},"reason"=>"Ensayo"})
    after=ownership("A")
    assert_equal [2,0,0],after.values_at("consignacion","firme","pendientes")
    classify("A",[2,0],clear["revision"],expected:409)
    assert_equal [2,0,0],classify("A",[2,0],after["revision"]).values_at("consignacion","firme","pendientes")
    assert_equal 2,@db.one("SELECT COUNT(*) AS n FROM inventory_ownership_reviews")["n"]
  end
end
