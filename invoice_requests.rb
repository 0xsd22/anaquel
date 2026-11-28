require_relative "fiscal/formas_ingreso"

module InvoiceRequests
  CARD_EVIDENCE="facturacion/solicitudes/comprobar-tarjeta".freeze
  ACTIONS=%w[facturacion/solicitudes facturacion/solicitudes/corregir facturacion/solicitudes/preparar facturacion/solicitudes/generar facturacion/solicitudes/comprobar-tarjeta].freeze
  RECEIVER_FIELDS=%w[rfc nombre cp regimen uso].freeze
  FINAL_INVOICE_STATES=%w[timbrado cancelado cancelacion_rechazada cancelacion_no_registrada].freeze
  PRINT_STATES=%w[timbrado cancelado cancelacion_solicitada cancelacion_en_proceso cancelacion_por_verificar cancelacion_rechazada cancelacion_no_registrada].freeze
  COMPACT_INVOICE_FIELDS=%w[folio venta total estado creada uuid].freeze

  def invoice_ticket(sale)
    db.transaction(read_only:true) do
      ticket=invoice_sale(sale)
      query=invoice_projection
      req=db.one(query+" WHERE r.sale=? AND r.location=?",sale,location)
      {"venta"=>ticket.fetch("id"),"total"=>ticket.fetch("total"),
       "solicitud"=>req && req.slice("folio","estado","creada","uuid")}
    end
  end

  def invoice_request_summary(folio)
    allow("gerencia","contabilidad","caja")
    raise Invalid,"Folio de solicitud inválido" unless folio.is_a?(String) && folio.bytesize.between?(1,100)
    query=invoice_projection
    condition=" WHERE r.id=? AND r.location=?"
    args=[folio,location]
    if role=="caja"
      condition+=" AND t.cashier=?"
      args<<operator
    end
    db.one(query+condition,*args) || raise(Invalid,"Solicitud de factura no disponible")
  end

  def invoice_request_detail(folio)
    allow("gerencia","contabilidad")
    db.transaction(read_only:true) do
      query=invoice_projection(detail:true)
      row=db.one(query+" WHERE r.id=? AND r.location=?",folio,location)
      raise Invalid,"Solicitud de factura no disponible" unless row
      available=row.fetch("documento_disponible")==1
      row.slice(*COMPACT_INVOICE_FIELDS).merge("receptor"=>row.slice(*RECEIVER_FIELDS),
        "comprobacion_tarjeta"=>invoice_card_evidence(row.fetch("folio"),row.fetch("venta"),row.fetch("total")),
        "revision"=>row.fetch("revision"),"preparacion_habilitada"=>ENV["ANAQUEL_FACTURA_ENSAYO"]=="1","documento_disponible"=>available,
        "acuse_disponible"=>available && !invoice_receipt_bytes(row).nil?,
        "generacion_habilitada"=>invoice_generation_enabled?(row),"impresion_disponible"=>available && PRINT_STATES.include?(row["estado"]) && invoice_uuid?(row["uuid"]))
    end
  end

  def invoice_request_xml(folio)
    row=invoice_artifact_record(folio)
    bytes=invoice_stamped_bytes(row)
    {bytes:bytes,uuid:row.fetch("uuid"),sha256:Digest::SHA256.hexdigest(bytes)}
  end

  def invoice_request_receipt(folio)
    row=invoice_artifact_record(folio,receipt:true)
    bytes=invoice_receipt_bytes(row)
    raise Invalid,"No hay un acuse de cancelación verificado para esta factura." unless bytes
    {bytes:bytes,uuid:row.fetch("uuid"),sha256:Digest::SHA256.hexdigest(bytes)}
  end

  def invoice_request_print(folio)
    row=invoice_artifact_record(folio,printable:true)
    bytes=invoice_stamped_bytes(row)
    require_relative "fiscal/impresion_solicitud"
    html=Fiscal::InvoicePrint.new(row,bytes).html
    {html:html,uuid:row.fetch("uuid"),sha256:Digest::SHA256.hexdigest(bytes)}
  end

  def list_invoice_requests(query,offset)
    allow("gerencia","contabilidad")
    raise Invalid,"Paginación inválida" unless offset.between?(0,2_147_483_647)
    word=query.fetch("q","").strip.downcase
    raise Invalid,"La búsqueda admite hasta 100 caracteres" if word.size>100
    conditions=[]
    args=[location]
    unless word.empty?
      pattern=word.gsub(/[!%_]/) { |c| "!"+c }+"%"
      conditions<<"(LOWER(folio) LIKE ? ESCAPE '!' OR LOWER(venta) LIKE ? ESCAPE '!' OR LOWER(uuid) LIKE ? ESCAPE '!')"
      args.concat([pattern,pattern,pattern])
    end
    state_filter=case query.fetch("estado","todas")
    when "todas" then nil
    when "pendientes" then "estado IN ('pendiente','revisar_pago')"
    when "en_proceso" then "estado NOT IN ('pendiente','revisar_pago') AND estado NOT IN ("+(["?"]*FINAL_INVOICE_STATES.size).join(",")+")"
    when "finalizadas" then "estado IN ("+(["?"]*FINAL_INVOICE_STATES.size).join(",")+")"
    else raise Invalid,"Estado de solicitud desconocido"
    end
    conditions<<state_filter if state_filter
    where=conditions.empty? ? "" : " WHERE "+conditions.join(" AND ")
    args.concat(FINAL_INVOICE_STATES) if %w[en_proceso finalizadas].include?(query["estado"])
    sort=query.fetch("ordenar","creada")
    direction=query.fetch("direccion",sort=="creada" ? "desc" : "asc")
    raise Invalid,"Orden de solicitudes desconocido" unless %w[folio venta total estado creada].include?(sort) && %w[asc desc].include?(direction)
    db.transaction(read_only:true) do
      sql="SELECT * FROM ("+invoice_projection+" WHERE r.location=?) solicitudes"+where+" ORDER BY "+sort+" "+direction.upcase+",folio ASC LIMIT 51 OFFSET ?"
      page=db.rows(sql,*args,offset)
      {"filas"=>page.first(50),"siguiente"=>page.size>50,"offset"=>offset}
    end
  end

  private

  def invoice_uuid?(value)
    value.is_a?(String) && value.match?(/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i)
  end

  def invoice_artifact_record(folio,printable:false,receipt:false)
    allow("gerencia","contabilidad")
    raise Invalid,"Folio de solicitud inválido" unless folio.is_a?(String) && folio.bytesize.between?(1,100)
    db.transaction(read_only:true) do
      raise Invalid,"El comprobante todavía no está disponible." unless invoice_fiscal_table?
      extra=printable ? ",i.state,r.sale,s.total,i.original_b64,i.xml_sha,"+RECEIVER_FIELDS.map{|key|"r."+key}.join(",") : ""
      extra+=",i.ack_b64" if receipt
      row=db.one(<<~SQL,folio,location)
        SELECT i.uuid,i.stamped_b64#{extra} FROM invoice_requests r JOIN sales s ON s.id=r.sale
        JOIN shifts t ON t.id=s.shift AND t.location=r.location JOIN invoice_request_documents p ON p.request_id=r.id
        JOIN fiscal_test_invoices i ON i.sale=s.id AND i.xml_sha=p.xml_sha WHERE r.id=? AND r.location=?
      SQL
      raise Invalid,"El comprobante todavía no está disponible." unless row && invoice_uuid?(row["uuid"]) && !row["stamped_b64"].to_s.empty?
      raise Invalid,"El estado fiscal todavía no permite imprimir." if printable && !PRINT_STATES.include?(row["state"])
      row
    end
  end

  def invoice_receipt_bytes(row)
    return if row["ack_b64"].to_s.empty?
    require_relative "fiscal/solucion_factible"
    bytes=Base64.strict_decode64(row["ack_b64"])
    bytes if Fiscal.cancellation_receipt_for?(bytes,row["uuid"])
  rescue ArgumentError
    nil
  end

  def invoice_stamped_bytes(row)
    Base64.strict_decode64(row.fetch("stamped_b64"))
  rescue ArgumentError
    raise Invalid,"El XML timbrado no se pudo leer."
  end

  def invoice_sale(sale)
    allow("caja","gerencia","contabilidad")
    raise Invalid,"Folio de ticket inválido" unless sale.is_a?(String) && sale.length.between?(1,100)
    row=db.one("SELECT s.id,s.total,t.cashier FROM sales s JOIN shifts t ON t.id=s.shift WHERE s.id=? AND t.location=?",sale,location)
    raise Invalid,"Ticket no disponible" unless row
    raise Forbidden if role=="caja" && row["cashier"]!=operator
    row
  end

  def invoice_fiscal_table?
    if db.postgres
      db.one("SELECT to_regclass('public.fiscal_test_invoices') IS NOT NULL AS ok").fetch("ok")
    else
      db.one("SELECT 1 FROM sqlite_master WHERE name='fiscal_test_invoices' AND type='table'")
    end
  end

  def invoice_projection(detail:false)
    exists=invoice_fiscal_table?
    fiscal=exists ? "COALESCE(f.state,'pendiente') AS estado,f.uuid" : "'pendiente' AS estado,CAST(NULL AS TEXT) AS uuid"
    fields="r.id AS folio,r.sale AS venta,s.total,r.created_at AS creada,"+fiscal
    if detail
      fields+=",COALESCE(v.revision,1) AS revision,"+RECEIVER_FIELDS.map { |field| "r."+field }.join(",")
      fields+=exists ? ",CASE WHEN f.stamped_b64 IS NOT NULL AND f.stamped_b64<>'' THEN 1 ELSE 0 END AS documento_disponible,f.ack_b64" : ",0 AS documento_disponible,NULL AS ack_b64"
    end
    query="SELECT "+fields+" FROM invoice_requests r JOIN sales s ON s.id=r.sale JOIN shifts t ON t.id=s.shift AND t.location=r.location"
    query+=" LEFT JOIN invoice_request_revisions v ON v.request_id=r.id" if detail
    if exists
      query+=" LEFT JOIN invoice_request_documents proof ON proof.request_id=r.id"
      query+=" LEFT JOIN fiscal_test_invoices f ON f.sale=r.sale AND f.xml_sha=proof.xml_sha"
    end
    query
  end

  # An old cached response can predate verification of the native request's XML.
  # Never return a UUID from that serialized response.
  def replay_invoice_response(action,body)
    return confirm_invoice_card(body,replay:true) if action==CARD_EVIDENCE
    return generate_invoice_request(body,replay:true) if action=="facturacion/solicitudes/generar"
    folio=if action=="facturacion/solicitudes"
      record=db.one("SELECT id FROM invoice_requests WHERE sale=? AND location=?",body.fetch("venta"),location)
      raise Invalid,"Solicitud de factura no disponible" unless record
      record.fetch("id")
    else
      body.fetch("folio")
    end
    if action=="facturacion/solicitudes/preparar" && !db.one("SELECT 1 FROM invoice_request_documents WHERE request_id=?",folio)
      return prepare_invoice_request(body)
    end
    invoice_request_summary(folio)
  end

  def invoice_receiver(raw)
    raise Invalid,"Los datos del receptor están incompletos" unless raw.is_a?(Hash) && raw.keys.sort==RECEIVER_FIELDS.sort
    receiver={}
    RECEIVER_FIELDS.each do |field|
      text=raw[field]
      raise Invalid,"Revise los datos del receptor" unless text.is_a?(String) && !text.match?(/[[:cntrl:]]/)
      receiver[field]=text.strip
    end
    receiver["rfc"]=receiver["rfc"].upcase
    receiver["uso"]=receiver["uso"].upcase
    raise Invalid,"Revise el RFC del receptor" unless receiver["rfc"].match?(/\A[A-ZÑ&]{3,4}[0-9]{6}[A-Z0-9]{3}\z/)
    raise Invalid,"Indique el nombre fiscal del receptor" unless receiver["nombre"].length.between?(1,240)
    raise Invalid,"El código postal debe tener cinco dígitos" unless receiver["cp"].match?(/\A[0-9]{5}\z/)
    raise Invalid,"El régimen debe tener tres dígitos" unless receiver["regimen"].match?(/\A[0-9]{3}\z/)
    raise Invalid,"Revise el uso CFDI" unless receiver["uso"].match?(/\A[A-Z]{1,2}[0-9]{2}\z/)
    receiver
  end

  # The request and sale locks serialize staff review against global reservation and XML preparation.
  # A worker may already hold the invoice row while claiming its first send.
  def invoice_card_evidence(folio,sale,total,lock:false)
    saved=db.one(<<~SQL,folio,sale)
      SELECT e.tarjeta_tipo,e.referencia_terminal,e.actor,e.at,p.amount AS importe_tarjeta
      FROM invoice_request_card_evidence e JOIN invoice_requests r ON r.id=e.request_id
      JOIN payments p ON p.sale=r.sale AND p.method='tarjeta' WHERE r.id=? AND r.sale=?
    SQL
    return saved if saved
    return unless Fiscal::IncomePayments.predominant(db,sale,total).include?(nil)
    return if db.one("SELECT 1 FROM fiscal_test_global_sales WHERE sale=?",sale)
    if invoice_fiscal_table?
      original=db.one("SELECT * FROM fiscal_test_invoices WHERE sale=?"+(lock ? db.lock : ""),sale)
      if original
        require_relative "fiscal/worker"
        return unless %w[preparado revisar_pago].include?(original["state"]) && !Fiscal::Worker.issue_evidence?(db,original) &&
          db.one("SELECT 1 FROM invoice_request_documents WHERE request_id=? AND xml_sha=?",folio,original.fetch("xml_sha"))
      end
    end
    card=db.one(<<~SQL,sale)
      SELECT p.amount AS importe_tarjeta,r.referencia AS referencia_terminal FROM payments p
      LEFT JOIN sale_terminal_refs r ON r.sale=p.sale AND r.method=p.method WHERE p.sale=? AND p.method='tarjeta'
    SQL
    card.merge("tarjeta_tipo"=>nil,"actor"=>nil,"at"=>nil)
  rescue Fiscal::IncomePayments::Invalid
    nil
  end

  def confirm_invoice_card(body,replay:false)
    unless body.keys.sort==%w[folio referencia_terminal tarjeta_tipo] && %w[debito credito].include?(body["tarjeta_tipo"])
      raise Invalid,"Indique débito o crédito y el folio del voucher."
    end
    reference=validate_terminal_reference(body.fetch("referencia_terminal"))
    request=locked_invoice_request(body.fetch("folio"))
    sale=request.fetch("sale")
    total=db.one("SELECT total FROM sales WHERE id=?"+db.lock,sale).fetch("total")
    evidence=invoice_card_evidence(request.fetch("id"),sale,total,lock:true)
    raise Invalid,"Este ticket no admite una comprobación de tarjeta." unless evidence
    if evidence["referencia_terminal"] && reference!=evidence.fetch("referencia_terminal")
      raise Invalid,"El folio difiere del voucher registrado."
    end
    if evidence["tarjeta_tipo"]
      raise Invalid,"Ya se comprobó otro tipo de tarjeta para esta solicitud." unless evidence.fetch("tarjeta_tipo")==body.fetch("tarjeta_tipo")
    else
      raise Invalid,"La solicitud ya no conserva la comprobación de tarjeta." if replay
      db.rows("INSERT INTO invoice_request_card_evidence(request_id,tarjeta_tipo,referencia_terminal,actor,at) VALUES(?,?,?,?,?)",
        request.fetch("id"),body.fetch("tarjeta_tipo"),reference,operator,now)
    end
    invoice_request_summary(request.fetch("id"))
  end

  def correct_invoice_request(body)
    allow("gerencia","contabilidad")
    raise Invalid,"Revise los campos de la corrección" unless body.keys.sort==%w[folio receptor revision]
    expected=integer(body.fetch("revision"),1)
    receiver=invoice_receiver(body["receptor"])
    row=db.one("SELECT id,sale FROM invoice_requests WHERE id=? AND location=?"+db.lock,body.fetch("folio"),location)
    raise Invalid,"Solicitud de factura no disponible" unless row
    db.one("SELECT id FROM sales WHERE id=?"+db.lock,row.fetch("sale"))
    if db.one("SELECT 1 FROM invoice_request_documents WHERE request_id=?",row.fetch("id"))
      raise Invalid,"La solicitud ya tiene un XML registrado y sus datos fiscales están cerrados"
    end
    current=db.one("SELECT revision FROM invoice_request_revisions WHERE request_id=?",row.fetch("id"))
    raise Invalid,"La solicitud cambió. Actualice los datos antes de corregir." unless expected==(current ? current.fetch("revision") : 1)
    db.rows("UPDATE invoice_requests SET rfc=?,nombre=?,cp=?,regimen=?,uso=? WHERE id=?",*receiver.values_at(*RECEIVER_FIELDS),row.fetch("id"))
    db.rows(<<~SQL,row.fetch("id"),expected+1)
      INSERT INTO invoice_request_revisions(request_id,revision) VALUES(?,?)
      ON CONFLICT(request_id) DO UPDATE SET revision=excluded.revision
    SQL
    invoice_request_summary(row.fetch("id"))
  end

  def create_invoice_request(body)
    sale=body.fetch("venta")
    raise Invalid,"Revise los campos de la solicitud" unless body.keys.sort==%w[receptor venta]
    receiver=invoice_receiver(body["receptor"])
    db.one("SELECT id FROM sales WHERE id=?"+db.lock,sale)
    if db.one("SELECT 1 FROM fiscal_test_global_sales WHERE sale=?",sale)
      raise Invalid,"El ticket ya está incluido en una factura global de ensayo."
    end
    db.rows(<<~SQL,SecureRandom.uuid,sale,location,now,operator,*receiver.values_at(*RECEIVER_FIELDS))
      INSERT INTO invoice_requests(id,sale,location,created_at,created_by,rfc,nombre,cp,regimen,uso)
      VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(sale) DO NOTHING
    SQL
    row=db.one("SELECT * FROM invoice_requests WHERE sale=? AND location=?",sale,location)
    raise Invalid,"El ticket ya tiene una solicitud con datos distintos" unless row && row.slice(*RECEIVER_FIELDS)==receiver
    invoice_request_summary(row.fetch("id"))
  end
end
