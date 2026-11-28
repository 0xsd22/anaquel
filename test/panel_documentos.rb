require "minitest/autorun"
require_relative "../store"

class DocumentPanelTest < Minitest::Test
  def setup
    @db=Database.new(":memory:");@db.setup
    @mgr=actor("gerencia");@cash=actor("caja")
    @id=@mgr.write("catalogo/alta","alta-para-panel",{"code"=>"P01","title"=>"Prueba","price"=>3500,"author"=>"Autora"})["id"]
    @mgr.write("inventario/documentos","recibir-para-panel",{"kind"=>"recepcion","reference"=>"Unidad ficticia","reason"=>"Prueba","lines"=>[{"book"=>@id,"quantity"=>65}]})
  end
  def teardown;@db.close;end
  def actor(role,loc="Sucursal principal")
    Store.new(@db,{"operator"=>role,"role"=>role,"location"=>loc})
  end
  def summary(section,state,service=@mgr)
    service.document_panel(section,{"estado"=>state},0).fetch("estados").find{|g|g["estado"]==state}
  end
  def test_scope_all_rows_and_draft_order_lifecycle
    18.times{|i|@mgr.write("compras/borradores","borrador-panel-#{i}",{"lines"=>[{"book"=>@id,"quantity"=>i+1}]})}
    actor("gerencia","Otra").write("compras/borradores","borrador-otra-sucursal",{"lines"=>[{"book"=>@id,"quantity"=>9}]})
    first=@mgr.document_panel("compras",{},0);second=@mgr.document_panel("compras",{},15)
    assert_equal [15,3],[first["filas"].size,second["filas"].size]
    assert_equal [true,false],[first["siguiente"],second["siguiente"]]
    assert_equal 18,(first["filas"]+second["filas"]).map{|r|r["id"]}.uniq.size
    assert_equal 171,summary("compras","borrador")["unidades"]
    assert_equal [],actor("contabilidad").document_panel("compras",{},0)["filas"]
    draft=first["filas"].first
    order=@mgr.write("compras/pedidos","pedido-para-panel",{"draft"=>draft["id"],"supplier"=>"Proveedor"})
    assert_equal 17,summary("compras","borrador")["registros"]
    assert_equal 1,summary("compras","por_recibir",actor("contabilidad"))["registros"]
    n=draft.fetch("unidades")
    @mgr.write("compras/recepciones","recibo-para-panel",{"purchase_order"=>order["id"],"reference"=>"remisión","lines"=>[{"book"=>@id,"quantity"=>1}]})
    state=n>1 ? "parcial" : "recibido"
    assert_equal n-1,summary("compras",state)["unidades"]
    assert_equal 1,@mgr.document_panel("compras",{"q"=>"Proveedor","dias"=>"7"},0)["filas"].size
    assert_raises(Forbidden){@cash.document_panel("compras",{},0)}
    assert_raises(Invalid){actor("contabilidad").document_panel("compras",{"estado"=>"borrador"},0)}
  end
  def test_hold_expiry_settlement_and_catalog
    id=@cash.write("apartados","apartado-para-panel",{"customer_ref"=>"Prueba","expires_at"=>(Time.now+3600).iso8601,"lines"=>[{"book"=>@id,"quantity"=>3}]})["id"]
    assert_equal 3,summary("apartados","vence_pronto",@cash)["unidades"]
    @db.rows("UPDATE customer_holds SET expires_at='2020-01-01T12:00:00.000000Z' WHERE id=?",id)
    assert_equal 1,summary("apartados","vencido",@cash)["registros"]
    @cash.write("apartados/liberar","resolver-caducado-panel",{"hold"=>id})
    assert_equal 1,summary("apartados","caducado_cerrado",@cash)["registros"]
    @mgr.write("consignaciones/recibir","lote-para-panel",{"book"=>@id,"supplier"=>"Proveedor","reference"=>"Prueba","quantity"=>4,"unit_due"=>1050})
    assert_equal 4,summary("consignaciones","en_tienda")["unidades"]
    @db.rows("UPDATE consignment_lots SET on_hand=2,net_sold=2")
    assert_equal 2100,summary("consignaciones","por_liquidar",actor("contabilidad"))["importe"]
    assert_equal 1,summary("catalogo","sin_isbn")["registros"]
    assert_equal @id,@mgr.panel_pricing_book(@id)["id"]
    assert_raises(Invalid){actor("gerencia","Otra").panel_pricing_book(@id)}
    assert_raises(Forbidden){actor("almacen").panel_pricing_book(@id)}
    @mgr.write("catalogo/descuentos","promocion-para-panel",{"book"=>@id,"price"=>2700,"starts"=>(Time.now-60).iso8601,"ends"=>(Time.now+3600).iso8601,"reason"=>"Ensayo"})
    row=@mgr.document_panel("precios",{"estado"=>"vigente"},0)["filas"].first
    assert_equal 2700,row["importe"]
    assert_equal 2700,@mgr.panel_pricing_book(@id)["price"]
    assert_equal [],@mgr.document_panel("precios",{"q"=>"%_!"},0)["filas"]
    assert_raises(Forbidden){actor("almacen").document_panel("precios",{},0)}
    assert_raises(Invalid){@mgr.document_panel("catalogo",{"estado"=>"inexistente"},0)}
    assert_raises(Invalid){@mgr.document_panel("compras",{"estado"=>"vigentes"},0)}
    assert_raises(Invalid){@mgr.document_panel("apartados",{"dias"=>"5"},0)}
  end
end
