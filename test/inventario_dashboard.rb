require "minitest/autorun"
require_relative "../store"

class InventoryWorkspaceTest < Minitest::Test
  def setup
    @db=Database.new(":memory:");@db.setup
    @owner=Store.new(@db,{"operator"=>"Almacén de ensayo","role"=>"almacen","location"=>"Sala"})
    %w[a b c d otra].each do |id|
      @db.rows("INSERT INTO books VALUES (?,NULL,?,?,'',100,NULL)",id,id,"Libro "+id)
    end
    [["a",3],["b",1],["c",0],["d",-5]].each { |id,q| @db.rows("INSERT INTO stock VALUES (?,'Sala',?)",id,q) }
    @db.rows("INSERT INTO stock VALUES ('otra','Bodega',250)")
    caja=Store.new(@db,{"operator"=>"Caja","role"=>"caja","location"=>"Sala"})
    @hold=caja.write("apartados",SecureRandom.uuid,{"customer_ref"=>"Ensayo","expires_at"=>(Time.now.utc+3600).iso8601,"lines"=>[{"book"=>"a","quantity"=>2}]})
    [["a",15],["b",10],["c",1]].each { |id,units| @db.rows("INSERT INTO demand_history VALUES (?,'Sala',?,?)",id,Date.today.iso8601,units) }
  end
  def teardown; @db.close; end
  def test_list_valuation_includes_held_units_and_counts_missing_prices
    @db.rows("UPDATE books SET price=NULL WHERE id='b'")
    @db.rows("UPDATE books SET price=125,cost=80 WHERE id='a'")
    assert_equal [240,1],@owner.inventory_overview.values_at("valor_positivo_centavos","productos_sin_costo")
    assert_equal 240,@owner.valuation_summary.fetch("valor_positivo_centavos")
    assert_equal [375,1],@owner.inventory_overview.values_at("valor_lista_centavos","productos_sin_precio")
    assert_equal [375,0],@owner.inventory_selection({"saldo"=>"apartado"}).values_at("valor_lista_centavos","productos_sin_precio")
  end
  def test_product_value_by_branch_price_holds_and_permissions
    @db.rows("UPDATE books SET price=125,cost=80 WHERE id='a'")
    @db.rows("INSERT INTO discounts VALUES('oferta','a','Sala',110,'2000-01-01','2999-12-31','Ensayo','Gerencia','2000-01-01')")
    %w[almacen gerencia contabilidad compras_agente caja].each do |role|
      staff=Store.new(@db,{"role"=>role,"operator"=>role,"location"=>"Sala"})
      book=staff.catalog_product("a")
      assert_equal 110,book.fetch("price")
      values=book.fetch("valoracion")
      assert_equal ["375","125"],values.values_at("valor_lista_centavos","valor_disponible_lista_centavos")
      if %w[almacen gerencia contabilidad].include?(role)
        assert_equal "240",values.fetch("valor_costo_centavos")
      else
        refute values.key?("valor_costo_centavos")
      end
    end
    @db.rows("UPDATE books SET price=NULL,cost=NULL WHERE id IN ('b','c','d')")
    assert_equal [nil,nil,nil],@owner.catalog_product("b").fetch("valoracion").values
    %w[c d].each{|id| assert_equal ["0","0","0"],@owner.catalog_product(id).fetch("valoracion").values}
    absent=@owner.catalog_product("otra")
    refute absent.fetch("existencia_registrada")
    assert_equal [nil,nil,nil],absent.fetch("valoracion").values
    @db.rows("UPDATE books SET price=999999999,cost=0 WHERE id='b'")
    @db.rows("UPDATE stock SET quantity=999999999 WHERE book='b'")
    assert_equal ["999999998000000001","999999998000000001","0"],@owner.catalog_product("b").fetch("valoracion").values
  end
  def test_location_distribution_real_filters_and_expiration
    assert_equal [4,4,2,1,2,1,1,1],@owner.inventory_overview.values_at("articulos","unidades_en_existencia","unidades_apartadas","articulos_apartados","positivos","cero","negativos","ultimo_ejemplar")
    {"local"=>%w[a b c d],"positivo"=>%w[a b],"cero"=>["c"],"negativo"=>["d"],"ultimo"=>["b"],"apartado"=>["a"]}.each do |f,ids|
      assert_equal ids,@owner.catalog("",0,saldo:f).map { |r| r["id"] }
    end
    assert_equal 1,@owner.catalog("a",0,saldo:"apartado").first.fetch("quantity")
    @db.rows("UPDATE customer_holds SET expires_at='2000-01-01' WHERE id=?",@hold["id"])
    assert_empty @owner.catalog("",0,saldo:"apartado")
    assert_equal 0,@owner.inventory_overview["unidades_apartadas"]
    cashier=Store.new(@db,{"operator"=>"Caja","role"=>"caja","location"=>"Sala"})
    assert_raises(Forbidden){cashier.inventory_overview}
    assert_raises(Forbidden){cashier.catalog("",0,saldo:"apartado")}
  end
  def test_optional_stock_first_order_includes_zero_stock_and_keeps_scan_priority
    @db.rows("UPDATE books SET title='AAA sin existencias' WHERE id='c'")
    @db.rows("UPDATE books SET title='Bodega' WHERE id='otra'")
    @db.rows("UPDATE books SET title='c' WHERE id='b'")
    first=@owner.catalog("",0,orden:"existencias")
    assert_equal %w[a b],first.take(2).map { |r| r["id"] }
    assert_equal %w[a b c d otra].sort,first.map { |r| r["id"] }.sort
    refute first.any? { |r| r.key?("stock_rank") }
    assert_equal "c",@owner.catalog("").first["id"]
    assert_equal @owner.catalog(""),@owner.catalog("",0,orden:"titulo")
    # A scanned exact code still wins over an in-stock title matching that text.
    assert_equal "c",@owner.catalog("c",0,orden:"existencias").first["id"]
    assert_equal ["c"],@owner.catalog("",0,saldo:"cero",orden:"existencias").map { |r| r["id"] }
    assert_equal ["b"],@owner.catalog("",0,saldo:"ultimo",orden:"existencias").map { |r| r["id"] }
    assert_equal @owner.catalog("",0,saldo:"apartado"),@owner.catalog("",0,saldo:"apartado",orden:"existencias")
    page=@owner.catalog("",2,orden:"existencias")
    assert_equal first.drop(2),page
    cashier=Store.new(@db,{"operator"=>"Caja","role"=>"caja","location"=>"Sala"})
    assert_raises(Forbidden) { cashier.catalog("",0,orden:"existencias") }
    assert_raises(Invalid) { @owner.catalog("",0,orden:"indefinido") }
  end

  def test_available_for_sale_excludes_deficits_and_includes_every_active_hold
    @db.rows("UPDATE stock SET quantity=0 WHERE book='a' AND location='Sala'")
    assert_equal [1,2,1,-4,-6],@owner.inventory_overview.values_at("unidades_en_existencia","unidades_apartadas",
      "unidades_vendibles","unidades_fisicas_netas","unidades_disponibles_netas")
  end

  def test_real_suggestions_to_one_editable_draft_no_issued_order
    rows=@owner.reorder(0)
    expected={"a"=>6,"b"=>4,"c"=>1}
    assert_equal expected,rows.to_h { |r| [r["id"],r["suggested"]] }
    lines=[{"book"=>"a","quantity"=>5,"sugerida"=>6},{"book"=>"b","quantity"=>4,"sugerida"=>4}]
    body={"origen"=>"reposicion","lines"=>lines}
    key=SecureRandom.uuid
    draft=@owner.write("compras/borradores",key,body)
    assert_equal draft,@owner.write("compras/borradores",key,body)
    persisted=@owner.purchase_drafts(0,draft["id"]).fetch(0)
    assert_equal "reposicion",persisted["origen"]
    assert_equal [5,4],persisted["items"].map { |i| i["quantity"] }
    assert_equal [{"sugerida"=>6,"existencia"=>3,"venta_neta_30d"=>15,"apartadas"=>2,"en_pedido"=>0},
      {"sugerida"=>4,"existencia"=>1,"venta_neta_30d"=>10,"apartadas"=>0,"en_pedido"=>0}],persisted["items"].map { |i| i.fetch("reposicion") }
    assert_equal 1,@db.one("SELECT count(*) AS n FROM purchase_drafts")["n"]
    assert_equal 0,@db.one("SELECT count(*) AS n FROM purchase_orders")["n"]
    assert_equal 3,@db.one("SELECT quantity FROM stock WHERE book='a'")["quantity"]
  end
  def test_stale_choices_return_only_changed_items_and_rollback
    @db.rows("UPDATE stock SET quantity=20 WHERE book='b'")
    body={"origen"=>"reposicion","lines"=>[{"book"=>"a","quantity"=>4,"sugerida"=>5},{"book"=>"b","quantity"=>3,"sugerida"=>4},{"book"=>"c","quantity"=>1,"sugerida"=>1}]}
    e=assert_raises(ReorderChanged){@owner.write("compras/borradores",SecureRandom.uuid,body)}
    assert_equal ["a","b"],e.suggestions.map { |r| r.fetch("book") }
    assert_equal 6,e.suggestions.first.fetch("actual").fetch("suggested")
    assert_nil e.suggestions.last.fetch("actual")
    assert_equal 0,@db.one("SELECT count(*) AS n FROM purchase_drafts")["n"]
  end
end
