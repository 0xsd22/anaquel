require "date"

require_relative "report_order"
require_relative "inventory_age_report"
module Reports
  include ReportOrder
  include InventoryAgeReport
  def period(params)
    today=Time.now.getlocal.strftime("%F")
    dates=%w[desde hasta].map { |key| Date.iso8601(params.fetch(key,today)) }
    raise Invalid,"Intervalo inválido" if dates.last<dates.first || dates.last-dates.first>366
    [dates.first,dates.last+1].map { |d| Time.local(d.year,d.month,d.day).utc.iso8601(6) }
  end
  SALES_BY_PAYMENT = <<~SQL.freeze
    SELECT * FROM (
      SELECT s.at,s.id AS documento,'venta' AS tipo,s.shift AS turno,p.method AS medio,p.amount AS centavos,c.tarjeta_tipo,v.referencia AS referencia_terminal
      FROM sales s JOIN shifts t ON s.shift=t.id JOIN payments p ON s.id=p.sale
      LEFT JOIN sale_card_types c ON c.sale=s.id AND c.method=p.method
      LEFT JOIN sale_terminal_refs v ON v.sale=p.sale AND v.method=p.method AND p.amount>0 WHERE t.location=?
      UNION ALL
      SELECT r.at,r.id,'devolucion',r.shift,p.method,-p.amount,c.tarjeta_tipo,v.referencia
      FROM refunds r JOIN shifts t ON r.shift=t.id JOIN refund_payments p ON r.id=p.refund
      LEFT JOIN sale_card_types c ON c.sale=r.sale AND c.method=p.method
      LEFT JOIN refund_terminal_refs v ON v.refund=p.refund AND v.method=p.method AND p.amount>0 WHERE t.location=?
    ) AS docs WHERE at>=? AND at<?
  SQL

  SALES_FIELDS=%w[at documento tipo turno medio centavos tarjeta_tipo referencia_terminal].freeze

  def sales_payment_scope(params,dates)
    args=[location,location,*dates]
    reference=params["referencia_terminal"]
    return [SALES_BY_PAYMENT,args] if reference.nil? || reference==""
    [SALES_BY_PAYMENT+" AND referencia_terminal=?",args+[validate_terminal_reference(reference)]]
  end

  def sales_totals(params)
    allow("gerencia","contabilidad")
    scope,args=sales_payment_scope(params,period(params))
    row=db.one(<<~SQL,*args)
      SELECT SUM(CASE WHEN medio='efectivo' THEN centavos ELSE 0 END) AS efectivo,
             SUM(CASE WHEN medio='tarjeta' THEN centavos ELSE 0 END) AS tarjeta,
             SUM(CASE WHEN tarjeta_tipo='debito' THEN centavos ELSE 0 END) AS debito,
             SUM(CASE WHEN tarjeta_tipo='credito' THEN centavos ELSE 0 END) AS credito,
             SUM(CASE WHEN medio='tarjeta' AND tarjeta_tipo IS NULL THEN centavos ELSE 0 END) AS tarjeta_sin_tipo,
             SUM(centavos) AS neto,COUNT(*) AS partidas
      FROM (#{scope}) AS pagos
    SQL
    row.transform_values(&:to_i)
  end

  INVENTORY_PAGE = <<~SQL.freeze
    SELECT book,location,quantity FROM stock WHERE location=? ORDER BY book LIMIT ? OFFSET ?
  SQL

  # With no page this is also the source of the complete ordered CSV.
  def rotation_query(params,limit:nil,offset:0)
    allow("gerencia","contabilidad","almacen")
    from,to=period(params)
    integer(offset,0,2_147_483_647)
    integer(limit,1,1000) if limit
    include_opening=params.fetch("incluir_apertura","0")
    raise Invalid,"Opción de apertura desconocida" unless %w[0 1].include?(include_opening)
    with_opening=include_opening=="1"
    raise Invalid,"Active la apertura del periodo para ordenar esa columna" if !with_opening && params["ordenar"]=="apertura_en_periodo"
    order=report_order("rotacion",params,"articulo")
    page_first=limit && order=="articulo"
    scope="SELECT s.book,s.quantity,s.location FROM stock s WHERE s.location=?"
    args=[location]
    term=params.fetch("q","").to_s.strip
    if !term.empty? || (BookFilters::FIELDS+["articulo"]).any?{|k|!params[k].to_s.strip.empty?}
      candidates,binds,=catalog_selection(term,nil,nil,params,now)
      scope+=" AND s.book IN (SELECT selected.id FROM ("+candidates+") selected)"
      args.concat(binds)
    end
    if page_first
      scope+=" ORDER BY s.book LIMIT ? OFFSET ?"
      args.concat([limit,offset])
    end
    opening_value=with_opening ? ",CAST(SUM(CASE WHEN m.at>=? AND m.source_kind='apertura' THEN m.delta END) AS bigint) AS apertura_en_periodo" : ""
    supply=with_opening ? "(stock_inicial+recibido+COALESCE(apertura_en_periodo,0))" : "(stock_inicial+recibido)"
    sql=<<~SQL
      WITH stocked AS (#{scope}), measures AS (
        SELECT s.book AS articulo,b.title AS titulo,s.quantity AS stock_actual,
          CAST(SUM(CASE WHEN m.at>=? AND m.source_kind IN ('venta','devolucion_cliente') THEN -m.delta ELSE 0 END) AS bigint) AS venta_neta,
          CAST(SUM(CASE WHEN m.at>=? AND m.source_kind IN (#{DATED_RECEIPTS_SQL}) THEN m.delta ELSE 0 END) AS bigint) AS recibido,
          CAST(SUM(CASE WHEN m.at<? THEN m.delta ELSE 0 END) AS bigint) AS stock_inicial#{opening_value}
        FROM stocked s JOIN books b ON b.id=s.book
        LEFT JOIN movements m ON m.book=s.book AND m.location=s.location AND m.at<?
        GROUP BY s.book,b.title,s.quantity
      ), rotation AS (
        SELECT measures.*,CASE WHEN #{supply}>0
          THEN CAST(venta_neta AS double precision)/#{supply} END AS proporcion_vendida FROM measures
      )
      SELECT articulo,titulo,stock_actual,venta_neta,recibido,stock_inicial,proporcion_vendida#{",apertura_en_periodo" if with_opening} FROM rotation ORDER BY #{order}
    SQL
    args.concat([from,from,from])
    args<<from if with_opening
    args<<to
    if limit && !page_first
      sql+=" LIMIT ? OFFSET ?"
      args.concat([limit,offset])
    end
    [sql,args]
  end

  def valuation_summary
    allow("gerencia","contabilidad","almacen")
    row=db.one(<<~SQL,location)
      SELECT SUM(CASE WHEN p.quantity>0 AND b.cost IS NOT NULL THEN CAST(b.cost AS bigint)*p.quantity ELSE 0 END) AS valor_positivo_centavos,
        SUM(CASE WHEN p.quantity>0 AND b.cost IS NOT NULL THEN p.quantity ELSE 0 END) AS unidades_con_costo,
        SUM(CASE WHEN p.quantity>0 AND b.cost IS NULL THEN p.quantity ELSE 0 END) AS unidades_sin_costo,
        SUM(CASE WHEN p.quantity<0 THEN -CAST(p.quantity AS bigint) ELSE 0 END) AS unidades_en_deficit
      FROM stock p JOIN books b ON b.id=p.book WHERE p.location=?
    SQL
    row.transform_values(&:to_i)
  end

  MARGIN_LINES = <<~SQL.freeze
    SELECT x.*, (precio_unitario-costo_unitario)*unidades AS margen_centavos
    FROM (
      SELECT s.at,s.id AS documento,l.book AS articulo,l.title AS titulo,
             l.price AS precio_unitario,l.cost AS costo_unitario,l.quantity AS unidades
      FROM sale_lines l JOIN sales s ON s.id=l.sale JOIN shifts t ON t.id=s.shift
      WHERE t.location=? AND s.at>=? AND s.at<?
      UNION ALL
      SELECT r.at,r.id,r.book,l.title,l.price,l.cost,-r.quantity
      FROM refunds r JOIN shifts t ON t.id=r.shift JOIN sale_lines l ON l.sale=r.sale AND l.book=r.book
      WHERE t.location=? AND r.at>=? AND r.at<?
    ) x
  SQL

  # A native consignment sale and each customer refund record the lots actually
  # moved. The remainder keeps the cost captured at checkout (including NULL).
  AGREED_MARGIN_LINES = <<~SQL.freeze
    WITH docs AS (
      SELECT s.at,s.id AS documento,s.id AS sale,t.location,l.book AS articulo,l.title AS titulo,
             l.price AS precio_unitario,l.cost AS captured,l.quantity AS qty,1 AS sign
      FROM sales s JOIN shifts t ON t.id=s.shift JOIN sale_lines l ON l.sale=s.id
      WHERE t.location=? AND s.at>=? AND s.at<?
      UNION ALL
      SELECT r.at,r.id,r.sale,t.location,r.book,l.title,l.price,l.cost,r.quantity,-1
      FROM refunds r JOIN shifts t ON t.id=r.shift JOIN sale_lines l ON l.sale=r.sale AND l.book=r.book
      WHERE t.location=? AND r.at>=? AND r.at<?
    ), scope AS (SELECT DISTINCT sale FROM docs), events AS (
      SELECT e.sale,e.refund,e.source,e.kind,e.quantity,l.id AS lot,l.book,l.location,l.unit_due
      FROM scope JOIN consignment_events e ON e.sale=scope.sale JOIN consignment_lots l ON l.id=e.lot
      WHERE e.kind IN ('venta','devolucion_cliente')
    ), sold AS (
      SELECT sale,book,location,lot,
             SUM(CASE WHEN kind='venta' AND source=sale AND refund IS NULL AND quantity>0 THEN quantity ELSE 0 END) AS issued,
             SUM(CASE WHEN kind='devolucion_cliente' AND quantity>0 THEN quantity ELSE 0 END) AS reversed
      FROM events GROUP BY sale,book,location,lot
    ), issued AS (
      SELECT sale,book,location,SUM(issued) AS assigned,SUM(reversed) AS restored
      FROM sold GROUP BY sale,book,location
    ), refund_qty AS (
      SELECT r.sale,r.book,SUM(r.quantity) AS qty FROM scope JOIN refunds r ON r.sale=scope.sale
      GROUP BY r.sale,r.book
    ), lots AS (
      SELECT d.documento,d.articulo,d.sign,e.lot,e.unit_due,CAST(SUM(e.quantity) AS bigint) AS units,
             MAX(CASE WHEN e.quantity<=0 OR e.location<>d.location OR e.source<>d.documento
                     OR (d.sign=1 AND e.refund IS NOT NULL)
                     OR (d.sign=-1 AND sold.reversed>sold.issued) THEN 1 ELSE 0 END) AS invalid
      FROM docs d JOIN events e ON e.sale=d.sale AND e.book=d.articulo
        AND ((d.sign=1 AND e.kind='venta') OR (d.sign=-1 AND e.kind='devolucion_cliente' AND e.refund=d.documento))
      JOIN sold ON sold.sale=e.sale AND sold.lot=e.lot
      GROUP BY d.documento,d.articulo,d.sign,e.lot,e.unit_due
    ), units AS (
      SELECT documento,articulo,sign,CAST(SUM(units) AS bigint) AS assigned,MAX(invalid) AS invalid
      FROM lots GROUP BY documento,articulo,sign
    ), checked AS (
      SELECT d.*,COALESCE(u.assigned,0) AS assigned,
             CASE WHEN u.invalid=1 OR u.assigned>d.qty THEN 1 ELSE 0 END AS invalid,
             CASE WHEN d.sign=-1 AND i.assigned IS NOT NULL AND
               (i.assigned>original.quantity OR r.qty-i.restored>original.quantity-i.assigned)
               THEN 1 ELSE 0 END AS residual_unknown
      FROM docs d LEFT JOIN units u ON u.documento=d.documento AND u.articulo=d.articulo AND u.sign=d.sign
      LEFT JOIN issued i ON d.sign=-1 AND i.sale=d.sale AND i.book=d.articulo AND i.location=d.location
      LEFT JOIN sale_lines original ON d.sign=-1 AND original.sale=d.sale AND original.book=d.articulo
      LEFT JOIN refund_qty r ON d.sign=-1 AND r.sale=d.sale AND r.book=d.articulo
    ), parts AS (
      SELECT d.at,d.documento,d.articulo,d.titulo,d.precio_unitario,l.unit_due AS costo_unitario,
             d.sign*l.units AS unidades,'consignacion' AS origen_costo,l.lot AS lote
      FROM checked d JOIN lots l ON l.documento=d.documento AND l.articulo=d.articulo AND l.sign=d.sign
      WHERE d.invalid=0
      UNION ALL
      SELECT at,documento,articulo,titulo,precio_unitario,CASE WHEN invalid=0 AND residual_unknown=0 THEN captured END,
             sign*(CASE WHEN invalid=1 THEN qty ELSE qty-assigned END),
             CASE WHEN invalid=1 OR residual_unknown=1 THEN 'sin_conciliar' ELSE 'venta' END,CAST(NULL AS TEXT)
      FROM checked WHERE invalid=1 OR qty>assigned
    )
    SELECT at,documento,articulo,titulo,precio_unitario,costo_unitario,unidades,
           (precio_unitario-costo_unitario)*unidades AS margen_centavos,origen_costo,lote FROM parts
  SQL

  def margin_scope(params)
    case params.fetch("base","capturado")
    when "capturado" then MARGIN_LINES
    when "acuerdos" then AGREED_MARGIN_LINES
    else raise Invalid,"Base de costo desconocida"
    end
  end

  def margin_summary(params)
    allow("gerencia","contabilidad")
    dates=period(params)
    totals=db.one(<<~SQL,location,*dates,location,*dates)
      SELECT COUNT(*) AS partidas,COUNT(costo_unitario) AS partidas_con_costo,
             COUNT(*)-COUNT(costo_unitario) AS partidas_sin_costo,
             COUNT(CASE WHEN costo_unitario=0 THEN 1 END) AS partidas_costo_cero,
             COALESCE(SUM(CASE WHEN costo_unitario IS NOT NULL THEN ABS(unidades) END),0) AS unidades_con_costo,
             COALESCE(SUM(CASE WHEN costo_unitario IS NULL THEN ABS(unidades) END),0) AS unidades_sin_costo,
             COALESCE(SUM(precio_unitario*unidades),0) AS ingreso_neto_centavos,
             COALESCE(SUM(CASE WHEN costo_unitario IS NOT NULL THEN precio_unitario*unidades END),0) AS ingreso_con_costo_centavos,
             COALESCE(SUM(CASE WHEN costo_unitario IS NULL THEN precio_unitario*unidades END),0) AS ingreso_sin_costo_centavos,
             SUM(costo_unitario*unidades) AS costo_conocido_centavos,
             SUM(margen_centavos) AS utilidad_conocida_centavos
      FROM (#{margin_scope(params)}) parts
    SQL
    totals.transform_values! { |value| value.nil? ? nil : Integer(value) }
    covered=totals.fetch("ingreso_con_costo_centavos")
    profit=totals.fetch("utilidad_conocida_centavos")
    totals["margen_porcentaje"]=covered.positive? ? Rational(100*profit,covered).round(4).to_f : nil
    totals
  end

  def report(name,params,offset,limit: 50)
    allow("gerencia","contabilidad","almacen")
    integer(limit,1,1000)
    dates=period(params)
    sorted=params.key?("ordenar") || params.key?("direccion")
    case name
    when "caja"
      allow("gerencia","contabilidad")
      shifts=sorted ? shifts_by_order(params,dates,limit,offset) : db.rows("SELECT * FROM shifts WHERE location=? AND opened>=? AND opened<? ORDER BY opened,id LIMIT ? OFFSET ?",location,*dates,limit,offset)
      shifts.map do |s|
        r=summary(s)
        {"turno"=>s["id"],"cajero"=>s["cashier"],"apertura"=>s["opened"],"cierre"=>s["closed"],"fondo"=>s["opening"],"ventas_efectivo"=>r["pagos"].fetch("efectivo",0),"ventas_tarjeta"=>r["pagos"].fetch("tarjeta",0),"devolucion_efectivo"=>r["devoluciones"].fetch("efectivo",0),"devolucion_tarjeta"=>r["devoluciones"].fetch("tarjeta",0),"otros_movimientos"=>r["movimientos_efectivo"],"esperado"=>r["esperado"],"contado"=>s["counted"],"diferencia"=>r["diferencia"],
         "terminal_reportado"=>r.dig("terminal","reportado"),"terminal_esperado"=>r.dig("terminal","esperado"),
         "terminal_diferencia"=>r.dig("terminal","diferencia"),"terminal_referencia"=>r.dig("terminal","referencia")}
      end
    when "ventas"
      allow("gerencia","contabilidad")
      scope,args=sales_payment_scope(params,dates)
      db.rows("SELECT #{SALES_FIELDS.join(',')} FROM (#{scope}) pagos ORDER BY #{report_order(name,params,'at,documento,medio')} LIMIT ? OFFSET ?",*args,limit,offset)
    when "margen"
      allow("gerencia","contabilidad")
      selection={"todos"=>"","con_costo"=>" WHERE costo_unitario IS NOT NULL","sin_costo"=>" WHERE costo_unitario IS NULL"}.fetch(params.fetch("cobertura","todos")){raise Invalid,"Cobertura de costo desconocida"}
      source=margin_scope(params)
      agreed=params["base"]=="acuerdos"
      extra=agreed ? %w[origen_costo lote] : []
      fields=ReportOrder::FIELDS.fetch("margen")+extra
      order=TableOrder.sql(params,fields.to_h{|field|[field,field=="titulo" ? "anaquel_buscar(titulo)" : field]},
        agreed ? "at,documento,articulo,origen_costo,lote" : "at,documento,articulo")
      db.rows("SELECT * FROM (#{source}) profit#{selection} ORDER BY #{order} LIMIT ? OFFSET ?",location,*dates,location,*dates,limit,offset).map do |row|
        metadata=extra.to_h{|field|[field,row.delete(field)]}
        row.merge("costo_pendiente"=>row["costo_unitario"].nil?).merge(metadata)
      end
    when "saldos_negativos"
      moment=params.fetch("momento","actual")
      source=case moment
      when "actual"
        page=sorted ? "" : "ORDER BY quantity,book LIMIT ? OFFSET ?"
        "SELECT book,location,quantity FROM stock WHERE location=? AND quantity<0 #{page}"
      when "apertura","regularizados"
        current=moment=="regularizados" ? "WHERE s.quantity>=0" : ""
        <<~SQL
          SELECT s.book,s.location,s.quantity FROM stock s JOIN (
            SELECT DISTINCT book,location FROM movements WHERE location=? AND source_kind='apertura' AND delta<0
          ) candidates ON candidates.book=s.book AND candidates.location=s.location #{current}
        SQL
      else
        raise Invalid,"Filtro de saldo negativo desconocido"
      end
      opening_filter=moment=="actual" ? "" : "WHERE a.opening<0"
      outer_page=moment=="actual" && !sorted ? "" : "LIMIT ? OFFSET ?"
      db.rows(<<~SQL,location,limit,offset)
        WITH amounts AS (
          SELECT p.book,p.quantity,(SELECT CAST(SUM(m.delta) AS BIGINT) FROM movements m
            WHERE m.book=p.book AND m.location=p.location AND m.source_kind='apertura') AS opening
          FROM (#{source}) p
        )
        SELECT * FROM (SELECT a.book AS articulo,b.title AS titulo,b.code AS codigo,a.opening AS saldo_apertura,
          a.quantity AS unidades,a.quantity-a.opening AS variacion_desde_apertura
        FROM amounts a JOIN books b ON b.id=a.book #{opening_filter}) balances
        ORDER BY #{report_order(name,params,'unidades,articulo')} #{outer_page}
      SQL
    when "valoracion"
      selection={"todos"=>"","con_costo"=>" AND p.quantity>0 AND b.cost IS NOT NULL",
        "sin_costo"=>" AND p.quantity>0 AND b.cost IS NULL","deficit"=>" AND p.quantity<0"}.fetch(params.fetch("cobertura","todos")){raise Invalid,"Cobertura de costo desconocida"}
      db.rows(<<~SQL,location,limit,offset).map { |r| r.merge("costo_pendiente"=>r["costo_unitario"].nil?) }
        SELECT * FROM (SELECT p.book AS articulo,b.title AS titulo,p.quantity AS unidades,b.cost AS costo_unitario,CAST(b.cost AS bigint)*p.quantity AS valor_centavos
        FROM stock p JOIN books b ON b.id=p.book WHERE p.location=?#{selection}) valued ORDER BY #{report_order(name,params,'articulo')} LIMIT ? OFFSET ?
      SQL
    when "antiguedad"
      if sorted || params.fetch("tramo","todos")!="todos"
        sql,args=age_query(params,limit:limit,offset:offset)
        return checked_age_rows(db.rows(sql,*args))
      end
      ledger=db.rows(<<~SQL,location,limit,offset)
        WITH page AS (#{INVENTORY_PAGE})
        SELECT p.book,p.quantity,b.title AS titulo,COALESCE(a.quantity,m.delta) AS delta,m.source_kind,m.at,a.received_day
        FROM page p JOIN books b ON b.id=p.book LEFT JOIN movements m ON m.book=p.book AND m.location=p.location
        LEFT JOIN opening_age_parts a ON a.movement=m.id AND m.source_kind='apertura'
        ORDER BY p.book,m.at,m.id,a.position
      SQL
      today=Date.today
      ledger.chunk { |r| r["book"] }.map do |book,entries|
        item=entries.first
        inventory_age(book,item["quantity"],entries,today).merge("titulo"=>item["titulo"])
      end
    when "rotacion"
      sql,args=rotation_query(params,limit:limit,offset:offset)
      db.rows(sql,*args)
    else
      raise Invalid,"Informe desconocido"
    end
  end
  SHIFT_DOCUMENTS = <<~SQL.freeze
    SELECT s.at,s.id AS folio,'venta' AS tipo,s.total AS importe,CAST(NULL AS TEXT) AS motivo,
           COALESCE(c.amount,0) AS efectivo,COALESCE(p.amount,0) AS tarjeta,k.tarjeta_tipo,v.referencia AS referencia_terminal
    FROM sales s LEFT JOIN payments c ON c.sale=s.id AND c.method='efectivo'
    LEFT JOIN payments p ON p.sale=s.id AND p.method='tarjeta'
    LEFT JOIN sale_card_types k ON k.sale=p.sale AND p.amount>0
    LEFT JOIN sale_terminal_refs v ON v.sale=p.sale AND v.method=p.method AND p.amount>0 WHERE s.shift=?
    UNION ALL
    SELECT r.at,r.id,'devolucion',-r.amount,r.reason,-COALESCE(c.amount,0),-COALESCE(p.amount,0),k.tarjeta_tipo,v.referencia
    FROM refunds r LEFT JOIN refund_payments c ON c.refund=r.id AND c.method='efectivo'
    LEFT JOIN refund_payments p ON p.refund=r.id AND p.method='tarjeta'
    LEFT JOIN sale_card_types k ON k.sale=r.sale AND p.amount>0
    LEFT JOIN refund_terminal_refs v ON v.refund=p.refund AND v.method=p.method AND p.amount>0 WHERE r.shift=?
    UNION ALL
    SELECT at,id,'movimiento_efectivo',amount,reason,amount,0,NULL,NULL FROM cash_entries WHERE shift=?
  SQL
  SHIFT_FIELDS=%w[at folio tipo efectivo tarjeta tarjeta_tipo importe motivo].freeze
  SHIFT_FILTERS={"todos"=>"","mixto"=>" WHERE efectivo<>0 AND tarjeta<>0",
    "efectivo"=>" WHERE tipo<>'movimiento_efectivo' AND efectivo<>0 AND tarjeta=0",
    "tarjeta"=>" WHERE efectivo=0 AND tarjeta<>0","caja"=>" WHERE tipo='movimiento_efectivo'",
    "entrada"=>" WHERE tipo='movimiento_efectivo' AND efectivo>0","retiro"=>" WHERE tipo='movimiento_efectivo' AND efectivo<0",
    "cobros_efectivo"=>" WHERE tipo='venta' AND efectivo>0","reembolsos_efectivo"=>" WHERE tipo='devolucion' AND efectivo<0"}.freeze

  def shift_journal(id,params,offset,csv:nil)
    allow("gerencia","contabilidad")
    integer(offset,0,2_147_483_647)
    raise Invalid,"Para descargar el turno completo, omita el desplazamiento" if csv && !offset.zero?
    filter=SHIFT_FILTERS[params.fetch("pago","todos")]
    column=params.fetch("ordenar","at")
    direction=params.fetch("direccion","asc")
    raise Invalid,"Filtro de cobro desconocido" unless filter
    raise Invalid,"Orden del diario desconocido" unless (SHIFT_FIELDS+["referencia_terminal"]).include?(column) && %w[asc desc].include?(direction)
    sql="SELECT * FROM ("+SHIFT_DOCUMENTS+") diario"+filter
    order=" ORDER BY "+column+" "+direction.upcase+" NULLS LAST,folio,tipo"
    db.transaction(read_only:true) do
      shift=db.one("SELECT * FROM shifts WHERE id=? AND location=?",id,location)
      raise Invalid,"Turno no disponible en esta ubicación" unless shift
      args=[id,id,id]
      if csv
        fields=params["incluir_terminal"]=="1" ? SHIFT_FIELDS+["referencia_terminal"] : SHIFT_FIELDS
        csv<<fields
        loop do
          rows=db.rows(sql+order+" LIMIT 500 OFFSET ?",*args,offset)
          rows.each do |row|
            csv<<row.values_at(*fields).map { |v| v.is_a?(String) && v.match?(/\A[[:space:]]*[=+@-]/) ? "'"+v : v }
          end
          break if rows.size<500
          offset+=rows.size
        end
      else
        totals=db.one("SELECT COUNT(*) AS apuntes,COALESCE(SUM(efectivo),0) AS efectivo,COALESCE(SUM(tarjeta),0) AS tarjeta FROM ("+sql+") seleccion",*args)
        rows=db.rows(sql+order+" LIMIT 51 OFFSET ?",*args,offset)
        source_page(summary(shift),rows,offset).merge("seleccion"=>totals.transform_values(&:to_i))
      end
    end
  end

  def report_source(kind,id,offset)
    allow("gerencia","contabilidad","almacen")
    allow("gerencia","contabilidad") unless kind=="articulo"
    case kind
    when "devolucion"
      native_refund_detail(id) || (raise Invalid,"Devolución no disponible.")
    when "turno"
      shift_journal(id,{},offset)
    when "articulo"
      book=db.one(<<~SQL,location,location,id,location)
        SELECT b.id,b.title,b.code,b.isbn,s.quantity,
          (SELECT CAST(SUM(m.delta) AS BIGINT) FROM movements m WHERE m.book=b.id AND m.location=? AND m.source_kind='apertura') AS saldo_apertura
        FROM books b LEFT JOIN stock s ON s.book=b.id AND s.location=?
        WHERE b.id=? AND (s.book IS NOT NULL OR EXISTS (SELECT 1 FROM movements m WHERE m.book=b.id AND m.location=?))
      SQL
      raise Invalid,"Artículo no disponible en esta ubicación" unless book
      entries=inventory_journal(id,offset)
      source_page(book.merge("location"=>location),entries,offset)
    else
      raise Invalid,"Documento desconocido"
    end
  end

  def source_page(source,entries,offset)
    source.merge("movimientos"=>entries.first(50),"siguiente"=>entries.size>50 ? offset+50 : nil)
  end

end
