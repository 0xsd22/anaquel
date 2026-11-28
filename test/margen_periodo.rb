require "minitest/autorun"
require_relative "../store"

class MarginPeriodTest < Minitest::Test
  POSTGRES = !!ARGV.delete("--postgres")

  def setup
    if POSTGRES
      require_relative "../bin/ensayo_postgres"
      @tmp=Dir.mktmpdir("anaquel-margen-",File.realpath(Dir.tmpdir))
      @pg=PostgresRehearsal.new(@tmp)
      @cluster=File.join(@tmp,"cluster")
      @pg.pg("initdb","-D",@cluster,"--auth-local=trust","--auth-host=reject","--locale=C","--encoding=UTF8")
      File.open(File.join(@cluster,"postgresql.conf"),"a") do |f|
        f.puts "listen_addresses=''", "unix_socket_directories='#{File.join(@tmp,"socket").gsub("'","''")}'",
               "unix_socket_permissions=0700", "port=55439"
      end
      @pg.pg("pg_ctl","-D",@cluster,"-l",File.join(@tmp,"postgres.log"),"-w","start")
      @started=true
      @pg.pg("createdb","margen_sintetico")
    end
    @db=Database.new(POSTGRES ? @pg.uri_for("margen_sintetico") : ":memory:")
    @db.setup
    @store=actor("contabilidad")
    %w[conocido pendiente muestra].each do |id|
      @db.rows("INSERT INTO books VALUES(?,NULL,?,?, 'Autora',1099,999)",id,id,id)
    end
    %w[Sala Otra].each do |branch|
      @db.rows("INSERT INTO shifts VALUES(?,?,?, ?,0,NULL,NULL)",branch,branch,branch,at_day(1))
    end
  end
  def teardown
    @db&.close
    @pg.pg("pg_ctl","-D",@cluster,"-m","fast","-w","stop") if @started
    FileUtils.remove_entry(@tmp) if @tmp
  end
  def actor(role,location="Sala")
    Store.new(@db,{"role"=>role,"operator"=>"Prueba","location"=>location})
  end
  def at_day(day)
    Time.local(2025,2,day).utc.iso8601(6)
  end
  def period(from,to=from)
    {"desde"=>Date.new(2025,2,from).iso8601,"hasta"=>Date.new(2025,2,to).iso8601}
  end
  def sale(id,day,book,price,cost,quantity,branch="Sala")
    @db.rows("INSERT INTO sales VALUES(?,?,?,?)",id,branch,at_day(day),price*quantity)
    @db.rows("INSERT INTO sale_lines VALUES(?,?,?,?,?,?,?)",id,book,book,book,price,cost,quantity)
  end
  def refund(id,day,original,book,price,quantity)
    @db.rows("INSERT INTO refunds VALUES(?,'Sala',?,?,?,?,?,'Ensayo')",id,original,book,quantity,price*quantity,at_day(day))
  end

  def test_totals_and_filtered_detail_share_original_sale_cost_range_and_branch
    sale("anterior",1,"conocido",100,30,2)
    sale("venta",2,"conocido",200,80,3)
    sale("sin-costo",2,"pendiente",70,nil,2)
    sale("muestra",3,"muestra",10,0,1)
    refund("dev-anterior",3,"anterior","conocido",100,1)
    refund("dev-pendiente",3,"sin-costo","pendiente",70,1)
    sale("fin-exclusivo",4,"conocido",500,400,4)
    sale("otra",3,"conocido",1200,80,7,"Otra")
    params=period(2,3)
    totals=@store.margin_summary(params)
    assert_equal({"partidas"=>5,"partidas_con_costo"=>3,"partidas_sin_costo"=>2,"partidas_costo_cero"=>1,"unidades_con_costo"=>5,"unidades_sin_costo"=>3,
      "ingreso_neto_centavos"=>580,"ingreso_con_costo_centavos"=>510,"ingreso_sin_costo_centavos"=>70,
      "costo_conocido_centavos"=>210,"utilidad_conocida_centavos"=>300,"margen_porcentaje"=>58.8235},totals)
    assert_equal totals,actor("gerencia").margin_summary(params.merge("cobertura"=>"sin_costo","offset"=>"50"))
    assert_equal 8400,actor("contabilidad","Otra").margin_summary(params)["ingreso_neto_centavos"]
    options=params.merge("ordenar"=>"costo_unitario","direccion"=>"asc","cobertura"=>"con_costo")
    covered=@store.report("margen",options,0)
    assert_equal %w[muestra dev-anterior venta],covered.map{|r|r["documento"]}
    assert_equal [0,30,80],covered.map{|r|r["costo_unitario"]}
    assert_equal 300,covered.sum{|r|r["margen_centavos"]}
    assert_equal [covered[1]],@store.report("margen",options,1,limit:1)
    extra=@store.report("margen",params.merge("cobertura"=>"sin_costo","ordenar"=>"precio_unitario","direccion"=>"desc"),0)
    assert_equal %w[sin-costo dev-pendiente],extra.map{|r|r["documento"]}
    assert extra.all?{|r|r["margen_centavos"].nil? && r["costo_pendiente"]}
    assert_raises(Invalid){@store.report("margen",params.merge("cobertura"=>"deficit"),0)}
  end

  def test_uncosted_zero_empty_and_returns_only_have_distinct_results
    sale("unknown",1,"pendiente",50,nil,1)
    row=@store.margin_summary(period(1))
    assert_equal 50,row["ingreso_neto_centavos"]
    assert_nil row["utilidad_conocida_centavos"]
    assert_nil row["costo_conocido_centavos"]
    assert_nil row["margen_porcentaje"]
    sale("free",2,"muestra",0,0,1)
    zero=@store.margin_summary(period(2))
    assert_equal 0,zero["utilidad_conocida_centavos"]
    assert_equal 0,zero["costo_conocido_centavos"]
    assert_nil zero["margen_porcentaje"]
    sale("perdida",3,"conocido",80,120,1)
    refund("retorno",4,"perdida","conocido",80,1)
    assert_equal(-50.0,@store.margin_summary(period(3))["margen_porcentaje"])
    negative=@store.margin_summary(period(4))
    assert_equal [-80,-120,40,nil],negative.values_at("ingreso_neto_centavos","costo_conocido_centavos","utilidad_conocida_centavos","margen_porcentaje")
    assert_equal [0,0,0,nil,nil,nil],@store.margin_summary(period(5)).values_at("partidas","ingreso_neto_centavos","ingreso_con_costo_centavos","costo_conocido_centavos","utilidad_conocida_centavos","margen_porcentaje")
  end

  def test_agreed_rates_use_actual_lots_and_refunds_in_their_own_period
    manager=actor("gerencia")
    @db.rows("UPDATE shifts SET cashier='Prueba' WHERE id='Sala'")
    @db.rows("UPDATE books SET price=1000,cost=NULL WHERE id='conocido'")
    @db.rows("INSERT INTO stock VALUES('conocido','Sala',2)")
    post=lambda do |day,action,body|
      manager.stub(:now,at_day(day)){manager.write(action,SecureRandom.uuid,body)}
    end
    receipt={"book"=>"conocido","supplier"=>"Prueba"}
    zero=post.call(1,"consignaciones/recibir",receipt.merge("quantity"=>2,"unit_due"=>0,"reference"=>"A")).fetch("id")
    paid=post.call(2,"consignaciones/recibir",receipt.merge("quantity"=>3,"unit_due"=>275,"reference"=>"B")).fetch("id")
    ticket=post.call(3,"ventas",{"shift"=>"Sala","items"=>[{"book"=>"conocido","price"=>1000,"quantity"=>7}],
      "payments"=>{"efectivo"=>7000}}).fetch("id")
    @db.rows("UPDATE books SET cost=890 WHERE id='conocido'")
    refund={"shift"=>"Sala","sale"=>ticket,"book"=>"conocido","reason"=>"Ensayo"}
    first=post.call(4,"devoluciones",refund.merge("quantity"=>4,"payments"=>{"efectivo"=>4000})).fetch("id")
    last=post.call(5,"devoluciones",refund.merge("quantity"=>3,"payments"=>{"efectivo"=>3000})).fetch("id")
    post.call(5,"consignaciones/devolver",{"lot"=>paid,"quantity"=>1,"reference"=>"Salida al proveedor"})
    sale("otra",3,"conocido",299,150,2,"Otra")

    rows=->(day,opts={}){@store.report("margen",period(day).merge("base"=>"acuerdos").merge(opts),0)}
    amounts=->(page){page.sort_by{|r|r["costo_unitario"] || -1}.map{|r|r.values_at("documento","origen_costo","lote","unidades","costo_unitario","margen_centavos")}}
    assert_equal [[ticket,"venta",nil,2,nil,nil],[ticket,"consignacion",zero,2,0,2000],[ticket,"consignacion",paid,3,275,2175]],amounts.call(rows.call(3))
    assert_equal [[first,"consignacion",zero,-1,0,-1000],[first,"consignacion",paid,-3,275,-2175]],amounts.call(rows.call(4))
    assert_equal [[last,"venta",nil,-2,nil,nil],[last,"consignacion",zero,-1,0,-1000]],amounts.call(rows.call(5))
    totals=->(day){@store.margin_summary(period(day).merge("base"=>"acuerdos"))}
    assert_equal [3,2,1,1,5,2,7000,5000,2000,825,4175,83.5],
      totals.call(3).values_at("partidas","partidas_con_costo","partidas_sin_costo","partidas_costo_cero",
      "unidades_con_costo","unidades_sin_costo","ingreso_neto_centavos","ingreso_con_costo_centavos",
      "ingreso_sin_costo_centavos","costo_conocido_centavos","utilidad_conocida_centavos","margen_porcentaje")
    assert_equal [-4000,-825,-3175,nil],totals.call(4).values_at("ingreso_neto_centavos","costo_conocido_centavos","utilidad_conocida_centavos","margen_porcentaje")
    assert_equal [0,0,0],@store.margin_summary(period(3,5).merge("base"=>"acuerdos")).values_at("ingreso_neto_centavos","costo_conocido_centavos","utilidad_conocida_centavos")
    assert_equal [2],rows.call(3,{"cobertura"=>"sin_costo"}).map{|r|r["unidades"]}
    assert_equal [paid,zero].sort,rows.call(3,{"cobertura"=>"con_costo","ordenar"=>"lote","direccion"=>"asc"}).map{|r|r["lote"]}
    assert_equal [2,3,2].sort, (0..2).map{|offset|@store.report("margen",period(3).merge("base"=>"acuerdos"),offset,limit:1).first.fetch("unidades")}.sort

    require_relative "../app"
    csv_for=lambda do |day,base|
      response=WEBrick::HTTPResponse.new(WEBrick::Config::HTTP)
      begin
        query=period(day).merge("base"=>base,"ordenar"=>"costo_unitario","direccion"=>"asc")
        App.new(nil,{}).send_complete_csv(response,@store,"margen",query)
        CSV.parse(response.body.read,headers:true)
      ensure
        response.body.close if response.body.respond_to?(:close)
      end
    end
    csv=csv_for.call(3,"acuerdos")
    assert_equal %w[origen_costo lote],csv.headers.last(2)
    assert_equal [[zero,"2","0"],[paid,"3","275"],[nil,"2",nil]],
      csv.map{|r|r.values_at("lote","unidades","costo_unitario")}
    assert_equal csv.headers,csv_for.call(10,"acuerdos").headers
    refute_includes csv_for.call(10,"capturado").headers,"lote"

    sale("costo-original",6,"conocido",999,355,2)
    assert_equal [[2,355,1288,"venta"]],rows.call(6).map{|r|r.values_at("unidades","costo_unitario","margen_centavos","origen_costo")}

    captured=@store.report("margen",period(3),0)
    assert_equal [7,nil,true],captured.first.values_at("unidades","costo_unitario","costo_pendiente")
    refute captured.first.key?("origen_costo")
    assert_equal captured,@store.report("margen",period(3).merge("base"=>"capturado"),0)
    assert_raises(Invalid){@store.report("margen",period(3).merge("ordenar"=>"lote","direccion"=>"asc"),0)}
    assert_raises(Invalid){@store.margin_summary(period(3).merge("base"=>"invalida"))}

    # The returned lot at 275 is attested; a missing reversal at zero must not acquire the captured cost.
    @db.rows("UPDATE sale_lines SET cost=950 WHERE sale=?",ticket)
    @db.rows("DELETE FROM consignment_events WHERE refund=? AND lot=?",first,zero)
    assert_equal [[first,"sin_conciliar",nil,-1,nil,nil],[first,"consignacion",paid,-3,275,-2175]],
      amounts.call(rows.call(4))

    # Preserve a ticket's full revenue and units if the trace exceeds what was actually sold.
    @db.rows("UPDATE consignment_events SET quantity=10 WHERE lot=? AND kind='venta'",paid)
    invalid=rows.call(3,{"cobertura"=>"sin_costo"}).first
    assert_equal [ticket,"sin_conciliar",7,nil,nil],invalid.values_at("documento","origen_costo","unidades","lote","margen_centavos")
    assert_equal [1,7,7000,nil],totals.call(3).values_at("partidas","unidades_sin_costo","ingreso_neto_centavos","costo_conocido_centavos")
  end

  def test_report_permissions_and_dates
    %w[caja almacen compras_agente].each do |role|
      assert_raises(Forbidden){actor(role).margin_summary(period(2))}
      assert_raises(Forbidden){actor(role).report("margen",period(2),0)}
    end
    assert_raises(Invalid){@store.margin_summary(period(2,1))}
  end
end
