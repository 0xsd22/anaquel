require "date"
require_relative "book_filters"

module ArticleSales
  # Units of ten-thousandths preserve both native centavos and source numeric(…,4).
  def article_amount(value)
    n=value.to_i
    (n<0 ? "-" : "")+format("%d.%04d",n.abs/10000,n.abs%10000)
  end

  def historical_articles_available?(publication)
    return false unless publication && (publication["fuentes"] || publication["resumen_comercial"])
    return false unless db.one("SELECT to_regclass('public.pilot_hist_partidas_publicacion') IS NOT NULL AS presente")["presente"]
    !!db.one(<<~SQL,location)
      SELECT 1 AS ok FROM public.pilot_hist_partidas_publicacion a
      JOIN public.pilot_hist_publicacion h USING(snapshot,location) JOIN public.pilot_opening o USING(snapshot)
      WHERE a.singleton AND h.singleton AND o.singleton AND o.center_code='10' AND a.location=?
    SQL
  end

  def with_article_scope(query,offset,within_snapshot:false)
    allow("gerencia","contabilidad")
    query=query.transform_keys(&:to_s)
    source=query.fetch("fuente")
    raise Invalid,"Fuente de ventas desconocida" unless %w[historico actual].include?(source)
    raise Invalid,"Paginación inválida" unless offset.is_a?(Integer) && offset.between?(0,10_000_000)
    from,to=%w[desde hasta].map do |key|
      raw=query.fetch(key)
      raise Invalid,"Use fechas de calendario válidas" unless raw.is_a?(String) && raw.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      begin
        Date.iso8601(raw)
      rescue ArgumentError
        raise Invalid,"Use fechas de calendario válidas"
      end
    end
    raise Invalid,"Revise las fechas del período" unless from.year>=1900 && to.year<=2100 && from<=to
    read=lambda do
      if source=="historico"
        publication=history_publication
        raise Forbidden unless publication
        raise Invalid,"Las partidas de artículos aún no están publicadas" unless historical_articles_available?(publication)
        facts="SELECT dia,documento,articulo,titulo,unidades,importe_10000,linea FROM public.pilot_hist_partidas_articulos WHERE dia BETWEEN ? AND ?"
        binds=[from.iso8601,to.iso8601]
      else
        first,last=[from,to+1].map{|day|Time.local(day.year,day.month,day.day).utc.iso8601(6)}
        # Native timestamps are UTC and the operational day uses the store's configured zone.
        date_expr=lambda do |col|
          db.postgres ? "to_char(#{col}::timestamptz AT TIME ZONE ?, 'YYYY-MM-DD')" : "date(#{col},'localtime')"
        end
        facts=<<~SQL
          SELECT #{date_expr.call("s.at")} AS dia,'venta/'||s.id AS documento,l.book AS articulo,l.title AS titulo,
            l.quantity AS unidades,l.quantity*l.price*100 AS importe_10000,CAST(NULL AS bigint) AS linea,s.at AS instante
          FROM sales s JOIN shifts t ON t.id=s.shift JOIN sale_lines l ON s.id=l.sale
          WHERE t.location=? AND s.at>=? AND s.at<?
          UNION ALL SELECT #{date_expr.call("r.at")},'devolucion/'||r.id,r.book,l.title,-r.quantity,-r.amount*100,CAST(NULL AS bigint),r.at
          FROM refunds r JOIN shifts t ON t.id=r.shift JOIN sale_lines l ON l.sale=r.sale AND l.book=r.book
          WHERE t.location=? AND r.at>=? AND r.at<?
        SQL
        part=(db.postgres ? [ENV.fetch("ANAQUEL_ZONA","America/Mexico_City")] : [])+[location,first,last]
        binds=part+part
      end
      predicate,args=BookFilters.conditions(query,table:"b")
      code=query.fetch("codigo","").strip
      if !code.empty?
        raise Invalid,"Código demasiado largo" if code.size>120
        equivalents=([code,code.delete(" -").upcase]+BookISBN.equivalents(code)).uniq
        slots=(["?"]*equivalents.length).join(",")
        predicate="("+predicate+") AND (f.articulo=? OR b.code=? OR b.isbn=? OR upper(replace(replace(b.isbn,'-',''),' ','')) IN ("+slots+") OR EXISTS(SELECT 1 FROM book_aliases a WHERE a.book=f.articulo AND a.value IN ("+slots+")))"
        args=args+[code,code,code]+equivalents+equivalents
      end
      if !query["articulo"].to_s.empty?
        article=query["articulo"].strip
        raise Invalid,"Artículo inválido" if article.empty? || article.size>240
        predicate+=" AND f.articulo=?";args<<article
      end
      scope="WITH source_facts AS ("+facts+"), matching AS (SELECT f.* FROM source_facts f LEFT JOIN books b ON b.id=f.articulo WHERE "+predicate+") "
      params=binds+args
      yield source,from.iso8601,to.iso8601,scope,params
    end
    within_snapshot ? read.call : db.transaction(read_only:true,&read)
  end

  ARTICLE_MEASURES="CAST(coalesce(sum(importe_10000),0) AS text) AS importe,CAST(coalesce(sum(unidades),0) AS text) AS unidades,count(DISTINCT documento) AS documentos".freeze

  ARTICLE_COLUMNS=%w[articulo titulo autor editorial distribuidor categoria codigo isbn importe unidades documentos].freeze
  ARTICLE_DOC_COLUMNS=%w[dia folio documento tipo movimiento linea unidades importe].freeze

  def article_sort(query,columns,default)
    key=query.fetch("ordenar",default);direction=query.fetch("direccion","desc")
    raise Invalid,"Columna de orden desconocida" unless columns.include?(key)
    raise Invalid,"Sentido de orden desconocido" unless %w[asc desc].include?(direction)
    [key,direction.upcase]
  end

  def article_listing(query)
    key,direction=article_sort(query,ARTICLE_COLUMNS,"importe")
    labels=""
    if BookFilters::TABLES.key?(key)
      table=BookFilters::TABLES.fetch(key)
      displayed="CASE WHEN nullif(trim(x.label),'') IS NULL THEN 'Código '||x.code||' (sin nombre)' ELSE x.label END"
      list="SELECT min("+displayed+") AS v FROM "+table+" x WHERE x.book=g.articulo GROUP BY anaquel_buscar("+displayed+")"
      if db.postgres
        labels=",(SELECT string_agg(v,' · ' ORDER BY anaquel_buscar(v),v) FROM ("+list+") x) AS "+key
      else
        labels=",(SELECT group_concat(v,' · ') FROM (SELECT v FROM ("+list+") x ORDER BY anaquel_buscar(v),v) sorted) AS "+key
      end
    end
    sort=%w[importe unidades documentos].include?(key) ? "CAST(q."+key+" AS numeric)" : "nullif(anaquel_buscar(q."+key+"),'')"
    <<~SQL
      SELECT q.* FROM (
        SELECT g.articulo,coalesce(nullif(b.title,''),g.titulo,g.articulo) AS titulo,b.author AS autor,
          coalesce(b.code,g.articulo) AS codigo,b.isbn,g.importe,g.unidades,g.documentos#{labels}
        FROM (SELECT articulo,max(titulo) AS titulo,#{ARTICLE_MEASURES} FROM matching GROUP BY articulo) g
        LEFT JOIN books b ON g.articulo=b.id
      ) q ORDER BY CASE WHEN #{sort} IS NULL THEN 1 ELSE 0 END,#{sort} #{direction},q.articulo
    SQL
  end

  def article_metadata(rows)
    return rows if rows.empty?
    ids=rows.map{|r|r["articulo"]}
    BookFilters::TABLES.each do |field,table|
      shown="CASE WHEN nullif(trim(label),'') IS NULL THEN 'Código '||code||' (sin nombre)' ELSE label END"
      opts=db.rows("SELECT book,min("+shown+") AS label FROM "+table+" WHERE book IN ("+(["?"]*ids.size).join(",")+") GROUP BY book,anaquel_buscar("+shown+") ORDER BY anaquel_buscar("+shown+")",*ids).group_by{|r|r["book"]}
      rows.each do |row|
        values=opts[row["articulo"]]
        row[field]=values && values.map{|r|r["label"]}.join(" · ")
      end
    end
    rows
  end

  def article_numeric(row)
    row["importe"]=article_amount(row["importe"])
    row["unidades"]=row["unidades"].to_i
    row["documentos"]=row["documentos"].to_i if row.key?("documentos")
    row
  end

  def article_totals(scope,params)
    row=db.one(scope+"SELECT "+ARTICLE_MEASURES+",count(DISTINCT articulo) AS articulos FROM matching",*params)
    row["articulos"]=row["articulos"].to_i
    article_numeric(row)
  end

  def sales_article_summary(query)
    with_article_scope(query,0) do |source,from,to,scope,params|
      {"fuente"=>source,"desde"=>from,"hasta"=>to,"totales"=>article_totals(scope,params)}
    end
  end

  def sales_articles(query,offset=0)
    with_article_scope(query,offset) do |source,from,to,scope,params|
      totals=article_totals(scope,params)
      daily=db.rows(scope+"SELECT dia,"+ARTICLE_MEASURES+" FROM matching GROUP BY dia ORDER BY dia",*params).map{|r|article_numeric(r)}
      rows=db.rows(scope+article_listing(query)+" LIMIT 51 OFFSET ?",*params,offset)
      more=rows.size>50
      rows=article_metadata(rows.take(50)).map{|r|article_numeric(r)}
      {"fuente"=>source,"desde"=>from,"hasta"=>to,"totales"=>totals,"diario"=>daily,"filas"=>rows,"offset"=>offset,"siguiente"=>more}
    end
  end

  ARTICLE_AREAS={"libreria"=>"Librería","papeleria"=>"Papelería","restaurante"=>"Restaurante","sin_clasificar"=>"Sin clasificar"}.freeze
  ARTICLE_MISSING_LABEL={"categoria"=>"Sin materia","editorial"=>"Sin editorial","distribuidor"=>"Sin distribuidor","autor"=>"Sin autor","subcategoria"=>"Sin subcategoría"}.freeze
  ARTICLE_DIMENSIONS=%w[area subcategoria editorial distribuidor categoria autor titulo].freeze

  # Each pair (article, normalized group) is present at most once. Text case,
  # accents or duplicate authority codes do not duplicate a commercial line.
  def article_rank_members(dimension)
    case dimension
    when "editorial","distribuidor","categoria"
      table=BookFilters::TABLES.fetch(dimension)
      <<~SQL
        SELECT i.articulo,coalesce(g.valor,'') AS valor,g.etiqueta,'' AS area FROM items i LEFT JOIN (
          SELECT a.book,anaquel_buscar(a.label) AS valor,min(trim(a.label)) AS etiqueta FROM #{table} a
          JOIN items j ON j.articulo=a.book WHERE nullif(trim(a.label),'') IS NOT NULL
          GROUP BY a.book,anaquel_buscar(a.label)
        ) g ON g.book=i.articulo
      SQL
    when "autor"
      "SELECT i.articulo,coalesce(anaquel_buscar(b.author),'') AS valor,nullif(trim(b.author),'') AS etiqueta,'' AS area FROM items i LEFT JOIN books b ON b.id=i.articulo"
    when "titulo"
      "SELECT i.articulo,i.articulo AS valor,coalesce(nullif(b.title,''),i.titulo,i.articulo) AS etiqueta,'' AS area FROM items i LEFT JOIN books b ON b.id=i.articulo"
    when "area"
      "SELECT i.articulo,coalesce(b.area,'sin_clasificar') AS valor,coalesce(b.area,'sin_clasificar') AS etiqueta,'' AS area FROM items i LEFT JOIN effective_book_business b ON b.book=i.articulo"
    when "subcategoria"
      "SELECT i.articulo,coalesce(anaquel_buscar(b.subcategory),'') AS valor,nullif(trim(b.subcategory),'') AS etiqueta,coalesce(b.area,'sin_clasificar') AS area FROM items i LEFT JOIN effective_book_business b ON b.book=i.articulo"
    end
  end

  def label_article_group(row,dimension)
    raw=row["valor"]
    row["valor"]=raw.empty? ? BookFilters::MISSING : raw
    row["etiqueta"]=dimension=="area" ? ARTICLE_AREAS.fetch(raw) : row["etiqueta"] || ARTICLE_MISSING_LABEL.fetch(dimension)
    if dimension=="subcategoria"
      row["area_etiqueta"]=ARTICLE_AREAS.fetch(row["area"])
      row["filtro"]={"area"=>row["area"],"subcategoria"=>raw.empty? ? BookFilters::MISSING : row["etiqueta"]}
    else
      row.delete("area")
      field=dimension=="titulo" ? "articulo" : dimension
      row["filtro"]={field=>(%w[area titulo].include?(dimension)||raw.empty? ? row["valor"] : row["etiqueta"])}
    end
    row
  end

  def sales_article_ranking(query,offset=0)
    with_article_scope(query,offset) do |source,from,to,scope,params|
      dimension=query.fetch("dimension","area");metric=query.fetch("metrica","importe")
      raise Invalid,"Agrupación desconocida" unless ARTICLE_DIMENSIONS.include?(dimension)
      raise Invalid,"Métrica desconocida" unless %w[importe unidades].include?(metric)
      limit=Integer(query.fetch("limit","10").to_s,10)
      raise Invalid,"Tamaño de lista inválido" unless limit.between?(1,50)
      totals=article_totals(scope,params)
      condition=""
      if BookFilters::TABLES.key?(dimension) && !query[dimension].to_s.strip.empty?
        condition="WHERE g.valor=?"
        choice=query[dimension].strip
        params=params+[choice==BookFilters::MISSING ? "" : BookFilters.normalize(choice)]
      end
      groups=scope+<<~SQL
        ,items AS (SELECT articulo,max(titulo) AS titulo FROM matching GROUP BY articulo),
        memberships AS (#{article_rank_members(dimension)}),
        ranked AS (
          SELECT g.area,g.valor,min(g.etiqueta) AS etiqueta,#{ARTICLE_MEASURES},count(DISTINCT m.articulo) AS articulos
          FROM matching m JOIN memberships g ON g.articulo=m.articulo #{condition} GROUP BY g.area,g.valor
        )
      SQL
      # Signed net values sort highest first. Stable keys break ties across pages.
      rows=db.rows(groups+"SELECT *,count(*) OVER() AS grupos FROM ranked ORDER BY CAST("+metric+" AS numeric) DESC,area,valor LIMIT ? OFFSET ?",*params,limit,offset)
      count=rows.first&.fetch("grupos") || (offset>0 ? db.one(groups+"SELECT count(*) AS n FROM ranked",*params)["n"] : 0)
      rows.each do |row|
        row.delete("grupos")
        article_numeric(row);row["articulos"]=row["articulos"].to_i
        label_article_group(row,dimension)
      end
      bounds,partials=article_coverage_window(source)
      coverage=comparison_period(source,Date.iso8601(from),Date.iso8601(to),bounds,partials)
      {"fuente"=>source,"desde"=>from,"hasta"=>to,"dimension"=>dimension,"metrica"=>metric,
        "unidad_monetaria"=>source=="actual" ? "MXN" : "importe_de_origen","aditivo"=>!BookFilters::TABLES.key?(dimension),
        "grupos"=>count.to_i,"totales"=>totals,"filas"=>rows,"offset"=>offset,"siguiente"=>offset+rows.size<count.to_i}
        .merge(coverage.slice("cobertura","desde_cubierto","hasta_cubierto","dias_parciales"))
    end
  end

  def article_coverage_window(source)
    if source=="historico"
      bounds=history_publication.values_at("inicio","fin").map{|day|Date.iso8601(day.to_s)}
      partials=[bounds.last]
    else
      opened=db.one("SELECT min(opened) AS first_open FROM shifts WHERE location=?",location)["first_open"]
      today=Time.iso8601(now).getlocal.to_date
      first=Time.iso8601(opened).getlocal if opened
      bounds=[first.to_date,today] if first && first.to_date<=today
      partials=[today]
      partials << first.to_date if first && first!=Time.local(first.year,first.month,first.day)
    end
    [bounds,partials]
  end

  private :article_coverage_window

  def article_series_periods(source,start,finish)
    bounds,partials=article_coverage_window(source)
    months=12*(finish.year-start.year)+finish.month-start.month+1
    grain=finish-start<45 ? "dia" : months<=36 ? "mes" : "año"
    cursor=start
    periods=[]
    while cursor<=finish
      last=case grain
           when "dia" then cursor
           when "mes" then Date.new(cursor.year,cursor.month,-1)
           else Date.new(cursor.year,12,31)
           end
      last=[last,finish].min
      coverage=comparison_period(source,cursor,last,bounds,partials)
      periods << coverage.slice("desde","hasta","cobertura")
      cursor=last+1
    end
    [grain,periods]
  end

  def sales_article_series(query)
    with_article_scope(query,0) do |source,from,to,scope,args|
      dimension=query.fetch("dimension","categoria")
      metric=query.fetch("metrica","importe")
      raise Invalid,"Agrupación desconocida" unless ARTICLE_DIMENSIONS.include?(dimension)
      raise Invalid,"Métrica desconocida" unless %w[importe unidades].include?(metric)
      grain,periods=article_series_periods(source,Date.iso8601(from),Date.iso8601(to))
      prefix={"dia"=>10,"mes"=>7,"año"=>4}.fetch(grain)
      field=metric=="importe" ? "importe_10000" : "unidades"
      member_filter=""
      if BookFilters::TABLES.key?(dimension) && !query[dimension].to_s.strip.empty?
        member_filter="WHERE valor=?"
        choice=query[dimension].strip
        args=args+[choice==BookFilters::MISSING ? "" : BookFilters.normalize(choice)]
      end
      # Aggregate each product within its calendar bucket before attributing it
      # to catalog groups. Rank over the entire window so series keep one identity.
      rows=db.rows(scope+<<~SQL,*args)
        , per_book AS (
          SELECT substr(CAST(dia AS text),1,#{prefix}) AS bucket,articulo,max(titulo) AS titulo,sum(#{field}) AS net
          FROM matching GROUP BY bucket,articulo
        ), items AS (SELECT articulo,max(titulo) AS titulo FROM per_book GROUP BY articulo),
        memberships AS (SELECT * FROM (#{article_rank_members(dimension)}) catalog_groups #{member_filter}),
        overlap AS (SELECT CASE WHEN EXISTS(SELECT 1 FROM memberships GROUP BY articulo HAVING count(*)>1) THEN 0 ELSE 1 END AS additive),
        bucket_groups AS (
          SELECT p.bucket,m.area,m.valor,min(m.etiqueta) AS etiqueta,sum(p.net) AS net
          FROM per_book p JOIN memberships m ON m.articulo=p.articulo GROUP BY p.bucket,m.area,m.valor
        ), ranked AS (
          SELECT area,valor,min(etiqueta) AS etiqueta,count(*) OVER() AS grupos,
            row_number() OVER(ORDER BY sum(net) DESC,area,valor) AS position
          FROM bucket_groups GROUP BY area,valor
        ), display AS (
          SELECT g.bucket,CASE WHEN r.position>5 THEN 6 ELSE r.position END AS n,r.valor,r.area,r.etiqueta,
            r.grupos,o.additive,g.net
          FROM bucket_groups g JOIN ranked r USING(area,valor) CROSS JOIN overlap o
          WHERE r.position<=5 OR o.additive=1
        )
        SELECT n,bucket,min(area) AS area,min(valor) AS valor,min(etiqueta) AS etiqueta,
          max(grupos) AS grupos,max(additive) AS additive,CAST(sum(net) AS text) AS net
        FROM display GROUP BY n,bucket ORDER BY n,bucket
      SQL
      additive=rows.empty? || rows.first["additive"].to_i==1
      indexes=periods.each_with_index.to_h{|p,i|[p["desde"][0,prefix],i]}
      formatted=metric=="importe" ? method(:article_amount) : ->(n){n}
      series=rows.group_by{|r|r.fetch("n").to_i}.map do |position,buckets|
        item=if position==6
          {"valor"=>nil,"etiqueta"=>"Otros","filtro"=>nil}
        else
          label_article_group(buckets.first.slice("area","valor","etiqueta"),dimension)
        end
        values=periods.map{|period|formatted.call(0) unless period["cobertura"]=="sin_datos"}
        total=buckets.sum do |row|
          number=Integer(row.fetch("net"))
          values[indexes.fetch(row.fetch("bucket"))]=formatted.call(number)
          number
        end
        item.merge("total"=>formatted.call(total),"valores"=>values)
      end
      {"fuente"=>source,"desde"=>from,"hasta"=>to,"dimension"=>dimension,"metrica"=>metric,"intervalo"=>grain,
       "unidad_monetaria"=>source=="actual" ? "MXN" : "importe_de_origen","aditivo"=>additive,
       "grupos"=>rows.first&.fetch("grupos").to_i,"periodos"=>periods,"series"=>series}
    end
  end

  def sales_article_documents(query,offset=0)
    if query["fuente"]=="historico" && history_publication&.fetch("resumen_comercial",false)
      raise Forbidden
    end
    with_article_scope(query,offset) do |source,from,to,scope,params|
      id=query.fetch("articulo").strip
      raise Invalid,"Artículo inválido" if id.empty? || id.size>240
      scope+=", selected AS (SELECT * FROM matching WHERE articulo=?) "
      args=params+[id]
      totals=article_numeric(db.one(scope+"SELECT "+ARTICLE_MEASURES+",count(*) AS partidas FROM selected",*args))
      if source=="historico"
        details=<<~SQL
          SELECT f.dia,f.documento,h.folio,h.tipo,'documento' AS origen,
            CASE WHEN f.unidades>0 AND f.importe_10000>=0 THEN 'venta'
                 WHEN f.unidades<0 AND f.importe_10000<=0 THEN 'devolucion' ELSE 'ajuste' END AS movimiento,
            f.linea,f.unidades,f.importe_10000 AS importe,f.dia AS orden_fecha
            FROM selected f JOIN public.pilot_hist_documentos h ON h.albaran=f.documento
        SQL
      else
        details=<<~SQL
          SELECT dia,substr(documento,CASE WHEN documento LIKE 'venta/%' THEN length('venta/') ELSE length('devolucion/') END+1) AS documento,
            substr(documento,CASE WHEN documento LIKE 'venta/%' THEN length('venta/') ELSE length('devolucion/') END+1) AS folio,
            CASE WHEN documento LIKE 'venta/%' THEN 'venta' ELSE 'devolucion' END AS movimiento,
            CASE WHEN documento LIKE 'venta/%' THEN 'venta' ELSE 'devolucion' END AS origen,
            CASE WHEN documento LIKE 'venta/%' THEN 'Venta' ELSE 'Devolución' END AS tipo,
            linea,unidades,importe_10000 AS importe,instante AS orden_fecha FROM selected
        SQL
      end
      key,direction=article_sort(query,ARTICLE_DOC_COLUMNS,"dia")
      sort=case key
      when "dia" then "orden_fecha"
      when "documento" then source=="historico" ? "CAST(documento AS bigint)" : "documento"
      when "importe","unidades","linea" then key
      else "nullif(anaquel_buscar("+key+"),'')"
      end
      ties=source=="historico" ? "CAST(documento AS bigint) DESC,linea" : "documento,origen"
      ordered="SELECT * FROM ("+details+") docs ORDER BY CASE WHEN "+sort+" IS NULL THEN 1 ELSE 0 END,"+sort+" "+direction+","+ties
      rows=db.rows(scope+ordered+" LIMIT 51 OFFSET ?",*args,offset)
      more=rows.size>50
      rows=rows.take(50).map{|r|r.delete("orden_fecha");article_numeric(r)}
      totals["partidas"]=totals["partidas"].to_i
      {"fuente"=>source,"desde"=>from,"hasta"=>to,"articulo"=>id,"totales"=>totals,"filas"=>rows,"offset"=>offset,"siguiente"=>more}
    end
  end

  def sales_articles_csv(query,csv)
    with_article_scope(query,0) do |source,from,to,scope,params|
      csv << ["Desde","Hasta","Fuente","Artículo","Título","Autor","Editorial","Categoría","Código","ISBN","Unidades netas","Documentos",source=="historico" ? "Importe neto de artículos (origen)" : "Importe neto de artículos (MXN)","Distribuidor"]
      sql=scope+article_listing(query)
      db.rows("DECLARE anaquel_articulos_csv NO SCROLL CURSOR FOR "+sql,*params) if db.postgres
      offset=0
      loop do
        rows=db.postgres ? db.rows("FETCH FORWARD 400 FROM anaquel_articulos_csv") : db.rows(sql+" LIMIT 400 OFFSET ?",*params,offset)
        article_metadata(rows).each do |row|
          fields=row.values_at("articulo","titulo","autor","editorial","categoria","codigo","isbn","distribuidor").map do |v|
            v.is_a?(String) && v.match?(/\A(?:[\t\r\n]|[[:space:]\uFEFF]*[=+@-])/) ? "'"+v : v
          end
          distributor=fields.pop
          csv << [from,to,source=="historico" ? "Archivo histórico" : "Operación actual",*fields,row["unidades"],row["documentos"],article_amount(row["importe"]),distributor]
        end
        break if rows.size<400
        offset+=rows.size
      end
      db.rows("CLOSE anaquel_articulos_csv") if db.postgres
    end
  end
end
