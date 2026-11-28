require "minitest/autorun"
require "delegate"
require_relative "../app"
require_relative "fixtures/archived_supplier_receipts"
require_relative "fixtures/archived_lot_evidence"

class ImportedConsignmentTest < Minitest::Test
  SNAP="a"*64
  MARKER={"snapshot"=>SNAP,"ubicacion"=>"Sucursal de ensayo","corte"=>"2026-11-27T11:18:41-06:00","publicado"=>"2026-11-27T23:45:52Z"}.freeze
  LARGE="9007199254740993"
  def setup
    @db=Database.new(":memory:")
    @db.setup
    @db.rows("ATTACH DATABASE ':memory:' AS public")
    @db.rows("CREATE TABLE public.pilot_hist_consignacion_lotes(snapshot text,lote integer,proveedor integer,articulo integer,codigo text,titulo text,albaran integer,vencimiento text,recibidas integer,cargadas integer,devueltas integer,pendientes integer,PRIMARY KEY(snapshot,lote))")
    @db.rows("CREATE TABLE public.pilot_hist_consignacion_eventos(snapshot text,lote integer,linea integer,operacion text,fecha text,albaran integer,cantidad integer,entrada integer,cargo integer,devolucion integer,PRIMARY KEY(snapshot,lote,linea))")
    52.times do |i|
      @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",SNAP,i+1,LARGE,1234,"000.3","Novela %_!","9123",nil,3,1,0,2)
    end
    @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES(?,53,NULL,888,NULL,NULL,NULL,'2026-01-02 17:45:00',4,1,3,0)",SNAP)
    @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES(?,54,NULL,889,'00123','Sin distribuidor',NULL,NULL,5,0,0,5)",SNAP)
    @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES('otra',1,99,999,'OCULTO','Otro corte',1,NULL,999,0,0,999)")
    54.times do |i|
      @db.rows("INSERT INTO public.pilot_hist_consignacion_eventos VALUES(?,?,?,?,?,?,?,?,?,?)",SNAP,1,i+1,"D",i.zero? ? nil : "2025-01-01 12:00:01",LARGE,1,1,0,0)
    end
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET recibidas=54,cargadas=0,devueltas=2,pendientes=52 WHERE snapshot=? AND lote=1",SNAP)
    @db.rows("INSERT INTO public.pilot_hist_consignacion_eventos VALUES(?,1,55,'V',NULL,NULL,2,0,0,2)",SNAP)
    @db.rows("INSERT INTO public.pilot_hist_consignacion_eventos VALUES('otra',1,1,'V',NULL,NULL,100,0,0,100)")
  end
  def teardown;@db.close;end
  def store(role="almacen",site="Sucursal de ensayo")
    Store.new(@db,{"role"=>role,"operator"=>"Prueba","location"=>site})
  end
  def read(mode,filters={},offset=0,role="almacen")
    client=store(role)
    client.stub(:imported_consignment_marker,MARKER){client.imported_consignments(mode,filters,offset)}
  end
  def test_supplier_and_lot_balances_search_and_full_totals
    summary=read("proveedores")
    assert_equal MARKER.reject{|k,_|k=="snapshot"},summary["publicacion"]
    assert_equal [2,2,53,212,51,2,159],summary["totales"].values_at("filas","proveedores","lotes","recibidas","cargadas","devueltas","pendientes")
    assert_equal [LARGE,nil],summary["filas"].map{|r|r["proveedor"]}
    %w[9007199254740993 1234 000.3 Novela %_! 9123].each do |query|
      assert_equal [LARGE],read("proveedores",{"q"=>query})["filas"].map{|r|r["proveedor"]}
    end
    assert_empty read("proveedores",{"q"=>"__ausente__"})["filas"]
    closed=read("lotes",{"saldo"=>"todos","lote"=>"53","proveedor"=>"sin_proveedor"})
    assert_equal [nil,nil,nil,"2026-01-02T17:45:00",0],closed["filas"].first.values_at("proveedor","codigo","albaran","vencimiento","pendientes")
    assert_equal 2,read("lotes",{"saldo"=>"todos","proveedor"=>"sin_proveedor"})["totales"]["filas"]
    assert_equal 1,read("lotes",{"saldo"=>"cerrado"})["totales"]["lotes"]
    filters={"proveedor"=>LARGE}
    first=read("lotes",filters);last=read("lotes",filters,50,"contabilidad")
    assert_equal [true,false],[first["siguiente"],last["siguiente"]]
    assert_equal first["totales"],last["totales"]
    assert_equal (1..52).to_a,(first["filas"]+last["filas"]).map{|r|r.fetch("lote")}
    assert_equal ["1234","000.3","9123"],last["filas"].first.values_at("articulo","codigo","albaran")
    assert_equal [0,0],read("lotes",{"lote"=>"999999"})["totales"].values_at("proveedores","lotes")
  end
  def test_sorting_runs_before_paging_and_never_changes_totals_or_publication
    params={"proveedor"=>LARGE,"ordenar"=>"lote","direccion"=>"desc"}
    start=read("lotes",params);rest=read("lotes",params,50)
    assert_equal (1..52).to_a.reverse,(start["filas"]+rest["filas"]).map{|r|r["lote"]}
    assert_equal read("lotes",{"proveedor"=>LARGE})["totales"],rest["totales"]
    assert_equal [nil,LARGE],read("proveedores",{"ordenar"=>"pendientes","direccion"=>"asc"})["filas"].map{|r|r["proveedor"]}
    assert_equal LARGE,read("lotes",{"ordenar"=>"proveedor","direccion"=>"asc"}).dig("filas",0,"proveedor")
    params={"lote"=>"1","ordenar"=>"unidades","direccion"=>"desc"}
    assert_equal 55,read("movimientos",params).dig("filas",0,"linea")
    first=read("movimientos",params)["filas"];last=read("movimientos",params,50)["filas"]
    assert_equal 55,(first+last).map{|r|r["linea"]}.uniq.size
    assert_raises(Invalid){read("movimientos",params.merge("ordenar"=>"lotes"))}
    assert_raises(Invalid){read("lotes",{"direccion"=>"desconocida"})}
  end

  def test_receipt_link_requires_the_published_supplier_and_consignment_line
    ArchivedSupplierReceiptFixture.seed(@db,location:MARKER.fetch("ubicacion"))
    @db.rows("UPDATE pilot_hist_entregas_proveedor SET proveedor=? WHERE albaran=7001",LARGE)
    @db.rows("UPDATE pilot_hist_entregas_partidas SET articulo='1234' WHERE albaran=7001")
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET albaran=7001 WHERE lote<=4")
    options={"lote"=>"1","incluir_entrega"=>"1"}
    receipt=lambda{|lot| read("lotes",options.merge("lote"=>lot))["filas"].first.fetch("entrega_origen")}
    assert_nil receipt.call("1") # different cut
    %w[pilot_distributor_publication pilot_hist_entregas_publicacion].each{|table|@db.rows("UPDATE "+table+" SET manifest=?",SNAP)}
    @db.rows("UPDATE pilot_opening SET snapshot=?",SNAP)
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET proveedor=42 WHERE lote=2")
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET articulo=5 WHERE lote=3")
    assert_equal({"albaran"=>"7001","referencia"=>"000009","proveedor_nombre"=>"Editorial del ensayo"},receipt.call("1"))
    assert_nil receipt.call("2")
    assert_nil receipt.call("3")
    @db.rows("UPDATE pilot_hist_entregas_partidas SET tipo_stock='F' WHERE albaran=7001")
    assert_nil receipt.call("1")
    refute read("lotes",{"lote"=>"1"})["filas"].first.key?("entrega_origen")
  end

  def test_deposit_candidates_expose_every_printed_line_and_compare_documented_terms_across_pages
    ArchivedSupplierReceiptFixture.seed(@db,location:MARKER.fetch("ubicacion"))
    @db.rows("UPDATE pilot_hist_entregas_proveedor SET proveedor=? WHERE albaran=7001",LARGE)
    @db.rows("UPDATE pilot_hist_entregas_partidas SET articulo='1234' WHERE albaran=7001")
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET albaran=7001 WHERE snapshot=? AND lote=1",SNAP)
    client=store("contabilidad")
    client.stub(:imported_consignment_marker,MARKER) do
      lookup=lambda{|offset=0|client.consignment_delivery_lines(1,{"corte_id"=>SNAP},offset)}
      assert_raises(Invalid){lookup.call}
      %w[pilot_distributor_publication pilot_hist_entregas_publicacion].each{|table|@db.rows("UPDATE "+table+" SET manifest=?",SNAP)}
      @db.rows("UPDATE pilot_opening SET snapshot=?",SNAP)
      result=lookup.call
      assert_equal [LARGE,"1234",SNAP,1,52,1,"varias_iguales",50],result.values_at("proveedor","articulo","corte_id","lote","total_partidas","condiciones_distintas","coincidencia","siguiente")
      assert_equal ["7001","000009","Editorial del ensayo",nil,nil],result.fetch("entrega_origen").values_at("albaran","referencia","proveedor_nombre","divisa","divisa_nombre")
      assert_equal ["Título impreso 1",2,1,"D","C","11.2345","0.0000","2.50","0.00","19.9999"],result.fetch("filas").first.values_at("descripcion","documentadas","recibidas","tipo_stock","tipo_precio","precio","precio_ext","descuento","iva","pvp")
      assert_equal (1..52).to_a,(result.fetch("filas")+lookup.call(50).fetch("filas")).map{|r|r.fetch("linea")}
      assert_nil lookup.call(50)["siguiente"]
      @db.rows("UPDATE pilot_hist_entregas_proveedor SET divisa='OR',divisa_nombre='Divisa documentada' WHERE albaran=7001")
      ImportedConsignments::OPENING_LINE_TERMS.each do |field|
        # A single changed field on the final page must split the signature.
        old=@db.one("SELECT "+field+" AS term FROM pilot_hist_entregas_partidas WHERE albaran=7001 AND linea=52").fetch("term")
        @db.rows("UPDATE pilot_hist_entregas_partidas SET "+field+"=NULL WHERE albaran=7001 AND linea=52")
        assert_equal [2,"varias_distintas"],lookup.call.values_at("condiciones_distintas","coincidencia")
        assert_nil lookup.call(50).fetch("filas").last.fetch(field)
        @db.rows("UPDATE pilot_hist_entregas_partidas SET "+field+"=? WHERE albaran=7001 AND linea=52",old)
      end
      @db.rows("UPDATE pilot_hist_entregas_partidas SET tipo_stock='F' WHERE albaran=7001 AND linea>2")
      @db.rows("UPDATE pilot_hist_entregas_partidas SET articulo='otro' WHERE albaran=7001 AND linea=2")
      assert_equal ["unica",1],lookup.call.values_at("coincidencia","total_partidas")
      assert_equal ["OR","Divisa documentada"],lookup.call.dig("entrega_origen").values_at("divisa","divisa_nombre")
      assert_empty lookup.call(50).fetch("filas")
      assert_raises(Invalid){client.consignment_delivery_lines(1,{"corte_id"=>"anterior"})}
      assert_raises(Invalid){client.consignment_delivery_lines(1,{},-1)}
      assert_raises(Invalid){client.consignment_delivery_lines(53)}
      @db.rows("UPDATE pilot_hist_entregas_proveedor SET proveedor='otro' WHERE albaran=7001")
      assert_raises(Invalid){lookup.call}
    end
    assert_raises(Forbidden){store("caja").consignment_delivery_lines("1")}
    assert_raises(Invalid){store("gerencia","Otro lugar").consignment_delivery_lines("1")}
  end

  def test_unlinked_worklist_explains_evidence_and_reconciles_pages_and_csv
    ArchivedSupplierReceiptFixture.seed(@db,location:MARKER.fetch("ubicacion"))
    %w[pilot_distributor_publication pilot_hist_entregas_publicacion].each{|table|@db.rows("UPDATE "+table+" SET manifest=?",SNAP)}
    @db.rows("UPDATE pilot_opening SET snapshot=?",SNAP)
    @db.rows("UPDATE pilot_hist_entregas_proveedor SET proveedor=?,proveedor_nombre='Editorial Trébol' WHERE albaran IN (7001,7002)",LARGE)
    @db.rows("UPDATE pilot_hist_entregas_partidas SET articulo='1234'")
    @db.rows("INSERT INTO pilot_hist_entregas_proveedor(location,albaran,proveedor) VALUES('Otra sucursal',9123,?)",LARGE)
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET albaran=7001 WHERE snapshot=? AND lote BETWEEN 1 AND 5",SNAP)
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET proveedor=7 WHERE lote=2")
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET articulo=50 WHERE lote=3")
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET albaran=7002 WHERE lote=4")
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET proveedor=NULL WHERE lote=5")
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET titulo='=prueba' WHERE lote=6")
    client=store
    client.stub(:imported_consignment_marker,MARKER) do
      order={"ordenar"=>"lote","direccion"=>"asc"}
      read=->(q={},offset=0){client.consignment_unlinked_deliveries(order.merge(q),offset)}
      first=read.call
      last=read.call({},50)
      assert first.fetch("disponible")
      assert_equal SNAP,first.dig("publicacion","corte_id")
      assert_equal [50,nil],[first.fetch("siguiente"),last.fetch("siguiente")]
      all=first.fetch("filas")+last.fetch("filas")
      assert_equal (2..54).to_a,all.map{|row|row.fetch("lote")}
      assert_equal (2..54).to_a.reverse,read.call({"direccion"=>"desc"}).fetch("filas").map{|r|r["lote"]}+read.call({"direccion"=>"desc"},50).fetch("filas").map{|r|r["lote"]}
      assert_equal first.fetch("totales"),last.fetch("totales")
      assert_equal [53,4,2],first.fetch("totales").values_at("lotes","articulos","proveedores")
      ImportedConsignments::LOT_BALANCES.each{|field|assert_equal all.sum{|row|row.fetch(field)},first.fetch("totales").fetch(field)}
      reasons=all.to_h{|row|[row.fetch("lote"),row.fetch("motivo")]}
      assert_equal %w[proveedor_distinto sin_partida_articulo sin_partida_deposito sin_proveedor sin_cabecera sin_albaran],reasons.values_at(2,3,4,5,6,53)
      assert all.all?{|row|row.fetch("importe_liquidable").nil?}
      assert_equal [3],read.call({"q"=>"trebol","motivo"=>"sin_partida_articulo","articulo"=>"50"}).fetch("filas").map{|r|r["lote"]}
      assert_equal [53],read.call({"saldo"=>"cerrado","proveedor"=>"sin_proveedor"}).fetch("filas").map{|r|r["lote"]}
      assert_equal [6],read.call({"q"=>"=prueba"}).fetch("filas").map{|r|r["lote"]}
      assert_equal 0,read.call({"lote"=>"1"}).dig("totales","lotes")
      csv=[]
      client.consignment_unlinked_deliveries(order,0,csv:csv)
      assert_equal ImportedConsignments::UNLINKED_FIELDS,csv.shift
      assert_equal all.map{|r|r["lote"]},csv.map(&:first)
      assert_equal "'=prueba",csv.find{|row|row.first==6}[3]
      assert csv.all?{|row|row.last.nil?}
      assert_raises(Invalid){client.consignment_unlinked_deliveries(order,50,csv:[])}
      %w[motivo saldo ordenar direccion].each{|key|assert_raises(Invalid){read.call({key=>"no_valido"})}}
      # A publication for this branch can match its own delivery controls while
      # belonging to a different consignment cutoff.
      %w[pilot_distributor_publication pilot_hist_entregas_publicacion].each{|table|@db.rows("UPDATE "+table+" SET manifest='otra'")}
      @db.rows("UPDATE pilot_opening SET snapshot='otra'")
      assert_equal [false,nil,[]],read.call.values_at("disponible","totales","filas")
      assert_raises(Invalid){client.consignment_unlinked_deliveries({},0,csv:[])}
    end
    assert_equal [false,nil,nil],store("contabilidad","Otra").consignment_unlinked_deliveries({}).values_at("disponible","publicacion","totales")
    %w[caja compras_agente].each{|role|assert_raises(Forbidden){store(role).consignment_unlinked_deliveries({})}}
  end
  def test_optional_verified_source_reference_and_archived_return_follow_the_original_lot_event
    branch=MARKER.fetch("ubicacion")
    ArchivedSupplierReceiptFixture.seed(@db,location:branch)
    %w[pilot_distributor_publication pilot_hist_entregas_publicacion].each{|table|@db.rows("UPDATE "+table+" SET manifest=?",SNAP)}
    @db.rows("UPDATE pilot_opening SET snapshot=?",SNAP)
    row={"lote"=>1,"linea"=>55,"albaran"=>"2002","partida"=>"0004","proveedor"=>LARGE,"articulo"=>"1234","unidades"=>2,"abonadas"=>nil,"fecha"=>"2025-01-02"}
    ArchivedLotEvidenceFixture.seed(@db,location:branch,snapshot:SNAP,restore:"test-restore",archive:"test-archive",
      references:{1=>"Ajuste de regularización"},returns:[row,row.merge("linea"=>54)])
    @db.rows("UPDATE public.pilot_hist_consignacion_eventos SET fecha='2025-01-02 12:00:00',albaran=2002 WHERE snapshot=? AND lote=1 AND linea IN(54,55)",SNAP)
    client=store
    client.stub(:imported_consignment_marker,MARKER) do
      assert_equal "Ajuste de regularización",client.consignment_unlinked_deliveries({"q"=>"regularizacion"}).dig("filas",0,"referencia_original")
      csv=[]
      client.consignment_unlinked_deliveries({"q"=>"regularización"},0,csv:csv)
      assert_equal ["Ajuste de regularización"],csv.drop(1).map{|line|line.fetch(csv.first.index("referencia_original"))}
      lot=client.imported_consignments("lotes",{"lote"=>"1","incluir_entrega"=>"1"},0)
      assert_equal [true,nil,"Ajuste de regularización"],[lot["evidencia_publicada"],lot.dig("filas",0,"entrega_origen"),lot.dig("filas",0,"referencia_original")]
      page=-> { client.imported_consignments("movimientos",{"lote"=>"1"},50) }
      by_line=->(n) { page.call.fetch("filas").find{|e|e.fetch("linea")==n} }
      assert_equal row.reject{|key,_|%w[lote linea].include?(key)},by_line.call(55).fetch("devolucion_origen")
      assert_nil by_line.call(54).fetch("devolucion_origen")
      %w[fecha proveedor articulo albaran unidades].each do |key|
        @db.rows("UPDATE pilot_hist_lotes_devoluciones SET "+key+"=? WHERE linea=55",key=="unidades" ? 12 : "otro")
        assert_nil by_line.call(55).fetch("devolucion_origen")
        @db.rows("UPDATE pilot_hist_lotes_devoluciones SET "+key+"=? WHERE linea=55",row.fetch(key))
      end
      {"manifest"=>SNAP,"archive_snapshot"=>"test-archive","restauracion"=>"test-restore","huella"=>"d"*64}.each do |key,correct|
        @db.rows("UPDATE pilot_hist_lotes_evidencia_publicacion SET "+key+"='otro'")
        assert_equal false,page.call.fetch("evidencia_publicada")
        refute by_line.call(55).key?("devolucion_origen")
        gaps=client.consignment_unlinked_deliveries({"lote"=>"1"})
        assert_equal [true,false,nil],[gaps["disponible"],gaps["evidencia_publicada"],gaps.dig("filas",0,"referencia_original")]
        @db.rows("UPDATE pilot_hist_lotes_evidencia_publicacion SET "+key+"=?",correct)
      end
    end
  end

  def test_same_manifest_different_restore_hides_both_receipt_links_and_supplier_names
    ArchivedSupplierReceiptFixture.seed(@db,location:MARKER.fetch("ubicacion"))
    @db.rows("UPDATE pilot_hist_entregas_proveedor SET proveedor=? WHERE albaran=7001",LARGE)
    @db.rows("UPDATE pilot_hist_entregas_partidas SET articulo='1234' WHERE albaran=7001")
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET albaran=7001 WHERE snapshot=? AND lote=1",SNAP)
    %w[pilot_distributor_publication pilot_hist_entregas_publicacion].each do |table|
      @db.rows("UPDATE "+table+" SET manifest=?,restore_identity='base|log|9001'",SNAP)
    end
    @db.rows("UPDATE pilot_opening SET snapshot=?",SNAP)
    @db.rows("CREATE TABLE public.pilot_hist_consignacion_publicacion(singleton boolean,snapshot text,location text,controles text)")
    @db.rows("INSERT INTO public.pilot_hist_consignacion_publicacion VALUES(true,?,?,?)",SNAP,MARKER["ubicacion"],'{"lsn_final":"9001"}')
    # Execute the production provenance predicate. Only PostgreSQL's split_part
    # and schema discovery are substituted for this in-memory regression.
    @db.instance_variable_get(:@db).create_function("split_part",3) do |fn,value,delimiter,index|
      fn.result=value.split(delimiter).fetch(index.negative? ? index : index-1,"").force_encoding("UTF-8") if value
    end
    @db.instance_variable_get(:@db).create_function("to_regclass",1){|fn,_|fn.result=nil}
    adapter=SimpleDelegator.new(@db)
    adapter.define_singleton_method(:postgres){true}
    client=Store.new(adapter,{"role"=>"contabilidad","location"=>MARKER.fetch("ubicacion"),"operator"=>"Prueba"})
    client.stub(:imported_consignment_marker,MARKER) do
      client.stub(:archived_supplier_schema,"") do
        client.stub(:archived_supplier_publication,{"corte"=>MARKER.fetch("corte")}) do
          controls=lambda do
            lot=client.imported_consignments("lotes",{"lote"=>"1","incluir_entrega"=>"1"},0)
            selected=client.imported_consignments("lotes",{"entrega"=>"7001"},0)
            delivery=client.historical_supplier_order("7001",{"incluir_lotes"=>"1"})
            supplier=client.consignment_supplier_options({"proveedor"=>LARGE})
            balance=client.imported_consignments("proveedores",{"proveedor"=>LARGE,"incluir_nombre"=>"1"},0)
            gaps=client.consignment_unlinked_deliveries({"lote"=>"1"})
            [lot.dig("filas",0,"entrega_origen","albaran"),selected.dig("totales","lotes"),
              delivery.dig("documento","consignacion_apertura","lotes"),supplier.dig("filas",0,"nombre"),balance.dig("filas",0,"nombre"),
              gaps.fetch("disponible"),gaps.dig("totales","lotes")]
          end
          assert_equal ["7001",1,1,"Editorial del ensayo","Editorial del ensayo",true,0],controls.call
          assert_equal 52,client.consignment_delivery_lines("1").fetch("total_partidas")
          ['{"lsn_final":"9002"}','{}'].each do |mismatch|
            @db.rows("UPDATE public.pilot_hist_consignacion_publicacion SET controles=?",mismatch)
            assert_equal [nil,0,0,nil,nil,false,nil],controls.call
            assert_raises(Invalid){client.consignment_delivery_lines("1")}
          end
        end
      end
    end
  end

  def test_filter_candidate_terms_counts_each_lot_once_and_preserves_missing_publication
    filters={"saldo"=>"todos","condiciones"=>"multiples"}
    refute read("lotes",filters).fetch("condiciones_disponibles")
    assert_raises(Invalid){read("proveedores",filters)}
    assert_raises(Invalid){read("lotes",filters.merge("condiciones"=>"distinto"))}
    ArchivedSupplierReceiptFixture.seed(@db,location:MARKER.fetch("ubicacion"))
    refute read("lotes",filters).fetch("condiciones_disponibles")
    %w[pilot_hist_entregas_publicacion pilot_distributor_publication].each{|table|@db.rows("UPDATE "+table+" SET manifest=?",SNAP)}
    @db.rows("UPDATE pilot_opening SET snapshot=?",SNAP)
    @db.rows("UPDATE pilot_hist_entregas_proveedor SET proveedor=? WHERE albaran=7001",LARGE)
    @db.rows("UPDATE pilot_hist_entregas_partidas SET articulo='1234' WHERE albaran=7001")
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET albaran=7001 WHERE snapshot=? AND lote<=2",SNAP)
    equal=read("lotes",filters.merge("condiciones"=>"varias_iguales","entrega"=>"7001"))
    assert equal.fetch("condiciones_disponibles")
    assert_equal [2,54],equal.fetch("totales").values_at("lotes","pendientes")
    assert_equal [[1,52,1],[2,52,1]],equal.fetch("filas").map{|r|r.values_at("lote","partidas_candidatas","condiciones_distintas")}
    assert_empty read("lotes",filters.merge("condiciones"=>"varias_distintas")).fetch("filas")
    @db.rows("UPDATE pilot_hist_entregas_partidas SET precio_ext=NULL WHERE albaran=7001 AND linea=52")
    changed=read("lotes",filters.merge("condiciones"=>"varias_distintas","q"=>"Novela","direccion"=>"desc","ordenar"=>"lote"))
    assert_equal [[2,52,2],[1,52,2]],changed.fetch("filas").map{|r|r.values_at("lote","partidas_candidatas","condiciones_distintas")}
    assert_equal equal.fetch("totales"),changed.fetch("totales")
    assert_empty read("lotes",filters.merge("proveedor"=>"34")).fetch("filas")
    assert_empty read("lotes",filters.merge("condiciones"=>"varias_iguales")).fetch("filas")
  end

  def test_named_opening_balances_keep_quantities_and_sort_before_paging
    ArchivedSupplierReceiptFixture.seed(@db,location:MARKER.fetch("ubicacion"))
    %w[pilot_distributor_publication pilot_hist_entregas_publicacion].each{|table|@db.rows("UPDATE "+table+" SET manifest=?",SNAP)}
    @db.rows("UPDATE pilot_opening SET snapshot=?",SNAP)
    55.times do |n|
      lot=n+100;provider=n+1;delivery=n+8000
      @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
        SNAP,lot,provider,1234,"ARC","Otro título",delivery,nil,3,1,0,2)
      @db.rows("INSERT INTO pilot_hist_entregas_proveedor(location,albaran,proveedor,proveedor_nombre) VALUES(?,?,?,?)",
        MARKER["ubicacion"],delivery,provider.to_s,"Editorial Álamo %_!")
      @db.rows("INSERT INTO pilot_hist_entregas_partidas(location,albaran,linea,articulo,tipo_stock) VALUES(?,?,1,'1234','D')",
        MARKER["ubicacion"],delivery)
    end
    # A second receipt from the same named supplier must never multiply its lots.
    @db.rows("INSERT INTO pilot_hist_entregas_proveedor(location,albaran,proveedor,proveedor_nombre) VALUES(?,10001,'1','Editorial Álamo %_!')",MARKER["ubicacion"])
    named={"incluir_nombre"=>"1","ordenar"=>"nombre","direccion"=>"asc"}
    legacy=read("proveedores")
    full=read("proveedores",named)
    assert_equal legacy["totales"],full["totales"]
    refute legacy["filas"].first.key?("nombre")
    assert_raises(Invalid){read("proveedores",{"ordenar"=>"nombre"})}
    assert_raises(Invalid){read("proveedores",{"incluir_nombre"=>"true"})}
    params=named.merge("q"=>"Alamo %_!")
    first,last=read("proveedores",params),read("proveedores",params,50)
    assert_equal [50,true,5,false],[first["filas"].size,first["siguiente"],last["filas"].size,last["siguiente"]]
    assert_equal (1..55).map(&:to_s),(first["filas"]+last["filas"]).map{|r|r["proveedor"]}
    assert_equal [55,55,110],first["totales"].values_at("proveedores","lotes","pendientes")
    assert_equal ["Editorial Álamo %_!"],first["filas"].map{|r|r["nombre"]}.uniq
    assert_empty read("proveedores",{"q"=>"Alamo %_!"})["filas"]
    assert_equal ["1"],read("proveedores",params.merge("entrega"=>"8000"))["filas"].map{|r|r["proveedor"]}
    assert_equal ["1"],read("proveedores",named.merge("q"=>"8000"))["filas"].map{|r|r["proveedor"]}
    assert_nil read("proveedores",named.merge("proveedor"=>LARGE))["filas"].first.fetch("nombre")
    assert_equal [LARGE,nil],read("proveedores",named,55)["filas"].map{|r|r["proveedor"]}
  end

  def test_events_keep_nullable_source_and_numeric_order
    first=read("movimientos",{"lote"=>"1"});last=read("movimientos",{"lote"=>"1"},50,"gerencia")
    assert_equal({"filas"=>55,"entrada"=>54,"cargo"=>0,"devolucion"=>2},last["totales"])
    lot=read("lotes",{"lote"=>"1"})["filas"].first
    assert_equal lot.values_at("recibidas","cargadas","devueltas"),last["totales"].values_at("entrada","cargo","devolucion")
    assert_equal [true,false],[first["siguiente"],last["siguiente"]]
    assert_equal [nil,"2025-01-01T12:00:01"],first["filas"].first(2).map{|r|r["fecha"]}
    assert_equal LARGE,first["filas"].first["albaran"]
    assert_equal (1..55).to_a,(first["filas"]+last["filas"]).map{|r|r["linea"]}
    row=last["filas"].last
    assert_equal ["V",2,nil],row.values_at("tipo","unidades","albaran")
    assert_equal 55,read("movimientos",{"lote"=>"1","q"=>"%_!"})["totales"]["filas"]
    assert_empty read("movimientos",{"lote"=>"1","proveedor"=>"sin_proveedor"})["filas"]
    assert_raises(Invalid){read("movimientos",{})}
    [{"saldo"=>"todas"},{"lote"=>"-1"},{"lote"=>"2147483648"},{"proveedor"=>"9223372036854775808"},{"proveedor"=>"1e2"},{"q"=>"x"*121}].each{|filter|assert_raises(Invalid){read("lotes",filter)}}
  end
  def test_restored_publication_checks_relationships_and_accepts_unknown_cutoff
    @db.rows("CREATE TABLE public.pilot_opening(singleton boolean,snapshot text,center_code text)")
    @db.rows("CREATE TABLE public.pilot_hist_publicacion(singleton boolean,snapshot text,location text)")
    @db.rows("CREATE TABLE public.pilot_hist_consignacion_publicacion(singleton boolean,snapshot text,location text,controles text,publicado text)")
    @db.rows("INSERT INTO public.pilot_opening VALUES(TRUE,?,'10')",SNAP)
    @db.rows("INSERT INTO public.pilot_hist_publicacion VALUES(TRUE,?,'Sucursal de ensayo')",SNAP)
    @db.rows("INSERT INTO public.pilot_hist_consignacion_publicacion VALUES(TRUE,?,'Sucursal de ensayo',?,?)",SNAP,'{"corte":null}',MARKER.fetch("publicado"))
    # Emulate only the Postgres discovery function and its Time/boolean result decoding.
    # The snapshot/branch joins run as written. This database has no pilot basename.
    read_row=@db.method(:one)
    context=self
    adapter=lambda do |sql,*args|
      if args==["public.pilot_hist_lotes_evidencia_publicacion"]
        nil
      elsif sql.include?("to_regclass(")
        context.assert_match(/\ASELECT to_regclass\(/,sql.strip)
        {"presente"=>true}
      else
        row=read_row.call(sql,*args)
        if row && row.key?("vinculada")
          row["vinculada"]=row.fetch("vinculada")==1
          row["publicado"]=Time.iso8601(row.fetch("publicado"))
        end
        row
      end
    end
    restored=SimpleDelegator.new(@db)
    restored.define_singleton_method(:postgres){true}
    restored.define_singleton_method(:one,&adapter)
    client=Store.new(restored,{"role"=>"almacen","location"=>"Sucursal de ensayo","operator"=>"Prueba"})
    other=Store.new(restored,{"role"=>"gerencia","location"=>"Otra","operator"=>"Prueba"})
    result=client.imported_consignments("lotes",{"lote"=>"1"},0)
    assert_nil result.fetch("publicacion").fetch("corte")
    assert_equal 1,result.fetch("filas").size
    assert_nil other.imported_consignments("proveedores",{},0)["publicacion"]
    ["ayer","2026-02-30T11:18:41-06:00","2026-11-27T11:18:41"].each do |bad|
      @db.rows("UPDATE public.pilot_hist_consignacion_publicacion SET controles=?",JSON.generate("corte"=>bad))
      assert_raises(RuntimeError){client.imported_consignments("lotes",{},0)}
    end
    @db.rows("UPDATE public.pilot_hist_consignacion_publicacion SET controles=?",JSON.generate("corte"=>MARKER["corte"]))
    assert_equal MARKER["corte"],client.imported_consignments("lotes",{},0).dig("publicacion","corte")
    @db.rows("UPDATE public.pilot_opening SET snapshot='incompatible'")
    assert_raises(RuntimeError){client.imported_consignments("lotes",{},0)}
  end
  def reconcile(filters={},offset=0,csv:nil)
    client=store("contabilidad")
    client.stub(:imported_consignment_marker,MARKER){client.consignment_reconciliation(filters,offset,csv:csv)}
  end

  def supplier_options(filters={},offset=0)
    client=store
    client.stub(:imported_consignment_marker,MARKER){client.consignment_supplier_options(filters,offset)}
  end

  def test_supplier_names_and_selected_contribution_preserve_article_wide_review
    @db.rows("CREATE TABLE public.pilot_catalog_basis(book text PRIMARY KEY,disponible integer NOT NULL)")
    @db.rows("INSERT INTO public.pilot_catalog_basis VALUES('1234',140)")
    # The 52 pending lots of this book total 154 units. The second supplier
    # accounts for only two units. Checking its share against 140 would hide the shortfall.
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET proveedor=42 WHERE snapshot=? AND lote=2",SNAP)
    ArchivedSupplierReceiptFixture.seed(@db,location:MARKER.fetch("ubicacion"))
    @db.rows("UPDATE pilot_hist_entregas_proveedor SET proveedor='42',proveedor_nombre='Éditorial %_!' WHERE albaran IN (7001,7002)")
    assert_nil supplier_options({"proveedor"=>"42"}).dig("filas",0,"nombre")
    %w[pilot_distributor_publication pilot_hist_entregas_publicacion].each{|t|@db.rows("UPDATE "+t+" SET manifest=?",SNAP)}
    @db.rows("UPDATE pilot_opening SET snapshot=?",SNAP)
    assert_equal ["42","Éditorial %_!",1,2,1],supplier_options({"q"=>"editorial %_!"}).dig("filas",0).values_at("proveedor","nombre","lotes","pendientes","articulos")
    assert_equal ["42"],supplier_options({"q"=>"%_!"})["filas"].map{|r|r["proveedor"]}
    assert_equal [nil],supplier_options({"q"=>"sin proveedor"})["filas"].map{|r|r["proveedor"]}
    assert_equal [LARGE,nil],supplier_options({"proveedor"=>LARGE}).dig("filas",0).values_at("proveedor","nombre")
    params={"articulo"=>"1234","proveedor"=>"42","q"=>"novela","estado"=>"parcial","revision"=>"pendiente",
      "ordenar"=>"pendientes_proveedor","direccion"=>"desc","incluir_revision"=>"1"}
    result=reconcile(params)
    assert_equal({"proveedor"=>"42","nombre"=>"Éditorial %_!"},result["proveedor_seleccionado"])
    assert_equal [52,154,140,14,1,2],result.fetch("filas").first.values_at("lotes","pendientes","disponible","sin_cobertura","lotes_proveedor","pendientes_proveedor")
    assert_equal [52,154,140,14,1,2],result.fetch("totales").values_at("lotes","pendientes","disponible_conocido","sin_cobertura_conocida","lotes_proveedor","pendientes_proveedor")
    partial=result.fetch("por_estado").find{|r|r.fetch("estado")=="parcial"}
    assert_equal [1,52,154,1,2],partial.values_at("articulos","lotes","pendientes","lotes_proveedor","pendientes_proveedor")
    assert_empty reconcile(params.merge("estado"=>"suficiente")).fetch("filas")
    assert_equal 2,reconcile(params.merge("estado"=>"suficiente")).fetch("por_estado").find{|r|r.fetch("estado")=="parcial"}["pendientes_proveedor"]
    assert_equal [51,152],reconcile(params.merge("proveedor"=>LARGE)).dig("filas",0).values_at("lotes_proveedor","pendientes_proveedor")
    csv=CSV.parse(CSV.generate{|out|reconcile(params,0,csv:out)},headers:true)
    assert_equal ImportedConsignments::RECONCILIATION_FIELDS+ImportedConsignments::REVIEW_FIELDS+ImportedConsignments::SUPPLIER_CSV_FIELDS,csv.headers
    assert_equal ["42","Éditorial %_!","1","2","154","14"],csv.first.values_at("proveedor","proveedor_nombre","lotes_proveedor","pendientes_proveedor","pendientes","sin_cobertura")
    all=CSV.parse(CSV.generate{|out|reconcile({},0,csv:out)},headers:true)
    assert_equal ImportedConsignments::RECONCILIATION_FIELDS,all.headers
    assert_equal [1,5],reconcile({"proveedor"=>"sin_proveedor"}).fetch("totales").values_at("lotes_proveedor","pendientes_proveedor")
    @db.rows("UPDATE pilot_hist_entregas_proveedor SET proveedor_nombre='Otro nombre' WHERE albaran=7002")
    assert_nil reconcile(params).fetch("proveedor_seleccionado").fetch("nombre")
    assert_empty supplier_options({"q"=>"editorial"})["filas"]
    [nil,"","-1","1e2","9223372036854775808"].each do |bad|
      assert_raises(Invalid){supplier_options({"proveedor"=>bad})}
      assert_raises(Invalid){reconcile({"proveedor"=>bad})}
    end
    %w[caja compras_agente].each{|role|assert_raises(Forbidden){store(role).consignment_supplier_options({})}}
    assert_nil store("contabilidad","Otra").consignment_supplier_options({}).fetch("publicacion")
  end

  def test_supplier_options_and_article_pagination_are_complete_with_ties
    @db.rows("CREATE TABLE public.pilot_catalog_basis(book text PRIMARY KEY,disponible integer NOT NULL)")
    55.times do |n|
      [[9,2],[100+n,3]].each_with_index do |(supplier,units),j|
        @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",SNAP,100+n*2+j,
          supplier,300+n,"A"+n.to_s,"Compartido",nil,nil,units,0,0,units)
      end
    end
    @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES(?,900,999,300,'A','Compartido',NULL,NULL,3,0,3,0)",SNAP)
    first=supplier_options
    assert_equal 20,first["siguiente"]
    providers=(first["filas"]+supplier_options({},20)["filas"]+supplier_options({},40)["filas"]).map{|r|r.fetch("proveedor")}
    assert_equal 58,providers.size
    assert_equal providers.uniq,providers
    assert_equal [9,*(100..154),LARGE.to_i].map(&:to_s)+[nil],providers
    assert_empty supplier_options({"proveedor"=>"999"})["filas"]
    assert_empty supplier_options({"proveedor"=>"99"})["filas"]
    params={"proveedor"=>"9","q"=>"Compartido","ordenar"=>"lotes_proveedor","direccion"=>"asc"}
    pages=[reconcile(params),reconcile(params,50)]
    assert_equal [true,false],pages.map{|page|page["siguiente"]}
    assert_equal pages[0]["totales"],pages[1]["totales"]
    assert_equal [55,110,275,55,110],pages.first["totales"].values_at("articulos","lotes","pendientes","lotes_proveedor","pendientes_proveedor")
    assert_equal (300..354).map(&:to_s),pages.flat_map{|page|page["filas"].map{|r|r["articulo"]}}
    csv=CSV.parse(CSV.generate{|out|reconcile(params,0,csv:out)},headers:true)
    assert_equal (300..354).map(&:to_s),csv.map{|r|r["articulo"]}
    assert_equal ["2"],csv.map{|r|r["pendientes_proveedor"]}.uniq
  end

  def test_compare_each_article_once_at_immutable_opening
    @db.rows("CREATE TABLE public.pilot_catalog_basis(book text PRIMARY KEY,disponible integer NOT NULL)")
    @db.rows("INSERT INTO public.pilot_catalog_basis VALUES('1234',100),('888',999),('100',-3),('101',0),('102',4),('555',8888)")
    @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES(?,100,42,100,'-NEG','Negativo',1,NULL,3,1,0,2)",SNAP)
    @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES(?,101,43,101,'0000','Cero',1,NULL,3,1,0,2)",SNAP)
    @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES(?,102,43,102,'=Cod','Suficiente',1,NULL,4,0,0,4)",SNAP)
    @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES(?,103,43,102,'=Cod','Suficiente',1,NULL,0,1,0,-1)",SNAP)
    # Same title, closed lot and a different snapshot must never add to this opening.
    @db.rows("UPDATE public.pilot_hist_consignacion_lotes SET proveedor=99 WHERE snapshot=? AND lote=2",SNAP)
    @db.rows("INSERT INTO books(id,code,title,author) VALUES('1234','P','Prueba','')")
    @db.rows("INSERT INTO stock VALUES('1234','Sucursal de ensayo',99999)")
    data=reconcile
    assert_equal 5,data["totales"]["articulos"]
    assert_equal [56,167,4,101,58,5],data["totales"].values_at("lotes","pendientes","articulos_con_existencia","disponible_conocido","sin_cobertura_conocida","pendientes_sin_ficha")
    by_state=data["filas"].map { |r| [r["estado"],r] }.to_h
    assert_equal [52,154,100,-54,54],by_state["parcial"].values_at("lotes","pendientes","disponible","diferencia","sin_cobertura")
    assert_equal [2,-3,-5,2],by_state["negativo"].values_at("pendientes","disponible","diferencia","sin_cobertura")
    assert_equal [4,0,0],by_state["suficiente"].values_at("disponible","diferencia","sin_cobertura")
    assert_equal [5,nil,nil,nil],by_state["sin_ficha"].values_at("pendientes","disponible","diferencia","sin_cobertura")
    assert_equal [0,-2,2],by_state["cero"].values_at("disponible","diferencia","sin_cobertura")
    assert_equal [1,1,1,1,1],data["por_estado"].map { |r| r["articulos"] }
    partial=reconcile({"estado"=>"parcial","q"=>"%_!"})
    assert_equal ["1234"],partial["filas"].map { |r| r["articulo"] }
    assert_equal 154,partial["totales"]["pendientes"]
    assert_equal 52,read("lotes",{"articulo"=>"1234"}).fetch("totales").fetch("lotes")
    assert_equal 0,reconcile({"estado"=>"suficiente","q"=>"%_!"})["totales"]["articulos"]
    assert_equal 52,reconcile({"estado"=>"por_revisar","q"=>"%_!"})["filas"].first["lotes"]
    assert_equal 4,reconcile({"estado"=>"por_revisar"})["totales"]["articulos"]
    assert_equal ["100","101","102","1234","889"],reconcile({"ordenar"=>"disponible","direccion"=>"asc"})["filas"].map { |r|r["articulo"] }
    assert_equal 0,reconcile({"q"=>"Otro corte"})["totales"]["articulos"]
    csv=CSV.generate { |out| reconcile({"ordenar"=>"articulo","direccion"=>"asc"},0,csv:out) }
    parsed=CSV.parse(csv,headers:true)
    assert_equal ["100","101","102","889","1234"],parsed.map { |r|r["articulo"] }
    assert_equal ["'-NEG","-3","-5"],parsed.first.values_at("codigo","disponible","diferencia")
    assert_equal "'=Cod",parsed[2]["codigo"]
    assert_nil parsed[3]["disponible"]
  end

  def test_compare_pagination_role_and_filtered_complete_csv
    @db.rows("CREATE TABLE public.pilot_catalog_basis(book text PRIMARY KEY,disponible integer NOT NULL)")
    505.times do |n|
      @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES(?, ?,1,?,'001','Ejemplar',NULL,NULL,4,0,0,4)",SNAP,n+200,n+10000)
    end
    params={"q"=>"Ejemplar","estado"=>"sin_ficha","ordenar"=>"articulo","direccion"=>"desc"}
    first,last=reconcile(params),reconcile(params,500)
    assert_equal 505,first["totales"]["articulos"]
    assert_equal [50,true,5,false],[first["filas"].size,first["siguiente"],last["filas"].size,last["siguiente"]]
    assert_equal ["10504","10000"],[first["filas"].first["articulo"],last["filas"].last["articulo"]]
    csv=CSV.parse(CSV.generate { |out| reconcile(params,0,csv:out) },headers:true)
    assert_equal (10000..10504).to_a.reverse.map(&:to_s),csv.map { |r|r["articulo"] }
    %w[caja compras_agente].each { |role| assert_raises(Forbidden){store(role).consignment_reconciliation({},0)} }
    %w[almacen gerencia contabilidad].each do |role|
      unpublished=store(role,"Otra").consignment_reconciliation({},0)
      assert_nil unpublished["publicacion"];assert_empty unpublished["filas"]
      assert_equal [0],unpublished["totales"].values.uniq
    end
    [{"estado"=>"extra"},{"direccion"=>"otro"},{"ordenar"=>"existencia_actual"},{"q"=>"x"*121}].each { |bad| assert_raises(Invalid){reconcile(bad)} }
    assert_raises(Invalid){reconcile({},50,csv:[])}
    assert_raises(Invalid){reconcile({},-1)}
  end

  REVIEW_ACTION="consignaciones/importadas/revision"
  def review_setup
    @db.rows("CREATE TABLE public.pilot_catalog_basis(book text PRIMARY KEY,disponible integer NOT NULL)")
    @db.rows("INSERT INTO public.pilot_catalog_basis VALUES('1234',4),('889',99)")
    @db.rows("INSERT INTO public.pilot_hist_consignacion_lotes VALUES(?,820,9,92,'D','Otra diferencia',20,NULL,3,1,0,2)",SNAP)
    {"articulo"=>"1234","corte_id"=>SNAP}
  end

  def with_review_actor(role="almacen",branch=MARKER.fetch("ubicacion"),operator:"Alma")
    client=Store.new(@db,{"role"=>role,"operator"=>operator,"location"=>branch})
    marker=branch==MARKER.fetch("ubicacion") ? MARKER : nil
    client.stub(:imported_consignment_marker,marker) { yield client }
  end

  def test_review_appends_evidence_retries_and_keeps_immutable_opening
    keys=review_setup
    body=keys.merge("estado_revision"=>"en_revision","revision"=>0,"referencia"=>"  Hoja 004  ","nota"=>"Fila 8, estante B","unidades_contadas"=>0)
    before=%w[public.pilot_hist_consignacion_lotes public.pilot_hist_consignacion_eventos public.pilot_catalog_basis stock movements consignment_lots].map { |t| @db.rows("SELECT * FROM "+t) }
    first=nil
    with_review_actor do |actor|
      detail=actor.consignment_review(keys)
      assert_equal [0,"pendiente",[],nil,150],detail.values_at("revision","estado_revision","historial","siguiente","sin_cobertura")
      first=actor.write(REVIEW_ACTION,"revision-apertura-001",body)
      assert_equal ["1234",SNAP,1,"en_revision"],first.values_at("articulo","corte_id","revision","estado_revision")
      assert_equal ["Hoja 004","Fila 8, estante B",0,"Alma"],first.fetch("historial").first.values_at("referencia","nota","unidades_contadas","operador")
      assert Time.iso8601(first.dig("historial",0,"fecha")).utc?
      assert_equal first,actor.write(REVIEW_ACTION,"revision-apertura-001",body)
      err=assert_raises(Invalid){actor.write(REVIEW_ACTION,"revision-apertura-otra",body)}
      assert_match(/actualizó/,err.message)
      assert_nil @db.one("SELECT response FROM requests WHERE request_key='revision-apertura-otra'")
    end
    with_review_actor("contabilidad",operator:"Leo") do |actor|
      final=actor.write(REVIEW_ACTION,"revision-apertura-otra",body.merge("revision"=>1,"estado_revision"=>"cotejado","nota"=>"Cotejo documental","unidades_contadas"=>nil))
      assert_equal [2,1],final.fetch("historial").map { |r| r.fetch("revision") }
      assert_equal [nil,"Leo"],final.fetch("historial").first.values_at("unidades_contadas","operador")
    end
    with_review_actor do |actor|
      assert_equal first,actor.write(REVIEW_ACTION,"revision-apertura-001",body)
      assert_equal [2,"cotejado"],actor.consignment_review(keys).values_at("revision","estado_revision")
    end
    assert_equal 2,@db.one("SELECT COUNT(*) n FROM audit_events WHERE action=?",REVIEW_ACTION)["n"]
    assert_equal before,%w[public.pilot_hist_consignacion_lotes public.pilot_hist_consignacion_eventos public.pilot_catalog_basis stock movements consignment_lots].map { |t| @db.rows("SELECT * FROM "+t) }
    list=reconcile({"revision"=>"cotejado"})
    assert_equal [SNAP],list.fetch("filas").map { |r| r["corte_id"] }
    assert_equal SNAP,list.dig("publicacion","corte_id")
    assert_equal [1,154],list["totales"].values_at("articulos","pendientes")
    assert_equal ["92"],reconcile({"revision"=>"pendiente"})["filas"].map { |r|r["articulo"] }
    assert_nil reconcile({"articulo"=>"889"}).dig("filas",0,"estado_revision")
    assert_equal [],reconcile({"articulo"=>"1234","q"=>"sin coincidencias"})["filas"]
    assert_equal ["1234"],reconcile({"articulo"=>"1234","q"=>"Novela"})["filas"].map { |r|r["articulo"] }
    old=CSV.parse(CSV.generate { |out| reconcile({"revision"=>"cotejado"},0,csv:out) },headers:true)
    new_csv=CSV.parse(CSV.generate { |out| reconcile({"revision"=>"cotejado","incluir_revision"=>"1"},0,csv:out) },headers:true)
    assert_equal ImportedConsignments::RECONCILIATION_FIELDS,old.headers
    assert_equal old.headers+%w[corte_id revision estado_revision],new_csv.headers
    assert_equal [SNAP,"2","cotejado"],new_csv.first.values_at("corte_id","revision","estado_revision")
    assert_raises(Invalid){reconcile({"revision"=>"text"})}
    assert_raises(Invalid){reconcile({"incluir_revision"=>"true"})}
  end

  def test_review_validation_scope_and_bounded_history
    keys=review_setup
    body=keys.merge("estado_revision"=>"cotejado","revision"=>0,"referencia"=>"R","nota"=>"N")
    with_review_actor do |actor|
      [body.merge("articulo"=>"01234"),body.merge("articulo"=>"889"),body.merge("articulo"=>"99999"),
       body.merge("corte_id"=>"no coincide"),body.merge("revision"=>"0"),body.merge("revision"=>-1),body.merge("operador"=>"Externo"),
       body.merge("estado_revision"=>"pendiente"),body.merge("referencia"=>"x"*121),body.merge("nota"=>" "),
       body.merge("nota"=>"x"*1001),body.merge("nota"=>"N\0"),body.merge("unidades_contadas"=>-1),body.merge("unidades_contadas"=>"1")].each do |bad|
        assert_raises(Invalid){actor.write(REVIEW_ACTION,SecureRandom.uuid,bad)}
      end
      assert_raises(Invalid){actor.consignment_review(keys.merge("antes_de"=>"9e3"))}
      assert_raises(Invalid){actor.consignment_review(keys.merge("corte_id"=>"otra"))}
      assert_equal [],actor.consignment_review(keys)["historial"]
    end
    %w[caja compras_agente].each do |role|
      with_review_actor(role) do |actor|
        assert_raises(Forbidden){actor.consignment_review(keys)}
        assert_raises(Forbidden){actor.write(REVIEW_ACTION,SecureRandom.uuid,body)}
      end
    end
    with_review_actor("gerencia","Otra") do |actor|
      assert_raises(Invalid){actor.consignment_review(keys)}
      assert_raises(Invalid){actor.write(REVIEW_ACTION,SecureRandom.uuid,body)}
    end
    with_review_actor("gerencia") do |actor|
      53.times do |i|
        actor.write(REVIEW_ACTION,SecureRandom.uuid,body.merge("revision"=>i,"estado_revision"=>(i.even? ? "cotejado" : "en_revision")))
      end
      first=actor.consignment_review(keys)
      assert_equal (4..53).to_a.reverse,first["historial"].map { |r|r["revision"] }
      assert_equal 4,first["siguiente"]
      actor.write(REVIEW_ACTION,SecureRandom.uuid,body.merge("revision"=>53,"estado_revision"=>"en_revision"))
      next_page=actor.consignment_review(keys.merge("antes_de"=>"4"))
      assert_equal [3,2,1],next_page["historial"].map { |r|r["revision"] }
      assert_equal [54,"en_revision",nil],next_page.values_at("revision","estado_revision","siguiente")
    end
  end

  def test_no_publication_and_authorization
    %w[gerencia almacen contabilidad].each do |role|
      %w[proveedores lotes movimientos].each do |mode|
        data=store(role,"Otra").imported_consignments(mode,{"lote"=>"2"},50)
        assert_nil data["publicacion"];assert_equal 0,data["totales"]["filas"]
        assert_equal [[],50,false],data.values_at("filas","offset","siguiente")
      end
    end
    %w[caja compras_agente].each do |role|
      %w[proveedores lotes movimientos].each{|mode|assert_raises(Forbidden){store(role).imported_consignments(mode,{},0)}}
    end
  end
end
