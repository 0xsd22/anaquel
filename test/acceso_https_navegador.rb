# A fresh browser and a real TLS-terminating proxy forward to one ordinary
# Anaquel process. All names, credentials, database records and keys are ephemeral.
require_relative "../bin/ensayo_navegador"
require_relative "../db"
require "webrick/https"
require "openssl"
require "shellwords"
require "stringio"

class StaffHttpsRehearsal
  HOST="anaquel-staging.test"
  ENTER=BrowserRehearsal::ENTER
  STAFF={"gerencia"=>"inicio","caja"=>"inicio","almacen"=>"inventario","contabilidad"=>"ventas"}.freeze
  FORWARD=%w[host origin authorization cookie x-anaquel-tab content-type idempotency-key].freeze
  BACK=%w[content-type content-disposition set-cookie cache-control x-content-type-options referrer-policy content-security-policy].freeze
  def initialize(tmp)
    @tmp=tmp;@dbfile=File.join(tmp,"ensayo.sqlite")
    @keys=(STAFF.keys+["compras_agente"]).to_h{|role|[role,SecureRandom.hex(24)]}
    @actors=@keys.to_h{|role,key|[Digest::SHA256.hexdigest(key),{"role"=>role,"operator"=>role+" de ensayo","location"=>"Sucursal HTTPS"}]}
    @upstream_port=TCPServer.open("127.0.0.1",0){|socket|socket.addr[1]}
    @tries=[];@launcher_requests=0
  end

  def start_upstream
    env={"BIND"=>"127.0.0.1","PORT"=>@upstream_port.to_s,"DATABASE_URL"=>@dbfile,
      "ANAQUEL_ACTORES"=>JSON.generate(@actors),"ANAQUEL_LANZADOR_LOCAL"=>nil,"ANAQUEL_ARCHIVO_XML"=>nil,"ANAQUEL_FACTURA_ENSAYO"=>nil}
    @pid=Process.spawn(env,RbConfig.ruby,File.expand_path("../app.rb",__dir__),out:File::NULL,err:File.join(@tmp,"servidor.log"))
    Timeout.timeout(15) do
      loop do
        begin
          break if Net::HTTP.new("127.0.0.1",@upstream_port,nil).get("/health").code=="200"
        rescue Errno::ECONNREFUSED
        end
        raise "La instancia de ensayo terminó" if Process.waitpid(@pid,Process::WNOHANG)
        sleep 0.05
      end
    end
  end

  def stop_upstream
    return unless @pid
    Process.kill("TERM",@pid)
    Process.waitpid(@pid)
  rescue Errno::ECHILD,Errno::ESRCH
  ensure
    @pid=nil
  end

  def start_https
    key=OpenSSL::PKey::RSA.new(2048)
    cert=OpenSSL::X509::Certificate.new
    cert.version=2;cert.serial=SecureRandom.random_number(1<<60)+1
    cert.subject=cert.issuer=OpenSSL::X509::Name.parse("/CN="+HOST)
    cert.public_key=key.public_key
    cert.not_before=Time.now-60;cert.not_after=Time.now+3600
    ext=OpenSSL::X509::ExtensionFactory.new
    ext.subject_certificate=ext.issuer_certificate=cert
    cert.add_extension(ext.create_extension("subjectAltName","DNS:"+HOST))
    cert.sign(key,OpenSSL::Digest::SHA256.new)
    @proxy=WEBrick::HTTPServer.new(BindAddress:"127.0.0.1",Port:0,SSLEnable:true,SSLCertificate:cert,SSLPrivateKey:key,
      Logger:WEBrick::Log.new(File::NULL),AccessLog:[])
    @proxy.mount_proc("/") do |req,res|
      upstream=Net::HTTP.new("127.0.0.1",@upstream_port,nil)
      path=req.path+(req.query_string ? "?"+req.query_string : "")
      forwarded=Net::HTTP.const_get(req.request_method.capitalize).new(path)
      FORWARD.each{|name|forwarded[name]=req[name] if req[name]}
      forwarded.body=req.body if req.request_method=="POST"
      result=upstream.request(forwarded)
      @launcher_requests+=1 if req.path.start_with?("/acceso-local/")
      if req.path=="/api/v1/turnos/abrir" && req.request_method=="POST" && result.code=="200"
        @tries<<req["idempotency-key"]
        if @tries.size==1
          res.status=503
          res["Content-Type"]="application/json"
          res.body=JSON.generate(error:"Confirmación interrumpida en el ensayo")
          next
        end
      end
      res.status=result.code.to_i
      BACK.each{|name|res[name]=result[name] if result[name]}
      res.body=result.body || ""
    end
    @thread=Thread.new{@proxy.start}
    @base="https://"+HOST+":"+@proxy.listeners.first.addr[1].to_s
    browser=ENV.fetch("CHROMIUM_BINARY",BrowserRehearsal::RUNTIME+"/chrome-headless-shell-mac-arm64/chrome-headless-shell")
    @wrapper=File.join(@tmp,"chromium-local")
    # Pin this ephemeral certificate only in this child. No system trust/DNS changes.
    pin=Base64.strict_encode64(Digest::SHA256.digest(key.public_key.to_der))
    args=[browser,"--host-resolver-rules=MAP "+HOST+" 127.0.0.1","--no-proxy-server","--ignore-certificate-errors-spki-list="+pin]
    File.open(@wrapper,File::WRONLY|File::CREAT|File::EXCL,0700){|file|file.puts "#!/bin/sh","exec "+Shellwords.join(args)+' "$@"'}
  end

  def visible(css)
    @web.until_js(css,"const e=document.querySelector(arguments[0]);return !!e && !e.disabled && e.getClientRects().length>0",css)
  end

  def browser(role,width)
    @web=PipeDriver.new(File.join(@tmp,"chromium.log"))
    @web.open(@wrapper,File.join(@tmp,"perfil-"+role+"-"+width.to_s))
    @web.emulate("Emulation.setDeviceMetricsOverride",{width:width,height:900,deviceScaleFactor:1,mobile:width<600})
    @web.go(@base+"/")
    visible("#key")
    raise "El origen debe ser HTTPS seguro" unless @web.js("return location.protocol==='https:' && window.isSecureContext")
    if role=="gerencia" && width>600
      @web.type("#key",@keys.fetch("compras_agente")+ENTER)
      @web.until_js("clave de agente fuera del portal","return document.querySelector('#login-status').textContent.includes('clave')")
    end
    @web.type("#key",@keys.fetch(role)+ENTER)
    @web.until_js("cuenta del puesto",<<~'JS',STAFF.fetch(role),role)
      const facts=document.querySelector('#user-facts'),root=document.querySelector('#workspace-root');
      return location.pathname==='/app/'+arguments[0] && root && !root.hidden && facts &&
        facts.textContent.includes(arguments[1]+' de ensayo') && !facts.textContent.includes('Sucursal HTTPS') && !document.getElementById('branch');
    JS
    cookies=@web.emulate("Network.getCookies",{urls:[@base+"/sesion-web/continuar"]}).fetch("cookies")
    raise "La cookie de sesión requiere protección HTTPS" unless cookies.size==1 && cookies.all?{|c|c["secure"] && c["httpOnly"] && c["sameSite"]=="Strict" && c["path"]=="/sesion-web"}
    raise "La clave individual quedó en almacenamiento del navegador" if @web.js("return [sessionStorage,localStorage].some(s=>Object.values(s).some(v=>v.includes(arguments[0])))",@keys.fetch(role))
    @web.go(@base+"/app/"+STAFF.fetch(role))
    @web.until_js("sesión recuperada tras recargar","return !document.querySelector('#workspace-root').hidden && document.querySelector('#user-facts').textContent.includes(arguments[0])",role+" de ensayo")
    check_width= @web.js("return document.documentElement.scrollWidth<=window.innerWidth && window.innerWidth===arguments[0]",width)
    raise "Ancho del puesto inesperado" unless check_width
    if role=="caja" && width<600
      @web.click("#menu-open")
      @web.click("#cash-link")
      visible("#cash")
      @web.type("#cash","15.00"+ENTER)
      visible("#retry")
      stop_upstream
      start_upstream
      @web.go(@base+"/app/caja")
      visible("#token")
      @web.type("#token",@keys.fetch(role)+ENTER)
      visible("#retry")
      @web.click("#retry")
      visible("#q")
      raise "Se duplicó la clave de apertura" unless @tries.size==2 && !@tries.first.to_s.empty? && @tries.uniq.size==1
      db=Database.new(@dbfile)
      begin
        raise "Se duplicó la apertura" unless db.one("SELECT COUNT(*) AS n FROM shifts WHERE opening=1500 AND location='Sucursal HTTPS' AND cashier='caja de ensayo'").fetch("n")==1 &&
          db.one("SELECT COUNT(*) AS n FROM audit_events WHERE action='turnos/abrir'").fetch("n")==1
      ensure
        db.close
      end
      @web.click("#logout")
      visible("#key")
    else
      @web.click("#account")
      @web.click("#signout")
      visible("#key")
    end
    @web.go(@base+"/")
    visible("#key")
  ensure
    @web&.close
  end

  def run
    start_upstream
    start_https
    STAFF.each_key do |role|
      [1366,390].each{|width|browser(role,width)}
    end
    raise "Se llamó al lanzador local" unless @launcher_requests.zero?
    puts JSON.generate(perfiles_nuevos:8,roles:STAFF.keys,anchos:[1366,390],https:true,cookie_segura:true,
      recarga_y_salida:true,llamadas_lanzador:0,reinicio_con_pendiente:true,intentos:2,aperturas:1)
  ensure
    @proxy&.shutdown
    @thread&.join
    stop_upstream
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-https-"){|tmp|StaffHttpsRehearsal.new(tmp).run}
end
