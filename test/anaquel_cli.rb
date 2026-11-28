require "minitest/autorun"
require "stringio"
require "tmpdir"
require "open3"
require_relative "../app"
require_relative "inventory_file_reader"
load File.expand_path("../bin/anaquel",__dir__)

class AnaquelCLITest < Minitest::Test
  EXE = File.expand_path("../bin/anaquel",__dir__)
  HTTP = !!ARGV.delete("--http")
  Request = Struct.new(:request_method,:path,:headers,:query,:body) do
    def [](header); headers[header]; end
  end
  class Response < Hash
    attr_accessor :status,:body
  end

  # The production client makes every request. Substitute only the wire so
  # offline runners can reach the real HTTP handler and real SQLite store.
  class InProcess < AnaquelCLI::Client
    class << self
      attr_accessor :app,:calls,:interrupt,:script
    end
    def pause(*); end
    def exchange(uri,method,body,key,accept)
      c=self.class
      c.calls << [method,uri.path,body,key]
      return c.script.call(uri,method) if c.script
      req=Request.new(method,uri.path,{"authorization"=>"Bearer "+@key,"content-type"=>"application/json","accept"=>accept,
        "idempotency-key"=>key},URI.decode_www_form(uri.query.to_s).to_h,body)
      res=Response.new
      res.status=200
      c.app.call(req,res)
      if method=="POST" && c.interrupt
        c.interrupt=false
        raise EOFError
      end
      [res.status,res.body,nil,res.transform_keys(&:downcase)]
    end
  end

  def setup
    @dir=Dir.mktmpdir
    @db=Database.new(File.join(@dir,"cli.sqlite"))
    @db.setup
    person={"operator"=>"Ana de ensayo","role"=>"gerencia","location"=>"Ensayo"}
    digest=Digest::SHA256.hexdigest(SecureRandom.hex)
    @owner=AgentKeys.new(@db,digest,person)
    @token=@owner.create({"nombre"=>"Prueba CLI","alcance"=>"lectura_escritura"},SecureRandom.uuid).fetch("clave")
    @env={"ANAQUEL_API_URL"=>"http://127.0.0.1:9999/api/v1","ANAQUEL_API_KEY"=>@token}
    51.times do |i|
      id="B%03d"%i
      @db.rows("INSERT INTO books VALUES(?,NULL,?,?,'Autora',100,20)",id,id,"Catálogo "+id)
      @db.rows("INSERT INTO stock VALUES(?,'Ensayo',2)",id)
    end
    InProcess.app=App.new(File.join(@dir,"cli.sqlite"),{digest=>person})
    InProcess.calls=[]
    InProcess.script=nil
    InProcess.interrupt=false
  end

  def test_receipt_preview_resumes_the_same_file_and_reference_conflicts_point_to_first_receipt
    source=File.join(@dir,"entrega.xlsx")
    File.binwrite(source,SupplierFileFixture.xlsx([%w[Código Título Cantidad],["B000","Catálogo B000",1]]))
    InProcess.interrupt=true
    result,docs=execute("receipt-preview",source)
    assert_equal 0,result
    first=docs.first
    assert_equal first,execute("receipt-preview",source)[1].first
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM supplier_imports").fetch("n")
    assert_equal 2,@db.one("SELECT quantity FROM stock WHERE book='B000'").fetch("quantity")
    lookup=["get","/inventario/recepciones/referencia","--param","proveedor=Editorial de ensayo","--param","referencia=REM-001"]
    assert_equal({"recepcion_existente"=>nil},execute(*lookup)[1].first)
    post="inventario/importaciones/confirmar"
    body={"id"=>first.fetch("id"),"revision"=>0,"modalidad"=>"en_firme","proveedor"=>"Editorial de ensayo","referencia"=>"REM-001",
      "filas"=>[{"linea"=>first.fetch("filas").first.fetch("linea"),"cantidad"=>1,"book"=>"B000"}]}
    code,posted=execute("write",post,"--key",SecureRandom.uuid,stdin:JSON.generate(body))
    assert_equal 0,code
    existing=execute(*lookup)[1].first.fetch("recepcion_existente")
    assert_equal [first.fetch("id"),posted.first.fetch("documento"),1],existing.values_at("importacion","documento","unidades")
    File.binwrite(source,SupplierFileFixture.xlsx([%w[Código Título Cantidad],["B000","Segunda copia",1]]))
    second=execute("receipt-preview",source)[1].first
    refute_equal first.fetch("id"),second.fetch("id")
    code,_,errors=execute("write",post,"--key",SecureRandom.uuid,stdin:JSON.generate(body.merge("id"=>second.fetch("id"))))
    assert_equal [6,409,"REFERENCIA_RECEPCION_DUPLICADA",existing],[code,*errors.first.values_at("http","codigo","recepcion_existente")]
    assert_equal 3,@db.one("SELECT quantity FROM stock WHERE book='B000'").fetch("quantity")
    assert_equal 2,execute("receipt-preview",File.join(@dir,"ausente.pdf"))[0]
    File.binwrite(source,"x"*(5*1024*1024+1))
    assert_equal 2,execute("receipt-preview",source)[0]
  end

  def test_agent_can_page_the_selected_receipt_and_only_return_against_it
    store=Store.new(@db,{"operator"=>"Almacén","role"=>"almacen","location"=>"Ensayo"})
    write=->(action,body){store.write(action,SecureRandom.uuid,body)}
    lines=(0..50).map{|i|{"book"=>format("B%03d",i),"quantity"=>1}}
    order_lines=lines.map(&:dup);order_lines.first["quantity"]=2
    draft=write.call("compras/borradores",{"lines"=>order_lines})
    order=write.call("compras/pedidos",{"draft"=>draft["id"],"supplier"=>"Distribuidora"})["id"]
    receive=->(ref,items){write.call("compras/recepciones",{"purchase_order"=>order,"reference"=>ref,"lines"=>items}).fetch("documento")}
    other=receive.call("REM-1",[lines.first])
    chosen=receive.call("REM-2",lines)
    route="/proveedores/pedidos/"+order+"/recepciones/"+chosen
    code,output=execute("list",route,"--all")
    assert_equal 0,code
    pages=output.map{|page|page.fetch("resultado")}
    assert_equal [50,1],pages.map{|p|p.fetch("filas").size}
    assert pages.all?{|p|p.values_at("documento","referencia","total_articulos","unidades_recibidas","unidades_devolvibles")==[chosen,"REM-2",51,51,51]}
    rows=pages.flat_map{|p|p.fetch("filas")}
    assert_equal lines.map{|l|l["book"]},rows.map{|l|l["articulo"]}
    assert rows.all?{|r|r.fetch("recepciones").map{|s|s["documento"]}==[chosen]}
    body={"id"=>order,"recepcion_origen"=>chosen,"referencia"=>"RET-2","motivo"=>"Devolución de la segunda entrega",
      "partidas"=>[{"articulo"=>"B000","cantidad"=>1}]}
    key=SecureRandom.uuid
    code,posted=execute("write","/proveedores/pedidos/devolver","--key",key,stdin:JSON.generate(body))
    assert_equal 0,code
    assert_equal posted,execute("write","/proveedores/pedidos/devolver","--key",key,stdin:JSON.generate(body))[1]
    assert_equal [1,50],execute("get",route)[1].first.values_at("unidades_devueltas","unidades_devolvibles")
    assert_equal [0,1],execute("get",route.sub(chosen,other))[1].first.values_at("unidades_devueltas","unidades_devolvibles")
    assert_empty execute("get",route,"--param","offset=999")[1].first.fetch("filas")
    returned=[posted.first.fetch("documento")]
    lines.drop(1).each do |item|
      record=write.call("proveedores/pedidos/devolver",body.merge("referencia"=>"RET-"+item.fetch("book"),
        "partidas"=>[{"articulo"=>item.fetch("book"),"cantidad"=>1}]))
      returned<<record.fetch("documento")
    end
    code,history=execute("list",route+"/devoluciones","--all","--param","ordenar=referencia","--param","direccion=desc")
    assert_equal 0,code
    dispatches=history.flat_map{|page|page.fetch("resultado").fetch("filas")}
    assert_equal [50,1],history.map{|page|page.fetch("resultado").fetch("filas").size}
    assert_equal returned.sort,dispatches.map{|r|r.fetch("id")}.sort
    assert_equal dispatches.map{|r|r.fetch("referencia")}.sort.reverse,dispatches.map{|r|r.fetch("referencia")}
    assert dispatches.all?{|r|r.values_at("origen","unidades")==["pedido",1]}
    assert_empty execute("get",route.sub(chosen,other)+"/devoluciones")[1].first.fetch("filas")

    assert_equal 6,execute("get",route.sub(chosen,SecureRandom.uuid))[0]
    assert_raises(Forbidden){Store.new(@db,{"operator"=>"Ana","role"=>"caja","location"=>"Ensayo"}).supplier_receipt_detail(order,chosen)}
    assert_raises(Invalid){Store.new(@db,{"operator"=>"Ana","role"=>"almacen","location"=>"Otra"}).supplier_receipt_detail(order,chosen)}
  end

  def teardown
    @db.close
    FileUtils.remove_entry(@dir)
  end

  def execute(*args,stdin:"",env:@env)
    out=StringIO.new;err=StringIO.new
    code=AnaquelCLI::Command.new(env:env,input:StringIO.new(stdin),output:out,error:err,client:InProcess).run(args)
    assert !out.string.include?(@token) && !err.string.include?(@token)
    [code,out.string.lines.map { |line| JSON.parse(line) },err.string.lines.map { |line| JSON.parse(line) }]
  end

  def test_discovery_session_product_and_paging_with_real_handler
    assert_equal "Ensayo",execute("whoami")[1].first.fetch("location")
    discover=execute("discover")[1].first
    assert discover["operaciones"].any? { |o| o.values_at("metodo","ruta")==["POST","/compras/borradores"] }
    assert execute("discover","/ventas/{id}")[1].first.key?("get")
    assert_equal "B001",execute("search","B001")[1].first.first.fetch("id")
    assert_equal "B001",execute("product","B001")[1].first.fetch("id")
    pages=execute("list","/api/v1/catalogo","--all","--param","q=Catálogo")[1]
    assert_equal [[0,50,50],[50,nil,1]],pages.map { |p| [p["offset"],p["siguiente"],p["resultado"].size] }
    panel=execute("list","panel/catalogo","--all")[1]
    assert_equal [0,15,30,45],panel.map { |p| p["offset"] }
    assert panel.first.fetch("resultado").key?("estados")
    assert_equal 2,execute("list","/catalogo/filtros","--all")[0]
  end

  def test_same_key_retry_and_create_draft_via_both_commands
    key="cli_draft_fixture"
    InProcess.interrupt=true
    first=execute("purchase-draft","--line","B000=2","--key",key)
    assert_equal 0,first[0]
    calls=InProcess.calls.select { |c| c[0]=="POST" }
    assert_equal 2,calls.size
    assert_equal calls.first,calls.last
    assert_equal 1,@db.one("SELECT count(*) AS n FROM purchase_drafts")["n"]
    bytes=calls.first[2]
    assert_equal first,execute("write","compras/borradores","--key",key,stdin:bytes)
    assert_equal 6,execute("write","compras/borradores","--key",key,stdin:bytes.sub('"quantity":2','"quantity":3'))[0]
    file=File.join(@dir,"draft.json")
    File.binwrite(file,bytes)
    assert_equal 0,execute("write","compras/borradores","--file",file,"--key",SecureRandom.uuid)[0]
    assert_equal 2,execute("write","compras/borradores","--key",key,stdin:"[]")[0]
    assert_equal 2,execute("write","inventario/importaciones/previsualizar","--key",key,stdin:"{}")[0]
    assert_equal 2,execute("purchase-draft","--line","B000=1")[0]
    read_key=@owner.create({"nombre"=>"Solo consulta","alcance"=>"lectura"},SecureRandom.uuid).fetch("clave")
    assert_equal 3,execute("purchase-draft","--line","B001=1","--key",key,env:@env.merge("ANAQUEL_API_KEY"=>read_key))[0]
  end

  def test_stale_physical_count_identifies_the_article_to_recount
    route="inventario/documentos"
    query=["get","catalogo/producto","--param","id=B000","--param","conteo=1"]
    first=execute(*query)[1].first
    line={"book"=>"B000","expected"=>first.fetch("physical_quantity"),"revision_movimientos"=>first.fetch("revision_movimientos"),"quantity"=>2}
    count={"kind"=>"conteo","reference"=>"ESTANTE-A","reason"=>"Recuento de estante","lines"=>[line]}
    receipt={"kind"=>"recepcion","reference"=>"ENTREGA-A","reason"=>"Entrega durante el recuento","lines"=>[{"book"=>"B000","quantity"=>1}]}
    assert_equal 0,execute("write",route,"--key",SecureRandom.uuid,stdin:JSON.generate(receipt))[0]
    code,_,errors=execute("write",route,"--key",SecureRandom.uuid,stdin:JSON.generate(count))
    assert_equal [6,409,true],[code,*errors.first.values_at("http","conteo_modificado")]
    assert_equal [{"book"=>"B000","expected"=>2,"current"=>3,"revision_movimientos"=>1}],errors.first.fetch("cambios")
    assert_equal 0,@db.one("SELECT COUNT(*) AS n FROM stock_documents WHERE kind='conteo'").fetch("n")
  end

  def test_draft_from_reorder_keeps_the_reviewed_calculation
    @db.rows("INSERT INTO demand_history(location,book,day,units) VALUES('Ensayo','B001',?,15)",Date.today.iso8601)
    args=["purchase-draft","--from-reorder","--key","reorden_desde_cli"]
    code,_,errors=execute(*args,"--line","B001=7")
    assert_equal 6,code
    assert_equal 5,errors.first.fetch("reposicion_actualizada").first.fetch("actual").fetch("suggested")
    code,rows=execute(*args,"--line","B001=5")
    assert_equal 0,code
    assert_equal [5,15,2],rows.first.fetch("lines").first.fetch("reposicion").values_at("sugerida","venta_neta_30d","existencia")
    assert_equal rows,execute(*args,"--line","B001=5")[1]
  end

  def test_cash_entry_schema_and_reprint_via_read_only_agent
    route="/turnos/efectivo/{id}"
    token=@owner.create({"nombre"=>"Lectura de caja","alcance"=>"lectura"},SecureRandom.uuid).fetch("clave")
    env=@env.merge("ANAQUEL_API_KEY"=>token)
    code,docs,_=execute("discover",route,"--mine","--schemas",env:env)
    assert_equal 0,code
    get=docs.first.fetch("paths").fetch(route).fetch("get")
    assert_equal %w[caja gerencia contabilidad],get.fetch("x-roles")
    fields=get.fetch("responses").fetch("200").dig("content","application/json","schema","required")
    store=Store.new(@db,{"operator"=>"Caja original","role"=>"caja","location"=>"Ensayo"})
    shift=store.write("turnos/abrir",SecureRandom.uuid,{"opening"=>500}).fetch("turno").fetch("id")
    entry=store.write("turnos/efectivo",SecureRandom.uuid,{"shift"=>shift,"direction"=>"salida","amount"=>75,"reason"=>"Retiro"})
    store.write("turnos/cerrar",SecureRandom.uuid,{"shift"=>shift,"counted"=>425})
    status,reply,_=execute("get","/turnos/efectivo/"+entry.fetch("id"),env:env)
    assert_equal 0,status
    assert_equal fields.sort,reply.first.keys.sort
    assert_equal [entry.fetch("id"),-75,"salida",shift],reply.first.values_at("id","importe_centavos","tipo","turno")
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM cash_entries").fetch("n")
  end

  def test_discovery_by_role_scope_and_complete_schema
    mine=execute("discover","--mine")[1].first
    assert_equal ["gerencia","Ensayo",true,"lectura_escritura"],mine.fetch("sesion").values_at("role","location","agente","alcance")
    assert mine["operaciones"].any? { |o| o.values_at("metodo","ruta")==["POST","/compras/borradores"] }
    refute mine["operaciones"].any? { |o| o["ruta"].start_with?("/cuenta/claves") }
    assert_includes mine["aviso"],"ubicación del puesto"

    receipt=execute("discover","ventas/{id}","--schemas","--mine")[1].first
    terms=receipt.dig("components","schemas","Ticket","properties","lines","items","properties")
    assert_equal "integer",terms.fetch("list_price").fetch("type")
    assert_equal "string",terms.fetch("discount").fetch("type")

    read_key=@owner.create({"nombre"=>"Solo lectura","alcance"=>"lectura"},SecureRandom.uuid).fetch("clave")
    limited=execute("discover","--mine",env:@env.merge("ANAQUEL_API_KEY"=>read_key))[1].first
    assert_equal "lectura",limited.dig("sesion","alcance")
    assert limited["operaciones"].all? { |o| o["metodo"]=="GET" }
    spec=execute("discover","compras/borradores","--schemas","--mine")[1].first
    assert_equal "3.1.0",spec.fetch("openapi")
    assert spec.dig("paths","/compras/borradores","post","requestBody")
    assert_equal "Idempotency-Key",spec.dig("components","parameters","Idempotencia","name")
    assert spec.dig("components","schemas","CantidadLibro","properties","book")
    assert spec.dig("components","responses")
    refs=JSON.generate(spec).scan(/"\$ref":"#\/components\/([^\/]+)\/([^"]+)"/)
    assert !refs.empty? && refs.all? { |group,id| spec.dig("components",group,id) }
    assert_equal 2,execute("discover","--schemas")[0]
    readonly_spec=execute("discover","compras/borradores","--schemas","--mine",env:@env.merge("ANAQUEL_API_KEY"=>read_key))[1].first
    assert_nil readonly_spec.dig("paths","/compras/borradores","post")
    assert_nil readonly_spec.dig("components","parameters","Idempotencia")

    live_schema=File.binread(File.expand_path("../docs/openapi.json",__dir__))
    InProcess.script=->(uri,_){[200,uri.path.end_with?("/openapi.json") ? live_schema : '{"role":"caja","agente":true,"alcance":"lectura_escritura"}',nil]}
    cashier=execute("discover","--mine")[1].first.fetch("operaciones")
    refute cashier.any? { |o| o["ruta"]=="/compras/borradores" && o["metodo"]=="POST" }
    assert cashier.any? { |o| o["ruta"]=="/ventas" && o["metodo"]=="POST" }
  end

  def test_find_returns_compact_authorized_operation_matches_and_dates
    code,docs=execute("find","best selling book yesterday","--param","limit=3")
    assert_equal 0,code
    assert_equal [["GET","/api/v1/operaciones",nil,nil]],InProcess.calls
    info=docs.first
    assert_equal Date.iso8601(info.fetch("fecha_local")).prev_day.iso8601,info.fetch("ayer")
    assert_nil info["cobertura_historica"]
    assert_operator info.fetch("operaciones").length,:<=,3
    ranking=info.fetch("operaciones").find { |op| op["ruta"]=="/informes/ventas/articulos/ranking" }
    assert ranking
    assert_includes ranking.fetch("parametros").find { |p| p["name"]=="dimension" }.fetch("enum"),"titulo"
    read_key=@owner.create({"nombre"=>"Solo lectura en find","alcance"=>"lectura"},SecureRandom.uuid).fetch("clave")
    response=execute("find","borrador compra","--param","metodo=POST",env:@env.merge("ANAQUEL_API_KEY"=>read_key))[1].first
    assert_equal [],response.fetch("operaciones")
  end

  def test_batch_only_reads_validated_routes_and_keeps_independent_results
    sample=[
      {"ruta"=>"/catalogo/producto","parametros"=>{"id"=>"B000"}},
      {"ruta"=>"/cuenta/claves"},
      {"ruta"=>"/catalogo/producto","parametros"=>{"id"=>"B001"}}
    ]
    code,docs=execute("batch",stdin:JSON.generate(sample))
    assert_equal 3,code
    assert_equal [0,1,2],docs.map { |doc| doc.fetch("indice") }
    assert_equal ["B000",403,"B001"],[docs[0].dig("resultado","id"),docs[1]["http"],docs[2].dig("resultado","id")]
    assert_equal ["GET"],InProcess.calls.map(&:first).uniq
    InProcess.calls.clear
    sample.last["ruta"]="https://other.invalid/api/v1/catalogo"
    assert_equal 2,execute("batch",stdin:JSON.generate(sample))[0]
    assert_empty InProcess.calls
  end

  def test_explicit_and_boolean_cursors_keep_entire_pages
    spec=File.binread(File.expand_path("../docs/openapi.json",__dir__))
    InProcess.script=->(uri,_method) do
      next [200,spec,nil] if uri.path.end_with?("/openapi.json")
      offset=URI.decode_www_form(uri.query.to_s).to_h.fetch("offset").to_i
      next_offset=(offset==7 ? 31 : nil)
      [200,JSON.generate({"filas"=>[1,2],"siguiente"=>next_offset}),nil]
    end
    pages=execute("list","proveedores/pedidos","--all","--param","offset=7")[1]
    assert_equal [[7,31],[31,nil]],pages.map { |p| p.values_at("offset","siguiente") }
    InProcess.script=->(uri,_method) do
      next [200,spec,nil] if uri.path.end_with?("/openapi.json")
      first=URI.decode_www_form(uri.query).to_h.fetch("offset")=="0"
      [200,JSON.generate({"diario"=>Array.new(12),"filas"=>first ? [1,2] : [3],"siguiente"=>first}),nil]
    end
    pages=execute("list","informes/ventas/articulos","--all")[1]
    assert_equal [0,2],pages.map { |p| p["offset"] }
    assert_equal 12,pages.last["resultado"]["diario"].size
    InProcess.script=->(uri,_m){[200,uri.path.end_with?("/openapi.json") ? spec : '{"siguiente":0,"filas":[]}',nil]}
    assert_equal 5,execute("list","proveedores/pedidos","--all")[0]
  end

  def test_credentials_origins_redirects_and_errors
    %w[http://example.invalid https://user:secret@example.invalid http://128.0.0.1 http://127.0.0.256 https://foo.example/other https://foo.example?url=bar].each do |url|
      assert_equal 2,execute("whoami",env:@env.merge("ANAQUEL_API_URL"=>url))[0]
    end
    %w[https://other.example/sesion //other.example/a ../sesion a/../sesion %2f%2fother.example x?u=1].each do |path|
      assert_equal 2,execute("get",path)[0]
    end
    assert_empty InProcess.calls
    InProcess.script=->(_uri,_method){[302,"",nil]}
    assert_equal 5,execute("whoami")[0]
    assert_equal 1,InProcess.calls.size
    InProcess.script=->(_u,_m){[403,JSON.generate("error"=>"Ecó "+@token),nil]}
    assert_equal [3,[{"error"=>"Ecó [oculto]","http"=>403}]],execute("whoami").values_at(0,2)
    InProcess.script=->(_uri,_method){[200,"<html>",nil]}
    assert_equal 5,execute("whoami")[0]
    assert_equal 2,execute("search","texto","--param","")[0]
  end

  def test_agent_cost_review_can_recover_and_reports_a_stale_revision
    path="/catalogo/costo"
    assert_equal 20,execute("get",path,"--param","articulo=B001")[1].first.fetch("costo")
    body={"articulo"=>"B001","revision"=>0,"anterior"=>20,"costo"=>34,"referencia"=>"Remisión del ensayo"}
    InProcess.interrupt=true
    status,documents=execute("write",path,"--key",SecureRandom.uuid,stdin:JSON.generate(body))
    assert_equal 0,status
    assert_equal [1,34],documents.first.values_at("revision","costo")
    assert_equal 1,documents.first.fetch("historial").size
    status,_,errors=execute("write",path,"--key",SecureRandom.uuid,stdin:JSON.generate(body.merge("costo"=>36)))
    assert_equal 6,status
    assert_equal true,errors.first.fetch("costo_modificado")
  end

  def test_accounting_agent_pages_native_tickets_and_reads_month
    @db.rows("INSERT INTO shifts(id,cashier,location,opened,closed,opening,counted) VALUES('s','Caja ficticia','Ensayo','2026-11-27T15:00:00Z','2026-11-27T22:00:00Z',0,5100)")
    51.times do |i|
      id="00000000-0000-4000-8000-%012d"%i
      @db.rows("INSERT INTO sales VALUES(?,'s','2026-11-27T15:30:00Z',100)",id)
      @db.rows("INSERT INTO sale_lines VALUES(?,'B001','Libro de ensayo','B001',100,20,1)",id)
      @db.rows("INSERT INTO payments VALUES(?,'efectivo',100)",id)
    end
    token=@owner.create({"nombre"=>"Lectura de cierres","alcance"=>"lectura"},SecureRandom.uuid).fetch("clave")
    env=@env.merge("ANAQUEL_API_KEY"=>token)
    path="/facturacion/global/diario"
    status,docs,_=execute("discover",path,"--schemas","--mine",env:env)
    assert_equal 0,status
    assert docs.first.fetch("components").fetch("schemas").key?("FilaRevisionGlobal")
    assert_equal 51,execute("get","/facturacion/global/mes","--param","mes=2026-11",env:env)[1].first.dig("totales","ventas")
    status,pages,_=execute("list",path,"--param","dia=2026-11-27","--param","grupo=candidatos","--all",env:env)
    assert_equal 0,status
    assert_equal [50,1],pages.map{|page|page.dig("resultado","filas").size}
    ids=pages.flat_map{|page|page.dig("resultado","filas").map{|row|row.fetch("folio")}}
    assert_equal 51,ids.uniq.size
    pages.each{|page|assert_equal 5100,page.dig("resultado","resumen","candidatos","efectivo_centavos")}
    assert_equal 0,@db.one("SELECT COUNT(*) AS n FROM invoice_requests").fetch("n")
  end

  def test_terminal_reconciliation_reads_every_page_without_transmitting_vouchers
    @db.rows("INSERT INTO shifts VALUES('s','Caja','Ensayo','2026-11-20T10:00Z',1000,'2026-11-20T18:00Z',1260)")
    [["s1","0005",500],["s2","DUP",300],["s3","DUP",400],["s4",nil,150],["s5","M",250],["s6","A-9",800]].each do |id,ref,card|
      @db.rows("INSERT INTO sales VALUES(?,'s','2026-11-20T12:00Z',?)",id,card+(id=="s1" ? 200 : 0))
      @db.rows("INSERT INTO payments VALUES(?,'tarjeta',?)",id,card)
      @db.rows("INSERT INTO sale_terminal_refs(sale,referencia) VALUES(?,?)",id,ref) if ref
    end
    @db.rows("INSERT INTO payments VALUES('s1','efectivo',200)")
    @db.rows("INSERT INTO refunds VALUES('r','s','s1','B001',1,500,'2026-11-20T13:00Z','Prueba')")
    @db.rows("INSERT INTO refund_payments VALUES('r','tarjeta',500)")
    @db.rows("INSERT INTO refund_terminal_refs(refund,referencia) VALUES('r','0005')")
    51.times{|i|@db.rows("INSERT INTO cash_entries VALUES(?,'s','2026-11-20T12:00Z','Caja','Prueba',1)","c"+i.to_s)}
    @db.rows("INSERT INTO shift_terminal_batches VALUES('s',1901,1900,1,'L001')")
    file=File.join(@dir,"comprobantes.csv")
    File.binwrite(file,"\uFEFFimporte;folio;tipo\r\n5.00;0005;cobro\r\n\r\n5.0;0005;devolucion\r\n3;DUP;cobro\r\n4;DUP;cobro\r\n2.75;M;cobro\r\n1;a-9;cobro")
    key=@owner.create({"nombre"=>"Cotejo","alcance"=>"lectura"},SecureRandom.uuid).fetch("clave")
    code,docs,err=execute("reconcile-terminal","s","--file",file,env:@env.merge("ANAQUEL_API_KEY"=>key))
    assert_equal 0,code,err.inspect
    report=docs.fetch(0)
    assert_equal ["s",58,2,5,-825],report.values_at("turno","apuntes","coincidencias","incidencias","diferencia")
    assert_equal [1575,500,1075],report["terminal"].values_at("cobros","devoluciones","neto")
    assert_equal [2400,500,1900],report["anaquel"].values_at("cobros","devoluciones","neto")
    assert_equal "con_diferencias",report.dig("control","estado")
    assert_equal [1251,1260,9],report.dig("control","caja").values_at("esperado","contado","diferencia")
    assert_equal [1075,1900,1901,"L001",-825,-826,1],report.dig("control","tarjeta").values_at("csv","anaquel","reportado","referencia_lote","csv_menos_anaquel","csv_menos_reportado","reportado_menos_anaquel")
    assert_equal [1,1,1,1,1,2],report.dig("control","casos").values_at(*AnaquelCLI::TerminalReconciliation::STATES)
    duprow=report["filas"].first
    assert_equal ["duplicado",2,2,700,700],duprow.values_at("estado","operaciones_terminal","operaciones_anaquel","terminal","anaquel")
    assert_equal [[5,300],[6,400]],duprow["partidas_terminal"].map{|r|r.values_at("linea","centavos")}
    assert_equal [["s2",300],["s3",400]],duprow["partidas_anaquel"].map{|r|r.values_at("folio","centavos")}
    refund=report["filas"].find{|row|row["tipo"]=="devolucion"}
    assert_equal ["0005",[-500],[-500],4],[refund["folio"],refund["partidas_terminal"].map{|r|r["centavos"]},refund["partidas_anaquel"].map{|r|r["centavos"]},refund["partidas_terminal"].first["linea"]]
    assert_equal Array.new(2){["GET","/api/v1/informes/fuentes/turno",nil,nil]},InProcess.calls
  end

  def test_terminal_reconciliation_zero_missing_authentication_and_closed_shift
    @db.rows("INSERT INTO shifts VALUES('s','Caja','Ensayo','2026-11-20T10:00Z',0,'2026-11-20T18:00Z',0)")
    file=File.join(@dir,"cero.csv");File.write(file,"folio,tipo,importe\n")
    run=->(*extra){execute("reconcile-terminal","s","--file",file,*extra)}
    result=run.call[1].first
    assert_equal "sin_corte",result.dig("control","estado")
    assert_nil result.dig("control","tarjeta","reportado")
    assert_equal 0,result.dig("control","caja","contado")
    @db.rows("INSERT INTO shift_terminal_batches VALUES('s',0,0,0,NULL)")
    result=run.call[1].first
    assert_equal ["cuadrado",0], [result.dig("control","estado"),result.dig("control","tarjeta","reportado")]
    @db.rows("UPDATE shifts SET counted=NULL WHERE id='s'")
    assert_equal [5,[]],run.call.first(2)
    @db.rows("UPDATE shifts SET counted=0 WHERE id='s'")
    @db.rows("UPDATE shifts SET location='Otra' WHERE id='s'")
    assert_equal [6,409],run.call.then{|code,_,err|[code,err.first["http"]]}
    @db.rows("UPDATE shifts SET location='Ensayo',closed=NULL,counted=NULL WHERE id='s'")
    assert_equal 6,run.call.first
    @db.rows("UPDATE shifts SET closed='2026-11-20T18:00Z',counted=0 WHERE id='s'")
    cashier=SecureRandom.hex;clerk=SecureRandom.hex
    clerk_digest=Digest::SHA256.hexdigest(clerk)
    accountant={"role"=>"contabilidad","operator"=>"Cuenta","location"=>"Ensayo"}
    InProcess.app=App.new(File.join(@dir,"cli.sqlite"),{Digest::SHA256.hexdigest(cashier)=>{"role"=>"caja","operator"=>"Caja","location"=>"Ensayo"},
      clerk_digest=>accountant})
    key=AgentKeys.new(@db,clerk_digest,accountant).create({"nombre"=>"Cotejo contable","alcance"=>"lectura"},SecureRandom.uuid).fetch("clave")
    result=execute("reconcile-terminal","s","--file",file,env:@env.merge("ANAQUEL_API_KEY"=>key))
    assert_equal [0,"cuadrado"],[result.first,result[1].first.dig("control","estado")]
    res=execute("reconcile-terminal","s","--file",file,env:@env.merge("ANAQUEL_API_KEY"=>cashier))
    assert_equal [3,403],[res.first,res.last.first["http"]]
  end

  def test_terminal_reconciliation_refuses_private_columns_and_inconsistent_pages
    file=File.join(@dir,"test.csv")
    args=["reconcile-terminal","s","--file",file]
    ["folio,tipo,importe,cuenta\nA,cobro,1,X","folio,tipo,importe\n1234-5678-9012-3456,cobro,1",
     "folio,tipo,importe\nA,cobro,12.001","folio,tipo,importe\n A,cobro,2", "folio,tipo,importe\nA,devolucion,-2"].each do |csv|
      File.write(file,csv)
      code,docs,errors=execute(*args)
      assert_equal [2,[]],[code,docs]
      refute_includes errors.to_s,"1234"
    end
    assert_empty InProcess.calls
    File.write(file,"folio,tipo,importe\n")
    page={"turno"=>{"id"=>"s","closed"=>"2026-11-20","opening"=>0,"counted"=>0},"esperado"=>0,"diferencia"=>0,"pagos"=>{},
      "devoluciones"=>{},"movimientos_efectivo"=>0,"terminal"=>nil,"seleccion"=>{"apuntes"=>0,"efectivo"=>0,"tarjeta"=>0},
      "movimientos"=>[],"siguiente"=>nil}
    [page.merge("siguiente"=>50),page.merge("seleccion"=>{"apuntes"=>1,"efectivo"=>0,"tarjeta"=>0}),
     page.merge("esperado"=>1),page.merge("terminal"=>{"esperado"=>1,"reportado"=>1,"diferencia"=>0})].each do |corrupt|
      InProcess.script=->(_uri,_method){[200,JSON.generate(corrupt),nil]}
      code,docs,_=execute(*args)
      assert_equal [5,[]],[code,docs]
    end
    first=page.merge("siguiente"=>50,"seleccion"=>page["seleccion"].merge("apuntes"=>51),
      "movimientos"=>Array.new(50){|i|{"tipo"=>"venta","folio"=>"s"+i.to_s,"efectivo"=>0,"tarjeta"=>0}})
    last=first.merge("siguiente"=>nil,"movimientos"=>[{"tipo"=>"venta","folio"=>"otra","efectivo"=>0,"tarjeta"=>0}])
    [last.merge("movimientos"=>[first["movimientos"].last]),last.merge("seleccion"=>last["seleccion"].merge("apuntes"=>50)),
     last.merge("terminal"=>{"esperado"=>0,"reportado"=>0,"diferencia"=>0})].each do |bad|
      InProcess.script=->(uri,method){
        assert_equal "GET",method
        assert_equal %w[direccion id offset ordenar pago],URI.decode_www_form(uri.query).to_h.keys.sort
        [200,JSON.generate(URI.decode_www_form(uri.query).to_h.fetch("offset")=="0" ? first : bad),nil]
      }
      assert_equal [5,[]],execute(*args).first(2)
    end
  end

  def test_invoice_download_saves_only_complete_private_bytes
    folio=SecureRandom.uuid
    bytes=%(<?xml version="1.0" encoding="ISO-8859-1"?>\r\n<Acuse>cancelaci\xF3n</Acuse>\r\n).b
    headers={"content-type"=>"application/xml; charset=ISO-8859-1","content-digest"=>"sha-256=:"+Digest::SHA256.base64digest(bytes)+":"}
    target=File.join(@dir,"archivo fiscal.xml")
    args=["invoice-download",folio.upcase,"acuse","--output",target]
    attempts=0
    InProcess.script=->(uri,method){
      assert_equal ["GET","/api/v1/facturacion/solicitudes/#{folio}/acuse"],[method,uri.path]
      attempts+=1
      attempts==1 ? [503,'{}',nil,{}] : [200,bytes,nil,headers]
    }
    assert_equal [0,[{"bytes"=>bytes.bytesize,"sha256"=>Digest::SHA256.hexdigest(bytes)}],[]],execute(*args)
    assert_equal 2,attempts
    assert_equal bytes,File.binread(target)
    assert_equal 0600,File.stat(target).mode & 0777
    assert_equal 2,execute(*args)[0]
    assert_equal 2,attempts
    assert_equal bytes,File.binread(target)
    File.unlink(target)
    # The destination can appear after the existence check while the GET is in progress.
    InProcess.script=->(_uri,_method){File.binwrite(target,"otra descarga");[200,bytes,nil,headers]}
    assert_equal 2,execute(*args)[0]
    assert_equal "otra descarga",File.binread(target)
    File.unlink(target)
    File.symlink("archivo-inexistente",target)
    assert_equal 2,execute(*args)[0]
    assert File.symlink?(target)
    File.unlink(target)
    [[200,bytes,nil,headers.merge("content-digest"=>"sha-256=:incorrecto:")],
     [200,"<html></html>",nil,{"content-type"=>"text/html"}],
     [206,bytes,nil,headers],[200,"",nil,headers],[403,'{"error":"Sin acceso"}',nil,{}]].each do |reply|
      InProcess.script=->(_u,_m){reply}
      assert_operator execute(*args)[0],:>,0
      refute File.exist?(target)
    end
    credit="<cfdi:Comprobante TipoDeComprobante='E'/>".b
    InProcess.script=->(uri,method){
      assert_equal ["GET","/api/v1/facturacion/notas-credito/#{folio}/xml"],[method,uri.path]
      [200,credit,nil,{"content-type"=>"application/xml","content-digest"=>"sha-256=:"+Digest::SHA256.base64digest(credit)+":"}]
    }
    assert_equal 0,execute("invoice-download",folio.upcase,"nota","--output",target)[0]
    assert_equal credit,File.binread(target)
    assert_equal 0600,File.stat(target).mode & 0777
    assert_empty Dir.glob(File.join(@dir,".anaquel-xml-*"))
    assert_equal 2,execute("invoice-download",folio,"xml")[0]
    assert_equal 2,execute("invoice-download",folio,"impresion","--output",target)[0]
    assert_equal 2,execute("invoice-download","../foo","acuse","--output",target)[0]
  end

  def test_real_loopback_process_when_requested
    return unless HTTP
    server=WEBrick::HTTPServer.new(BindAddress:"127.0.0.1",Port:0,Logger:WEBrick::Log.new(File::NULL),AccessLog:[])
    server.mount_proc("/") { |req,res| InProcess.app.call(req,res) }
    thread=Thread.new { server.start }
    env=@env.merge("ANAQUEL_API_URL"=>"http://127.0.0.1:"+server.listeners.first.addr[1].to_s)
    ["whoami", "product B003", "list catalogo --all", "purchase-draft --key cli_http_draft_1 --line B003=1"].each do |command|
      out,err,status=Open3.capture3(env,RbConfig.ruby,EXE,*command.split)
      assert status.success?,err
      assert !err.include?(@token) && !out.include?(@token)
      assert out.lines.all? { |line| JSON.parse(line) }
    end
  ensure
    server.shutdown if server
    thread.join if thread
  end
end
