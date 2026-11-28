require_relative "db"
require_relative "invoice_requests"
require_relative "fiscal/clasificaciones"
require_relative "fiscal/calendario_global"
require_relative "fiscal/revision_global"
require_relative "fiscal/globales"
require_relative "fiscal/lectura_notas_credito"
require_relative "invoice_request_processing"
require_relative "table_order"
require_relative "isbn"
require "time"
require "securerandom"
require "digest"
require_relative "inventory"
require_relative "inventory_ownership"
require_relative "supplier_imports"
require_relative "supplier_orders"
require_relative "reports"
require_relative "cobranza_consultas"
require_relative "ventas_articulos"
require_relative "sales_comparisons"
require_relative "historia"
require_relative "historial_cobertura"
require_relative "archived_return_reviews"
require_relative "panel_documentos"
require_relative "stock_commitments"
require_relative "consignaciones_importadas"
require_relative "purchasing"
require_relative "pricing"
require_relative "book_bibliography"

ENV["TZ"] = ENV.fetch("ANAQUEL_ZONA","America/Mexico_City")

class Invalid < StandardError; end
class DuplicateSupplierReceipt < Invalid
  attr_reader :receipt
  def initialize(receipt)
    @receipt=receipt
    super("Ya se recibió una entrega de este proveedor con esa referencia")
  end
end
class ReceiptUnavailable < Invalid
  attr_reader :code
  def initialize(code,message)
    @code=code
    super(message)
  end
end
class CatalogCostChanged < Invalid
  def initialize
    super("El costo cambió. Actualice la ficha antes de confirmar.")
  end
end
class SaleStockConflict < Invalid
  attr_reader :details
  def initialize(book,requested,physical,reserved)
    @details={
      "articulo"=>book.fetch("id"), "codigo"=>book.fetch("code"), "titulo"=>book.fetch("title"),
      "solicitadas"=>requested, "fisicas"=>physical, "disponibles"=>[physical.to_i-reserved,0].max
    }
    super(physical.to_i<requested ? "Existencias insuficientes" : "Hay ejemplares apartados")
  end
end
class FiscalProductUnmapped < Invalid
  attr_reader :article
  def initialize(article,message)
    @article=article
    super(message)
  end
end
class ReorderChanged < Invalid
  attr_reader :suggestions
  def initialize(suggestions)
    @suggestions=suggestions
    super("Las sugerencias cambiaron. Revise el borrador actualizado.")
  end
end
class PurchaseReorderChanged < Invalid
  attr_reader :review
  def initialize(review)
    @review=review
    super("La reposición cambió desde la última revisión. Confirme las cantidades antes de emitir el pedido.")
  end
end
class StockCountChanged < Invalid
  attr_reader :cambios
  def initialize(cambios)
    @cambios=cambios
    super("Hubo movimientos de inventario. Vuelva a contar los artículos indicados.")
  end
end
class ShiftChanged < Invalid
  def initialize
    super("El turno cambió. Actualice el arqueo y vuelva a confirmar el cierre.")
  end
end
class Forbidden < StandardError; end
class Store
  include FiscalGlobalCalendar
  include FiscalGlobalBatches
  include FiscalGlobalDailyReview
  include FiscalProductReviews
  include InvoiceRequests
  include RefundCreditNotes
  include InvoiceRequestProcessing
  include BookBibliography
  include CatalogFacets
  include SupplierOrders
  include SupplierImports
  include InventoryOwnership
  include StockOperations
  include Reports
  include CashierReceiptLookup
  include ArticleSales
  include SalesComparisons
  include ArchivedReturnReviews
  include HistoricalReporting
  include HistoricalInvoiceCoverage
  include DocumentPanels
  include StockCommitments
  include ImportedConsignments
  include Purchasing
  include Pricing
  attr_reader :db, :operator, :role, :location, :agent_key_id
  def initialize(db, actor)
    @db = db
    @operator, @role, @location = actor.values_at("operator","role","location")
    @agent_key_id=actor.fetch("clave_id") if actor["agente"]
    raise Forbidden unless [operator, role, location].all? { |v| v.is_a?(String) && !v.empty? }
  end
  def allow(*roles)
    raise Forbidden unless roles.include?(role)
  end
  def integer(value, min=0, max=999_999_999)
    raise Invalid, "Cantidad fuera de rango" unless value.is_a?(Integer) && value.between?(min,max)
    value
  end
  def now
    Time.now.utc.iso8601(6)
  end

  def check_agent_write!
    return unless @agent_key_id
    raise Forbidden unless db.one("SELECT id FROM agent_keys WHERE id=? AND revocada IS NULL AND alcance='lectura_escritura' AND operator=? AND role=? AND location=?"+db.lock,@agent_key_id,operator,role,location)
  end

  def audit_agent_write(action,source)
    return unless @agent_key_id
    db.rows("INSERT INTO agent_write_audit(id,key_id,action,source,at) VALUES(?,?,?,?,?) ON CONFLICT(key_id,action,source) DO NOTHING",SecureRandom.uuid,@agent_key_id,action,source,now)
  end
  def current_shift(lock=false)
    db.one("SELECT * FROM shifts WHERE cashier=? AND location=? AND closed IS NULL" + (lock ? db.lock : ""),operator,location)
  end
  def catalog(term,offset=0,saldo:nil,orden:nil,filtros:{})
    allow("caja","gerencia","almacen","contabilidad","compras_agente")
    prefer=filtros.fetch("preferir_codigo","0")
    raise Invalid,"Preferencia de código desconocida" unless %w[0 1].include?(prefer)
    at=now
    if filtros["ordenar"] || filtros["direccion"]
      allow("gerencia","almacen")
      selection,args,=catalog_selection(term,saldo,orden=="existencias" ? "titulo" : orden,filtros,at,prefer_code:prefer=="1")
      results=sorted_inventory_page(selection,args,filtros,at,offset)
    else
      selection,args,sort=catalog_selection(term,saldo,orden,filtros,at,prefer_code:prefer=="1")
      page=selection+" ORDER BY "+sort+" LIMIT 50 OFFSET ?"
      args<<offset
      results=db.rows(<<~SQL,*args,at,location)
        WITH page AS (#{page})
        SELECT b.*,COALESCE(s.quantity,0) AS physical_quantity,
          COALESCE(s.quantity,0)-COALESCE((SELECT SUM(l.quantity) FROM hold_lines l JOIN customer_holds h ON h.id=l.hold_id
          WHERE l.book=b.id AND h.location=s.location AND h.state='activo' AND h.expires_at>?),0) AS quantity
        FROM page b LEFT JOIN stock s ON s.book=b.id AND s.location=?
        ORDER BY #{sort}
      SQL
    end
    results.each do |r|
      r.delete("stock_rank")
      r["quantity"]=r["quantity"].to_i;r["scan_match"]=r["scan_match"].to_i.positive?
      r["scan_isbn"]=BookISBN.ean13(r["isbn"])
    end
    attach_ownership(results) if orden=="existencias" || saldo || filtros["ordenar"] || filtros["articulo"]
    attach_book_facets(results)
    apply_discounts(results,at)
    attach_open_price(results,at)
    results.each { |r| r.delete("cost") } unless %w[gerencia contabilidad].include?(role)
    results
  end

  def catalog_product(id,count:false)
    allow("almacen","gerencia") if count
    db.transaction(read_only:true) do
      product=catalog("",0,filtros:{"articulo"=>id}).first unless id.to_s.empty?
      raise Invalid,"Producto no encontrado" unless product
      product["revision_movimientos"]=physical_movement_revisions([id]).fetch(id,0) if count
      balance=db.one("SELECT b.price,b.cost FROM stock s JOIN books b ON b.id=s.book WHERE s.book=? AND s.location=?",id,location)
      total=lambda do |units,field|
        next nil unless balance
        units=[units.to_i,0].max
        next "0" if units.zero?
        (units*balance[field].to_i).to_s unless balance[field].nil?
      end
      physical=product.fetch("physical_quantity")
      valuation={
        "valor_lista_centavos"=>total.call(physical,"price"),
        "valor_disponible_lista_centavos"=>total.call(product.fetch("quantity"),"price")
      }
      valuation["valor_costo_centavos"]=total.call(physical,"cost") if %w[gerencia almacen contabilidad].include?(role)
      product.merge("ubicacion"=>location,"existencia_registrada"=>!balance.nil?,"valoracion"=>valuation)
    end
  end

  def write(action,key,body)
    raise Invalid, "Falta la clave de reintento" unless key.to_s.match?(/\A[a-zA-Z0-9_-]{12,100}\z/)
    key="a:"+@agent_key_id+":"+Digest::SHA256.hexdigest(key) if @agent_key_id
    allow("almacen","gerencia","compras_agente") if action=="compras/borradores"
    allow("almacen","gerencia") if %w[compras/recepciones compras/pedidos].include?(action)
    authorize_supplier_order_return!(body) if action=="proveedores/pedidos/devolver"
    physical_count = action=="inventario/documentos" && body["kind"]=="conteo"
    allow("almacen","gerencia") if physical_count
    register_payment = %w[ventas apartados/entregar devoluciones turnos/efectivo].include?(action)
    allow("caja","gerencia") if register_payment
    digest = Digest::SHA256.hexdigest(JSON.generate([action,body]))
    if action==Pricing::COST_ACTION
      allow("gerencia","contabilidad")
      digest=Digest::SHA256.hexdigest(JSON.generate([location,action,body]))
    end
    if action==Pricing::OPEN_PRICE_ACTION
      allow("gerencia")
      digest=Digest::SHA256.hexdigest(JSON.generate([location,action,body]))
    end
    if action==FiscalGlobalBatches::PREPARE
      authorize_global_preparation!
      digest=Digest::SHA256.hexdigest(JSON.generate([location,action,body]))
    end
    if action==FiscalProductReviews::ACTION
      allow("contabilidad","gerencia")
      digest=Digest::SHA256.hexdigest(JSON.generate([location,action,body]))
    end
    if action=="consignaciones/importadas/revision"
      allow("almacen","gerencia","contabilidad")
      digest=Digest::SHA256.hexdigest(JSON.generate([location,action,body]))
    end
    if %w[proveedores/pedidos/devolver inventario/propiedad/revisar inventario/importaciones/confirmar inventario/importaciones/guardar-revision inventario/devoluciones/escanear].include?(action)
      allow("almacen","gerencia")
      digest=Digest::SHA256.hexdigest(JSON.generate([location,action,body]))
      allow("gerencia") if body["filas"].is_a?(Array) && body["filas"].any? { |row| row.is_a?(Hash) && !row["alta"].nil? }
    end
    db.transaction do
      check_agent_write!
      archived_review=[ArchivedReturnReviews::CREATE_ARCHIVED_REVIEW,ArchivedReturnReviews::RESOLVE_ARCHIVED_REVIEW].include?(action)
      if archived_review
        authorize_archived_review!(action,body)
        canonical=action==ArchivedReturnReviews::CREATE_ARCHIVED_REVIEW ? body.merge("folio"=>archived_folio(body["folio"])) : body
        digest=Digest::SHA256.hexdigest(JSON.generate([location,action,canonical]))
      end
      if %w[facturacion/notas-credito/preparar facturacion/notas-credito/generar].include?(action)
        authorize_credit_preparation!(body["devolucion"])
        digest=Digest::SHA256.hexdigest(JSON.generate([location,action,body]))
      end
      if InvoiceRequests::ACTIONS.include?(action)
        if action=="facturacion/solicitudes"
          invoice_sale(body["venta"])
        else
          allow("gerencia","contabilidad")
          authorize_invoice_preparation! if action=="facturacion/solicitudes/preparar"
          authorize_invoice_generation! if action=="facturacion/solicitudes/generar"
          invoice_request_summary(body.fetch("folio"))
        end
        digest=Digest::SHA256.hexdigest(JSON.generate([location,action,body]))
      end
      db.rows("INSERT INTO requests(operator,request_key,digest) VALUES(?,?,?) ON CONFLICT(operator,request_key) DO NOTHING",operator,key,digest)
      req = db.one("SELECT * FROM requests WHERE operator=? AND request_key=?"+db.lock,operator,key)
      raise Invalid,"La clave corresponde a otra operación" unless req["digest"] == digest
      if req["response"]
        local_pricing_book(body["articulo"]) if action==Pricing::COST_ACTION
        authorize_fiscal_product!(body["articulo"]) if action==FiscalProductReviews::ACTION
        authorize_consignment_review!(body) if action=="consignaciones/importadas/revision"
        # A cached fiscal reply must still belong to the verified income and refund.
        refund_credit_note_summary(body.fetch("devolucion")) if action=="facturacion/notas-credito/preparar"
        if physical_count
          saved=JSON.parse(req.fetch("response"))
          raise Forbidden unless db.one("SELECT id FROM stock_documents WHERE id=? AND kind='conteo' AND operator=? AND location=?",
            saved.fetch("id"),operator,location)
        end
        if register_payment
          raise Forbidden unless db.one("SELECT id FROM shifts WHERE id=? AND cashier=? AND location=?",body.fetch("shift"),operator,location)
        end
        if archived_review
          archived_case_detail(JSON.parse(req.fetch("response")).fetch("id"))
        elsif %w[inventario/importaciones/confirmar inventario/importaciones/guardar-revision].include?(action)
          assemble_supplier_import(import_record(description(body,"id")))
        elsif action=="facturacion/notas-credito/generar"
          generate_refund_credit_note(body,replay:true)
        elsif action==FiscalGlobalBatches::PREPARE
          global_batch_record(JSON.parse(req.fetch("response")).fetch("id"))
        elsif action=="compras/recepciones"
          raise Forbidden unless db.one("SELECT 1 FROM purchase_orders WHERE id=? AND location=?",body.fetch("purchase_order"),location)
          JSON.parse(req.fetch("response"))
        elsif action=="compras/pedidos"
          saved=JSON.parse(req.fetch("response"))
          raise Forbidden unless db.one("SELECT 1 FROM purchase_orders WHERE id=? AND draft=? AND location=? AND operator=?",saved.fetch("id"),body.fetch("draft"),location,operator)
          saved
        elsif action=="compras/borradores"
          saved=JSON.parse(req.fetch("response"))
          raise Forbidden unless db.one("SELECT id FROM purchase_drafts WHERE id=? AND location=? AND operator=?",saved.fetch("id"),location,operator)
          saved
        else
          InvoiceRequests::ACTIONS.include?(action) ? replay_invoice_response(action,body) : JSON.parse(req["response"])
        end
      else
        result = case action
        when Pricing::OPEN_PRICE_ACTION then configure_open_price(body)
        when Pricing::COST_ACTION then change_catalog_cost(body)
        when FiscalGlobalBatches::PREPARE then prepare_global_invoice_batch(body)
        when FiscalProductReviews::ACTION then record_fiscal_product_classification(body)
        when "facturacion/notas-credito/preparar" then prepare_refund_credit_note(body)
        when "facturacion/notas-credito/generar" then generate_refund_credit_note(body)
        when "facturacion/solicitudes" then create_invoice_request(body)
        when "facturacion/solicitudes/preparar" then prepare_invoice_request(body)
        when "facturacion/solicitudes/generar" then generate_invoice_request(body)
        when InvoiceRequests::CARD_EVIDENCE then confirm_invoice_card(body)
        when "facturacion/solicitudes/corregir" then correct_invoice_request(body)
        when "turnos/abrir" then open_shift(body)
        when "turnos/cerrar" then close_shift(body)
        when "ventas" then sell(body)
        when ArchivedReturnReviews::CREATE_ARCHIVED_REVIEW then file_archived_review(body)
        when ArchivedReturnReviews::RESOLVE_ARCHIVED_REVIEW then resolve_archived_review(body)
        when "devoluciones" then refund(body)
        when "apartados" then create_hold(body)
        when "apartados/liberar" then release_hold(body)
        when "apartados/entregar" then fulfill_hold(body)
        when "consignaciones/importadas/revision" then record_consignment_review(body)
        when "consignaciones/recibir" then receive_consignment(body)
        when "consignaciones/devolver" then return_consignment(body)
        when "consignaciones/liquidar" then settle_consignment(body)
        when "turnos/efectivo" then cash_entry(body)
        when "proveedores/pedidos/devolver" then return_supplier_order(body)
        when "inventario/propiedad/revisar" then review_ownership(body)
        when "inventario/documentos" then inventory(body)
        when "inventario/importaciones/guardar-revision" then save_supplier_review(body)
        when "inventario/importaciones/confirmar" then confirm_supplier_import(body)
        when "inventario/devoluciones/escanear" then scanned_supplier_return(body)
        when "compras/borradores" then draft(body)
        when "compras/pedidos" then approve_purchase(body)
        when "compras/recepciones" then receive_purchase(body)
        when "catalogo/alta" then add_book(body)
        when "catalogo/bibliografia" then edit_book_bibliography(body)
        when "ubicaciones" then add_location(body)
        when "catalogo/precios" then change_price(body)
        when "catalogo/descuentos" then discount(body)
        else raise Invalid,"Operación desconocida"
        end
        cached=%w[inventario/importaciones/confirmar inventario/importaciones/guardar-revision].include?(action) ? result.slice("id","documento") : result
        cached=result.slice("id") if archived_review
        db.rows("UPDATE requests SET response=? WHERE operator=? AND request_key=?",JSON.generate(cached),operator,key)
        db.rows("INSERT INTO audit_events VALUES(?,?,?,?,?,?)",SecureRandom.uuid,operator,location,action,key,now)
        audit_agent_write(action,key)
        result
      end
    end
  end
  def open_shift(body)
    allow("caja","gerencia")
    raise Invalid,"Ya hay un turno abierto" if current_shift(true)
    db.rows("INSERT INTO shifts(id,cashier,location,opened,opening) VALUES(?,?,?,?,?)",SecureRandom.uuid,operator,location,now,integer(body.fetch("opening")))
    summary
  end
  def last_closed_shift
    allow("caja","gerencia")
    shift=db.one(<<~SQL,operator,location)
      SELECT * FROM shifts WHERE cashier=? AND location=? AND closed IS NOT NULL
      ORDER BY closed DESC,id DESC LIMIT 1
    SQL
    summary(shift)
  end

  def summary(shift=current_shift)
    return {"turno"=>nil} unless shift
    parts=db.rows(<<~SQL,shift["id"],shift["id"])
      SELECT 'pagos' AS grupo,p.method,c.tarjeta_tipo,SUM(p.amount) AS importe
      FROM payments p JOIN sales s ON s.id=p.sale LEFT JOIN sale_card_types c ON c.sale=s.id AND c.method=p.method
      WHERE s.shift=? GROUP BY p.method,c.tarjeta_tipo
      UNION ALL
      SELECT 'devoluciones',p.method,c.tarjeta_tipo,SUM(p.amount)
      FROM refund_payments p JOIN refunds r ON r.id=p.refund LEFT JOIN sale_card_types c ON c.sale=r.sale AND c.method=p.method
      WHERE r.shift=? GROUP BY p.method,c.tarjeta_tipo
    SQL
    amounts={"pagos"=>{},"devoluciones"=>{}}
    card_detail=amounts.transform_values { {"debito"=>0,"credito"=>0,"sin_tipo"=>0} }
    parts.each do |part|
      group,method,card_type=part.values_at("grupo","method","tarjeta_tipo")
      amount=part["importe"].to_i
      amounts[group][method]=amounts[group].fetch(method,0)+amount
      card_detail[group][card_type || "sin_tipo"]=amount if method=="tarjeta"
    end
    totals,refunds=amounts.values_at("pagos","devoluciones")
    drawer_amounts=db.one(<<~SQL,shift["id"]).transform_values(&:to_i)
      SELECT COALESCE(SUM(CASE WHEN amount>0 THEN amount END),0) AS entradas,
             COALESCE(-SUM(CASE WHEN amount<0 THEN amount END),0) AS salidas
      FROM cash_entries WHERE shift=?
    SQL
    drawer=drawer_amounts.fetch("entradas")-drawer_amounts.fetch("salidas")
    expected = shift["opening"].to_i + totals.fetch("efectivo",0) - refunds.fetch("efectivo",0) + drawer
    terminal=db.one("SELECT reportado,esperado,diferencia,referencia FROM shift_terminal_batches WHERE shift=?",shift["id"]) if shift["closed"]
    report={"turno"=>shift,"pagos"=>totals,"devoluciones"=>refunds,"tarjeta_detalle"=>card_detail,"terminal"=>terminal,"movimientos_efectivo"=>drawer,"esperado"=>expected,"diferencia"=>shift["counted"] && shift["counted"].to_i-expected}
    report["desglose_movimientos_efectivo"]=drawer_amounts
    if shift["closed"]
      pieces=db.one("SELECT pieces_json FROM shift_cash_counts WHERE shift=?",shift["id"])
      report["desglose_efectivo"]=JSON.parse(pieces.fetch("pieces_json")) if pieces
    end
    report
  end
  CASH_DENOMINATIONS=%w[100000 50000 20000 10000 5000 2000 1000 500 200 100 50 20 10 5].freeze

  def validate_cash_count(pieces,counted)
    unless pieces.is_a?(Hash) && (pieces.keys-CASH_DENOMINATIONS).empty?
      raise Invalid,"Revise las denominaciones del efectivo"
    end
    total=pieces.sum{|denomination,quantity|denomination.to_i*integer(quantity,1)}
    raise Invalid,"La suma de billetes y monedas difiere del efectivo contado" unless total==counted
  end

  def close_shift(body)
    allow("caja","gerencia")
    preview={}
    %w[expected_cash expected_card].each do |key|
      preview[key]=integer(body[key],-(2**63),2**63-1) if body.key?(key)
    end
    shift = current_shift(true)
    unless shift && shift["id"] == body.fetch("shift")
      raise ShiftChanged unless preview.empty?
      raise Invalid,"Turno cerrado o distinto"
    end
    reported=integer(body["terminal_total"],-999_999_999,999_999_999) if body.key?("terminal_total")
    if body.key?("terminal_referencia")
      raise Invalid,"La referencia de lote requiere el total de la terminal" if reported.nil?
      value=body["terminal_referencia"]
      reference=value.strip if value.is_a?(String)
      unless reference && reference.match?(%r{\A[\p{L}0-9][\p{L}0-9 ./_-]{0,39}\z}) &&
          !reference.gsub(%r{[ ./_-]},"").match?(/\d{12}/)
        raise Invalid,"Use un folio de lote de hasta 40 caracteres, sin datos bancarios"
      end
    end
    counted=integer(body.fetch("counted"))
    validate_cash_count(body["desglose_efectivo"],counted) if body.key?("desglose_efectivo")
    report=summary(shift)
    expected=report["pagos"].fetch("tarjeta",0)-report["devoluciones"].fetch("tarjeta",0)
    raise ShiftChanged if preview.key?("expected_cash") && preview["expected_cash"]!=report["esperado"]
    raise ShiftChanged if preview.key?("expected_card") && preview["expected_card"]!=expected
    report["turno"]=db.one("UPDATE shifts SET closed=?,counted=? WHERE id=? RETURNING *",now,counted,shift["id"])
    report["diferencia"]=counted-report["esperado"]
    if body.key?("desglose_efectivo")
      pieces=body.fetch("desglose_efectivo")
      db.rows("INSERT INTO shift_cash_counts(shift,pieces_json) VALUES(?,?)",shift["id"],JSON.generate(pieces))
      report["desglose_efectivo"]=pieces
    end
    unless reported.nil?
      report["terminal"]=db.one(<<~SQL,shift["id"],reported,expected,reported-expected,reference)
        INSERT INTO shift_terminal_batches(shift,reportado,esperado,diferencia,referencia) VALUES(?,?,?,?,?)
        RETURNING reportado,esperado,diferencia,referencia
      SQL
    end
    report
  end
  def terminal_reference(body, payments)
    return unless body.key?("referencia_terminal")
    unless payments["tarjeta"].is_a?(Integer) && payments["tarjeta"]>0
      raise Invalid,"El folio de la terminal requiere un importe con tarjeta"
    end
    validate_terminal_reference(body.fetch("referencia_terminal"))
  end

  def validate_terminal_reference(value)
    unless value.is_a?(String) && value.length.between?(1,64) && value.match?(%r{\A[\p{L}0-9 ./#:_-]+\z}) &&
           value.match?(/[\p{L}0-9]/) && !value.start_with?(" ") && !value.end_with?(" ") &&
           !value.gsub(%r{[ ./#:_-]},"").match?(/[0-9]{13}/)
      raise Invalid,"Use un folio de terminal de hasta 64 caracteres, sin números de tarjeta"
    end
    value
  end

  def sell(body)
    allow("caja","gerencia")
    shift = current_shift(true)
    raise Invalid,"Turno cerrado o distinto" unless shift && shift["id"] == body.fetch("shift")
    items, payments = body.fetch("items"),body.fetch("payments")
    raise Invalid,"Carrito inválido" unless items.is_a?(Array) && items.size.between?(1,200) && items.all? { |i| i.is_a?(Hash) && i["book"].is_a?(String) }
    ids=items.map { |i| i["book"] }
    raise Invalid,"Artículo repetido" unless ids.uniq.size == items.size
    raise Invalid,"Medio de pago inválido" unless payments.is_a?(Hash) && !payments.empty? && (payments.keys-%w[efectivo tarjeta]).empty?
    received=body["efectivo_recibido"]
    if body.key?("efectivo_recibido")
      cash=payments["efectivo"]
      raise Invalid,"Indique cuánto recibió solo si hay un pago en efectivo." unless cash.is_a?(Integer) && cash.positive?
      unless received.is_a?(Integer) && received.between?(cash,999_999_999)
        raise Invalid,"El efectivo recibido debe cubrir el pago en efectivo y estar entre 1 y 999999999 centavos."
      end
    end
    reference=terminal_reference(body,payments)
    if body.key?("tarjeta_tipo")
      raise Invalid,"Seleccione débito o crédito" unless %w[debito credito].include?(body["tarjeta_tipo"])
      raise Invalid,"El tipo de tarjeta requiere un pago con tarjeta" unless payments["tarjeta"].is_a?(Integer) && payments["tarjeta"]>0
    end
    collation = db.postgres ? '"C"' : 'BINARY'
    slots = Array.new(items.length,"?").join(",")
    books = db.rows("SELECT * FROM books WHERE id IN (#{slots}) ORDER BY id COLLATE #{collation}"+db.lock,*ids)
    raise Invalid,"Artículo desconocido" unless books.length==items.length
    # A price review or promotion may commit while we wait for a product.
    # Evaluate all prices at the same instant, once every product lock is held.
    sale, at = SecureRandom.uuid,now
    by_id=books.to_h { |book| [book.fetch("id"),book] }
    lines = items.map do |item|
      book=by_id.fetch(item.fetch("book"))
      apply_checkout_price!(book,item,at)
      amount = integer(item.fetch("quantity"),1,9999)
      stock = db.one("UPDATE stock SET quantity=quantity-? WHERE book=? AND location=? AND quantity>=? RETURNING quantity",amount,book["id"],location,amount)
      reserved=reserved_quantity(book["id"],location,now)
      unless stock && stock.fetch("quantity")>=reserved
        # The guarded update returns the post-sale quantity only when it succeeds.
        physical=stock ? stock.fetch("quantity")+amount : db.one("SELECT quantity FROM stock WHERE book=? AND location=?",book["id"],location)&.fetch("quantity")
        raise SaleStockConflict.new(book,amount,physical,reserved)
      end
      [book,amount]
    end
    total = lines.sum { |b,q| b["price"] * q }
    if lines.any?{|b,_|b["precio_abierto"]} && total>999_999_999
      raise Invalid,"El ticket con precio capturado supera el máximo de 999999999 centavos."
    end
    raise Invalid,"Los pagos deben sumar el total" unless payments.values.sum { |v| integer(v) } == total
    db.rows("INSERT INTO sales VALUES(?,?,?,?)",sale,shift["id"],at,total)
    lines.each do |b,q|
      db.rows("INSERT INTO sale_lines VALUES(?,?,?,?,?,?,?)",sale,b["id"],b["title"],b["code"],b["price"],b["cost"],q)
      if b["precio_abierto"]
        db.rows("INSERT INTO sale_open_prices(sale,book,location,revision,unit_price,catalog_price,operator,at) VALUES(?,?,?,?,?,?,?,?)",
          sale,b["id"],location,b["precio_abierto_revision"],b["price"],b["precio_catalogo"],operator,at)
      end
      db.rows("INSERT INTO sale_discounts VALUES(?,?,?,?)",sale,b["id"],b["discount"],b["list_price"]) if b["discount"]
      db.rows("INSERT INTO movements VALUES(?,?,?,?,?,?,?,?)",SecureRandom.uuid,b["id"],location,-q,"venta",sale,operator,at)
      allocate_consignment_sale(b["id"],sale,at)
    end
    payments.each { |m,v| db.rows("INSERT INTO payments VALUES(?,?,?)",sale,m,v) }
    if received
      db.rows("INSERT INTO sale_cash_tenders(sale,efectivo_recibido,cambio) VALUES(?,?,?)",sale,received,received-payments.fetch("efectivo"))
    end
    db.rows("INSERT INTO sale_card_types(sale,tarjeta_tipo) VALUES(?,?)",sale,body["tarjeta_tipo"]) if body.key?("tarjeta_tipo")
    db.rows("INSERT INTO sale_terminal_refs(sale,referencia) VALUES(?,?)",sale,reference) if reference
    receipt(sale)
  end
  def receipt(id)
    allow("caja","gerencia","contabilidad")
    row=db.one(<<~SQL,id,location)
      SELECT s.*,t.cashier,t.location,c.efectivo_recibido,c.cambio FROM sales s JOIN shifts t ON s.shift=t.id
      LEFT JOIN sale_cash_tenders c ON c.sale=s.id WHERE s.id=? AND t.location=?
    SQL
    raise ReceiptUnavailable.new("TICKET_NO_DISPONIBLE","Ticket no disponible") unless row
    raise Forbidden unless row["cashier"] == operator || %w[gerencia contabilidad].include?(role)
    payments=db.rows(<<~SQL,id)
      SELECT p.method,p.amount,c.tarjeta_tipo,r.referencia AS referencia_terminal FROM payments p
      LEFT JOIN sale_card_types c ON c.sale=p.sale AND c.method=p.method
      LEFT JOIN sale_terminal_refs r ON r.sale=p.sale AND r.method=p.method WHERE p.sale=? ORDER BY p.method
    SQL
    payments.each(&:compact!)
    lines=db.rows(<<~SQL,id)
      SELECT l.book,l.title,l.code,l.price,l.quantity,d.discount,d.list_price,o.revision AS precio_abierto_revision,o.catalog_price AS precio_catalogo
      FROM sale_lines l LEFT JOIN sale_open_prices o ON o.sale=l.sale AND o.book=l.book
      LEFT JOIN sale_discounts d ON d.sale=l.sale AND d.book=l.book WHERE l.sale=? ORDER BY l.book
    SQL
    lines.each do |line|
      unless line["discount"]
        line.delete("discount")
        line.delete("list_price")
      end
      if line["precio_abierto_revision"]
        line["precio_abierto"]=true
      else
        line.delete("precio_abierto_revision")
        line.delete("precio_catalogo")
      end
    end
    row.merge("lines"=>lines,"payments"=>payments)
  end
  # A provisional demand estimate; staff approve every purchase decision.
  def reorder(offset=0,books:nil,filters:{},include_covered:false)
    allow("almacen","gerencia","compras_agente")
    integer(offset,0,2_147_483_647)
    return [] if books && books.empty?
    at=now
    today=Time.iso8601(at).getlocal.to_date
    first_day=today-29
    since,until_day=period({"desde"=>first_day.iso8601,"hasta"=>today.iso8601})
    matches,filter_args,=catalog_selection(filters.fetch("q","").strip,nil,nil,filters,at)
    selected=books ? " AND s.book IN ("+(["?"]*books.size).join(",")+")" : ""
    limit=books ? books.size : 50
    need="WHERE sold>0 AND sold*14>((CASE WHEN quantity<0 THEN 0 ELSE quantity END)-held+ordered)*30" unless include_covered
    db.rows("WITH daily AS (
      SELECT book,-SUM(delta) AS sold FROM movements WHERE location=? AND at>=? AND at<? AND source_kind IN ('venta','devolucion_cliente') GROUP BY book
      UNION ALL SELECT book,SUM(units) FROM demand_history WHERE location=? AND day BETWEEN ? AND ? GROUP BY book
    ), demand AS (
      SELECT book,SUM(sold) AS sold FROM daily GROUP BY book
    ), orders AS (
      SELECT l.book,SUM(l.ordered-l.received) AS pending FROM purchase_lines l JOIN purchase_orders o ON o.id=l.purchase_order WHERE o.location=? AND o.state='abierto' GROUP BY l.book
    ), reserved AS (
      SELECT l.book,SUM(l.quantity) AS held FROM hold_lines l JOIN customer_holds h ON h.id=l.hold_id WHERE h.location=? AND h.state='activo' AND h.expires_at>? GROUP BY l.book
    ), supply AS (
      SELECT b.id,b.code,b.title,s.quantity,COALESCE(d.sold,0) AS sold,COALESCE(o.pending,0) AS ordered,COALESCE(h.held,0) AS held
      FROM stock s JOIN (#{matches}) b ON b.id=s.book #{'LEFT' if include_covered} JOIN demand d ON d.book=s.book LEFT JOIN orders o ON o.book=s.book LEFT JOIN reserved h ON h.book=s.book WHERE s.location=?#{selected}
    ) SELECT * FROM supply #{need}
    ORDER BY (sold*14-((CASE WHEN quantity<0 THEN 0 ELSE quantity END)-held+ordered)*30) DESC,id LIMIT ? OFFSET ?",location,since,until_day,location,first_day.iso8601,today.iso8601,location,location,at,*filter_args,location,*Array(books),limit,offset).map do |r|
      %w[sold held ordered].each { |field| r[field] = r[field].to_i }
      sold = r["sold"]
      target=(sold*14+29)/30-[r["quantity"].to_i,0].max+r["held"].to_i-r["ordered"].to_i
      r.merge("suggested"=>(sold>0 ? [target,0].max : 0),"days"=>30,"cover_days"=>14)
    end
  end
  def draft(body)
    allow("almacen","gerencia","compras_agente")
    lines = body.fetch("lines")
    raise Invalid,"Partidas inválidas" unless lines.is_a?(Array) && lines.size.between?(1,200)
    seen = {}
    clean = lines.map do |l|
      raise Invalid,"Partida inválida" unless l.is_a?(Hash)
      book = l.fetch("book")
      raise Invalid,"Artículo inválido o repetido" unless book.is_a?(String) && !seen[book] && db.one("SELECT id FROM books WHERE id=?",book)
      seen[book] = true
      {"book"=>book,"quantity"=>integer(l.fetch("quantity"),1,9999)}
    end
    if body.key?("origen")
      raise Invalid,"Origen de borrador desconocido" unless body["origen"]=="reposicion"
      suggestions=reorder(0,books:seen.keys).to_h { |r| [r["id"],r] }
      changed=lines.select { |line| !suggestions[line["book"]] || suggestions[line["book"]]["suggested"]!=line["sugerida"] }
      unless changed.empty?
        raise ReorderChanged.new(changed.map { |line| {"book"=>line["book"],"actual"=>suggestions[line["book"]]} })
      end
      clean.each do |line|
        row=suggestions.fetch(line["book"])
        line["reposicion"]=reorder_basis(row)
      end
    end
    id = SecureRandom.uuid
    db.rows("INSERT INTO purchase_drafts VALUES(?,?,?,?,?)",id,operator,now,location,JSON.generate(clean))
    result={"id"=>id,"estado"=>"pendiente_de_revision","lines"=>clean}
    result["origen"]="reposicion" if body["origen"]
    result
  end
end
