require "digest"
require "json"
require "securerandom"
require "time"

class AgentKeys
  ROLES=%w[caja almacen contabilidad gerencia].freeze
  SCOPES=%w[lectura lectura_escritura].freeze
  TOKEN=/\Acla_ag_[A-Za-z0-9_-]{43}\z/
  ID=/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
  COLUMNS="id,nombre,alcance,creada,revocada".freeze

  def self.authorize(db,actors,digest)
    row=db.one("SELECT id,owner_digest,operator,role,location,nombre,alcance,xml_original FROM agent_keys WHERE token_digest=? AND revocada IS NULL",digest)
    return unless row
    owner=actors[row.fetch("owner_digest")]
    identity=%w[operator role location]
    return unless owner && ROLES.include?(owner["role"]) && owner.values_at(*identity)==row.values_at(*identity)
    actor=owner.slice(*identity).merge("agente"=>true,"clave_id"=>row["id"],"clave_nombre"=>row["nombre"],"alcance"=>row["alcance"])
    actor["xml_original"]=true if row["xml_original"].to_i==1 && owner["xml_original"]==true
    actor
  end

  def initialize(db,owner_digest,actor,xml_granted:false)
    raise Forbidden unless owner_digest && ROLES.include?(actor["role"]) && !actor["agente"]
    @db,@owner=db,owner_digest
    @identity=actor.values_at("operator","role","location")
    @xml_granted=xml_granted ? 1 : 0
  end

  def list
    {"claves"=>@db.rows("SELECT #{COLUMNS} FROM agent_keys WHERE owner_digest=? AND operator=? ORDER BY creada DESC,id",@owner,@identity.first)}
  end

  def create(body,key)
    name=body["nombre"]
    raise Invalid,"El nombre debe tener entre 1 y 80 caracteres." unless name.is_a?(String) && !name.match?(/[[:cntrl:]]/) && name.strip.size.between?(1,80)
    name=name.strip
    scope=body["alcance"]
    raise Invalid,"Elija el alcance de la clave." unless SCOPES.include?(scope) && (body.keys-%w[nombre alcance]).empty?
    change("crear",key,[name,scope,@xml_granted]) do |at|
      id=SecureRandom.uuid
      secret="cla_ag_"+SecureRandom.urlsafe_base64(32)
      @db.rows("INSERT INTO agent_keys(id,token_digest,owner_digest,operator,role,location,nombre,alcance,xml_original,creada) VALUES(?,?,?,?,?,?,?,?,?,?)",
               id,Digest::SHA256.hexdigest(secret),@owner,*@identity,name,scope,@xml_granted,at)
      record(id).merge("clave"=>secret)
    end
  end

  def revoke(id,body,key)
    raise Invalid,"Identificador o campos de revocación inválidos." unless ID.match?(id) && body.empty?
    change("revocar",key,[id]) do |at|
      record(id,lock:true)
      @db.rows("UPDATE agent_keys SET revocada=COALESCE(revocada,?) WHERE id=?",at,id)
      record(id)
    end
  end

  private

  def record(id,lock:false)
    @db.one("SELECT #{COLUMNS} FROM agent_keys WHERE id=? AND owner_digest=? AND operator=?"+(lock ? @db.lock : ""),id,@owner,@identity.first) || raise(Forbidden)
  end

  def change(action,key,values)
    raise Invalid,"Falta la clave de reintento." unless key.is_a?(String) && key.match?(/\A[A-Za-z0-9_-]{12,100}\z/)
    retry_digest=Digest::SHA256.hexdigest(key)
    operation=Digest::SHA256.hexdigest(JSON.generate([action,@identity,*values]))
    @db.transaction do
      at=Time.now.utc.iso8601(6)
      @db.rows("INSERT INTO agent_key_changes(owner_digest,retry_digest,operation_digest,action,at) VALUES(?,?,?,?,?) ON CONFLICT(owner_digest,retry_digest) DO NOTHING",@owner,retry_digest,operation,action,at)
      request=@db.one("SELECT operation_digest,key_id FROM agent_key_changes WHERE owner_digest=? AND retry_digest=?"+@db.lock,@owner,retry_digest)
      raise Invalid,"La clave de reintento corresponde a otra operación." unless request["operation_digest"]==operation
      if request["key_id"]
        record(request["key_id"])
      else
        result=yield(at)
        @db.rows("UPDATE agent_key_changes SET key_id=? WHERE owner_digest=? AND retry_digest=?",result.fetch("id"),@owner,retry_digest)
        result
      end
    end
  end
end
