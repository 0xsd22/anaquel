# Two tills use separate connections to one temporary, socket-only PostgreSQL cluster.
require_relative "../bin/ensayo_postgres"
require_relative "archivo_devoluciones_api"

class ArchivedReturnConcurrency < PostgresRehearsal
  def parallel(staff)
    ready=Queue.new; start=Queue.new
    work=staff.map do |actor|
      Thread.new do
        db=Database.new(@target)
        begin
          ready<<true;start.pop
          yield Store.new(db,actor)
        rescue Invalid => e
          e
        ensure
          db.close
        end
      end
    end
    staff.size.times{ready.pop};staff.size.times{start<<true}
    work.map(&:value)
  end

  def scenario
    db=Database.new(@target);db.setup;ArchivedReturnFixture.seed(db,"Anaquel")
    actors=%w[A B].map{|op|{"operator"=>op,"role"=>"caja","location"=>"Anaquel"}}
    request={"folio"=>"1042","albaran"=>"501","dia"=>"2025-06-10"}
    shifts=actors.to_h do |actor|
      store=Store.new(db,actor)
      [store.operator,store.write("turnos/abrir",SecureRandom.uuid,{"opening"=>0}).dig("turno","id")]
    end
    request["corte_id"]=Store.new(db,actors.first).historical_register_ticket(request,0).fetch("corte_id")
    request.merge!("motivo"=>"Revisión del ejemplar","partidas"=>[{"linea"=>1,"cantidad"=>2}])
    bodies=shifts.to_h{|op,shift|[op,request.merge("intento"=>SecureRandom.uuid,"turno"=>shift)]}
    results=parallel(actors){|s|s.write(ArchivedReturnReviews::CREATE_ARCHIVED_REVIEW,SecureRandom.uuid,bodies.fetch(s.operator))}
    saved=results.grep(Hash)
    check(saved.size==1 && results.grep(Invalid).size==1,"sólo una solicitud de dos unidades cuando hay tres")
    c=saved.first;winner=actors.find{|a|a["operator"]==c["operador"]}
    retries=parallel([winner,winner]){|s|s.write(ArchivedReturnReviews::CREATE_ARCHIVED_REVIEW,SecureRandom.uuid,bodies.fetch(s.operator))}
    check(retries==[c,c],"dos reintentos con claves nuevas conservan un caso")
    office=%w[gerencia contabilidad].map{|role|{"role"=>role,"location"=>"Anaquel","operator"=>role}}
    decisions=parallel(office){|s|s.write(ArchivedReturnReviews::RESOLVE_ARCHIVED_REVIEW,SecureRandom.uuid,{"id"=>c["id"],"revision"=>1,"estado"=>s.role=="gerencia" ? "rechazada" : "resuelta","referencia"=>"Control ficticio"})}
    check(decisions.grep(Hash).size==1 && decisions.grep(Invalid).size==1,"un solo dictamen desde la misma revisión")
    check(db.one("SELECT count(*) AS n FROM archived_return_cases")["n"]==1 && db.one("SELECT count(*) AS n FROM archived_return_decisions")["n"]==1,"historial sin duplicados")
    check(db.one("SELECT count(*) AS n FROM movements")["n"]==0 && db.one("SELECT count(*) AS n FROM refunds")["n"]==0,"sin movimientos de dinero o almacén")
  ensure
    db.close if db
  end

  def exercise
    pg("initdb","-D",@cluster,"--auth-local=trust","--auth-host=reject","--encoding=UTF8","--locale=C","--username",@user)
    File.open(File.join(@cluster,"postgresql.conf"),"a"){|f|f.puts "listen_addresses = ''","unix_socket_directories = '#{@socket.gsub("'","''")}'","unix_socket_permissions = 0700","port = "+@env.fetch("PGPORT")}
    pg("pg_ctl","-D",@cluster,"-l",@tmp_log,"-w","start")
    begin
      pg("createdb","archivo_devoluciones_prueba")
      @target=uri_for("archivo_devoluciones_prueba")
      scenario
    ensure
      pg("pg_ctl","-D",@cluster,"-m","fast","-w","stop")
    end
    puts "PostgreSQL temporal: dos cajas y dos revisores simultáneos; saldo, resolución y reintentos comprobados."
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-revision-",File.realpath("/tmp")){|dir|ArchivedReturnConcurrency.new(dir).exercise}
end
