require "time"

module StockCommitments
  def lock_book(book)
    record=db.one("SELECT id FROM books WHERE id=?"+db.lock,book)
    raise Invalid,"Artículo desconocido" unless record
  end

  def reserved_quantity(book,loc,at)
    db.one("SELECT COALESCE(SUM(l.quantity),0) AS qty FROM hold_lines l JOIN customer_holds h ON h.id=l.hold_id WHERE l.book=? AND h.location=? AND h.state='activo' AND h.expires_at>?",book,loc,at)["qty"].to_i
  end

  def consigned_quantity(book,loc)
    db.one("SELECT COALESCE(SUM(on_hand),0) AS qty FROM consignment_lots WHERE book=? AND location=?",book,loc)["qty"].to_i
  end

  # All callers changing availability hold the book lock until the document commits.
  def protect_committed_stock(book,loc,remaining,check_ownership:)
    raise Invalid,"Hay ejemplares apartados" if remaining < reserved_quantity(book,loc,now)
    if check_ownership && remaining < consigned_quantity(book,loc)
      raise Invalid,"Seleccione el lote en consignación para retirar estos ejemplares"
    end
  end

  def create_hold(body)
    allow("caja","gerencia")
    customer=description(body,"customer_ref")
    expiry=Time.iso8601(body.fetch("expires_at")).utc.iso8601(6)
    raise Invalid,"Indique un vencimiento con zona horaria" unless body["expires_at"].match?(/(?:Z|[+-]\d{2}:\d{2})\z/)
    lines=body.fetch("lines")
    raise Invalid,"Partidas de apartado inválidas" unless lines.is_a?(Array) && lines.size.between?(1,200) && lines.all? { |l| l.is_a?(Hash) && l["book"].is_a?(String) }
    raise Invalid,"Partida repetida" unless lines.map { |l| l["book"] }.uniq.size==lines.size
    lines=lines.sort_by { |l| l["book"] }
    lines.each { |l| lock_book(l["book"]) }
    at=now
    raise Invalid,"El vencimiento debe ser posterior a la reserva" unless expiry>at
    id=SecureRandom.uuid
    db.rows("INSERT INTO customer_holds(id,location,customer_ref,operator,created_at,expires_at,state) VALUES(?,?,?,?,?,?,'activo')",id,location,customer,operator,at,expiry)
    lines.each do |l|
      qty=integer(l.fetch("quantity"),1,9999)
      physical=db.one("SELECT quantity FROM stock WHERE book=? AND location=?",l["book"],location)
      available=physical ? physical["quantity"]-reserved_quantity(l["book"],location,at) : 0
      raise Invalid,"Ejemplares disponibles insuficientes" if available<qty
      db.rows("INSERT INTO hold_lines VALUES(?,?,?)",id,l["book"],qty)
    end
    hold_detail(id)
  end

  def hold_detail(id,lock=false)
    allow("caja","gerencia","almacen")
    h=db.one("SELECT * FROM customer_holds WHERE id=? AND location=?"+(lock ? db.lock : ""),id,location)
    raise Invalid,"Apartado no disponible" unless h
    h["state"]="vencido" if h["state"]=="activo" && h["expires_at"]<=now
    h["lines"]=db.rows("SELECT b.id,l.book,b.title,b.code,b.price,l.quantity FROM hold_lines l JOIN books b ON b.id=l.book WHERE l.hold_id=? ORDER BY l.book",id)
    at=now
    apply_discounts(h["lines"],at)
    attach_open_price(h["lines"],at)
    h
  end

  def list_holds(offset,term="",query={})
    allow("caja","gerencia","almacen")
    pattern="%#{term.downcase}%"
    sql=<<~SQL
      SELECT id,customer_ref,expires_at,CASE WHEN state='activo' AND expires_at<=? THEN 'vencido' ELSE state END AS state,sale
      FROM customer_holds h WHERE location=? AND (LOWER(customer_ref) LIKE ? OR LOWER(id) LIKE ?)
    SQL
    args=[now,location,pattern,pattern]
    if query.key?("articulo")
      sql+=" AND EXISTS (SELECT 1 FROM hold_lines l WHERE l.hold_id=h.id AND l.book=?)"
      args<<description(query,"articulo")
    end
    db.rows(sql+" ORDER BY created_at DESC,id LIMIT 50 OFFSET ?",*args,offset)
  end

  def release_hold(body)
    allow("caja","gerencia")
    h=hold_detail(body.fetch("hold"),true)
    raise Invalid,"El apartado ya fue cerrado" if h["closed_at"]
    h.fetch("lines").map{|line|line.fetch("book")}.sort.each{|book|lock_book(book)}
    state=h["state"]=="vencido" ? "vencido" : "liberado"
    db.rows("UPDATE customer_holds SET state=?,closed_at=?,closed_by=? WHERE id=?",state,now,operator,h["id"])
    hold_detail(h["id"])
  end

  def fulfill_hold(body)
    allow("caja","gerencia")
    # Acquire the shift lock in the same order as other sales.
    active_shift(body)
    h=hold_detail(body.fetch("hold"),true)
    h["lines"].each { |l| lock_book(l["book"]) }
    raise Invalid,"El apartado dejó de estar activo" unless h["state"]=="activo" && h["expires_at"]>now
    items=body.fetch("items")
    raise Invalid,"Las partidas deben coincidir con el apartado" unless items.is_a?(Array) && items.all? { |i| i.is_a?(Hash) && i["book"].is_a?(String) } &&
      items.map { |i| i.values_at("book","quantity") }.sort_by(&:first)==h["lines"].map { |l| l.values_at("book","quantity") }
    db.rows("UPDATE customer_holds SET state='entregado',closed_at=?,closed_by=? WHERE id=?",now,operator,h["id"])
    ticket=sell(body)
    db.rows("UPDATE customer_holds SET sale=? WHERE id=?",ticket["id"],h["id"])
    ticket.merge("apartado"=>h["id"])
  end

  def record_lot_event(lot,kind,qty,source,reference,at,sale:nil,refund:nil)
    db.rows("INSERT INTO consignment_events(id,lot,kind,source,reference,operator,at,quantity,sale,refund) VALUES(?,?,?,?,?,?,?,?,?,?)",SecureRandom.uuid,lot,kind,source,reference,operator,at,qty,sale,refund)
  end

  def receive_consignment(body)
    allow("almacen","gerencia")
    book=description(body,"book")
    lock_book(book)
    supplier,ref=description(body,"supplier"),description(body,"reference")
    qty,unit_due=integer(body.fetch("quantity"),1,9999),integer(body.fetch("unit_due"))
    at=now
    ensure_new_lot_reference!(book,supplier,ref)
    id=record_received_lot(book,supplier,ref,qty,unit_due,at)
    move(book,location,qty,"consignacion_recepcion",id,at)
    lot_detail(id)
  end

  # Both receipt paths check this once per book while holding the same book lock.
  def ensure_new_lot_reference!(book,supplier,ref)
    exists=db.one("SELECT 1 FROM consignment_lots WHERE location=? AND supplier=? AND reference=? AND book=? LIMIT 1",location,supplier,ref,book)
    raise Invalid,"La partida del documento ya fue recibida" if exists
  end

  # Caller owns the book lock and posts the physical movement exactly once.
  def record_received_lot(book,supplier,ref,qty,unit_due,at,source:nil)
    id=SecureRandom.uuid
    inserted=db.one("INSERT INTO consignment_lots VALUES(?,?,?,?,?,?,?,?,?,0,0) ON CONFLICT(location,supplier,reference,book,unit_due) DO NOTHING RETURNING id",id,location,supplier,ref,book,unit_due,at,qty,qty)
    raise Invalid,"La partida del documento ya fue recibida" unless inserted
    record_lot_event(id,"recepcion",qty,source || id,ref,at)
    id
  end

  def lot_detail(id)
    allow("almacen","gerencia","contabilidad")
    lot=db.one("SELECT l.*,b.title,b.code,net_sold-settled AS pending_units,(net_sold-settled)*unit_due AS pending_cents FROM consignment_lots l JOIN books b ON b.id=l.book WHERE l.id=? AND location=?",id,location)
    raise Invalid,"Lote no disponible" unless lot
    lot
  end

  def list_lots(offset,term="")
    allow("almacen","gerencia","contabilidad")
    pattern="%#{term.downcase}%"
    db.rows("SELECT l.*,b.title,b.code,net_sold-settled AS pending_units,(net_sold-settled)*unit_due AS pending_cents FROM consignment_lots l JOIN books b ON b.id=l.book WHERE location=? AND (LOWER(reference) LIKE ? OR LOWER(supplier) LIKE ? OR LOWER(b.title) LIKE ? OR LOWER(b.code) LIKE ? OR LOWER(l.id) LIKE ?) ORDER BY received_at DESC,l.id LIMIT 50 OFFSET ?",location,pattern,pattern,pattern,pattern,pattern,offset)
  end

  def lot_events(id,offset,query={})
    lot_detail(id)
    columns={"at"=>"at","quantity"=>"quantity","reference"=>"nullif(anaquel_buscar(reference),'')",
      "kind"=>"CASE kind WHEN 'recepcion' THEN 'Recepción' WHEN 'devolucion_cliente' THEN 'Devolución del cliente' WHEN 'devolucion_proveedor' THEN 'Devolución al proveedor' WHEN 'venta' THEN 'Venta' WHEN 'liquidacion' THEN CASE WHEN quantity<0 THEN 'Crédito' ELSE 'Liquidación' END END"}
    field=columns[query.fetch("ordenar","at")]
    dir=query.fetch("direccion",query.key?("ordenar") ? "asc" : "desc")
    raise Invalid,"Orden de movimientos desconocido" unless field && %w[asc desc].include?(dir)
    db.rows("SELECT * FROM consignment_events WHERE lot=? ORDER BY "+field+" "+dir.upcase+" NULLS LAST,id LIMIT 50 OFFSET ?",id,offset)
  end

  def return_consignment(body)
    allow("almacen","gerencia")
    lot=lot_detail(body.fetch("lot"))
    lock_book(lot["book"])
    qty=integer(body.fetch("quantity"),1,9999)
    ref=description(body,"reference")
    changed=db.one("UPDATE consignment_lots SET on_hand=on_hand-? WHERE id=? AND on_hand>=? RETURNING id",qty,lot["id"],qty)
    raise Invalid,"Saldo físico del lote insuficiente" unless changed
    doc,at=SecureRandom.uuid,now
    move(lot["book"],location,-qty,"consignacion_devolucion",doc,at)
    record_lot_event(lot["id"],"devolucion_proveedor",qty,doc,ref,at)
    lot_detail(lot["id"]).merge("document"=>doc)
  end

  def settle_consignment(body)
    allow("gerencia","contabilidad")
    lot=lot_detail(body.fetch("lot"))
    lock_book(lot["book"])
    lot=lot_detail(lot["id"])
    qty=integer(body.fetch("quantity"),-9999,9999)
    pending=lot["pending_units"]
    raise Invalid,"Liquidación superior al saldo pendiente" unless (qty>0 && qty<=pending) || (qty<0 && qty>=pending)
    ref=description(body,"reference")
    doc,at=SecureRandom.uuid,now
    db.rows("UPDATE consignment_lots SET settled=settled+? WHERE id=?",qty,lot["id"])
    record_lot_event(lot["id"],"liquidacion",qty,doc,ref,at)
    lot_detail(lot["id"]).merge("document"=>doc,"settlement_cents"=>qty*lot["unit_due"])
  end

  # Physical stock has already been decremented for this sale. Any consigned
  # units above the remaining physical quantity must be assigned to the ticket.
  def allocate_consignment_sale(book,sale,at)
    physical=db.one("SELECT quantity FROM stock WHERE book=? AND location=?",book,location)["quantity"]
    needed=consigned_quantity(book,location)-physical
    return unless needed>0
    db.rows("SELECT id,on_hand FROM consignment_lots WHERE book=? AND location=? AND on_hand>0 ORDER BY received_at,id",book,location).each do |lot|
      qty=[lot["on_hand"],needed].min
      db.rows("UPDATE consignment_lots SET on_hand=on_hand-?,net_sold=net_sold+? WHERE id=?",qty,qty,lot["id"])
      record_lot_event(lot["id"],"venta",qty,sale,sale,at,sale:sale)
      needed-=qty
      break if needed.zero?
    end
    raise Invalid,"Saldo de consignación incongruente" unless needed.zero?
  end

  def reverse_consignment_sale(book,sale,refund,quantity,at)
    remaining=quantity
    # Reverse the last allocated consignment lots first, then store-owned copies.
    lots=db.rows("SELECT l.id,SUM(CASE WHEN e.kind='venta' THEN e.quantity ELSE -e.quantity END) AS reversible FROM consignment_lots l JOIN consignment_events e ON e.lot=l.id WHERE e.sale=? AND l.book=? AND l.location=? AND e.kind IN ('venta','devolucion_cliente') GROUP BY l.id,l.received_at ORDER BY l.received_at DESC,l.id DESC",sale,book,location)
    lots.each do |lot|
      qty=[remaining,lot["reversible"].to_i].min
      next unless qty>0
      db.rows("UPDATE consignment_lots SET on_hand=on_hand+?,net_sold=net_sold-? WHERE id=?",qty,qty,lot["id"])
      record_lot_event(lot["id"],"devolucion_cliente",qty,refund,refund,at,sale:sale,refund:refund)
      remaining-=qty
      break if remaining.zero?
    end
  end
end
