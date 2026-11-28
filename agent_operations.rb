require "date"
require "json"

# Search the installed API contract and return only useful details for planning a request.
class AgentOperations
  CONTRACT = File.expand_path("docs/openapi.json", __dir__)
  STOP = %w[a al ayer cuanto cual como con de del el en la las lo los mas me mi para por que se un una y
    best by did do for from how i in is last many me month most my of on show the this to today was what
    when which with yesterday].freeze
  TERMS = {
    "author"=>"autor", "available"=>"disponibilidad", "book"=>"libro", "books"=>"libro", "cash"=>"caja",
    "category"=>"categoria", "cogs"=>"costo", "cost"=>"costo", "customer"=>"cliente",
    "hold"=>"apartado", "holds"=>"apartado", "inventory"=>"inventario", "invoice"=>"factura",
    "invoices"=>"factura", "margin"=>"margen", "order"=>"pedido", "orders"=>"pedido", "orden"=>"pedido", "ordenes"=>"pedido",
    "payment"=>"pago", "price"=>"precio", "product"=>"producto", "products"=>"producto",
    "profit"=>"margen", "purchase"=>"compra", "rank"=>"ranking", "receipt"=>"ticket",
    "refund"=>"devolucion", "refunds"=>"devolucion", "reorder"=>"reposicion",
    "restock"=>"reposicion", "return"=>"devolucion", "returns"=>"devolucion",
    "revenue"=>"ingreso", "sale"=>"venta", "sales"=>"venta", "sell"=>"venta",
    "selling"=>"venta", "shift"=>"turno", "sold"=>"venta", "stock"=>"existencia",
    "supplier"=>"proveedor", "suppliers"=>"proveedor", "proveedores"=>"proveedor", "title"=>"titulo",
    "top"=>"ranking", "units"=>"unidad", "vendido"=>"venta", "vendidos"=>"venta",
    "vendi"=>"venta", "vendio"=>"venta", "vender"=>"venta"
  }.freeze

  def self.tokens(value)
    value.to_s.unicode_normalize(:nfkd).gsub(/\p{Mn}/,"").downcase.scan(/[a-z0-9]+/).map do |word|
      next if word.length < 2 || STOP.include?(word) || /\A\d+\z/.match?(word)
      TERMS.fetch(word) { word.length > 4 ? word.sub(/(?:ciones|s)\z/) { |ending| ending=="ciones" ? "cion" : "" } : word }
    end.compact.uniq
  end

  def initialize
    contract=JSON.parse(File.binread(CONTRACT))
    @version=contract.dig("info","version")
    @operations=contract.fetch("paths").sort.flat_map do |path,route|
      %w[get post].map do |method|
        op=route[method]
        next unless op
        filters=(Array(route["parameters"])+Array(op["parameters"])).map do |parameter|
          parameter=contract.dig("components","parameters",parameter["$ref"].split("/").last) if parameter["$ref"]
          next unless parameter && %w[query path].include?(parameter["in"])
          values=parameter.fetch("schema",{}).slice("enum","default","format")
          parameter.slice("name","in","required").merge(values)
        end.compact.uniq { |filter| filter.values_at("name","in") }
        primary=self.class.tokens([path,*Array(op["x-busqueda"])].join(" "))
        summary=self.class.tokens(op["summary"])
        secondary=self.class.tokens([op["description"],*filters.map { |filter| filter["name"] }].join(" "))
        [method,path,op,filters,primary,summary,secondary]
      end.compact
    end
  end

  def search(query,offset,actor,coverage:)
    mode=query.fetch("metodo","GET").upcase
    raise Invalid,"Use GET, POST o TODOS." unless %w[GET POST TODOS].include?(mode)
    limit=query.fetch("limit","8").to_s
    term=query.fetch("q","")
    raise Invalid,"Use hasta 240 caracteres y un límite de 1 a 20." unless term.length<=240 && /\A\d{1,2}\z/.match?(limit) && (1..20).cover?(limit.to_i)
    words=self.class.tokens(term)
    results=@operations.map do |method,path,op,filters,primary,summary,secondary|
      next unless mode=="TODOS" || mode==method.upcase
      next unless yield(method,path,op)
      score=words.sum do |word|
        (primary.include?(word) ? 5 : 0) + (summary.include?(word) ? 3 : 0) + (secondary.include?(word) ? 1 : 0)
      end
      next if !words.empty? && score.zero?
      item={"metodo"=>method.upcase,"ruta"=>path,"resumen"=>op.fetch("summary",op.fetch("operationId",path)),
            "parametros"=>filters,"requiere_cuerpo"=>op.dig("requestBody","required")==true}
      item["uso"]=op["x-uso"] if op["x-uso"]
      [score,item]
    end.compact
    results.sort_by! { |score,item| [-score,item.fetch("ruta"),item.fetch("metodo")] }
    today=Date.today
    {"consulta"=>term,"ubicacion"=>actor["location"],"fecha_local"=>today.iso8601,
     "ayer"=>today.prev_day.iso8601,"zona_horaria"=>ENV.fetch("ANAQUEL_ZONA","America/Mexico_City"),
     "cobertura_historica"=>coverage,"version"=>@version,"total"=>results.length,
     "siguiente"=>((offset+limit.to_i) if offset+limit.to_i<results.length),
     "operaciones"=>results.slice(offset,limit.to_i).to_a.map(&:last)}
  end
end
