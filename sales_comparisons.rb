require "date"

module SalesComparisons
  def sales_comparison(query)
    allow("gerencia","contabilidad")
    q=query.transform_keys(&:to_s)
    product_filter=(BookFilters::FIELDS+%w[codigo articulo]).any?{|k|!q[k].to_s.strip.empty?}
    source=q.fetch("fuente","actual");view=q.fetch("vista",product_filter ? "articulos" : "caja");compare=q.fetch("comparar","anual")
    raise Invalid,"Seleccione una fuente de ventas válida." unless %w[actual historico].include?(source)
    raise Invalid,"Seleccione caja o artículos." unless %w[caja articulos].include?(view)
    raise Invalid,"Seleccione año anterior, período anterior o sin comparación." unless %w[anual anterior ninguno].include?(compare)
    if view=="caja" && product_filter
      raise Invalid,"Seleccione la vista por artículos para aplicar filtros de producto."
    end
    start,finish=%w[desde hasta].map{|k|comparison_date(q[k])}
    raise Invalid,"Consulte un intervalo de hasta diez años." unless finish>=start && (finish-start).to_i<3660
    span=(finish-start).to_i+1
    prior_start,prior_end=compare=="anterior" ? [start-span,start-1] : [start<<12,finish<<12]
    # Compare complete calendar months, including the extra day of February in leap years.
    prior_end=Date.new(prior_end.year,prior_end.month,-1) if compare=="anual" && finish.next_day.day==1 && prior_end.next_day.day!=1
    dimension=q["dimension"]
    raise Invalid,"Agrupación desconocida." if dimension && !ArticleSales::ARTICLE_DIMENSIONS.include?(dimension)
    metric=q.fetch("metrica","importe")
    raise Invalid,"Métrica desconocida." unless %w[importe unidades].include?(metric)
    offset,limit=%w[offset limit].zip([0,10]).map do |k,default|
      raw=q.fetch(k,default).to_s
      raise Invalid,"Paginación inválida." unless raw.match?(/\A[0-9]{1,8}\z/)
      raw.to_i
    end
    raise Invalid,"Tamaño de lista inválido." unless limit.between?(1,50)

    db.transaction(read_only:true) do
      history=history_publication
      raise Forbidden if source=="historico" && !history
      history_bounds=history && %w[inicio fin].map{|k|comparison_date(history.fetch(k).to_s)}
      opening=db.one("SELECT MIN(opened) AS inicio FROM shifts WHERE location=?",location).fetch("inicio")
      clock=Time.iso8601(now).getlocal
      first=opening && Time.iso8601(opening).getlocal
      native_bounds=[first.to_date,clock.to_date] if first && first<=clock
      base_source=source
      if source=="actual" && history_bounds && native_bounds && prior_end<native_bounds.first &&
          prior_end>=history_bounds.first && prior_start<=history_bounds.last
        base_source="historico"
      end
      windows=[[source,start,finish]]
      windows<<[base_source,prior_start,prior_end] unless compare=="ninguno"
      needs_articles=(view=="articulos" || dimension) && windows.any?{|choice,_,_|choice=="historico"}
      archived_articles=historical_articles_available?(history) if needs_articles
      periods=windows.map do |choice,a,b|
        bounds=choice=="historico" ? history_bounds : native_bounds
        partials=if choice=="historico"
          [bounds.last]
        elsif bounds
          [clock.to_date,(first.to_date unless first.hour.zero? && first.min.zero? && first.sec.zero? && first.subsec.zero?)].compact
        else
          []
        end
        no_lines=choice=="historico" && view=="articulos" && !archived_articles
        period=comparison_period(choice,a,b,no_lines ? nil : bounds,partials)
        period["motivo_cobertura"]="partidas_sin_publicar" if no_lines
        period["grupos_disponibles"]=!!(dimension && period["desde_cubierto"] && (choice=="actual" || archived_articles))
        period["ticket_criterio"]=view=="caja" ? (choice=="actual" ? "Ventas positivas de caja en Anaquel" : "Tickets de contado positivos (CN) del archivo") : nil
        period
      end
      facts=periods.map do |period|
        occupied=period["desde_cubierto"]
        next unless occupied && (view=="articulos" || period["grupos_disponibles"])
        with_article_scope(q.merge("fuente"=>period["fuente"],"desde"=>occupied,"hasta"=>period["hasta_cubierto"]),0,within_snapshot:true){|_,_,_,sql,args|[sql,args]}
      end
      periods.each_with_index do |period,i|
        if period["desde_cubierto"]
          if view=="articulos"
            sql,args=facts.fetch(i)
            period["totales"]=article_totals(sql,args).merge("positivos"=>nil,"negativos"=>nil)
            days=db.rows(sql+"SELECT dia,"+ArticleSales::ARTICLE_MEASURES+" FROM matching GROUP BY dia",*args).map{|r|article_numeric(r)}
          else
            days=comparison_cash_days(period)
            period["totales"]={"documentos"=>days.sum{|r|r["documentos"]},"articulos"=>nil,"unidades"=>nil}
            %w[importe positivos negativos].each{|k|period["totales"][k]=article_amount(days.sum{|r|comparison_scaled(r.fetch(k))})}
            period["pagos"]=comparison_tenders(period) if period["fuente"]=="actual" || history["fuentes"] || history["resumen_comercial"]
          end
          tickets=if view=="caja" && (period["fuente"]=="actual" || history["fuentes"] || history["resumen_comercial"])
            comparison_positive_tickets(period)
          end
          period["totales"].merge!(tickets || {"tickets_positivos"=>nil,"importe_tickets_positivos"=>nil,"ticket_medio"=>nil})
          period["days"]=days.to_h{|r|[r.fetch("dia").to_s,r.slice("importe","unidades","documentos").merge("unidades"=>r["unidades"])]}
        end
      end
      groups=dimension ? comparison_groups(q,dimension,metric,facts,offset,limit) : {"grupos"=>[],"grupos_total"=>0,"siguiente"=>nil,"aditivo"=>nil}
      used={}
      aligned=(start..finish).map do |day|
        base=compare=="anterior" ? day-span : day<<12
        base=nil if compare=="ninguno" || used[base]
        used[base]=true if base
        {"dia"=>day.iso8601,"dia_base"=>base&.iso8601,"actual"=>comparison_day(periods[0],day,view),"base"=>comparison_day(periods[1],base,view)}
      end
      extra=(compare=="ninguno" ? [] : (prior_start..prior_end)).reject{|day|used[day]}.map{|d|{"dia_base"=>d.iso8601,"base"=>comparison_day(periods[1],d,view)}}
      periods.each{|p|p.delete("days")}
      {"comparar"=>compare,"vista"=>view,"actual"=>periods[0],"base"=>periods[1],"diario"=>aligned,"dias_base_sin_par"=>extra,
       "importe_comparable"=>compare!="ninguno" && source==base_source && periods.all?{|p|p["cobertura"]=="completa"},"dimension"=>dimension,"metrica"=>metric,"offset"=>offset}.merge(groups)
    end
  end

  private

  def comparison_date(raw)
    raise Invalid,"Use fechas de calendario entre 1900 y 2100." unless raw.is_a?(String) && raw.match?(/\A(?:19[0-9]{2}|20[0-9]{2}|2100)-[0-9]{2}-[0-9]{2}\z/)
    Date.iso8601(raw,Date::GREGORIAN)
  rescue ArgumentError
    raise Invalid,"Fecha inválida."
  end

  def comparison_scaled(value)
    scaled=Rational(value.to_s)*10_000
    raise Invalid,"Precisión decimal inesperada." unless scaled.denominator==1
    scaled.to_i
  end

  def comparison_period(source,from,to,bounds,partials)
    period={"desde"=>from.iso8601,"hasta"=>to.iso8601,"fuente"=>source,"unidad_monetaria"=>source=="actual" ? "MXN" : "origen",
      "cobertura"=>"sin_datos","desde_cubierto"=>nil,"hasta_cubierto"=>nil,"dias_parciales"=>[],"totales"=>nil,"pagos"=>nil}
    return period unless bounds
    first=[from,bounds.first].max;last=[to,bounds.last].min
    return period if last<first
    some=partials.uniq.select{|d|(first..last).cover?(d)}.sort.map(&:iso8601)
    period.merge("desde_cubierto"=>first.iso8601,"hasta_cubierto"=>last.iso8601,"dias_parciales"=>some,
      "cobertura"=>first==from && last==to && some.empty? ? "completa" : "parcial")
  end

  def comparison_day(period,day,view)
    return unless period && day && period["desde_cubierto"] && day.iso8601.between?(period["desde_cubierto"],period["hasta_cubierto"])
    period.fetch("days").fetch(day.iso8601){{"importe"=>"0.0000","documentos"=>0,"unidades"=>view=="articulos" ? 0 : nil}}
  end

  def comparison_native_times(period)
    from,to=%w[desde_cubierto hasta_cubierto].map{|k|Date.iso8601(period.fetch(k))}
    [from,to+1].map{|d|Time.local(d.year,d.month,d.day).utc.iso8601(6)}
  end

  def comparison_cash_days(period)
    fields=%w[importe positivos negativos]
    if period["fuente"]=="historico"
      days=db.rows(<<~SQL,*period.values_at("desde_cubierto","hasta_cubierto"))
        SELECT dia,CAST(SUM(CAST(documentos AS bigint)) AS text) AS documentos,
          CAST(SUM(CAST(neto AS numeric)) AS text) AS importe,CAST(SUM(CAST(positivos AS numeric)) AS text) AS positivos,
          CAST(SUM(CAST(negativos AS numeric)) AS text) AS negativos FROM public.pilot_hist_ventas WHERE dia BETWEEN ? AND ? GROUP BY dia
      SQL
      days.each{|r|fields.each{|k|r[k]=article_amount(comparison_scaled(r.fetch(k)))}}
    else
      first,last=comparison_native_times(period)
      expression=db.postgres ? "to_char(at::timestamptz AT TIME ZONE ?, 'YYYY-MM-DD')" : "date(at,'localtime')"
      tz=db.postgres ? [ENV.fetch("ANAQUEL_ZONA","America/Mexico_City")] : []
      days=db.rows(<<~SQL,location,first,last,location,first,last,*tz)
        WITH docs AS (
          SELECT s.at,s.total AS monto FROM sales s JOIN shifts t ON t.id=s.shift WHERE t.location=? AND s.at>=? AND s.at<?
          UNION ALL SELECT r.at,-r.amount FROM refunds r JOIN shifts t ON t.id=r.shift WHERE t.location=? AND r.at>=? AND r.at<?
        ) SELECT #{expression} AS dia,COUNT(*) AS documentos,CAST(SUM(monto) AS text) AS importe,
          CAST(SUM(CASE WHEN monto>0 THEN monto ELSE 0 END) AS text) AS positivos,
          CAST(SUM(CASE WHEN monto<0 THEN monto ELSE 0 END) AS text) AS negativos FROM docs GROUP BY 1
      SQL
      days.each{|r|fields.each{|k|r[k]=article_amount(Integer(r.fetch(k))*100)}}
    end
    days.each{|r|r["documentos"]=Integer(r.fetch("documentos"))}
  end

  def comparison_positive_tickets(period)
    if period["fuente"]=="historico"
      sql=if history_publication["resumen_comercial"]
        <<~SQL
          SELECT COALESCE(SUM(n),0) AS n,CAST(COALESCE(SUM(importe),0) AS text) AS monto
          FROM public.pilot_hist_tickets_resumen WHERE dia BETWEEN ? AND ?
        SQL
      else
        <<~SQL
        SELECT COUNT(*) AS n,CAST(COALESCE(SUM(CAST(importe AS numeric)),0) AS text) AS monto
        FROM public.pilot_hist_documentos WHERE comercial='1' AND split_part(tipo,' · ',1)='CN'
          AND dia BETWEEN ? AND ? AND CAST(importe AS numeric)>0
        SQL
      end
      summary=db.one(sql,*period.values_at("desde_cubierto","hasta_cubierto"))
      amount=comparison_scaled(summary.fetch("monto"))
    else
      summary=db.one(<<~SQL,location,*comparison_native_times(period))
        SELECT COUNT(*) AS n,CAST(COALESCE(SUM(s.total),0) AS text) AS monto FROM sales s
        JOIN shifts t ON t.id=s.shift WHERE t.location=? AND s.total>0 AND s.at>=? AND s.at<?
      SQL
      amount=Integer(summary.fetch("monto"))*100
    end
    count=Integer(summary.fetch("n"))
    {"tickets_positivos"=>count,"importe_tickets_positivos"=>article_amount(amount),
     "ticket_medio"=>(article_amount((2*amount+count)/(2*count)) if count>0)}
  end

  def comparison_tenders(period)
    if period["fuente"]=="historico"
      sql=if history_publication["resumen_comercial"]
        <<~SQL
          SELECT forma,CAST(SUM(importe) AS text) AS importe FROM public.pilot_hist_medios_resumen
          WHERE dia BETWEEN ? AND ? GROUP BY forma ORDER BY forma
        SQL
      else
        <<~SQL
        SELECT c.forma,CAST(SUM(CAST(c.importe AS numeric)) AS text) AS importe FROM public.pilot_hist_documentos d
        JOIN public.pilot_hist_cobros c ON c.albaran=d.albaran WHERE d.comercial='1' AND d.dia BETWEEN ? AND ? GROUP BY c.forma ORDER BY c.forma
        SQL
      end
      rows=db.rows(sql,*period.values_at("desde_cubierto","hasta_cubierto"))
      rows.each{|r|r["importe"]=article_amount(comparison_scaled(r.fetch("importe")));r["vinculo"]="Documento comercial"}
    else
      first,last=comparison_native_times(period)
      rows=db.rows(<<~SQL,location,location,first,last)
        WITH postings AS (#{Reports::SALES_BY_PAYMENT}) SELECT
          CASE WHEN medio='efectivo' THEN 'Efectivo' WHEN tarjeta_tipo='debito' THEN 'Tarjeta de débito'
               WHEN tarjeta_tipo='credito' THEN 'Tarjeta de crédito' ELSE 'Tarjeta' END AS forma,
          CAST(SUM(centavos) AS text) AS cents FROM postings GROUP BY 1 ORDER BY 1
      SQL
      rows.each{|r|r["importe"]=article_amount(Integer(r.delete("cents"))*100);r["vinculo"]="Documento comercial"}
    end
  end

  def comparison_groups(query,dimension,metric,facts,offset,limit)
    pieces=[];args=[]
    facts.each_with_index do |fact,i|
      next unless fact
      scope,binds=fact
      selected=query[dimension].to_s.strip
      restriction=BookFilters::TABLES.key?(dimension) && !selected.empty?
      pieces<<("SELECT "+i.to_s+" AS periodo,g.* FROM ("+scope+<<~SQL+") g")
        ,items AS (SELECT articulo,max(titulo) AS titulo FROM matching GROUP BY articulo),
        members AS (#{article_rank_members(dimension)})
        SELECT g.area,g.valor,MIN(g.etiqueta) AS etiqueta,#{ArticleSales::ARTICLE_MEASURES} FROM matching m
        JOIN members g ON g.articulo=m.articulo #{restriction ? 'WHERE g.valor=?' : ''}
        GROUP BY g.area,g.valor
      SQL
      args.concat(binds)
      args<< (selected==BookFilters::MISSING ? "" : BookFilters.normalize(selected)) if restriction
    end
    output={"grupos"=>[],"grupos_total"=>0,"siguiente"=>nil,"aditivo"=>!BookFilters::TABLES.key?(dimension)}
    return output if pieces.empty?
    aggregates=%w[importe unidades documentos].flat_map do |key|
      [0,1].map{|i|"MAX(CASE WHEN periodo=#{i} THEN #{key} END) AS #{key}#{i}"}
    end
    sql="WITH conjunto AS ("+pieces.join(" UNION ALL ")+"), grupos AS (SELECT area,valor,MIN(etiqueta) AS etiqueta,"+
      aggregates.join(",")+" FROM conjunto GROUP BY area,valor) "
    rows=db.rows(sql+"SELECT *,COUNT(*) OVER() AS n FROM grupos ORDER BY CAST(COALESCE("+metric+"0,'0') AS numeric) DESC,"+
      "CAST(COALESCE("+metric+"1,'0') AS numeric) DESC,area,valor LIMIT ? OFFSET ?",*args,limit,offset)
    count=rows.first&.fetch("n") || (offset>0 ? db.one(sql+"SELECT COUNT(*) AS n FROM grupos",*args).fetch("n") : 0)
    output["grupos_total"]=count.to_i
    output["siguiente"]=offset+rows.size if offset+rows.size<count.to_i
    output["grupos"]=rows.map do |row|
      raw=row.fetch("valor")
      label=dimension=="area" ? ArticleSales::ARTICLE_AREAS.fetch(raw) : row["etiqueta"] || ArticleSales::ARTICLE_MISSING_LABEL.fetch(dimension)
      value=raw.empty? ? BookFilters::MISSING : raw
      code=dimension=="titulo" ? "articulo" : dimension
      filter={code=>(%w[titulo area].include?(dimension) || raw.empty? ? value : label)}
      group={"valor"=>value,"etiqueta"=>label,"filtro"=>filter}
      if dimension=="subcategoria"
        group["area"]=row.fetch("area")
        group["area_etiqueta"]=ArticleSales::ARTICLE_AREAS.fetch(group["area"])
        filter["area"]=group["area"]
      end
      %w[actual base].each_with_index do |side,i|
        group[side]=if facts[i]
          {"importe"=>article_amount(row["importe"+i.to_s] || 0),"unidades"=>row["unidades"+i.to_s].to_i,"documentos"=>row["documentos"+i.to_s].to_i}
        end
      end
      group
    end
    output
  end
end
