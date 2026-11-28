# Creates a private, disposable, local cluster containing exclusively the synthetic
# fixtures below. Requires the PostgreSQL tools on PATH or in PG_BINARY_DIR.
require "tmpdir"
require "fileutils"
require "open3"
require "rbconfig"
require "securerandom"
require "digest"
require "etc"
require "socket"
require "net/http"
require "uri"
require "json"
require "timeout"
require_relative "../migration/catalog"

class PostgresRehearsal
  def initialize(tmp)
    @tmp=tmp
    @bin=ENV.fetch("PG_BINARY_DIR","")
    @cluster=File.join(tmp,"cluster")
    @socket=File.join(tmp,"socket")
    Dir.mkdir(@socket,0700)
    @user=Etc.getpwuid.name
    @prefix="anaquel_ensayo"
    @env={"PGHOST"=>@socket,"PGPORT"=>"55439","PGUSER"=>@user,"PGDATABASE"=>"postgres",
          "PGPASSWORD"=>nil,"PGSERVICE"=>nil,"PGSERVICEFILE"=>nil,"PGOPTIONS"=>nil}
    @tokens=%w[caja_uno caja_dos].to_h { |name| [name,SecureRandom.hex(24)] }
    @actors=@tokens.to_h { |name,key| [Digest::SHA256.hexdigest(key),{"operator"=>name,"role"=>"caja","location"=>"Ensayo"}] }
    @tmp_log=File.join(tmp,"postgres.log")
  end

  def binary(name)
    @bin.empty? ? name : File.join(@bin,name)
  end
  def run(env,exe,*args)
    out,err,status=Open3.capture3(env,exe,*args)
    raise "Falló #{File.basename(exe)} (#{status.exitstatus}): #{err[0,1000]}" unless status.success?
    out
  end
  def pg(name,*args)
    run(@env,binary(name),*args)
  end
  def check(condition,label)
    raise "Comprobación fallida: #{label}" unless condition
  end
  def uri_for(name)
    # Explicit socket and port on every application connection also isolate
    # this run from clients that already have PG* environment defaults.
    "postgresql:///"+name+"?"+URI.encode_www_form("host"=>@socket,"port"=>@env["PGPORT"],"user"=>@user).gsub("+","%20")
  end
  def db_for(name)
    database=Database.new(uri_for(name))
    begin
      yield database
    ensure
      database.close
    end
  end
  def payload(shift)
    {"shift"=>shift,"items"=>[{"book"=>"0001","quantity"=>1,"price"=>12000}],
      "payments"=>{"efectivo"=>5000,"tarjeta"=>7000},"tarjeta_tipo"=>"debito"}
  end

  def serve(name)
    socket=TCPServer.new("127.0.0.1",0)
    port=socket.addr[1]
    socket.close
    env=@env.merge("BIND"=>"127.0.0.1","PORT"=>port.to_s,"DATABASE_URL"=>uri_for(name),
                   "ANAQUEL_ACTORES"=>JSON.generate(@actors))
    log=File.join(@tmp,name+".log")
    pid=Process.spawn(env,RbConfig.ruby,File.expand_path("../app.rb",__dir__),out:log,err:log)
    begin
      Timeout.timeout(20) do
        loop do
          raise "El servidor de ensayo terminó: #{File.read(log)[0,400]}" if Process.waitpid(pid,Process::WNOHANG)
          begin
            break if request(port,"/health")[0]==200
          rescue Errno::ECONNREFUSED
          end
          sleep 0.05
        end
      end
      yield port
    ensure
      begin
        Process.kill("TERM",pid)
        Process.waitpid(pid)
      rescue Errno::ESRCH, Errno::ECHILD
      end
    end
  end
  def request(port,path,actor=nil,body=nil,key=nil)
    http=Net::HTTP.new("127.0.0.1",port,nil)
    http.open_timeout=3
    http.read_timeout=15
    req=(body ? Net::HTTP::Post : Net::HTTP::Get).new(path)
    req["Authorization"]="Bearer "+@tokens.fetch(actor) if actor
    if body
      req["Content-Type"]="application/json"
      req["Idempotency-Key"]=key || SecureRandom.uuid
      req.body=JSON.generate(body)
    end
    res=http.start { |h| h.request(req) }
    [res.code.to_i,JSON.parse(res.body)]
  end
  def seed(name)
    books,stock=%w[libros.csv stock.csv].map { |s| File.join(@tmp,s) }
    File.write(books,"legacy_id,isbn,internal_code,title,author,price_cents,cost_cents\n0001,9780000000002,00007,Ensayo local,Autora ficticia,12000,4500\n")
    File.write(stock,"legacy_id,location,quantity\n0001,Ensayo,1\n")
    db_for(name) do |db|
      db.setup
      CatalogImport.new(db).run(books,stock)
    end
  end
  def fingerprint(name)
    db_for(name) do |db|
      db.rows("SELECT tablename FROM pg_tables WHERE schemaname='public' ORDER BY tablename").to_h do |row|
        table=row.fetch("tablename")
        identifier='"'+table.gsub('"','""')+'"'
        items=db.rows("SELECT row_to_json(t)::text AS value FROM "+identifier+" t ORDER BY row_to_json(t)::text COLLATE \"C\"").map { |r| r.fetch("value") }
        [table,[items.size,Digest::SHA256.hexdigest(JSON.generate(items))]]
      end
    end
  end

  def execute
    require "pg"
    require "webrick"
    version=pg("postgres","--version").strip
    pg("initdb","--pgdata",@cluster,"--auth-local=trust","--auth-host=reject","--encoding=UTF8","--locale=C","--username",@user)
    File.open(File.join(@cluster,"postgresql.conf"),"a") do |file|
      file.puts "listen_addresses = ''","unix_socket_directories = '#{@socket.gsub("'","''")}'","unix_socket_permissions = 0700","port = #{@env['PGPORT']}"
    end
    pg("pg_ctl","-D",@cluster,"-l",@tmp_log,"-w","start")
    begin
      source=@prefix
      restored=@prefix+"_restaurado"
      pg("createdb",source)
      seed(source)
      jobs=[]
      winner=nil
      serve(source) do |port|
        @tokens.each_key do |cashier|
          code,shift=request(port,"/api/v1/turnos/abrir",cashier,{"opening"=>20000})
          check(code==200,"apertura")
          jobs<<[cashier,payload(shift.fetch("turno").fetch("id")),SecureRandom.uuid]
        end
        ready,start=Queue.new,Queue.new
        threads=jobs.map do |actor,body,key|
          Thread.new do
            ready<<true
            start.pop
            request(port,"/api/v1/ventas",actor,body,key)
          end
        end
        threads.size.times { ready.pop }
        threads.size.times { start<<true }
        results=threads.map(&:value)
        check(results.map(&:first).sort==[200,409],"dos cajeros, última unidad")
        check(results.find { |code,_| code==409 }.last["error"]=="Existencias insuficientes","causa del rechazo")
        i=results.index { |code,_| code==200 }
        actor,body,key=jobs[i]
        ticket=results[i].last
        check(ticket["payments"].find{|p|p["method"]=="tarjeta"}.fetch("tarjeta_tipo")=="debito","débito en el ticket original")
        winner=[actor,body,key,ticket]
        code,repeat=request(port,"/api/v1/ventas",actor,body,key)
        check(code==200 && repeat==ticket,"reintento de venta confirmada")
        close={"shift"=>body.fetch("shift"),"counted"=>25000,"terminal_total"=>6900,"terminal_referencia"=>"LOTE-ENSAYO"}
        close_key=SecureRandom.uuid
        stale,conflict=request(port,"/api/v1/turnos/cerrar",actor,close.merge("expected_card"=>0),close_key)
        check(stale==409 && conflict["turno_modificado"]==true,"previsualización de terminal obsoleta")
        close.merge!("expected_cash"=>25000,"expected_card"=>7000)
        code,report=request(port,"/api/v1/turnos/cerrar",actor,close,close_key)
        check(code==200 && report["diferencia"]==0 && report["pagos"]=={"efectivo"=>5000,"tarjeta"=>7000},"arqueo")
        check(report["terminal"]=={"reportado"=>6900,"esperado"=>7000,"diferencia"=>-100,"referencia"=>"LOTE-ENSAYO"},"corte de terminal independiente del efectivo")
        check(request(port,"/api/v1/turnos/cerrar",actor,close,close_key)==[200,report],"reintento de cierre con terminal")
      end
      db_for(source) do |db|
        check(db.one("SELECT count(*) AS n FROM shift_terminal_batches WHERE diferencia=-100")["n"]==1,"un corte de terminal persistido")
        check(db.one("SELECT count(*) AS n FROM sales")["n"]==1,"una venta")
        check(db.one("SELECT count(*) AS n FROM sale_card_types WHERE tarjeta_tipo='debito'")["n"]==1,"una clasificación de débito")
        check(db.one("SELECT count(*) AS n FROM payments")["n"]==2,"dos partidas de pago")
        check(db.one("SELECT count(*) AS n FROM movements WHERE source_kind='venta'")["n"]==1,"una salida")
        check(db.one("SELECT quantity FROM stock WHERE book='0001' AND location='Ensayo'")["quantity"]==0,"saldo final")
      end
      before=fingerprint(source)
      backup=File.join(@tmp,"ensayo.dump")
      pg("pg_dump","--format=custom","--file",backup,source)
      pg("createdb",restored)
      pg("pg_restore","--exit-on-error","--single-transaction","--no-owner","--dbname",restored,backup)
      check(before==fingerprint(restored),"huellas y conteos de todas las tablas restauradas")
      serve(restored) do |port|
        actor,body,key,ticket=winner
        code,slip=request(port,"/api/v1/turnos/ultimo-cierre",actor)
        check(code==200 && slip.dig("turno","id")==body["shift"] && slip.dig("terminal","diferencia")==-100,"último cierre propio restaurado")
        check(request(port,"/api/v1/ventas/"+ticket["id"],actor)==[200,ticket],"ticket restaurado")
        check(request(port,"/api/v1/ventas",actor,body,key)==[200,ticket],"idempotencia tras restauración")
      end
      check(before==fingerprint(restored),"sin duplicados tras recuperación")
      compare_env={"ANAQUEL_CAJA_REFERENCIA_URL"=>uri_for(source),"ANAQUEL_CAJA_RECUPERADA_URL"=>uri_for(restored)}
      _,body,_,ticket=winner
      args=[RbConfig.ruby,File.expand_path("cotejar_turno_recuperado.rb",__dir__),"Ensayo",body.fetch("shift")]
      output=JSON.parse(run(compare_env,*args))
      check(output.fetch("coincide") && output.fetch("filas_referencia").fetch("payments")==2,"cotejador por folio en dos bases")
      # Introduce three independent discrepancies only in this disposable recovered database.
      db_for(restored) do |db|
        db.rows("UPDATE payments SET amount=amount+1 WHERE sale=? AND method='efectivo'",ticket.fetch("id"))
        db.rows("DELETE FROM sale_card_types WHERE sale=?",ticket.fetch("id"))
        db.rows("INSERT INTO cash_entries VALUES('RETIRO-ENSAYO',?,?,?,'Ensayo',-1)",body.fetch("shift"),Time.now.utc.iso8601,"Ensayo")
      end
      text,_,status=Open3.capture3(compare_env,*args)
      differences=JSON.parse(text).fetch("diferencias")
      check(status.exitstatus==2 && differences=={
        "payments"=>{"distintos"=>[[ticket.fetch("id"),"efectivo"]]},
        "sale_card_types"=>{"faltan"=>[[ticket.fetch("id")]]},
        "cash_entries"=>{"adicionales"=>[["RETIRO-ENSAYO"]]}
      },"clasificación exacta de tres diferencias en el destino desechable")
      puts JSON.pretty_generate(postgres:version,pg_gem:PG::VERSION,catalogo:"ficticio",peticiones_venta:[200,409],ventas:1,partidas_pago:2,salidas:1,diferencia_centavos:0,diferencia_terminal_centavos:-100,tablas_verificadas:before.size,copia_bytes:File.size(backup),restauracion:"huellas y tickets idénticos",diferencias_de_prueba_detectadas:3)
    ensure
      pg("pg_ctl","-D",@cluster,"-m","fast","-w","stop")
    end
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("c10pg-","/private/tmp") { |tmp| PostgresRehearsal.new(tmp).execute }
end
