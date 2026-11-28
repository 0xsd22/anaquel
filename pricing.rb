module Pricing
  def add_book(body)
    allow("gerencia")
    code,title=description(body,"code"),description(body,"title")
    author=body.fetch("author","")
    raise Invalid,"Autor inválido" unless author.is_a?(String) && author.strip.length<=240 && !author.match?(/[[:cntrl:]]/)
    isbn=body["isbn"]
    raise Invalid,"ISBN inválido" unless isbn.nil? || (isbn.is_a?(String) && isbn.size.between?(1,32))
    id="c10_"+SecureRandom.uuid
    price=integer(body.fetch("price"))
    cost=body["cost"] && integer(body["cost"])
    result=db.one("INSERT INTO books VALUES(?,?,?,?,?,?,?) ON CONFLICT(code) DO NOTHING RETURNING id",id,isbn,code,title,author.strip,price,cost)
    raise Invalid,"El código ya existe" unless result
    db.rows("INSERT INTO stock VALUES(?,?,0)",id,location)
    db.rows("INSERT INTO book_catalog_metadata(book,catalog_added_on) VALUES(?,?)",id,Date.today.iso8601)
    facets=body.slice(*BookBibliography::CATALOG_CLASSIFICATION_FIELDS)
    result["bibliografia"]=edit_book_bibliography(facets.merge("book"=>id,"version"=>0)) unless facets.empty?
    result
  end
  OPEN_PRICE_ACTION="catalogo/precio-abierto"
  COST_ACTION="catalogo/costo"

  def catalog_cost_review(query)
    allow("gerencia","contabilidad")
    before=query["antes_de"]
    if before && !(before.is_a?(String) && before.match?(/\A[1-9][0-9]{0,9}\z/) && before.to_i<=2_147_483_647)
      raise Invalid,"La página del historial de costos es inválida."
    end
    db.transaction(read_only:true) do
      cost_detail(local_pricing_book(query["articulo"]),before && before.to_i)
    end
  end

  def change_catalog_cost(body)
    allow("gerencia","contabilidad")
    unless body.keys.sort==%w[anterior articulo costo referencia revision]
      raise Invalid,"Indique artículo, revisión, costo anterior, nuevo costo y referencia."
    end
    version=integer(body["revision"],0,2_147_483_646)
    previous=body["anterior"]
    cost=body["costo"]
    integer(previous,0,9_223_372_036_854_775_807) unless previous.nil?
    integer(cost) unless cost.nil?
    reference=body["referencia"]
    unless reference.is_a?(String) && reference.valid_encoding? && reference.strip.size.between?(1,240) && !reference.match?(/[[:cntrl:]]/)
      raise Invalid,"Indique una referencia de hasta 240 caracteres."
    end
    book=local_pricing_book(body["articulo"],lock:true)
    id=book.fetch("id")
    raise Invalid,"El costo es compartido y solo se puede consultar desde esta ficha." unless exclusive_cost_book?(id)
    raise CatalogCostChanged unless book.fetch("cost")==previous && cost_revision(id)==version
    raise Invalid,"El artículo ya tiene ese costo." if cost==previous
    db.rows("INSERT INTO catalog_cost_reviews(location,book,revision,previous_cost,cost,reference,operator,at) VALUES(?,?,?,?,?,?,?,?)",
      location,id,version+1,previous,cost,reference.strip,operator,now)
    db.rows("UPDATE books SET cost=? WHERE id=?",cost,id)
    cost_detail(book.merge("cost"=>cost),nil)
  end

  def exclusive_cost_book?(book)
    !db.one("SELECT 1 FROM stock WHERE book=? AND location<>? LIMIT 1",book,location)
  end

  def cost_revision(id)
    db.one("SELECT COALESCE(MAX(revision),0) AS revision FROM catalog_cost_reviews WHERE location=? AND book=?",location,id).fetch("revision")
  end

  def cost_detail(book,before)
    id=book.fetch("id")
    sql="SELECT revision,previous_cost AS anterior,cost AS costo,reference AS referencia,operator AS operador,at AS fecha FROM catalog_cost_reviews WHERE location=? AND book=?"
    rows=db.rows(sql+(before ? " AND revision<?" : "")+" ORDER BY revision DESC LIMIT 51",location,id,*[before].compact)
    page=rows.first(50)
    {"articulo"=>id,"codigo"=>book.fetch("code"),"titulo"=>book.fetch("title"),"sucursal"=>location,
      "costo"=>book.fetch("cost"),"revision"=>cost_revision(id),"editable"=>exclusive_cost_book?(id),
      "historial"=>page,"siguiente"=>(page.last.fetch("revision") if rows.size>50)}
  end
  private :exclusive_cost_book?,:cost_revision,:cost_detail

  def open_price_review(query)
    allow("gerencia")
    before=query["antes_de"]
    if before && !(before.is_a?(String) && before.match?(/\A[1-9][0-9]{0,9}\z/) && before.to_i<=2_147_483_647)
      raise Invalid,"La página del historial de precios es inválida."
    end
    db.transaction(read_only:true) do
      open_price_detail(local_pricing_book(query["articulo"]),before && before.to_i)
    end
  end

  def configure_open_price(body)
    allow("gerencia")
    unless body.keys.sort==%w[activo articulo motivo revision] && [true,false].include?(body["activo"])
      raise Invalid,"Indique el artículo, el modo de precio, la revisión y el motivo."
    end
    reason=body["motivo"]
    unless reason.is_a?(String) && reason.valid_encoding? && reason.strip.size.between?(1,240) && !reason.match?(/[[:cntrl:]]/)
      raise Invalid,"Indique un motivo de hasta 240 caracteres."
    end
    version=integer(body["revision"],0,2_147_483_646)
    book=local_pricing_book(body["articulo"],lock:true)
    current=db.one("SELECT revision,active FROM open_price_reviews WHERE location=? AND book=? ORDER BY revision DESC LIMIT 1",location,book["id"])
    conflict="El modo de precio cambió. Actualice la ficha del producto."
    raise Invalid,conflict unless version==(current ? current.fetch("revision") : 0)
    active=body.fetch("activo")
    raise Invalid,"El producto ya tiene ese modo de precio." if active==(current && current.fetch("active")==1 || false)
    args=[location,book.fetch("id"),version+1,active ? 1 : 0,reason.strip,operator,now]
    saved=db.one(<<~SQL,*args)
      INSERT INTO open_price_reviews(location,book,revision,active,reason,operator,at) VALUES(?,?,?,?,?,?,?)
      ON CONFLICT(location,book,revision) DO NOTHING RETURNING revision
    SQL
    raise Invalid,conflict unless saved
    open_price_detail(book,nil)
  end

  # Use the charged price on sale_lines for receipts, returns, margin, fiscal
  # generation and reports. The optional evidence records its authorization.
  def apply_checkout_price!(book,item,at)
    apply_discounts([book],at)
    attach_open_price([book],at)
    if book.fetch("precio_abierto")
      unless item["precio_abierto_revision"].is_a?(Integer) && item["precio_abierto_revision"]==book.fetch("precio_abierto_revision")
        raise Invalid,"Confirme el precio unitario y el modo vigente del producto."
      end
      quoted=item["price"]
      unless quoted.is_a?(Integer) && quoted.between?(1,999_999_999)
        raise Invalid,"El precio capturado debe estar entre 1 y 999999999 centavos."
      end
      book["precio_catalogo"]=book["price"]
      book["price"]=quoted
    else
      raise Invalid,"El producto requiere su precio fijo vigente." if item.key?("precio_abierto_revision")
      raise Invalid,"Precio pendiente de verificar" if book["price"].nil?
      raise Invalid,"El precio ha cambiado" unless integer(item.fetch("price"))==book["price"]
    end
  end

  def attach_open_price(books,at)
    return books if books.empty?
    ids=books.map{|book|book.fetch("id")}
    terms=db.rows(<<~SQL,at,at,location,*ids).to_h{|r|[r.fetch("book"),r]}
      SELECT p.book,p.revision,p.active,CASE WHEN EXISTS (
        SELECT 1 FROM discounts d WHERE d.location=p.location AND d.book=b.id
          AND d.starts<=? AND d.ends>? AND d.price<b.price
      ) THEN 1 ELSE 0 END AS promo
      FROM open_price_reviews p JOIN books b ON b.id=p.book WHERE p.location=? AND p.book IN (#{Array.new(ids.size,"?").join(",")})
        AND p.revision=(SELECT MAX(r.revision) FROM open_price_reviews r WHERE r.location=p.location AND r.book=p.book)
    SQL
    books.each do |book|
      config=terms[book.fetch("id")]
      book["precio_abierto_revision"]=config ? config.fetch("revision") : 0
      book["precio_abierto"]=!!(config && config.fetch("active")==1 && config.fetch("promo").zero?)
    end
    books
  end

  def local_pricing_book(id,lock:false)
    unless id.is_a?(String) && id.valid_encoding? && id.bytesize.between?(1,240) && !id.match?(/[[:cntrl:]]/)
      raise Invalid,"Indique el artículo del catálogo."
    end
    sql="SELECT b.id,b.price,b.cost,b.code,b.title FROM books b JOIN stock s ON s.book=b.id WHERE b.id=? AND s.location=?"
    sql+=" FOR UPDATE OF b" if lock && db.postgres
    db.one(sql,id,location) || raise(Invalid,"El artículo no está registrado en el inventario.")
  end

  def open_price_detail(book,before)
    id=book.fetch("id")
    sql="SELECT revision,active,reason AS motivo,operator AS operador,at AS fecha FROM open_price_reviews WHERE location=? AND book=?"
    latest=db.one(sql+" ORDER BY revision DESC LIMIT 1",location,id)
    history=db.rows(sql+(before ? " AND revision<?" : "")+" ORDER BY revision DESC LIMIT 51",location,id,*[before].compact)
    catalog_price=book.fetch("price")
    apply_discounts([book],now)
    promo=book.key?("discount")
    active=latest && latest.fetch("active")==1 || false
    page=history.first(50).map do |record|
      enabled=record.delete("active")==1
      record.merge("anterior"=>!enabled,"activo"=>enabled)
    end
    {"articulo"=>id,"sucursal"=>location,"codigo"=>book.fetch("code"),"titulo"=>book.fetch("title"),"precio_catalogo"=>catalog_price,
      "activo"=>active,"revision"=>(latest ? latest.fetch("revision") : 0),"promocion_vigente"=>promo,"precio_abierto"=>active && !promo,
      "historial"=>page,"siguiente"=>(page.last.fetch("revision") if history.size>50)}
  end
  private :local_pricing_book,:open_price_detail,:apply_checkout_price!,:attach_open_price

  def change_price(body)
    allow("gerencia")
    id=description(body,"book")
    current=db.one("SELECT price FROM books WHERE id=?"+db.lock,id)
    price=integer(body.fetch("price"))
    previous=body.fetch("previous")
    integer(previous) unless previous.nil?
    raise Invalid,"El precio cambió; actualice el catálogo" unless current && current["price"]==previous
    event=SecureRandom.uuid
    db.rows("INSERT INTO price_changes VALUES(?,?,?,?,?,?,?)",event,id,operator,now,current["price"],price,description(body,"reason"))
    db.rows("UPDATE books SET price=? WHERE id=?",price,id)
    {"id"=>event,"book"=>id,"price"=>price}
  end
  def discount(body)
    allow("gerencia")
    id=description(body,"book")
    price=integer(body.fetch("price"))
    book=db.one("SELECT price FROM books WHERE id=?"+db.lock,id)
    raise Invalid,"El descuento debe reducir el precio" unless book && book["price"] && price<book["price"]
    dates=%w[starts ends].map do |k|
      stamp=body.fetch(k)
      raise Invalid,"Indique fecha y zona horaria" unless stamp.is_a?(String) && stamp.match?(/(?:Z|[+-]\d{2}:\d{2})\z/)
      Time.iso8601(stamp).utc.iso8601(6)
    end
    start,finish=dates
    raise Invalid,"Período inválido" unless start<finish && finish>now
    raise Invalid,"Ya existe una promoción para ese período" if db.one("SELECT id FROM discounts WHERE book=? AND location=? AND starts<? AND ends>?",id,location,finish,start)
    promo=SecureRandom.uuid
    db.rows("INSERT INTO discounts VALUES(?,?,?,?,?,?,?,?,?)",promo,id,location,price,start,finish,description(body,"reason"),operator,now)
    {"id"=>promo,"book"=>id,"price"=>price,"starts"=>start,"ends"=>finish}
  end
  def apply_discounts(books,at)
    return if books.empty?
    index=books.to_h { |b| [b["id"],b] }
    params=(["?"]*books.length).join(",")
    db.rows("SELECT id,book,price FROM discounts WHERE location=? AND starts<=? AND ends>? AND book IN ("+params+")",location,at,at,*index.keys).each do |d|
      b=index.fetch(d["book"])
      next unless b["price"] && d["price"]<b["price"]
      b["list_price"],b["price"],b["discount"]=b["price"],d["price"],d["id"]
    end
  end
end
