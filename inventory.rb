require_relative "inventory_sources"

module StockOperations
  include InventorySources
  def inventory_overview
    allow("gerencia","almacen")
    row=db.one(<<~SQL,location,now,location)
      WITH reserved AS (
        SELECT l.book,SUM(l.quantity) AS held FROM customer_holds h JOIN hold_lines l ON l.hold_id=h.id
        WHERE h.location=? AND h.state='activo' AND h.expires_at>? GROUP BY l.book
      ), balances AS (
        SELECT s.quantity,b.price,b.cost,s.quantity-COALESCE(r.held,0) AS available
        FROM stock s JOIN books b ON b.id=s.book LEFT JOIN reserved r ON r.book=s.book WHERE s.location=?
      )
      SELECT COUNT(*) AS articulos,
        CAST(SUM(CASE WHEN quantity>0 THEN quantity*price ELSE 0 END) AS TEXT) AS valor_lista_centavos,
        CAST(SUM(CASE WHEN quantity>0 THEN quantity*cost ELSE 0 END) AS TEXT) AS valor_positivo_centavos,
        COUNT(CASE WHEN quantity>0 AND cost IS NULL THEN 1 END) AS productos_sin_costo,
        COUNT(CASE WHEN quantity>0 AND price IS NULL THEN 1 END) AS productos_sin_precio,
        SUM(CASE WHEN quantity>0 THEN quantity ELSE 0 END) AS unidades_en_existencia,
        CAST(SUM(CASE WHEN available>0 THEN available ELSE 0 END) AS text) AS unidades_vendibles,
        SUM(quantity) AS unidades_fisicas_netas,CAST(SUM(available) AS text) AS unidades_disponibles_netas,
        SUM(CASE WHEN quantity>0 THEN 1 ELSE 0 END) AS positivos,
        SUM(CASE WHEN quantity=0 THEN 1 ELSE 0 END) AS cero,
        SUM(CASE WHEN quantity<0 THEN 1 ELSE 0 END) AS negativos,
        SUM(CASE WHEN quantity=1 THEN 1 ELSE 0 END) AS ultimo_ejemplar,
        (SELECT COUNT(*) FROM reserved) AS articulos_apartados,
        (SELECT CAST(SUM(held) AS text) FROM reserved) AS unidades_apartadas
      FROM balances
    SQL
    row.transform_values(&:to_i).merge("ubicacion"=>location)
  end

  # The list and the aggregate share the same complete match set. Only the list sorts and pages it.
  def catalog_selection(term,saldo,order,filters,at,balances:false,suggest:false,prefer_code:false)
    stock_filters={"local"=>"","negativo"=>" AND st.quantity<0","cero"=>" AND st.quantity=0",
      "positivo"=>" AND st.quantity>0","ultimo"=>" AND st.quantity=1","apartado"=>""}
    raise Invalid,"Filtro de saldo desconocido" if saldo && !stock_filters.key?(saldo)
    raise Invalid,"Orden de catálogo desconocido" unless [nil,"titulo","existencias"].include?(order)
    allow("gerencia","almacen") if saldo || order=="existencias"
    tables="books b";scope=[]
    if saldo || order=="existencias" || balances
      tables+=(saldo ? " JOIN " : " LEFT JOIN ")+"stock st ON st.book=b.id AND st.location=?"+stock_filters.fetch(saldo,"")
      scope<<location
      if saldo=="apartado"
        tables+=" JOIN (SELECT DISTINCT l.book FROM hold_lines l JOIN customer_holds h ON h.id=l.hold_id WHERE h.location=? AND h.state='activo' AND h.expires_at>?) held ON held.book=b.id"
        scope.concat([location,at])
      end
    end
    conditions,bindings=BookFilters.conditions(filters)
    if !filters["articulo"].to_s.empty?
      conditions+=" AND b.id=?"
      bindings<<filters["articulo"]
    end
    fields=balances ? "b.id,st.book AS local_book,b.title,b.author,b.price,b.cost,COALESCE(st.quantity,0) AS physical" : "b.*"
    ranked=order=="existencias" && !%w[positivo cero negativo ultimo].include?(saldo)
    rank=ranked ? ",CASE WHEN st.quantity>0 THEN 0 ELSE 1 END AS stock_rank" : ""
    sort=[("scan_match DESC" unless term.empty?),("stock_rank" if ranked),"title","id"].compact.join(",")
    if term.empty?
      return ["SELECT #{fields},0 AS scan_match#{rank} FROM #{tables} WHERE #{conditions}",[*scope,*bindings],sort]
    end
    raise Invalid,"Búsqueda demasiado larga" if term.size>240
    if prefer_code
      hits,hit_args=BookISBN.scan_hits(term)
      selection="SELECT #{fields},matched.scan_priority AS scan_match#{rank} FROM #{tables} JOIN (#{hits}) matched ON matched.book=b.id WHERE #{conditions}"
      arguments=[*scope,*hit_args,*bindings]
      return [selection,arguments,sort] if db.one("SELECT 1 FROM (#{selection}) found LIMIT 1",*arguments)
      exact="1=0"
      args=[]
    else
      equivalents=BookISBN.equivalents(term)
      variants=([term]+equivalents).uniq
      slots=Array.new(variants.size,"?").join(",")
      exact="b.code=? OR b.isbn=? OR b.id IN (SELECT a.book FROM book_aliases a WHERE a.value IN (#{slots}))"
      args=[term,term,*variants]
      unless equivalents.empty?
        exact+=" OR UPPER(REPLACE(REPLACE(b.isbn,'-',''),' ','')) IN ("+Array.new(equivalents.size,"?").join(",")+")"
        args.concat(equivalents)
      end
    end
    words=term.split.uniq
    text_match=Array.new(words.size,"(anaquel_buscar(title) LIKE ? ESCAPE '!' OR anaquel_buscar(author) LIKE ? ESCAPE '!')").join(" AND ")
    word_args=words.flat_map{|word|[BookFilters.pattern(word)]*2}
    if prefer_code && db.postgres
      predicate,grams=BookFilters.indexed_fragments(words.map{|word|BookFilters.normalize(word)})
      text_match="#{predicate} AND (#{text_match})" if predicate
      word_args=grams+word_args
    end
    code_match=""
    prefixes=[]
    if suggest && words.size==1
      prefix=BookFilters.pattern(term).delete_prefix("%")
      code_match=" OR anaquel_buscar(code) LIKE ? ESCAPE '!' OR isbn LIKE ? ESCAPE '!'"
      prefixes=[prefix,prefix]
    end
    matches=<<~SQL
      SELECT * FROM (SELECT #{fields},CASE WHEN #{exact} THEN 1 ELSE 0 END AS scan_match#{rank}
        FROM #{tables} WHERE #{conditions}) matches
      WHERE scan_match=1 OR (#{text_match})#{code_match}
    SQL
    [matches,[*args,*scope,*bindings,*word_args,*prefixes],sort]
  end

  def sorted_inventory_page(matches,args,filters,at,offset)
    columns={"titulo"=>"anaquel_buscar(title)","codigo"=>"anaquel_buscar(code)",
      "fisico"=>"physical_quantity","apartado"=>"held_units","disponible"=>"quantity","modalidad"=>"clasificacion"}
    %w[editorial distribuidor].zip(%w[effective_book_publishers effective_book_distributors]).each do |key,relation|
      columns[key]="(SELECT MIN(anaquel_buscar(f.label)) FROM #{relation} f WHERE f.book=inventory_rows.id AND NULLIF(TRIM(f.label),'') IS NOT NULL)"
    end
    field=columns[filters["ordenar"]];direction=filters.fetch("direccion","asc")
    raise Invalid,"Orden de columna desconocido" unless field && %w[asc desc].include?(direction)
    if filters["ordenar"]=="modalidad"
      prefix,args=ownership_query(matches,args)
      prefix+=", matches AS (SELECT chosen.*,classified.clasificacion FROM chosen JOIN classified ON classified.id=chosen.id)"
    else
      prefix="WITH matches AS ("+matches+")"
    end
    result=db.rows(<<~SQL,*args,location,at,location,offset)
      #{prefix}, held AS (
        SELECT l.book,CAST(SUM(l.quantity) AS BIGINT) AS units FROM hold_lines l JOIN customer_holds h ON h.id=l.hold_id
        WHERE h.location=? AND h.state='activo' AND h.expires_at>? GROUP BY l.book
      ), inventory_rows AS (
        SELECT m.*,COALESCE(s.quantity,0) AS physical_quantity,COALESCE(r.units,0) AS held_units,
          COALESCE(s.quantity,0)-COALESCE(r.units,0) AS quantity FROM matches m
        LEFT JOIN stock s ON s.book=m.id AND s.location=? LEFT JOIN held r ON r.book=s.book
      )
      SELECT * FROM inventory_rows ORDER BY #{field} #{direction.upcase} NULLS LAST,id ASC LIMIT 50 OFFSET ?
    SQL
    result.each{|r|r.delete("held_units")}
    result
  end

  def inventory_selection(params)
    allow("gerencia","almacen")
    scope=params["alcance"]
    raise Invalid,"Alcance de inventario desconocido" unless [nil,"catalogo","local"].include?(scope)
    saldo=params["saldo"] || ("local" if scope=="local")
    at=now
    matches,args,_order=catalog_selection(params.fetch("q","").strip,saldo,nil,params,at,balances:true)
    breakdown=params["desglose"]
    raise Invalid,"Desglose de inventario desconocido" unless [nil,"comercial"].include?(breakdown)
    dimension=params["area"].to_s.empty? ? "area" : "subcategoria"
    join=breakdown ? " JOIN effective_book_business v ON v.book=m.id" : ""
    key=dimension=="area" ? "v.area" : "anaquel_buscar(v.subcategory)"
    label=dimension=="area" ? "v.area" : "MIN(v.subcategory)"
    group=breakdown ? " GROUP BY #{key}" : ""
    fields=breakdown ? "#{label} AS etiqueta," : ""
    rows=db.rows(<<~SQL,*args,location,at)
      WITH matches AS (#{matches}), reserved AS (
        SELECT l.book,SUM(l.quantity) AS held FROM hold_lines l JOIN customer_holds h ON h.id=l.hold_id
        WHERE h.location=? AND h.state='activo' AND h.expires_at>? GROUP BY l.book
      ), balances AS (
        SELECT m.id,m.physical,m.price,m.cost,COALESCE(r.held,0) AS held,m.physical-COALESCE(r.held,0) AS available
        FROM matches m LEFT JOIN reserved r ON r.book=m.local_book
      )
      SELECT #{fields}COUNT(*) AS articulos,
        CAST(SUM(CASE WHEN physical>0 THEN physical*price ELSE 0 END) AS TEXT) AS valor_lista_centavos,
        CAST(SUM(CASE WHEN physical>0 THEN physical*cost ELSE 0 END) AS TEXT) AS valor_positivo_centavos,
        COUNT(CASE WHEN physical>0 AND cost IS NULL THEN 1 END) AS productos_sin_costo,
        COUNT(CASE WHEN physical>0 AND price IS NULL THEN 1 END) AS productos_sin_precio,CAST(SUM(physical) AS TEXT) AS unidades_fisicas,CAST(SUM(held) AS TEXT) AS unidades_apartadas,
        CAST(SUM(available) AS TEXT) AS unidades_disponibles,CAST(SUM(CASE WHEN physical>0 THEN physical ELSE 0 END) AS TEXT) AS en_existencia,
        CAST(SUM(CASE WHEN physical<0 THEN -physical ELSE 0 END) AS TEXT) AS deficit,
        SUM(CASE WHEN available>0 THEN 1 ELSE 0 END) AS positivos,SUM(CASE WHEN available=0 THEN 1 ELSE 0 END) AS cero,
        SUM(CASE WHEN available<0 THEN 1 ELSE 0 END) AS negativos FROM balances m #{join} #{group}
    SQL
    totals=%w[articulos valor_positivo_centavos productos_sin_costo valor_lista_centavos productos_sin_precio unidades_fisicas unidades_apartadas unidades_disponibles positivos cero negativos].to_h{|field|[field,0]}
    groups=rows.map do |row|
      name=row.delete("etiqueta")
      metrics=row.transform_values(&:to_i)
      totals.each_key{|field|totals[field]+=metrics.fetch(field)}
      metrics.slice("articulos","en_existencia","deficit","unidades_apartadas","unidades_fisicas","unidades_disponibles").merge(
        "valor"=>name || BookFilters::MISSING)
    end
    totals["disponibilidad"]=%w[positivos cero negativos].to_h{|k|[k,totals.delete(k)]}
    totals["ubicacion"]=location
    totals["comercial"]={"dimension"=>dimension,"grupos"=>groups.sort_by{|g|[-g["en_existencia"],g["valor"]]}} if breakdown
    totals
  end

  def add_location(body)
    allow("gerencia")
    name=description(body,"name")
    raise Invalid,"La ubicación ya existe" if db.one("SELECT location FROM stock WHERE location=? LIMIT 1",name)
    result=db.one("INSERT INTO locations(name) VALUES(?) ON CONFLICT(name) DO NOTHING RETURNING name",name)
    raise Invalid,"La ubicación ya existe" unless result
    result
  end
  def description(body,key)
    value=body[key]
    raise Invalid,"Falta #{key}" unless value.is_a?(String) && value.strip.size.between?(1,240)
    value.strip
  end
  def active_shift(body)
    shift=current_shift(true)
    raise Invalid,"Turno cerrado o distinto" unless shift && shift["id"]==body.fetch("shift")
    shift
  end
  def cash_entry(body)
    allow("caja","gerencia")
    shift=active_shift(body)
    amount=integer(body.fetch("amount"),1)
    direction=body.fetch("direction")
    raise Invalid,"Movimiento de caja inválido" unless %w[entrada salida].include?(direction)
    id=SecureRandom.uuid
    db.rows("INSERT INTO cash_entries VALUES(?,?,?,?,?,?)",id,shift["id"],now,operator,description(body,"reason"),direction=="entrada" ? amount : -amount)
    {"id"=>id,"arqueo"=>summary(shift)}
  end
  def cash_entry_receipt(id)
    allow("caja","gerencia","contabilidad")
    entry=db.one(<<~SQL,id,location)
      SELECT e.id,e.amount AS importe_centavos,CASE WHEN e.amount>0 THEN 'entrada' ELSE 'salida' END AS tipo,
        e.reason AS motivo,e.at AS fecha,e.shift AS turno,e.operator AS operador,t.cashier AS cajero,t.location AS ubicacion
      FROM cash_entries e JOIN shifts t ON t.id=e.shift WHERE e.id=? AND t.location=?
    SQL
    raise Invalid,"Movimiento de efectivo no disponible." unless entry
    raise Forbidden if role=="caja" && entry.fetch("cajero")!=operator
    entry
  end

  def move(book,loc,delta,kind,source,at,movement_id: nil)
    lock_book(book)
    db.rows("INSERT INTO stock(book,location,quantity) VALUES(?,?,0) ON CONFLICT(book,location) DO NOTHING",book,loc)
    row=db.one("UPDATE stock SET quantity=quantity+? WHERE book=? AND location=? AND (quantity+?>=0 OR ?>0) RETURNING quantity",delta,book,loc,delta,delta)
    raise Invalid,"Existencias insuficientes" unless row
    protect_committed_stock(book,loc,row["quantity"],check_ownership:true) if delta<0
    movement_id ||= SecureRandom.uuid
    db.rows("INSERT INTO movements VALUES(?,?,?,?,?,?,?,?)",movement_id,book,loc,delta,kind,source,operator,at)
    if %w[devolucion_proveedor consignacion_devolucion].include?(kind)
      db.rows("INSERT INTO supplier_return_item_snapshots(movement,title,code,isbn) SELECT ?,title,code,isbn FROM books WHERE id=?",movement_id,book)
    end
    row["quantity"]
  end
  def refundable_payments(sale)
    db.rows(<<~SQL,sale,sale)
      WITH returned AS (
        SELECT p.method,SUM(p.amount) AS amount FROM refund_payments p JOIN refunds r ON r.id=p.refund
        WHERE r.sale=? GROUP BY p.method
      )
      SELECT p.method AS medio,p.amount AS cobrado,p.amount-CAST(COALESCE(r.amount,0) AS bigint) AS disponible,c.tarjeta_tipo
      FROM payments p LEFT JOIN returned r ON r.method=p.method
      LEFT JOIN sale_card_types c ON c.sale=p.sale AND c.method=p.method WHERE p.sale=? ORDER BY p.method
    SQL
  end

  def refund_availability(sale)
    allow("caja","gerencia")
    db.transaction(read_only:true) do
      raise Invalid,"Abra su turno para consultar una devolución" unless current_shift
      source=db.one("SELECT s.id FROM sales s JOIN shifts t ON t.id=s.shift WHERE s.id=? AND t.location=?",sale,location)
      raise Invalid,"Ticket no disponible" unless source
      lines=db.rows(<<~SQL,sale,sale)
        WITH returned AS (SELECT book,SUM(quantity) AS units FROM refunds WHERE sale=? GROUP BY book)
        SELECT l.book AS articulo,l.code AS codigo,l.title AS titulo,l.price AS precio,l.quantity AS vendidas,d.discount AS promocion,d.list_price AS precio_lista,
          l.quantity-CAST(COALESCE(r.units,0) AS bigint) AS disponibles
        FROM sale_lines l LEFT JOIN returned r ON r.book=l.book
        LEFT JOIN sale_discounts d ON d.sale=l.sale AND d.book=l.book WHERE l.sale=? ORDER BY l.title,l.book
      SQL
      lines.each(&:compact!)
      {"venta"=>sale,"partidas"=>lines,"pagos"=>refundable_payments(sale)}
    end
  end

  def refund_receipt(id)
    allow("caja","gerencia","contabilidad")
    db.transaction(read_only:true) do
      row=native_refund_detail(id)
      raise ReceiptUnavailable.new("DEVOLUCION_NO_DISPONIBLE","Devolución no disponible.") unless row
      paid=row.fetch("payments")
      unless row["price"] && row["price"]*row["quantity"]==row["amount"] && !paid.empty? && paid.sum{|p|p["amount"]}==row["amount"]
        raise Invalid,"No se puede verificar el importe de esta devolución con la partida vendida y sus pagos."
      end
      row
    end
  end

  private def native_refund_detail(id)
    row=db.one(<<~SQL,id,location)
      SELECT r.id,r.shift,r.sale,r.book,r.quantity,r.amount,r.at,r.reason,t.cashier,t.location,l.title,l.code,l.price,d.discount,d.list_price,original.id AS original_shift
      FROM refunds r JOIN shifts t ON t.id=r.shift
      LEFT JOIN sales s ON s.id=r.sale LEFT JOIN shifts original ON original.id=s.shift AND original.location=t.location
      LEFT JOIN sale_lines l ON l.sale=r.sale AND l.book=r.book
      LEFT JOIN sale_discounts d ON d.sale=l.sale AND d.book=l.book WHERE r.id=? AND t.location=?
    SQL
    return unless row
    raise Invalid,"Devolución no disponible." unless row.delete("original_shift")
    raise Forbidden if role=="caja" && row["cashier"]!=operator
    unless row["discount"]
      row.delete("discount")
      row.delete("list_price")
    end
    payments=db.rows(<<~SQL,row["sale"],id)
      SELECT p.method,p.amount,c.tarjeta_tipo,v.referencia AS referencia_terminal FROM refund_payments p
      LEFT JOIN sale_card_types c ON c.sale=? AND c.method=p.method AND p.amount>0
      LEFT JOIN refund_terminal_refs v ON v.refund=p.refund AND v.method=p.method AND p.amount>0
      WHERE p.refund=? ORDER BY p.method
    SQL
    payments.each(&:compact!)
    row.merge("payments"=>payments)
  end

  def refund(body)
    allow("caja","gerencia")
    shift=active_shift(body)
    sale,book=body.fetch("sale"),body.fetch("book")
    source=db.one("SELECT * FROM sales WHERE id=?"+db.lock,sale)
    raise Invalid,"Venta no disponible en esta ubicación" unless source && db.one("SELECT id FROM shifts WHERE id=? AND location=?",source["shift"],location)
    line=db.one("SELECT * FROM sale_lines WHERE sale=? AND book=?",sale,book)
    raise Invalid,"Partida desconocida" unless line
    lock_book(book)
    qty=integer(body.fetch("quantity"),1,9999)
    prior=db.one("SELECT COALESCE(SUM(quantity),0) AS q FROM refunds WHERE sale=? AND book=?",sale,book)
    raise Invalid,"Cantidad superior a la vendida" if qty+prior["q"].to_i>line["quantity"]
    amount=qty*line["price"]
    pay=body.fetch("payments")
    raise Invalid,"Importes de devolución inválidos" unless pay.is_a?(Hash) && !pay.empty? && (pay.keys-%w[efectivo tarjeta]).empty? && pay.values.sum { |v| integer(v) }==amount
    reference=terminal_reference(body,pay)
    raise Invalid,"La devolución conserva el tipo de tarjeta del ticket" if body.key?("tarjeta_tipo")
    balances=refundable_payments(sale).to_h{|p|[p.fetch("medio"),p.fetch("disponible")]}
    raise Invalid,"El reembolso supera el saldo del medio de pago" unless pay.all?{|method,cents|balances.key?(method) && cents<=balances[method]}
    id,at=SecureRandom.uuid,now
    db.rows("INSERT INTO refunds VALUES(?,?,?,?,?,?,?,?)",id,shift["id"],sale,book,qty,amount,at,description(body,"reason"))
    pay.each { |method,cents| db.rows("INSERT INTO refund_payments VALUES(?,?,?)",id,method,cents) }
    db.rows("INSERT INTO refund_terminal_refs(refund,referencia) VALUES(?,?)",id,reference) if reference
    move(book,location,qty,"devolucion_cliente",id,at)
    reverse_consignment_sale(book,sale,id,qty,at)
    result={"id"=>id,"venta"=>sale,"reembolso"=>amount}
    result["referencia_terminal"]=reference if reference
    if pay.fetch("tarjeta",0)>0
      card=db.one("SELECT tarjeta_tipo FROM sale_card_types WHERE sale=?",sale)
      result.merge!(card) if card
    end
    result
  end
  def physical_movement_revisions(ids)
    return {} if ids.empty?
    binds=Array.new(ids.length,"?").join(",")
    db.rows(<<~SQL,location,*ids).to_h{|r|r.values_at("book","revision_movimientos")}
      SELECT book,COUNT(*) AS revision_movimientos FROM movements
      WHERE location=? AND book IN (#{binds}) AND delta<>0 GROUP BY book
    SQL
  end
  private :physical_movement_revisions

  def post_physical_count(lines,reference,reason)
    ordered=lines.sort_by { |line| line.fetch("book") }
    observations=ordered.map do |line|
      revision=integer(line["revision_movimientos"],0,9_007_199_254_740_991) if line.key?("revision_movimientos")
      [line.fetch("book"),integer(line.fetch("expected"),-999_999_999),integer(line.fetch("quantity")),revision]
    end
    ids=observations.map(&:first)
    bind=Array.new(ids.size,"?").join(",")
    # Stock-changing operations and holds lock the catalog rows, including
    # products that have no stock row yet. Use the same bytewise order as sales.
    order=db.postgres ? 'COLLATE "C"' : 'COLLATE BINARY'
    locked=db.rows("SELECT id FROM books WHERE id IN (#{bind}) ORDER BY id #{order}"+db.lock,*ids)
    raise Invalid,"Artículo desconocido" unless locked.size==ids.size
    balances=db.rows("SELECT book,quantity FROM stock WHERE location=? AND book IN (#{bind}) ORDER BY book #{order}"+db.lock,location,*ids)
      .to_h { |r| [r.fetch("book"),r.fetch("quantity")] }
    tracked=observations.select{|_,_,_,revision|revision}.map(&:first)
    revisions=physical_movement_revisions(tracked)
    changes=observations.each_with_object([]) do |(book,expected,_,observed_revision),stale|
      current=balances.fetch(book,0)
      revision=revisions.fetch(book,0)
      next if current==expected && (observed_revision.nil? || observed_revision==revision)
      change={"book"=>book,"expected"=>expected,"current"=>current}
      change["revision_movimientos"]=revision if observed_revision
      stale<<change
    end
    raise StockCountChanged.new(changes) unless changes.empty?

    at=now
    holds=db.rows(<<~SQL,location,at,*ids).to_h { |r| [r.fetch("book"),r.fetch("held").to_i] }
      SELECT l.book,SUM(l.quantity) AS held FROM hold_lines l JOIN customer_holds h ON h.id=l.hold_id
      WHERE h.location=? AND h.state='activo' AND h.expires_at>? AND l.book IN (#{bind}) GROUP BY l.book
    SQL
    ownership=ids.each_slice(100).flat_map { |part| ownership_for(part) }.to_h do |row|
      [row.fetch("id"),[row.fetch("supplier_units").to_i,row.fetch("consignacion").to_i].max]
    end
    observations.each do |book,_,counted|
      raise Invalid,"El conteo dejaría ejemplares apartados sin existencias." if counted<holds.fetch(book,0)
      raise Invalid,"El conteo quedaría por debajo de las unidades en consignación." if counted<ownership.fetch(book)
    end

    document=SecureRandom.uuid
    first_movement=nil
    db.rows("INSERT INTO stock_documents VALUES(?,?,?,?,?,?,?)",document,operator,at,location,"conteo",reference,reason)
    observations.each do |book,expected,counted|
      delta=counted-expected
      movement=SecureRandom.uuid
      move(book,location,delta,"conteo",document,at,movement_id:movement)
      db.rows("INSERT INTO stock_count_lines(document,book,movement,expected,counted,delta) VALUES(?,?,?,?,?,?)",
        document,book,movement,expected,counted,delta)
      first_movement ||= movement
    end
    {"id"=>document,"tipo"=>"conteo","referencia"=>reference,"movimiento_documentado"=>first_movement}
  end
  private :post_physical_count

  def inventory(body)
    allow("almacen","gerencia")
    kind=body.fetch("kind")
    raise Invalid,"Tipo de movimiento inválido" unless %w[recepcion devolucion_proveedor traslado conteo ajuste].include?(kind)
    allow("gerencia") if kind=="ajuste"
    reason,ref=description(body,"reason"),description(body,"reference")
    destination=kind=="traslado" ? description(body,"destination") : nil
    if destination
      known=db.one("SELECT name FROM locations WHERE name=? UNION SELECT location FROM stock WHERE location=? LIMIT 1",destination,destination)
      raise Invalid,"Destino inválido" if destination==location || !known
    end
    lines=body.fetch("lines")
    raise Invalid,"Partidas inválidas" unless lines.is_a?(Array) && lines.size.between?(1,500) && lines.all? { |l| l.is_a?(Hash) && l["book"].is_a?(String) }
    raise Invalid,"Partida duplicada" unless lines.map { |l| l["book"] }.uniq.size==lines.size
    return post_physical_count(lines,ref,reason) if kind=="conteo"
    id,at=SecureRandom.uuid,now
    db.rows("INSERT INTO stock_documents VALUES(?,?,?,?,?,?,?)",id,operator,at,location,kind,ref,reason)
    lines.sort_by { |l| l["book"] }.each do |l|
      book=l["book"]
      raise Invalid,"Artículo desconocido" unless db.one("SELECT id FROM books WHERE id=?"+db.lock,book)
      case kind
      when "ajuste"
        delta=integer(l.fetch("delta"),-9999,9999)
      else
        qty=integer(l.fetch("quantity"),1,9999)
        delta=kind=="recepcion" ? qty : -qty
      end
      move(book,location,delta,kind,id,at)
      move(book,destination,qty,kind,id,at) if destination
    end
    {"id"=>id,"tipo"=>kind,"referencia"=>ref}
  end
end
