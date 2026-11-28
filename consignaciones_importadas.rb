# The operational app reads only the immutable publication in its own pilot database.
module ImportedConsignments
  BALANCE_COUNTS=%w[filas proveedores lotes recibidas cargadas devueltas pendientes].freeze
  EVENT_COUNTS=%w[filas entrada cargo devolucion].freeze
  LOT_BALANCES=%w[recibidas cargadas devueltas pendientes].freeze
  OPENING_LINE_TERMS=%w[tipo_precio precio precio_ext descuento iva pvp].freeze
  OPENING_DEPOSIT_LINE="d.location=h.location AND d.albaran=h.albaran AND d.articulo=CAST(l.articulo AS text) AND d.tipo_stock='D'".freeze
  UNLINKED_REASONS=%w[sin_albaran sin_cabecera sin_proveedor proveedor_distinto sin_partida_articulo sin_partida_deposito].freeze
  UNLINKED_FIELDS=(%w[lote articulo codigo titulo proveedor proveedor_nombre albaran referencia_original vencimiento]+LOT_BALANCES+%w[motivo importe_liquidable]).freeze

  def consignment_delivery_lines(lot,query={},offset=0)
    allow("almacen","gerencia","contabilidad")
    lot=imported_source_id(lot.to_s,2_147_483_647)
    integer(offset,0,2_147_483_647)
    db.transaction(read_only:true) do
      marker=imported_consignment_marker
      snapshot=marker && marker.fetch("snapshot")
      raise Invalid,"No hay un corte de consignaciones publicado." unless snapshot
      raise Invalid,"El corte del lote cambió." if query.key?("corte_id") && query["corte_id"]!=snapshot
      raise Invalid,"No hay una entrega verificada para este lote." unless archived_supplier_publication
      scope=" FROM public.pilot_hist_consignacion_lotes l "+opening_candidate_line_joins+" WHERE l.snapshot=? AND l.lote=?"
      args=[location,snapshot,lot]
      header=db.one("SELECT CAST(l.articulo AS text) AS articulo,CAST(l.proveedor AS text) AS proveedor,"+
        "CAST(h.albaran AS text) AS albaran,h.referencia,h.proveedor_nombre,h.divisa,h.divisa_nombre"+scope+" LIMIT 1",*args)
      raise Invalid,"No hay una entrega verificada para este lote." unless header
      signature=OPENING_LINE_TERMS.map{|field|"d."+field}.join(",")
      counts=db.one("SELECT COUNT(*) AS condiciones_distintas,CAST(SUM(n) AS bigint) AS total_partidas "+
        "FROM (SELECT COUNT(*) AS n"+scope+" GROUP BY "+signature+") terminos",*args)
      kind=if counts.fetch("total_partidas")==1 then "unica"
           elsif counts.fetch("condiciones_distintas")==1 then "varias_iguales"
           else "varias_distintas"
           end
      raw_terms=OPENING_LINE_TERMS.map{|field|"CAST(d."+field+" AS text) AS "+field}.join(",")
      lines=db.rows("SELECT d.linea,d.descripcion,d.documentadas,d.recibidas,d.tipo_stock,"+raw_terms+scope+
        " ORDER BY d.linea LIMIT 51 OFFSET ?",*args,offset)
      counts.merge(header.slice("articulo","proveedor")).merge("lote"=>lot,"corte_id"=>snapshot,"coincidencia"=>kind,
        "entrega_origen"=>header.slice("albaran","referencia","proveedor_nombre","divisa","divisa_nombre"),
        "filas"=>lines.first(50),"offset"=>offset,"siguiente"=>(offset+50 if lines.size>50))
    end
  end

  def consignment_unlinked_deliveries(query,offset=0,csv:nil)
    allow("almacen","gerencia","contabilidad")
    integer(offset,0,2_147_483_647)
    raise Invalid,"Descargue la selección completa sin desplazamiento." if csv && offset!=0
    reason=query.fetch("motivo","todos")
    raise Invalid,"Motivo de vínculo desconocido." unless reason=="todos" || UNLINKED_REASONS.include?(reason)
    conditions,args=imported_lot_filters(query.merge("q"=>"","saldo"=>query.fetch("saldo","todos")),false)
    term=query.fetch("q","")
    raise Invalid,"La búsqueda supera 120 caracteres." unless term.is_a?(String) && term.size<=120
    order=unlinked_lot_order(query)
    result={"disponible"=>false,"evidencia_publicada"=>false,"publicacion"=>nil,"totales"=>nil,"filas"=>[],"offset"=>offset,"siguiente"=>nil}
    db.transaction(read_only:true) do
      marker=imported_consignment_marker
      snapshot=marker && marker.fetch("snapshot")
      if marker
        result["publicacion"]=marker.reject{|k,_|k=="snapshot"}.merge("corte_id"=>snapshot)
      end
      unless marker && archived_supplier_publication && db.one("SELECT 1 FROM "+archived_supplier_schema+
        "pilot_hist_entregas_publicacion p WHERE p.location=? AND p.manifest=? "+opening_restore_guard("p"),location,snapshot)
        raise Invalid,"No hay un corte común verificado de lotes y entregas para exportar." if csv
        next result
      end
      result["disponible"]=true
      evidence=opening_lot_evidence?(snapshot)
      result["evidencia_publicada"]=evidence
      relation,params=unlinked_lot_relation(snapshot,conditions,args,term,reason,evidence)
      sql=relation+"SELECT "+UNLINKED_FIELDS.join(",")+" FROM seleccion ORDER BY "+order
      if csv
        csv<<UNLINKED_FIELDS
        db.each_export_batch(sql,params) do |rows|
          rows.each do |row|
            csv<<UNLINKED_FIELDS.map do |key|
              value=row[key]
              value.is_a?(String) && value.match?(/\A[[:space:]]*[=+@-]/) ? "'"+value : value
            end
          end
        end
      else
        sums=LOT_BALANCES.map{|k|"CAST(COALESCE(SUM("+k+"),0) AS bigint) AS "+k}
        result["totales"]=db.one(relation+"SELECT COUNT(*) AS lotes,COUNT(DISTINCT articulo) AS articulos,"+
          "COUNT(DISTINCT proveedor) AS proveedores,"+sums.join(",")+" FROM seleccion",*params)
        page=db.rows(sql+" LIMIT 51 OFFSET ?",*params,offset)
        result["filas"]=page.first(50)
        result["siguiente"]=offset+50 if page.size>50
      end
      result
    end
  end

  def imported_consignments(mode,query,offset)
    allow("almacen","gerencia","contabilidad")
    raise Invalid,"Sección de consignaciones desconocida." unless %w[proveedores lotes movimientos].include?(mode)
    raise Invalid,"Desplazamiento de página inválido." unless offset.between?(0,2_147_483_647)
    terms=query["condiciones"]
    if query.key?("condiciones") && !(mode=="lotes" && %w[multiples varias_iguales varias_distintas].include?(terms))
      raise Invalid,"Filtro de partidas de entrega desconocido."
    end
    delivery=archived_delivery_number(query["entrega"]) if query.key?("entrega")
    with_names=query.fetch("incluir_nombre","0")
    raise Invalid,"Opción de nombre de proveedor inválida." unless %w[0 1].include?(with_names) && (with_names=="0" || mode=="proveedores")
    named=with_names=="1"
    ledger=mode=="movimientos"
    conditions,parameters=imported_lot_filters(query,ledger,named:named)
    fields,default_order,totals=imported_consignment_projection(mode)
    fields+=",MIN(n.nombre) AS nombre" if named
    order=imported_order(mode,query,default_order,named:named)
    names=ledger ? EVENT_COUNTS : BALANCE_COUNTS
    response={"publicacion"=>nil,"totales"=>names.to_h{|k|[k,0]},"filas"=>[],"offset"=>offset,"siguiente"=>false}
    response["evidencia_publicada"]=false unless mode=="proveedores"
    response["condiciones_disponibles"]=false if terms
    db.transaction(read_only:true) do
      marker=imported_consignment_marker
      if marker
        snapshot=marker.fetch("snapshot")
        response["publicacion"]=marker.reject{|key,_|key=="snapshot"}
        response["publicacion"]["corte_id"]=snapshot unless mode=="proveedores"
        relation=" FROM public.pilot_hist_consignacion_lotes l"
        relation+=" JOIN public.pilot_hist_consignacion_eventos e ON e.snapshot=l.snapshot AND e.lote=l.lote" if ledger
        params=[]
        if delivery
          next response unless archived_supplier_publication
          relation+=" "+opening_receipt_joins
          conditions<< "h.albaran=?"
          parameters<<delivery
          params<<location
        end
        if terms
          next response unless archived_supplier_publication
          schema=archived_supplier_schema
          next response unless db.one("SELECT 1 FROM #{schema}pilot_hist_entregas_publicacion p WHERE p.location=? AND p.manifest=? "+opening_restore_guard("p"),location,snapshot)
          response["condiciones_disponibles"]=true
          relation+=" "+opening_multiple_line_groups(terms)
          params.concat([location,snapshot])
          fields+=",g.partidas_candidatas,g.condiciones_distintas"
        end
        if named
          dictionary,bindings=opening_supplier_names(snapshot)
          relation+=" LEFT JOIN ("+dictionary+") n ON n.proveedor=CAST(l.proveedor AS text)"
          params.concat(bindings)
        end
        relation+=" WHERE "+(["l.snapshot=?"]+conditions).join(" AND ")
        params.concat([snapshot]+parameters)
        raw=db.one("SELECT "+totals+relation,*params)
        response["totales"]=names.to_h{|name|[name,Integer(raw.fetch(name))]}
        group=mode=="proveedores" ? " GROUP BY l.proveedor" : ""
        page=db.rows("SELECT "+fields+relation+group+" ORDER BY "+order+" LIMIT 51 OFFSET ?",*params,offset)
        response["siguiente"]=page.size>50
        response["filas"]=page.first(50)
        if mode=="lotes" && query["incluir_entrega"]=="1"
          link_opening_receipts(response.fetch("filas"),snapshot)
        end
        if mode!="proveedores" && opening_lot_evidence?(snapshot)
          response["evidencia_publicada"]=true
          attach_opening_lot_evidence(response.fetch("filas"),ledger)
        end
      end
      response
    end
  end

  def opening_multiple_line_groups(filter)
    signature=OPENING_LINE_TERMS.map{|column|"d."+column}.join(",")
    having=case filter
    when "varias_distintas" then "count(*)>1"
    when "varias_iguales" then "count(*)=1 AND sum(n)>1"
    else "sum(n)>1"
    end
    # Group the native decimals before counting. Identical terms can be printed
    # on multiple source lines, and NULL and zero describe different evidence.
    <<~SQL
      JOIN (SELECT lote,CAST(sum(n) AS bigint) AS partidas_candidatas,count(*) AS condiciones_distintas
        FROM (SELECT l.lote,count(*) AS n FROM public.pilot_hist_consignacion_lotes l
          #{opening_candidate_line_joins}
          WHERE l.snapshot=? GROUP BY l.lote,#{signature}) terms
        GROUP BY lote HAVING #{having}) g ON g.lote=l.lote
    SQL
  end

  RECONCILIATION_STATES=%w[sin_ficha negativo cero parcial suficiente].freeze
  RECONCILIATION_FIELDS=%w[articulo codigo titulo lotes pendientes disponible diferencia sin_cobertura estado].freeze
  REVIEW_FIELDS=%w[corte_id revision estado_revision].freeze
  REVIEW_STATES=%w[en_revision cotejado].freeze
  RECONCILIATION_PROJECTION="CAST(origen AS text) AS articulo,codigo,titulo,lotes,pendientes,disponible,diferencia,sin_cobertura,estado,corte_id,revision,estado_revision".freeze
  RECONCILIATION_TOTALS=%w[articulos lotes pendientes articulos_con_existencia disponible_conocido sin_cobertura_conocida pendientes_sin_ficha].freeze

  SUPPLIER_COUNTS=%w[lotes_proveedor pendientes_proveedor].freeze
  SUPPLIER_CSV_FIELDS=(%w[proveedor proveedor_nombre]+SUPPLIER_COUNTS).freeze

  # Only suppliers with positive opening lots qualify. A display name
  # is optional and comes from the frozen supplier master used by the verified
  # delivery publication. Article/distributor assignments can change independently.
  def consignment_supplier_options(query,offset=0)
    allow("almacen","gerencia","contabilidad")
    raise Invalid,"Desplazamiento de página inválido." unless offset.is_a?(Integer) && offset.between?(0,2_147_483_647)
    term=query.fetch("q","")
    raise Invalid,"La búsqueda supera 120 caracteres." unless term.is_a?(String) && term.size<=120
    supplier=reconciliation_supplier(query)
    result={"publicacion"=>nil,"filas"=>[],"offset"=>offset,"siguiente"=>nil}
    db.transaction(read_only:true) do
      marker=imported_consignment_marker
      next result unless marker
      snapshot=marker.fetch("snapshot")
      result["publicacion"]=marker.reject{|k,_|k=="snapshot"}.merge("corte_id"=>snapshot)
      names,args=opening_supplier_names(snapshot)
      where=["l.snapshot=?","l.pendientes>0"]
      args<<snapshot
      if supplier
        where<< (supplier=="sin_proveedor" ? "l.proveedor IS NULL" : "l.proveedor=?")
        args<<supplier.to_i unless supplier=="sin_proveedor"
      end
      search=""
      unless term.strip.empty?
        search="WHERE anaquel_buscar(COALESCE(n.nombre,'')) LIKE ? ESCAPE '!' OR anaquel_buscar(COALESCE(CAST(a.proveedor AS text),'Sin proveedor')) LIKE ? ESCAPE '!'"
        args.concat([BookFilters.pattern(term)]*2)
      end
      rows=db.rows(<<~SQL,*args,offset)
        WITH nombres AS (#{names}), activos AS (
          SELECT l.proveedor,COUNT(*) AS lotes,CAST(SUM(l.pendientes) AS BIGINT) AS pendientes,COUNT(DISTINCT l.articulo) AS articulos
          FROM public.pilot_hist_consignacion_lotes l WHERE #{where.join(" AND ")} GROUP BY l.proveedor
        )
        SELECT CAST(a.proveedor AS text) AS proveedor,n.nombre,a.lotes,a.pendientes,a.articulos
        FROM activos a LEFT JOIN nombres n ON n.proveedor=CAST(a.proveedor AS text)
        #{search}
        ORDER BY NULLIF(anaquel_buscar(n.nombre),'') ASC NULLS LAST,a.proveedor ASC NULLS LAST LIMIT 21 OFFSET ?
      SQL
      result["filas"]=rows.first(20)
      result["siguiente"]=offset+20 if rows.size>20
      result
    end
  end

  # Positive consignment lots carry an opening obligation. Combine every such lot
  # for the article before reading the single immutable stock balance for center 10.
  def consignment_reconciliation(query,offset,csv:nil)
    allow("almacen","gerencia","contabilidad")
    raise Invalid,"Desplazamiento de página inválido." unless offset.between?(0,2_147_483_647)
    raise Invalid,"Descargue el cotejo completo sin desplazamiento." if csv && offset!=0
    state=query.fetch("estado","todos")
    raise Invalid,"Estado del cotejo desconocido." unless %w[todos por_revisar].include?(state) || RECONCILIATION_STATES.include?(state)
    review_filter=query.fetch("revision","todos")
    raise Invalid,"Estado de revisión desconocido." unless (REVIEW_STATES+%w[pendiente todos]).include?(review_filter)
    extended=query.fetch("incluir_revision","0")
    raise Invalid,"Opción de columnas de revisión inválida." unless %w[0 1].include?(extended)
    csv_fields=extended=="1" ? RECONCILIATION_FIELDS+REVIEW_FIELDS : RECONCILIATION_FIELDS
    article=review_article_id(query["articulo"]) if query.key?("articulo")
    supplier=reconciliation_supplier(query)
    csv_fields+=SUPPLIER_CSV_FIELDS if supplier
    order=reconciliation_order(query,supplier:supplier)
    term=query.fetch("q","").strip
    raise Invalid,"La búsqueda supera 120 caracteres." if term.size>120
    totals=supplier ? RECONCILIATION_TOTALS+SUPPLIER_COUNTS : RECONCILIATION_TOTALS
    zeros=totals.to_h { |key| [key,0] }
    counts=RECONCILIATION_STATES.map { |name| {"estado"=>name,"articulos"=>0,"lotes"=>0,"pendientes"=>0} }
    result={"publicacion"=>nil,"totales"=>zeros,"por_estado"=>counts,"filas"=>[],"offset"=>offset,"siguiente"=>false}
    if supplier
      result["proveedor_seleccionado"]={"proveedor"=>(supplier unless supplier=="sin_proveedor"),"nombre"=>nil}
      counts.each{|bucket|SUPPLIER_COUNTS.each{|key|bucket[key]=0}}
    end
    db.transaction(read_only:true) do
      publication=imported_consignment_marker
      csv<<csv_fields if csv
      next result unless publication
      result["publicacion"]=publication.reject { |key,_| key=="snapshot" }.merge("corte_id"=>publication.fetch("snapshot"))
      if supplier && supplier!="sin_proveedor"
        names,name_args=opening_supplier_names(publication.fetch("snapshot"))
        named=db.one("SELECT nombre FROM ("+names+") nombres WHERE proveedor=?",*name_args,supplier)
        result.fetch("proveedor_seleccionado")["nombre"]=named && named["nombre"]
      end
      scope=reconciliation_relation(term,exact:!article.nil?,supplier:supplier)
      args=[publication.fetch("snapshot"),location]
      args<<supplier.to_i if supplier && supplier!="sin_proveedor"
      args.concat([article.to_i,article]) if article
      args.concat([BookFilters.pattern(term)]*3) unless term.empty?
      unless review_filter=="todos"
        scope+=", seleccion_revision AS (SELECT * FROM buscados WHERE estado_revision=?) "
        args<<review_filter
      end
      selection=review_filter=="todos" ? "buscados" : "seleccion_revision"
      state_filter=case state
      when "todos" then ""
      when "por_revisar" then " WHERE estado<>'suficiente'"
      else " WHERE estado=?"
      end
      selected=RECONCILIATION_STATES.include?(state) ? args+[state] : args
      projection=RECONCILIATION_PROJECTION+(supplier ? ","+SUPPLIER_COUNTS.join(",") : "")
      sql=scope+"SELECT "+projection+" FROM "+selection+state_filter+" ORDER BY "+order
      if csv
        write_reconciliation_csv(sql,selected,csv,csv_fields,result["proveedor_seleccionado"])
      else
        stats=db.rows(scope+<<~SQL,*args)
          SELECT estado,COUNT(*) AS articulos,CAST(SUM(lotes) AS text) AS lotes,CAST(SUM(pendientes) AS text) AS pendientes,
            #{SUPPLIER_COUNTS.map{|key|"CAST(SUM("+key+") AS text) AS "+key+","}.join if supplier}
            COUNT(disponible) AS articulos_con_existencia,CAST(SUM(disponible) AS text) AS disponible_conocido,
            CAST(SUM(sin_cobertura) AS text) AS sin_cobertura_conocida,
            CAST(SUM(CASE WHEN disponible IS NULL THEN pendientes ELSE 0 END) AS text) AS pendientes_sin_ficha
          FROM #{selection} GROUP BY estado
        SQL
        stats.each do |row|
          bucket=counts.find { |item| item["estado"]==row["estado"] }
          bucket.keys.each { |key| bucket[key]=Integer(row.fetch(key)) unless key=="estado" }
          if state=="todos" || state==row["estado"] || (state=="por_revisar" && row["estado"]!="suficiente")
            totals.each { |key| zeros[key]+=Integer(row[key] || 0) }
          end
        end
        page=db.rows(sql+" LIMIT 51 OFFSET ?",*selected,offset)
        result["filas"]=page.first(50)
        result["siguiente"]=page.size>50
      end
      result
    end
  end

  def consignment_review(query)
    allow("almacen","gerencia","contabilidad")
    before=query["antes_de"]
    if before && !(before.is_a?(String) && before.match?(/\A[1-9][0-9]{0,9}\z/) && before.to_i<=2_147_483_647)
      raise Invalid,"Página del historial inválida."
    end
    db.transaction(read_only:true) do
      row=authorize_consignment_review!(query)
      review_detail(row,before && before.to_i)
    end
  end

  # Safe both for initial writes and for an authenticated replay of a saved
  # success. Only the currently published, matching location and case qualify.
  def authorize_consignment_review!(params)
    allow("almacen","gerencia","contabilidad")
    article=review_article_id(params["articulo"])
    cutoff=params["corte_id"]
    unless cutoff.is_a?(String) && cutoff.bytesize.between?(1,512)
      raise Invalid,"Indique el artículo y el corte de apertura."
    end
    marker=imported_consignment_marker
    raise Invalid,"El corte seleccionado no coincide con la apertura del inventario." unless marker && marker.fetch("snapshot")==cutoff
    sql=reconciliation_relation("",exact:true)+"SELECT "+RECONCILIATION_PROJECTION+" FROM buscados"
    row=db.one(sql,cutoff,location,article.to_i,article)
    raise Invalid,"El artículo no tiene una diferencia en este corte." unless row && row.fetch("estado")!="suficiente"
    row
  end

  # Store#write owns the transaction and its retry key. The unique revision key
  # arbitrates even two first-time reviewers without locking the archived lots.
  def record_consignment_review(body)
    row=authorize_consignment_review!(body)
    unless (body.keys-%w[articulo corte_id revision estado_revision referencia nota unidades_contadas]).empty?
      raise Invalid,"La revisión contiene un campo desconocido."
    end
    version=integer(body["revision"],0,2_147_483_646)
    conflict="Otra persona actualizó la revisión. Vuelva a abrir el historial."
    raise Invalid,conflict unless row.fetch("revision")==version
    state=body["estado_revision"]
    raise Invalid,"Seleccione el estado de la revisión." unless REVIEW_STATES.include?(state)
    reference=review_evidence_text(body["referencia"],120,"la referencia")
    note=review_evidence_text(body["nota"],1000,"la nota",lines:true)
    counted=body["unidades_contadas"]
    integer(counted) unless counted.nil?
    version+=1
    inserted=db.one(<<~SQL,location,row.fetch("corte_id"),row.fetch("articulo"),version,state,reference,note,counted,operator,now)
      INSERT INTO consignment_opening_reviews(location,corte_id,articulo,revision,estado_revision,referencia,nota,unidades_contadas,operador,fecha)
      VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(location,corte_id,articulo,revision) DO NOTHING RETURNING revision
    SQL
    raise Invalid,conflict unless inserted
    review_detail(row.merge("revision"=>version,"estado_revision"=>state),nil)
  end

  private

  def opening_lot_evidence?(snapshot)
    schema=archived_supplier_schema
    table="pilot_hist_lotes_evidencia_publicacion"
    exists=if db.postgres
      db.one("SELECT 1 WHERE to_regclass(?) IS NOT NULL",schema+table)
    else
      db.one("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?",table)
    end
    return false unless exists && archived_supplier_publication
    marker=db.one(<<~SQL,location,snapshot)
      SELECT e.huella FROM #{schema}#{table} e JOIN #{schema}pilot_hist_entregas_publicacion p
        ON p.location=e.location AND p.manifest=e.manifest AND p.archive_snapshot=e.archive_snapshot AND p.restore_identity=e.restauracion
      WHERE e.location=? AND e.manifest=? #{opening_restore_guard("p")}
    SQL
    !!(marker && marker.fetch("huella").to_s.match?(/\A[0-9a-f]{64}\z/))
  end

  def attach_opening_lot_evidence(rows,ledger)
    return if rows.empty?
    schema=archived_supplier_schema
    lots=rows.map{|r|r.fetch("lote")}.uniq
    slots=Array.new(lots.size,"?").join(",")
    refs=db.rows("SELECT lote,referencia_original FROM "+schema+"pilot_hist_lotes_referencias WHERE location=? AND lote IN ("+slots+")",location,*lots)
      .to_h{|r|[r.fetch("lote"),r.fetch("referencia_original")]}
    rows.each{|r|r["referencia_original"]=refs[r.fetch("lote")]}
    return unless ledger
    # The ledger query is scoped to one exact lot. For a page, fetch only
    # its visible return lines, then check each against its lot and event.
    events=rows.select{|r|r.fetch("tipo")=="V" && refs.key?(r.fetch("lote"))}
    rows.each{|r|r["devolucion_origen"]=nil}
    return if events.empty?
    lines=events.map{|r|r.fetch("linea")}
    candidates=db.rows("SELECT lote,linea,albaran,partida,proveedor,articulo,unidades,abonadas,CAST(fecha AS text) AS fecha FROM "+schema+
      "pilot_hist_lotes_devoluciones WHERE location=? AND lote=? AND linea IN ("+Array.new(lines.size,"?").join(",")+")",location,lots.first,*lines)
      .to_h{|r|[[r.delete("lote"),r.delete("linea")],r]}
    events.each do |event|
      source=candidates[[event.fetch("lote"),event.fetch("linea")]]
      next unless source && source["albaran"] && source["proveedor"] && source["partida"] && source["fecha"] &&
        source.fetch("fecha")==event.fetch("fecha").to_s[0,10] && source.fetch("unidades").positive? &&
        event["devolucion"]==source["unidades"] && event.values_at("albaran","articulo","proveedor","unidades")==source.values_at("albaran","articulo","proveedor","unidades")
      event["devolucion_origen"]=source
    end
  end

  def unlinked_lot_order(query)
    key=query.fetch("ordenar","pendientes")
    expression={"titulo"=>"NULLIF(anaquel_buscar(titulo),'')","proveedor"=>"CAST(proveedor AS bigint)","albaran"=>"CAST(albaran AS bigint)"}
      .merge((LOT_BALANCES+%w[lote motivo]).to_h{|k|[k,k]})[key]
    dir=query.fetch("direccion",key=="pendientes" ? "desc" : "asc")
    raise Invalid,"Orden de lotes desconocido." unless expression && %w[asc desc].include?(dir)
    expression+" "+dir.upcase+" NULLS LAST,lote ASC"
  end

  def unlinked_lot_relation(snapshot,conditions,values,term,reason,evidence)
    schema=archived_supplier_schema
    # One header per branch/albarán. A deposit receipt can repeat a product:
    # EXISTS preserves the original lot and cannot multiply its units.
    item="SELECT 1 FROM "+schema+"pilot_hist_entregas_partidas d WHERE d.location=h.location AND d.albaran=h.albaran AND d.articulo=CAST(l.articulo AS text)"
    names,name_args=opening_supplier_names(snapshot)
    evidence_join="LEFT JOIN "+schema+"pilot_hist_lotes_referencias r ON r.lote=l.lote AND r.location=?" if evidence
    params=name_args+[location]+(evidence ? [location] : [])+[snapshot]+values
    selected=["motivo IS NOT NULL"]
    if reason!="todos"
      selected<<"motivo=?"
      params<<reason
    end
    unless term.strip.empty?
      fields=%w[lote articulo codigo titulo proveedor proveedor_nombre albaran referencia_original]
      selected<<"("+fields.map{|f|"anaquel_buscar(CAST("+f+" AS text)) LIKE ? ESCAPE '!'"}.join(" OR ")+")"
      params.concat([BookFilters.pattern(term)]*fields.size)
    end
    sql=<<~SQL
      WITH nombres AS (#{names}), lotes AS (
        SELECT l.lote,CAST(l.articulo AS text) AS articulo,l.codigo,l.titulo,CAST(l.proveedor AS text) AS proveedor,n.nombre AS proveedor_nombre,
          CAST(l.albaran AS text) AS albaran,#{evidence ? "r.referencia_original" : "CAST(NULL AS text)"} AS referencia_original,
          replace(CAST(l.vencimiento AS text),' ','T') AS vencimiento,
          l.recibidas,l.cargadas,l.devueltas,l.pendientes,CAST(NULL AS bigint) AS importe_liquidable,
          CASE WHEN l.albaran IS NULL THEN 'sin_albaran' WHEN h.albaran IS NULL THEN 'sin_cabecera'
            WHEN l.proveedor IS NULL OR h.proveedor IS NULL THEN 'sin_proveedor'
            WHEN h.proveedor<>CAST(l.proveedor AS text) THEN 'proveedor_distinto'
            WHEN EXISTS(#{item} AND d.tipo_stock='D') THEN NULL
            WHEN EXISTS(#{item}) THEN 'sin_partida_deposito' ELSE 'sin_partida_articulo' END AS motivo
        FROM public.pilot_hist_consignacion_lotes l
        LEFT JOIN #{schema}pilot_hist_entregas_proveedor h ON h.location=? AND h.albaran=l.albaran
        #{evidence_join}
        LEFT JOIN nombres n ON n.proveedor=CAST(l.proveedor AS text)
        WHERE #{(["l.snapshot=?"]+conditions).join(" AND ")}
      ), seleccion AS (SELECT * FROM lotes WHERE #{selected.join(" AND ")})
    SQL
    [sql,params]
  end

  # A header may include firm purchases and repeated lines for the same SKU.
  # Match the individual lot to a deposit line without multiplying that lot.
  def opening_restore_guard(delivery_marker)
    return "" unless db.postgres
    # The consignment publication preserves the final restore LSN. A schema
    # manifest can be reused across restores; both controls must agree.
    <<~SQL
      AND EXISTS (SELECT 1 FROM public.pilot_hist_consignacion_publicacion c
        WHERE c.singleton AND c.location=#{delivery_marker}.location AND c.snapshot=#{delivery_marker}.manifest
        AND c.controles->>'lsn_final'=split_part(#{delivery_marker}.restore_identity,'|',-1))
    SQL
  end

  def opening_receipt_header_joins
    schema=archived_supplier_schema
    <<~SQL
      JOIN #{schema}pilot_hist_entregas_proveedor h ON h.location=? AND h.albaran=l.albaran AND h.proveedor=CAST(l.proveedor AS text)
      JOIN #{schema}pilot_hist_entregas_publicacion p ON p.location=h.location AND p.manifest=l.snapshot
        #{opening_restore_guard("p")}
    SQL
  end

  def opening_receipt_joins
    opening_receipt_header_joins+" AND EXISTS (SELECT 1 FROM "+archived_supplier_schema+
      "pilot_hist_entregas_partidas d WHERE "+OPENING_DEPOSIT_LINE+") "
  end

  def opening_candidate_line_joins
    opening_receipt_header_joins+" JOIN "+archived_supplier_schema+"pilot_hist_entregas_partidas d ON "+OPENING_DEPOSIT_LINE+" "
  end

  def link_opening_receipts(lots,snapshot)
    return if lots.empty? || !archived_supplier_publication
    ids=lots.map{|lot|lot.fetch("lote")}
    rows=db.rows("SELECT l.lote,CAST(h.albaran AS text) AS albaran,h.referencia,h.proveedor_nombre "+
      "FROM public.pilot_hist_consignacion_lotes l "+opening_receipt_joins+
      " WHERE l.snapshot=? AND l.lote IN (#{ids.map{"?"}.join(",")})",location,snapshot,*ids)
    receipts=rows.to_h{|row|[row.fetch("lote"),row.slice("albaran","referencia","proveedor_nombre")]}
    lots.each{|lot|lot["entrega_origen"]=receipts[lot.fetch("lote")]}
  end

  def review_article_id(value)
    unless value.is_a?(String) && value.match?(/\A(?:0|[1-9][0-9]{0,18})\z/) && value.to_i<=9_223_372_036_854_775_807
      raise Invalid,"Indique el identificador exacto del artículo."
    end
    value
  end

  def review_evidence_text(value,limit,label,lines:false)
    control=lines ? /[\x00-\x09\x0b-\x1f\x7f]/ : /[[:cntrl:]]/
    unless value.is_a?(String) && value.valid_encoding? && !value.match?(control) && value.strip.size.between?(1,limit)
      raise Invalid,"Indique #{label} (máximo #{limit} caracteres)."
    end
    value.strip
  end

  def review_detail(row,before)
    args=[location,row.fetch("corte_id"),row.fetch("articulo")]
    sql="SELECT revision,estado_revision,referencia,nota,unidades_contadas,operador,fecha FROM consignment_opening_reviews WHERE location=? AND corte_id=? AND articulo=?"
    if before
      sql+=" AND revision<?"
      args<<before
    end
    history=db.rows(sql+" ORDER BY revision DESC LIMIT 51",*args)
    page=history.first(50)
    row.merge("historial"=>page,"siguiente"=>(history.size>50 ? page.last.fetch("revision") : nil))
  end

  def reconciliation_supplier(query)
    return unless query.key?("proveedor")
    code=query["proveedor"]
    return code if code=="sin_proveedor"
    raise Invalid,"Indique el código de proveedor." unless code.is_a?(String)
    imported_source_id(code,9_223_372_036_854_775_807).to_s
  end

  def opening_supplier_names(snapshot)
    empty="SELECT CAST(NULL AS text) AS proveedor,CAST(NULL AS text) AS nombre WHERE 1=0"
    return [empty,[]] unless archived_supplier_publication
    schema=archived_supplier_schema
    sql=<<~SQL
      SELECT h.proveedor,CASE WHEN COUNT(DISTINCT NULLIF(TRIM(h.proveedor_nombre),''))=1
        THEN MIN(NULLIF(TRIM(h.proveedor_nombre),'')) END AS nombre
      FROM #{schema}pilot_hist_entregas_proveedor h JOIN #{schema}pilot_hist_entregas_publicacion p ON p.location=h.location
      WHERE p.location=? AND p.manifest=? #{opening_restore_guard("p")} GROUP BY h.proveedor
    SQL
    [sql,[location,snapshot]]
  end

  def reconciliation_relation(term,exact:false,supplier:nil)
    predicate=supplier=="sin_proveedor" ? "l.proveedor IS NULL" : "l.proveedor=(SELECT proveedor FROM corte_actual)"
    share=if supplier
      ",COUNT(CASE WHEN "+predicate+" THEN 1 END) AS lotes_proveedor,"+
        "CAST(SUM(CASE WHEN "+predicate+" THEN l.pendientes ELSE 0 END) AS BIGINT) AS pendientes_proveedor"
    end
    search=unless term.empty?
      "WHERE anaquel_buscar(titulo) LIKE ? ESCAPE '!' OR anaquel_buscar(codigo) LIKE ? ESCAPE '!' OR CAST(origen AS text) LIKE ? ESCAPE '!'"
    end
    <<~SQL
      WITH corte_actual AS (SELECT CAST(? AS text) AS corte_id,CAST(? AS text) AS location#{",CAST(? AS BIGINT) AS proveedor" if supplier && supplier!="sin_proveedor"}),
      lotes_abiertos AS (
        SELECT l.articulo AS origen,MIN(l.codigo) AS codigo,MIN(l.titulo) AS titulo,
          COUNT(*) AS lotes,CAST(SUM(l.pendientes) AS BIGINT) AS pendientes#{share}
        FROM public.pilot_hist_consignacion_lotes l
        WHERE l.snapshot=(SELECT corte_id FROM corte_actual) AND l.pendientes>0 #{"AND l.articulo=?" if exact} GROUP BY l.articulo
      ), cotejo AS (
        SELECT a.*,b.disponible,b.disponible-a.pendientes AS diferencia,
          CASE WHEN b.disponible IS NULL THEN NULL WHEN b.disponible<=0 THEN a.pendientes
            WHEN b.disponible<a.pendientes THEN a.pendientes-b.disponible ELSE 0 END AS sin_cobertura,
          CASE WHEN b.book IS NULL THEN 'sin_ficha' WHEN b.disponible<0 THEN 'negativo'
            WHEN b.disponible=0 THEN 'cero' WHEN b.disponible<a.pendientes THEN 'parcial' ELSE 'suficiente' END AS estado
        FROM lotes_abiertos a LEFT JOIN public.pilot_catalog_basis b ON b.book=CAST(a.origen AS text)
        #{"WHERE a.lotes_proveedor>0" if supplier}
      ), revisiones AS (
        SELECT r.articulo,r.revision,r.estado_revision,
          ROW_NUMBER() OVER (PARTITION BY r.articulo ORDER BY r.revision DESC) AS puesto
        FROM consignment_opening_reviews r JOIN corte_actual p ON p.location=r.location AND p.corte_id=r.corte_id
        #{"WHERE r.articulo=?" if exact}
      ), buscados AS (
        SELECT c.*,p.corte_id,COALESCE(r.revision,0) AS revision,
          CASE WHEN c.estado='suficiente' THEN NULL ELSE COALESCE(r.estado_revision,'pendiente') END AS estado_revision
        FROM cotejo c CROSS JOIN corte_actual p LEFT JOIN revisiones r ON r.articulo=CAST(c.origen AS text) AND r.puesto=1
        #{search}
      )
    SQL
  end

  def reconciliation_order(query,supplier:nil)
    column=query.fetch("ordenar","pendientes")
    raise Invalid,"Columna de cotejo desconocida." unless (RECONCILIATION_FIELDS+%w[revision estado_revision]+(supplier ? SUPPLIER_COUNTS : [])).include?(column)
    dir=query.fetch("direccion",%w[pendientes pendientes_proveedor lotes_proveedor].include?(column) ? "desc" : "asc")
    raise Invalid,"Dirección de orden desconocida." unless %w[asc desc].include?(dir)
    expr=case column
    when "articulo" then "origen"
    when "titulo","codigo" then "NULLIF(anaquel_buscar("+column+"),'')"
    else column
    end
    expr+" "+dir.upcase+" NULLS LAST,origen ASC"
  end

  def write_reconciliation_csv(sql,args,csv,fields,supplier)
    db.rows("DECLARE anaquel_cotejo_csv NO SCROLL CURSOR FOR "+sql,*args) if db.postgres
    offset=0
    loop do
      rows=db.postgres ? db.rows("FETCH FORWARD 500 FROM anaquel_cotejo_csv") : db.rows(sql+" LIMIT 500 OFFSET ?",*args,offset)
      rows.each do |row|
        if supplier
          row["proveedor"]=supplier.fetch("proveedor")
          row["proveedor_nombre"]=supplier.fetch("nombre")
        end
        csv<<fields.map do |field|
          value=row[field]
          value.is_a?(String) && value.match?(/\A[[:space:]]*[=+@-]/) ? "'"+value : value
        end
      end
      break if rows.size<500
      offset+=rows.size
    end
  end

  def imported_order(mode,query,default_order,named:false)
    return default_order unless query.key?("ordenar") || query.key?("direccion")
    dir=query.fetch("direccion","asc")
    raise Invalid,"Dirección de orden desconocida" unless %w[asc desc].include?(dir)
    columns=case mode
    when "proveedores"
      LOT_BALANCES.to_h{|k|[k,"sum(l."+k+")"]}.merge("proveedor"=>"l.proveedor","lotes"=>"count(*)")
    when "lotes"
      LOT_BALANCES.to_h{|k|[k,"l."+k]}.merge("titulo"=>"nullif(anaquel_buscar(l.titulo),'')","lote"=>"l.lote","proveedor"=>"l.proveedor")
    else
      {"linea"=>"e.linea","tipo"=>"CASE e.operacion WHEN 'C' THEN 'Cargo' WHEN 'V' THEN 'Devolución' WHEN 'R' THEN 'Entrada' WHEN 'D' THEN 'Entrada' WHEN 'H' THEN 'Entrada' ELSE 'Operación' END",
       "fecha"=>"e.fecha","albaran"=>"e.albaran","unidades"=>"e.cantidad"}
    end
    columns["nombre"]="NULLIF(anaquel_buscar(MIN(n.nombre)),'')" if named
    expression=columns[query["ordenar"]]
    raise Invalid,"Columna de orden desconocida" unless expression
    tie={"proveedores"=>"l.proveedor NULLS LAST","lotes"=>"l.lote","movimientos"=>"e.linea"}.fetch(mode)
    expression+" "+dir.upcase+" NULLS LAST,"+tie
  end

  def imported_consignment_marker
    return unless db.postgres
    gate=db.one(<<~SQL)
      SELECT to_regclass('public.pilot_hist_consignacion_publicacion') IS NOT NULL AS presente
    SQL
    return unless gate.fetch("presente")
    # A registered snapshot must match the center opening and historical publication.
    # A missing data table in a registered publication raises a service error.
    marker=db.one(<<~SQL,location)
      SELECT p.snapshot,p.location AS ubicacion,p.controles->>'corte' AS corte,p.publicado,
             (o.singleton IS NOT NULL AND h.singleton IS NOT NULL) AS vinculada
      FROM public.pilot_hist_consignacion_publicacion p
      LEFT JOIN public.pilot_opening o ON o.singleton AND o.snapshot=p.snapshot AND o.center_code='10'
      LEFT JOIN public.pilot_hist_publicacion h ON h.singleton AND h.snapshot=p.snapshot AND h.location=p.location
      WHERE p.singleton AND p.location=?
    SQL
    if marker
      raise "La publicación de consignaciones difiere de su apertura" unless marker.delete("vinculada")
      if (cutoff=marker.fetch("corte"))
        begin
          raise ArgumentError unless cutoff.match?(/(?:Z|[+-]\d\d:\d\d)\z/)
          DateTime.rfc3339(cutoff)
          marker["corte"]=Time.iso8601(cutoff).iso8601
        rescue ArgumentError
          raise "Fecha de corte publicada inválida"
        end
      end
      marker["publicado"]=marker.fetch("publicado").iso8601(6)
    end
    marker
  end

  def imported_source_id(value,max)
    raise Invalid,"Identificador de origen inválido." unless value.to_s.match?(/\A\d{1,19}\z/)
    id=Integer(value,10)
    raise Invalid,"Identificador de origen fuera de rango." if id>max
    id
  end

  def imported_lot_filters(query,ledger,named:false)
    conditions=[];parameters=[]
    balance=query.fetch("saldo",ledger ? "todos" : "pendiente")
    case balance
    when "pendiente" then conditions<<"l.pendientes>0"
    when "cerrado" then conditions<<"l.pendientes=0"
    when "todos"
    else raise Invalid,"Filtro de saldo desconocido."
    end
    if query["proveedor"]=="sin_proveedor"
      conditions<<"l.proveedor IS NULL"
    elsif query.key?("proveedor")
      conditions<<"l.proveedor=?"
      parameters<<imported_source_id(query["proveedor"],9_223_372_036_854_775_807)
    end
    if query.key?("articulo")
      conditions<<"l.articulo=?"
      parameters<<imported_source_id(query["articulo"],9_223_372_036_854_775_807)
    end
    raise Invalid,"Indique el lote de origen." if ledger && !query.key?("lote")
    if query.key?("lote")
      conditions<<"l.lote=?"
      parameters<<imported_source_id(query["lote"],2_147_483_647)
    end
    term=query.fetch("q","").strip.downcase
    raise Invalid,"La búsqueda supera 120 caracteres." if term.size>120
    unless term.empty?
      fields=%w[l.proveedor l.lote l.articulo l.codigo l.titulo l.albaran]
      fields+= %w[e.operacion e.linea e.albaran] if ledger
      clauses=fields.map{|f|"lower(CAST("+f+" AS text)) LIKE ? ESCAPE '!'"}
      clauses<<"anaquel_buscar(n.nombre) LIKE ? ESCAPE '!'" if named
      conditions<<"("+clauses.join(" OR ")+")"
      pattern="%"+term.gsub(/[!%_]/){|c|"!"+c}+"%"
      parameters.concat([pattern]*fields.size)
      parameters<<BookFilters.pattern(term) if named
    end
    [conditions,parameters]
  end

  def imported_consignment_projection(mode)
    identity="CAST(l.proveedor AS text) AS proveedor"
    article="l.lote,CAST(l.articulo AS text) AS articulo,l.codigo,l.titulo"
    if mode=="movimientos"
      fields=[identity,article,"e.linea,replace(CAST(e.fecha AS text),' ','T') AS fecha,e.operacion AS tipo",
        "e.cantidad AS unidades,e.entrada,e.cargo,e.devolucion,CAST(e.albaran AS text) AS albaran"].join(",")
      sums=%w[entrada cargo devolucion].map{|k|"CAST(coalesce(sum(e."+k+"),0) AS bigint) AS "+k}
      return [fields,"e.linea",(["count(*) AS filas"]+sums).join(",")]
    end
    suppliers="count(DISTINCT l.proveedor)+coalesce(max(CASE WHEN l.proveedor IS NULL THEN 1 ELSE 0 END),0)"
    sums=LOT_BALANCES.map{|k|"CAST(coalesce(sum(l."+k+"),0) AS bigint) AS "+k}
    n=mode=="proveedores" ? suppliers : "count(*)"
    totals=([n+" AS filas",suppliers+" AS proveedores","count(*) AS lotes"]+sums).join(",")
    if mode=="proveedores"
      [([identity,"count(*) AS lotes"]+sums).join(","),"pendientes DESC,l.proveedor NULLS LAST",totals]
    else
      fields=[identity,article,"CAST(l.albaran AS text) AS albaran,replace(CAST(l.vencimiento AS text),' ','T') AS vencimiento"]+LOT_BALANCES.map{|k|"l."+k}
      [fields.join(","),"l.pendientes DESC,l.lote",totals]
    end
  end
end
