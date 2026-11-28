module ReportOrder
  FIELDS={
    "caja"=>%w[cajero apertura esperado contado terminal_reportado terminal_diferencia],
    "ventas"=>%w[at tipo medio centavos documento referencia_terminal],"margen"=>%w[at titulo unidades precio_unitario costo_unitario margen_centavos],
    "saldos_negativos"=>%w[titulo codigo unidades saldo_apertura variacion_desde_apertura],"valoracion"=>%w[titulo unidades valor_centavos],
    "rotacion"=>%w[titulo stock_inicial recibido venta_neta stock_actual proporcion_vendida apertura_en_periodo],
    "antiguedad"=>%w[titulo unidades hasta_30 dias_31_a_90 mas_de_90 edad_desconocida]
  }.freeze

  def report_order(name,params,fallback)
    TableOrder.sql(params,FIELDS.fetch(name).to_h{|k|[k,k=="titulo" ? "anaquel_buscar(titulo)" : k]},fallback)
  end

  def shifts_by_order(params,dates,limit,offset)
    order=report_order("caja",params,"opened,id")
    db.rows(<<~SQL,location,*dates,limit,offset)
      SELECT * FROM (
        SELECT s.*,s.cashier AS cajero,s.opened AS apertura,s.counted AS contado,
          t.reportado AS terminal_reportado,t.diferencia AS terminal_diferencia,s.opening
          +coalesce((SELECT sum(p.amount) FROM sales v JOIN payments p ON p.sale=v.id WHERE v.shift=s.id AND p.method='efectivo'),0)
          -coalesce((SELECT sum(p.amount) FROM refunds r JOIN refund_payments p ON p.refund=r.id WHERE r.shift=s.id AND p.method='efectivo'),0)
          +coalesce((SELECT sum(amount) FROM cash_entries e WHERE e.shift=s.id),0) AS esperado
        FROM shifts s LEFT JOIN shift_terminal_batches t ON t.shift=s.id WHERE s.location=? AND s.opened>=? AND s.opened<?
      ) shifts_sorted ORDER BY #{order} LIMIT ? OFFSET ?
    SQL
  end
end
