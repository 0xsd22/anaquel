# Consultar el API con una credencial del rol compras_agente.
require "net/http"
require "json"
require "uri"
require "digest"
require "optparse"
require "fileutils"
require "tempfile"

class ReorderAgent
  BATCH_SIZE=200
  FILTER_NAMES={"distribuidor"=>"DISTRIBUIDOR","editorial"=>"EDITORIAL","autor"=>"AUTOR","categoria"=>"CATEGORÍA",
    "subcategoria"=>"SUBCATEGORÍA","titulo"=>"TÍTULO","articulo"=>"ID","q"=>"TEXTO"}.freeze
  class UpdatedSuggestions < StandardError
    attr_reader :changes
    def initialize(changes)
      @changes=changes
      super("La demanda o el inventario cambió desde la consulta.")
    end
  end

  def self.options(args)
    inputs={filters:{},accept_changes:false}
    parser=OptionParser.new do |p|
      p.banner="Uso: ruby bin/reposicion.rb [filtros] [--borrador CLAVE_DE_REVISION] [--aceptar-cambios]"
      p.on("--area ÁREA","Librería, Papelería, Restaurante o Sin clasificar"){|s|inputs[:filters]["area"]=area(s)}
      FILTER_NAMES.each do |key,caption|
        p.on("--"+(key=="q" ? "buscar" : key)+" "+caption){|s|
          raise OptionParser::InvalidArgument,"El filtro requiere un valor" if s.strip.empty?
          inputs[:filters][key]=s.strip
        }
      end
      p.on("--borrador CLAVE","Guardar las sugerencias en borradores para revisión"){|s|inputs[:key]=s}
      p.on("--aceptar-cambios","Aplicar sólo las diferencias informadas para esta revisión"){inputs[:accept_changes]=true}
      p.on("-h","--help","Mostrar esta ayuda"){inputs[:help]=true}
    end
    parser.parse!(args)
    raise OptionParser::InvalidArgument,args.join(" ") unless args.empty?
    raise OptionParser::InvalidArgument,"--aceptar-cambios requiere --borrador CLAVE" if inputs[:accept_changes] && !inputs[:key]
    inputs.merge(usage:parser.to_s)
  end

  def self.area(text)
    value=text.unicode_normalize(:nfd).gsub(/\p{Mn}/,"").strip.downcase.gsub(/\s+/,"_")
    return value if %w[libreria papeleria restaurante sin_clasificar].include?(value)
    raise OptionParser::InvalidArgument,"Área desconocida. Elija Librería, Papelería, Restaurante o Sin clasificar."
  end

  def initialize(url,token,state_dir:nil)
    @base=URI.parse(url)
    raise "La dirección requiere HTTPS o loopback local" unless (@base.scheme=="https" || (@base.scheme=="http" && %w[127.0.0.1 localhost ::1].include?(@base.hostname))) && @base.host && !@base.userinfo && !@base.query && !@base.fragment
    @token=token
    @state_dir=state_dir||ENV["ANAQUEL_REPOSICION_ESTADO"]||File.join(ENV.fetch("XDG_STATE_HOME",File.join(Dir.home,".local","state")),"anaquel","reposicion")
  end

  def call(path,body=nil,key=nil)
    uri=URI.join(@base.to_s.sub(%r{/*$},"/"),path)
    req=(body ? Net::HTTP::Post : Net::HTTP::Get).new(uri)
    req["Authorization"]="Bearer "+@token
    if body
      req["Content-Type"]="application/json"
      req["Idempotency-Key"]=key
      req.body=JSON.generate(body)
    end
    http=Net::HTTP.new(uri.hostname,uri.port)
    http.use_ssl=uri.scheme=="https"
    http.open_timeout=5
    http.read_timeout=20
    response=http.start{|client|client.request(req)}
    unless response.is_a?(Net::HTTPSuccess)
      error=JSON.parse(response.body) rescue nil
      error={} unless error.is_a?(Hash)
      raise UpdatedSuggestions.new(error["reposicion_actualizada"]) if response.code=="409" && error["reposicion_actualizada"].is_a?(Array)
      raise "El API respondió HTTP #{response.code}. "+error.fetch("error","No se pudo completar la solicitud.")
    end
    JSON.parse(response.body)
  end

  def recommendations(filters)
    rows=[];seen={}
    loop do
      page=call("reposicion?"+URI.encode_www_form(filters.merge("offset"=>rows.size)))
      page.each do |row|
        id=row.fetch("id")
        raise "La consulta cambió al recorrer sus páginas. Vuelva a consultarla." if seen.key?(id)
        seen[id]=true;rows<<row
      end
      break if page.size<50
    end
    rows
  end

  def show(rows)
    puts "La demanda registrada no sugiere reposición para esta selección." if rows.empty?
    rows.each do |r|
      puts "#{r.fetch('title')} (#{r.fetch('code')}) · Pedir #{r.fetch('suggested')}. Venta neta en #{r.fetch('days')} días: #{r.fetch('sold')}. En tienda: #{r.fetch('quantity')}. Apartadas: #{r.fetch('held')}. Por recibir: #{r.fetch('ordered')}. Cobertura: #{r.fetch('cover_days')} días."
    end
  end

  def save(path,state)
    Tempfile.create(["revision-",".tmp"],File.dirname(path)) do |f|
      f.binmode;f.write(JSON.generate(state));f.flush;f.fsync;f.close
      File.rename(f.path,path)
    end
  end

  def show_changes(batch,rows)
    batch.fetch("cambios").each do |change|
      before=rows.fetch(change.fetch("book"))
      now=change["actual"]
      puts "#{before.fetch('title')} (#{before.fetch('code')}) · Antes #{before.fetch('suggested')}. "+(now ? "Ahora #{now.fetch('suggested')}." : "Ya no requiere reposición.")
    end
  end

  def apply_changes(batch,rows)
    batch.fetch("cambios").each do |change|
      id=change.fetch("book")
      if change["actual"]
        rows[id]=change.fetch("actual")
      else
        batch.fetch("articulos").delete(id);rows.delete(id)
      end
    end
    batch.delete("cambios")
  end

  def review(draft_key=nil,filters:{},accept_changes:false)
    if draft_key.nil?
      rows=recommendations(filters)
      show(rows)
      return rows
    end
    raise "Indique una clave de revisión de 12 a 80 caracteres simples" unless draft_key.match?(/\A[A-Za-z0-9_-]{12,80}\z/)
    user=call("sesion")
    identity=[@base.to_s.sub(%r{/+$},""),user.fetch("operator"),user.fetch("role"),user.fetch("location"),draft_key]
    FileUtils.mkdir_p(@state_dir,mode:0700)
    path=File.join(@state_dir,Digest::SHA256.hexdigest(JSON.generate(identity))+".json")
    File.open(path+".lock",File::RDWR|File::CREAT,0600) do |guard|
      guard.flock(File::LOCK_EX)
      if File.exist?(path)
        state=JSON.parse(File.binread(path))
        raise "La clave de revisión ya se usó con otros filtros." unless state.fetch("filtros")==filters
      else
        rows=recommendations(filters)
        state={"filtros"=>filters,"filas"=>rows.to_h{|r|[r.fetch("id"),r]},
          "lotes"=>rows.map{|r|r.fetch("id")}.sort.each_slice(BATCH_SIZE).map{|ids|{"articulos"=>ids}}}
        save(path,state)
      end
      indexed=state.fetch("filas")
      show(indexed.values)
      state.fetch("lotes").each_with_index do |batch,i|
        if batch["folio"]
          puts "Borrador ya registrado: #{batch.fetch('folio')}."
          next
        end
        if batch["cambios"]
          show_changes(batch,indexed)
          raise "Revise las diferencias. Para aplicarlas repita la misma clave con --aceptar-cambios." unless accept_changes
          apply_changes(batch,indexed)
          save(path,state)
        end
        lines=batch.fetch("articulos").map do |id|
          suggested=indexed.fetch(id).fetch("suggested")
          {"book"=>id,"quantity"=>suggested,"sugerida"=>suggested}
        end
        next if lines.empty?
        begin
          draft=call("compras/borradores",{"origen"=>"reposicion","lines"=>lines},"#{draft_key}-#{i+1}")
        rescue UpdatedSuggestions=>e
          batch["cambios"]=e.changes
          save(path,state)
          show_changes(batch,indexed)
          raise "La selección cambió. Revise las diferencias y use la misma clave con --aceptar-cambios para aplicarlas."
        end
        batch["folio"]=draft.fetch("id")
        save(path,state)
        puts "Borrador #{batch.fetch('folio')} pendiente de revisión del personal."
      end
      indexed.values
    end
  end
end

if $PROGRAM_NAME==__FILE__
  begin
    opts=ReorderAgent.options(ARGV)
    if opts[:help]
      puts opts[:usage]
    else
      ReorderAgent.new(ENV.fetch("ANAQUEL_API"),ENV.fetch("ANAQUEL_TOKEN")).review(opts[:key],filters:opts[:filters],accept_changes:opts[:accept_changes])
    end
  rescue StandardError=>err
    abort err.message
  end
end
