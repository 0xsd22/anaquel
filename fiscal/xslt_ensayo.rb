# Prepare the SAT signature transform and its includes for a private test fixture.
require "uri"
require "fileutils"
require "nokogiri"
require "digest"
require "json"

class SatTestTransform
  URL="https://www.sat.gob.mx/sitio_internet/cfd/4/cadenaoriginal_4_0/cadenaoriginal_4_0.xslt"
  NS={"xsl"=>"http://www.w3.org/1999/XSL/Transform"}.freeze
  def initialize(dir)
    @dir=File.expand_path(dir)
    FileUtils.mkdir_p(@dir,mode:0700)
    @sources={}
  end
  def localize(uri)
    unless %w[http https].include?(uri.scheme) && uri.host=="www.sat.gob.mx" && uri.path.start_with?("/sitio_internet/cfd/") && uri.path.end_with?(".xslt") && uri.userinfo.nil? && uri.query.nil?
      raise "Recurso de firma fuera del SAT"
    end
    url="https://www.sat.gob.mx"+uri.path
    id=Digest::SHA256.hexdigest(url)+".xslt"
    path=File.join(@dir,id)
    return id if @sources.key?(url)
    raw=File.join(@dir,id+".original")
    unless File.file?(raw)
      tmp=raw+".part"
      ok=system("/usr/bin/curl","-fsS","--proto","=https","--max-time","30",url,"-o",tmp)
      raise "Falta recurso de firma #{url}" unless ok
      File.rename(tmp,raw)
    end
    doc=Nokogiri::XML(File.binread(raw)) { |o| o.strict.nonet }
    raise "Transformación inválida" unless doc.root.namespace&.href==NS["xsl"] && !doc.internal_subset
    @sources[url]={"archivo"=>id,"sha256_origen"=>Digest::SHA256.file(raw).hexdigest}
    doc.xpath("//xsl:include | //xsl:import",NS).each do |n|
      n["href"]=localize(URI.join(url,n["href"]))
    end
    File.write(path,doc.to_xml)
    id
  end
  def run
    root=localize(URI(URL))
    File.write(File.join(@dir,"transform.json"),JSON.pretty_generate({"raiz"=>root,"recursos"=>@sources}))
    puts JSON.generate(recursos_sat:@sources.size,transformacion:root)
  end
end
if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  SatTestTransform.new(ARGV.fetch(0)).run
end
