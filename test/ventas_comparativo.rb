require "minitest/autorun"
require "tmpdir"
require_relative "../store"
require_relative "../sales_comparisons"

class SalesComparisonTest < Minitest::Test
  POSTGRES=!!ARGV.delete("--postgres")
  def setup
    @tmp=Dir.mktmpdir("anaquel-yoy-",File.realpath(Dir.exist?("/private/tmp") ? "/private/tmp" : Dir.tmpdir))
    target=File.join(@tmp,"ensayo.sqlite")
    if POSTGRES
      require_relative "../bin/ensayo_postgres"
      @pg=PostgresRehearsal.new(@tmp)
      cluster=File.join(@tmp,"cluster")
      @pg.pg("initdb","-D",cluster,"--auth-local=trust","--auth-host=reject","--locale=C","--encoding=UTF8")
      File.open(File.join(cluster,"postgresql.conf"),"a"){|f|f.puts("listen_addresses=''","unix_socket_directories='#{File.join(@tmp,"socket")}'","unix_socket_permissions=0700","port=55439")}
      @pg.pg("pg_ctl","-D",cluster,"-l",File.join(@tmp,"pg.log"),"-w","start");@started=true
      @pg.pg("createdb","comparativo_ensayo");target=@pg.uri_for("comparativo_ensayo")
    end
    @db=Database.new(target);@db.setup
    @mgr=actor("gerencia")
    @db.rows("INSERT INTO books VALUES('A',NULL,'0001','Alfa','Autora',1000,NULL),('B',NULL,'0002','Beta','Otro',2000,NULL)")
    @db.rows("INSERT INTO book_publishers VALUES('A','1','Editorial'),('A','2','Editorial'),('A','3','Coeditor')")
  end
  def teardown
    @db&.close
    @pg.pg("pg_ctl","-D",File.join(@tmp,"cluster"),"-m","fast","-w","stop") if @started
    FileUtils.remove_entry(@tmp)
  end
  def actor(role,location="A")
    store=Store.new(@db,{"location"=>location,"operator"=>"Ensayo","role"=>role}).extend(SalesComparisons)
    store.define_singleton_method(:now){"2026-11-27T19:00:00.000000Z"}
    store
  end
  def shift(id,opened,loc="A")
    @db.rows("INSERT INTO shifts VALUES(?,?,?, ?,0,NULL,NULL)",id,id,loc,opened)
  end
  def sale(id,at,items,ef,card,shift_id="sh")
    @db.rows("INSERT INTO sales VALUES(?,?,?,?)",id,shift_id,at,ef+card)
    items.each do |book,quantity,price|
      @db.rows("INSERT INTO sale_lines VALUES(?,?,?,?,?,NULL,?)",id,book,book,book,price,quantity)
    end
    @db.rows("INSERT INTO payments VALUES(?,'efectivo',?)",id,ef) if ef>0
    if card>0
      @db.rows("INSERT INTO payments VALUES(?,'tarjeta',?)",id,card)
      @db.rows("INSERT INTO sale_card_types(sale,tarjeta_tipo) VALUES(?,'debito')",id)
    end
  end
  def query(extra={})
    {"fuente"=>"actual","desde"=>"2025-11-01","hasta"=>"2025-11-30","comparar"=>"anual","vista"=>"caja"}.merge(extra)
  end
  def data
    shift("sh","2024-01-01T06:00:00.000000Z")
    shift("other","2023-01-01T06:00:00.000000Z","B")
    sale("past","2024-11-11T20:00:00.000000Z",[["B",1,2000]],2000,0)
    sale("one","2025-11-13T05:59:59.000000Z",[["A",2,1000]],500,1500)
    sale("two","2025-12-01T05:59:59.000000Z",[["A",1,1000]],0,1000)
    sale("exclude","2025-12-01T06:00:00.000000Z",[["A",1,1000]],1000,0)
    sale("other-branch","2025-11-15T20:00:00.000000Z",[["B",1,2000]],2000,0,"other")
    @db.rows("INSERT INTO refunds VALUES('refund','sh','one','A',1,1000,'2025-11-26T18:00:00.000000Z','Ensayo')")
    @db.rows("INSERT INTO refund_payments VALUES('refund','tarjeta',1000)")
  end
  def test_native_annual_headers_payments_and_union_ranking
    data
    result=@mgr.sales_comparison(query("dimension"=>"titulo","limit"=>"1"))
    current=result.fetch("actual");base=result.fetch("base")
    assert_equal ["completa","MXN"],current.values_at("cobertura","unidad_monetaria")
    assert_equal ["20.0000","30.0000","-10.0000",3,nil],current["totales"].values_at("importe","positivos","negativos","documentos","unidades")
    assert_equal ["20.0000",1],base["totales"].values_at("importe","documentos")
    assert_equal [["Efectivo","5.0000"],["Tarjeta de débito","15.0000"]],current.fetch("pagos").map{|r|r.values_at("forma","importe")}
    assert_equal [2,"30.0000","15.0000"],current.fetch("totales").values_at("tickets_positivos","importe_tickets_positivos","ticket_medio")
    assert_equal true,result["importe_comparable"]
    only=@mgr.sales_comparison(query("comparar"=>"ninguno","dimension"=>"titulo"))
    assert_nil only["base"]
    assert_nil only["grupos"].first["base"]
    assert_nil only["diario"].first["dia_base"]
    assert_equal "15.0000",only.dig("actual","totales","ticket_medio")
    assert_equal "20.0000",result.fetch("diario").find{|r|r["dia"]=="2025-11-12"}.dig("actual","importe")
    assert_equal ["-10.0000","2024-11-26"],[result["diario"][25].dig("actual","importe"),result["diario"][25]["dia_base"]]
    assert_equal "0.0000",result["diario"][0].dig("base","importe")
    assert_equal [2,1],[result["grupos_total"],result["siguiente"]]
    assert_equal ["A",2,0], [result["grupos"][0]["valor"],result["grupos"][0].dig("actual","unidades"),result["grupos"][0].dig("base","unidades")]
    last=@mgr.sales_comparison(query("vista"=>"articulos","dimension"=>"titulo","offset"=>"1","limit"=>"1"))
    assert_equal ["B","0.0000","20.0000",nil],[last["grupos"][0]["valor"],last["grupos"][0].dig("actual","importe"),last["grupos"][0].dig("base","importe"),last["siguiente"]]
    assert_nil last.dig("actual","pagos")
    assert_equal [1,3,2],last.dig("actual","totales").values_at("articulos","documentos","unidades")
    filters=@mgr.sales_comparison(query("vista"=>"articulos","editorial"=>"Editorial","dimension"=>"editorial"))
    assert_equal ["20.0000",0], [filters.dig("actual","totales","importe"),filters.dig("base","totales","documentos")]
    assert_equal ["Editorial"],filters.fetch("grupos").map{|r|r["etiqueta"]}
    assert_equal false,filters["aditivo"]
    inferred=query("articulo"=>"B");inferred.delete("vista")
    assert_equal ["articulos","0.0000"],@mgr.sales_comparison(inferred).then{|r|[r["vista"],r.dig("actual","totales","importe")]}
    assert_equal [1,"0.0000"],[filters["grupos_total"],filters["grupos"][0].dig("base","importe")]
    before=@mgr.sales_comparison(query("comparar"=>"anterior"))
    assert_equal ["2025-10-02","2025-10-31","0.0000"],[before.dig("base","desde"),before.dig("base","hasta"),before.dig("base","totales","importe")]
    assert_equal "20.0000",actor("contabilidad","B").sales_comparison(query).dig("actual","totales","importe")
  end

  def test_coverage_leap_years_and_permissions
    shift("sh","2024-01-02T18:00:00.000000Z")
    other=actor("gerencia","B").sales_comparison(query)
    assert_equal ["sin_datos",nil,nil],other["actual"].values_at("cobertura","totales","pagos")
    assert_nil other["diario"][0]["actual"]
    partial=@mgr.sales_comparison(query("desde"=>"2024-01-01","hasta"=>"2024-01-03"))
    assert_equal ["parcial",["2024-01-02"],"2024-01-02"],partial["actual"].values_at("cobertura","dias_parciales","desde_cubierto")
    assert_nil partial["diario"][0]["actual"]
    assert_equal false,partial["importe_comparable"]
    current=@mgr.sales_comparison(query("desde"=>"2026-11-26","hasta"=>"2026-11-29"))
    assert_equal ["parcial",["2026-11-27"],"2026-11-27"],current["actual"].values_at("cobertura","dias_parciales","hasta_cubierto")
    leap=@mgr.sales_comparison(query("desde"=>"2025-02-01","hasta"=>"2025-02-28"))
    assert_equal "2024-02-29",leap.dig("base","hasta")
    assert_equal ["2024-02-29"],leap.fetch("dias_base_sin_par").map{|r|r.fetch("dia_base")}
    reverse=@mgr.sales_comparison(query("desde"=>"2024-02-28","hasta"=>"2024-03-01"))
    assert_equal ["2023-02-28",nil,"2023-03-01"],reverse.fetch("diario").map{|r|r["dia_base"]}
    %w[caja almacen compras_agente].each{|role|assert_raises(Forbidden){actor(role).sales_comparison(query)}}
    assert_raises(Forbidden){@mgr.sales_comparison(query("fuente"=>"historico"))}
    [{"desde"=>"2024-02-30"},{"hasta"=>"2000-01-01"},{"comparar"=>"semana"},{"editorial"=>"Editorial"},{"dimension"=>"clave"},{"limit"=>51},{"metrica"=>"coste"}].each do |invalid|
      assert_raises(Invalid){@mgr.sales_comparison(query(invalid))}
    end
  end

  def test_archive_commercial_documents_and_disjoint_cross_source_baseline
    @db.rows("CREATE TABLE pilot_opening(singleton boolean,snapshot text,center_code text)")
    @db.rows("INSERT INTO pilot_opening VALUES(true,'s','10')")
    @db.rows("CREATE TABLE pilot_hist_publicacion(singleton boolean,snapshot text,location text,inicio text,fin text,controles jsonb)")
    @db.rows(%q{INSERT INTO pilot_hist_publicacion VALUES(true,'s','A','2024-01-01','2026-11-27','{"detalle_conciliado":true}')})
    @db.rows("CREATE TABLE pilot_hist_ventas(dia text,documentos text,positivos text,negativos text,neto text)")
    @db.rows("INSERT INTO pilot_hist_ventas VALUES('2025-11-27','3','47.2345','-7.0000','40.2345')")
    @db.rows("CREATE TABLE pilot_hist_documentos(albaran text,comercial text,dia text,tipo text,importe text)")
    @db.rows("INSERT INTO pilot_hist_documentos VALUES('sale','1','2025-11-27','CN · CONTADO','37.2345'),('refund','1','2025-11-27','CN · CONTADO','-7.0000'),('invoice','1','2025-11-27','FN · FACTURA','10'),('summary','0','2025-11-27','CN · CONTADO','500')")
    @db.rows("CREATE TABLE pilot_hist_cobros(albaran text,forma text,importe text)")
    @db.rows("INSERT INTO pilot_hist_cobros VALUES('sale','EF · EFECTIVO','47.2345'),('refund','EF · EFECTIVO','-7.0000'),('summary','Otro','500'),(NULL,'Otro','500')")
    @db.rows("CREATE TABLE pilot_hist_partidas_publicacion(singleton boolean,snapshot text,location text)")
    @db.rows("INSERT INTO pilot_hist_partidas_publicacion VALUES(true,'s','A')")
    @db.rows("CREATE TABLE pilot_hist_partidas_articulos(dia text,documento text,articulo text,titulo text,unidades integer,importe_10000 bigint,linea bigint)")
    @db.rows("INSERT INTO pilot_hist_partidas_articulos VALUES('2025-11-27','doc1','A','Alfa',2,401234,1),('2025-11-27','doc2','A','Alfa',-1,-70000,1)")
    shift("sh","2026-11-27T17:18:00.000000Z")
    sale("new","2026-11-27T18:00:00.000000Z",[["B",1,2000]],2000,0)
    pair=query("desde"=>"2026-11-27","hasta"=>"2026-11-27","dimension"=>"titulo")
    archive=@mgr.sales_comparison(pair)
    assert_equal ["parcial","actual","20.0000"],[archive.dig("actual","cobertura"),archive.dig("actual","fuente"),archive.dig("actual","totales","importe")]
    assert_equal ["completa","historico","40.2345"],[archive.dig("base","cobertura"),archive.dig("base","fuente"),archive.dig("base","totales","importe")]
    assert_equal [["EF · EFECTIVO","40.2345"]],archive.dig("base","pagos").map{|r|r.values_at("forma","importe")}
    assert_equal false,archive.fetch("importe_comparable")
    assert_equal [1,"37.2345","37.2345"],archive.fetch("base").fetch("totales").values_at("tickets_positivos","importe_tickets_positivos","ticket_medio")
    assert_equal ["B","A"],archive["grupos"].map{|r|r["valor"]}
    articles=@mgr.sales_comparison(pair.merge("vista"=>"articulos","articulo"=>"A"))
    assert_equal ["0.0000","33.1234",1,2],[articles.dig("actual","totales","importe"),*articles.dig("base","totales").values_at("importe","unidades","documentos")]
    @db.rows("UPDATE pilot_hist_partidas_publicacion SET snapshot='other'")
    missing=@mgr.sales_comparison(pair)
    assert_equal [false,nil,"40.2345"],[missing.dig("base","grupos_disponibles"),missing.dig("grupos",0,"base"),missing.dig("base","totales","importe")]
    no_lines=@mgr.sales_comparison(pair.merge("vista"=>"articulos"))
    assert_equal ["sin_datos","partidas_sin_publicar",nil],no_lines.fetch("base").values_at("cobertura","motivo_cobertura","totales")
    @db.rows("UPDATE pilot_opening SET snapshot='unknown'")
    assert_raises(Forbidden){@mgr.sales_comparison(pair.merge("fuente"=>"historico"))}
    assert_equal "sin_datos",@mgr.sales_comparison(pair).dig("base","cobertura")
  end if POSTGRES
end
