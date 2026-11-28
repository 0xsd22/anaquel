require "minitest/autorun"
require "tmpdir"
require_relative "../store"

class IssueReorderDraftTest < Minitest::Test
  POSTGRES=!!ARGV.delete("--postgres")
  def setup
    @tmp=Dir.mktmpdir("anaquel-reponer-",File.realpath("/tmp"))
    @target=File.join(@tmp,"prueba.sqlite")
    if POSTGRES
      require_relative "../bin/ensayo_postgres"
      @pg=PostgresRehearsal.new(@tmp)
      @cluster=File.join(@tmp,"cluster")
      @pg.pg("initdb","-D",@cluster,"--auth-local=trust","--auth-host=reject","--locale=C","--encoding=UTF8")
      File.open(File.join(@cluster,"postgresql.conf"),"a"){|f|f.puts "listen_addresses=''","unix_socket_directories='#{@tmp}/socket'","unix_socket_permissions=0700","port=55439"}
      @pg.pg("pg_ctl","-D",@cluster,"-l",File.join(@tmp,"registro.log"),"-w","start")
      @pg.pg("createdb","prueba_reposicion")
      @target=@pg.uri_for("prueba_reposicion")
    end
    @db=Database.new(@target)
    @db.setup
    @actor={"role"=>"almacen","location"=>"Sucursal","operator"=>"Compras de ensayo"}
    @store=Store.new(@db,@actor)
    %w[A B].each do |id|
      @db.rows("INSERT INTO books(id,code,title,author,price) VALUES(?,?,?,'',200)",id,id,"Título "+id)
      @db.rows("INSERT INTO stock VALUES(?,'Sucursal',0)",id)
      @db.rows("INSERT INTO demand_history VALUES(?,'Sucursal',?,10)",id,Date.today.iso8601)
    end
  end
  def teardown
    @db&.close
    @pg.pg("pg_ctl","-D",@cluster,"-m","fast","-w","stop") if @pg && File.exist?(File.join(@cluster,"postmaster.pid"))
    FileUtils.remove_entry(@tmp)
  end
  def draft(*ids,quantity:5,manual:false)
    lines=ids.map{|id|{"book"=>id,"quantity"=>quantity,"sugerida"=>5}}
    body={"lines"=>lines}
    body["origen"]="reposicion" unless manual
    @store.write("compras/borradores",SecureRandom.uuid,body).fetch("id")
  end
  def issue(id,extras={},key:SecureRandom.uuid)
    @store.write("compras/pedidos",key,{"draft"=>id,"supplier"=>"Proveedor de ensayo"}.merge(extras))
  end
  def test_sibling_draft_cannot_duplicate_the_last_need
    first=draft("A")
    second=draft("A")
    issue(first)
    error=assert_raises(PurchaseReorderChanged){issue(second)}
    row=error.review.fetch("partidas").first
    assert_equal [5,0,0,10,0,5],[row.fetch("quantity")]+row.fetch("actual").values_at("sugerida","existencia","venta_neta_30d","apartadas","en_pedido")
    assert_equal @store.purchase_draft_review(second),error.review
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM purchase_orders").fetch("n")
  end

  def test_reductions_and_omission_are_bound_to_latest_review_and_persist_with_the_order
    saved=draft("A","B")
    issue(draft("A"))
    @db.rows("UPDATE stock SET quantity=2 WHERE book='B'")
    review=@store.purchase_draft_review(saved)
    expected={"sugerida"=>3,"existencia"=>2,"venta_neta_30d"=>10,"apartadas"=>0,"en_pedido"=>0}
    assert_equal expected,review.fetch("partidas").last.fetch("actual")
    decisions=[{"book"=>"A","quantity"=>0},{"book"=>"B","quantity"=>3}]
    body={"revision_reposicion"=>review["revision_reposicion"],"partidas"=>decisions}
    key=SecureRandom.uuid
    @db.rows("UPDATE demand_history SET units=9 WHERE book='B'") # same rounded suggestion, new basis
    fresh=assert_raises(PurchaseReorderChanged){issue(saved,body,key:key)}.review
    assert_nil @db.one("SELECT 1 FROM requests WHERE request_key=?",key)
    refute_equal review["revision_reposicion"],fresh["revision_reposicion"]
    body["revision_reposicion"]=fresh["revision_reposicion"]
    order=issue(saved,body,key:key)
    assert_equal [["B",3]],order.fetch("lines").map{|r|r.values_at("book","ordered")}
    assert_equal order,issue(saved,body,key:key)
    evidence=@db.one("SELECT * FROM purchase_reorder_reviews WHERE order_id=?",order["id"])
    assert_equal fresh["revision_reposicion"],evidence.fetch("revision")
    recorded=JSON.parse(evidence.fetch("decision_json"))
    assert_equal true,recorded["revision_explicita"]
    assert_equal [0,3],recorded.fetch("partidas").map{|r|r["quantity"]}
    assert_equal fresh,recorded.fetch("revision_borrador")
    assert_equal fresh.merge("order_id"=>order["id"]),@store.purchase_draft_review(saved)
    assert_raises(Invalid){issue(saved,body)}
    assert_raises(Invalid){issue(saved,body.merge("partidas"=>[]),key:key)}
    original={"draft"=>saved,"supplier"=>"Proveedor de ensayo"}.merge(body)
    assert_raises(Forbidden){Store.new(@db,@actor.merge("location"=>"Otra")).write("compras/pedidos",key,original)}
    assert_raises(Forbidden){Store.new(@db,@actor.merge("role"=>"compras_agente")).write("compras/pedidos",key,original)}
    assert_raises(Forbidden){Store.new(@db,@actor.merge("role"=>"caja")).purchase_draft_review(saved)}
    assert_raises(Invalid){Store.new(@db,@actor.merge("location"=>"Otra")).purchase_draft_review(saved)}
  end

  def test_holds_change_the_review_and_preserving_an_excess_requires_a_distinct_decision
    saved=draft("A")
    manager=Store.new(@db,@actor.merge("role"=>"gerencia"))
    manager.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reference"=>"Entrada","reason"=>"Ensayo","lines"=>[{"book"=>"A","quantity"=>3}]})
    hold=manager.write("apartados",SecureRandom.uuid,{"customer_ref"=>"Ensayo","expires_at"=>(Time.now.utc+3600).iso8601,"lines"=>[{"book"=>"A","quantity"=>2}]})
    pending=@store.purchase_draft_review(saved)
    assert_equal [4,2],pending.dig("partidas",0,"actual").values_at("sugerida","apartadas")
    manager.write("apartados/liberar",SecureRandom.uuid,{"hold"=>hold["id"]})
    choices=[{"book"=>"A","quantity"=>5,"conservar_exceso"=>true}]
    body={"revision_reposicion"=>pending["revision_reposicion"],"partidas"=>choices}
    review=assert_raises(PurchaseReorderChanged){issue(saved,body)}.review
    assert_equal [2,0],review.dig("partidas",0,"actual").values_at("sugerida","apartadas")
    token=review.fetch("revision_reposicion")
    [[],[{"book"=>"B","quantity"=>1}],[{"book"=>"A","quantity"=>6,"conservar_exceso"=>true}],
      [{"book"=>"A","quantity"=>0}],[{"book"=>"A","quantity"=>5}],[{"book"=>"A","quantity"=>5,"conservar_exceso"=>"true"}],
      [{"book"=>"A","quantity"=>2,"conservar_exceso"=>true}]].each do |invalid|
      assert_raises(Invalid){issue(saved,{"revision_reposicion"=>token,"partidas"=>invalid})}
    end
    assert_equal 0,@db.one("SELECT COUNT(*) AS n FROM purchase_orders").fetch("n")
    confirmed=issue(saved,body.merge("revision_reposicion"=>token))
    assert_equal 5,confirmed.dig("lines",0,"ordered")
    proof=JSON.parse(@db.one("SELECT decision_json FROM purchase_reorder_reviews WHERE order_id=?",confirmed.fetch("id")).fetch("decision_json"))
    assert_equal true,proof.dig("partidas",0,"conservar_exceso")
  end

  def test_old_manual_and_adjusted_drafts_keep_their_entered_quantities
    unchanged=draft("B",quantity:7)
    assert_equal 7,issue(unchanged).dig("lines",0,"ordered")
    saved=draft("A",manual:true,quantity:4)
    preview=@store.purchase_draft_review(saved)
    assert_equal ["manual",nil,false],preview.values_at("origen","revision_reposicion","cambio")
    assert_nil preview.dig("partidas",0,"actual")
    assert_raises(Invalid){issue(saved,{"revision_reposicion"=>"bad","partidas"=>[]})}
    order=issue(saved)
    assert_equal 4,order.dig("lines",0,"ordered")
    assert_nil @db.one("SELECT 1 FROM purchase_reorder_reviews WHERE order_id=?",order["id"])
    assert_equal order["id"],@store.purchase_draft_review(saved)["order_id"]
    closed=@store.purchase_draft_review(saved,comparar:true)
    assert_equal [nil,nil],[closed.fetch("revision_reposicion"),closed.dig("partidas",0,"actual")]
  end

  def test_manual_comparison_uses_only_current_figures_and_freezes_explicit_decisions
    saved=draft("A","B",quantity:6,manual:true)
    @db.rows("DELETE FROM stock WHERE book='B'")
    initial=@store.purchase_draft_review(saved)
    assert_equal [nil,nil],initial.fetch("partidas").map{|p|p.fetch("actual")}
    compared=@store.purchase_draft_review(saved,comparar:true)
    assert_equal ["manual",false],compared.values_at("origen","cambio")
    assert_match(/\A[0-9a-f]{64}\z/,compared.fetch("revision_reposicion"))
    assert_equal [nil,nil],compared.fetch("partidas").map{|p|p.fetch("guardada")}
    assert_equal [5,nil],compared.fetch("partidas").map{|p|p.dig("actual","sugerida")}
    issue(draft("A",quantity:2,manual:true))
    key=SecureRandom.uuid
    decisions=[{"book"=>"A","quantity"=>5,"conservar_exceso"=>true},{"book"=>"B","quantity"=>0}]
    body={"revision_reposicion"=>compared.fetch("revision_reposicion"),"partidas"=>decisions}
    fresh=assert_raises(PurchaseReorderChanged){issue(saved,body,key:key)}.review
    refute_equal compared.fetch("revision_reposicion"),fresh.fetch("revision_reposicion")
    assert_equal [nil,3,2,false],[fresh.dig("partidas",0,"guardada"),fresh.dig("partidas",0,"actual","sugerida"),fresh.dig("partidas",0,"actual","en_pedido"),fresh["cambio"]]
    assert_nil @db.one("SELECT 1 FROM requests WHERE request_key=?",key)
    body["revision_reposicion"]=fresh.fetch("revision_reposicion")
    missing_consent=decisions.map{|p|p.reject{|k,_|k=="conservar_exceso"}}
    assert_raises(Invalid){issue(saved,body.merge("partidas"=>missing_consent),key:key)}
    order=issue(saved,body,key:key)
    assert_equal [["A",5]],order.fetch("lines").map{|line|line.values_at("book","ordered")}
    assert_equal order,issue(saved,body,key:key)
    @db.rows("UPDATE demand_history SET units=100")
    [true,false].each{|opt|assert_equal fresh.merge("order_id"=>order.fetch("id")),@store.purchase_draft_review(saved,comparar:opt)}
    audit=Store.new(@db,@actor.merge("role"=>"contabilidad")).supplier_order_detail(order.fetch("id")).fetch("revision_reposicion")
    assert_equal [true,"manual",fresh], [audit.fetch("revision_explicita"),audit.dig("revision_borrador","origen"),audit.fetch("revision_borrador")]
    assert_equal [["A",5,true],["B",0,false]],audit.fetch("partidas").map{|p|p.values_at("book","quantity","conservar_exceso")}
  end

  def test_partially_documented_draft_retains_each_items_own_basis
    saved=draft("A","B")
    original=@db.one("SELECT lines FROM purchase_drafts WHERE id=?",saved).fetch("lines")
    lines=JSON.parse(original)
    lines.last.delete("reposicion")
    @db.rows("UPDATE purchase_drafts SET lines=? WHERE id=?",JSON.generate(lines),saved)
    review=@store.purchase_draft_review(saved)
    assert_equal "reposicion",review.fetch("origen")
    assert_equal [5,nil],review.fetch("partidas").map{|p|p.dig("guardada","sugerida")}
    assert_equal [5,5],review.fetch("partidas").map{|p|p.dig("actual","sugerida")}
    assert_equal review,@store.purchase_draft_review(saved,comparar:true)
    result=issue(saved,{"revision_reposicion"=>review.fetch("revision_reposicion"),"partidas"=>[{"book"=>"A","quantity"=>2},{"book"=>"B","quantity"=>4}]})
    assert_equal [2,4],result.fetch("lines").map{|p|p.fetch("ordered")}
    assert_nil @store.supplier_order_detail(result.fetch("id")).dig("revision_reposicion","revision_borrador","partidas",1,"guardada")
  end

  def test_independent_orders_racing_for_the_same_need
    ids=[draft("A","B"),draft("B","A")]
    start,signal=IO.pipe
    children=ids.map do |id|
      answer,writer=IO.pipe
      pid=fork do
        signal.close;answer.close
        connection=Database.new(@target)
        start.read(1)
        begin
          Store.new(connection,@actor).write("compras/pedidos",SecureRandom.uuid,{"draft"=>id,"supplier"=>"Ensayo"})
          writer.write("pedido")
        rescue PurchaseReorderChanged => error
          writer.write(error.review.fetch("partidas").all?{|r|r.dig("actual","en_pedido")==5 && r.dig("actual","sugerida")==0} ? "cambio" : "contexto_erroneo")
        end
        writer.close;connection.close;exit! 0
      end
      writer.close
      [pid,answer]
    end
    start.close;signal.write("xx");signal.close
    outcomes=children.map do |pid,answer|
      result=answer.read;answer.close;Process.wait(pid)
      assert_predicate $?,:success?
      result
    end
    assert_equal %w[cambio pedido],outcomes.sort
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM purchase_orders").fetch("n")
    assert_equal [5,5],@db.rows("SELECT ordered FROM purchase_lines ORDER BY book").map{|r|r["ordered"]}
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM purchase_reorder_reviews").fetch("n")
  end

  def test_staff_order_detail_preserves_approved_omitted_and_intentional_excess
    require_relative "../app"
    request=Struct.new(:request_method,:path,:query,:headers){def [](k);headers[k];end}
    response=Struct.new(:status,:body,:headers){def []=(k,v);headers[k]=v;end}
    accounts=%w[gerencia almacen contabilidad caja compras_agente otra].to_h do |name|
      scoped=name=="otra" ? @actor.merge("location"=>"Otra") : @actor.merge("role"=>name)
      [Digest::SHA256.hexdigest(name),scoped]
    end
    app=App.new(@target,accounts)
    detail=lambda do |order,as,expected|
      req=request.new("GET","/api/v1/proveedores/pedidos/"+order,{},{"authorization"=>"Bearer "+as})
      res=response.new(200,nil,{})
      app.call(req,res)
      assert_equal expected,res.status
      JSON.parse(res.body)
    end
    saved=draft("A","B")
    issue(draft("A","B"))
    review=@store.purchase_draft_review(saved)
    choices=[{"book"=>"A","quantity"=>2,"conservar_exceso"=>true},{"book"=>"B","quantity"=>0,"conservar_exceso"=>false}]
    order=issue(saved,{"revision_reposicion"=>review.fetch("revision_reposicion"),"partidas"=>choices})
    @db.rows("UPDATE stock SET quantity=30")
    @db.rows("UPDATE books SET title='Título posterior'")
    %w[almacen gerencia contabilidad].each do |role|
      shown=detail.call(order.fetch("id"),role,200)
      assert_equal [["A",2]],shown.fetch("partidas").map{|line|line.values_at("articulo","solicitadas")}
      audit=shown.fetch("revision_reposicion")
      assert_equal [true,@actor.fetch("operator"),order.fetch("at")],audit.values_at("revision_explicita","operador","fecha")
      assert_equal review,audit.fetch("revision_borrador")
      assert_equal choices,audit.fetch("partidas")
    end
    %w[caja compras_agente otra].each do |role|
      refute detail.call(order.fetch("id"),role,role=="otra" ? 409 : 403).key?("revision_reposicion")
    end
    manual=issue(draft("B",manual:true))
    refute detail.call(manual.fetch("id"),"gerencia",200).key?("revision_reposicion")
    file=SecureRandom.uuid
    @db.rows("INSERT INTO supplier_imports(id,location,kind,file_sha,filename,created_at,created_by) VALUES(?,?,'recepcion',?,'ensayo.xlsx',?,?)",
      file,@actor.fetch("location"),"0"*64,@store.now,@actor.fetch("operator"))
    refute detail.call(file,"almacen",200).key?("revision_reposicion")
    # An earlier order has its issued quantities but no saved decision.
    @db.rows("DELETE FROM purchase_reorder_reviews WHERE order_id=?",order.fetch("id"))
    legacy=detail.call(order.fetch("id"),"contabilidad",200)
    refute legacy.key?("revision_reposicion")
    assert_equal 2,legacy.dig("partidas",0,"solicitadas")
  end
end
