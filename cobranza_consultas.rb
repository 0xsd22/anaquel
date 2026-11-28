module CashierReceiptLookup
  RECEIPT_SOURCES={
    "venta"=>%w[sales total payments sale sale_terminal_refs],
    "devolucion"=>%w[refunds amount refund_payments refund refund_terminal_refs]
  }.freeze
  RECEIPT_PAGE_SIZE=25
  RECEIPT_ORDER={"at"=>"rtrim(at,'Z')","tipo"=>"tipo","total_centavos"=>"total_centavos",
    "tarjeta_centavos"=>"tarjeta_centavos","referencia_terminal"=>"referencia_terminal"}.freeze

  def cashier_receipts(query,offset=0)
    allow("caja","gerencia")
    integer(offset,0,2_147_483_647)
    raise Invalid,"Filtro de comprobantes desconocido." unless (query.keys-%w[dia tipo voucher importe_centavos campo offset ordenar direccion]).empty?
    day=global_review_day(query.fetch("dia",Time.now.getlocal.strftime("%F")))
    kind=query.fetch("tipo","todos")
    raise Invalid,"Tipo de comprobante desconocido." unless kind=="todos" || RECEIPT_SOURCES.key?(kind)
    field=query.fetch("campo","total")
    raise Invalid,"Campo de importe desconocido." unless %w[total tarjeta].include?(field)
    if query.key?("voucher")
      value=query.fetch("voucher")
      raise Invalid,"Folio de terminal inválido." unless value.is_a?(String)
      voucher=validate_terminal_reference(value.strip)
    end
    amount=query["importe_centavos"]
    if query.key?("importe_centavos")
      raise Invalid,"Indique un importe positivo en centavos." unless amount.is_a?(String) && amount.match?(/\A[0-9]{1,10}\z/)
      amount=integer(amount.to_i,1,1_999_999_998)
    end
    kinds=kind=="todos" ? RECEIPT_SOURCES.keys : [kind]
    bounds=global_day_bounds(day)
    source=kinds.map{|selected|cashier_receipt_source(selected)}.join(" UNION ALL ")
    args=kinds.flat_map{[operator,location,*bounds]}
    terms=[]
    terms<<"referencia_terminal IS NOT NULL" if voucher
    if amount
      terms<<(field=="total" ? "total_centavos=?" : "tarjeta_centavos=?")
      args<<amount
    end
    from=" FROM ("+source+") comprobantes"+(terms.empty? ? "" : " WHERE "+terms.join(" AND "))
    order=TableOrder.sql(query,RECEIPT_ORDER,"rtrim(at,'Z') DESC,folio DESC,tipo DESC")
    sql="SELECT *"+from+" ORDER BY "+order
    db.transaction(read_only:true) do
      if voucher
        # SQLite's lower() folds ASCII only. Compare scoped, confirmed card
        # references literally in Ruby so Unicode and punctuation agree on both engines.
        total=0
        rows=[]
        db.each_export_batch(sql,args) do |batch|
          batch.each do |r|
            next unless voucher.casecmp?(r.fetch("referencia_terminal"))
            rows<<r if total>=offset && rows.size<RECEIPT_PAGE_SIZE
            total+=1
          end
        end
      else
        total=db.one("SELECT count(*) AS n"+from,*args).fetch("n").to_i
        rows=db.rows(sql+" LIMIT ? OFFSET ?",*args,RECEIPT_PAGE_SIZE,offset)
      end
      next_offset=offset+rows.length
      {"dia"=>day.iso8601,"total"=>total,"offset"=>offset,"siguiente"=>(next_offset if next_offset<total),"filas"=>rows}
    end
  end

  private def cashier_receipt_source(kind)
    table,amount,payments,document,refs=RECEIPT_SOURCES.fetch(kind)
    <<~SQL
      SELECT d.id AS folio,'#{kind}' AS tipo,d.at,d.#{amount} AS total_centavos,
        COALESCE(c.amount,0) AS efectivo_centavos,COALESCE(p.amount,0) AS tarjeta_centavos,v.referencia AS referencia_terminal
      FROM #{table} d JOIN shifts t ON t.id=d.shift
      LEFT JOIN #{payments} c ON c.#{document}=d.id AND c.method='efectivo'
      LEFT JOIN #{payments} p ON p.#{document}=d.id AND p.method='tarjeta'
      LEFT JOIN #{refs} v ON v.#{document}=d.id AND v.method=p.method AND p.amount>0
      WHERE t.cashier=? AND t.location=? AND d.at>=? AND d.at<?
    SQL
  end
end
