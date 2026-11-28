require "tmpdir"
require "fileutils"
require_relative "../app"
require_relative "seed"

# Deliberately separate from production boot: no supplied database, store keys,
# fiscal certificates, archive directories or external PAC clients are used.
class DemoServer
  COOKIE="anaquel_demo"
  def initialize(limit:30,ttl:7200)
    raise ArgumentError unless limit.between?(1,100) && ttl.between?(60,86400)
    @limit,@ttl=limit,ttl
    @root=Dir.mktmpdir("anaquel-demo-")
    @sessions={};@mutex=Mutex.new
    @template=File.join(@root,"template.sqlite")
    @counts=DemoSeed.populate(@template)
    @static=App.new(@template,{})
  end

  def close
    @mutex.synchronize {FileUtils.remove_entry_secure(@root) if File.directory?(@root)}
  end

  def call(req,res)
    res["Cache-Control"]="no-store"
    res["X-Content-Type-Options"]="nosniff"
    res["Referrer-Policy"]="no-referrer"
    res["Content-Security-Policy"]=App::DEFAULT_CSP
    @mutex.synchronize do
      now=Time.now.to_i
      @sessions.delete_if do |id,s|
        expired=s[:expires]<=now
        FileUtils.remove_entry_secure(s[:dir]) if expired
        expired
      end
      id=req.cookies.find{|c|c.name==COOKIE}&.value
      session=@sessions[id]
      if req.request_method=="GET" && req.path=="/health"
        res["Content-Type"]="application/json"
        res.body=JSON.generate(status:"ok",mode:"demo")
      elsif req.request_method=="GET" && req.path=="/demo/status"
        res["Content-Type"]="application/json"
        res.body=JSON.generate(active:!!session,roles:DemoSeed::ROLES,expires_at:session && session[:expires],fixtures:@counts)
      elsif req.path=="/demo/start" || req.path=="/demo/reset"
        return error(res,403,"Solicitud no permitida") unless same_origin_post?(req)
        return error(res,413,"Solicitud demasiado grande") if req.body.to_s.bytesize>1024
        body=JSON.parse(req.body.to_s)
        return error(res,400,"Solicitud inválida") unless body.is_a?(Hash)
        role=body.fetch("role","gerencia")
        return error(res,400,"Seleccione un puesto válido") unless DemoSeed::ROLES.key?(role)
        if req.path=="/demo/reset" && session
          @sessions.delete(id)
          FileUtils.remove_entry_secure(session[:dir])
          session=nil
        end
        unless session
          return error(res,503,"La demo está ocupada. Vuelva a intentarlo en unos minutos.") if @sessions.size>=@limit
          id=SecureRandom.hex(32)
          dir=Dir.mktmpdir("visitor-",@root)
          path=File.join(dir,"demo.sqlite")
          FileUtils.cp(@template,path)
          # Expiry dates are relative to the visitor's first visit.
          db=Database.new(path)
          db.rows("UPDATE customer_holds SET expires_at=?",(Time.now.utc+7*86400).iso8601)
          db.close
          keys=DemoSeed::ROLES.keys.to_h{|r|[r,SecureRandom.urlsafe_base64(32)]}
          actors=keys.to_h{|r,k|[Digest::SHA256.hexdigest(k),DemoSeed.actor(r)]}
          session={dir:dir,path:path,keys:keys,app:App.new(path,actors,store_class:DemoStore),expires:now+@ttl}
          @sessions[id]=session
        end
        secure=local_host?(req) ? "" : "; Secure"
        res["Set-Cookie"]="#{COOKIE}=#{id}; Path=/; HttpOnly; SameSite=Strict; Max-Age=#{session[:expires]-now}#{secure}"
        res["Content-Type"]="application/json"
        res.body=JSON.generate(key:session[:keys].fetch(role),role:role,expires_at:session[:expires])
      elsif req.request_method=="GET" && %w[/demo.js /demo.css].include?(req.path)
        res["Content-Type"]=req.path.end_with?(".js") ? "text/javascript; charset=utf-8" : "text/css; charset=utf-8"
        res.body=File.read(File.join(__dir__,req.path.delete_prefix("/")))
      else
        if session && req.request_method=="POST" && req.path.start_with?("/api/") && File.size(session[:path])>64*1024*1024
          return error(res,429,"Este espacio alcanzó su límite. Reinicie su demo para continuar.")
        end
        # Without a sandbox, only static pages can be accessed. The template has
        # no actors, so all API requests are rejected by the original app.
        (session ? session[:app] : @static).call(req,res)
        if res["Content-Type"].to_s.start_with?("text/html") && res.body.is_a?(String) && res.body.include?("</head>")
          res.body=res.body.sub("</head>",'<link rel="stylesheet" href="/demo.css"><script defer src="/demo.js"></script></head>')
        end
      end
    end
  rescue JSON::ParserError,KeyError,TypeError
    error(res,400,"Solicitud inválida")
  end

  private
  def local_host?(req)
    req["host"].to_s.match?(/\A(?:127\.0\.0\.1|localhost|\[::1\])(?::\d+)?\z/)
  end
  def same_origin_post?(req)
    scheme=local_host?(req) ? "http" : "https"
    req.request_method=="POST" && req["content-type"].to_s.split(";").first=="application/json" &&
      req["origin"]=="#{scheme}://#{req['host']}"
  end
  def error(res,status,message)
    res.status=status;res["Content-Type"]="application/json";res.body=JSON.generate(error:message)
  end
end
