module SupplierOrders
  ORDER_STATES=%w[borrador pedido parcial recibido cancelado].freeze
  ORDER_SORTS=%w[fecha proveedor referencia estado unidades_recibidas unidades_devueltas].freeze

  def supplier_orders(query={},offset=0)
    allow("gerencia","almacen","contabilidad")
    integer(offset,0,2_147_483_647)
    query={"q"=>query} if query.is_a?(String)
    return list_archived_supplier_orders(query,offset) if query["origen"]=="historico"
    raise Invalid,"Origen de pedidos desconocido" unless [nil,"","actual"].include?(query["origen"])
    db.transaction(read_only:true){list_current_supplier_orders(query,offset)}
  end

  def list_current_supplier_orders(query,offset)
    text=query.fetch("q","").strip
    raise Invalid,"La búsqueda es demasiado larga" if text.size>240
    state=query["estado"]
    raise Invalid,"Estado de pedido desconocido" unless state.to_s.empty? || ORDER_STATES.include?(state)
    sort=query.fetch("ordenar","fecha")
    direction=query.fetch("direccion",sort=="fecha" ? "desc" : "asc")
    raise Invalid,"Orden de pedidos desconocido" unless ORDER_SORTS.include?(sort) && %w[asc desc].include?(direction)
    filters=[]; args=[]
    unless state.to_s.empty?
      filters<<"estado=?";args<<state
    end
    reviewed_rows=db.postgres ? "jsonb_array_elements(CAST(rv.decisions AS jsonb)) AS reviewed(value)" : "json_each(rv.decisions) AS reviewed"
    if (article=supplier_order_article(query))
      selected=supplier_json_value("reviewed.value","book")
      sources=<<~SQL
        ((p.origen='compra' AND EXISTS(SELECT 1 FROM purchase_lines l WHERE l.purchase_order=p.id AND l.book=?))
        OR (p.origen='importacion' AND p.estado='recibido' AND EXISTS(SELECT 1 FROM supplier_import_lines l
          WHERE l.import_id=p.id AND l.book=? AND l.omitted_reason IS NULL))
        OR (p.origen='importacion' AND p.estado='borrador' AND EXISTS(SELECT 1 FROM supplier_import_reviews rv
          CROSS JOIN #{reviewed_rows} WHERE rv.import_id=p.id AND #{selected}=?)))
      SQL
      args.concat([article,article,article])
      if role!="contabilidad" && (state.to_s.empty? || state=="borrador")
        codes=inferred_receipt_codes(article)
        unless codes.empty?
          line=supplier_json_value("reviewed.value","linea")
          sources+=" OR (p.origen='importacion' AND p.estado='borrador' AND EXISTS(SELECT 1 FROM supplier_import_lines l " \
            "WHERE l.import_id=p.id AND "+supplier_json_value("l.source_data","codigo")+" IN ("+supplier_text_values+") " \
            "AND NOT EXISTS(SELECT 1 FROM supplier_import_reviews rv CROSS JOIN #{reviewed_rows} WHERE rv.import_id=p.id AND CAST(#{line} AS integer)=l.line_number)))"
          args<<JSON.generate(codes)
        end
      end
      filters<<"("+sources+")"
    end
    unless text.empty?
      matches=%w[id proveedor referencia nombre_archivo].map{|field| "anaquel_buscar(#{field}) LIKE ? ESCAPE '!'"}
      book=%w[title code isbn].map{|field|"anaquel_buscar(b.#{field}) LIKE ? ESCAPE '!'"}.join(" OR ")
      raw=%w[titulo codigo].map{|key|"anaquel_buscar("+supplier_json_value("l.source_data",key)+") LIKE ? ESCAPE '!'"}.join(" OR ")
      matches << "EXISTS(SELECT 1 FROM purchase_lines l JOIN books b ON b.id=l.book WHERE p.origen='compra' AND l.purchase_order=p.id AND (#{book}))"
      matches << "EXISTS(SELECT 1 FROM receipts r WHERE p.origen='compra' AND r.purchase_order=p.id AND anaquel_buscar(r.reference) LIKE ? ESCAPE '!')"
      matches << "EXISTS(SELECT 1 FROM supplier_import_orders a JOIN supplier_imports i ON i.id=a.import_id WHERE p.origen='compra' AND a.purchase_order=p.id AND i.stock_document IS NOT NULL AND (anaquel_buscar(i.filename) LIKE ? ESCAPE '!' OR EXISTS(SELECT 1 FROM supplier_import_lines l WHERE l.import_id=i.id AND (#{raw}))))"
      matches << "EXISTS(SELECT 1 FROM supplier_import_lines l LEFT JOIN books b ON b.id=l.book WHERE p.origen='importacion' AND l.import_id=p.id AND (#{book} OR #{raw}))"
      selected=supplier_json_value("reviewed.value","book")
      corrected=supplier_json_value("reviewed.value","correccion")
      corrected_books=%w[titulo codigo].map{|key|"anaquel_buscar("+supplier_json_value(corrected,key)+") LIKE ? ESCAPE '!'"}
      matches << "EXISTS(SELECT 1 FROM supplier_import_reviews rv CROSS JOIN #{reviewed_rows} LEFT JOIN books b ON b.id=#{selected} " \
        "WHERE p.origen='importacion' AND p.estado='borrador' AND rv.import_id=p.id AND (#{book} OR #{corrected_books.join(' OR ')}))"
      filters<<"("+matches.join(" OR ")+")";args.concat([BookFilters.pattern(text)]*21)
    end
    where=filters.empty? ? "" : " WHERE "+filters.join(" AND ")
    rows=db.rows("SELECT p.* FROM ("+supplier_order_headers+") p"+where+" ORDER BY #{sort} #{direction.upcase} NULLS LAST,id,origen LIMIT 51 OFFSET ?",location,location,*args,offset)
    {"filas"=>rows.first(50),"siguiente"=>rows.size>50 ? offset+50 : nil}
  end

  private :list_current_supplier_orders

  def supplier_order_detail(id)
    allow("gerencia","almacen","contabilidad")
    db.transaction(read_only:true){ supplier_order_snapshot(id) }
  end

  def supplier_receipt_detail(id,receipt,offset=0)
    allow("gerencia","almacen","contabilidad")
    integer(offset,0,2_147_483_647)
    db.transaction(read_only:true) do
      order=verify_order_receipt!(id,receipt)
      rows=supplier_order_lines(order,receipt:receipt)
      raise Invalid,"La remisión no está disponible en este pedido." if rows.empty?
      {"id"=>id,"documento"=>receipt,"referencia"=>order.fetch("referencia"),
       "proveedor"=>order.fetch("proveedor"),"total_articulos"=>rows.size,
       "unidades_recibidas"=>rows.sum{|r|r.fetch("recibidas")},"unidades_devueltas"=>rows.sum{|r|r.fetch("devueltas")},
       "unidades_devolvibles"=>rows.sum{|r|r.fetch("devolvibles")},"filas"=>rows.slice(offset,50)||[],
       "siguiente"=>(offset+50 if offset+50<rows.size)}
    end
  end

  def supplier_receipt_returns(id,receipt,offset=0,query={})
    allow("gerencia","almacen","contabilidad")
    integer(offset,0,2_147_483_647)
    db.transaction(read_only:true) do
      verify_order_receipt!(id,receipt)
      order=TableOrder.sql(query,{"referencia"=>"anaquel_buscar(referencia)","fecha"=>"fecha","unidades"=>"unidades"},"fecha DESC,id DESC")
      rows=db.rows(<<~SQL,receipt,location,receipt,location,offset)
        WITH devoluciones AS (
        SELECT d.id,d.reference AS referencia,d.at AS fecha,CAST(SUM(l.quantity) AS bigint) AS unidades,'pedido' AS origen
        FROM supplier_order_return_lines l JOIN stock_documents d ON d.id=l.document
        WHERE l.receipt=? AND d.location=? AND d.kind='devolucion_proveedor'
        GROUP BY d.id,d.reference,d.at
        UNION ALL
        SELECT e.source AS id,e.reference AS referencia,e.at AS fecha,CAST(SUM(e.quantity) AS bigint) AS unidades,'lote' AS origen
        #{independent_lot_returns}
          AND il.import_id IN (SELECT i.id FROM supplier_imports i WHERE i.stock_document=? AND i.location=?)
        GROUP BY e.source,e.reference,e.at)
        SELECT * FROM devoluciones ORDER BY #{order} LIMIT 51 OFFSET ?
      SQL
      {"documento"=>receipt,"filas"=>rows.first(50),"siguiente"=>(offset+50 if rows.size>50)}
    end
  end

  def supplier_order_return_lines(id,return_id,offset=0)
    allow("gerencia","almacen","contabilidad")
    integer(offset,0,2_147_483_647)
    db.transaction(read_only:true) do
      order=supplier_order_header(id)
      scope=allocated_return_scope(order.fetch("origen")=="importacion",terms:true)+" AND l.document=?"
      args=[location,id,return_id]
      rows=db.rows(<<~SQL,*args,offset)
        SELECT l.book AS articulo,b.title AS titulo,b.code AS codigo,l.receipt AS documento_origen,
          src.reference AS referencia,l.source_line AS linea,l.quantity AS cantidad,
          COALESCE(lt.modality,t.modality) AS modalidad,lc.id AS lote,lc.unit_due AS importe_proveedor_unitario
        #{scope} ORDER BY b.title,l.book,l.receipt,l.source_line LIMIT 51 OFFSET ?
      SQL
      if rows.empty? && (offset.zero? || !db.one("SELECT 1 "+scope+" LIMIT 1",*args))
        raise Invalid,"Devolución no disponible en este pedido."
      end
      {"filas"=>rows.first(50),"siguiente"=>rows.size>50 ? offset+50 : nil}
    end
  end

  # A complete dispatch document uses the posted stock exit as its control total.
  def supplier_return_slip(id)
    allow("gerencia","almacen","contabilidad")
    db.transaction(read_only:true) do
      document=db.one(<<~SQL,id,location)
        SELECT d.id,d.at,d.operator,d.reference,r.purchase_order,r.supplier_import,
          p.supplier AS order_supplier,ri.supplier AS receipt_supplier,i.id AS file_id,
          i.supplier AS file_supplier,i.reference AS file_ref,s.response AS scan,s.draft_id,claim.stock_document AS claimed
        FROM stock_documents d LEFT JOIN supplier_order_returns r ON r.document=d.id
        LEFT JOIN purchase_orders p ON p.id=r.purchase_order AND p.location=d.location
        LEFT JOIN supplier_imports ri ON ri.id=r.supplier_import AND ri.location=d.location AND ri.kind='recepcion'
        LEFT JOIN supplier_imports i ON i.stock_document=d.id AND i.location=d.location AND i.kind=d.kind
        LEFT JOIN supplier_scanned_returns s ON s.stock_document=d.id AND s.location=d.location
        LEFT JOIN supplier_document_references claim ON claim.stock_document=d.id AND claim.location=d.location AND claim.kind=d.kind
        WHERE d.id=? AND d.location=? AND d.kind='devolucion_proveedor'
      SQL
      kind=document ? "devolucion_proveedor" : "consignacion_devolucion"
      moves=db.rows(<<~SQL,kind,id,location)
        SELECT m.book,m.delta,m.at,m.operator,b.title,b.code,b.isbn,
          s.title AS captured_title,s.code AS captured_code,s.isbn AS captured_isbn
        FROM movements m JOIN books b ON b.id=m.book
        LEFT JOIN supplier_return_item_snapshots s ON s.movement=m.id
        WHERE m.source_kind=? AND m.source_id=? AND m.location=? ORDER BY m.book
      SQL
      slip_check(!moves.empty? && moves.all?{|m|m["delta"]<0} && moves.map{|m|m["book"]}.uniq.size==moves.size)
      lots=db.rows(<<~SQL,id,location)
        SELECT l.id AS lote,l.book,l.supplier,l.reference AS referencia_origen,e.quantity AS cantidad,
          e.reference,e.at,e.operator,i.stock_document AS documento_origen
        FROM consignment_events e JOIN consignment_lots l ON l.id=e.lot
        LEFT JOIN supplier_import_lots il ON il.lot=l.id AND il.book=l.book
        LEFT JOIN supplier_imports i ON i.id=il.import_id AND i.kind='recepcion' AND i.location=l.location
        WHERE e.kind='devolucion_proveedor' AND e.source=? AND l.location=? ORDER BY l.id
      SQL
      if document
        slip_check(moves.all?{|m|m.values_at("at","operator")==document.values_at("at","operator")})
        slip_check(lots.all?{|l|l.values_at("at","operator","reference")==document.values_at("at","operator","reference")})
        origin,supplier,parts=dispatch_document_parts(document,moves)
      else
        slip_check(lots.one? && moves.one? && lots.first.values_at("at","operator","book")==moves.first.values_at("at","operator","book"))
        lot=lots.first
        document=lot
        origin,supplier="lote",lot.fetch("supplier")
        parts=[lot.slice("lote","cantidad","documento_origen","referencia_origen").merge("articulo"=>lot.fetch("book"),"modalidad"=>"consignacion")]
      end
      movement_by_book=moves.to_h{|m|[m.fetch("book"),m]}
      slip_check(parts.all?{|p|p["cantidad"].is_a?(Integer) && p["cantidad"]>0 && movement_by_book.key?(p["articulo"])})
      counted=parts.group_by{|p|p["articulo"]}.transform_values{|rows|rows.sum{|r|r["cantidad"]}}
      slip_check(counted==movement_by_book.transform_values{|m|-m["delta"]})
      allocated=parts.select{|p|p["lote"]}.group_by{|p|[p["lote"],p["articulo"]]}.transform_values{|rows|rows.sum{|r|r["cantidad"]}}
      slip_check(allocated==lots.group_by{|l|[l["lote"],l["book"]]}.transform_values{|rows|rows.sum{|l|l["cantidad"]}})
      parts.each do |line|
        move=movement_by_book.fetch(line["articulo"])
        scan=line.delete("scan")
        labels=if move["captured_title"]
          move.values_at("captured_title","captured_code","captured_isbn")
        elsif scan
          scan.values_at("title","code","isbn")
        else
          move.values_at("title","code","isbn")
        end
        line["titulo"],line["codigo"],line["isbn"]=labels
        line["datos_articulo"]=(move["captured_title"] || scan) ? "confirmacion" : "catalogo_actual"
        %w[modalidad documento_origen referencia_origen linea_origen lote linea_archivo].each{|k|line[k]=nil unless line.key?(k)}
      end
      {"documento"=>id,"sucursal"=>location,"fecha"=>document.fetch("at"),"proveedor"=>supplier,
       "referencia"=>document.fetch("reference"),"origen"=>origin,"unidades"=>counted.values.sum,"partidas"=>parts}
    end
  end

  def historical_supplier_order(id,query={},offset=0)
    allow("gerencia","almacen","contabilidad")
    integer(offset,0,2_147_483_647)
    number=archived_delivery_number(id)
    condition,line_args=archived_line_selection(query)
    with_lots=query.fetch("incluir_lotes","0")
    raise Invalid,"Opción de lotes de apertura inválida." unless %w[0 1].include?(with_lots)
    order=archived_supplier_sort(query,{
      "linea"=>"l.linea","articulo"=>"l.articulo","descripcion"=>"anaquel_buscar(l.descripcion)","documentadas"=>"l.documentadas",
      "recibidas"=>"l.recibidas","precio"=>"CAST(l.precio AS numeric)","pvp"=>"CAST(l.pvp AS numeric)"},"linea")
    result={"origen"=>"historico","publicado"=>false,"corte"=>nil,"documento"=>nil,"total"=>0,"offset"=>offset,"siguiente"=>nil,"partidas"=>[]}
    db.transaction(read_only:true) do
      marker=archived_supplier_publication
      next result unless marker
      result.merge!("publicado"=>true,"corte"=>marker["corte"])
      prefix=archived_supplier_headers("h.location=? AND h.albaran=?",condition)
      row=db.one(prefix+"SELECT * FROM documentos",location,number,*line_args)
      raise Invalid,"Entrega histórica no disponible." unless row
      result["documento"]=archived_supplier_header(row)
      if with_lots=="1" && (opening=imported_consignment_marker)
        result["documento"]["consignacion_apertura"]=db.one(<<~SQL,location,opening.fetch("snapshot"),number)
          SELECT COUNT(*) AS lotes,CAST(COALESCE(SUM(l.pendientes),0) AS bigint) AS pendientes
          FROM public.pilot_hist_consignacion_lotes l #{opening_receipt_joins}
          WHERE l.snapshot=? AND h.albaran=?
        SQL
      end
      name=archived_supplier_schema+"pilot_hist_entregas_partidas"
      records=db.rows(<<~SQL,location,number,*line_args,offset)
        SELECT l.linea,l.articulo,b.code AS codigo,b.isbn,b.title AS titulo_catalogo,l.descripcion,l.documentadas,l.recibidas,l.tipo_stock,l.tipo_precio,
          CAST(l.precio AS text) AS precio,CAST(l.precio_ext AS text) AS precio_ext,CAST(l.descuento AS text) AS descuento,
          CAST(l.iva AS text) AS iva,CAST(l.pvp AS text) AS pvp FROM #{name} l LEFT JOIN books b ON b.id=l.articulo
        WHERE l.location=? AND l.albaran=? #{condition && "AND ("+condition+")"} ORDER BY #{order},l.linea ASC LIMIT 50 OFFSET ?
      SQL
      result["partidas"]=records
      result["total"]=result["documento"].fetch("partidas_coincidentes")
      result["siguiente"]=offset+records.size if offset+records.size<result["total"]
      result
    end
  end

  def authorize_supplier_order_return!(body)
    allow("gerencia","almacen")
    raise Invalid,"Las entregas del archivo son de consulta." if body["origen"]=="historico"
    id=description(body,"id")
    valid=db.rows(<<~SQL,id,location,id,location)
      SELECT id FROM purchase_orders WHERE id=? AND location=? UNION ALL
      SELECT id FROM supplier_imports WHERE id=? AND location=? AND kind='recepcion' AND stock_document IS NOT NULL
    SQL
    raise Invalid,"Pedido recibido no disponible" unless valid.one?
    return unless body.key?("recepcion_origen")
    receipt=body["recepcion_origen"]
    unless receipt.is_a?(String) && receipt.match?(/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i)
      raise Invalid,"Seleccione el folio de una recepción registrada."
    end
    verify_order_receipt!(id,receipt)
    receipt
  end

  # Called inside Store#write. Lock the source order first, then the products in
  # stable order shared with receiving, holds, sales and standalone lot returns.
  def return_supplier_order(body)
    selected_receipt=authorize_supplier_order_return!(body)
    id=description(body,"id")
    reference=description(body,"referencia")
    reason=description(body,"motivo")
    items=body["partidas"]
    raise Invalid,"Seleccione de 1 a 500 partidas" unless items.is_a?(Array) && items.size.between?(1,500) && items.all?{|l|l.is_a?(Hash)}
    entries=items.map do |item|
      receipt=item["documento_origen"].nil? ? nil : description(item,"documento_origen")
      if selected_receipt
        if item.key?("documento_origen") && receipt!=selected_receipt
          raise Invalid,"Todas las partidas deben pertenecer a la recepción seleccionada."
        end
        receipt=selected_receipt
      end
      line=item["linea_origen"].nil? ? nil : integer(item["linea_origen"],0,2_147_483_647)
      raise Invalid,"Seleccione la recepción del renglón de origen." if line && !receipt
      [description(item,"articulo"),integer(item["cantidad"],1,9999),receipt,line]
    end
    by_book=entries.group_by(&:first)
    by_book.each_value do |selected|
      groups=selected.group_by{|_,_,receipt,_|receipt}
      overlapping=groups.values.any? do |parts|
        numbers=parts.map(&:last)
        numbers.size>1 && (numbers.include?(nil) || numbers.uniq.size!=numbers.size)
      end
      if overlapping || (selected.size>1 && groups.key?(nil))
        raise Invalid,"Seleccione una sola cantidad por renglón y evite combinarlo con una selección automática de la misma recepción."
      end
    end
    source=db.one("SELECT id FROM purchase_orders WHERE id=? AND location=?"+db.lock,id,location) ? "compra" : "importacion"
    if source=="importacion"
      raise Invalid,"Recepción desconocida" unless db.one("SELECT id FROM supplier_imports WHERE id=? AND location=? AND stock_document IS NOT NULL"+db.lock,id,location)
    end
    books=by_book.keys.sort
    books.each{|book|lock_book(book)}
    header=supplier_order_header(id)
    raise Invalid,"El documento no pertenece al pedido" unless header["origen"]==source
    detail=supplier_order_lines(header,receipt:selected_receipt).to_h{|row|[row["articulo"],row]}
    doc=SecureRandom.uuid;at=now
    db.rows("INSERT INTO stock_documents VALUES(?,?,?,?,?,?,?)",doc,operator,at,location,"devolucion_proveedor",reference,reason)
    claim_supplier_reference("devolucion_proveedor",header.fetch("proveedor"),reference,doc)
    db.rows("INSERT INTO supplier_order_returns(document,supplier_import,purchase_order) VALUES(?,?,?)",doc,source=="importacion" ? id : nil,source=="compra" ? id : nil)
    books.each do |book|
      selected=by_book.fetch(book)
      quantity=selected.sum{|_,units,_|units}
      line=detail[book]
      raise Invalid,"El artículo no tiene suficientes unidades devolvibles en este pedido" unless line && quantity<=line.fetch("devolvibles")
      remaining=selected.to_h{|_,units,receipt,number|[[receipt,number],units]}
      line.fetch("recepciones").group_by{|r|r.fetch("documento")}.each do |receipt,parts|
        next unless remaining.key?([nil,nil]) || remaining.key?([receipt,nil])
        next unless parts.any?{|r|r.fetch("devolvibles")>0}
        if parts.map{|r|[r["modalidad"],r["lote"]]}.uniq.size>1
          raise Invalid,"Este artículo tiene distintas modalidades o lotes en la misma recepción. Elija el renglón de origen."
        end
      end
      pools={}
      by_lot=Hash.new(0)
      line.fetch("recepciones").each do |entry|
        receipt=entry.fetch("documento")
        target=[[receipt,entry.fetch("linea")],[receipt,nil],[nil,nil]].find{|key|remaining.key?(key)}
        left=remaining.fetch(target,0)
        next if left.zero? || entry.fetch("devolvibles")<=0
        pool=entry["lote"] || :firm
        pools[pool] ||= entry.fetch("saldo_modalidad")
        used=[left,entry.fetch("devolvibles"),pools.fetch(pool)].min
        next unless used.positive?
        db.rows("INSERT INTO supplier_order_return_lines(document,receipt,book,source_line,quantity) VALUES(?,?,?,?,?)",doc,entry.fetch("documento"),book,entry.fetch("linea"),used)
        pools[pool]-=used
        by_lot[pool]+=used if entry["lote"]
        remaining[target]=left-used
      end
      raise Invalid,"Las recepciones seleccionadas no cubren las cantidades disponibles en esa modalidad" unless remaining.values.all?(&:zero?)
      by_lot.each do |lot_id,units|
        lot=db.one("UPDATE consignment_lots SET on_hand=on_hand-? WHERE id=? AND location=? AND book=? AND on_hand>=? RETURNING id",units,lot_id,location,book,units)
        raise Invalid,"Saldo insuficiente en este lote" unless lot
        record_lot_event(lot_id,"devolucion_proveedor",units,doc,reference,at)
      end
      move(book,location,-quantity,"devolucion_proveedor",doc,at)
    end
    {"documento"=>doc,"unidades"=>entries.sum{|_,q,_|q}}
  end

  private

  def slip_check(valid)
    raise Invalid,"Comprobante no disponible para esta devolución." unless valid
  end

  def dispatch_document_parts(doc,moves)
    id=doc.fetch("id")
    parent=doc["purchase_order"] || doc["supplier_import"]
    slip_check([parent,doc["file_id"],doc["draft_id"]].compact.length<=1)
    if parent
      supplier=doc["order_supplier"] || doc["receipt_supplier"]
      slip_check(supplier)
      scope=allocated_return_scope(!doc["supplier_import"].nil?,terms:true)
      rows=db.rows(<<~SQL,location,parent,id)
        SELECT l.book AS articulo,l.quantity AS cantidad,l.receipt AS documento_origen,src.reference AS referencia_origen,
          l.source_line AS linea_origen,COALESCE(lt.modality,t.modality) AS modalidad,lc.id AS lote
        #{scope} AND l.document=? AND (
          (i.id IS NOT NULL AND EXISTS(SELECT 1 FROM supplier_import_lines x WHERE x.import_id=i.id
            AND x.line_number=l.source_line AND x.book=l.book AND x.omitted_reason IS NULL AND x.quantity>=l.quantity))
          OR (i.id IS NULL AND l.source_line=0 AND EXISTS(SELECT 1 FROM movements m WHERE m.location=src.location
            AND m.source_kind='recepcion' AND m.source_id=l.receipt AND m.book=l.book AND m.delta>=l.quantity)))
        ORDER BY l.book,l.receipt,l.source_line
      SQL
      slip_check(rows.all?{|r|r["modalidad"]!="consignacion" || r["lote"]})
      slip_check(rows.size==db.one("SELECT COUNT(*) AS n FROM supplier_order_return_lines WHERE document=?",id).fetch("n"))
      ["pedido",supplier,rows]
    elsif doc["file_id"]
      slip_check(doc["file_supplier"] && doc["file_ref"]==doc["reference"])
      rows=db.rows("SELECT book AS articulo,quantity AS cantidad,line_number AS linea_archivo FROM supplier_import_lines WHERE import_id=? AND omitted_reason IS NULL ORDER BY line_number",doc["file_id"])
      ["archivo",doc.fetch("file_supplier"),rows]
    elsif doc["draft_id"]
      saved=JSON.parse(doc.fetch("scan") || "null")
      slip_check(saved.is_a?(Hash) && saved["id"]==id && saved["referencia"]==doc["reference"] && saved["proveedor"].is_a?(String) && saved["articulos"].is_a?(Array))
      rows=saved["articulos"].map do |item|
        slip_check(item.is_a?(Hash) && item["title"].is_a?(String) && item["code"].is_a?(String) && item["cantidad"].is_a?(Integer))
        {"articulo"=>item["id"],"cantidad"=>item["cantidad"],"scan"=>item}
      end
      slip_check(rows.map{|r|r["articulo"]}.uniq.size==rows.size && rows.sum{|r|r["cantidad"]}==saved["unidades"])
      ["escaneo",saved["proveedor"],rows]
    else
      slip_check(!doc["claimed"])
      ["manual",nil,moves.map{|m|{"articulo"=>m["book"],"cantidad"=>-m["delta"]}}]
    end
  rescue JSON::ParserError
    slip_check(false)
  end

  def archived_delivery_number(id)
    unless id.is_a?(String) && id.match?(/\A-?[0-9]{1,10}\z/) && Integer(id,10).between?(-2_147_483_648,2_147_483_647)
      raise Invalid,"Albarán de origen inválido."
    end
    Integer(id,10)
  end

  def archived_supplier_schema
    db.postgres ? "public." : ""
  end

  def archived_supplier_publication
    schema=archived_supplier_schema
    name="pilot_hist_entregas_publicacion"
    present=db.postgres ? db.one("SELECT to_regclass(?) IS NOT NULL AS visible",schema+name)["visible"] :
      db.one("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?",name)
    return unless present
    # A missing branch is a normal unpublished state. A broken link on a published branch is an integrity failure.
    record=db.one("SELECT controls FROM #{schema}#{name} WHERE location=?",location)
    return unless record
    verified=db.one(<<~SQL,location)
      SELECT 1 AS verificado FROM #{schema}#{name} p JOIN #{schema}pilot_distributor_publication d
        ON d.location=p.location AND d.manifest=p.manifest AND d.archive_snapshot=p.archive_snapshot AND d.restore_identity=p.restore_identity
      JOIN #{schema}pilot_opening o ON o.singleton AND o.snapshot=p.manifest AND o.center_code='10' WHERE p.location=?
    SQL
    raise "El archivo de entregas no coincide con el corte de apertura." unless verified
    controls=record["controls"].is_a?(String) ? JSON.parse(record.fetch("controls")) : record.fetch("controls")
    cutoff=controls["corte"]
    unless cutoff.nil?
      raise "Corte de entregas inválido." unless cutoff.is_a?(String) && cutoff.match?(/(?:Z|[+-]\d{2}:\d{2})\z/)
      DateTime.rfc3339(cutoff)
    end
    {"corte"=>cutoff}
  rescue ArgumentError
    raise "Fecha de corte inválida en la publicación de entregas."
  end

  def supplier_text_values
    db.postgres ? "SELECT value FROM jsonb_array_elements_text(CAST(? AS jsonb)) AS codes(value)" : "SELECT value FROM json_each(?)"
  end

  def exact_supplier_books(codes)
    matches={}
    codes.compact.uniq.reject(&:empty?).each_slice(60) do |slice|
      hits,args=BookISBN.catalog_hits(slice)
      db.rows("WITH hits AS ("+hits+") SELECT input,MIN(book) AS book FROM hits GROUP BY input HAVING COUNT(*)=1",*args).each do |row|
        matches[row.fetch("input")]=row.fetch("book")
      end
    end
    matches
  end

  def inferred_receipt_codes(article)
    identifiers=db.rows("SELECT code AS key FROM books WHERE id=? UNION SELECT isbn FROM books WHERE id=? UNION SELECT value FROM book_aliases WHERE book=?",article,article,article)
    # Narrow the draft scan to possible spellings of this edition. Only the
    # ordinary catalog matcher can decide which original inputs are unambiguous.
    keys=identifiers.map{|r|r["key"]}.compact
    variants=keys.flat_map{|key|BookISBN.equivalents(key)}.uniq
    return [] if keys.empty?
    raw=supplier_json_value("l.source_data","codigo")
    rows=db.rows(<<~SQL,location,JSON.generate(keys),JSON.generate(variants))
      SELECT DISTINCT #{raw} AS code FROM supplier_imports i JOIN supplier_import_lines l ON l.import_id=i.id
      WHERE i.location=? AND i.kind='recepcion' AND i.stock_document IS NULL AND
        (#{raw} IN (#{supplier_text_values}) OR UPPER(REPLACE(REPLACE(#{raw},'-',''),' ','')) IN (#{supplier_text_values}))
    SQL
    exact_supplier_books(rows.map{|r|r.fetch("code")}).select{|_,id|id==article}.keys
  end

  def archived_supplier_sort(query,columns,default)
    key=query.fetch("ordenar",default)
    direction=query.fetch("direccion",key=="fecha" ? "desc" : "asc")
    raise Invalid,"Orden desconocido para las entregas históricas." unless columns.key?(key) && %w[asc desc].include?(direction)
    columns.fetch(key)+" "+direction.upcase+" NULLS LAST"
  end

  # Each count describes original lines. Opposite differences on one delivery remain visible.
  ARCHIVED_RECEIPT_VARIANCES={
    "menos"=>["l.recibidas<l.documentadas","partidas_menos"],
    "mas"=>["l.recibidas>l.documentadas","partidas_mas"],
    "sin_cantidad"=>["l.recibidas IS NULL OR l.documentadas IS NULL","partidas_sin_cantidad"]
  }.freeze

  def supplier_order_article(query)
    id=query["articulo"]
    return if id.nil? || id==""
    raise Invalid,"Identificador de producto inválido." unless id.is_a?(String) && id.size<=240 && !id.match?(/[[:cntrl:]]/)
    id
  end

  def archived_line_selection(query)
    variance=case query.fetch("cotejo","todos")
    when "todos" then nil
    when "diferencias" then "l.recibidas<>l.documentadas"
    else ARCHIVED_RECEIPT_VARIANCES.fetch(query["cotejo"]){raise Invalid,"Filtro de cantidades desconocido."}.first
    end
    mode=case query.fetch("modalidad_partida","todas")
    when "todas" then nil
    when "consignacion" then "l.tipo_stock='D'"
    when "en_firme" then "l.tipo_stock='F'"
    when "sin_confirmar" then "l.tipo_stock IS NULL OR l.tipo_stock NOT IN ('D','F')"
    else raise Invalid,"Modalidad de partida desconocida."
    end
    filters=[variance,mode].compact
    article=supplier_order_article(query)
    filters<<"l.articulo=(SELECT id FROM books WHERE id=?)" if article
    [filters.empty? ? nil : filters.map{|sql|"("+sql+")"}.join(" AND "),article ? [article] : []]
  end

  def archived_supplier_headers(predicate,condition)
    schema=archived_supplier_schema
    <<~SQL
      WITH cabeceras AS (SELECT h.* FROM #{schema}pilot_hist_entregas_proveedor h WHERE #{predicate}),
      conteos AS (
        SELECT l.location,l.albaran,COUNT(*) AS n,
          #{condition ? "COUNT(CASE WHEN "+condition+" THEN 1 END)" : "COUNT(*)"} AS coincidentes,
          #{ARCHIVED_RECEIPT_VARIANCES.map{|_,(condition,name)|"COUNT(CASE WHEN "+condition+" THEN 1 END) AS "+name}.join(", ")},
          CASE WHEN COUNT(l.documentadas)=COUNT(*) THEN CAST(SUM(l.documentadas) AS bigint) END AS documentadas,
          CASE WHEN COUNT(l.recibidas)=COUNT(*) THEN CAST(SUM(l.recibidas) AS bigint) END AS recibidas
        FROM #{schema}pilot_hist_entregas_partidas l JOIN cabeceras h ON h.location=l.location AND h.albaran=l.albaran
        GROUP BY l.location,l.albaran
      ), documentos AS (
        SELECT h.albaran,h.proveedor,h.proveedor_nombre,h.referencia,CAST(h.fecha AS text) AS fecha,CAST(h.fecha_alta AS text) AS fecha_alta,
          h.tipo,h.tipo_doc,h.tipo_stock,h.tipo_precio,h.divisa,h.divisa_nombre,CAST(h.importe AS text) AS importe,
          CAST(h.gastos AS text) AS gastos,CAST(h.descuento AS text) AS descuento,COALESCE(c.n,0) AS partidas_total,
          COALESCE(c.coincidentes,0) AS partidas_coincidentes,
          #{ARCHIVED_RECEIPT_VARIANCES.values.map{|_,name|"COALESCE(c."+name+",0) AS "+name}.join(", ")},
          COALESCE(c.partidas_menos+c.partidas_mas,0) AS partidas_con_diferencia,
          CASE WHEN c.n IS NULL THEN 0 ELSE c.documentadas END AS unidades_documentadas,
          CASE WHEN c.n IS NULL THEN 0 ELSE c.recibidas END AS unidades_recibidas
        FROM cabeceras h LEFT JOIN conteos c ON c.location=h.location AND c.albaran=h.albaran
      )
    SQL
  end

  def archived_supplier_header(row)
    row["id"]=row.delete("albaran").to_s
    row["origen"]="historico"
    row["clase_documento"]="albaran_proveedor"
    %w[fecha fecha_alta].each do |key|
      next unless row[key]
      datetime,_,fraction=row.fetch(key).tr(" ","T").partition(".")
      row[key]=datetime+"."+fraction.ljust(3,"0")
    end
    row
  end

  def list_archived_supplier_orders(query,offset)
    condition,line_args=archived_line_selection(query)
    matched=condition ? " WHERE partidas_coincidentes>0" : ""
    filters=["h.location=?"];args=[location]
    if query["articulo"] && !query["articulo"].empty?
      # Use the publication's (location,articulo,albaran) index to restrict the
      # documents before aggregating all their lines for the full receipt totals.
      filters<<"h.albaran IN (SELECT l.albaran FROM "+archived_supplier_schema+"pilot_hist_entregas_partidas l WHERE l.location=? AND l.articulo=?)"
      args.concat([location,query["articulo"]])
    end
    from,to=%w[desde hasta].map{|k|warehouse_history_day(query[k])}
    raise Invalid,"Revise el intervalo de fechas." if from && to && from>to
    if from
      filters<<"h.fecha>=?";args<<from.iso8601
    end
    if to && to<Date.new(9999,12,31)
      filters<<"h.fecha<?";args<<(to+1).iso8601
    elsif to
      filters<<"h.fecha IS NOT NULL"
    end
    %w[proveedor tipo_stock].each do |key|
      value=query[key]
      next if value.nil? || value==""
      raise Invalid,"Filtro histórico inválido." unless value.is_a?(String) && value.size<=240 && !value.match?(/[[:cntrl:]]/)
      filters<<"h."+key+"=?";args<<value
    end
    term=query.fetch("q","").strip
    raise Invalid,"La búsqueda histórica es demasiado larga." if term.size>240
    unless term.empty?
      # Match line text against the whole document before paging. Report totals always cover its full set of lines.
      pattern=BookFilters.pattern(term)
      header=%w[h.proveedor h.proveedor_nombre h.referencia].map{|f|"anaquel_buscar(#{f}) LIKE ? ESCAPE '!'"}.join(" OR ")
      line=%w[l.articulo l.descripcion b.code b.isbn b.title].map{|f|"anaquel_buscar(#{f}) LIKE ? ESCAPE '!'"}.join(" OR ")
      filters<<("(CAST(h.albaran AS text)=? OR "+header+" OR EXISTS (SELECT 1 FROM "+archived_supplier_schema+
        "pilot_hist_entregas_partidas l LEFT JOIN books b ON b.id=l.articulo WHERE l.location=h.location AND l.albaran=h.albaran AND ("+line+")))")
      args.concat([term]+[pattern]*8)
    end
    order=archived_supplier_sort(query,{"fecha"=>"fecha","proveedor"=>"anaquel_buscar(COALESCE(proveedor_nombre,proveedor))",
      "referencia"=>"anaquel_buscar(referencia)","albaran"=>"albaran","partidas"=>"partidas_total","unidades_recibidas"=>"unidades_recibidas"},"fecha")
    result={"origen"=>"historico","publicado"=>false,"corte"=>nil,"total"=>0,"offset"=>offset,"siguiente"=>nil,"filas"=>[]}
    db.transaction(read_only:true) do
      marker=archived_supplier_publication
      next result unless marker
      result.merge!("publicado"=>true,"corte"=>marker["corte"])
      predicate=filters.join(" AND ")
      headers=archived_supplier_headers(predicate,condition)
      args.concat(line_args)
      rows=db.rows(headers+"SELECT documentos.*,COUNT(*) OVER() AS total FROM documentos"+matched+" ORDER BY "+order+",albaran DESC LIMIT 50 OFFSET ?",*args,offset)
      result["total"]=if rows.any?
        rows.first.fetch("total").to_i
      elsif offset>0
        db.one(headers+"SELECT COUNT(*) AS n FROM documentos"+matched,*args).fetch("n").to_i
      else
        0
      end
      result["filas"]=rows.map{|row|row.delete("total");archived_supplier_header(row)}
      result["siguiente"]=offset+rows.size if offset+rows.size<result["total"]
      result
    end
  end

  def supplier_json_value(expression,key)
    db.postgres ? "(CAST(#{expression} AS jsonb)->>'#{key}')" : "json_extract(#{expression},'$.#{key}')"
  end

  # Standalone returns have an exact imported lot but no original PDF line number.
  # Events already written through this register have their receipt allocations.
  def independent_lot_returns
    <<~SQL
      FROM supplier_import_lots il JOIN consignment_events e ON e.lot=il.lot
      WHERE e.kind='devolucion_proveedor' AND NOT EXISTS
        (SELECT 1 FROM supplier_order_returns recorded WHERE recorded.document=e.source)
    SQL
  end

  def supplier_order_headers(include_linked:false)
    canonical=include_linked ? "" : " AND (i.stock_document IS NULL OR NOT EXISTS(SELECT 1 FROM supplier_import_orders po WHERE po.import_id=i.id))"
    visible=role=="contabilidad" ? " AND i.stock_document IS NOT NULL " : ""
    labels=%w[proveedor referencia].zip(%w[supplier reference]).map do |key,col|
      "CASE WHEN i.stock_document IS NOT NULL OR v.revision>0 THEN i.#{col} ELSE "+supplier_json_value("v.source_header",key)+" END AS "+key
    end
    imported_returns="(SELECT COALESCE(CAST(SUM(l.quantity) AS bigint),0) FROM supplier_order_return_lines l WHERE l.receipt=i.stock_document)"
    purchase_returns="(SELECT COALESCE(CAST(SUM(l.quantity) AS bigint),0) FROM receipts r JOIN supplier_order_return_lines l ON l.receipt=r.document WHERE r.purchase_order=o.id)"
    purchase_modes=<<~SQL
      (SELECT CASE WHEN MAX(CASE WHEN t.modality='mixta' THEN 1 ELSE 0 END)=1 OR COUNT(DISTINCT t.modality)>1 THEN 'mixta'
        WHEN COUNT(t.modality)=COUNT(*) THEN MIN(t.modality) END
       FROM receipts r LEFT JOIN supplier_imports i ON i.stock_document=r.document AND i.location=o.location
       LEFT JOIN effective_supplier_import_terms t ON t.import_id=i.id WHERE r.purchase_order=o.id)
    SQL
    lot_returns="(SELECT COALESCE(CAST(SUM(e.quantity) AS bigint),0) "+independent_lot_returns+" AND il.import_id IN (SELECT po.import_id FROM supplier_import_orders po WHERE po.purchase_order=o.id))"
    <<~SQL
      SELECT i.id,'importacion' AS origen,#{labels.join(',')},CASE WHEN i.stock_document IS NULL THEN 'borrador' ELSE 'recibido' END AS estado,
        COALESCE(i.posted_at,i.created_at) AS fecha,i.filename AS nombre_archivo,t.modality AS modalidad,
        (SELECT COALESCE(CAST(SUM(l.quantity) AS BIGINT),0) FROM supplier_import_lines l WHERE l.import_id=i.id AND l.omitted_reason IS NULL AND i.stock_document IS NOT NULL) AS unidades_recibidas,
        #{imported_returns}+(SELECT COALESCE(CAST(SUM(e.quantity) AS BIGINT),0) #{independent_lot_returns} AND il.import_id=i.id) AS unidades_devueltas
      FROM supplier_imports i LEFT JOIN supplier_import_reviews v ON v.import_id=i.id
      LEFT JOIN effective_supplier_import_terms t ON t.import_id=i.id WHERE i.location=? AND i.kind='recepcion' #{visible} #{canonical}
      UNION ALL
      SELECT o.id,'compra',o.supplier,o.id,
        CASE WHEN o.state='cancelado' THEN 'cancelado' WHEN o.state='recibido' THEN 'recibido'
         WHEN EXISTS(SELECT 1 FROM purchase_lines p WHERE p.purchase_order=o.id AND p.received>0) THEN 'parcial' ELSE 'pedido' END,
        o.at,CAST(NULL AS TEXT),#{purchase_modes},(SELECT COALESCE(CAST(SUM(p.received) AS BIGINT),0) FROM purchase_lines p WHERE p.purchase_order=o.id),#{purchase_returns}+#{lot_returns}
      FROM purchase_orders o WHERE o.location=?
    SQL
  end

  def supplier_order_header(id)
    records=db.rows("SELECT * FROM ("+supplier_order_headers(include_linked:true)+") p WHERE id=?",location,location,id)
    raise Invalid,"Pedido no disponible" unless records.one?
    records.first
  end

  def verify_order_receipt!(id,receipt)
    rows=db.rows(<<~SQL,id,location,receipt,id,location,receipt)
      SELECT p.id,'compra' AS origen,p.supplier AS proveedor,d.reference AS referencia
      FROM purchase_orders p JOIN receipts r ON r.purchase_order=p.id
      JOIN stock_documents d ON d.id=r.document AND d.location=p.location AND d.kind='recepcion'
      WHERE p.id=? AND p.location=? AND r.document=?
      UNION ALL
      SELECT i.id,'importacion' AS origen,i.supplier AS proveedor,d.reference AS referencia
      FROM supplier_imports i JOIN stock_documents d ON d.id=i.stock_document AND d.location=i.location AND d.kind='recepcion'
      WHERE i.id=? AND i.location=? AND i.stock_document=? AND i.kind='recepcion'
    SQL
    raise Invalid,"La remisión no está disponible en este pedido." unless rows.one?
    rows.first
  end

  def receipt_line_terms(imported,line,book)
    <<~SQL
      LEFT JOIN effective_supplier_import_terms t ON t.import_id=#{imported}.id
      LEFT JOIN supplier_import_line_terms lt ON lt.import_id=#{imported}.id AND lt.line_number=#{line}
      LEFT JOIN effective_supplier_import_line_lots il ON il.import_id=#{imported}.id AND il.line_number=#{line} AND il.book=#{book} AND COALESCE(lt.modality,t.modality)='consignacion'
    SQL
  end

  def allocated_return_scope(imported,terms:false)
    receipts=imported ? "SELECT stock_document FROM supplier_imports WHERE id=?" : "SELECT document FROM receipts WHERE purchase_order=?"
    <<~SQL
      FROM supplier_order_return_lines l JOIN stock_documents d ON d.id=l.document AND d.kind='devolucion_proveedor'
      JOIN stock_documents src ON src.id=l.receipt AND src.location=d.location AND src.kind='recepcion'
      JOIN books b ON b.id=l.book
      #{terms ? "LEFT JOIN supplier_imports i ON i.stock_document=src.id AND i.location=src.location "+receipt_line_terms("i","l.source_line","l.book")+" LEFT JOIN consignment_lots lc ON lc.id=il.lot AND lc.location=src.location AND lc.book=l.book" : ""}
      WHERE d.location=? AND l.receipt IN (#{receipts})
    SQL
  end

  def supplier_order_snapshot(id)
    header=supplier_order_header(id)
    imported=header["origen"]=="importacion"
    unless imported
      evidence=issued_reorder_evidence(id)
      header["revision_reposicion"]=evidence if evidence
    end
    proof=imported ? import_record(id) : {}
    header["archivo"]=imported ? id : nil
    header["original_disponible"]=proof["original_disponible"]==1
    header["modalidad"]=proof["modality"] if imported
    header["purchase_order"]=proof["purchase_order"] if imported && proof["purchase_order"]
    scope=imported ? "i.id=?" : "EXISTS(SELECT 1 FROM supplier_import_orders po WHERE po.import_id=i.id AND po.purchase_order=?)"
    header["archivos"]=db.rows(<<~SQL,id,location)
      SELECT i.id,i.filename AS nombre,i.reference AS referencia,i.stock_document AS documento,t.modality AS modalidad,
        #{SupplierImports::ORIGINAL_METADATA} FROM supplier_imports i LEFT JOIN effective_supplier_import_terms t ON t.import_id=i.id
      WHERE #{scope} AND i.stock_document IS NOT NULL AND i.location=? ORDER BY i.posted_at,i.id
    SQL
    header["archivos"].each{|f|f["original_disponible"]=f["original_disponible"]==1}
    header["devoluciones"]=db.rows(<<~SQL,location,id)
      SELECT d.id,d.reference AS referencia,d.at AS fecha,d.reason AS motivo,d.operator AS operador,
        CAST(SUM(l.quantity) AS bigint) AS unidades,'pedido' AS origen #{allocated_return_scope(imported)}
      GROUP BY d.id,d.reference,d.at,d.reason,d.operator ORDER BY d.at DESC,d.id
    SQL
    if header["estado"]!="borrador"
      extra=db.rows(<<~SQL,id,location)
        SELECT e.source AS id,e.reference AS referencia,e.at AS fecha,CAST(NULL AS TEXT) AS motivo,e.operator AS operador,
          e.quantity AS unidades,'lote' AS origen,il.lot AS lote #{independent_lot_returns}
        AND il.import_id IN (SELECT i.id FROM supplier_imports i WHERE #{scope} AND i.location=?) ORDER BY e.at DESC,e.id
      SQL
      header["devoluciones"]=(header["devoluciones"]+extra).sort_by{|r|[r["fecha"],r["id"]]}.reverse
    end
    if header["estado"]=="borrador"
      decisions=JSON.parse(proof["decisions"] || "[]").to_h{|r|[r["linea"],r]}
      lines=db.rows("SELECT line_number,source_data FROM supplier_import_lines WHERE import_id=? ORDER BY line_number",id).map{|line|[line.fetch("line_number"),JSON.parse(line.fetch("source_data"))]}
      exact=exact_supplier_books(lines.map{|number,raw|raw["codigo"] unless decisions.key?(number)})
      header["partidas"]=lines.map do |number,raw|
        saved=decisions.fetch(number,{})
        suggested=decisions.key?(number) ? nil : exact[raw["codigo"]]
        raw.merge!(saved.fetch("correccion",{}))
        {"articulo"=>saved["book"] || suggested,"coincidencia_sugerida"=>!suggested.nil?,"codigo"=>raw["codigo"],"isbn"=>nil,"titulo"=>raw["titulo"],"solicitadas"=>saved.fetch("cantidad",raw["quantity"]),
         "modalidad"=>saved["modalidad"] || (%w[en_firme consignacion].include?(proof["modality"]) ? proof["modality"] : nil),
         "documentadas"=>documented_supplier_quantity(raw),"recibidas"=>0,"devueltas"=>0,"devolvibles"=>0,"recepciones"=>[],"omitida"=>!!(saved["omitir"]||saved["motivo"])}
      end
    else
      header["partidas"]=supplier_order_lines(header)
      if imported
        source_rows=supplier_comparison_rows(id,proof["decisions"]).reject{|r|r["estado"]=="omitida"}.group_by{|r|r["articulo"]}
        header["partidas"].each do |part|
          quantities=source_rows.fetch(part.fetch("articulo")).map{|r|r["documentadas"]}
          part["documentadas"]=quantities.include?(nil) ? nil : quantities.sum
        end
      end
    end
    header
  end

  def supplier_order_lines(header,receipt:nil)
    id=header.fetch("id"); imported=header.fetch("origen")=="importacion"
    if imported
      basis="SELECT book,CAST(SUM(quantity) AS bigint) AS ordered FROM supplier_import_lines WHERE import_id=? AND omitted_reason IS NULL AND book IS NOT NULL GROUP BY book"
      scope="SELECT stock_document AS receipt FROM supplier_imports WHERE id=?"
    else
      basis="SELECT book,ordered FROM purchase_lines WHERE purchase_order=?"
      scope="SELECT document AS receipt FROM receipts WHERE purchase_order=?"
    end
    scope_args=[id]
    basis_args=[id]
    if receipt
      scope+=" AND "+(imported ? "stock_document" : "document")+"=?"
      scope_args<<receipt
      # Select only products actually received on this document. Keep the
      # original order quantity and evaluate physical stock and holds in store.
      basis="SELECT o.* FROM ("+basis+") o WHERE EXISTS(SELECT 1 FROM movements m WHERE m.book=o.book AND m.location=? AND m.source_kind='recepcion' AND m.source_id=? AND m.delta>0)"
      basis_args.concat([location,receipt])
    end
    sources=db.rows(<<~SQL,*scope_args).group_by{|r|r["book"]}
      WITH scope AS (#{scope}), allocations AS (
        SELECT l.receipt,l.book,l.source_line,CAST(SUM(l.quantity) AS bigint) AS devueltas
        FROM supplier_order_return_lines l JOIN scope s ON s.receipt=l.receipt GROUP BY l.receipt,l.book,l.source_line
      ), received AS (
        SELECT l.book,i.stock_document AS documento,i.reference AS referencia,l.line_number AS linea,l.quantity AS recibidas,
          i.id AS archivo,COALESCE(lt.modality,t.modality) AS modalidad,c.id AS lote,c.unit_due AS importe_proveedor_unitario,c.on_hand AS stock_lote,d.at AS at
        FROM scope s JOIN stock_documents d ON d.id=s.receipt JOIN supplier_imports i ON i.stock_document=d.id AND i.location=d.location
        JOIN supplier_import_lines l ON l.import_id=i.id #{receipt_line_terms("i","l.line_number","l.book")}
        LEFT JOIN consignment_lots c ON c.id=il.lot AND c.location=d.location AND c.book=l.book
        WHERE l.book IS NOT NULL AND l.omitted_reason IS NULL
        UNION ALL
        SELECT m.book,d.id,d.reference,0,m.delta,NULL,NULL,NULL,NULL,NULL,d.at
        FROM scope s JOIN stock_documents d ON d.id=s.receipt JOIN movements m ON m.source_id=d.id AND m.location=d.location
        WHERE m.source_kind='recepcion' AND m.delta>0 AND NOT EXISTS(SELECT 1 FROM supplier_imports i WHERE i.stock_document=d.id)
      )
      SELECT r.*,COALESCE(a.devueltas,0) AS devueltas FROM received r LEFT JOIN allocations a
        ON a.receipt=r.documento AND a.book=r.book AND a.source_line=r.linea ORDER BY r.at,r.documento,r.linea
    SQL
    return [] if receipt && sources.empty?
    rows=db.rows(<<~SQL,*basis_args,location,now,location,location)
      WITH ordered AS (#{basis}) SELECT b.id AS articulo,b.title AS titulo,b.code AS codigo,b.isbn,o.ordered AS solicitadas,
       COALESCE(s.quantity,0) AS physical,
       COALESCE((SELECT CAST(SUM(l.quantity) AS bigint) FROM hold_lines l JOIN customer_holds h ON h.id=l.hold_id WHERE l.book=b.id AND h.location=? AND h.state='activo' AND h.expires_at>?),0) AS reserved,
       COALESCE((SELECT CAST(SUM(c.on_hand) AS bigint) FROM consignment_lots c WHERE c.book=b.id AND c.location=?),0) AS consigned
       FROM ordered o JOIN books b ON b.id=o.book LEFT JOIN stock s ON s.book=b.id AND s.location=? ORDER BY b.title,b.id
    SQL
    lot_returns=db.rows("SELECT il.lot,CAST(SUM(e.quantity) AS bigint) AS units "+independent_lot_returns+
      " AND il.import_id IN (SELECT i.id FROM supplier_imports i WHERE i.stock_document IN ("+scope+")) GROUP BY il.lot",*scope_args).to_h{|r|[r["lot"],r["units"]]}
    ownership=rows.map{|row|row.fetch("articulo")}.each_slice(100).flat_map{|ids|ownership_for(ids)}.to_h{|r|[r["id"],r.fetch("consignacion").to_i]}
    rows.each do |row|
      book=row.fetch("articulo")
      receipts=sources.fetch(book,[])
      physical=row.delete("physical")
      available=[physical-row.delete("reserved"),0].max
      firm=[physical-[row.delete("consigned"),ownership.fetch(book)].max,0].max
      pools=receipts.group_by{|r|r["lote"]}
      direct=pools.keys.compact.sum{|lot|lot_returns.fetch(lot,0)}
      units=pools.sum do |lot,lines|
        remainder=lines.sum{|r|r["recibidas"]-r["devueltas"]}-(lot ? lot_returns.fetch(lot,0) : 0)
        balance=lot ? lines.first.fetch("stock_lote") : firm
        capacity=[[balance,remainder].min,0].max
        lines.each do |r|
          pool=r["modalidad"] && r["modalidad"]!="en_firme" && !lot ? 0 : capacity
          r["saldo_modalidad"]=pool
          r["devolvibles"]=[r["recibidas"]-r["devueltas"],pool,available].min
          %w[book stock_lote at].each{|key|r.delete(key)}
        end
        [capacity,lines.sum{|r|r["devolvibles"]}].min
      end
      modes=receipts.map{|r|r["modalidad"]}.uniq
      row["modalidad"]=modes.size==1 ? modes.first : (%w[en_firme consignacion].all?{|m|modes.include?(m)} ? "mixta" : nil)
      row["lote"]=pools.size==1 ? pools.keys.first : nil
      row.merge!("recibidas"=>receipts.sum{|r|r["recibidas"]},"devueltas"=>receipts.sum{|r|r["devueltas"]}+direct,
        "devueltas_lote_sin_partida"=>direct,"devolvibles"=>[available,units].min,"recepciones"=>receipts)
    end
  end
end
