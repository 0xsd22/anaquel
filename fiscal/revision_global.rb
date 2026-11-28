require "date"
require "base64"
require "digest"

module FiscalGlobalDailyReview
  GROUPS = %w[candidatos individuales revisar devoluciones globales].freeze
  METHODS = %w[efectivo_centavos debito_centavos credito_centavos tarjeta_sin_tipo_centavos].freeze
  HEADERS = (%w[grupo tipo folio venta turno fecha total_centavos] + METHODS + %w[estado_fiscal solicitud devoluciones_relacionadas motivos global_id]).freeze
  REASONS = {
    "global_preparada"=>"El ticket está reservado en una factura global de ensayo.",
    "global_timbrada"=>"El ticket está incluido en una factura global timbrada de ensayo.",
    "global_por_verificar"=>"Revise el estado de la factura global que contiene este ticket.",
    "solicitud_individual"=>"Tiene una solicitud de factura individual pendiente.",
    "individual_preparado"=>"Ya tiene un comprobante individual preparado.",
    "individual_timbrado"=>"Tiene un comprobante individual timbrado y vinculado al ticket.",
    "venta_con_devolucion"=>"El ticket tiene una devolución registrada.",
    "devolucion_del_dia"=>"Reembolso registrado en este día.",
    "turno_abierto"=>"El turno sigue abierto.",
    "importe_cero"=>"El importe es cero.",
    "partidas_no_cuadran"=>"El importe o la cantidad difiere de las partidas del ticket.",
    "pagos_no_cuadran"=>"Los pagos difieren del importe registrado.",
    "tarjeta_sin_tipo"=>"Hay un pago con tarjeta sin tipo registrado.",
    "vinculo_inconsistente"=>"No se pudo comprobar el folio o su vínculo con la sucursal.",
    "fiscal_por_verificar"=>"Revise el vínculo, el XML o el estado del comprobante individual.",
    "fiscal_cancelado"=>"El comprobante individual figura como cancelado. Revise el ticket."
  }.freeze

  def daily_global_review(query,offset=0,csv:nil)
    allow("gerencia","contabilidad")
    day=global_review_day(query["dia"])
    group=query.fetch("grupo","todos")
    order=query.fetch("orden","fecha")
    direction=query.fetch("direccion","asc")
    raise Invalid,"Grupo de revisión desconocido." unless (GROUPS+["todos"]).include?(group)
    raise Invalid,"Orden de revisión desconocido." unless %w[fecha folio total grupo].include?(order) && %w[asc desc].include?(direction)
    integer(offset)
    raise Invalid,"La exportación comienza en el primer registro." if csv && offset!=0

    db.transaction(read_only:true) do
      tables=global_review_tables
      computed_at=now
      summary=(GROUPS+["todos"]).to_h{|name|[name,(%w[documentos importe_centavos]+METHODS).to_h{|k|[k,0]}]}
      mismatches=0
      selected=0
      page=[]
      csv << HEADERS if csv
      sql,args=global_review_sql(day,tables,order,direction)
      # Fiscal proof is checked on the actual XML bytes in Ruby. To order by
      # its resulting group, stream each group in turn within ONE snapshot.
      passes=if order=="grupo" && group=="todos"
        direction=="asc" ? GROUPS.sort : GROUPS.sort.reverse
      else
        [group]
      end
      verified_globals={}
      passes.each_with_index do |pass,index|
        db.each_export_batch(sql,args) do |batch|
          batch.each do |raw|
            row=global_review_row(raw,verified_globals)
            if index==0
              [summary.fetch("todos"),summary.fetch(row.fetch("grupo"))].each do |bucket|
                bucket["documentos"]+=1
                bucket["importe_centavos"]+=row.fetch("total_centavos")
                METHODS.each{|field|bucket[field]+=row.fetch(field)}
              end
              mismatches+=1 if row.fetch("motivos").include?("pagos_no_cuadran")
            end
            next unless pass=="todos" || row.fetch("grupo")==pass
            if csv
              csv << HEADERS.map{|key|global_review_csv_value(row[key])}
            elsif selected>=offset && page.size<50
              page<<row
            end
            selected+=1
          end
        end
      end
      total=summary.fetch("todos")
      returned=summary.fetch("devoluciones").fetch("importe_centavos")
      net=total.fetch("importe_centavos")
      paid=METHODS.sum{|key|total.fetch(key)}
      {"dia"=>day.iso8601,"sucursal"=>location,"zona_horaria"=>ENV.fetch("ANAQUEL_ZONA","America/Mexico_City"),"calculado_en"=>computed_at,"grupo"=>group,
       "resumen"=>summary,"conciliacion"=>{"ventas_centavos"=>net-returned,"devoluciones_centavos"=>returned,"neto_centavos"=>net,
       "pagos_centavos"=>paid,"diferencia_centavos"=>paid-net,"documentos_con_diferencia"=>mismatches,"cuadra"=>paid==net && mismatches.zero?},
       "filas"=>page,"offset"=>offset,"siguiente"=>(offset+50 if !csv && selected>offset+page.size)}
    end
  end

  private

  def global_review_csv_value(value)
    return value.join("|") if value.is_a?(Array)
    return "'"+value if value.is_a?(String) && value.match?(/\A[=+@\-\t\r\n]/)
    value
  end

  def global_review_day(value)
    raise Invalid,"Indique el día como AAAA-MM-DD." unless value.is_a?(String) && value.match?(/\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z/)
    Date.iso8601(value)
  rescue ArgumentError
    raise Invalid,"El día indicado no existe."
  end

  def global_review_tables
    names=%w[invoice_requests invoice_request_documents fiscal_test_invoices sale_card_types fiscal_test_global_sales fiscal_test_globals]
    if db.postgres
      fields=db.rows("SELECT table_name,column_name FROM information_schema.columns WHERE table_schema='public' AND table_name IN ("+Array.new(names.size,"?").join(",")+")",*names)
      return fields.group_by{|r|r.fetch("table_name")}.transform_values{|rows|rows.map{|r|r.fetch("column_name")}}
    end
    names.each_with_object({}) do |name,found|
      fields=db.rows("PRAGMA table_info("+name+")").map{|r|r.fetch("name")}
      found[name]=fields unless fields.empty?
    end
  end

  def global_day_bounds(day)
    # Store boots using the branch's time zone. Native instants are stored in
    # UTC; bare second prefixes also include older UTC rows without fractions.
    [day,day+1].map{|d|Time.local(d.year,d.month,d.day).utc.strftime("%Y-%m-%dT%H:%M:%S")}
  end

  def global_review_sql(day,tables,order,direction,sales:nil)
    lo,hi=global_day_bounds(day)
    optional=[
      ["sale_card_types","ct","sale","ct.sale=s.id",%w[tarjeta_tipo]],
      ["invoice_requests","q","sale","q.sale=s.id",%w[id location rfc nombre cp regimen uso]],
      ["invoice_request_documents","proof","request_id","proof.request_id=q.id",%w[xml_sha]],
      ["fiscal_test_invoices","f","sale","f.sale=s.id",%w[state uuid xml_sha]],
      ["fiscal_test_global_sales","gs","sale","gs.sale=s.id",%w[global_id]],
      ["fiscal_test_globals","g","id","g.id=gs.global_id AND g.location=origin.location",%w[state location]]
    ]
    joins=optional.map do |name,alias_name,key,condition,fields|
      columns=tables[name]
      if columns && !columns.include?(key)
        raise Invalid,"El esquema fiscal no permite comprobar los vínculos de los tickets."
      end
      projection=([key]+fields).map{|field|columns && columns.include?(field) ? field : "CAST(NULL AS text) AS "+field}
      view="(SELECT "+projection.join(",")+(columns ? " FROM "+name : " WHERE 1=0")+")"
      "LEFT JOIN "+view+" "+alias_name+" ON "+condition
    end.join("\n")
    sort={"fecha"=>"e.fecha","folio"=>"e.folio","total"=>"e.total_centavos","grupo"=>"e.fecha"}.fetch(order)
    sql=<<~SQL
      WITH eventos AS (
        SELECT 'venta' AS tipo,s.id AS folio,s.id AS parent_id,t.id AS turno,s.at AS fecha,s.total AS total_centavos,
          t.closed AS cerrado,CAST(NULL AS text) AS articulo,CAST(NULL AS bigint) AS cantidad
        FROM sales s JOIN shifts t ON t.id=s.shift WHERE t.location=? AND s.at>=? AND s.at<?
        UNION ALL
        SELECT 'devolucion',r.id,r.sale,t.id,r.at,-r.amount,t.closed,r.book,r.quantity
        FROM refunds r JOIN shifts t ON t.id=r.shift WHERE t.location=? AND r.at>=? AND r.at<?
      )
      SELECT e.*,s.id AS venta,s.total AS total_venta,ct.tarjeta_tipo,
        CASE WHEN e.tipo='venta' THEN (SELECT SUM(l.price*l.quantity) FROM sale_lines l WHERE l.sale=s.id)
             ELSE -e.cantidad*l.price END AS importe_partidas,
        CASE WHEN e.tipo='devolucion' AND l.quantity<(
          SELECT SUM(overlap.quantity) FROM refunds overlap JOIN shifts ht ON ht.id=overlap.shift
          WHERE overlap.sale=s.id AND overlap.book=e.articulo AND ht.location=origin.location
        ) THEN 1 ELSE 0 END AS exceso,
        CASE WHEN (e.tipo='devolucion' AND (e.fecha<s.at OR EXISTS (
          SELECT 1 FROM sales same JOIN shifts st ON st.id=same.shift WHERE same.id=e.folio AND st.location=?
        ))) OR (e.tipo='venta' AND EXISTS (
          SELECT 1 FROM refunds same JOIN shifts st ON st.id=same.shift WHERE same.id=e.folio AND st.location=?
        )) THEN 1 ELSE 0 END AS folio_inconsistente,
        (SELECT COUNT(*) FROM refunds other JOIN shifts rt ON rt.id=other.shift WHERE other.sale=s.id AND rt.location=?) AS relacionadas,
        CASE WHEN e.tipo='venta' THEN COALESCE(pe.amount,0) ELSE -COALESCE(re.amount,0) END AS efectivo,
        CASE WHEN e.tipo='venta' THEN COALESCE(pt.amount,0) ELSE -COALESCE(rc.amount,0) END AS tarjeta,
        gs.sale AS reservada,g.id AS global_id,g.state AS global_estado,
        q.id AS solicitud,q.location AS solicitud_sucursal,q.rfc,q.nombre,q.cp,q.regimen,q.uso,
        proof.request_id AS proof_id,proof.xml_sha AS prueba,f.sale AS fiscal_venta,f.state AS fiscal_estado,f.uuid AS fiscal_uuid,
        f.xml_sha AS huella,#{( %w[original_b64 stamped_b64] - tables.fetch("fiscal_test_invoices",[])).empty? ? 1 : 0} AS esquema_xml
      FROM eventos e
      LEFT JOIN (sales s JOIN shifts origin ON origin.id=s.shift) ON s.id=e.parent_id AND origin.location=?
      LEFT JOIN sale_lines l ON l.sale=s.id AND l.book=e.articulo
      LEFT JOIN payments pe ON s.id=pe.sale AND pe.method='efectivo'
      LEFT JOIN payments pt ON s.id=pt.sale AND pt.method='tarjeta'
      LEFT JOIN refund_payments re ON re.refund=e.folio AND e.tipo='devolucion' AND re.method='efectivo'
      LEFT JOIN refund_payments rc ON rc.refund=e.folio AND e.tipo='devolucion' AND rc.method='tarjeta'
      #{joins}
      #{sales ? "WHERE e.tipo='venta' AND s.id IN ("+Array.new(sales.size,"?").join(",")+")" : ""}
      ORDER BY #{sort} #{order=="grupo" ? "ASC" : direction.upcase},e.fecha ASC,e.folio ASC,e.tipo ASC
    SQL
    [sql,[location,lo,hi,location,lo,hi,location,location,location,location]+Array(sales)]
  end

  def global_review_row(raw,verified_globals=nil)
    sale=raw.fetch("venta")
    refund=raw.fetch("tipo")=="devolucion"
    amount=raw.fetch("total_centavos")
    cash,card=raw.values_at("efectivo","tarjeta")
    methods=[cash,0,0,0]
    methods[{"debito"=>1,"credito"=>2}.fetch(raw["tarjeta_tipo"],3)]=card
    issues=[]
    issues<<"vinculo_inconsistente" unless invoice_uuid?(sale) && invoice_uuid?(raw["folio"]) && raw["folio_inconsistente"].zero?
    issues<<"turno_abierto" unless raw["cerrado"]
    issues<<"importe_cero" if amount.zero?
    issues<<"partidas_no_cuadran" unless raw["importe_partidas"] && amount==raw["importe_partidas"].to_i && raw["exceso"].zero?
    issues<<"pagos_no_cuadran" unless amount==cash+card
    issues<<"tarjeta_sin_tipo" unless methods[3].zero?
    related=raw.fetch("relacionadas").to_i
    issues<<"venta_con_devolucion" if !refund && related>0
    request=raw["solicitud"]
    if request && (raw["solicitud_sucursal"]!=location || !invoice_uuid?(request))
      issues<<"vinculo_inconsistente"
      request=nil
    end
    state,reason=global_individual_state(raw,request)
    issues<<reason if %w[fiscal_por_verificar fiscal_cancelado].include?(reason)
    if raw["reservada"]
      if raw["global_id"] && !request && state=="sin_solicitud"
        state,reason=case raw["global_estado"]
        when "preparado" then ["global_preparada","global_preparada"]
        when "timbrado"
          id=raw.fetch("global_id")
          checked=verified_globals && verified_globals.fetch(id){verified_globals[id]=global_review_stamp_valid?(id)}
          checked ? ["global_timbrada","global_timbrada"] : ["global_por_verificar","global_por_verificar"]
        else ["global_por_verificar","global_por_verificar"]
        end
      else
        issues<<"vinculo_inconsistente"
        state="por_verificar"
      end
    end
    group=if refund then "devoluciones"
    elsif raw["global_id"] && !issues.include?("vinculo_inconsistente") then "globales"
    elsif issues.any? then "revisar"
    elsif request then "individuales"
    else "candidatos" end
    reasons=(issues+[reason,("devolucion_del_dia" if refund)]).compact.uniq
    row=raw.slice("tipo","folio","venta","turno","fecha","total_centavos")
    row.merge!(METHODS.zip(methods).to_h)
    row.merge("grupo"=>group,"global_id"=>raw["global_id"],"estado_fiscal"=>state,"solicitud"=>request,"devoluciones_relacionadas"=>related,
      "motivos"=>reasons,"motivos_texto"=>reasons.map{|k|REASONS.fetch(k)})
  end

  def global_review_stamp_valid?(id)
    require_relative "global_worker"
    begin
      !Fiscal::GlobalWorker.new(db).verified_stamped_bytes(id).empty?
    rescue Fiscal::ContractError,ArgumentError
      false
    end
  rescue LoadError
    false
  end

  def global_individual_state(raw,request)
    unless raw["fiscal_venta"] || raw["proof_id"]
      return ["por_verificar","fiscal_por_verificar"] if raw["solicitud"] && !request
      return request ? ["solicitud_pendiente","solicitud_individual"] : ["sin_solicitud",nil]
    end
    state=raw["fiscal_estado"]
    if request && raw["prueba"] && raw["prueba"]==raw["huella"] && raw["esquema_xml"]==1 && %w[timbrado preparado cancelado].include?(state) && global_xml_bound?(raw)
      return ["individual_timbrado","individual_timbrado"] if state=="timbrado"
      return ["individual_preparado","individual_preparado"] if state=="preparado"
      return ["cancelado","fiscal_cancelado"]
    end
    ["por_verificar","fiscal_por_verificar"]
  end

  def global_xml_bound?(raw)
    require_relative "credit_worker"
    # Fetch at most one pair of XMLs at a time, after screening the metadata.
    # A 500-row report cursor must never retain 500 large signed documents.
    files=db.one("SELECT original_b64,stamped_b64 FROM fiscal_test_invoices WHERE sale=? AND xml_sha=?",raw.fetch("venta"),raw.fetch("prueba"))
    return false unless files
    bytes=decode_invoice_attachment(files["original_b64"])
    return false unless Digest::SHA256.hexdigest(bytes)==raw["prueba"]
    ns=Fiscal::CreditWorker::NS
    original=global_fiscal_xml(bytes)
    return false unless original && original.xpath(".//t:TimbreFiscalDigital",ns).empty?
    sale=raw.fetch("venta")
    return false unless invoice_uuid?(sale) && [sale,sale.delete("-").upcase].include?(original["Folio"]) &&
      original["TipoDeComprobante"]=="I" && original["Moneda"]=="MXN" &&
      %w[Sello Certificado NoCertificado].all?{|attr|!original[attr].to_s.empty?} &&
      original["Total"].to_s.match?(/\A\d{1,18}(?:\.\d{1,6})?\z/) && Rational(original["Total"])*100==raw["total_venta"]
    return false unless %w[rfc nombre cp regimen uso].all?{|key|!raw[key].to_s.empty?}
    validate_invoice_binding(original,raw.merge("sale"=>sale))
    if raw["fiscal_estado"]=="preparado"
      return raw["fiscal_uuid"].nil? && files["stamped_b64"].nil?
    end
    return false unless invoice_uuid?(raw["fiscal_uuid"]) && files["stamped_b64"].is_a?(String) && files["stamped_b64"].bytesize.between?(1,2*1024*1024)
    stamped=global_fiscal_xml(Base64.strict_decode64(files["stamped_b64"]))
    return false unless stamped
    stamps=stamped.xpath("./c:Complemento/t:TimbreFiscalDigital",ns)
    stamps.one? && stamped.xpath(".//t:TimbreFiscalDigital",ns).one? &&
      stamps.first["UUID"].to_s.upcase==raw["fiscal_uuid"].upcase && stamps.first["SelloCFD"]==original["Sello"] &&
      Fiscal::CreditWorker.same_fiscal_content?(original,stamped)
  rescue Invalid,ArgumentError,LoadError
    false
  end

  def global_fiscal_xml(bytes)
    doc=Nokogiri::XML(bytes){|cfg|cfg.strict.nonet}
    root=doc.root
    root if !doc.internal_subset && root && root.name=="Comprobante" && root.namespace&.href==Fiscal::Worker::CFDI && root["Version"]=="4.0"
  rescue Nokogiri::XML::SyntaxError
    nil
  end
end
