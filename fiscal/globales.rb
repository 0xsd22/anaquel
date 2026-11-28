module FiscalGlobalBatches
  PREPARE="facturacion/global/ensayos/preparar"
  MAX_TICKETS=200
  FORMAS={"01"=>"efectivo_centavos","04"=>"credito_centavos","28"=>"debito_centavos"}.freeze
  HEADER=<<~SQL.freeze
    SELECT g.id,g.location AS sucursal,g.day AS dia,g.forma_pago,g.reference AS referencia,
           g.operator AS operador,g.at AS fecha,g.total AS total_centavos,g.state AS estado,g.uuid,
           (SELECT COUNT(*) FROM fiscal_test_global_sales gs WHERE gs.global_id=g.id) AS cantidad_tickets,
           CASE WHEN length(g.original_b64)>0 THEN 1 ELSE 0 END AS con_original,
           CASE WHEN length(g.stamped_b64)>0 AND g.uuid IS NOT NULL THEN 1 ELSE 0 END AS con_timbre
    FROM fiscal_test_globals g
  SQL

  def global_invoice_batches(query,offset=0)
    allow("contabilidad","gerencia")
    day=global_review_day(query["dia"]).iso8601
    integer(offset)
    db.transaction(read_only:true) do
      rows=db.rows(HEADER+" WHERE g.location=? AND g.day=? ORDER BY g.at DESC,g.id ASC LIMIT 51 OFFSET ?",location,day,offset)
      {"dia"=>day,"sucursal"=>location,"generacion_habilitada"=>global_signing_configured?,"offset"=>offset,
       "filas"=>rows.first(50).map{|r|global_batch_summary(r)},"siguiente"=>(offset+50 if rows.size>50)}
    end
  end

  def global_invoice_detail(id)
    allow("contabilidad","gerencia")
    db.transaction(read_only:true) do
      batch=global_batch_record(id)
      tickets=db.rows(<<~SQL,id,location)
        SELECT gs.sale AS venta,gs.total AS total_centavos,gs.efectivo AS efectivo_centavos,
               gs.debito AS debito_centavos,gs.credito AS credito_centavos
        FROM fiscal_test_global_sales gs JOIN sales s ON s.id=gs.sale
        JOIN shifts t ON t.id=s.shift WHERE gs.global_id=? AND t.location=? ORDER BY gs.sale
      SQL
      unless tickets.size==batch.fetch("cantidad_tickets") && tickets.sum{|r|r.fetch("total_centavos")}==batch.fetch("total_centavos")
        raise Invalid,"Los tickets de la factura global no coinciden con la cantidad o el importe registrados."
      end
      batch.merge("tickets"=>tickets)
    end
  end

  def global_invoice_xml(id,stamped:false)
    allow("contabilidad","gerencia")
    db.transaction(read_only:true) do
      global_batch_record(id)
      require_relative "cola"
      worker=Fiscal::GlobalWorker.new(db)
      begin
        stamped ? worker.verified_stamped_bytes(id) : worker.verified_original_bytes(id)
      rescue Fiscal::ContractError
        raise Invalid,"No se pudo comprobar el XML solicitado de la factura global."
      end
    end
  end

  def authorize_global_preparation!
    allow("contabilidad","gerencia")
    raise Forbidden unless ENV["ANAQUEL_FACTURA_ENSAYO"]=="1"
  end

  private

  def global_signing_configured?
    return false unless ENV["ANAQUEL_FACTURA_ENSAYO"]=="1"
    require_relative "firma_ensayo"
    Fiscal::SandboxSigner.configured?
  end

  def global_batch_summary(row)
    original=row.delete("con_original")==1
    stamped=row.delete("con_timbre")==1 && invoice_uuid?(row["uuid"]) && %w[timbrado cancelado].include?(row["estado"])
    row.merge("original_disponible"=>original,"timbrado_disponible"=>stamped)
  end

  def global_batch_record(id)
    raise Invalid,"Folio de factura global no disponible." unless invoice_uuid?(id)
    row=db.one(HEADER+" WHERE g.location=? AND g.id=?",location,id)
    raise Invalid,"Factura global no disponible." unless row
    global_batch_summary(row)
  end

  def prepare_global_invoice_batch(body)
    authorize_global_preparation!
    unless body.keys.sort==%w[dia forma_pago referencia tickets] && FORMAS.key?(body["forma_pago"])
      raise Invalid,"Indique el día, los tickets, la forma de pago y la referencia."
    end
    day=global_review_day(body["dia"])
    reference=fiscal_text(body["referencia"],120,"Indique una referencia de hasta 120 caracteres.")
    ids=body["tickets"]
    unless ids.is_a?(Array) && ids.size.between?(1,MAX_TICKETS) && ids.all?{|id|invoice_uuid?(id)} && ids.uniq.size==ids.size
      raise Invalid,"Seleccione de 1 a #{MAX_TICKETS} tickets distintos."
    end
    ids=ids.sort
    sale_markers=Array.new(ids.size,"?").join(",")
    # Individual invoicing and native refunds take the same sale lock. Inspect
    # the current receipts only AFTER acquiring the entire ordered set.
    locked=db.rows("SELECT s.id FROM sales s JOIN shifts t ON t.id=s.shift WHERE t.location=? AND s.id IN ("+
      sale_markers+") ORDER BY s.id"+(db.postgres ? " FOR UPDATE OF s" : ""),location,*ids)
    raise Invalid,"Uno o más tickets no están disponibles." unless locked.size==ids.size
    sql,args=global_review_sql(day,global_review_tables,"folio","asc",sales:ids)
    reviewed=db.rows(sql,*args).map{|row|global_review_row(row)}
    unless reviewed.size==ids.size && reviewed.all?{|row|row.fetch("grupo")=="candidatos"}
      raise Invalid,"La selección cambió. Revise el día, los turnos, las devoluciones y las facturas de los tickets."
    end
    form=body.fetch("forma_pago")
    highest=reviewed.map{|row|row.fetch("total_centavos")}.max
    eligible=reviewed.any? do |row|
      row.fetch("total_centavos")==highest && row.fetch(FORMAS.fetch(form))==row.values_at(*FORMAS.values).max
    end
    raise Invalid,"Elija una forma de pago predominante en un ticket de mayor importe." unless eligible
    raise Invalid,"La firma de ensayo no está configurada." unless global_signing_configured?
    lines=global_batch_lines(ids,sale_markers)
    tickets=reviewed.map do |row|
      id=row.fetch("venta")
      entries=lines.fetch(id,[])
      unless entries.any? && entries.sum{|l|l.fetch(:total_centavos)}==row.fetch("total_centavos")
        raise Invalid,"El importe del ticket difiere de sus partidas fiscales."
      end
      {id:id,total_centavos:row.fetch("total_centavos"),lines:entries}
    end
    id=SecureRandom.uuid
    bytes=global_signed_bytes(id,day,form,tickets)
    raise Invalid,"El comprobante global excede el límite del ensayo." unless bytes.is_a?(String) && bytes.bytesize.between?(1,InvoiceRequestProcessing::XML_BYTES_LIMIT)
    total=tickets.sum{|t|t.fetch(:total_centavos)}
    args=[id,location,day.iso8601,form,reference,operator,now,total,Digest::SHA256.hexdigest(bytes),Base64.strict_encode64(bytes)]
    db.rows(<<~SQL,*args)
      INSERT INTO fiscal_test_globals(id,location,day,forma_pago,reference,operator,at,total,xml_sha,original_b64,state)
      VALUES(?,?,?,?,?,?,?,?,?,?,'preparado')
    SQL
    reviewed.each do |row|
      amounts=row.values_at("total_centavos","efectivo_centavos","debito_centavos","credito_centavos")
      attached=db.one(<<~SQL,row.fetch("venta"),id,*amounts)
        INSERT INTO fiscal_test_global_sales(sale,global_id,total,efectivo,debito,credito) VALUES(?,?,?,?,?,?)
        ON CONFLICT(sale) DO NOTHING RETURNING sale
      SQL
      raise Invalid,"El ticket ya está reservado por otra factura global." unless attached
    end
    enqueue_global_batch(id)
    global_batch_record(id)
  end

  def global_batch_lines(ids,markers)
    if db.postgres
      db.rows(<<~SQL,location,*ids)
        SELECT st.book FROM stock st WHERE st.location=? AND EXISTS (
          SELECT 1 FROM sale_lines l WHERE l.book=st.book AND l.sale IN (#{markers})
        ) ORDER BY st.book COLLATE "C" FOR SHARE OF st
      SQL
    end
    rows=db.rows(<<~SQL,location,location,*ids)
      SELECT l.sale,l.book,l.code,l.price,l.quantity,d.list_price,st.book AS local_book,
             v.state,v.vat,v.product_code,v.unit_code,v.unit_label
      FROM sale_lines l LEFT JOIN sale_discounts d ON d.sale=l.sale AND d.book=l.book
      LEFT JOIN stock st ON st.book=l.book AND st.location=?
      LEFT JOIN fiscal_product_reviews v ON v.book=l.book AND v.location=?
        AND v.revision=(SELECT MAX(r.revision) FROM fiscal_product_reviews r WHERE r.location=v.location AND r.book=v.book)
      WHERE l.sale IN (#{markers}) ORDER BY l.sale,l.book
    SQL
    rows.each_with_object({}) do |row,result|
      id=row.fetch("book")
      if !row["local_book"] || row["state"]!="aprobada"
        raise FiscalProductUnmapped.new(id,"Apruebe la clasificación fiscal de #{row.fetch('code')}.")
      end
      begin
        mapping=validated_fiscal_mapping(fiscal_review_mapping(row))
      rescue Invalid
        raise FiscalProductUnmapped.new(id,"Revise la clasificación fiscal de #{row.fetch('code')}.")
      end
      price,quantity=row.values_at("price","quantity")
      raise Invalid,"El ensayo global requiere importes positivos en cada partida." unless price.positive? && quantity.positive?
      list=row["list_price"] || price
      raise Invalid,"Revise el precio de lista del descuento guardado." if list<price
      (result[row.fetch("sale")]||=[])<<{total_centavos:price*quantity,lista_centavos:list*quantity,iva:mapping.fetch("iva")}
    end
  end

  def global_signed_bytes(id,day,form,tickets)
    require_relative "generar_global"
    signer=Fiscal::SandboxSigner.from_env
    document=Fiscal::GlobalGenerator.new(issuer:signer.issuer,issued_at:Time.now.getlocal).build(
      id:id,day:day,forma_pago:form,tickets:tickets)
    signer.seal_global(document)
  rescue Fiscal::GlobalGenerator::Invalid,Fiscal::SandboxSigner::Invalid=>error
    raise Invalid,error.message
  end

  def enqueue_global_batch(id)
    require_relative "cola"
    worker=Fiscal::GlobalWorker.new(db)
    worker.verified_original_bytes(id)
    Fiscal::GlobalQueue.new(db,worker).enqueue_in_transaction(id)
  rescue Fiscal::ContractError=>error
    raise Invalid,error.message
  end
end
