# Exercises the actual WEBrick API on loopback and an isolated PostgreSQL.
# All catalog, publication, owners and delegated credentials here are synthetic.
require_relative "../bin/ensayo_postgres"

class OpeningReviewAgentHTTP < PostgresRehearsal
  DB_NAME="ensayo_revision_agentes"
  BRANCH="Sala de ensayo"
  OTHER="Segunda sala de ensayo"
  SNAPSHOT=Digest::SHA256.hexdigest("Apertura de consignación de prueba")
  ACTION="consignaciones/importadas/revision"
  REVIEW="/api/v1/"+ACTION
  KEYS="/api/v1/cuenta/claves"

  def initialize(tmp)
    super
    @checks=0
    @tokens={}
    @actors={}
    [["titular","almacen",BRANCH],["otra","almacen",OTHER],["caja","caja",BRANCH]].each do |key,role,branch|
      @tokens[key]=SecureRandom.hex(32)
      @actors[Digest::SHA256.hexdigest(@tokens.fetch(key))]={"operator"=>"Personal "+key,"location"=>branch,"role"=>role}
    end
  end

  def check(ok,message)
    super
    @checks+=1
  end

  def seed_source
    db_for(DB_NAME) do |db|
      db.setup
      db.rows("CREATE TABLE pilot_opening(singleton boolean PRIMARY KEY,snapshot text,center_code text)")
      db.rows("CREATE TABLE pilot_hist_publicacion(singleton boolean PRIMARY KEY,snapshot text,location text)")
      db.rows("CREATE TABLE pilot_hist_consignacion_publicacion(singleton boolean PRIMARY KEY,snapshot text,location text,controles jsonb,publicado timestamptz)")
      db.rows("CREATE TABLE pilot_catalog_basis(book text PRIMARY KEY,disponible bigint)")
      db.rows("CREATE TABLE pilot_hist_consignacion_lotes(snapshot text,lote integer,articulo bigint,codigo text,titulo text,pendientes bigint,PRIMARY KEY(snapshot,lote))")
      db.rows("INSERT INTO pilot_opening VALUES(TRUE,?,'10')",SNAPSHOT)
      db.rows("INSERT INTO pilot_hist_publicacion VALUES(TRUE,?,?)",SNAPSHOT,BRANCH)
      db.rows("INSERT INTO pilot_hist_consignacion_publicacion VALUES(TRUE,?,?,'{}',CURRENT_TIMESTAMP)",SNAPSHOT,BRANCH)
      db.rows("INSERT INTO pilot_catalog_basis VALUES('8',2)")
      db.rows("INSERT INTO pilot_hist_consignacion_lotes VALUES(?,1,8,'E8','Ensayo',5)",SNAPSHOT)
    end
  end

  def call_api(path,actor,expected,body=nil,key=nil)
    status,response=request(@port,path,actor,body,key)
    check(status==expected,"HTTP #{expected} para #{path.split('?').first}; se obtuvo #{status}")
    response
  end

  def delegate(owner,alias_name,scope)
    issued=call_api(KEYS,owner,200,{"nombre"=>"Ensayo "+alias_name,"alcance"=>scope})
    @tokens[alias_name]=issued.fetch("clave")
    session=call_api("/api/v1/sesion",alias_name,200)
    staff=@actors.fetch(Digest::SHA256.hexdigest(@tokens.fetch(owner)))
    check(session.values_at("location","role","operator","alcance","clave_id","agente")==
          [staff["location"],staff["role"],staff["operator"],scope,issued["id"],true],"alcance y permisos heredados")
    issued.fetch("id")
  end

  def exercise(port)
    @port=port
    read=delegate("titular","lector","lectura")
    writer=delegate("titular","escritor","lectura_escritura")
    delegate("otra","ajeno","lectura_escritura")
    delegate("caja","cajero","lectura_escritura")
    params={"articulo"=>"8","corte_id"=>SNAPSHOT}
    url=REVIEW+"?"+URI.encode_www_form(params)
    body=params.merge("revision"=>0,"estado_revision"=>"cotejado","referencia"=>"Hoja de ensayo 0008",
                      "nota"=>"Revisión física de ensayo","unidades_contadas"=>0)
    pending=call_api(url,"lector",200)
    check(pending.values_at("revision","estado_revision","pendientes","disponible")==[0,"pendiente",5,2],"caso de apertura autorizado")
    key=SecureRandom.uuid
    call_api(REVIEW,"lector",403,body,key)
    [url,REVIEW].each do |path|
      writing=(path==REVIEW)
      call_api(path,"ajeno",409,writing ? body : nil,key)
      call_api(path,"cajero",403,writing ? body : nil,key)
    end
    entry=call_api(REVIEW,"escritor",200,body,key)
    check(entry.values_at("revision","estado_revision","corte_id","articulo")==[1,"cotejado",SNAPSHOT,"8"],"folio de la revisión")
    check(entry.fetch("historial").map{|r|r.values_at("operador","unidades_contadas","referencia","nota")}==
      [["Personal titular",0,body.fetch("referencia"),body.fetch("nota")]],"evidencia y persona titular")
    check(entry==call_api(REVIEW,"escritor",200,body,key),"reintento exacto vía HTTP")
    check(entry==call_api(url,"lector",200),"lector puede ver la revisión registrada")
    call_api(REVIEW,"lector",403,body,key)
    call_api(REVIEW,"ajeno",409,body,key)
    call_api(KEYS+"/"+writer+"/revocar","titular",200,{})
    call_api(REVIEW,"escritor",401,body,key)
    call_api(url,"escritor",401)
    check(entry==call_api(url,"lector",200),"otra clave personal sigue vigente")
    db_for(DB_NAME) do |db|
      reviewed=db.rows("SELECT location,corte_id,articulo,revision,operador FROM consignment_opening_reviews")
      check(reviewed.map{|r|r.values_at("location","corte_id","articulo","revision","operador")}==[[BRANCH,SNAPSHOT,"8",1,"Personal titular"]],"una sola revisión")
      audits=db.rows(<<~SQL,ACTION)
        SELECT a.operator,a.location,w.key_id,r.response FROM audit_events a JOIN requests r USING(operator,request_key)
        JOIN agent_write_audit w ON w.action=a.action AND w.source=a.request_key WHERE a.action=?
      SQL
      check(audits.size==1 && audits.first.values_at("operator","location","key_id")==["Personal titular",BRANCH,writer] &&
            JSON.parse(audits.first.fetch("response"))==entry,"auditoría e idempotencia de la clave que escribió")
      check(db.one("SELECT COUNT(*) n FROM requests").fetch("n")==1 && db.one("SELECT COUNT(*) n FROM agent_write_audit").fetch("n")==1,
            "reintentos y solicitudes denegadas sin escrituras nuevas")
      check(db.one("SELECT COUNT(*) n FROM agent_keys WHERE id=? AND revocada IS NULL",read)["n"]==1 &&
            db.one("SELECT COUNT(*) n FROM agent_keys WHERE id=? AND revocada IS NOT NULL",writer)["n"]==1,"revocación persistida")
      check(db.one("SELECT disponible FROM pilot_catalog_basis WHERE book='8'")["disponible"]==2 &&
            db.one("SELECT pendientes FROM pilot_hist_consignacion_lotes WHERE lote=1")["pendientes"]==5 &&
            db.one("SELECT COUNT(*) n FROM movements")["n"]==0,"apertura y existencias intactas")
    end
  end

  def execute
    pg("initdb","-D",@cluster,"--auth-local=trust","--auth-host=reject","--encoding=UTF8","--locale=C","--username",@user)
    File.open(File.join(@cluster,"postgresql.conf"),"a") do |file|
      file.puts "listen_addresses = ''","unix_socket_directories = '#{@socket.gsub("'","''")}'","unix_socket_permissions = 0700","port = #{@env.fetch('PGPORT')}"
    end
    pg("pg_ctl","-D",@cluster,"-l",@tmp_log,"-w","start")
    begin
      pg("createdb",DB_NAME)
      seed_source
      serve(DB_NAME){|port|exercise(port)}
      puts JSON.generate("controles"=>@checks,"revisiones"=>1,"escrituras_agente"=>1,"api"=>"/api/v1","postgres"=>pg("postgres","--version").strip)
    ensure
      pg("pg_ctl","-D",@cluster,"-m","fast","-w","stop")
    end
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  %w[ANAQUEL_FACTURA_ENSAYO ANAQUEL_ARCHIVO_XML ANAQUEL_LANZADOR_LOCAL].each{|key|ENV.delete(key)}
  Dir.mktmpdir("anaquel-revision-http-",File.realpath("/tmp")){|tmp|OpeningReviewAgentHTTP.new(tmp).execute}
end
