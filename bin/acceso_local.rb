require "json"
require "digest"
require "securerandom"
require "tempfile"

# Sólo el lanzador privado del Mac puede emitir códigos con la clave de gerencia.
class LocalAccess
  def initialize(port, actors: {}, session_dir: nil)
    @host = "127.0.0.1:#{port}"
    @cookie_name = "anaquel_workspace_#{port}"
    @tickets = {}
    @session_file = File.join(session_dir,"sesiones-#{port}.json") if session_dir
    @sessions = load_sessions(actors)
    @lock = Mutex.new
  end

  def actor(digest)
    @lock.synchronize do
      prune
      @sessions[digest]&.fetch(:actor)
    end
  end

  def owner_digest(digest)
    @lock.synchronize do
      prune
      @sessions[digest]&.fetch(:space)
    end
  end

  def call(req, res, actors)
    res["Content-Type"] = "application/json; charset=utf-8"
    res["Cache-Control"] = "no-store"
    permitted = req.request_method == "POST" && req["host"] == @host &&
      req.peeraddr[3] == "127.0.0.1" && req["content-type"].to_s.split(";").first == "application/json" &&
      [nil, "http://#{@host}"].include?(req["origin"]) && req.body.to_s.bytesize <= 256
    return refuse(res) unless permitted
    @lock.synchronize do
      prune
      case req.path
      when "/acceso-local/crear"
        auth = req["authorization"].to_s.match(/\ABearer ([^\s]+)\z/)
        digest = auth && Digest::SHA256.hexdigest(auth[1])
        actor = actors[digest]
        return refuse(res) unless actor && actor["role"] == "gerencia"
        code = SecureRandom.urlsafe_base64(32)
        @tickets[Digest::SHA256.hexdigest(code)] = {actor: actor, space: digest, until: now + 60}
        res.body = JSON.generate(codigo: code)
      when "/acceso-local/canjear"
        input = JSON.parse(req.body.to_s)
        code = input["codigo"] if input.is_a?(Hash)
        return refuse(res) unless code.is_a?(String) && code.match?(/\A[A-Za-z0-9_-]{43}\z/)
        ticket = @tickets.delete(Digest::SHA256.hexdigest(code))
        return refuse(res) unless ticket
        token = SecureRandom.urlsafe_base64(32)
        digest = Digest::SHA256.hexdigest(token)
        set_sessions(@sessions.merge(digest=>{actor: ticket[:actor], space: ticket[:space], until: Time.now.to_i + 12 * 3600}))
        res["Set-Cookie"] = "#{@cookie_name}=#{token}; Path=/acceso-local; HttpOnly; SameSite=Strict; Max-Age=43200"
        res.body = JSON.generate(clave: token, role: ticket[:actor]["role"], espacio: ticket[:space])
      when "/acceso-local/continuar", "/acceso-local/salir"
        value = req.cookies.find { |item| item.name == @cookie_name }&.value.to_s
        digest = Digest::SHA256.hexdigest(value)
        if req.path == "/acceso-local/salir"
          set_sessions(@sessions.reject { |key,_| key==digest }) if @sessions.key?(digest)
          res["Set-Cookie"] = "#{@cookie_name}=; Path=/acceso-local; HttpOnly; SameSite=Strict; Max-Age=0"
          res.body = "{}"
        else
          session = @sessions[digest]
          return refuse(res) unless session
          res.body = JSON.generate(clave: value, role: session[:actor]["role"], espacio: session[:space])
        end
      else
        refuse(res)
      end
    end
  rescue JSON::ParserError
    refuse(res)
  end

  private

  def actor_identity(actor)
    Digest::SHA256.hexdigest(JSON.generate(actor.values_at("role","operator","location")))
  end

  # The training and catalog launchers each own one process and a private directory.
  # Only active grant digests are saved. Resolve their original actor on each startup.
  def load_sessions(actors)
    return {} unless @session_file
    stat=File.lstat(@session_file)
    return {} unless stat.file? && stat.uid==Process.uid && (stat.mode&0077).zero?
    records=JSON.parse(File.read(@session_file))
    return {} unless records.is_a?(Hash)
    records.each_with_object({}) do |(digest,r),grants|
      next unless digest.match?(/\A[a-f0-9]{64}\z/) && r.is_a?(Hash) && r["hasta"].is_a?(Integer)
      next unless r["hasta"].between?(Time.now.to_i+1,Time.now.to_i+43200)
      actor=actors[r["puesto"]]
      next unless actor && actor["role"]=="gerencia" && actor_identity(actor)==r["identidad"]
      grants[digest]={actor:actor,space:r["puesto"],until:r["hasta"]}
    end
  rescue Errno::ENOENT,JSON::ParserError
    {}
  end

  def set_sessions(grants)
    if @session_file
      records=grants.transform_values{|s|{"puesto"=>s[:space],"identidad"=>actor_identity(s[:actor]),"hasta"=>s[:until]}}
      dir=File.dirname(@session_file)
      Tempfile.create(["sesiones-",".tmp"],dir) do |f|
        f.write(JSON.generate(records))
        f.flush
        f.fsync
        File.rename(f.path,@session_file)
      end
    end
    @sessions=grants
  end

  def now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def prune
    time = now
    @tickets.delete_if { |_, entry| entry[:until] <= time }
    @sessions.delete_if { |_, entry| entry[:until] <= Time.now.to_i }
  end

  def refuse(res)
    res.status = 403
    res.body = JSON.generate(error: "Abra Anaquel desde el lanzador del Mac.")
  end
end
