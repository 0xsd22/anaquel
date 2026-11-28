require "minitest/autorun"
require "tmpdir"
require_relative "../app"

class ReorderFiltersTest < Minitest::Test
  Request=Struct.new(:request_method,:path,:query,:headers){def [](key);headers[key];end}
  Response=Struct.new(:status,:body,:headers){def []=(key,value);headers[key]=value;end}
  def setup
    @dir=Dir.mktmpdir("reposicion-filtros-")
    @path=File.join(@dir,"ensayo.db")
    @db=Database.new(@path)
    @db.setup
    @owner={"role"=>"gerencia","location"=>"Centro","operator"=>"responsable"}
    @store=Store.new(@db,@owner)
    @app=App.new(@path,{"local"=>@owner,"otra"=>@owner.merge("location"=>"Otra"),"caja"=>@owner.merge("role"=>"caja")}.to_h{|key,actor|[Digest::SHA256.hexdigest(key),actor]})
    @today=Time.now.getlocal.to_date
    @db.transaction do
      56.times do |index|
        id=format("p%02d",index)
        @db.rows("INSERT INTO books(id,code,title,author,isbn,price) VALUES(?,?,?,?,?,100)",id,"COD-"+id,
          index==55 ? "Té negro" : "Surtido "+id,"Érika",index==55 ? "9780306406157" : nil)
        @db.rows("INSERT INTO stock VALUES(?,?,0)",id,"Centro")
        @db.rows("INSERT INTO book_business_source VALUES(?,?,?,?)",id,index==0 ? "papeleria" : "restaurante",index==0 ? "Papel" : "Alimentos","ensayo")
        @db.rows("INSERT INTO demand_history VALUES(?,?,?,?)",id,"Centro",@today.iso8601,index==55 ? 10 : 3)
      end
      @db.rows("INSERT INTO stock VALUES('p00','Otra',0)")
      @db.rows("INSERT INTO demand_history VALUES('p00','Otra',?,100)",@today.iso8601)
      @db.rows("INSERT INTO book_publishers VALUES('p55','ed','Editorial Álamo')")
      @db.rows("INSERT INTO book_distributors VALUES('p55','1','Distribuídora A'),('p55','2','Distribuídora B')")
      @db.rows("INSERT INTO book_categories VALUES('p55','1','Tés'),('p55','2','Bebidas')")
      @db.rows("INSERT INTO book_aliases VALUES('p55','interno','ANTERIOR')")
      # Returns lower demand. A return from a different location never lowers this recommendation.
      movement("Centro",2,"devolucion_cliente",Time.now.utc.iso8601(6))
      movement("Otra",100,"devolucion_cliente",Time.now.utc.iso8601(6))
    end
  end
  def teardown
    @db.close
    FileUtils.remove_entry(@dir)
  end
  def movement(location,units,kind,stamp)
    @db.rows("INSERT INTO movements VALUES(?,'p55',?,?,?,?,?,?)",SecureRandom.uuid,location,units,kind,SecureRandom.uuid,"ensayo",stamp)
  end
  def get(query={},scope="local",status=200)
    req=Request.new("GET","/api/v1/reposicion",query,{"authorization"=>"Bearer "+scope})
    res=Response.new(200,nil,{})
    @app.call(req,res)
    assert_equal status,res.status
    JSON.parse(res.body)
  end
  def test_intersection_scope_aliases_and_multiple_memberships
    filters={"area"=>"restaurante","subcategoria"=>"ALIMENTOS","categoria"=>"tes","distribuidor"=>"distribuidora b",
      "editorial"=>"editorial alamo","autor"=>"erika","titulo"=>"té negro","articulo"=>"p55","q"=>"ANTERIOR"}
    row=get(filters).fetch(0)
    assert_equal ["p55",8,4],row.values_at("id","sold","suggested")
    ["0306406152","Té Érika","COD-p55"].each do |term|
      assert_equal [row],get(filters.merge("q"=>term))
    end
    assert_empty get(filters.merge("distribuidor"=>"inexistente"))
    assert_empty get(filters.merge("articulo"=>"p00"))
    assert_empty get(filters,"otra")
    assert_equal ["p00",100],get({},"otra").fetch(0).values_at("id","sold")
    get({"area"=>"comida"},"local",409)
    get({},"caja",403)
  end
  def test_global_pages_and_late_filtered_candidate_through_draft
    first=get({"area"=>"restaurante"})
    second=get({"area"=>"restaurante","offset"=>"50"})
    expected=["p55"]+(1..54).map{|n|format("p%02d",n)}
    assert_equal [50,5],[first.size,second.size]
    assert_equal expected,(first+second).map{|r|r.fetch("id")}
    choice=second.last
    body={"origen"=>"reposicion","lines"=>[{"book"=>choice.fetch("id"),"quantity"=>1,"sugerida"=>choice.fetch("suggested")}]}
    key=SecureRandom.uuid
    draft=@store.write("compras/borradores",key,body)
    assert_equal "reposicion",draft.fetch("origen")
    assert_equal draft,@store.write("compras/borradores",key,body)
    assert_raises(Forbidden){Store.new(@db,@owner.merge("location"=>"Otra")).write("compras/borradores",key,body)}
    assert_raises(Forbidden){Store.new(@db,@owner.merge("role"=>"caja")).write("compras/borradores",key,body)}
    @db.rows("UPDATE stock SET quantity=20 WHERE location='Centro' AND book=?",choice.fetch("id"))
    changed=assert_raises(ReorderChanged){@store.write("compras/borradores",SecureRandom.uuid,body)}
    assert_nil changed.suggestions.fetch(0)["actual"]
  end
  def test_thirty_local_days_use_the_same_bounds_for_native_and_original_sources
    decision="2026-11-28T04:30:00.000000Z" # Nov 27 in Mexico City.
    first=Time.local(2026,10,29).utc
    last=Time.local(2026,11,28).utc
    @db.rows("DELETE FROM movements")
    @db.rows("DELETE FROM demand_history")
    [["2026-10-28",100],["2026-10-29",4],["2026-11-27",-1],["2026-11-28",100]].each do |day,units|
      @db.rows("INSERT INTO demand_history VALUES('p55','Centro',?,?)",day,units)
    end
    movement("Centro",-100,"venta",(first-1).iso8601(6))
    movement("Centro",-5,"venta",first.iso8601(6))
    movement("Centro",1,"devolucion_cliente",(last-1).iso8601(6))
    movement("Centro",-100,"venta",last.iso8601(6))
    @store.stub(:now,decision) do
      assert_equal [7,4],@store.reorder(0,filters:{"articulo"=>"p55"}).fetch(0).values_at("sold","suggested")
    end
  end
end
