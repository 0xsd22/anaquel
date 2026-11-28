module Purchasing
  def purchase_drafts(offset,term="")
    allow("almacen","gerencia")
    pattern="%#{term.downcase}%"
    drafts=db.rows("SELECT d.*,p.id AS order_id FROM purchase_drafts d LEFT JOIN purchase_orders p ON p.draft=d.id WHERE d.location=? AND (LOWER(d.id) LIKE ? OR LOWER(d.operator) LIKE ?) ORDER BY d.at DESC,d.id LIMIT 50 OFFSET ?",location,pattern,pattern,offset)
    drafts.each do |draft|
      draft["items"]=JSON.parse(draft["lines"])
      draft["origen"]="reposicion" if draft["items"].any? { |line| line.key?("reposicion") }
    end
    ids=drafts.flat_map { |draft| draft["items"].map { |line| line["book"] } }.uniq
    books={}
    ids.each_slice(250) do |batch|
      marks=(["?"]*batch.size).join(",")
      db.rows("SELECT id,code,title FROM books WHERE id IN (#{marks})",*batch).each { |b| books[b["id"]]=b }
    end
    drafts.each { |draft| draft["items"].each { |line| line.merge!(books.fetch(line["book"])) } }
    drafts
  end
  def approve_purchase(body)
    allow("gerencia","almacen")
    draft_id=description(body,"draft")
    draft=db.one("SELECT * FROM purchase_drafts WHERE id=? AND location=?"+db.lock,draft_id,location)
    raise Invalid,"Borrador desconocido" unless draft
    raise Invalid,"El borrador ya tiene pedido" if db.one("SELECT id FROM purchase_orders WHERE draft=?",draft_id)
    supplier=description(body,"supplier")
    explicit=body.key?("revision_reposicion") || body.key?("partidas")
    review=purchase_review_snapshot(draft,nil,lock:true,comparar:explicit)
    stale=explicit ? body["revision_reposicion"]!=review["revision_reposicion"] : review["cambio"]
    raise PurchaseReorderChanged.new(review) if stale
    decisions=purchase_quantities(review.fetch("partidas"),body,explicit)
    id,at=SecureRandom.uuid,now
    db.rows("INSERT INTO purchase_orders VALUES(?,?,?,?,?,?,?)",id,draft_id,supplier,location,operator,at,"abierto")
    decisions.each do |line|
      db.rows("INSERT INTO purchase_lines VALUES(?,?,?,0)",id,line.fetch("book"),line.fetch("quantity")) if line.fetch("quantity")>0
    end
    if review["revision_reposicion"]
      evidence={"revision_explicita"=>explicit,"revision_borrador"=>review,"partidas"=>decisions}
      db.rows("INSERT INTO purchase_reorder_reviews(order_id,revision,decision_json) VALUES(?,?,?)",id,review.fetch("revision_reposicion"),JSON.generate(evidence))
    end
    purchase(id)
  end

  def purchase_draft_review(id,comparar:false)
    allow("gerencia","almacen")
    db.transaction(read_only:true) do
      draft=db.one("SELECT * FROM purchase_drafts WHERE id=? AND location=?",id,location)
      raise Invalid,"Borrador desconocido" unless draft
      order=db.one("SELECT id FROM purchase_orders WHERE draft=? AND location=?",id,location)
      evidence=issued_reorder_evidence(order.fetch("id")) if order
      if evidence
        evidence.fetch("revision_borrador").merge("order_id"=>order.fetch("id"))
      else
        purchase_review_snapshot(draft,order && order.fetch("id"),comparar:comparar)
      end
    end
  end
  def purchase(id)
    allow("gerencia","almacen","contabilidad")
    order=db.one("SELECT * FROM purchase_orders WHERE id=? AND location=?",id,location)
    raise Invalid,"Pedido desconocido" unless order
    order.merge("lines"=>db.rows("SELECT book,b.title,b.code,ordered,received,ordered-received AS pending FROM purchase_lines l JOIN books b ON b.id=l.book WHERE purchase_order=? ORDER BY book",id),
      "receipts"=>db.rows("SELECT r.document,r.reference,i.id AS import_id FROM receipts r LEFT JOIN supplier_imports i ON i.stock_document=r.document WHERE r.purchase_order=? ORDER BY r.reference,r.document",id))
  end
  def receive_purchase(body)
    allow("gerencia","almacen")
    id=description(body,"purchase_order")
    reference=description(body,"reference")
    order=open_supplier_purchase(id){|row|check_supplier_receipt_reference!(row.fetch("supplier"),reference)}
    lines=body.fetch("lines")
    doc=inventory("kind"=>"recepcion","reference"=>reference,"reason"=>"Recepción de pedido","lines"=>lines)
    claim_supplier_reference("recepcion",order.fetch("supplier"),reference,doc.fetch("id"))
    record_purchase_receipt(order,reference,doc.fetch("id"),lines)
    {"documento"=>doc["id"],"pedido"=>purchase(id)}
  end

  private

  def issued_reorder_evidence(order_id)
    record=db.one(<<~SQL,order_id,location)
      SELECT r.revision,r.decision_json,o.draft,o.operator,o.at FROM purchase_orders o
      JOIN purchase_drafts d ON d.id=o.draft AND d.location=o.location
      JOIN purchase_reorder_reviews r ON r.order_id=o.id WHERE o.id=? AND o.location=?
    SQL
    return unless record
    evidence=JSON.parse(record.fetch("decision_json"))
    review=evidence.fetch("revision_borrador")
    origin=review["origen"]
    valid_origin=origin=="reposicion" || (origin=="manual" && evidence["revision_explicita"]==true && review.fetch("partidas").all?{|p|p.fetch("guardada").nil?})
    unless valid_origin && review.values_at("draft","revision_reposicion")==record.values_at("draft","revision")
      raise Invalid,"La revisión guardada no corresponde a este pedido."
    end
    evidence.merge("operador"=>record.fetch("operator"),"fecha"=>record.fetch("at"))
  end

  def reorder_basis(row)
    {"sugerida"=>row.fetch("suggested"),"existencia"=>row.fetch("quantity"),"venta_neta_30d"=>row.fetch("sold"),
      "apartadas"=>row.fetch("held"),"en_pedido"=>row.fetch("ordered")}
  end

  def purchase_review_snapshot(draft,order_id,lock:false,comparar:false)
    lines=JSON.parse(draft.fetch("lines"))
    ids=lines.map{|line|line.fetch("book")}
    # Manual orders also change outstanding quantities. Serialize both issue
    # paths for shared SKUs before reading demand, holds and open orders.
    collation=db.postgres ? '"C"' : "BINARY"
    sql="SELECT id,code,title FROM books WHERE id IN ("+Array.new(ids.size,"?").join(",")+") ORDER BY id COLLATE "+collation
    books=db.rows(sql+(lock ? db.lock : ""),*ids).to_h{|row|[row.fetch("id"),row]}
    raise Invalid,"Falta un artículo del borrador en el catálogo." unless books.size==ids.size && !ids.empty?
    proposed=lines.any?{|line|line.key?("reposicion")}
    compare=(proposed || comparar) && !order_id
    current=if compare
      reorder(0,books:ids,include_covered:true).to_h{|r|[r.fetch("id"),reorder_basis(r)]}
    else
      {}
    end
    parts=lines.map do |line|
      id=line.fetch("book")
      saved=line["reposicion"]
      basis=current[id]
      line.slice("book","quantity").merge(books.fetch(id).slice("code","title")).merge(
        "guardada"=>saved,"actual"=>basis,"cambio"=>!!(saved && !order_id && saved!=basis))
    end
    version=if compare
      fingerprint=parts.map{|p|p.values_at("book","quantity","guardada","actual")}
      Digest::SHA256.hexdigest(JSON.generate([location,draft.fetch("id"),fingerprint]))
    end
    {"draft"=>draft.fetch("id"),"origen"=>(proposed ? "reposicion" : "manual"),"order_id"=>order_id,
      "revision_reposicion"=>version,"cambio"=>parts.any?{|p|p.fetch("cambio")},"partidas"=>parts}
  end

  def purchase_quantities(parts,body,explicit)
    return parts.map{|p|p.slice("book","quantity")} unless explicit
    choices=body["partidas"]
    unless choices.is_a?(Array) && choices.length==parts.length && choices.all?{|c|c.is_a?(Hash) && (c.keys-%w[book quantity conservar_exceso]).empty?}
      raise Invalid,"Revise cada partida del borrador e indique cero para omitirla."
    end
    by_id=choices.to_h{|c|[c["book"],c]}
    result=parts.map do |part|
      choice=by_id[part.fetch("book")]
      raise Invalid,"Incluya una decisión por cada artículo del borrador." unless choice
      quantity=integer(choice["quantity"],0,part.fetch("quantity"))
      keep=choice.fetch("conservar_exceso",false)
      raise Invalid,"Indique si conserva el exceso de esta partida." unless [true,false].include?(keep)
      excess=quantity>(part.dig("actual","sugerida") || 0)
      raise Invalid,"Confirme el exceso de la partida o reduzca la cantidad." if excess && !keep
      raise Invalid,"La partida no tiene exceso que conservar." if keep && !excess
      {"book"=>part.fetch("book"),"quantity"=>quantity,"conservar_exceso"=>keep}
    end
    raise Invalid,"Seleccione al menos una unidad para emitir el pedido." unless result.any?{|line|line.fetch("quantity")>0}
    result
  end

  def open_supplier_purchase(id)
    order=db.one("SELECT * FROM purchase_orders WHERE id=? AND location=?"+db.lock,id,location)
    yield(order) if order && block_given?
    raise Invalid,"Pedido cerrado o no disponible" unless order && order["state"]=="abierto"
    order
  end

  # Both receipt paths already hold the order lock and share the outer write transaction.
  def record_purchase_receipt(order,reference,document,lines)
    id=order.fetch("id")
    db.rows("INSERT INTO receipts(document,purchase_order,reference) VALUES(?,?,?)",document,id,reference)
    lines.each do |line|
      qty=integer(line.fetch("quantity"),1,9999)
      res=db.one("UPDATE purchase_lines SET received=received+? WHERE purchase_order=? AND book=? AND received+?<=ordered RETURNING book",qty,id,line.fetch("book"),qty)
      raise Invalid,"El artículo o la cantidad supera lo pendiente en este pedido" unless res
    end
    unless db.one("SELECT book FROM purchase_lines WHERE purchase_order=? AND received<ordered LIMIT 1",id)
      db.rows("UPDATE purchase_orders SET state='recibido' WHERE id=?",id)
    end
  end
end
