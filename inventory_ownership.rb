module InventoryOwnership
  SUPPLIER_VALUE_FIELDS=%w[valor_pactado_centavos unidades_con_valor_pactado unidades_sin_tarifa unidades_en_conflicto unidades_lote_excedentes].freeze

  # Receiving history supplies the opening modality. A mixed or incomplete history
  # cannot split an opening balance. Native supplier lots carry exact quantities.
  # Outside those lots, only quantities forced by the documented inflows and the
  # remaining physical stock are attributed. A reviewed count starts a new baseline.
  def ownership_query(scope,bindings)
    historical = if db.postgres
      db.one("SELECT to_regclass('public.pilot_hist_abasto_articulos') IS NOT NULL AS ok")["ok"]
    else
      db.one("SELECT 1 FROM sqlite_master WHERE name='pilot_hist_abasto_articulos'")
    end
    history_join=historical ? "LEFT JOIN pilot_hist_abasto_articulos h ON h.articulo=b.id AND h.location=p.loc" : ""
    history=historical ? "COALESCE(h.modalidad,'sin_clasificar') AS historial,CASE WHEN h.hay_sin_clasificar THEN 1 ELSE 0 END AS parcial" : "'sin_clasificar' AS historial,0 AS parcial"
    sql=<<~SQL
      WITH place AS (SELECT CAST(? AS text) AS loc), chosen AS (#{scope}),
      mixed_firm AS (
        SELECT l.import_id,l.book,CAST(SUM(l.quantity) AS bigint) AS units
        FROM supplier_import_line_terms t JOIN supplier_import_lines l ON l.import_id=t.import_id AND l.line_number=t.line_number
        JOIN chosen k ON k.id=l.book WHERE t.modality='en_firme' GROUP BY l.import_id,l.book
      ), flows AS (
        SELECT m.book,SUM(m.delta) AS net,
          MAX(CASE WHEN (terms.modality='en_firme' OR mix.units>0) AND m.delta>0 THEN 1 ELSE 0 END) AS has_f_receipts,
          CAST(SUM(CASE WHEN terms.modality='en_firme' AND m.delta>0 THEN m.delta
                   WHEN terms.modality='mixta' AND m.delta>0 THEN COALESCE(mix.units,0)
                   WHEN m.source_kind='devolucion_proveedor' AND m.delta<0 THEN -COALESCE((
                     SELECT CAST(SUM(a.quantity) AS bigint) FROM supplier_order_return_lines a
                     JOIN supplier_imports original ON original.stock_document=a.receipt AND original.location=m.location
                     LEFT JOIN supplier_import_terms receipt_terms ON receipt_terms.import_id=original.id
                     LEFT JOIN supplier_import_line_terms line_terms ON line_terms.import_id=original.id AND line_terms.line_number=a.source_line
                     WHERE a.document=m.source_id AND a.book=m.book AND COALESCE(line_terms.modality,receipt_terms.modality)='en_firme'),0) ELSE 0 END) AS bigint) AS firm_in,
          SUM(CASE WHEN m.delta>0 AND terms.modality IS NULL AND m.source_kind<>'consignacion_recepcion' THEN m.delta ELSE 0 END) AS other_in
        FROM movements m JOIN chosen k ON k.id=m.book AND m.source_kind<>'apertura'
        JOIN place p ON p.loc=m.location LEFT JOIN supplier_imports i ON i.stock_document=m.source_id
        LEFT JOIN effective_supplier_import_terms terms ON terms.import_id=i.id
        LEFT JOIN mixed_firm mix ON mix.import_id=i.id AND mix.book=m.book
        GROUP BY m.book
      ), lots AS (
        SELECT l.book,SUM(l.on_hand) AS supplier_units,
          SUM(CASE WHEN l.on_hand>0 THEN l.on_hand*l.unit_due END) AS lot_value
        FROM consignment_lots l JOIN chosen k ON k.id=l.book
        JOIN place p ON l.location=p.loc GROUP BY l.book
      ), lot_refunds AS (
        SELECT l.book,SUM(e.quantity) AS units FROM consignment_events e JOIN consignment_lots l ON l.id=e.lot
        JOIN place p ON p.loc=l.location JOIN chosen k ON k.id=l.book WHERE e.kind='devolucion_cliente' GROUP BY l.book
      ), latest AS (
        SELECT r.book,MAX(r.version) AS version FROM inventory_ownership_reviews r JOIN chosen k ON k.id=r.book
        JOIN place p ON r.location=p.loc GROUP BY r.book
      ), raw AS (
        SELECT b.id,b.title AS titulo,b.code AS codigo,b.price AS precio,b.cost AS costo,#{history},
          COALESCE(f.has_f_receipts,0) AS has_f_receipts,COALESCE(s.quantity,0) AS physical,COALESCE(f.net,0) AS net,COALESCE(f.firm_in,0) AS firm_in,
          COALESCE(f.other_in,0)-COALESCE(a.units,0) AS unknown_in,COALESCE(l.supplier_units,0) AS supplier_units,l.lot_value,
          CASE WHEN l.book IS NULL THEN 0 ELSE 1 END AS has_lot,r.version,r.consigned,r.firm,r.firm_in AS prior_firm,
          r.unknown_in AS prior_unknown,r.supplier_units AS prior_lots,r.reference AS referencia_revision
        FROM chosen b CROSS JOIN place p LEFT JOIN stock s ON s.book=b.id AND s.location=p.loc
        LEFT JOIN flows f ON f.book=b.id LEFT JOIN lots l ON l.book=b.id LEFT JOIN lot_refunds a ON a.book=b.id
        LEFT JOIN latest v ON v.book=b.id LEFT JOIN inventory_ownership_reviews r ON r.book=v.book AND r.location=p.loc AND r.version=v.version
        #{history_join}
      ), base AS (
        SELECT raw.*,CASE WHEN physical>net THEN physical-net ELSE 0 END AS opening,
          CASE WHEN physical>supplier_units THEN physical-supplier_units ELSE 0 END AS residual,
          CASE WHEN physical<=0 THEN 0 WHEN supplier_units>physical THEN physical ELSE supplier_units END AS known_lots
        FROM raw
      ), capacities AS (
        SELECT base.*,
          CASE WHEN version IS NOT NULL THEN consigned-prior_lots WHEN historial='deposito' AND parcial=0 THEN opening ELSE 0 END AS max_c,
          CASE WHEN version IS NOT NULL THEN firm-prior_firm WHEN historial='en_firme' AND parcial=0 THEN opening ELSE 0 END+firm_in AS possible_f,
          CASE WHEN version IS NOT NULL THEN -prior_unknown WHEN historial IN ('deposito','en_firme') AND parcial=0 THEN 0 ELSE opening END+unknown_in AS max_u
        FROM base
      ), limits AS (
        SELECT capacities.*,CASE WHEN possible_f>0 THEN possible_f ELSE 0 END AS max_f FROM capacities
      ), assigned AS (
        SELECT limits.*,known_lots+CASE WHEN residual>max_f+max_u THEN residual-max_f-max_u ELSE 0 END AS consignacion,
          CASE WHEN residual>max_c+max_u THEN residual-max_c-max_u ELSE 0 END AS firme FROM limits
      ), ownership AS (
        SELECT assigned.*,residual+known_lots-consignacion-firme AS pendientes,
          CASE WHEN consignacion>0 OR supplier_units>0 OR (version IS NULL AND (has_lot=1 OR historial IN ('deposito','mixto'))) OR consigned>0 THEN 1 ELSE 0 END AS has_c,
          CASE WHEN firme>0 OR (version IS NULL AND (has_f_receipts=1 OR historial IN ('en_firme','mixto'))) OR firm>0 THEN 1 ELSE 0 END AS has_f
        FROM assigned
      ), classified AS (
        SELECT ownership.*,
          CASE WHEN supplier_units>0 AND supplier_units<=consignacion THEN lot_value END AS valor_pactado_centavos,
          CASE WHEN supplier_units<=consignacion THEN supplier_units ELSE 0 END AS unidades_con_valor_pactado,
          CASE WHEN consignacion>supplier_units THEN consignacion-supplier_units ELSE 0 END AS unidades_sin_tarifa,
          CASE WHEN supplier_units>consignacion THEN consignacion ELSE 0 END AS unidades_en_conflicto,
          CASE WHEN supplier_units>consignacion THEN supplier_units-consignacion ELSE 0 END AS unidades_lote_excedentes,
          CASE WHEN has_c=1 AND has_f=1 THEN 'mixto' WHEN has_c=1 THEN 'consignacion' WHEN has_f=1 THEN 'firme'
          WHEN pendientes>0 OR physical<0 THEN 'por_revisar' ELSE 'sin_clasificar' END AS clasificacion,
          CASE WHEN pendientes>0 OR physical<0 OR supplier_units>known_lots OR (has_c=0 AND has_f=0) THEN 1 ELSE 0 END AS por_revisar FROM ownership
      )
    SQL
    [sql,[location,*bindings]]
  end

  def ownership_info(row)
    fields=%w[clasificacion consignacion firme pendientes historial referencia_revision]
    record=row.slice(*fields)
    %w[consignacion firme pendientes].each{|key|record[key]=record.fetch(key).to_i}
    if %w[gerencia almacen contabilidad].include?(role)
      SUPPLIER_VALUE_FIELDS.each { |field| record[field]=row[field]&.to_i }
    end
    record["por_revisar"]=row.fetch("por_revisar").to_i==1
    record["revision"]=Digest::SHA256.hexdigest(JSON.generate(row.values_at("id","historial","parcial","version","physical","firm_in","unknown_in","supplier_units","net")))
    record.delete("revision") unless %w[almacen gerencia].include?(role)
    record.delete("referencia_revision") unless %w[almacen gerencia].include?(role)
    record
  end

  def ownership_for(ids)
    scope="SELECT id,title,code,price,cost FROM books WHERE id IN ("+Array.new(ids.size,"?").join(",")+")"
    prefix,args=ownership_query(scope,ids)
    db.rows(prefix+"SELECT * FROM classified",*args)
  end

  def attach_ownership(rows)
    return if rows.empty?
    records=ownership_for(rows.map{|row|row.fetch("id")}).to_h{|row|[row["id"],ownership_info(row)]}
    rows.each{|row|row["propiedad"]=records.fetch(row["id"])}
  end

  def ownership_report(params,offset)
    allow("gerencia","almacen","contabilidad")
    units,condition={"consignacion"=>["consignacion","has_c=1"],"firme"=>["firme","has_f=1"],
      "por_revisar"=>["pendientes","por_revisar=1"]}[params["modalidad"]]
    raise Invalid,"Modalidad desconocida." unless units
    raise Invalid,"Filtro de existencia desconocido." unless [nil,"todos","positivo"].include?(params["saldo"])
    condition+=" AND physical>0" if params["saldo"]=="positivo"
    term=params.fetch("q","").strip
    scope,args,=catalog_selection(term,nil,nil,params,now)
    scope="SELECT chosen_books.* FROM ("+scope+") chosen_books JOIN stock local ON local.book=chosen_books.id AND local.location=?"
    columns={"titulo"=>"anaquel_buscar(titulo)","codigo"=>"anaquel_buscar(codigo)","unidades"=>"unidades","valor_lista_centavos"=>"valor_lista_centavos","valor_costo_centavos"=>"valor_costo_centavos"}
    supplier_fields=params["modalidad"]=="consignacion" ? SUPPLIER_VALUE_FIELDS : []
    columns["valor_pactado_centavos"]="valor_pactado_centavos" unless supplier_fields.empty?
    order=TableOrder.sql(params,columns,"titulo,id")
    db.transaction(read_only:true) do
      prefix,bindings=ownership_query(scope,[*args,location])
      prefix+=", selected AS (SELECT classified.*,#{units} AS unidades,#{units}*precio AS valor_lista_centavos,#{units}*costo AS valor_costo_centavos FROM classified WHERE #{condition}) "
      supplier_totals=supplier_fields.map{|f|",SUM(#{f}) AS #{f}"}.join
      totals=db.one(prefix+<<~SQL,*bindings)
        SELECT COUNT(*) AS productos,SUM(unidades) AS unidades,SUM(valor_lista_centavos) AS valor_lista_centavos,
          SUM(valor_costo_centavos) AS valor_costo_centavos,SUM(CASE WHEN precio IS NULL THEN unidades ELSE 0 END) AS unidades_sin_precio,
          SUM(CASE WHEN costo IS NULL THEN unidades ELSE 0 END) AS unidades_sin_costo,SUM(por_revisar) AS productos_por_revisar#{supplier_totals} FROM selected
      SQL
      fields=%w[id titulo codigo clasificacion unidades precio costo valor_lista_centavos valor_costo_centavos por_revisar]+supplier_fields
      records=db.rows(prefix+"SELECT "+fields.join(",")+" FROM selected ORDER BY #{order} LIMIT 51 OFFSET ?",*bindings,offset)
      records.each do |row|
        (%w[unidades precio costo valor_lista_centavos valor_costo_centavos]+supplier_fields).each{|key|row[key]=row[key]&.to_i}
        row["por_revisar"]=row["por_revisar"].to_i==1
      end
      # With no covered units, SUM(value) is NULL. Keep a captured zero rate distinct.
      totals.each { |key,value| totals[key]=value.to_i unless key=="valor_pactado_centavos" && value.nil? }
      {"totales"=>totals,"filas"=>records.first(50),"siguiente"=>(offset+50 if records.size>50)}
    end
  end

  def review_ownership(body)
    allow("almacen","gerencia")
    id=description(body,"articulo")
    lock_book(id)
    stock=db.one("SELECT quantity FROM stock WHERE book=? AND location=?"+db.lock,id,location)
    raise Invalid,"Sin saldo registrado para este artículo." unless stock
    row=ownership_for([id]).fetch(0)
    raise Invalid,"Las existencias o la modalidad cambiaron. Actualice la ficha." unless ownership_info(row)["revision"]==body["revision"]
    consigned=integer(body.fetch("consignacion")); firm=integer(body.fetch("firme"))
    raise Invalid,"El desglose debe coincidir con el saldo físico." unless consigned+firm==stock["quantity"] && stock["quantity"]>0
    raise Invalid,"Hay ejemplares comprometidos en lotes de consignación." if consigned<row["supplier_units"].to_i
    reference=description(body,"referencia")
    db.rows("INSERT INTO inventory_ownership_reviews(location,book,version,consigned,firm,firm_in,unknown_in,supplier_units,operator,reference,reviewed_at) VALUES(?,?,?,?,?,?,?,?,?,?,?)",location,id,row["version"].to_i+1,consigned,firm,row.fetch("firm_in").to_i,row.fetch("unknown_in").to_i,row.fetch("supplier_units").to_i,operator,reference,now)
    ownership_info(ownership_for([id]).fetch(0))
  end
end
