require "digest"
require "securerandom"
require "json"
require "uri"

# Short browser sessions keep staff keys out of browser storage. Each tab selects
# its own HttpOnly cookie, so a second cashier's tab cannot replace the first.
class WebSessions
  def initialize(actors)
    @actors=actors
    @grants={}
    @lock=Mutex.new
  end

  def actor(digest)
    @actors[owner_digest(digest)]
  end

  def owner_digest(digest)
    @lock.synchronize do
      grant=@grants[digest]
      grant[:scope] if grant && grant[:expires]>Time.now.to_i
    end
  end

  def call(req,res)
    tab=req["x-anaquel-tab"].to_s
    host=req["host"].to_s
    local=host.match?(/\A(?:127\.0\.0\.1|localhost|\[::1\])(?::\d+)?\z/)
    origins=["https://"+host]
    origins << "http://"+host if local
    allowed=req.request_method=="POST" && tab.match?(/\A[a-f0-9]{32}\z/) &&
      req["content-type"].to_s.split(";").first=="application/json" && origins.include?(req["origin"])
    return denied(res) unless allowed
    name="anaquel_login_"+tab
    value=req.cookies.find{|c|c.name==name}&.value.to_s
    digest=Digest::SHA256.hexdigest(value)
    cookie="; Path=/sesion-web; HttpOnly; SameSite=Strict"+(local ? "" : "; Secure")
    @lock.synchronize do
      time=Time.now.to_i
      @grants.delete_if{|_,g|g[:expires]<=time}
      grant=@grants[digest]
      case req.path
      when "/sesion-web/entrar"
        key=req["authorization"].to_s[/\ABearer ([^\s]+)\z/,1]
        scope=Digest::SHA256.hexdigest(key.to_s)
        return denied(res) unless key && @actors[scope] && %w[caja gerencia almacen contabilidad].include?(@actors[scope]["role"])
        @grants.delete(digest) if grant && grant[:tab]==tab
        value=SecureRandom.urlsafe_base64(32)
        grant={scope:scope,tab:tab,expires:time+43200}
        @grants[Digest::SHA256.hexdigest(value)]=grant
        res["Set-Cookie"]=name+"="+value+cookie+"; Max-Age=43200"
      when "/sesion-web/continuar"
        return denied(res) unless grant && grant[:tab]==tab
      when "/sesion-web/salir"
        @grants.delete(digest) if grant && grant[:tab]==tab
        res["Set-Cookie"]=name+"="+cookie+"; Max-Age=0"
        res.body="{}"
        return
      else
        return denied(res)
      end
      res.body=JSON.generate(clave:value,role:@actors.fetch(grant[:scope]).fetch("role"),espacio:grant[:scope])
    end
  end

  private

  def denied(res)
    res.status=401
    res.body=JSON.generate(error:"Entre con su clave individual.")
  end
end
