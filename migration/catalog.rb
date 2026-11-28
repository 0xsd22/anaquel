require_relative "../db"
require "csv"
require "digest"
require "time"
require "securerandom"

# Normalized extracts from the restored database. Monetary fields are integer MXN cents.
class CatalogImport
  def initialize(db)
    @db = db
  end
  def number(text)
    raise "Importe o cantidad inválida" unless text.to_s.match?(/\A[0-9]+\z/)
    Integer(text,10)
  end
  def required(row,field)
    value=row.fetch(field)
    raise "Campo vacío: #{field}" if value.to_s.strip.empty?
    value
  end
  def run(books_path,stock_path)
    fingerprint=[books_path,stock_path].map { |f| Digest::SHA256.file(f).hexdigest }.join("/")
    @db.transaction do
      @db.rows("CREATE TABLE IF NOT EXISTS catalog_imports (id TEXT PRIMARY KEY, fingerprint TEXT NOT NULL)")
      @db.rows("INSERT INTO catalog_imports VALUES('apertura',?) ON CONFLICT(id) DO NOTHING",fingerprint)
      raise "La apertura existente corresponde a otro extracto" unless @db.one("SELECT fingerprint FROM catalog_imports WHERE id='apertura'"+@db.lock)["fingerprint"] == fingerprint
      previous=@db.one("SELECT fingerprint FROM catalog_imports WHERE id='completa'")
      if previous
        "El lote ya está importado"
      else
        raise "Use una base de ensayo vacía" if @db.one("SELECT id FROM books LIMIT 1")
        books=0
        CSV.foreach(books_path,headers:true,encoding:"bom|utf-8") do |r|
          cost=r.fetch("cost_cents")
          values=[required(r,"legacy_id"),r.fetch("isbn"),required(r,"internal_code"),required(r,"title"),r.fetch("author").to_s,number(r.fetch("price_cents")),cost && !cost.empty? ? number(cost) : nil]
          @db.rows("INSERT INTO books VALUES(?,?,?,?,?,?,?)",*values)
          books+=1
        end
        raise "Catálogo vacío" if books.zero?
        at=Time.now.utc.iso8601(6)
        CSV.foreach(stock_path,headers:true,encoding:"bom|utf-8") do |r|
          id,loc,qty=required(r,"legacy_id"),required(r,"location"),number(r.fetch("quantity"))
          @db.rows("INSERT INTO stock VALUES(?,?,?)",id,loc,qty)
          @db.rows("INSERT INTO movements VALUES(?,?,?,?,?,?,?,?)",SecureRandom.uuid,id,loc,qty,"apertura",fingerprint,"migracion",at)
        end
        @db.rows("INSERT INTO catalog_imports VALUES('completa',?)",fingerprint)
        "#{books} títulos importados"
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  db=Database.new(ENV.fetch("DATABASE_URL"))
  db.setup
  puts CatalogImport.new(db).run(*ARGV)
  db.close
end
