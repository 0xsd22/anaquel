module DocumentPanels
  PANEL_ROLES={"compras"=>%w[almacen gerencia contabilidad],"apartados"=>%w[caja almacen gerencia],
    "consignaciones"=>%w[almacen gerencia contabilidad],"precios"=>%w[gerencia],"catalogo"=>%w[gerencia]}.freeze
  PANEL_STATES={"compras"=>%w[borrador parcial por_recibir recibido],"apartados"=>%w[vencido vence_pronto activo entregado liberado caducado_cerrado],
    "consignaciones"=>%w[por_liquidar credito en_tienda cerrado],"precios"=>%w[sin_precio vigente programada lista],
    "catalogo"=>%w[sin_precio sin_isbn catalogado]}.freeze

  def document_panel(section,query,offset)
    allow(*PANEL_ROLES.fetch(section))
    states=PANEL_STATES.fetch(section)
    states=states-["borrador"] if section=="compras" && role=="contabilidad"
    filter=query.fetch("estado","todos")
    current_holds=section=="apartados" && filter=="vigentes"
    raise Invalid,"Estado de trabajo desconocido." unless filter=="todos" || states.include?(filter) || current_holds
    days=query.fetch("dias","todos")
    dated=%w[compras apartados consignaciones].include?(section)
    raise Invalid,"Período de trabajo inválido." unless (dated && %w[7 30 90].include?(days)) || days=="todos"
    raise Invalid,"Paginación inválida." if offset<0
    term=query.fetch("q","").strip.downcase
    raise Invalid,"Búsqueda demasiado larga." if term.size>120
    instant=now
    scope,args=panel_rows(section,instant)
    where=[];filters=[]
    if section=="consignaciones" && query.key?("articulo")
      where<<"articulo=?"
      filters<<description(query,"articulo")
    end
    if section=="apartados" && query.key?("articulo")
      where<<"EXISTS (SELECT 1 FROM hold_lines l WHERE l.hold_id=registros.id AND l.book=?)"
      filters<<description(query,"articulo")
    end
    if %w[catalogo precios].include?(section)
      condition,values=BookFilters.conditions(query)
      unless values.empty? && condition=="1=1"
        where<<"id IN (SELECT b.id FROM books b WHERE #{condition})"
        filters.concat(values)
      end
    end
    unless term.empty?
      pattern="%"+term.gsub(/[!%_]/){|c|"!"+c}+"%"
      where<<"(lower(titulo) LIKE ? ESCAPE '!' OR lower(referencia) LIKE ? ESCAPE '!' OR lower(id) LIKE ? ESCAPE '!')"
      filters.concat([pattern,pattern,pattern])
    end
    unless days=="todos"
      first=Time.iso8601(instant).getlocal.to_date-(days.to_i-1)
      where<<"alta>=? AND alta<=?"
      filters.concat([Time.local(first.year,first.month,first.day).utc.iso8601(6),instant])
    end
    base="WITH registros AS ("+scope+") "
    condition=lambda{|terms|terms.empty? ? "" : " WHERE "+terms.join(" AND ")}
    db.transaction(read_only:true) do
      groups=db.rows(base+"SELECT estado,count(*) AS registros,COALESCE(sum(unidades),0) AS unidades,COALESCE(sum(importe),0) AS importe FROM registros"+condition.call(where)+" GROUP BY estado",*args,*filters).to_h{|r|[r["estado"],r]}
      totals=states.map do |state|
        row=groups[state]||{}
        {"estado"=>state,"registros"=>row["registros"].to_i,"unidades"=>row["unidades"].to_i,"importe"=>row["importe"].to_i}
      end
      if current_holds
        where<<"estado IN ('activo','vence_pronto')"
      elsif filter!="todos"
        where<<"estado=?";filters<<filter
      end
      priority="CASE estado "+states.each_with_index.map{|s,i|"WHEN '"+s+"' THEN "+i.to_s}.join(" ")+" END"
      sort=section=="apartados" ? "fecha ASC,id" : %w[catalogo precios].include?(section) ? "titulo,id" : "fecha DESC,id"
      order=TableOrder.sql(query,%w[titulo estado referencia unidades importe fecha id].to_h{|k|[k,k=="titulo" ? "anaquel_buscar(titulo)" : k]},priority+","+sort)
      rows=db.rows(base+"SELECT id,clase,estado,titulo,referencia,unidades,importe,fecha FROM registros"+condition.call(where)+" ORDER BY "+order+" LIMIT 16 OFFSET ?",*args,*filters,offset)
      {"seccion"=>section,"estados"=>totals,"filas"=>rows.first(15),"siguiente"=>rows.size>15,"offset"=>offset}
    end
  end

  def panel_pricing_book(id)
    allow("gerencia")
    row=db.one("SELECT b.id,b.code,b.isbn,b.title,b.price FROM books b JOIN stock s ON s.book=b.id WHERE b.id=? AND s.location=?",id,location)
    raise Invalid,"El artículo no está registrado en el inventario." unless row
    apply_discounts([row],now)
    row
  end

  def panel_rows(section,at)
    case section
    when "compras"
      sql=<<~SQL
        SELECT o.id,'pedido' AS clase,
          CASE WHEN o.state='recibido' THEN 'recibido' WHEN coalesce(q.recibidas,0)>0 THEN 'parcial' ELSE 'por_recibir' END AS estado,
          o.supplier AS titulo,o.id AS referencia,coalesce(q.pendientes,0) AS unidades,0 AS importe,o.at AS alta,o.at AS fecha
        FROM purchase_orders o LEFT JOIN (
          SELECT purchase_order,sum(received) recibidas,sum(ordered-received) pendientes FROM purchase_lines GROUP BY purchase_order
        ) q ON q.purchase_order=o.id WHERE o.location=?
      SQL
      return [sql,[location]] if role=="contabilidad"
      lines=db.postgres ? "SELECT sum((v->>'quantity')::bigint) FROM jsonb_array_elements(d.lines::jsonb) v" :
        "SELECT sum(CAST(json_extract(v.value,'$.quantity') AS integer)) FROM json_each(d.lines) v"
      [sql+" UNION ALL SELECT d.id,'borrador','borrador',d.operator,d.id,coalesce(("+lines+"),0),0,d.at,d.at FROM purchase_drafts d WHERE d.location=? AND NOT EXISTS(SELECT 1 FROM purchase_orders o WHERE o.draft=d.id)",[location,location]]
    when "apartados"
      sql=<<~SQL
        SELECT h.id,'apartado' AS clase,CASE WHEN h.state='activo' AND h.expires_at<=? THEN 'vencido'
          WHEN h.state='activo' AND h.expires_at<=? THEN 'vence_pronto' WHEN h.state='vencido' THEN 'caducado_cerrado' ELSE h.state END AS estado,
          h.customer_ref AS titulo,h.id AS referencia,coalesce(q.unidades,0) AS unidades,0 AS importe,h.created_at AS alta,h.expires_at AS fecha
        FROM customer_holds h LEFT JOIN (SELECT hold_id,sum(quantity) unidades FROM hold_lines GROUP BY hold_id) q ON q.hold_id=h.id WHERE h.location=?
      SQL
      [sql,[at,(Time.iso8601(at)+48*3600).utc.iso8601(6),location]]
    when "consignaciones"
      sql=<<~SQL
        SELECT l.id,l.book AS articulo,'lote' AS clase,CASE WHEN net_sold>settled THEN 'por_liquidar' WHEN net_sold<settled THEN 'credito'
          WHEN on_hand>0 THEN 'en_tienda' ELSE 'cerrado' END AS estado,b.title AS titulo,l.supplier||' · '||l.reference AS referencia,
          CASE WHEN net_sold<>settled THEN abs(net_sold-settled) ELSE on_hand END AS unidades,(net_sold-settled)*unit_due AS importe,
          l.received_at AS alta,l.received_at AS fecha FROM consignment_lots l JOIN books b ON b.id=l.book WHERE l.location=?
      SQL
      [sql,[location]]
    when "precios"
      sql=<<~SQL
        SELECT b.id,'libro' AS clase,CASE WHEN b.price IS NULL THEN 'sin_precio'
          WHEN d.vigente IS NOT NULL AND d.vigente<b.price THEN 'vigente' WHEN d.programada IS NOT NULL THEN 'programada' ELSE 'lista' END AS estado,
          b.title AS titulo,b.code AS referencia,s.quantity AS unidades,
          CASE WHEN d.vigente<b.price THEN d.vigente ELSE b.price END AS importe,CAST(NULL AS text) AS alta,CAST(NULL AS text) AS fecha
        FROM stock s JOIN books b ON s.book=b.id LEFT JOIN (
          SELECT book,min(CASE WHEN starts<=? THEN price END) vigente,min(CASE WHEN starts>? THEN price END) programada
          FROM discounts WHERE location=? AND ends>? GROUP BY book
        ) d ON d.book=b.id WHERE s.location=?
      SQL
      [sql,[at,at,location,at,location]]
    when "catalogo"
      sql=<<~SQL
        SELECT b.id,'libro' AS clase,CASE WHEN b.price IS NULL THEN 'sin_precio' WHEN nullif(trim(b.isbn),'') IS NULL THEN 'sin_isbn'
          ELSE 'catalogado' END AS estado,b.title AS titulo,b.code AS referencia,s.quantity AS unidades,b.price AS importe,
          CAST(NULL AS text) AS alta,CAST(NULL AS text) AS fecha FROM stock s JOIN books b ON b.id=s.book WHERE s.location=?
      SQL
      [sql,[location]]
    end
  end
end
