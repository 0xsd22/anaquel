module InventoryAgeReport
  DATED_RECEIPTS=%w[recepcion consignacion_recepcion].freeze
  DATED_RECEIPTS_SQL=DATED_RECEIPTS.map{|kind| "'"+kind+"'"}.join(",").freeze
  BUCKETS=%w[hasta_30 dias_31_a_90 mas_de_90 edad_desconocida].freeze
  CSV_FIELDS=(%w[articulo unidades]+BUCKETS+%w[deficit_pendiente titulo]).freeze
  AGE_FILTERS=BUCKETS.to_h{|field| [field,field+">0"]}.merge("todos"=>"1=1","con_existencias"=>"unidades>0","deficit"=>"unidades<0").freeze

  # FIFO leaves the newest inflows on the shelf. Validate the entire signed
  # ledger, including any opening deficit, before reporting those units.
  def age_balances
    allow("gerencia","almacen","contabilidad")
    today=Date.today
    days=[today-30,today-90]
    cutoffs=days.map{|date|Time.local(date.year,date.month,date.day).utc.iso8601(6)}
    sql=<<~SQL
      WITH entries AS (
        SELECT m.book,m.id,m.source_kind,m.at,COALESCE(p.quantity,m.delta) AS delta,
          COALESCE(p.position,0) AS position,p.received_day
        FROM movements m LEFT JOIN opening_age_parts p ON p.movement=m.id AND m.source_kind='apertura'
        WHERE m.location=?
      ), ledger AS (
        SELECT m.book,m.source_kind,m.at,m.received_day,m.delta,
          SUM(m.delta) OVER (PARTITION BY m.book ORDER BY m.at,m.id,m.position ROWS UNBOUNDED PRECEDING) AS balance,
          SUM(CASE WHEN m.delta>0 THEN m.delta ELSE 0 END) OVER
            (PARTITION BY m.book ORDER BY m.at DESC,m.id DESC,m.position DESC ROWS UNBOUNDED PRECEDING) AS newest_in
        FROM entries m
      ), portions AS (
        SELECT s.book,s.quantity,l.delta,
          CASE WHEN l.delta<0 AND l.balance<0 AND l.source_kind<>'apertura' THEN 1 ELSE 0 END AS invalid_delta,
          CASE WHEN l.delta IS NULL OR l.delta<=0 OR s.quantity<=0 THEN 0
               WHEN l.newest_in<=s.quantity THEN l.delta
               WHEN l.newest_in-l.delta>=s.quantity THEN 0
               ELSE s.quantity-(l.newest_in-l.delta) END AS remaining,
          CASE WHEN l.received_day IS NOT NULL THEN
                 CASE WHEN l.received_day>=? THEN 'hasta_30' WHEN l.received_day>=? THEN 'dias_31_a_90' ELSE 'mas_de_90' END
               WHEN l.source_kind NOT IN (#{DATED_RECEIPTS_SQL}) THEN 'edad_desconocida'
               WHEN l.at>=? THEN 'hasta_30' WHEN l.at>=? THEN 'dias_31_a_90' ELSE 'mas_de_90' END AS bucket
        FROM stock s LEFT JOIN ledger l ON l.book=s.book WHERE s.location=?
      ), aged AS (
        SELECT book AS articulo,quantity AS unidades,
          #{BUCKETS.map{|key|"CAST(SUM(CASE WHEN bucket='#{key}' THEN remaining ELSE 0 END) AS bigint) AS "+key}.join(",\n")},
          CASE WHEN quantity<0 THEN -quantity ELSE 0 END AS deficit_pendiente,
          CASE WHEN COALESCE(SUM(delta),0)<>quantity OR MAX(invalid_delta)>0 THEN 1 ELSE 0 END AS invalid_ledger
        FROM portions GROUP BY book,quantity
      )
    SQL
    [sql,[location,*days.map(&:iso8601),*cutoffs,location]]
  end

  def age_query(params,limit:nil,offset:0)
    filter=AGE_FILTERS.fetch(params.fetch("tramo","todos")){raise Invalid,"Tramo de antigüedad desconocido"}
    order=report_order("antiguedad",params,"articulo")
    sql,args=age_balances
    # Match the original CSV column order, including the title at the end.
    sql+=" SELECT aged.*,b.title AS titulo FROM aged JOIN books b ON b.id=articulo WHERE "+filter+" ORDER BY "+order
    if limit
      sql+=" LIMIT ? OFFSET ?"
      args.concat([integer(limit,1,1000),integer(offset,0,2_147_483_647)])
    end
    [sql,args]
  end

  def checked_age_rows(rows)
    rows.each{|row|raise Invalid,"El diario difiere del saldo actual" unless row.delete("invalid_ledger").zero?}
  end

  def age_summary
    sql,args=age_balances
    totals=(BUCKETS+["deficit_pendiente"]).map{|field|"COALESCE(CAST(SUM("+field+") AS bigint),0) AS "+field}
    counts=AGE_FILTERS.map{|name,condition|"COUNT(CASE WHEN "+condition+" THEN 1 END) AS productos_"+name}
    row=db.one(sql+" SELECT "+(totals+counts+["COALESCE(MAX(invalid_ledger),0) AS invalid_ledger"]).join(",")+" FROM aged",*args)
    checked_age_rows([row])
    titles=AGE_FILTERS.keys.to_h{|name|[name,row.delete("productos_"+name)]}
    row.merge("productos_por_tramo"=>titles,"productos_con_existencias"=>titles.fetch("con_existencias"),
      "unidades_con_existencias"=>BUCKETS.sum{|field|row.fetch(field)},"unidades_en_deficit"=>row.delete("deficit_pendiente"))
  end

  def age_ledger(book)
    db.rows(<<~SQL,book,location)
      SELECT COALESCE(p.quantity,m.delta) AS delta,m.source_kind,m.at,m.id AS movimiento,
        p.received_day,p.supplier_receipt AS entrega_historica,p.source_movement AS movimiento_historico,
        #{InventorySources::DOCUMENTED_MOVEMENT} AS movimiento_documentado
      FROM movements m LEFT JOIN opening_age_parts p ON p.movement=m.id AND m.source_kind='apertura'
      WHERE m.book=? AND m.location=? ORDER BY m.at,m.id,p.position
    SQL
  end

  def remaining_age_lots(ledger,quantity)
    lots=[]
    deficit=0
    ledger.each do |entry|
      delta=entry["delta"]
      next if delta.nil?
      if delta>0
        covered=[delta,deficit].min
        deficit-=covered
        lots<<[delta-covered,entry] if delta>covered
      else
        remaining=-delta
        while remaining>0 && !lots.empty?
          consumed=[remaining,lots.first[0]].min
          lots.first[0]-=consumed
          remaining-=consumed
          lots.shift if lots.first[0].zero?
        end
        if remaining>0
          raise Invalid,"Saldo histórico insuficiente para calcular antigüedad" unless entry["source_kind"]=="apertura"
          deficit+=remaining
        end
      end
    end
    raise Invalid,"El diario difiere del saldo actual" unless lots.sum(&:first)-deficit==quantity
    lots
  end

  def age_received_day(entry)
    if entry["received_day"]
      Date.iso8601(entry["received_day"])
    elsif DATED_RECEIPTS.include?(entry["source_kind"])
      Time.iso8601(entry["at"]).getlocal.to_date
    end
  end

  def age_buckets(lots,today)
    result=BUCKETS.to_h{|key|[key,0]}
    lots.each do |units,entry|
      day=age_received_day(entry)
      bucket=if day.nil?
        "edad_desconocida"
      elsif (today-day)<=30
        "hasta_30"
      elsif (today-day)<=90
        "dias_31_a_90"
      else
        "mas_de_90"
      end
      result[bucket]+=units
    end
    result
  end

  def inventory_age(book,quantity,ledger=nil,today=Date.today)
    lots=remaining_age_lots(ledger || age_ledger(book),quantity)
    {"articulo"=>book,"unidades"=>quantity}.merge(age_buckets(lots,today),"deficit_pendiente"=>[-quantity,0].max)
  end

  def article_age(book,offset,params={})
    allow("almacen","contabilidad","gerencia")
    integer(offset,0,2_147_483_647)
    db.transaction(read_only:true) do
      stock=db.one("SELECT quantity FROM stock WHERE location=? AND book=?",location,book)
      raise Invalid,"El artículo no tiene existencias registradas." unless stock
      quantity=stock.fetch("quantity")
      lots=remaining_age_lots(age_ledger(book),quantity)
      rows=lots.map do |units,entry|
        day=age_received_day(entry)
        origin=if entry["entrega_historica"]
          "entrega_historica"
        elsif day
          entry.fetch("source_kind")
        else
          "sin_fecha"
        end
        entry.slice("movimiento","entrega_historica","movimiento_historico","movimiento_documentado").merge("unidades"=>units,"fecha_recepcion"=>day&.iso8601,"origen"=>origin)
      end
      if params.key?("ordenar") || params.key?("direccion")
        key=params["ordenar"]
        dir=params["direccion"]
        raise Invalid,"Columna o dirección de orden desconocida." unless %w[fecha_recepcion unidades origen].include?(key) && %w[asc desc].include?(dir)
        origins=%w[entrega_historica recepcion consignacion_recepcion sin_fecha]
        rows=rows.each_with_index.sort_by do |row,index|
          value=key=="origen" ? origins.index(row.fetch("origen")) : row[key]
          value=Date.iso8601(value).jd if value && key=="fecha_recepcion"
          [value.nil? ? 1 : 0,(dir=="desc" ? -1 : 1)*value.to_i,index]
        end.map(&:first)
      end
      {"articulo"=>book,"ubicacion"=>location,"unidades"=>quantity,"tramos"=>age_buckets(lots,Date.today),
       "deficit_pendiente"=>[-quantity,0].max,"filas"=>rows.slice(offset,50) || [],"siguiente"=>(offset+50 if offset+50<lots.size)}
    end
  end
end
