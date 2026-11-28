require "digest"
require "securerandom"
require "json"
require "uri"
require_relative "db"

# Browser-only cookies keep staff keys out of storage; only token digests are
# persisted. Tabs remain isolated so staff can share a register safely.
class WebSessions
  IDLE_SECONDS = 24 * 60 * 60
  MAX_SECONDS = 7 * 24 * 60 * 60

  def initialize(actors, target:)
    @actors, @target = actors, target
    with_db do |db|
      db.rows("CREATE TABLE IF NOT EXISTS browser_sessions (digest TEXT PRIMARY KEY, scope TEXT NOT NULL, tab TEXT NOT NULL, expires BIGINT NOT NULL, deadline BIGINT NOT NULL)")
    end
  end

  def actor(digest)
    @actors[owner_digest(digest)]
  end

  def owner_digest(digest)
    with_db do |db|
      time=Time.now.to_i
      grant=db.one("SELECT * FROM browser_sessions WHERE digest=? AND expires>? AND deadline>?",digest,time,time)
      next unless grant && @actors[grant["scope"]]
      if grant["expires"].to_i < time + IDLE_SECONDS - 300
        grant=db.one("UPDATE browser_sessions SET expires=? WHERE digest=? AND expires>? AND deadline>? RETURNING scope",[time+IDLE_SECONDS,grant["deadline"].to_i].min,digest,time,time)
      end
      grant && grant["scope"]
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
    with_db do |db|
      time=Time.now.to_i
      db.rows("DELETE FROM browser_sessions WHERE expires<=? OR deadline<=?",time,time)
      grant=db.one("SELECT * FROM browser_sessions WHERE digest=?",digest)
      case req.path
      when "/sesion-web/entrar"
        key=req["authorization"].to_s[/\ABearer ([^\s]+)\z/,1]
        scope=Digest::SHA256.hexdigest(key.to_s)
        return denied(res) unless key && @actors[scope] && %w[caja gerencia almacen contabilidad].include?(@actors[scope]["role"])
        db.rows("DELETE FROM browser_sessions WHERE digest=? AND tab=?",digest,tab)
        value=SecureRandom.urlsafe_base64(32)
        grant={"scope"=>scope,"tab"=>tab,"deadline"=>time+MAX_SECONDS}
        db.rows("INSERT INTO browser_sessions(digest,scope,tab,expires,deadline) VALUES(?,?,?,?,?)",Digest::SHA256.hexdigest(value),scope,tab,time+IDLE_SECONDS,time+MAX_SECONDS)
        res["Set-Cookie"]=name+"="+value+cookie
      when "/sesion-web/continuar"
        return denied(res) unless grant && grant["tab"]==tab && @actors[grant["scope"]]
        db.rows("UPDATE browser_sessions SET expires=? WHERE digest=?",[time+IDLE_SECONDS,grant["deadline"].to_i].min,digest)
      when "/sesion-web/salir"
        db.rows("DELETE FROM browser_sessions WHERE digest=? AND tab=?",digest,tab)
        res["Set-Cookie"]=name+"="+cookie+"; Max-Age=0"
        res.body="{}"
        return
      else
        return denied(res)
      end
      res.body=JSON.generate(clave:value,role:@actors.fetch(grant["scope"]).fetch("role"),espacio:grant["scope"])
    end
  end

  private

  def with_db
    db=Database.new(@target)
    yield db
  ensure
    db&.close
  end

  def denied(res)
    res.status=401
    res.body=JSON.generate(error:"Entre con su clave individual.")
  end
end
