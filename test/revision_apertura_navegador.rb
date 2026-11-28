# Fresh socket-only PostgreSQL cluster, private loopback server and local Chromium.
require_relative "../bin/ensayo_postgres"
require_relative "../bin/ensayo_navegador"
require_relative "../store"
require "csv"

class ReviewBrowserCluster < PostgresRehearsal
  def with_database
    pg("initdb","-D",@cluster,"--auth-local=trust","--auth-host=reject","--encoding=UTF8","--locale=C","--username",@user)
    File.open(File.join(@cluster,"postgresql.conf"),"a"){|f|f.puts "listen_addresses=''","unix_socket_directories='#{@socket.gsub("'","''")}'","unix_socket_permissions=0700","port=#{@env.fetch("PGPORT")}"}
    pg("pg_ctl","-D",@cluster,"-l",@tmp_log,"-w","start")
    begin
      name="anaquel_ensayo_revision";pg("createdb",name);yield uri_for(name)
    ensure
      pg("pg_ctl","-D",@cluster,"-m","fast","-w","stop")
    end
  end
end

class OpeningReviewBrowser < BrowserRehearsal
  CUT="b"*64
  LOCATION="Sala de ensayo"
  ACTION="consignaciones/importadas/revision"
  def initialize(tmp,url)
    super(tmp,tmp);@dbfile=url;@auditor=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@auditor)]={operator:"Contabilidad ficticia",role:"contabilidad",location:LOCATION}
  end

  def seed(db)
    [
      "CREATE TABLE pilot_opening(singleton boolean,snapshot text,center_code text)",
      "CREATE TABLE pilot_hist_publicacion(singleton boolean,snapshot text,location text,inicio date,fin date,controles jsonb)",
      "CREATE TABLE pilot_hist_consignacion_publicacion(singleton boolean,snapshot text,location text,controles jsonb,publicado timestamptz)",
      "CREATE TABLE pilot_hist_consignacion_lotes(snapshot text,lote int,proveedor bigint,articulo bigint,codigo text,titulo text,albaran bigint,vencimiento timestamp,recibidas bigint,cargadas bigint,devueltas bigint,pendientes bigint)",
      "CREATE TABLE pilot_hist_consignacion_eventos(snapshot text,lote int,linea int,operacion text,fecha timestamp,albaran bigint,cantidad bigint,entrada bigint,cargo bigint,devolucion bigint)",
      "CREATE TABLE pilot_catalog_basis(book text,disponible bigint)"
    ].each{|sql| db.rows(sql)}
    db.rows("INSERT INTO pilot_opening VALUES(true,?,'10')",CUT)
    db.rows("INSERT INTO pilot_hist_publicacion VALUES(true,?,?,'2026-01-01','2026-01-01','{}'::jsonb)",CUT,LOCATION)
    db.rows("INSERT INTO pilot_hist_consignacion_publicacion VALUES(true,?,?,?::jsonb,now())",CUT,LOCATION,'{"corte":"2026-01-01T12:00:00-06:00"}')
    [[1101,"Cuaderno azul",3,8],[2202,"Atlas verde",9,4]].each_with_index do |(id,title,balance,units),i|
      db.rows("INSERT INTO pilot_catalog_basis VALUES(?,?)",id.to_s,balance)
      db.rows("INSERT INTO pilot_hist_consignacion_lotes VALUES(?,?,43,?,?,?,83,NULL,?,0,0,?)",CUT,i+1,id,"ENS-"+id.to_s,title,units,units)
      db.rows("INSERT INTO pilot_hist_consignacion_eventos VALUES(?,?,1,'D','2026-01-01',83,?,?,0,0)",CUT,i+1,units,units)
    end
  end

  def wait(label,js,*args)
    @web.until_js(label,js,*args)
  rescue RuntimeError => error
    text=@web.js("return [location.pathname,document.querySelector('#login-status')?.textContent,document.querySelector('#workspace-root')?.innerText].filter(Boolean).join(' / ').slice(0,1200)")
    raise error.message+" · "+text
  end
  def choose(id,value);@web.js("const e=document.getElementById(arguments[0]);e.value=arguments[1];e.dispatchEvent(new Event('change'))",id,value);end
  def data(db)
    %w[stock movements stock_documents pilot_catalog_basis pilot_hist_consignacion_lotes pilot_hist_consignacion_eventos].map do |t|
      db.rows("SELECT * FROM "+t+" ORDER BY 1,2")
    end
  end
  def exercise
    db=Database.new(@dbfile);seed(db);prior=data(db)
    account=Store.new(db,{"operator"=>"Contabilidad ficticia","role"=>"contabilidad","location"=>LOCATION})
    assert(account.history_publication && account.consignment_reconciliation({"estado"=>"por_revisar"},0).fetch("filas").map{|row| row["articulo"]}==["1101"],"corte sintético, sucursal y selección de contabilidad")

    @web.viewport(1280,800);@web.go(@origin+"/app/consignaciones?vista=cotejo");@web.type("#key",@auditor+ENTER)
    wait("producto con diferencia","return document.querySelector('.prop-grid tbody a')?.textContent==='Cuaderno azul'")
    choose("opening-review-filter","pendiente")
    wait("filtro inicial","return location.search.includes('revision=pendiente') && !!document.querySelector('.prop-grid tbody a')")
    @web.click(".prop-grid tbody a")
    wait("seguimiento y lote de archivo",<<~'JS',CUT)
      return !!document.querySelector('#opening-review-reference') && document.querySelector('.prop-review h2').textContent==='Cuaderno azul' &&
        new URL(location.href).searchParams.get('corte_id')===arguments[0] && !!document.querySelector('.prop-grid tbody a');
    JS
    @web.viewport(390,844)
    assert(@web.js("return document.documentElement.scrollWidth<=innerWidth"),"artículo y formulario en móvil")
    @web.type("#opening-review-reference","Conteo de estante A")
    @web.type("#opening-review-note","Conteo presencial en el estante de ensayo.")
    @web.type("#opening-review-units","0");choose("opening-review-state","cotejado")
    concurrent=Store.new(db,{"role"=>"almacen","operator"=>"Almacén ficticio","location"=>LOCATION})
    concurrent.write(ACTION,SecureRandom.uuid,{"articulo"=>"1101","corte_id"=>CUT,"revision"=>0,"estado_revision"=>"en_revision","referencia"=>"Remisión de ensayo","nota"=>"Documento recibido."})
    @web.click("#opening-review-save")
    wait("conflicto conserva referencia y cero contado",<<~'JS')
      return document.querySelector('#opening-review-history')?.textContent.includes('Documento recibido.') &&
        document.querySelector('#opening-review-status').textContent.includes('No se guardó') && document.querySelector('#opening-review-state').value==='cotejado' &&
        document.querySelector('#opening-review-reference').value==='Conteo de estante A' && document.querySelector('#opening-review-units').value==='0' &&
        document.querySelector('#opening-review-note').value==='Conteo presencial en el estante de ensayo.';
    JS
    @web.js(<<~'JS')
      const real=window.fetch;window.fetch=async function(input,opts){const r=await real.apply(this,arguments);
        if(new URL(input,location.href).pathname.endsWith('/consignaciones/importadas/revision')&&opts?.method==='POST'&&r.ok){
          sessionStorage.setItem('ensayo/revision',JSON.stringify({body:opts.body,key:new Headers(opts.headers).get('Idempotency-Key')}));
          window.fetch=real;throw new TypeError('Respuesta de ensayo interrumpida');
        }return r;};
    JS
    @web.click("#opening-review-save")
    wait("resultado pendiente","return !!document.querySelector('#opening-review-recover')")
    @web.js("window.oldReview=true");@web.command("Page.reload",{ignoreCache:true})
    wait("recuperación después de recargar","return !window.oldReview && !!document.querySelector('#opening-review-recover')")
    @web.js(<<~'JS')
      const real=window.fetch;window.fetch=function(input,opts){
        if(new URL(input,location.href).pathname.endsWith('/consignaciones/importadas/revision')&&opts?.method==='POST'){
          const saved=JSON.parse(sessionStorage.getItem('ensayo/revision'));window.sameReview=saved.body===opts.body&&saved.key===new Headers(opts.headers).get('Idempotency-Key');
        }
        return real.apply(this,arguments);};
    JS
    @web.click("#opening-review-recover")
    wait("historial confirmado","return window.sameReview && document.querySelector('#opening-review-status')?.textContent==='Revisión guardada.' && document.querySelector('#opening-review-history').textContent.includes('Unidades contadas · 0')")
    assert(db.one("SELECT COUNT(*) AS n FROM consignment_opening_reviews")["n"]==2,"una revisión por actor y reintento sin duplicados")
    @web.click(".prop-grid tbody a")
    wait("evento del lote","return location.search.includes('lote=1') && document.querySelector('.prop-grid tbody')?.textContent.includes('Entrada')")
    @web.js("history.back()")
    wait("vuelta al artículo","return !!document.querySelector('#opening-review-history')")
    @web.js("[...document.querySelectorAll('.mesa-hero a')].find(a=>a.textContent==='Volver al cotejo').click()")
    wait("filtro anterior y artículo resuelto ausente","return document.querySelector('#opening-review-filter')?.value==='pendiente' && document.querySelector('.prop-board').textContent.includes('Sin registros')")
    choose("opening-review-filter","cotejado")
    wait("artículo cotejado retiene diferencia","const cells=document.querySelectorAll('.prop-grid tbody tr:first-child td');return cells[5]?.textContent==='5' && cells[6]?.textContent==='Cotejado'")
    @web.js(<<~'JS')
      const create=URL.createObjectURL;let blob;
      URL.createObjectURL=v=>{blob=v;return create.call(URL,v)};
      HTMLAnchorElement.prototype.click=function(){blob.text().then(text=>window.reviewCSV=text)};
      [...document.querySelectorAll('.prop-board button')].find(b=>b.textContent.includes('(CSV)')).click();
    JS
    wait("exportación completa","return !!window.reviewCSV")
    csv=CSV.parse(@web.js("return window.reviewCSV").sub(/\A\uFEFF/,""),headers:true)
    assert(csv.size==1 && csv[0]["estado_revision"]=="cotejado" && csv[0]["sin_cobertura"]=="5","CSV de observaciones filtrado con el saldo original")
    @web.emulate("Page.navigate",{url:@origin+"/app/consignaciones?vista=cotejo&articulo=2202"})
    wait("marcador antiguo y saldo suficiente de sólo lectura","return document.querySelector('.prop-review h2')?.textContent==='Atlas verde' && location.search.includes('corte_id=') && !document.querySelector('#opening-review-save') && !!document.querySelector('.prop-grid tbody a')")
    assert(prior==data(db),"la revisión mantiene stock, lotes, movimientos y saldos de apertura")
    puts "Cotejo verificado a 390 y 1280 px con un corte sintético: conflicto entre almacén y contabilidad, cero contado, reintento tras recarga, lotes, filtros, CSV y saldos intactos."
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-revision-",File.realpath("/tmp")) do |tmp|
    ReviewBrowserCluster.new(tmp).with_database do |url|
      OpeningReviewBrowser.new(tmp,url).run{|suite,_|suite.exercise}
    end
  end
end
