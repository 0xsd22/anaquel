module FiscalGlobalCalendar
  def global_review_month(query)
    allow("contabilidad","gerencia")
    month=query.fetch("mes",Time.now.strftime("%Y-%m"))
    raise Invalid,"Indique el mes como AAAA-MM." unless month.is_a?(String) && month.match?(/\A[0-9]{4}-(?:0[1-9]|1[0-2])\z/)
    first=Date.iso8601(month+"-01")
    # TZ is set to the register timezone when Store starts. Each independent
    # midnight therefore carries the offset in effect on that business date.
    boundaries=(first..first.next_month).map{|day|Time.local(day.year,day.month,day.day).utc.iso8601(6)}
    values=boundaries.each_cons(2).with_index.flat_map{|(lo,hi),i|[(first+i).iso8601,lo,hi]}
    placeholders=Array.new(boundaries.length-1,"(CAST(? AS TEXT),CAST(? AS TEXT),CAST(? AS TEXT))").join(",")
    db.transaction(read_only:true) do
      days=db.rows(<<~SQL,*values,location,location)
        WITH dias(dia,desde,hasta) AS (VALUES #{placeholders}), movimientos AS (
          SELECT d.dia,1 AS ventas,0 AS devoluciones,s.total AS vendido,0 AS devuelto
          FROM dias d JOIN sales s ON s.at>=d.desde AND s.at<d.hasta
          JOIN shifts t ON t.id=s.shift WHERE t.location=?
          UNION ALL
          SELECT d.dia,0,1,0,-r.amount FROM dias d JOIN refunds r ON r.at>=d.desde AND r.at<d.hasta
          JOIN shifts t ON t.id=r.shift WHERE t.location=?
        )
        SELECT dia,CAST(SUM(ventas) AS BIGINT) AS ventas,CAST(SUM(devoluciones) AS BIGINT) AS devoluciones,
          CAST(SUM(vendido) AS BIGINT) AS ventas_centavos,CAST(SUM(devuelto) AS BIGINT) AS devoluciones_centavos,
          CAST(SUM(vendido)+SUM(devuelto) AS BIGINT) AS neto_centavos
        FROM movimientos GROUP BY dia ORDER BY dia DESC
      SQL
      last=db.one(<<~SQL,location,location).fetch("ultimo")
        SELECT MAX(fecha) AS ultimo FROM (
          SELECT MAX(s.at) AS fecha FROM sales s JOIN shifts t ON t.id=s.shift WHERE t.location=?
          UNION ALL
          SELECT MAX(r.at) AS fecha FROM refunds r JOIN shifts t ON t.id=r.shift WHERE t.location=?
        ) actividad
      SQL
      totals=%w[ventas devoluciones ventas_centavos devoluciones_centavos neto_centavos].to_h do |col|
        [col,days.sum{|d|d.fetch(col)}]
      end
      {"mes"=>month,"sucursal"=>location,"zona_horaria"=>ENV.fetch("ANAQUEL_ZONA","America/Mexico_City"),
       "ultimo_dia_con_actividad"=>(Time.iso8601(last).getlocal.strftime("%F") if last),"totales"=>totals,"dias"=>days}
    end
  end
end
