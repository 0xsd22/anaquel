require "minitest/autorun"
require_relative "../store"

class InventoryReportTest < Minitest::Test
  class CountingDatabase < Database
    attr_accessor :queries
    def rows(sql,*args)
      @queries=(@queries || 0)+1
      super
    end
  end

  def setup
    @db=CountingDatabase.new(":memory:")
    @db.setup
    @store=Store.new(@db,{"operator"=>"Pruebas","role"=>"gerencia","location"=>"Sala"})
    @today=Date.today
    @params={"desde"=>(@today-30).iso8601,"hasta"=>@today.iso8601}
    54.times do |i|
      id=format("%03d",i)
      @db.rows("INSERT INTO books(id,code,title,author) VALUES(?,?,?,'')",id,id,"Libro #{id}")
      @db.rows("INSERT INTO stock(book,location,quantity) VALUES(?, 'Sala',0)",id)
    end
    @db.rows("INSERT INTO stock(book,location,quantity) VALUES('001', 'Bodega',0)")
    @sequence=0
  end

  def teardown
    @db.close
  end

  def test_valuation_summary_matches_the_selected_stock
    move("001",1,20,"recepcion")
    move("001",1,12,"recepcion","Bodega")
    move("002",1,-4,"apertura")
    move("003",1,2,"recepcion")
    move("053",1,3,"recepcion")
    @db.rows("UPDATE books SET cost=123 WHERE id IN ('001','002')")
    @db.rows("UPDATE books SET cost=0 WHERE id='003'")
    assert_equal [2460,22,3,4],@store.valuation_summary.values_at("valor_positivo_centavos","unidades_con_costo","unidades_sin_costo","unidades_en_deficit")
    {"con_costo"=>%w[001 003],"sin_costo"=>["053"],"deficit"=>["002"]}.each do |key,ids|
      query=@params.merge("cobertura"=>key)
      assert_equal ids,@store.report("valoracion",query,0).map{|row|row.fetch("articulo")}
    end
    assert_raises(Invalid){@store.report("valoracion",{"cobertura"=>"otro"},0)}
    assert_raises(Forbidden){Store.new(@db,{"role"=>"caja","location"=>"Sala"}).valuation_summary}
  end

  def move(book,days,qty,kind,location="Sala")
    day=@today-days
    at=Time.local(day.year,day.month,day.day,12).utc.iso8601(6)
    @sequence+=1
    @db.rows("INSERT INTO movements VALUES(?,?,?,?,?,'doc','Pruebas',?)",format("%03d",@sequence),book,location,qty,kind,at)
    @db.rows("UPDATE stock SET quantity=quantity+? WHERE book=? AND location=?",qty,book,location)
  end

  def test_aging_fifo_negative_opening_unknown_receipts_and_pagination
    move("001",120,-3,"apertura")
    move("001",110,5,"recepcion") # two dated units remain after the opening deficit
    move("001",100,4,"consignacion")
    move("001",95,-3,"venta")    # consumes both dated units and one of the four unknown units
    move("001",91,2,"recepcion")
    move("001",90,3,"recepcion")
    move("001",31,4,"recepcion")
    move("001",30,1,"recepcion")
    move("001",10,9,"recepcion","Bodega")
    move("003",5,-7,"apertura")
    move("003",1,2,"recepcion")
    @db.queries=0
    rows=@store.report("antiguedad",@params,0)
    assert_equal 1,@db.queries
    assert_equal 50,rows.length
    assert_equal({"articulo"=>"001","unidades"=>13,"hasta_30"=>1,"dias_31_a_90"=>7,"mas_de_90"=>2,
                  "edad_desconocida"=>3,"deficit_pendiente"=>0,"titulo"=>"Libro 001"},rows[1])
    assert_equal [-5,5,0],rows[3].values_at("unidades","deficit_pendiente","edad_desconocida")
    assert_equal 0,rows[0].fetch("unidades")
    assert_equal rows.slice(2,2),@store.report("antiguedad",@params,2,limit:2)
    assert_equal %w[050 051 052 053],@store.report("antiguedad",@params,50,limit:500).map { |r| r.fetch("articulo") }
    assert_empty @store.report("antiguedad",@params,54,limit:500)
    assert_raises(Invalid) { @store.report("antiguedad",@params,0,limit:-1) }
  end

  def test_age_summary_local_midnight_consignment_and_filter_before_pagination
    move("001",120,8,"apertura")
    move("001",91,2,"consignacion_recepcion")
    move("001",30,4,"recepcion")
    move("053",31,7,"consignacion_recepcion")
    move("052",31,1,"recepcion")
    move("002",2,-3,"apertura")
    move("001",4,12,"recepcion","Bodega")
    # 23:59 in the shop already has the next calendar date in UTC.
    [2,4,5].zip([91,31,31]).each do |seq,days|
      date=@today-days
      stamp=Time.local(date.year,date.month,date.day,23,59).utc.iso8601(6)
      @db.rows("UPDATE movements SET at=? WHERE id=?",stamp,format("%03d",seq))
    end
    summary=@store.age_summary
    assert_equal [3,22,4,8,2,8,3],summary.values_at("productos_con_existencias","unidades_con_existencias","hasta_30","dias_31_a_90","mas_de_90","edad_desconocida","unidades_en_deficit")
    assert_equal [54,3,1,2,1,1,1],summary.fetch("productos_por_tramo").values_at("todos","con_existencias","hasta_30","dias_31_a_90","mas_de_90","edad_desconocida","deficit")
    rows=@store.report("antiguedad",@params,0).first(3)
    assert_equal [4,0,2,8],rows[1].values_at(*InventoryAgeReport::BUCKETS)
    assert_equal [rows[1]],@store.report("antiguedad",{"tramo"=>"mas_de_90"},0)
    assert_equal [rows[2]],@store.report("antiguedad",{"tramo"=>"deficit"},0)
    params={"tramo"=>"dias_31_a_90","ordenar"=>"unidades","direccion"=>"desc"}
    assert_equal "053",@store.report("antiguedad",params,0,limit:1).first.fetch("articulo")
    assert_equal "052",@store.report("antiguedad",params,1,limit:1).first.fetch("articulo")
    rotation=@store.report("rotacion",{"desde"=>(@today-91).iso8601,"hasta"=>@today.iso8601},0)
    assert_equal 6,rotation[1].fetch("recibido")
    assert_raises(Invalid){@store.report("antiguedad",{"tramo"=>"invalido"},0)}
    @db.rows("UPDATE stock SET quantity=quantity+2 WHERE book='001' AND location='Sala'")
    assert_raises(Invalid){@store.age_summary}
    assert_raises(Invalid){@store.report("antiguedad",{"tramo"=>"con_existencias"},0)}
  end

  def test_opening_receipts_keep_unknown_units_in_their_fifo_positions
    move("001",7,8,"apertura")
    [[1,2,105],[2,3,nil],[3,3,40]].each do |pos,qty,days|
      @db.rows("INSERT INTO opening_age_parts VALUES('001',?,?,?,?,?)",pos,qty,days&&(@today-days).iso8601,days&&pos.to_s,days&&"F"+pos.to_s)
    end
    move("001",4,-4,"venta")
    move("001",2,1,"recepcion")
    expected=[1,3,0,1]
    assert_equal expected,@store.inventory_age("001",5).values_at(*InventoryAgeReport::BUCKETS)
    assert_equal expected,@store.report("antiguedad",{},0)[1].values_at(*InventoryAgeReport::BUCKETS)
    assert_equal expected,@store.report("antiguedad",{"tramo"=>"edad_desconocida"},0).first.values_at(*InventoryAgeReport::BUCKETS)
    assert_equal expected,@store.age_summary.values_at(*InventoryAgeReport::BUCKETS)
    detail=@store.article_age("001",0)
    assert_equal expected,detail.fetch("tramos").values_at(*InventoryAgeReport::BUCKETS)
    assert_equal [[1,"sin_fecha",nil],[3,"entrega_historica","F3"],[1,"recepcion",nil]],detail.fetch("filas").map{|r|r.values_at("unidades","origen","entrega_historica")}
    assert_equal [(@today-40).iso8601,"3"],detail.fetch("filas")[1].values_at("fecha_recepcion","movimiento_historico")
    assert_empty @store.article_age("001",50).fetch("filas")
    by_date=@store.article_age("001",0,{"ordenar"=>"fecha_recepcion","direccion"=>"desc"})
    assert_equal %w[recepcion entrega_historica sin_fecha],by_date.fetch("filas").map{|row|row.fetch("origen")}
    assert_raises(Invalid){@store.article_age("001",0,{"ordenar"=>"precio","direccion"=>"desc"})}
    assert_equal 1,@store.report("rotacion",@params,0)[1].fetch("recibido")
  end

  def test_sort_uses_every_matching_item_before_paging
    move("053",4,120,"recepcion")
    move("002",93,9,"recepcion")
    move("052",2,15,"recepcion")
    move("053",1,-9,"venta")
    @db.rows("UPDATE books SET cost=10 WHERE id IN ('002','052','053')")
    {"antiguedad"=>"hasta_30","valoracion"=>"valor_centavos","rotacion"=>"venta_neta"}.each do |name,key|
      params=@params.merge("ordenar"=>key,"direccion"=>"desc")
      assert_equal "053",@store.report(name,params,0,limit:1).first["articulo"]
      second=@store.report(name,params,1,limit:1)
      refute_equal "053",second.first["articulo"]
      assert_equal @store.report(name,params,0,limit:2).last,second.first
    end
    assert_raises(Invalid){@store.report("valoracion",@params.merge("ordenar"=>"titulo","direccion"=>"incorrecta"),0)}
  end

  def test_aging_rejects_unsupported_deficit_and_mismatched_ledger
    move("002",10,-1,"venta")
    assert_raises(Invalid) { @store.report("antiguedad",@params,2,limit:1) }
    @db.rows("UPDATE stock SET quantity=7 WHERE book='003'")
    assert_raises(Invalid) { @store.report("antiguedad",@params,3,limit:1) }
  end

  def test_rotation_receipts_net_sales_period_boundaries_and_location
    move("001",31,-3,"apertura")
    move("001",30,8,"recepcion")
    move("001",29,-4,"venta")
    move("001",0,1,"devolucion_cliente")
    move("001",-1,6,"recepcion")
    move("001",4,4,"recepcion","Bodega")
    move("002",2,3,"consignacion")
    @db.queries=0
    rows=@store.report("rotacion",@params,1,limit:2)
    assert_equal 1,@db.queries
    assert_equal({"articulo"=>"001","titulo"=>"Libro 001","stock_actual"=>8,"venta_neta"=>3,
                  "recibido"=>8,"stock_inicial"=>-3,"proporcion_vendida"=>0.6},rows[0])
    assert_equal [3,0,0,0,nil],rows[1].values_at("stock_actual","venta_neta","recibido","stock_inicial","proporcion_vendida")
    assert_equal rows,@store.report("rotacion",@params,0).slice(1,2)
  end
  def test_rotation_filters_are_applied_to_products_before_ranking_and_paging
    %w[002 051 052 053].each do |id|
      @db.rows("UPDATE books SET author='María Sol',title='Índigo '||id WHERE id=?",id)
      @db.rows("INSERT INTO book_categories VALUES(?,'M','Área azul'),(?,'M2','Área azul')",id,id)
      @db.rows("INSERT INTO book_distributors VALUES(?,'D','Estación')",id)
      @db.rows("INSERT INTO book_publishers VALUES(?,'E','Edición original')",id)
      @db.rows("INSERT INTO book_business_source(book,area,subcategory,rule) VALUES(?,'papeleria','Papel','ensayo')",id)
    end
    move("002",3,1,"devolucion_cliente")
    move("002",31,5,"apertura")
    move("051",3,8,"recepcion")
    move("051",2,-5,"venta")
    move("052",3,6,"recepcion")
    move("052",2,-1,"venta")
    move("053",3,1,"devolucion_cliente") # Negative sales with no known supply.
    move("001",3,99,"recepcion","Bodega")
    filters={"titulo"=>"indigo","autor"=>"maria sol","editorial"=>"edicion original","distribuidor"=>"estacion",
             "categoria"=>"area azul","area"=>"papeleria","subcategoria"=>"Papel","q"=>"INDIGO"}
    expected={"recibido"=>{"asc"=>%w[002 053 052 051],"desc"=>%w[051 052 002 053]},
              "proporcion_vendida"=>{"asc"=>%w[002 052 051 053],"desc"=>%w[051 052 002 053]}}
    expected.each do |key,orders|
      orders.each do |dir,ids|
        opts=@params.merge(filters).merge("ordenar"=>key,"direccion"=>dir)
        sql,args=@store.rotation_query(opts)
        full=@db.rows(sql,*args)
        assert_equal ids,full.map{|row|row.fetch("articulo")}
        assert_equal full,[0,2].flat_map{|offset|@store.report("rotacion",opts,offset,limit:2)}
      end
    end
    assert_equal %w[002 051 052 053],@store.report("rotacion",@params.merge(filters),0).map{|r|r["articulo"]}
    assert_equal ["052"],@store.report("rotacion",@params.merge(filters).merge("articulo"=>"052"),0).map{|r|r["articulo"]}
    assert_empty @store.report("rotacion",@params.merge(filters).merge("area"=>"restaurante"),0)
    foreign=Store.new(@db,{"operator"=>"Otro","location"=>"Bodega","role"=>"contabilidad"})
    assert_empty foreign.report("rotacion",@params.merge(filters),0)
    assert_equal 99,foreign.report("rotacion",@params,0).first.fetch("recibido")
  end

  def test_opening_mode_explicit_boundaries_nulls_and_genuine_receipts
    from,to=@store.period(@params).map{|stamp|Time.iso8601(stamp)}
    add=lambda do |id,at,qty,kind|
      @sequence+=1
      @db.rows("INSERT INTO movements VALUES(?,?,?,?,?,'ensayo','Prueba',?)",@sequence.to_s,id,"Sala",qty,kind,at.utc.iso8601(6))
      @db.rows("UPDATE stock SET quantity=quantity+? WHERE location='Sala' AND book=?",qty,id)
    end
    us=Rational(1,1_000_000)
    add.call("000",from,8,"apertura")
    add.call("000",from,-2,"venta")
    add.call("000",to-us,1,"devolucion_cliente")
    add.call("000",to,30,"recepcion")
    add.call("000",to,-1,"venta")
    add.call("001",from,0,"apertura")
    add.call("002",from,-9,"apertura")
    add.call("002",from+1,2,"recepcion")
    add.call("003",from-us,8,"apertura")
    add.call("003",from,-1,"venta")
    add.call("004",from,4,"recepcion")
    add.call("004",from,-1,"venta")
    add.call("005",from+1,6,"consignacion")
    add.call("005",from+2,-2,"venta")
    base=@store.report("rotacion",@params,0)
    assert_equal base,@store.report("rotacion",@params.merge("incluir_apertura"=>"0"),0)
    previous=base.first
    assert_equal %w[articulo titulo stock_actual venta_neta recibido stock_inicial proporcion_vendida],previous.keys
    assert_equal [0,0,1,nil,36],previous.values_at("recibido","stock_inicial","venta_neta","proporcion_vendida","stock_actual")
    opted=@params.merge("incluir_apertura"=>"1")
    active=@store.report("rotacion",opted,0)
    assert_equal previous.keys+["apertura_en_periodo"],active.first.keys
    assert_equal [8,0,1,0.125],active.first.values_at("apertura_en_periodo","recibido","venta_neta","proporcion_vendida")
    assert_equal [0,nil],active[1].values_at("apertura_en_periodo","proporcion_vendida")
    assert_equal [-9,2,nil],active[2].values_at("apertura_en_periodo","recibido","proporcion_vendida")
    assert_equal [nil,8,0.125],active[3].values_at("apertura_en_periodo","stock_inicial","proporcion_vendida")
    assert_equal [nil,4,0.25],active[4].values_at("apertura_en_periodo","recibido","proporcion_vendida")
    assert_equal [nil,0,2,nil],active[5].values_at("apertura_en_periodo","recibido","venta_neta","proporcion_vendida")
    assert_equal %w[004 000 003],@store.report("rotacion",opted.merge("ordenar"=>"proporcion_vendida","direccion"=>"desc"),0,limit:3).map{|r|r["articulo"]}
    assert_equal %w[002 001 000],@store.report("rotacion",opted.merge("ordenar"=>"apertura_en_periodo","direccion"=>"asc"),0,limit:3).map{|r|r["articulo"]}
    assert_raises(Invalid){@store.rotation_query(@params.merge("incluir_apertura"=>"verdadero"))}
    assert_raises(Invalid){@store.rotation_query(@params.merge("ordenar"=>"apertura_en_periodo","direccion"=>"desc"))}
    assert_raises(Forbidden){Store.new(@db,{"operator"=>"Caja","location"=>"Sala","role"=>"caja"}).rotation_query(opted)}
  end

end
