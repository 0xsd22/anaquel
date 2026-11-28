require "csv"
require "bigdecimal"
require "fileutils"
# Compare independently exported source/target totals. A missing side is distinct from zero.
class Reconciliation
  SPECS={
    "stock"=>[%w[legacy_id location],%w[quantity]],
    "ventas"=>[%w[business_date currency method kind],%w[documents amount_cents]],
    "facturas"=>[%w[uuid],%w[documents]],
    "pedidos"=>[%w[document line legacy_id],%w[open_quantity]],
    "consignacion"=>[%w[supplier document legacy_id location],%w[quantity amount_cents]]
  }.freeze
  def self.read(path,keys,measures)
    table=CSV.read(path,headers:true,encoding:"bom|utf-8")
    raise "Encabezados inválidos: #{path}" unless (keys+measures-table.headers).empty?
    result={}
    table.each do |r|
      key=keys.map { |k| r[k] }
      raise "Clave vacía o duplicada: #{File.basename(path)}" if key.any? { |x| x.to_s.empty? } || result.key?(key)
      result[key]=measures.map { |m| Integer(r.fetch(m),10) }
    end
    result
  end
  def self.run(source,target,out)
    FileUtils.mkdir_p(out,mode:0700)
    counts={}
    SPECS.each do |domain,(keys,measures)|
      a,b=[source,target].map { |dir| read(File.join(dir,domain+".csv"),keys,measures) }
      count=0
      CSV.open(File.join(out,domain+".csv"),"w",write_headers:true,headers:keys+%w[medida origen destino diferencia causa]) do |csv|
        (a.keys | b.keys).sort.each do |key|
          measures.each_with_index do |m,i|
            x,y=a.dig(key,i),b.dig(key,i)
            next if x==y
            cause=x.nil? ? "solo_en_destino" : (y.nil? ? "solo_en_origen" : "valor_distinto")
            csv << key+[m,x,y,x && y && y-x,cause]
            count+=1
          end
        end
      end
      counts[domain]={"origen"=>a.size,"destino"=>b.size,"diferencias"=>count}
    end
    counts
  end
end
if $PROGRAM_NAME == __FILE__
  require "json"
  File.umask(0077)
  counts=Reconciliation.run(*ARGV)
  puts JSON.pretty_generate(counts)
  exit 2 if counts.values.any? { |v| v["diferencias"]>0 }
end
