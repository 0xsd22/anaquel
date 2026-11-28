require "minitest/autorun"
require "tmpdir"
require_relative "../app"
require_relative "fixtures/warehouse_timeline"

class HistoricalWarehouseArticleTest < Minitest::Test
  Request=Struct.new(:request_method,:path,:query,:headers){def [](key);headers[key];end}
  Response=Struct.new(:status,:body,:headers){def []=(key,value);headers[key]=value;end}
  def setup
    @dir=Dir.mktmpdir("historial-almacen-")
    @path=File.join(@dir,"datos.db")
    @db=Database.new(@path)
    @db.setup
    @db.rows("INSERT INTO books(id,code,title,author) VALUES('01','001','Cuaderno','')")
    @db.rows("INSERT INTO stock VALUES('01','Tienda',7)")
    actors=%w[gerencia contabilidad almacen caja compras_agente otra anon].reject{|r|r=="anon"}.to_h do |r|
      [Digest::SHA256.hexdigest(r),{"role"=>r=="otra" ? "almacen" : r,"location"=>r=="otra" ? "Otra" : "Tienda","operator"=>"prueba"}]
    end
    @app=App.new(@path,actors)
  end
  def teardown
    @db.close
    FileUtils.remove_entry(@dir)
  end
  def get(params={},role:"almacen",status:200)
    req=Request.new("GET","/api/v1/inventario/historial-articulo",{"id"=>"01"}.merge(params),{"authorization"=>"Bearer "+role})
    response=Response.new(200,nil,{})
    @app.call(req,response)
    assert_equal status,response.status
    JSON.parse(response.body)
  end
  def publish
    WarehouseTimelineFixture.publish(@db,location:"Tienda",article:"01")
  end
  def test_supplier_document_link_requires_matching_source_and_complete_receipt_lines
    publish
    @db.rows("CREATE TABLE pilot_distributor_publication AS SELECT location,manifest,archive_snapshot,restore_identity FROM pilot_biblio_publicacion")
    @db.rows("CREATE TABLE pilot_hist_entregas_publicacion AS SELECT * FROM pilot_hist_movimientos_publicacion")
    @db.rows("CREATE TABLE pilot_hist_entregas_proveedor(location text,albaran bigint)")
    @db.rows("CREATE TABLE pilot_hist_entregas_partidas(location text,albaran bigint,articulo text,recibidas integer)")
    @db.rows("INSERT INTO pilot_hist_entregas_proveedor VALUES('Tienda',42),('Otra',43)")
    @db.rows("INSERT INTO pilot_hist_entregas_partidas VALUES('Tienda',42,'01',1),('Tienda',42,'01',2),('Otra',43,'01',1)")
    [[1,42,"E","EM",1],[2,42,"E","EM",2],[3,42,"S","CN",1],[4,43,"E","EM",1]].each do |code,doc,kind,type,units|
      @db.rows("INSERT INTO pilot_hist_movimientos_almacen(location,articulo,codigo,fecha,tipo_mov,tipo_doc,documento,cantidad) VALUES('Tienda','01',?,'2026-02-01',?,?,?,?)",code,kind,type,doc,units)
    end
    links=lambda{get({"desde"=>"2026-02-01","ordenar"=>"codigo","direccion"=>"asc"}).fetch("registros").map{|r|r["entrega_proveedor_historica"]}}
    assert_equal ["42","42",nil,nil],links.call
    @db.rows("UPDATE pilot_hist_entregas_partidas SET recibidas=0 WHERE recibidas=2")
    assert_equal [nil,nil,nil,nil],links.call
    @db.rows("UPDATE pilot_hist_entregas_partidas SET recibidas=2 WHERE recibidas=0")
    @db.rows("UPDATE pilot_distributor_publication SET restore_identity='otro'")
    @db.rows("UPDATE pilot_hist_entregas_publicacion SET restore_identity='otro'")
    assert_equal [nil,nil,nil,nil],links.call
  end
  def test_permissions_absence_and_marker_integrity
    assert_equal [false,0,nil,[]],get.values_at("publicado","total","siguiente","registros")
    get({},role:"caja",status:403)
    get({},role:"compras_agente",status:403)
    get({},role:"anon",status:401)
    get({},role:"otra",status:409)
    get({"id"=>"inexistente"},status:409)
    publish
    %w[almacen gerencia contabilidad].each{|role|assert get({},role:role)["publicado"]}
    @db.rows("INSERT INTO stock VALUES('01','Otra',0)")
    refute get({},role:"otra")["publicado"]
    @db.rows("UPDATE pilot_hist_movimientos_publicacion SET controls=?",JSON.generate("corte"=>nil))
    assert_nil get["corte"]
    @db.rows("UPDATE pilot_hist_movimientos_publicacion SET controls=?",JSON.generate("corte"=>"fecha_desconocida"))
    get({},status:503)
    @db.rows("UPDATE pilot_hist_movimientos_publicacion SET controls=?,archive_snapshot='archivo-equivocado'",JSON.generate("corte"=>nil))
    get({},status:503)
  end
  def test_pages_inclusive_dates_source_folios_and_all_sort_orders
    publish
    page=get
    assert_equal [true,"01",WarehouseTimelineFixture::CUTOFF,52,50],page.values_at("publicado","articulo","corte","total","siguiente")
    last=get({"offset"=>"50"})
    assert_nil last["siguiente"]
    base=WarehouseTimelineFixture::BASE
    assert_equal (0...52).map{|i|(base+i).to_s}.reverse,(page["registros"]+last["registros"]).map{|r|r["codigo"]}
    assert_equal [nil,nil,nil,nil],last["registros"].last.values_at("documento","fecha_documento","tipo_doc","variacion")
    assert_equal [(base+151).to_s,"2026-01-02T23:59:59.997",-3,nil],page["registros"].first.values_at("documento","fecha_documento","variacion","operador")
    assert_equal "OP-PRUEBA",last["registros"].last["operador"]
    assert_equal 51,get({"desde"=>"2026-01-02","hasta"=>"2026-01-02"})["total"]
    assert_equal 1,get({"hasta"=>"2026-01-01"})["total"]
    assert_equal [],get({"desde"=>"2026-01-03"})["registros"]
    asc=get({"ordenar"=>"saldo","direccion"=>"asc"})["registros"]
    assert_operator asc.first["saldo"],:<,0
    assert_equal asc.map{|r|r["saldo"]}.sort,asc.map{|r|r["saldo"]}
    %w[asc desc].each do |dir|
      sorted=get({"ordenar"=>"variacion","direccion"=>dir,"offset"=>"50"})["registros"]
      assert_nil sorted.last["variacion"]
    end
    assert_equal (base+101).to_s,get({"ordenar"=>"documento","direccion"=>"asc"})["registros"].first["documento"]
    assert_equal 7,@db.one("SELECT quantity FROM stock WHERE book='01' AND location='Tienda'")["quantity"]
  end
  def test_rejects_malformed_and_reversed_dates_and_invalid_order
    [{"desde"=>"2026-02-29"},{"hasta"=>"2026-1-4"},{"desde"=>"2026-02-01","hasta"=>"2026-01-01"},
      {"ordenar"=>"codigo desc"},{"direccion"=>"random"},{"id"=>""},{"offset"=>"-1"}].each{|q|get(q,status:409)}
  end
end
