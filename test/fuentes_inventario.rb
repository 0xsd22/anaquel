require "minitest/autorun"
require "tmpdir"
require_relative "../app"

class InventoryDocumentSourcesTest < Minitest::Test
  Request=Struct.new(:path,:query,:token) do
    def request_method; "GET"; end
    def [](key); "Bearer "+token if key=="authorization"; end
  end
  class Response < Hash
    attr_accessor :status,:body
  end

  def setup
    @dir=Dir.mktmpdir
    @path=File.join(@dir,"test.sqlite")
    @db=Database.new(@path)
    @db.setup
    @actors={}
    %w[gerencia almacen contabilidad caja compras_agente].each do |role|
      %w[Sala Bodega Taller].each do |loc|
        @actors[Digest::SHA256.hexdigest(role+loc)]={"role"=>role,"location"=>loc,"operator"=>role}
      end
    end
    @manager=Store.new(@db,{"role"=>"gerencia","operator"=>"Gerente de ensayo","location"=>"Sala"})
    @db.rows("INSERT INTO books VALUES ('01',NULL,'A','Artículo de ensayo','',100,40)")
    @db.rows("INSERT INTO locations VALUES ('Bodega')")
  end
  def teardown
    @db.close
    FileUtils.remove_entry(@dir)
  end
  def get(kind,id,loc="Sala",role="almacen",offset=0)
    response=Response.new
    App.new(@path,@actors).call(Request.new("/api/v1/informes/fuentes/"+kind,{"id"=>id,"offset"=>offset.to_s},role+loc),response)
    [response.status||200,JSON.parse(response.body)]
  end
  def native(kind,lines,extra={})
    @manager.write("inventario/documentos",SecureRandom.uuid,{"kind"=>kind,"reference"=>"Ref "+kind,"reason"=>"Ensayo","lines"=>lines}.merge(extra))
  end
  def source(ref,loc="Sala")
    status,journal=get("articulo","01",loc)
    assert_equal 200,status
    journal.fetch("movimientos").find { |m| m["source_id"]==ref }.fetch("movimiento_documentado")
  end
  def test_native_headers_and_scoped_transfer_legs
    qty=[{"book"=>"01","quantity"=>3}]
    recv=native("recepcion",qty)
    %w[devolucion_proveedor conteo ajuste].zip([[{"book"=>"01","quantity"=>1}],
      [{"book"=>"01","quantity"=>3,"expected"=>2}],[{"book"=>"01","delta"=>2}]]).each do |kind,lines|
      doc=native(kind,lines)
      status,d=get("inventario",source(doc["id"]))
      assert_equal 200,status
      assert_equal [kind,"Ref "+kind,"Ensayo"],d.values_at("kind","reference","reason")
    end
    transfer=native("traslado",qty,{"destination"=>"Bodega"})
    origin=source(transfer["id"])
    dest=source(transfer["id"],"Bodega")
    assert_equal 409,get("inventario",origin,"Bodega").first
    [["Sala",origin],["Bodega",dest]].each do |loc,movement|
      %w[gerencia almacen contabilidad].each do |role|
        status,doc=get("inventario",movement,loc,role)
        assert_equal 200,status
        assert_equal ["Sala","Ref traslado","Gerente de ensayo"],doc.values_at("location","reference","operator")
        assert_equal [["01","Sala",-3,"Bodega",3]],doc.fetch("movimientos").map { |r| r.values_at("book","location","delta","destino","entrada") }
      end
      assert_equal 409,get("inventario",movement,"Taller").first
      %w[caja compras_agente].each { |role| assert_equal 403,get("inventario",movement,loc,role).first }
    end
    assert_equal 409,get("inventario",source(recv["id"]),"Bodega").first
    # A reference copied onto another location's ledger cannot establish participation.
    stray=SecureRandom.uuid
    @db.rows("INSERT INTO movements VALUES(?,?,?,?,?,?,?,?)",stray,"01","Taller",7,"traslado",transfer["id"],"Ensayo",Time.now.utc.iso8601(6))
    assert_nil source(transfer["id"],"Taller")
    assert_equal 409,get("inventario",stray,"Taller").first
    # An opening batch or a missing header remains an unlinked ledger reference.
    %w[apertura recepcion].each do |kind|
      @db.rows("INSERT INTO movements VALUES(?,?,?,?,?,?,?,?)",SecureRandom.uuid,"01","Sala",1,kind,"sin-documento-"+kind,"Ensayo",Time.now.utc.iso8601(6))
      assert_nil source("sin-documento-"+kind)
    end
  end
  def test_purchase_and_consignment_documents
    order_lines=[{"book"=>"01","quantity"=>4}]
    draft=@manager.write("compras/borradores",SecureRandom.uuid,{"lines"=>order_lines})
    order=@manager.write("compras/pedidos",SecureRandom.uuid,{"draft"=>draft["id"],"supplier"=>"Proveedor de ensayo"})
    key=SecureRandom.uuid
    receipt={"purchase_order"=>order["id"],"reference"=>"Remisión 1","lines"=>order_lines}
    doc=@manager.write("compras/recepciones",key,receipt)
    assert_equal doc,@manager.write("compras/recepciones",key,receipt)
    %w[caja compras_agente contabilidad].each do |role|
      actor=Store.new(@db,{"role"=>role,"location"=>"Sala","operator"=>@manager.operator})
      assert_raises(Forbidden){actor.write("compras/recepciones",key,receipt)}
    end
    other=Store.new(@db,{"role"=>"gerencia","location"=>"Bodega","operator"=>@manager.operator})
    assert_raises(Forbidden){other.write("compras/recepciones",key,receipt)}
    status,d=get("inventario",source(doc["documento"]))
    assert_equal 200,status
    assert_equal [order["id"],"Proveedor de ensayo","Remisión 1"],d.values_at("pedido","proveedor","reference")
    lot=@manager.write("consignaciones/recibir",SecureRandom.uuid,{"book"=>"01","reference"=>"Lote de ensayo","unit_due"=>100,"quantity"=>3,"supplier"=>"Consignador"})
    refund=@manager.write("consignaciones/devolver",SecureRandom.uuid,{"lot"=>lot["id"],"quantity"=>2,"reference"=>"Salida de ensayo"})
    [[lot["id"],"Lote de ensayo",3],[refund["document"],"Salida de ensayo",-2]].each do |ref,reference,delta|
      movement=source(ref)
      status,doc=get("inventario",movement)
      assert_equal 200,status
      assert_equal [lot["id"],"Lote de ensayo","Consignador",reference,"Gerente de ensayo"],doc.values_at("lote","referencia_lote","proveedor","reference","operator")
      assert_equal delta,doc.fetch("movimientos").first.fetch("delta")
      assert_equal 409,get("inventario",movement,"Bodega").first
    end
  end
  def test_document_pages_are_complete_and_have_stable_order
    lines=(1..53).map do |i|
      id=format("libro-%02d",i)
      @db.rows("INSERT INTO books VALUES (?,NULL,?,'Libro de ensayo','',100,NULL)",id,id)
      {"book"=>id,"quantity"=>1}
    end
    doc=native("recepcion",lines)
    m=get("articulo","libro-01").last.fetch("movimientos").first.fetch("movimiento_documentado")
    first=get("inventario",m).last
    last=get("inventario",m,"Sala","almacen",first.fetch("siguiente")).last
    assert_equal 50,first["movimientos"].length
    assert_nil last["siguiente"]
    assert_equal lines.map { |r| r["book"] },(first["movimientos"]+last["movimientos"]).map { |r| r["book"] }
    assert_equal doc["id"],last["id"]
  end
end
