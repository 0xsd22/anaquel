require "date"

module InventorySources
  WAREHOUSE_HISTORY_COLUMNS=%w[codigo fecha tipo_mov operacion afecta_stock cantidad cantidad_total saldo reservado documento tipo_doc fecha_documento variacion operador].freeze

  def historical_inventory_article(query,offset)
    allow("gerencia","almacen","contabilidad")
    article=query["id"]
    raise Invalid,"Indique el identificador del artículo." unless article.is_a?(String) && article.size.between?(1,150) && !article.strip.empty? && !article.match?(/[[:cntrl:]]/)
    raise Invalid,"Desplazamiento de página inválido." unless offset.is_a?(Integer) && offset.between?(0,2_147_483_647)
    first,last=%w[desde hasta].map{|key|warehouse_history_day(query[key])}
    raise Invalid,"La fecha inicial es posterior a la final." if first && last && first>last
    key=query.fetch("ordenar","fecha")
    direction=query.fetch("direccion",key=="fecha" ? "desc" : "asc")
    raise Invalid,"Columna o dirección de orden desconocida." unless WAREHOUSE_HISTORY_COLUMNS.include?(key) && %w[asc desc].include?(direction)
    order=case key
    when "fecha" then "m.fecha "+direction.upcase+",m.codigo "+direction.upcase
    when "codigo" then "m.codigo "+direction.upcase
    else "m."+key+" "+direction.upcase+" NULLS LAST,m.fecha DESC,m.codigo DESC"
    end
    result={"publicado"=>false,"articulo"=>article,"corte"=>nil,"desde"=>first&.iso8601,"hasta"=>last&.iso8601,"total"=>0,"siguiente"=>nil,"registros"=>[]}

    db.transaction(read_only:true) do
      raise Invalid,"Artículo no disponible en esta ubicación." unless db.one("SELECT 1 AS ok FROM stock WHERE location=? AND book=?",location,article)
      schema=db.postgres ? "public." : ""
      marker=warehouse_history_marker(schema)
      next result unless marker
      result["publicado"]=true
      result["corte"]=marker["corte"]
      base=" FROM #{schema}pilot_hist_movimientos_almacen m WHERE m.location=? AND m.articulo=?"
      args=[location,article]
      if first
        base+=" AND m.fecha>=?"
        args<<first.iso8601
      end
      # The source datetime ranges through 9999-12-31. Use day boundaries to
      # retain every fractional second of the last day and use the time index.
      if last && last!=Date.new(9999,12,31)
        base+=" AND m.fecha<?"
        args<<(last+1).iso8601
      end
      result["total"]=Integer(db.one("SELECT COUNT(*) AS n"+base,*args).fetch("n"))
      projection=WAREHOUSE_HISTORY_COLUMNS.map do |col|
        %w[fecha fecha_documento codigo documento].include?(col) ? "CAST(m.#{col} AS text) AS #{col}" : "m."+col
      end.join(",")
      rows=db.rows("SELECT "+projection+base+" ORDER BY "+order+" LIMIT 50 OFFSET ?",*args,offset)
      rows.each do |row|
        %w[fecha fecha_documento].each{|field|row[field]=row[field].tr(" ","T") if row[field]}
      end
      link_supplier_deliveries(rows,schema,article)
      result["registros"]=rows
      result["siguiente"]=offset+rows.size if offset+rows.size<result["total"]
      result
    end
  end

  # Original EM journal entries have a document number, but other event types
  # reuse the same numbers. Compare complete per-article groups across all dates
  # so a filtered page cannot hide an absent or repeated line.
  def link_supplier_deliveries(rows,schema,article)
    incoming=rows.select{|r|r["tipo_mov"]=="E" && r["tipo_doc"]=="EM" && r["documento"]}
    return if incoming.empty? || !archived_supplier_publication
    ids=incoming.map{|r|r["documento"]}.uniq
    slots=Array.new(ids.size,"?").join(",")
    docs=db.rows(<<~SQL,location,article,*ids,location,article)
      WITH recorded AS (
        SELECT m.documento,COUNT(*) AS entries,SUM(m.cantidad) AS units
        FROM #{schema}pilot_hist_movimientos_almacen m
        WHERE m.location=? AND m.articulo=? AND m.tipo_mov='E' AND m.tipo_doc='EM' AND m.documento IN (#{slots})
        GROUP BY m.documento
      )
      SELECT r.documento FROM recorded r JOIN #{schema}pilot_hist_entregas_partidas l ON l.albaran=r.documento
      JOIN #{schema}pilot_hist_entregas_proveedor h ON h.location=l.location AND h.albaran=l.albaran
      JOIN #{schema}pilot_hist_entregas_publicacion d ON d.location=h.location
      JOIN #{schema}pilot_hist_movimientos_publicacion w ON w.location=d.location AND w.manifest=d.manifest
        AND w.archive_snapshot=d.archive_snapshot AND w.restore_identity=d.restore_identity
      WHERE l.location=? AND l.articulo=? GROUP BY r.documento,r.entries,r.units
      HAVING COUNT(*)=r.entries AND COUNT(l.recibidas)=r.entries AND SUM(l.recibidas)=r.units
    SQL
    matched=docs.to_h{|r|[r.fetch("documento").to_s,true]}
    incoming.each{|r|r["entrega_proveedor_historica"]=r["documento"] if matched[r["documento"]]}
  end
  private :link_supplier_deliveries

  def warehouse_history_day(value)
    return if value.nil?
    raise Invalid,"Escriba una fecha en formato AAAA-MM-DD." unless value.is_a?(String) && value.match?(/\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z/) && value[0,4]!="0000"
    Date.iso8601(value,Date::GREGORIAN)
  rescue ArgumentError
    raise Invalid,"Escriba una fecha válida."
  end

  def warehouse_history_marker(schema)
    table="pilot_hist_movimientos_publicacion"
    present=if db.postgres
      db.one("SELECT 1 AS ok WHERE to_regclass(?) IS NOT NULL",schema+table)
    else
      db.one("SELECT 1 AS ok FROM sqlite_master WHERE type='table' AND name=?",table)
    end
    return unless present
    return unless db.one("SELECT 1 AS ok FROM #{schema}#{table} WHERE location=?",location)
    # An attested publication has the same branch, media, archive and restore
    # identity as its bibliographic publication and the local center-10 opening.
    marker=db.one(<<~SQL,location)
      SELECT p.controls FROM #{schema}#{table} p
      JOIN #{schema}pilot_biblio_publicacion b ON b.location=p.location AND b.manifest=p.manifest
        AND b.archive_snapshot=p.archive_snapshot AND b.restore_identity=p.restore_identity
      JOIN #{schema}pilot_opening o ON o.singleton AND o.center_code='10' AND o.snapshot=p.manifest
      WHERE p.location=?
    SQL
    raise "El historial de almacén difiere de la apertura." unless marker
    raw=marker.fetch("controls")
    controls=raw.is_a?(String) ? JSON.parse(raw) : raw
    cutoff=controls.fetch("corte")
    if cutoff
      raise "Fecha de corte de almacén inválida." unless cutoff.is_a?(String) && cutoff.match?(/(?:Z|[+-][0-9]{2}:[0-9]{2})\z/)
      DateTime.rfc3339(cutoff)
    end
    {"corte"=>cutoff}
  rescue ArgumentError
    raise "Fecha de corte de almacén inválida."
  end

  private :warehouse_history_day,:warehouse_history_marker

  # Bind a document to the actual local movement. At a transfer destination the
  # originating journal must contain the matching outbound leg for this book.
  STOCK_DOCUMENT_MATCH = <<~SQL.freeze
    d.id=m.source_id AND d.kind=m.source_kind AND
    (d.location=m.location OR (d.kind='traslado' AND m.delta>0 AND EXISTS (
      SELECT 1 FROM movements origin WHERE origin.source_kind='traslado' AND origin.source_id=d.id
        AND origin.location=d.location AND origin.book=m.book AND origin.delta=-m.delta)))
  SQL

  LOT_EVENT_MATCH = <<~SQL.freeze
    l.book=m.book AND l.location=m.location AND e.source=m.source_id AND
    ((m.source_kind='consignacion_recepcion' AND e.kind='recepcion' AND e.quantity=m.delta) OR
     (m.source_kind='consignacion_devolucion' AND e.kind='devolucion_proveedor' AND e.quantity=-m.delta))
  SQL

  def receipt_labels(document)
    allow("gerencia","almacen")
    db.transaction(read_only:true) do
      receipt=db.one("SELECT id,reference FROM stock_documents WHERE location=? AND kind='recepcion' AND id=?",location,document)
      raise Invalid,"Recepción no disponible en esta ubicación" unless receipt
      rows=db.rows(<<~SQL,document,location)
        SELECT b.id,b.code,b.title,b.isbn,b.price,SUM(m.delta) AS cantidad FROM movements m
        JOIN books b ON b.id=m.book
        WHERE m.source_kind='recepcion' AND m.source_id=? AND m.location=?
        GROUP BY b.id,b.code,b.title,b.isbn,b.price HAVING SUM(m.delta)>0 ORDER BY b.title,b.id
      SQL
      rows.each do |r|
        r["cantidad"]=Integer(r["cantidad"])
        r["scan_isbn"]=BookISBN.ean13(r["isbn"])
      end
      apply_discounts(rows,now)
      {"documento"=>receipt["id"],"referencia"=>receipt["reference"],"total"=>rows.sum{|r|r["cantidad"]},"articulos"=>rows}
    end
  end

  DOCUMENTED_MOVEMENT = <<~SQL.freeze
    CASE WHEN EXISTS (SELECT 1 FROM stock_documents d WHERE #{STOCK_DOCUMENT_MATCH})
          OR (m.source_kind IN ('consignacion_recepcion','consignacion_devolucion') AND EXISTS (
            SELECT 1 FROM consignment_lots l JOIN consignment_events e ON e.lot=l.id WHERE #{LOT_EVENT_MATCH}))
          THEN m.id END
  SQL

  def inventory_journal(book,offset)
    db.rows(<<~SQL,book,location,offset)
      WITH page AS (SELECT * FROM movements WHERE book=? AND location=? ORDER BY at DESC,id DESC LIMIT 51 OFFSET ?)
      SELECT m.at,m.source_kind,m.source_id,m.delta,m.operator,
        #{DOCUMENTED_MOVEMENT} AS movimiento_documentado
      FROM page m ORDER BY m.at DESC,m.id DESC
    SQL
  end

  def inventory_document(movement,offset)
    allow("gerencia","contabilidad","almacen")
    doc=db.one(<<~SQL,movement,location)
      SELECT d.id,d.kind,d.location,d.reference,d.reason,d.operator,d.at,o.id AS pedido,o.supplier AS proveedor
      FROM movements m JOIN stock_documents d ON #{STOCK_DOCUMENT_MATCH}
      LEFT JOIN receipts r ON r.document=d.id AND d.kind='recepcion'
      LEFT JOIN purchase_orders o ON o.id=r.purchase_order AND o.location=d.location
      WHERE m.id=? AND m.location=?
    SQL
    # Count receipts can be reopened directly from the document returned by
    # checkout. Other document kinds keep their movement-based scope checks.
    doc ||= db.one(<<~SQL,movement,location)
      SELECT id,kind,location,reference,reason,operator,at,NULL AS pedido,NULL AS proveedor
      FROM stock_documents WHERE id=? AND location=? AND kind='conteo'
    SQL
    return consignment_movement_document(movement,offset) unless doc
    if %w[recepcion devolucion_proveedor].include?(doc["kind"])
      source=db.one("SELECT i.id,i.filename AS nombre,"+SupplierImports::ORIGINAL_METADATA+
        " FROM supplier_imports i WHERE i.stock_document=? AND i.location=? AND i.kind=?",doc["id"],location,doc["kind"])
      if source
        source["original_disponible"]=source["original_disponible"]==1
        doc["importacion_proveedor"]=source
        doc["pedido_proveedor"]=doc["pedido"] || source.fetch("id") if doc["kind"]=="recepcion"
      end
    end
    doc["pedido_proveedor"] ||= doc["pedido"]
    if doc["kind"]=="devolucion_proveedor"
      origin=db.one(<<~SQL,doc["id"],location)
        SELECT COALESCE(r.purchase_order,po.purchase_order,r.supplier_import) AS id FROM supplier_order_returns r
        JOIN stock_documents d ON d.id=r.document LEFT JOIN supplier_import_orders po ON po.import_id=r.supplier_import
        WHERE r.document=? AND d.location=?
      SQL
      doc["archivos_origen"]=db.rows(<<~SQL,doc["id"],location)
        SELECT i.id,i.filename AS nombre,i.reference AS referencia,i.stock_document AS documento,t.modality AS modalidad,
          #{SupplierImports::ORIGINAL_METADATA} FROM supplier_imports i LEFT JOIN effective_supplier_import_terms t ON t.import_id=i.id
        WHERE EXISTS(SELECT 1 FROM supplier_order_return_lines a WHERE a.document=? AND a.receipt=i.stock_document)
          AND i.location=? ORDER BY i.posted_at,i.id
      SQL
      doc["archivos_origen"].each{|f|f["original_disponible"]=f["original_disponible"]==1}
      doc["pedido_proveedor"]=origin.fetch("id") if origin
    end
    if doc["kind"]=="traslado"
      # A destination sees books it received. The origin can see each counterpart.
      entries=db.rows(<<~SQL,doc["id"],doc["location"],location,location,offset)
        SELECT a.book,b.title,b.code,a.location,a.delta,z.location AS destino,z.delta AS entrada
        FROM movements a JOIN books b ON b.id=a.book
        JOIN movements z ON z.source_kind=a.source_kind AND z.source_id=a.source_id AND z.book=a.book
          AND z.location<>a.location AND z.delta=-a.delta
        WHERE a.source_kind='traslado' AND a.source_id=? AND a.location=? AND a.delta<0
          AND (a.location=? OR z.location=?) ORDER BY a.book,a.id,z.id LIMIT 51 OFFSET ?
      SQL
    elsif doc["kind"]=="conteo"
      entries=db.rows(<<~SQL,doc["reference"],doc["id"],location,offset)
        SELECT m.book,b.title,b.code,m.location,m.delta,m.operator,? AS reference,c.expected,c.counted
        FROM movements m JOIN books b ON b.id=m.book
        LEFT JOIN stock_count_lines c ON c.document=m.source_id AND c.book=m.book AND c.movement=m.id
        WHERE m.source_kind='conteo' AND m.source_id=? AND m.location=? ORDER BY m.book,m.id LIMIT 51 OFFSET ?
      SQL
    else
      entries=db.rows(<<~SQL,doc["kind"],doc["id"],location,offset)
        SELECT m.book,b.title,b.code,m.location,m.delta FROM movements m JOIN books b ON b.id=m.book
        WHERE m.source_kind=? AND m.source_id=? AND m.location=? ORDER BY m.book,m.id LIMIT 51 OFFSET ?
      SQL
    end
    source_page(doc,entries,offset)
  end

  def consignment_movement_document(movement,offset)
    row=db.one(<<~SQL,movement,location)
      SELECT m.source_id AS id,m.source_kind AS kind,m.location,e.reference,e.operator,e.at,
        l.id AS lote,l.reference AS referencia_lote,l.supplier AS proveedor,m.book,b.title,b.code,m.delta
      FROM movements m JOIN books b ON b.id=m.book JOIN consignment_lots l ON l.book=m.book AND l.location=m.location
      JOIN consignment_events e ON e.lot=l.id AND #{LOT_EVENT_MATCH}
      WHERE m.id=? AND m.location=?
    SQL
    raise Invalid,"Documento de inventario no disponible en esta ubicación" unless row
    original=db.one(<<~SQL,row["lote"],location)
      SELECT i.id,i.filename AS nombre,i.reference AS referencia,i.stock_document AS documento,t.modality AS modalidad,
        po.purchase_order,#{SupplierImports::ORIGINAL_METADATA} FROM supplier_import_lots lot
      JOIN supplier_imports i ON i.id=lot.import_id LEFT JOIN effective_supplier_import_terms t ON t.import_id=i.id
      LEFT JOIN supplier_import_orders po ON po.import_id=i.id WHERE lot.lot=? AND i.location=?
    SQL
    if original
      row["pedido_proveedor"]=original.delete("purchase_order") || original.fetch("id")
      original["original_disponible"]=original["original_disponible"]==1
      row["archivos_origen"]=[original]
    end
    line=row.slice("book","title","code","delta","location")
    source_page(row.reject { |key,_| %w[book title code delta].include?(key) },offset.zero? ? [line] : [],offset)
  end
end
