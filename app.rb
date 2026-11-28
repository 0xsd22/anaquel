require_relative "store"
require_relative "web_sessions"
require_relative "agent_keys"
require_relative "agent_operations"
require_relative "global_ticket_csv"
require "webrick"
require "csv"
require "base64"
require "tempfile"
require "uri"

class App
  REGISTER_READ = %w[sesion operaciones turno caja/comprobantes turnos/ultimo-cierre catalogo
    catalogo/producto catalogo/sugerencias catalogo/filtros devoluciones/disponibilidad
    devoluciones/historicas/tickets devoluciones/historicas/ticket].freeze
  REGISTER_WRITE = %w[ventas devoluciones turnos/abrir turnos/cerrar turnos/efectivo
    facturacion/solicitudes devoluciones/historicas/solicitudes].freeze
  REGISTER_RECORD = %r{\A(?:(?:ventas|turnos/efectivo|facturacion/tickets|devoluciones/historicas/solicitudes)/[a-f0-9-]+|devoluciones/[a-f0-9-]+/comprobante)\z}
  OPERATION_INDEX = AgentOperations.new

  DEFAULT_CSP="default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'".freeze
  INVOICE_PRINT_STYLE_HASH=Base64.strict_encode64(Digest::SHA256.file(File.join(__dir__,"fiscal/impresion_solicitud.css")).digest).freeze
  FILES = {
    "/"=>["mesa.html","text/html; charset=utf-8"],
    "/guia-de-caja"=>["guia.html","text/html; charset=utf-8"],
    "/guia_agentes.js"=>["guia_agentes.js","text/javascript; charset=utf-8"],
    "/guia-de-agentes"=>["guia_agentes.html","text/html; charset=utf-8"],
    "/mesa_claves.js"=>["mesa_claves.js","text/javascript; charset=utf-8"],
    "/descargas/anaquel"=>["../bin/anaquel","application/octet-stream"],
    "/guia.css"=>["guia.css","text/css; charset=utf-8"],
    "/app/caja"=>["mesa_caja.html","text/html; charset=utf-8"],
    "/caja"=>["mesa_caja.html","text/html; charset=utf-8"],
    "/etiquetas.js"=>["etiquetas.js","text/javascript; charset=utf-8"],
    "/plantilla-inventario.xlsx"=>["plantilla-inventario.xlsx","application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"],
    "/comprobante_efectivo.css"=>["comprobante_efectivo.css","text/css; charset=utf-8"],
    "/etiqueta.css"=>["etiqueta.css","text/css; charset=utf-8"],
    "/tarjetas.js"=>["tarjetas.js","text/javascript; charset=utf-8"],
    "/tienda.js"=>["tienda.js","text/javascript; charset=utf-8"],
    "/caja.js"=>["caja.js","text/javascript; charset=utf-8"],
    "/caja.css"=>["caja.css","text/css; charset=utf-8"],
    "/gestion"=>["index.html","text/html; charset=utf-8"],
    "/fuentes.js"=>["fuentes.js","text/javascript; charset=utf-8"],
    "/documentos.js"=>["documentos.js","text/javascript; charset=utf-8"],
    "/documentos_panel.js"=>["documentos_panel.js","text/javascript; charset=utf-8"],
    "/documentos_panel.css"=>["documentos_panel.css","text/css; charset=utf-8"],
    "/historia.js"=>["historia.js","text/javascript; charset=utf-8"],
    "/gestion.js"=>["gestion.js","text/javascript; charset=utf-8"]
  }.tap do |files|
    files["/app"]=files["/app/"]=files.fetch("/")
    %w[inicio ventas inventario apartados consignaciones en-firme pedidos-proveedor informes catalogo documentos precios historia producto facturacion].each do |section|
      files["/app/"+section]=["mesa.html","text/html; charset=utf-8"]
    end
    %w[arqueo.js mesa.css mesa.js mesa_nav.js mesa_nav.css mesa_cotejo_terminal.js mesa_pedidos_proveedor.js mesa_pedidos_proveedor.css mesa_lotes.js mesa_revision_apertura.js mesa_revision_pedido.js mesa_propiedad.js mesa_propiedad.css mesa_producto.js mesa_producto.css mesa_sesion.js mesa_orden.js mesa_ranking.js mesa_inicio.js mesa_filtros_libros.js mesa_filtros_libros.css mesa_caja.css mesa_caja.js mesa_comprobantes_caja.js mesa_comprobantes_caja.css mesa_movimientos_producto.js mesa_autocompletar_producto.js mesa_autocompletar_producto.css mesa_reposicion.js mesa_ventas.js mesa_ventas.css mesa_series_ventas.css mesa_series_ventas.js mesa_conteo.js mesa_inventario.js mesa_inventario.css mesa_importar_inventario.js mesa_importar_inventario.css mesa_devolver_escaner.js mesa_devolver_escaner.css mesa_operaciones.js mesa_operaciones.css mesa_facturacion.js mesa_cobertura_facturas.js mesa_global_ensayo.js mesa_global_diaria.js mesa_clasificacion_fiscal.js mesa_devoluciones_historicas.js mesa_devoluciones_historicas.css mesa_egresos.js mesa_facturas_globales.js mesa_vales_archivo.js mesa_comprobante_devolucion.js mesa_comprobante_devolucion.css mesa_facturacion.css erp.css erp_shell.js ventas_dashboard.css ventas_dashboard.js inventario_dashboard.css inventario_dashboard.js pos.css].each do |asset|
      type = asset.end_with?(".css") ? "text/css" : "text/javascript"
      files["/"+asset] = [asset,type+"; charset=utf-8"]
    end
    %w[libre-baskerville montserrat source-code-pro].each do |family|
      font = "fonts/#{family}.woff2"
      license = "fonts/#{family}-LICENSE.txt"
      files["/"+font] = [font,"font/woff2"]
      files["/"+license] = [license,"text/plain; charset=utf-8"]
    end
  end.freeze
  def initialize(target, actors, local_access: nil, fiscal_archive: nil, fiscal_audit: $stderr, store_class: Store)
    @store_class = store_class
    @target, @actors, @local_access = target, actors, local_access
    @cash_environment = ENV["ANAQUEL_MODO_CAJA"] == "operacion" ? "operacion" : "ensayo"
    @fiscal_audit=fiscal_audit
    @fiscal_objects=File.realpath(File.join(fiscal_archive,"objects")) if fiscal_archive
    @web_sessions = WebSessions.new(actors,target:target)
  end
  # WEBrick returns URI components as bytes. SQLite binds binary strings as BLOBs.
  def uri_text(value)
    text=value.to_s.dup.force_encoding(Encoding::UTF_8)
    raise ArgumentError,"Invalid URI encoding" unless text.valid_encoding?
    text
  end
  # Keep existing CSV field names and order for callers that import the files.
  def write_report_csv(csv,records,name,include_header,full: false,terminal: false,agreed_cost: false)
    if records.empty?
      return unless include_header
      fields=case name
             when "margen" then %w[at documento articulo titulo precio_unitario costo_unitario unidades margen_centavos costo_pendiente]
             when "saldos_negativos" then %w[articulo titulo codigo saldo_apertura unidades variacion_desde_apertura]
             when "ventas" then Reports::SALES_FIELDS if terminal
             end
      return unless fields
      fields+= %w[origen_costo lote] if name=="margen" && agreed_cost
    else
      fields=records.first.keys
    end
    fields=fields-["titulo"] if !full && %w[margen antiguedad rotacion].include?(name)
    fields=fields-["tarjeta_tipo"] if !full && name=="ventas"
    fields=fields-["referencia_terminal"] if name=="ventas" && !terminal
    fields=fields.reject { |field| field.start_with?("terminal_") } if name=="caja" && !terminal
    csv << fields if include_header
    records.each do |record|
      csv << fields.map do |field|
        value=record[field]
        value.is_a?(String) && value.match?(/\A\s*[=+@-]/) ? "'"+value : value
      end
    end
  end

  def send_csv_file(res,filename)
    file=Tempfile.new(["anaquel-informe",".csv"])
    file.binmode
    file.unlink
    begin
      yield CSV.new(file)
      file.rewind
      res["Content-Type"]="text/csv; charset=utf-8"
      res["Content-Disposition"]="attachment; filename="+filename
      res["Content-Length"]=file.size.to_s
      res.body=file # WEBrick closes the unlinked file after transfer.
    rescue StandardError
      file.close
      raise
    end
  end

  def send_complete_csv(res,store,name,query)
    send_csv_file(res,"anaquel-#{name}.csv") do |csv|
      page_size=500
      store.db.transaction(read_only:true) do
        if name=="antiguedad"
          sql,args=store.age_query(query)
          csv << InventoryAgeReport::CSV_FIELDS
          store.db.each_export_batch(sql,args) do |batch|
            write_report_csv(csv,store.checked_age_rows(batch),name,false,full:true)
          end
          next
        end
        if name=="rotacion"
          sql,args=store.rotation_query(query)
          fields=%w[articulo titulo stock_actual venta_neta recibido stock_inicial proporcion_vendida]
          fields<<"apertura_en_periodo" if query["incluir_apertura"]=="1"
          csv << fields
          store.db.each_export_batch(sql,args) do |batch|
            write_report_csv(csv,batch,name,false,full:true)
          end
          next
        end
        offset=0
        loop do
          records=store.report(name,query,offset,limit:page_size)
          write_report_csv(csv,records,name,offset.zero?,full:true,terminal:query["incluir_terminal"]=="1",agreed_cost:query["base"]=="acuerdos")
          break if records.size<page_size
          offset+=records.size
        end
      end
    end
  end

  def send_historical_xml(res,store,query)
    verified=store.db.transaction(read_only:true) do
      grant=store.history_publication
      raise Forbidden unless grant && grant["fuentes"] && grant["fuentes_fiscales"]
      store.verified_xml_for_branch?(query)
    end
    unless verified
      res.status=404
      res.body=JSON.generate(error:"No hay un XML original disponible para esa referencia.")
      return
    end
    sha=query.fetch("huella_xml")
    path=File.join(@fiscal_objects,sha[0,2],sha)
    raise IOError,"Objeto fiscal fuera del archivo" unless File.realpath(path)==path
    bytes=File.open(path,File::RDONLY|File::NOFOLLOW|File::NONBLOCK) do |file|
      raise IOError,"Objeto fiscal inválido" unless file.stat.file?
      file.binmode.read
    end
    raise IOError,"Objeto fiscal sin verificar" unless Digest::SHA256.hexdigest(bytes)==sha
    @fiscal_audit.puts JSON.generate({accion:"archivo_fiscal.descargar_original",operador:store.operator,
      clave_agente:store.agent_key_id,ubicacion:store.location,archivo_sha:query.fetch("archivo_sha"),huella_xml:sha,fecha:Time.now.utc.iso8601}.compact)
    res["Content-Type"]="application/xml"
    res["Content-Disposition"]='attachment; filename="cfdi-'+sha+'.xml"'
    res["Content-Security-Policy"]="default-src 'none'; sandbox"
    res.body=bytes
  end

  def send_requested_invoice(res,store,folio,kind)
    artifact,action=case kind
    when "impresion" then [store.invoice_request_print(folio),"facturacion.imprimir"]
    when "acuse" then [store.invoice_request_receipt(folio),"facturacion.descargar_acuse"]
    when "xml" then [store.invoice_request_xml(folio),"facturacion.descargar_xml"]
    end
    @fiscal_audit.puts JSON.generate({accion:action,operador:store.operator,ubicacion:store.location,
      clave_agente:store.agent_key_id,solicitud:folio,huella_xml:artifact.fetch(:sha256),fecha:Time.now.utc.iso8601}.compact)
    if kind=="impresion"
      res["Content-Type"]="text/html; charset=utf-8"
      res["Content-Disposition"]='inline; filename="cfdi-'+artifact.fetch(:uuid)+'.html"'
      res["Content-Security-Policy"]="default-src 'none'; style-src 'sha256-"+INVOICE_PRINT_STYLE_HASH+"'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
      res.body=artifact.fetch(:html)
    else
      send_stamped_xml(res,artifact,kind=="acuse" ? "acuse-cancelacion" : "cfdi")
    end
  end

  def send_stamped_xml(res,artifact,prefix="cfdi")
    res["Content-Digest"]="sha-256=:"+Base64.strict_encode64([artifact.fetch(:sha256)].pack("H*"))+":"
    res["Content-Type"]="application/xml"
    res["Content-Disposition"]='attachment; filename="'+prefix+'-'+artifact.fetch(:uuid)+'.xml"'
    res["Content-Security-Policy"]="default-src 'none'; sandbox"
    res.body=artifact.fetch(:bytes)
  end

  def send_supplier_original(res,store,id)
    file=store.supplier_original_file(id)
    unless file
      res.status=404
      res.body=JSON.generate(error:"El archivo original aún no está asociado a esta importación.")
      return
    end
    name=file.fetch("nombre")
    encoded=URI.encode_www_form_component(name).gsub("+","%20").gsub("*","%2A")
    extension=File.extname(name).downcase
    fallback="documento-proveedor"+(%w[.pdf .xls .xlsx].include?(extension) ? extension : "")
    res["Content-Disposition"]=%(attachment; filename="#{fallback}"; filename*=UTF-8''#{encoded})
    res["Content-Type"]=file.fetch("tipo_mime")
    res["Content-Security-Policy"]="default-src 'none'; sandbox"
    @fiscal_audit.puts JSON.generate({accion:"inventario.descargar_original",operador:store.operator,
      clave_agente:store.agent_key_id,ubicacion:store.location,importacion:id,fecha:Time.now.utc.iso8601}.compact)
    res.body=file.fetch("bytes")
  end

  def supplier_order_location(query)
    filters=query.transform_values { |value| uri_text(value) }
    case filters["estado"]
    when "borrador","por_aprobar"
      filters["vista"]="borradores"
      filters.delete("estado")
    when "por_recibir","pendientes"
      filters["estado"]="pedido"
    end
    filters["vista"]="borradores" if filters["borrador"] || filters["accion"]=="nuevo"
    if filters["pedido"]
      filters["id"]=filters.delete("pedido")
      filters.delete("vista")
    end
    path="/app/pedidos-proveedor"
    filters.empty? ? path : path+"?"+URI.encode_www_form(filters)
  end

  def register_operation?(method,action)
    case method
    when "GET" then REGISTER_READ.include?(action) || REGISTER_RECORD.match?(action)
    when "POST" then REGISTER_WRITE.include?(action)
    end
  end

  def call(req,res)
    res["Cache-Control"] = "no-store"
    res["X-Content-Type-Options"] = "nosniff"
    res["Referrer-Policy"] = "no-referrer"
    res["Content-Security-Policy"] = DEFAULT_CSP
    if req.request_method=="GET" && req.path=="/app/compras"
      res.status=302
      res["Location"]=supplier_order_location(req.query)
      res.body=""
      return
    end
    if req.request_method == "GET" && FILES.key?(req.path)
      filename,type = FILES.fetch(req.path)
      filename="index.html" if req.path=="/caja" && req.query["tarea"]=="1"
      filename="mesa.html" if req.path=="/gestion" && req.query["tarea"]!="1"
      res["Content-Type"] = type
      res["Content-Disposition"] = 'attachment; filename="anaquel"' if req.path=="/descargas/anaquel"
      if filename=="mesa.html"
        res["Content-Security-Policy"]=DEFAULT_CSP+"; style-src 'self' 'sha256-"+INVOICE_PRINT_STYLE_HASH+"'"
      end
      res.body = File.binread(File.join(__dir__,"web",filename))
      if %w[mesa.html mesa_caja.html index.html].include?(filename)
        res.body = res.body.sub('<html lang="es-MX">','<html lang="es-MX" data-modo-caja="'+@cash_environment+'">')
      end
      if filename=="index.html"
        {"GESTION"=>"gestion.html","VENTAS_DASHBOARD"=>"ventas_dashboard.html","POS"=>"pos.html"}.each do |slot,partial|
          res.body=res.body.sub("{{"+slot+"}}"){File.binread(File.join(__dir__,"web",partial))}
        end
      end
      return
    end
    res["Content-Type"] = "application/json; charset=utf-8"
    if req.path.start_with?("/sesion-web/")
      @web_sessions.call(req,res)
      return
    end
    if @local_access && req.path.start_with?("/acceso-local/")
      @local_access.call(req, res, @actors)
      return
    end
    if req.path == "/health" && req.request_method == "GET"
      db = Database.new(@target)
      db.one("SELECT 1 FROM books LIMIT 1")
      res.body = '{"estado":"disponible"}'
      return
    end
    auth = req["authorization"].to_s.match(/\ABearer ([^\s]+)\z/)
    digest = auth && Digest::SHA256.hexdigest(auth[1])
    owner_digest=digest && (@actors.key?(digest) ? digest : @web_sessions.owner_digest(digest))
    actor=@actors[owner_digest]
    launcher=false
    if !actor && digest && @local_access
      owner_digest=@local_access.owner_digest(digest)
      actor=@actors[owner_digest]
      launcher=!!actor
    end
    if !actor && auth && AgentKeys::TOKEN.match?(auth[1])
      db=Database.new(@target)
      actor=AgentKeys.authorize(db,@actors,digest)
    end
    xml_granted=actor && !launcher && actor["xml_original"]==true && %w[gerencia contabilidad].include?(actor["role"])
    xml_access=@fiscal_objects && xml_granted
    unless actor
      res.status = 401
      res.body = JSON.generate(error:"Acceso requerido")
      return
    end
    action = uri_text(req.path.delete_prefix("/api/v1/"))
    raise Invalid,"Ruta desconocida" if action == req.path
    raise Forbidden if actor["caja_solo"] == true && !register_operation?(req.request_method,action)
    if req.path == "/api/v1/openapi.json" && req.request_method == "GET"
      res.body=File.binread(File.join(__dir__,"docs/openapi.json"))
      return
    end
    db ||= Database.new(@target)
    store = @store_class.new(db,actor)
    if actor["agente"]
      raise Forbidden if action=="cuenta/claves" || action.start_with?("cuenta/claves/")
      raise Forbidden unless req.request_method=="GET" || actor["alcance"]=="lectura_escritura"
    end
    result = case req.request_method
    when "GET"
      query = req.query.transform_values { |value| uri_text(value) }
      offset = Integer(query.fetch("offset","0"),10)
      term = query.fetch("q","").strip
      raise Invalid,"Paginación inválida" if offset.negative?
      case action
      when "cuenta/claves" then AgentKeys.new(db,owner_digest,actor).list
      when "operaciones"
        publication=store.history_publication
        coverage=publication&.slice("inicio","fin","resumen_comercial")
        coverage["partidas_por_titulo"]=store.historical_articles_available?(publication) if coverage
        OPERATION_INDEX.search(query,offset,actor,coverage:coverage) do |method,path,definition|
          next false if actor["agente"] && (definition["x-requiere-titular"] ||
            (method!="get" && actor["alcance"]!="lectura_escritura"))
          next false if actor["caja_solo"] == true && !register_operation?(method.upcase,path.delete_prefix("/").gsub(/\{\w+\}/,"deadbeef"))
          next false if path=="/historia/fuentes/xml-original" && !xml_access
          Array(definition["x-roles"]).include?(actor["role"]) || definition["security"]==[]
        end
      when %r{\Afacturacion/solicitudes/([a-f0-9-]+)/(xml|impresion|acuse)\z}
        send_requested_invoice(res,store,$1,$2)
        return
      when "sesion"
        session={"operator"=>store.operator,"role"=>store.role,"location"=>store.location}
        session["caja_solo"]=true if actor["caja_solo"] == true
        session["devoluciones_archivo"]=true if store.archived_return_available?
        session.merge!(actor.slice("agente","clave_id","clave_nombre","alcance")) if actor["agente"]
        if (publication = store.history_publication)
          session["historia_migrada"]=true
          session["historia_resumida"]=true if publication["resumen_comercial"]
        end
        session
      when "panel/precios/articulo" then store.panel_pricing_book(query.fetch("id"))
      when %r{\Apanel/(compras|apartados|consignaciones|precios|catalogo)\z} then store.document_panel($1,query,offset)
      when "historia"
        info=store.historical_report(nil,query,offset)
        info.merge("xml_original_disponible"=>!!(xml_access && info["fuentes"] && info["fuentes_fiscales"]))
      when "historico/vales" then store.historical_vouchers(query,offset)
      when "historico/vales.csv"
        raise Invalid,"La descarga completa comienza en la primera fila." unless offset.zero?
        send_csv_file(res,"anaquel-vales-archivo.csv"){|csv|store.write_voucher_csv(query,csv)}
        return
      when "historia/cobertura-facturas"
        report=store.historical_invoice_coverage(query,offset)
        report.merge("xml_original_disponible"=>!!xml_access)
      when "historia/cobertura-facturas/candidatos" then store.historical_invoice_candidates(query,offset)
      when "historia/cobertura-facturas.csv"
        raise Invalid,"La descarga completa comienza en la primera fila." unless offset.zero?
        send_csv_file(res,"anaquel-cobertura-facturas.csv"){|csv|store.historical_invoice_coverage(query,0,csv:csv)}
        return
      when "historia/fuentes/notas-credito" then store.historical_credit_notes(query,offset)
      when "historia/fuentes/facturas-globales" then store.historical_global_invoices(query,offset)
      when "historia/fuentes/facturas-globales.csv"
        raise Invalid,"La descarga completa comienza en la primera fila." unless offset.zero?
        send_csv_file(res,"anaquel-facturas-globales.csv"){|csv|GlobalTicketCSV.write(store,query,csv)}
        return
      when "historia/fuentes/xml-original"
        raise Forbidden unless xml_access
        send_historical_xml(res,store,query)
        return
      when %r{\Ahistoria/fuentes/(ventas|pagos|documento|asiento|fiscal|comprobante)\z}
        mode=$1
        source=store.historical_source(mode,query,offset)
        source["xml_original_disponible"]=!!(xml_access && store.verified_xml_for_branch?(query)) if mode=="comprobante"
        source
      when %r{\Ahistoria/(ventas|pagos)/resumen\z}
        store.history_period_totals($1,query)
      when %r{\Ahistoria/(ventas|pagos|excepciones|diferencias|fiscal|pedidos|consignaciones)\z}
        mode=$1
        if HistoricalReporting::HISTORY_PERIODS.key?(mode) && query["format"]=="csv"
          raise Invalid,"El archivo completo se descarga sin desplazamiento." unless offset.zero?
          send_csv_file(res,"anaquel-historia-"+mode+".csv"){|csv|store.history_period_csv(mode,query,csv)}
          return
        end
        store.historical_report(mode,query,offset)
      when "ubicaciones"
        store.allow("gerencia","almacen")
        db.rows("SELECT name FROM locations UNION SELECT location AS name FROM stock ORDER BY name LIMIT 50 OFFSET ?",offset)
      when "compras/pedidos"
        store.allow("gerencia","almacen","contabilidad")
        state=query["estado"]
        raise Invalid,"Estado de pedido desconocido." unless [nil,"abierto","recibido","cancelado"].include?(state)
        where="location=? AND (anaquel_buscar(id) LIKE ? ESCAPE '!' OR anaquel_buscar(supplier) LIKE ? ESCAPE '!')"
        pattern=BookFilters.pattern(term)
        binds=[store.location,pattern,pattern]
        if state
          where+=" AND state=?";binds<<state
        end
        db.rows("SELECT * FROM purchase_orders WHERE "+where+" ORDER BY at DESC,id LIMIT 50 OFFSET ?",*binds,offset)
      when "inventario/historial-articulo" then store.historical_inventory_article(query,offset)
      when "inventario/escanear" then store.supplier_scan_candidates(query.fetch("codigo"),offset,count:query["conteo"]=="1")
      when "inventario/recepciones/referencia" then store.supplier_receipt_reference(query)
      when "inventario/importaciones" then store.supplier_import_list(offset)
      when %r{\Ainventario/importaciones/([a-f0-9-]+)/original\z}
        send_supplier_original(res,store,$1)
        return
      when %r{\Ainventario/importaciones/([a-f0-9-]+)\z} then store.supplier_import_detail($1)
      when "inventario/etiquetas" then store.receipt_labels(query.fetch("documento"))
      when "inventario/resumen" then store.inventory_overview
      when "consignaciones/importadas/revision" then store.consignment_review(query)
      when %r{\Aconsignaciones/importadas/lotes/([^/]+)/partidas-entrega\z} then store.consignment_delivery_lines($1,query,offset)
      when "consignaciones/importadas/entregas-sin-vinculo"
        if query["format"]=="csv"
          send_csv_file(res,"anaquel-lotes-sin-entrega.csv"){ |csv| store.consignment_unlinked_deliveries(query,offset,csv:csv) }
          return
        end
        store.consignment_unlinked_deliveries(query,offset)
      when "consignaciones/importadas/cotejo/proveedores" then store.consignment_supplier_options(query,offset)
      when "consignaciones/importadas/cotejo"
        if query["format"]=="csv"
          send_csv_file(res,"anaquel-cotejo-consignaciones-apertura.csv"){ |csv| store.consignment_reconciliation(query,offset,csv:csv) }
          return
        end
        store.consignment_reconciliation(query,offset)
      when %r{\Aconsignaciones/importadas/(proveedores|lotes|movimientos)\z} then store.imported_consignments($1,query,offset)
      when "consignaciones" then store.list_lots(offset,term)
      when %r{\Aconsignaciones/([a-f0-9-]+)/movimientos\z} then store.lot_events($1,offset,query)
      when %r{\Aconsignaciones/([a-f0-9-]+)\z} then store.lot_detail($1)
      when "ventas/comparativo" then store.sales_comparison(query)
      when %r{\Aproveedores/pedidos/historico/(-?[0-9]+)\z} then store.historical_supplier_order($1,query,offset)
      when %r{\Aproveedores/devoluciones/([a-f0-9-]+)/comprobante\z} then store.supplier_return_slip($1)
      when "proveedores/pedidos" then store.supplier_orders(query,offset)
      when %r{\Aproveedores/pedidos/([a-f0-9-]+)/cotejo\z} then store.supplier_receipt_comparison($1,query,offset)
      when %r{\Aproveedores/pedidos/([a-f0-9-]+)/recepciones/([a-f0-9-]+)/devoluciones\z} then store.supplier_receipt_returns($1,$2,offset,query)
      when %r{\Aproveedores/pedidos/([a-f0-9-]+)/recepciones/([a-f0-9-]+)\z} then store.supplier_receipt_detail($1,$2,offset)
      when %r{\Aproveedores/pedidos/([a-f0-9-]+)/devoluciones/([a-f0-9-]+)\z} then store.supplier_order_return_lines($1,$2,offset)
      when %r{\Aproveedores/pedidos/([a-f0-9-]+)\z} then store.supplier_order_detail($1)
      when "inventario/propiedad" then store.ownership_report(query,offset)
      when "inventario/seleccion" then store.inventory_selection(query)
      when "catalogo" then store.catalog(term,offset,saldo:query["saldo"],orden:query["orden"],filtros:query)
      when "catalogo/precio-abierto" then store.open_price_review(query)
      when Pricing::COST_ACTION then store.catalog_cost_review(query)
      when "catalogo/producto" then store.catalog_product(query.fetch("id"),count:query["conteo"]=="1")
      when "catalogo/sugerencias" then store.product_suggestions(term,query)
      when "catalogo/bibliografia" then store.book_bibliography(query.fetch("id"))
      when "catalogo/subcategorias" then store.business_subcategories(query)
      when "catalogo/filtros" then store.book_facet_options(query)
      when %r{\Afacturacion/tickets/([^/]+)\z} then store.invoice_ticket($1)
      when "facturacion/global/ensayos" then store.global_invoice_batches(query,offset)
      when %r{\Afacturacion/global/ensayos/([a-f0-9-]+)/(original|xml)\z}
        id,kind=$1,$2
        bytes=store.global_invoice_xml(id,stamped:kind=="xml")
        @fiscal_audit.puts JSON.generate({accion:"facturacion.descargar_global",operador:store.operator,
          clave_agente:store.agent_key_id,global:id,archivo:kind,huella_xml:Digest::SHA256.hexdigest(bytes),fecha:Time.now.utc.iso8601}.compact)
        res["Content-Type"]="application/xml; charset=utf-8"
        res["Content-Disposition"]="attachment; filename=\"global-#{id}-#{kind}.xml\""
        res["Cache-Control"]="no-store"
        res.body=bytes
        return
      when %r{\Afacturacion/global/ensayos/([a-f0-9-]+)\z} then store.global_invoice_detail($1)
      when "facturacion/global/mes" then store.global_review_month(query)
      when "facturacion/global/diario" then store.daily_global_review(query,offset)
      when "facturacion/global/diario.csv"
        raise Invalid,"La descarga completa comienza en la primera fila." unless offset.zero?
        send_csv_file(res,"anaquel-revision-global.csv"){|csv|store.daily_global_review(query,0,csv:csv)}
        return
      when "facturacion/articulos/pendientes" then store.pending_fiscal_products(offset)
      when FiscalProductReviews::ACTION then store.fiscal_product_classification(query)
      when "facturacion/notas-credito" then store.refund_credit_notes(query,offset)
      when %r{\Afacturacion/notas-credito/([^/]+)/xml\z}
        refund=$1
        artifact=store.refund_credit_note_xml(refund)
        @fiscal_audit.puts JSON.generate({accion:"facturacion.descargar_nota_credito",operador:store.operator,
          ubicacion:store.location,clave_agente:store.agent_key_id,devolucion:refund,
          huella_xml:artifact.fetch(:sha256),fecha:Time.now.utc.iso8601}.compact)
        send_stamped_xml(res,artifact)
        return
      when %r{\Afacturacion/notas-credito/([^/]+)\z} then store.refund_credit_note_detail($1)
      when "facturacion/solicitudes" then store.list_invoice_requests(query,offset)
      when %r{\Afacturacion/solicitudes/([^/]+)\z} then store.invoice_request_detail($1)
      when "turno" then store.summary
      when "caja/comprobantes" then store.cashier_receipts(query,offset)
      when "turnos/ultimo-cierre" then store.last_closed_shift
      when %r{\Aturnos/efectivo/([^/]{1,100})\z} then store.cash_entry_receipt($1)
      when "apartados" then store.list_holds(offset,term,query)
      when %r{\Aapartados/([a-f0-9-]+)\z} then store.hold_detail($1)

      when %r{\Aventas/([a-f0-9-]+)\z} then store.receipt($1)
      when "devoluciones/historicas/tickets" then store.historical_register_matches(query,offset)
      when "devoluciones/historicas/ticket" then store.historical_register_ticket(query,offset)
      when ArchivedReturnReviews::CREATE_ARCHIVED_REVIEW then store.archived_case_list(query,offset)
      when %r{\Adevoluciones/historicas/solicitudes/([a-f0-9-]+)\z}
        id=$1
        db.transaction(read_only:true){store.archived_case_detail(id)}
      when "devoluciones/disponibilidad" then store.refund_availability(query.fetch("venta"))
      when %r{\Adevoluciones/([^/]{1,100})/comprobante\z} then store.refund_receipt($1)
      when "reposicion" then store.reorder(offset,filters:query)
      when %r{\Acompras/pedidos/([a-f0-9-]+)\z} then store.purchase($1)
      when "informes/fuentes/inventario" then store.inventory_document(query.fetch("id"),offset)
      when "informes/fuentes/turno"
        if query["format"]=="csv"
          send_csv_file(res,"anaquel-diario-de-caja.csv"){|csv|store.shift_journal(query.fetch("id"),query,offset,csv:csv)}
          return
        end
        store.shift_journal(query.fetch("id"),query,offset)
      when %r{\Ainformes/fuentes/(devolucion|articulo)\z} then store.report_source($1,query.fetch("id"),offset)
      when "informes/ventas/articulos/resumen" then store.sales_article_summary(query)
      when "informes/ventas/articulos/series" then store.sales_article_series(query)
      when "informes/ventas/articulos/ranking" then store.sales_article_ranking(query,offset)
      when "informes/ventas/articulos/documentos" then store.sales_article_documents(query,offset)
      when "informes/ventas/articulos"
        if query["format"]=="csv"
          raise Invalid,"La descarga completa requiere desplazamiento cero" unless offset.zero?
          send_csv_file(res,"anaquel-ventas-por-articulo.csv"){|csv|store.sales_articles_csv(query,csv)}
          return
        end
        store.sales_articles(query,offset)
      when "informes/ventas/resumen" then store.sales_totals(query)
      when "informes/margen/resumen" then store.margin_summary(query)
      when "informes/antiguedad/articulo" then store.article_age(query.fetch("id"),offset,query)
      when "informes/antiguedad/resumen" then store.age_summary
      when "informes/valoracion/resumen" then store.valuation_summary
      when %r{\Ainformes/([a-z_]+)\z}
        report_name=$1
        if query["alcance"]=="completo"
          raise Invalid,"El informe completo requiere formato CSV." unless query["format"]=="csv" && offset.zero?
          send_complete_csv(res,store,report_name,query)
          return
        end
        records=store.report(report_name,query,offset)
        if query["format"]=="csv"
          res["Content-Type"]="text/csv; charset=utf-8"
          res.body=CSV.generate { |csv| write_report_csv(csv,records,report_name,true,terminal:query["incluir_terminal"]=="1",agreed_cost:query["base"]=="acuerdos") }
          return
        end
        records
      when "movimientos"
        store.allow("almacen","gerencia","contabilidad")
        db.rows("SELECT * FROM movements WHERE location=? ORDER BY at DESC,id LIMIT 50 OFFSET ?",store.location,offset)
      when %r{\Acompras/borradores/([^/]+)/revision\z}
        id=$1
        compare=query["comparar"]
        raise Invalid,"Opción de comparación desconocida." unless [nil,"0","1"].include?(compare)
        store.purchase_draft_review(id,comparar:compare=="1")
      when "compras/borradores"
        store.allow("almacen","gerencia")
        store.purchase_drafts(offset,term)
      else
        res.status=404
        {error:"Ruta desconocida"}
      end
    when "POST"
      raise Invalid,"Se requiere JSON" unless req["content-type"].to_s.split(";").first == "application/json"
      preview=action=="inventario/importaciones/previsualizar"
      original=%r{\Ainventario/importaciones/([a-f0-9-]+)/original\z}.match(action)
      store.allow("almacen","gerencia") if preview || original
      limit=case action
      when "inventario/importaciones/previsualizar" then SupplierImports::JSON_LIMIT
      when %r{\Ainventario/importaciones/[a-f0-9-]+/original\z} then SupplierImports::JSON_LIMIT
      when "inventario/importaciones/confirmar","inventario/importaciones/guardar-revision","proveedores/pedidos/devolver" then 512*1024
      when "inventario/documentos"
        store.allow("almacen","gerencia")
        512*1024
      when "facturacion/global/ensayos/preparar"
        store.authorize_global_preparation!
        65_536
      when "facturacion/solicitudes/generar","facturacion/notas-credito/generar"
        store.authorize_invoice_generation!
        65_536
      when "facturacion/solicitudes/preparar","facturacion/notas-credito/preparar"
        store.authorize_invoice_preparation!
        1024*1024
      else 65_536
      end
      raise Invalid,"Solicitud demasiado grande" if req["content-length"].to_i>limit
      text=if req.is_a?(WEBrick::HTTPRequest)
        buffer=String.new
        req.body do |chunk|
          raise Invalid,"Solicitud demasiado grande" if buffer.bytesize+chunk.bytesize>limit
          buffer<<chunk
        end
        buffer
      else
        req.body.to_s
      end
      raise Invalid,"Solicitud demasiado grande" if text.bytesize>limit
      body = JSON.parse(text)
      raise Invalid,"Solicitud inválida" unless body.is_a?(Hash)
      if action=="cuenta/claves"
        AgentKeys.new(db,owner_digest,actor,xml_granted:xml_granted).create(body,req["idempotency-key"])
      elsif (revoke=%r{\Acuenta/claves/([^/]+)/revocar\z}.match(action))
        AgentKeys.new(db,owner_digest,actor).revoke(revoke[1],body,req["idempotency-key"])
      elsif original
        store.restore_supplier_original(original[1],body)
      elsif preview
        store.preview_supplier_import(body)
      else
        store.write(action,req["idempotency-key"],body)
      end
    else
      res.status=405
      {error:"Método no permitido"}
    end
    res.body = JSON.generate(result)
  rescue Forbidden
    res.status = 403
    res.body = JSON.generate(error:"Permiso insuficiente")
  rescue FiscalProductUnmapped => e
    res.status = 409
    res.body = JSON.generate(error:e.message,articulo_sin_clasificacion:e.article)
  rescue ShiftChanged => e
    res.status = 409
    res.body = JSON.generate(error:e.message,turno_modificado:true)
  rescue PurchaseReorderChanged => e
    res.status = 409
    res.body = JSON.generate(error:e.message,revision_borrador:e.review)
  rescue ReorderChanged => e
    res.status = 409
    res.body = JSON.generate(error:e.message,reposicion_actualizada:e.suggestions)
  rescue StockCountChanged => e
    res.status = 409
    res.body = JSON.generate(error:e.message,conteo_modificado:true,cambios:e.cambios)
  rescue SaleStockConflict => e
    res.status = 409
    res.body = JSON.generate(e.details.merge("error"=>e.message,"existencias_insuficientes"=>true))
  rescue CatalogCostChanged => e
    res.status = 409
    res.body = JSON.generate(error:e.message,costo_modificado:true)
  rescue DuplicateSupplierReceipt => e
    res.status = 409
    res.body = JSON.generate(error:e.message,codigo:"REFERENCIA_RECEPCION_DUPLICADA",recepcion_existente:e.receipt)
  rescue ReceiptUnavailable => e
    res.status = 409
    res.body = JSON.generate(error:e.message,codigo:e.code)
  rescue Invalid => e
    res.status = 409
    res.body = JSON.generate(error:e.message)
  rescue KeyError, TypeError, ArgumentError, JSON::ParserError
    res.status = 400
    res.body = JSON.generate(error:"Revise los campos de la solicitud")
  rescue StandardError => e
    warn "Error de servicio: #{e.class}"
    res.status = 503
    res.body = JSON.generate(error:"Servicio temporalmente no disponible. Reintente la misma operación.")
  ensure
    db.close if db
  end
end

if $PROGRAM_NAME == __FILE__
  File.umask(0077)
  target = ENV.fetch("DATABASE_URL")
  actors = JSON.parse(ENV.fetch("ANAQUEL_ACTORES"))
  abort "Configure las credenciales de acceso" unless actors.is_a?(Hash) && !actors.empty? && actors.keys.all? { |k| k.match?(/\A[a-f0-9]{64}\z/) }
  bind = ENV.fetch("BIND","127.0.0.1")
  abort "La red requiere PostgreSQL" if bind != "127.0.0.1" && !target.match?(%r{\Apostgres(?:ql)?://})
  db = Database.new(target)
  db.setup
  db.close
  local_access = nil
  if ENV["ANAQUEL_LANZADOR_LOCAL"] == "1"
    abort "El lanzador requiere el puesto privado" unless bind == "127.0.0.1"
    require_relative "bin/acceso_local"
    local_access = LocalAccess.new(Integer(ENV.fetch("PORT","9292")),actors:actors,session_dir:ENV["ANAQUEL_SESIONES_LOCALES"])
  end
  app = App.new(target,actors,local_access:local_access,fiscal_archive:ENV["ANAQUEL_ARCHIVO_XML"])
  server = WEBrick::HTTPServer.new(Port:Integer(ENV.fetch("PORT","9292")),BindAddress:bind,AccessLog:[],Logger:WEBrick::Log.new($stderr,WEBrick::Log::WARN))
  server.mount_proc("/") { |req,res| app.call(req,res) }
  %w[INT TERM].each { |signal| trap(signal) { server.shutdown } }
  server.start
end
