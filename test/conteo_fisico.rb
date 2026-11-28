require "tmpdir"
require "timeout"
require "stringio"
require_relative "../app"

class PhysicalCountProof
  ACTION="inventario/documentos"
  def initialize(url)
    @url=url
    @db=Database.new(url)
    @db.setup
    @actor=actor
  end
  def actor(location="Sucursal",role="almacen",db=@db)
    Store.new(db,{"operator"=>"Andrea","role"=>role,"location"=>location})
  end
  def check(ok,label)
    raise "Cotejo de conteo fallido: "+label unless ok
  end
  def rejects(error)
    begin
      yield
    rescue error => e
      return e
    end
    raise "Se aceptó una operación que debía rechazarse"
  end
  def count_lines(*rows)
    {"kind"=>"conteo","reason"=>"Verificación de estante","reference"=>"C-01",
     "lines"=>rows.map{|book,expected,counted|{"book"=>book,"expected"=>expected,"quantity"=>counted}}}
  end
  def post(data,key=SecureRandom.uuid,store=@actor)
    store.write(ACTION,key,data)
  end
  def balance(id)
    @db.one("SELECT quantity FROM stock WHERE location='Sucursal' AND book=?",id)&.fetch("quantity")
  end
  def written
    %w[stock_documents stock_count_lines movements requests audit_events].map{|name|@db.one("SELECT COUNT(*) AS n FROM "+name).fetch("n")}
  end
  def basics
    %w[a b c d e f g h j k].each{|id|@db.rows("INSERT INTO books VALUES(?,NULL,?,?, 'Ensayo',100,NULL)",id,id,"Artículo "+id)}
    post({"kind"=>"recepcion","reference"=>"Compra prueba","reason"=>"Ingreso","lines"=>[{"book"=>"a","quantity"=>4},{"book"=>"b","quantity"=>3},{"book"=>"f","quantity"=>5}]})
    @db.rows("INSERT INTO stock VALUES('d','Sucursal',-3)")
    @db.rows("INSERT INTO movements VALUES('inicio-d','d','Sucursal',-3,'apertura','ensayo','Origen','2025-01-01T00:00:00Z')")
    seed=count_lines(["d",-3,0],["c",0,0],["b",3,5],["a",4,4])
    idempotency=SecureRandom.uuid
    saved=post(seed,idempotency)
    doc=saved.fetch("id"); initial=written
    check(written[1]==4,"una observación por artículo")
    count=@actor.inventory_document(doc,0)
    rows=count.fetch("movimientos")
    check(rows.map{|x|x.values_at("book","expected","counted","delta")}==[["a",4,4,0],["b",3,5,2],["c",0,0,0],["d",-3,0,3]],"positivo, cero, faltaba saldo y apertura en déficit")
    check(rows.all?{|r|r["operator"]=="Andrea" && r["reference"]=="C-01" && r["location"]=="Sucursal"},"identidad por partida")
    check(count==@actor.inventory_document(saved.fetch("movimiento_documentado"),0),"mismo comprobante desde movimiento y folio")
    check(actor("Sucursal","contabilidad").inventory_document(doc,0)==count,"lectura contable")
    rejects(Invalid){actor("Otra").inventory_document(doc,0)}
    rejects(Forbidden){actor("Sucursal","caja").inventory_document(doc,0)}
    check(post(seed,idempotency)==saved && written==initial,"misma respuesta al recuperar un envío")
    rejects(Forbidden){post(seed,idempotency,actor("Otra"))}
    rejects(Forbidden){post(seed,idempotency,actor("Sucursal","contabilidad"))}
    rejects(Invalid){post(count_lines(["b",3,4]),idempotency)}
    post(count_lines(["b",5,6]))
    check(@actor.inventory_document(doc,0)==count,"comprobante original aunque cambie el saldo")

    too_late=count_lines(["b",5,0],["a",3,9],["c",0,1])
    key=SecureRandom.uuid
    before=written
    stale=rejects(StockCountChanged){post(too_late,key)}
    check(stale.cambios==[{"book"=>"a","expected"=>3,"current"=>4},{"book"=>"b","expected"=>5,"current"=>6}],"todas las partidas obsoletas en orden")
    check(written==before && balance("c")==0,"conflicto sin escritura parcial ni clave consumida")
    post(count_lines(["b",6,6],["a",4,4],["c",0,1]),key)
    check(balance("c")==1 && balance("e").nil?,"corrección con la misma clave; artículo omitido intacto")

    # Replay a persisted response from before the additive table existed.
    old_body=count_lines(["j",2,1]);old_key=SecureRandom.uuid;old={"id"=>"legacy-count","tipo"=>"conteo","referencia"=>"C-01"}
    @db.rows("INSERT INTO stock_documents VALUES('legacy-count','Andrea','2025-01-01T00:00:00Z','Sucursal','conteo','C-01','Antiguo')")
    @db.rows("INSERT INTO movements VALUES('legacy-move','j','Sucursal',-1,'conteo','legacy-count','Andrea','2025-01-01T00:00:00Z')")
    @db.rows("INSERT INTO requests(operator,request_key,digest,response) VALUES(?,?,?,?)","Andrea",old_key,Digest::SHA256.hexdigest(JSON.generate([ACTION,old_body])),JSON.generate(old))
    legacy=@actor.inventory_document("legacy-count",0)
    check(legacy["movimientos"].first.values_at("expected","counted","delta")==[nil,nil,-1],"conteo antiguo no reconstruye valores")
    check(post(old_body,old_key)==old,"reintentar una respuesta antigua mantiene el contrato")
    rejects(Forbidden){post(old_body,old_key,actor("Otra"))}
  end
  def commitments
    manager=actor("Sucursal","gerencia")
    hold=manager.write("apartados",SecureRandom.uuid,{"customer_ref"=>"Prueba","expires_at"=>(Time.now+3600).utc.iso8601,
      "lines"=>[{"book"=>"a","quantity"=>3}]})
    before=written
    rejects(Invalid){post(count_lines(["c",1,9],["a",4,2]))}
    check(written==before && balance("c")==1 && balance("a")==4,"apartado activo protege todo el documento")
    manager.write("apartados/liberar",SecureRandom.uuid,{"hold"=>hold["id"]})
    lot=@actor.write("consignaciones/recibir",SecureRandom.uuid,{"book"=>"e","reference"=>"Lote","quantity"=>3,"unit_due"=>1,"supplier"=>"Prueba"})
    before=written
    rejects(Invalid){post(count_lines(["c",1,9],["e",3,2]))}
    check(written==before && @actor.lot_detail(lot["id"])["on_hand"]==3,"lote intacto")
    revision=@actor.ownership_info(@actor.ownership_for(["f"]).first).fetch("revision")
    @actor.write("inventario/propiedad/revisar",SecureRandom.uuid,{"articulo"=>"f","revision"=>revision,"consignacion"=>4,"firme"=>1,"referencia"=>"Revisión prueba"})
    rejects(Invalid){post(count_lines(["f",5,3]))}
    check(post(count_lines(["f",5,4]))["id"] && balance("f")==4,"respeta consignación atribuida y permite contar hasta el límite")
  end
  def movement_baselines
    %w[edicion-1 edicion-2].each{|id|@db.rows("INSERT INTO books(id,code,title,author,price) VALUES(?,?,?,?,?)",id,id,id,"Ensayo",100)}
    counts=%w[physical_quantity revision_movimientos]
    read=->(id){@actor.catalog_product(id,count:true).values_at(*counts)}
    scan=->(id){@actor.supplier_scan_candidates(id,count:true).fetch("candidatos").first.values_at(*counts)}
    post({"kind"=>"recepcion","reference"=>"Lecturas","reason"=>"Recepción","lines"=>[{"book"=>"edicion-1","quantity"=>3}]})
    check(scan.call("edicion-1")==[3,1] && read.call("edicion-1")==[3,1],"catálogo y escáner coinciden en saldo y revisión")
    check(scan.call("edicion-2")==[0,0] && read.call("edicion-2")==[0,0],"artículo sin movimientos")
    check(!@actor.catalog_product("edicion-1").key?("revision_movimientos") && !@actor.supplier_scan_candidates("edicion-1").fetch("candidatos").first.key?("revision_movimientos"),"consultas ordinarias ligeras")
    rejects(Forbidden){actor("Sucursal","caja").catalog_product("edicion-1",count:true)}
    # Neither a counted zero difference nor another zone changes this shelf's revision.
    other=actor("Trastienda")
    post({"kind"=>"recepcion","reference"=>"Otra zona","reason"=>"Recepción","lines"=>[{"book"=>"edicion-1","quantity"=>2}]},SecureRandom.uuid,other)
    post(count_lines(["edicion-1",3,3]))
    check(read.call("edicion-1")==[3,1] && other.catalog_product("edicion-1",count:true).values_at(*counts)==[2,1],"zona de conteo y movimientos efectivos")
    body=count_lines(["edicion-1",3,2],["edicion-2",0,1])
    body.fetch("lines").each_with_index{|line,i|line["revision_movimientos"]=[1,0].fetch(i)}
    bad=Marshal.load(Marshal.dump(body))
    [nil,"1",-1,1.1,9_007_199_254_740_992].each do |v|
      bad.fetch("lines").first["revision_movimientos"]=v
      rejects(Invalid){post(bad)}
    end
    cash=actor("Sucursal","caja")
    sh=cash.write("turnos/abrir",SecureRandom.uuid,{"opening"=>0}).dig("turno","id")
    sale=cash.write("ventas",SecureRandom.uuid,{"shift"=>sh,"items"=>[{"book"=>"edicion-1","price"=>100,"quantity"=>1}],"payments"=>{"efectivo"=>100}})
    cash.write("devoluciones",SecureRandom.uuid,{"shift"=>sh,"sale"=>sale.fetch("id"),"book"=>"edicion-1","quantity"=>1,"reason"=>"Devolución de ensayo","payments"=>{"efectivo"=>100}})
    check(scan.call("edicion-1")==[3,3] && read.call("edicion-1")==[3,3],"la venta y su devolución conservan el saldo y avanzan la revisión")
    key=SecureRandom.uuid;before=written
    e=rejects(StockCountChanged){post(body,key)}
    check(e.cambios==[{"book"=>"edicion-1","expected"=>3,"current"=>3,"revision_movimientos"=>3}],"conflicto del artículo con movimiento compensado")
    check(before==written && balance("edicion-2").nil?,"la otra partida queda sin contabilizar")
    body.fetch("lines").first["revision_movimientos"]=3
    receipt=post(body,key)
    check(post(body,key)==receipt && scan.call("edicion-1")==[2,4] && read.call("edicion-2")==[1,1],"nuevo conteo y respuesta recuperada dejan un solo ajuste")
  end

  def read_during_movement
    # In PostgreSQL an independent receipt can commit between reading the
    # balance and the movement revision. Each response must use one snapshot.
    return unless @db.postgres
    reader=actor
    writer_db=Database.new(@url)
    writer=actor("Sucursal","almacen",writer_db)
    book="edicion-2"
    reader.define_singleton_method(:physical_movement_revisions) do |ids|
      writer.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reference"=>"Durante la lectura",
        "reason"=>"Prueba simultánea","lines"=>[{"book"=>book,"quantity"=>1}]})
      super(ids)
    end
    fields=%w[physical_quantity revision_movimientos]
    check(reader.catalog_product(book,count:true).values_at(*fields)==[1,1],"la ficha conserva el saldo y la revisión de una sola lectura")
    check(reader.supplier_scan_candidates(book,count:true).fetch("candidatos").first.values_at(*fields)==[2,2],
      "el escáner conserva el saldo y la revisión de una sola lectura")
    check(@actor.catalog_product(book,count:true).values_at(*fields)==[3,3],"una lectura posterior incluye las dos recepciones")
  ensure
    writer_db&.close
  end

  def late_failure
    key=SecureRandom.uuid
    body=count_lines(["g",0,2],["h",0,3])
    before=written
    @db.define_singleton_method(:rows) do |sql,*values|
      result=super(sql,*values)
      raise IOError,"fallo sintético tras la última escritura" if sql.start_with?("INSERT INTO stock_count_lines") && values[1]=="h"
      result
    end
    begin
      rejects(IOError){post(body,key)}
    ensure
      @db.singleton_class.send(:remove_method,:rows)
    end
    check(written==before && balance("g").nil? && balance("h").nil?,"revierte conteo, movimientos, saldos, auditoría y clave")
    post(body,key)
    check(balance("g")==2 && balance("h")==3,"reintento completo tras fallo tardío")
  end

  def competition
    jobs=[count_lines(["g",2,4],["h",3,6]),count_lines(["h",3,4],["g",2,8])]
    gate,release=IO.pipe
    workers=jobs.map do |body|
      reader,writer=IO.pipe
      pid=fork do
        reader.close;release.close
        conn=Database.new(@url)
        begin
          gate.read(1)
          actor("Sucursal","almacen",conn).write(ACTION,SecureRandom.uuid,body)
          writer.write("ok")
        rescue StockCountChanged => e
          writer.write("conflicto") if e.cambios.size==2
        ensure
          conn.close
          writer.close
        end
        exit! 0
      end
      writer.close
      [pid,reader]
    end
    gate.close;release.write("ab");release.close
    outcomes=Timeout.timeout(15){workers.map{|pid,reader|v=reader.read;reader.close;Process.wait(pid);v}}
    check(outcomes.sort==%w[conflicto ok] && [[4,6],[8,4]].include?([balance("g"),balance("h")]),"orden inverso sin bloqueo mutuo ni mezcla de dos conteos")
  end
  def pagination
    ids=(1..52).map{|i|"p%02d"%i}
    ids.each{|id|@db.rows("INSERT INTO books VALUES(?,NULL,?,?,'Ensayo',100,NULL)",id,id,id)}
    doc=post(count_lines(*ids.reverse.map{|id|[id,0,0]}))["id"]
    a,b=[0,50].map{|off|@actor.inventory_document(doc,off)}
    check(a["siguiente"]==50 && b["siguiente"].nil? && (a["movimientos"]+b["movimientos"]).map{|m|m["book"]}==ids,"todas las filas cero, incluso la segunda página")
  end

  def http_count(app,role,key,body,chunked:false)
    method="POST /api/v1/inventario/documentos HTTP/1.1\r\n"
    headers="Host: localhost\r\nAuthorization: Bearer #{role}\r\nContent-Type: application/json\r\nIdempotency-Key: #{key}\r\n"
    payload=if chunked
      "Transfer-Encoding: chunked\r\n\r\n#{body.bytesize.to_s(16)}\r\n"+body+"\r\n0\r\n\r\n"
    else
      "Content-Length: #{body.bytesize}\r\n\r\n"+body
    end
    request=WEBrick::HTTPRequest.new(WEBrick::Config::HTTP)
    request.parse(StringIO.new((method+headers+payload).b))
    reads=0
    request.define_singleton_method(:body){|&block| reads+=1; super(&block)}
    response=WEBrick::HTTPResponse.new(WEBrick::Config::HTTP)
    app.call(request,response)
    [response.status,JSON.parse(response.body),reads]
  end

  def full_document_http
    accounts=%w[caja almacen].to_h do |role|
      [Digest::SHA256.hexdigest(role),{"operator"=>"Andrea","role"=>role,"location"=>"Sucursal"}]
    end
    app=App.new(@url,accounts)
    ids=Array.new(500){SecureRandom.uuid}
    @db.transaction do
      ids.each{|id|@db.rows("INSERT INTO books VALUES(?,NULL,?,?,'Ensayo',100,NULL)",id,id,id)}
    end
    count=count_lines(*ids.map{|id|[id,0,0]})
    count.fetch("lines").each{|line|line["revision_movimientos"]=0}
    body=JSON.pretty_generate(count)
    key=SecureRandom.uuid
    check(body.bytesize>65_536,"el documento de 500 partidas supera el límite general")
    denied,_,reads=http_count(app,"caja",key,body)
    check(denied==403 && reads.zero?,"caja rechazada antes de leer las partidas")
    excess=" "*(512*1024+1)
    [false,true].each do |chunked|
      status,error,reads=http_count(app,"almacen",key,excess,chunked:chunked)
      check(status==409 && error["error"]=="Solicitud demasiado grande" && reads==(chunked ? 1 : 0),
        "límite de bytes con y sin tamaño declarado")
    end
    status,receipt,reads=http_count(app,"almacen",key,body)
    check(status==200 && reads==1,"almacén registra las 500 partidas con revisión")
    before=written
    check(@db.one("SELECT COUNT(*) AS n FROM stock_count_lines WHERE document=?",receipt.fetch("id")).fetch("n")==500,
      "documento completo al recuperar el comprobante")
    check(http_count(app,"almacen",key,body).first(2)==[200,receipt] && written==before,"un documento al reintentar el envío completo")
  end

  def run
    basics
    commitments
    movement_baselines
    read_during_movement
    late_failure
    competition
    pagination
    full_document_http
  ensure
    @db.close
  end
end

if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-conteo-",File.realpath(Dir.tmpdir)) do |dir|
    if ARGV==["--postgres"]
      require_relative "../bin/ensayo_postgres"
      pg=PostgresRehearsal.new(dir);cluster=File.join(dir,"cluster")
      pg.pg("initdb","-D",cluster,"--auth-local=trust","--auth-host=reject","--locale=C","--encoding=UTF8")
      File.open(File.join(cluster,"postgresql.conf"),"a"){|f|f.puts "listen_addresses=''","unix_socket_directories='#{File.join(dir,"socket")}'","unix_socket_permissions=0700","port=55439"}
      pg.pg("pg_ctl","-D",cluster,"-l",File.join(dir,"postgres.log"),"-w","start")
      begin
        pg.pg("createdb","conteo_sintetico")
        PhysicalCountProof.new(pg.uri_for("conteo_sintetico")).run
      ensure
        pg.pg("pg_ctl","-D",cluster,"-m","fast","-w","stop")
      end
    elsif ARGV.empty?
      PhysicalCountProof.new(File.join(dir,"conteo.sqlite")).run
    else
      abort "Uso: ruby test/conteo_fisico.rb [--postgres]"
    end
  end
  puts "Conteo multirenglón verificado: concurrencia, movimientos compensados, compromisos, reintentos y envío de 500 partidas."
end
