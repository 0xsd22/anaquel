require "date"

module HistoricalReporting
  HISTORY_MODES={
    "ventas"=>"dia DESC,tipo",
    "pagos"=>"dia DESC,forma,vinculo",
    "excepciones"=>"dia DESC,albaran::bigint DESC",
    "fiscal"=>"archivos::bigint DESC,resultado",
    "diferencias"=>"dia DESC,albaran::bigint DESC",
    "pedidos"=>"pedido::bigint,articulo::bigint",
    "consignaciones"=>"pendientes::bigint DESC,proveedor::bigint"
  }.freeze
  def history_publication
    return unless db.postgres && %w[gerencia contabilidad].include?(role)
    gate=db.one("SELECT to_regclass('public.pilot_hist_publicacion') IS NOT NULL AND to_regclass('public.pilot_opening') IS NOT NULL AS visible")
    return unless gate["visible"]
    db.one(<<~SQL,location)
      SELECT p.inicio,p.fin,(p.controles->'detalle_conciliado' IS NOT NULL) AS fuentes,
        (p.controles->'fiscal_conciliado' IS NOT NULL) AS fuentes_fiscales,
        (p.controles->'resumen_comercial' IS NOT NULL) AS resumen_comercial
      FROM public.pilot_hist_publicacion p JOIN public.pilot_opening o ON p.snapshot=o.snapshot
      WHERE p.singleton AND o.singleton AND o.center_code='10' AND p.location=?
    SQL
  end

  VOUCHER_REGISTERS=%w[todos actual historico].freeze
  VOUCHER_EXPIRY=%w[todos anterior mismo_dia posterior sin_fecha].freeze
  VOUCHER_FIELDS=%w[registro albaran_emision numdoc_emision tipo_vale tipo_documento fecha_documento_emision
    fecha_alta fecha_vencimiento vencimiento_al_corte importe_firmado_emision vinculo_origen albaran_origen
    numdoc_origen tipo_documento_origen fecha_documento_origen importe_firmado_origen fecha_aplicacion
    vinculo_aplicacion albaran_aplicacion numdoc_aplicacion tipo_documento_aplicacion fecha_documento_aplicacion
    importe_firmado_aplicacion pago_menciona_vale detalle_emision detalle_origen detalle_aplicacion].freeze

  def voucher_tables?(*names)
    slots=Array.new(names.size,"?").join(",")
    sql=db.postgres ? "SELECT count(*) AS n FROM information_schema.tables WHERE table_schema='public' AND table_name IN (#{slots})" :
      "SELECT count(*) AS n FROM sqlite_master WHERE type='table' AND name IN (#{slots})"
    db.one(sql,*names).fetch("n")==names.size
  end

  def voucher_filters(query)
    raise Invalid,"Filtro desconocido para los vales." unless (query.keys-%w[registro vencimiento albaran numdoc documento caso_devolucion offset orden direccion]).empty?
    register=query.fetch("registro","todos")
    expiry=query.fetch("vencimiento","todos")
    raise Invalid,"Registro de vales desconocido." unless VOUCHER_REGISTERS.include?(register)
    raise Invalid,"Fecha de vencimiento desconocida." unless VOUCHER_EXPIRY.include?(expiry)
    conditions={"v.location"=>location}
    conditions["v.registro"]=register unless register=="todos"
    conditions["v.vencimiento_al_corte"]=expiry unless expiry=="todos"
    %w[albaran numdoc].each do |key|
      next unless query.key?(key)
      conditions["v.#{key}_emision"]=voucher_number(query.fetch(key))
    end
    conditions
  end

  def voucher_number(raw)
    unless raw.is_a?(String) && raw.match?(/\A[0-9]{1,10}\z/) && raw.to_i<=2_147_483_647
      raise Invalid,"Escriba el número de documento completo."
    end
    raw.to_i
  end

  def voucher_case_ticket(id)
    raise Invalid,"Folio de revisión inválido." unless id.is_a?(String) && ArchivedReturnReviews::REVIEW_ID.match?(id)
    raise Forbidden unless voucher_tables?("archived_return_cases")
    record=db.one("SELECT snapshot,source_id,folio,dia,albaran FROM archived_return_cases WHERE id=? AND location=?",id,location) || raise(Forbidden)
    publication=archived_review_publication
    unless publication && publication.values_at("snapshot","corte_id")==record.values_at("snapshot","source_id")
      raise Invalid,"El ticket revisado y los documentos publicados corresponden a cortes distintos."
    end
    archived_ticket_header(record)
    record
  end

  def voucher_order(query)
    key=query.fetch("orden","emision")
    field={"emision"=>"v.fecha_documento_emision","registro"=>"v.registro","vencimiento"=>"v.fecha_vencimiento","importe"=>"v.importe_firmado_emision"}[key]
    direction=query.fetch("direccion","desc")
    raise Invalid,"Orden de los vales desconocido." unless field && %w[asc desc].include?(direction)
    fields=[field]
    if key=="importe" && !db.postgres
      # The SQLite rehearsal preserves four decimal places as text. Compare the
      # integer and signed fraction separately to avoid a lossy conversion to REAL.
      fields=["CAST(#{field} AS integer)","CAST(substr(#{field},instr(#{field},'.')+1) AS integer) * CASE WHEN #{field} LIKE '-%' THEN -1 ELSE 1 END"]
    end
    fields.map{|f|f+" "+direction.upcase+" NULLS LAST"}.join(",")+",v.albaran_emision DESC,v.registro"
  end

  def voucher_publication(schema)
    return unless voucher_tables?("pilot_hist_vales_publicacion")
    marker=db.one("SELECT corte,manifest FROM #{schema}pilot_hist_vales_publicacion WHERE location=?",location)
    return unless marker
    tables=%w[pilot_hist_vales_clientes pilot_biblio_publicacion pilot_opening]
    verified=voucher_tables?(*tables) && db.one(<<~SQL,location)
      SELECT 1 FROM #{schema}pilot_hist_vales_publicacion v JOIN #{schema}pilot_biblio_publicacion b
        ON b.location=v.location AND b.manifest=v.manifest AND b.archive_snapshot=v.archive_snapshot AND b.restore_identity=v.restore_identity
      JOIN #{schema}pilot_opening o ON o.singleton AND o.snapshot=v.manifest AND o.center_code='10'
      WHERE v.location=?
    SQL
    raise Invalid,"No se pudo verificar el registro de vales del archivo." unless verified
    marker
  end

  def voucher_row_sql(schema,crosslinks)
    VOUCHER_FIELDS.map do |field|
      case field
      when /\Adetalle_(emision|origen|aplicacion)\z/
        side=$1
        next "FALSE AS #{field}" unless crosslinks
        local=side=="emision" ? "" : "v.vinculo_#{side}='misma_sucursal' AND "
        type=side=="emision" ? "tipo_documento" : "tipo_documento_"+side
        "EXISTS(SELECT 1 FROM #{schema}pilot_hist_documentos d WHERE #{local}d.albaran=CAST(v.albaran_#{side} AS text)
           AND d.folio IS NOT DISTINCT FROM CAST(v.numdoc_#{side} AS text)
           AND d.dia IS NOT DISTINCT FROM CAST(v.fecha_documento_#{side} AS text)
           AND split_part(d.tipo,' · ',1) IS NOT DISTINCT FROM v.#{type}
           AND CAST(d.importe AS numeric) IS NOT DISTINCT FROM v.importe_firmado_#{side}) AS #{field}"
      when /\A(albaran|numdoc|tipo_documento|fecha_documento|importe_firmado)_(origen|aplicacion)\z/
        kind,side=$1,$2
        # A missing header leaves its raw reference useful for manual review.
        states=kind=="albaran" ? "('misma_sucursal','documento_no_localizado')" : "('misma_sucursal')"
        "CASE WHEN v.vinculo_#{side} IN #{states} THEN CAST(v.#{field} AS text) END AS #{field}"
      when "pago_menciona_vale"
        "v.#{field}"
      else
        "CAST(v.#{field} AS text) AS #{field}"
      end
    end.join(",")
  end

  def voucher_rows(batch)
    batch.each do |row|
      %w[pago_menciona_vale detalle_emision detalle_origen detalle_aplicacion].each do |flag|
        row[flag]=[true,1].include?(row.fetch(flag))
      end
    end
  end

  def historical_vouchers(query,offset=0)
    allow("gerencia","contabilidad")
    integer(offset,0,2_147_483_647)
    conditions=voucher_filters(query)
    document=voucher_number(query.fetch("documento")) if query.key?("documento")
    order=voucher_order(query)
    schema=db.postgres ? "public." : ""
    db.transaction(read_only:true) do
      reviewed=voucher_case_ticket(query.fetch("caso_devolucion")) if query.key?("caso_devolucion")
      if reviewed
        case_document=voucher_number(reviewed.fetch("albaran"))
        raise Invalid,"El documento no corresponde al ticket revisado." if document && document!=case_document
        document=case_document
      end
      marker=voucher_publication(schema)
      unless marker
        raise Invalid,"El registro de vales del archivo aún no está publicado." if block_given?
        next({"publicado"=>false,"corte"=>nil,"total"=>0,"filas"=>[],"siguiente"=>nil})
      end
      if reviewed && reviewed.fetch("snapshot")!=marker.fetch("manifest")
        raise Invalid,"La publicación de vales corresponde a otro corte."
      end
      detail=db.postgres && voucher_tables?("pilot_hist_documentos","pilot_hist_partidas") && history_publication&.fetch("fuentes")
      from=" FROM #{schema}pilot_hist_vales_clientes v WHERE "+conditions.keys.map{|k|k+"=?"}.join(" AND ")
      args=conditions.values
      if document
        from+=" AND (v.albaran_emision=? OR (v.vinculo_origen='misma_sucursal' AND v.albaran_origen=?)
                  OR (v.vinculo_aplicacion='misma_sucursal' AND v.albaran_aplicacion=?))"
        args.concat([document]*3)
      end
      sql="SELECT "+voucher_row_sql(schema,detail)+from+" ORDER BY "+order
      if block_given?
        db.each_export_batch(sql,args){|batch|yield voucher_rows(batch),marker.fetch("corte")}
      else
        total=db.one("SELECT count(*) AS n"+from,*args).fetch("n")
        page=voucher_rows(db.rows(sql+" LIMIT 50 OFFSET ?",*args,offset))
        result={"publicado"=>true,"corte"=>marker.fetch("corte"),"total"=>total,"filas"=>page,"siguiente"=>(offset+50 if offset+50<total)}
        result["ticket_revisado"]=reviewed.slice("folio","dia","albaran") if reviewed
        result
      end
    end
  end

  def write_voucher_csv(query,csv)
    header=["corte"]+VOUCHER_FIELDS
    historical_vouchers(query) do |batch,cut|
      csv<<header if header
      header=nil
      batch.each do |row|
        fields=VOUCHER_FIELDS.map do |field|
          value=row.fetch(field)
          if value.is_a?(String) && value.match?(/\A[[:space:]]*[=+@-]/) && !(field.start_with?("importe_firmado_") && value.match?(/\A-\d+\.\d{4}\z/))
            "'"+value
          else
            value
          end
        end
        csv<<[cut]+fields
      end
    end
    csv<<header if header
  end
  private :voucher_tables?,:voucher_filters,:voucher_number,:voucher_case_ticket,:voucher_order,:voucher_publication,:voucher_row_sql,:voucher_rows

  HIST_DOC="dia,tipo,folio,albaran,importe".freeze
  HIST_PAYMENT="dia,forma,asiento,partida,albaran,folio,tipo,importe".freeze
  def archived_cash_references(postings)
    return {} if postings.empty? || !db.postgres
    installed=db.one(<<~SQL)
      SELECT to_regclass('public.pilot_hist_caja_sin_documento') IS NOT NULL AND
        to_regclass('public.pilot_hist_caja_sin_documento_publicacion') IS NOT NULL AS referencias_caja
    SQL
    return {} unless installed.fetch("referencias_caja")
    placeholders=Array.new(postings.size,"?").join(",")
    rows=db.rows(<<~SQL,location,*postings)
      SELECT c.asiento,p.sha256,c.turno AS turno_origen,c.puesto AS puesto_origen,
        c.tipo_movimiento AS tipo_movimiento_origen,c.concepto AS concepto_origen,
        c.apertura AS apertura_turno_origen,c.cierre AS cierre_turno_origen,c.denominacion AS denominacion_origen
      FROM public.pilot_hist_caja_sin_documento c
      CROSS JOIN public.pilot_hist_caja_sin_documento_publicacion p
      JOIN public.pilot_hist_publicacion h ON h.singleton AND h.location=p.location AND h.snapshot=p.manifest
      JOIN public.pilot_opening o ON o.singleton AND o.center_code='10' AND o.snapshot=h.snapshot
      WHERE p.location=? AND c.asiento IN (#{placeholders})
        AND (SELECT count(*) FROM public.pilot_hist_caja_sin_documento_publicacion)=1
        AND NOT EXISTS (SELECT 1 FROM public.pilot_hist_cobros d WHERE d.asiento=c.asiento AND d.albaran IS NOT NULL)
    SQL
    rows.each_with_object({}) do |row,result|
      next unless row.delete("sha256").to_s.match?(/\A[0-9a-f]{64}\z/)
      result[row.delete("asiento")]=row
    end
  end
  private :archived_cash_references

  def historical_source(mode,query,offset)
    allow("gerencia","contabilidad")
    publication=history_publication
    raise Forbidden unless publication
    raise Invalid,"El detalle de origen aún no se ha publicado." unless publication["fuentes"]
    raise Invalid,"Paginación inválida" if offset.negative?
    case mode
    when "fiscal","comprobante"
      raise Invalid,"La revisión fiscal aún no se ha publicado." unless publication["fuentes_fiscales"]
      fields="archivo_sha,huella_xml,emision_xml,serie_xml,folio_xml,moneda_xml,importe_xml,tipo_xml,resultado,candidatos,documentos_verificados"
      if mode=="fiscal"
        args=[query.fetch("resultado")]
        summary=db.one("SELECT resultado,archivos FROM public.pilot_hist_fiscal WHERE resultado=?",*args)
        sql="SELECT "+fields+" FROM public.pilot_hist_xml_revision WHERE resultado=? ORDER BY emision_xml DESC,archivo_sha,huella_xml"
      else
        args=xml_source_keys(query)
        filter=" WHERE archivo_sha=? AND huella_xml=?"
        summary=db.one("SELECT "+fields+" FROM public.pilot_hist_xml_revision"+filter,*args)
        case query.fetch("seccion","candidatos")
        when "candidatos"
          sql="SELECT factura,fecha_origen,serie_origen,folio_origen,tipo_origen,importe_origen,procedencia FROM public.pilot_hist_xml_candidatos"+filter+" ORDER BY CAST(factura AS bigint)"
        when "documentos"
          sql="SELECT albaran,folio,tipo,dia,importe,tipo_vinculo FROM public.pilot_hist_xml_documentos"+filter+" ORDER BY CAST(albaran AS bigint)"
        else
          raise Invalid,"Sección de comprobante desconocida."
        end
      end
    when "ventas","pagos"
      date=query.fetch("dia")
      raise Invalid,"Escriba una fecha válida." unless date.to_s.match?(/\A\d{4}-\d{2}-\d{2}\z/) && Date.iso8601(date)
      if mode=="ventas"
        args=[date,query.fetch("tipo")]
        predicate="dia=? AND tipo=?"
        summary=db.one("SELECT * FROM public.pilot_hist_ventas WHERE "+predicate,*args)
        sql="SELECT "+HIST_DOC+" FROM public.pilot_hist_documentos WHERE comercial='1' AND "+predicate+" ORDER BY CAST(albaran AS bigint)"
      else
        args=[date,query.fetch("forma"),query.fetch("vinculo")]
        predicate="dia=? AND forma=? AND vinculo=?"
        summary=db.one("SELECT * FROM public.pilot_hist_pagos WHERE "+predicate,*args)
        sql="SELECT "+HIST_PAYMENT+" FROM public.pilot_hist_cobros WHERE "+predicate+" ORDER BY CAST(asiento AS bigint),CAST(partida AS bigint)"
      end
    when "documento"
      args=[source_number(query.fetch("albaran"))]
      summary=db.one("SELECT "+HIST_DOC+" FROM public.pilot_hist_documentos WHERE albaran=?",*args)
      case query.fetch("seccion","partidas")
      when "partidas"
        has_marker=db.postgres && db.one("SELECT to_regclass('public.pilot_hist_costos_publicacion') IS NOT NULL AS existe")["existe"]
        has_costs=has_marker && db.one(<<~SQL,location)
          SELECT 1 FROM public.pilot_hist_costos_publicacion c JOIN public.pilot_hist_publicacion h
            ON h.singleton AND h.snapshot=c.manifest AND h.location=c.location WHERE c.location=?
        SQL
        fields="p.linea,p.articulo,p.titulo,p.cantidad,p.precio,p.descuento,p.importe"
        cost_join=has_costs ? " LEFT JOIN public.pilot_hist_costos_partidas c USING(albaran,linea)" : ""
        fields+=",c.pmc AS costo_medio_origen" if has_costs
        sql="SELECT #{fields} FROM public.pilot_hist_partidas p#{cost_join} WHERE p.albaran=? ORDER BY CAST(p.linea AS bigint)"
      when "cobros"
        sql="SELECT "+HIST_PAYMENT+" FROM public.pilot_hist_cobros WHERE albaran=? ORDER BY CAST(asiento AS bigint),CAST(partida AS bigint)"
      else
        raise Invalid,"Sección de documento desconocida."
      end
    when "asiento"
      args=[source_number(query.fetch("asiento"))]
      summary=db.one("SELECT dia,asiento,albaran,folio,tipo,importe_asiento FROM public.pilot_hist_cobros WHERE asiento=? LIMIT 1",*args)
      sql="SELECT "+HIST_PAYMENT+" FROM public.pilot_hist_cobros WHERE asiento=? ORDER BY CAST(partida AS bigint)"
    else
      raise Invalid,"Consulta de origen desconocida."
    end
    raise Invalid,"No se encontró esa referencia en la publicación histórica." unless summary
    rows=db.rows(sql+" LIMIT 51 OFFSET ?",*args,offset)
    page=rows.first(50)
    if mode=="asiento" && summary["albaran"].nil?
      evidence=archived_cash_references([summary.fetch("asiento")])[summary.fetch("asiento")]
      summary.merge!(evidence) if evidence
    elsif mode=="pagos" && summary["vinculo"]=="Sin documento"
      evidence=archived_cash_references(page.select{|row|row["albaran"].nil?}.map{|row|row.fetch("asiento")}.uniq)
      page.each do |row|
        match=evidence[row.fetch("asiento")]
        row["denominacion_origen"]=match.fetch("denominacion_origen") if match && row["albaran"].nil?
      end
    end
    {"resumen"=>summary,"filas"=>page,"siguiente"=>rows.size>50}
  end

  # pilot_hist_documentos contains only the documents of the published branch.
  # An invoice linked to documents in more than one branch is not transferable.
  BRANCH_XML=<<~SQL.freeze
    SELECT x.* FROM public.pilot_hist_xml_revision x
    WHERE x.resultado='uuid_serie_folio_importe'
      AND EXISTS (SELECT 1 FROM public.pilot_hist_xml_documentos v
                  WHERE v.archivo_sha=x.archivo_sha AND v.huella_xml=x.huella_xml)
      AND NOT EXISTS (SELECT 1 FROM public.pilot_hist_xml_documentos v
                      WHERE v.archivo_sha=x.archivo_sha AND v.huella_xml=x.huella_xml
                        AND NOT EXISTS (SELECT 1 FROM public.pilot_hist_documentos d WHERE d.albaran=v.albaran))
  SQL

  def xml_source_keys(query)
    keys=query.values_at("archivo_sha","huella_xml")
    raise Invalid,"Referencia de archivo inválida." unless keys.all?{|v|v.is_a?(String) && v.match?(/\A[0-9a-f]{64}\z/)}
    keys
  end

  def verified_xml_for_branch?(pair)
    !!db.one("SELECT 1 FROM (#{BRANCH_XML}) x WHERE x.archivo_sha=? AND x.huella_xml=?",*xml_source_keys(pair))
  end

  def credit_note_publication
    installed=db.postgres && db.one(<<~SQL).fetch("installed")
      SELECT to_regclass('public.pilot_hist_xml_relaciones_publicacion') IS NOT NULL AND
        to_regclass('public.pilot_hist_xml_relaciones') IS NOT NULL AS installed
    SQL
    return unless installed
    db.one(<<~SQL,location)
      SELECT r.manifest,r.archivo_sha FROM public.pilot_hist_xml_relaciones_publicacion r
      JOIN public.pilot_hist_publicacion h ON h.singleton AND h.snapshot=r.manifest AND h.location=r.location
      WHERE r.location=?
    SQL
  end

  def historical_credit_notes(query,offset)
    allow("gerencia","contabilidad")
    raise Forbidden unless history_publication&.fetch("fuentes_fiscales",false)
    raise Invalid,"Paginación inválida." if offset.negative?
    pair=xml_source_keys(query) if query.key?("archivo_sha") || query.key?("huella_xml")
    result={"publicado"=>false,"total"=>0,"filas"=>[],"siguiente"=>false}
    db.transaction(read_only:true) do
      marker=credit_note_publication
      next result unless marker
      args=[location,marker.fetch("manifest"),marker.fetch("archivo_sha")]
      joins=<<~SQL
        FROM public.pilot_hist_xml_relaciones r
        JOIN (#{BRANCH_XML}) e ON e.archivo_sha=r.archivo_sha AND e.huella_xml=r.egreso_sha
        JOIN (#{BRANCH_XML}) i ON i.archivo_sha=r.archivo_sha AND i.huella_xml=r.ingreso_sha
        WHERE r.location=? AND r.manifest=? AND r.archivo_sha=? AND r.tipo_relacion='01'
          AND e.tipo_xml='E' AND i.tipo_xml='I' AND i.moneda_xml=e.moneda_xml
      SQL
      if pair
        joins+=" AND r.archivo_sha=? AND (r.egreso_sha=? OR r.ingreso_sha=?)"
        args.concat([pair.first,pair.last,pair.last])
      end
      total=db.one("SELECT count(*) AS total "+joins,*args).fetch("total").to_i
      rows=db.rows(<<~SQL,*args,offset)
        SELECT r.archivo_sha,r.egreso_sha,r.ingreso_sha,r.tipo_relacion,e.moneda_xml AS moneda,
          e.serie_xml AS egreso_serie,e.folio_xml AS egreso_folio,e.emision_xml AS egreso_fecha,e.importe_xml AS egreso_importe,
          i.serie_xml AS ingreso_serie,i.folio_xml AS ingreso_folio,i.emision_xml AS ingreso_fecha,i.importe_xml AS ingreso_importe
        #{joins} ORDER BY e.emision_xml DESC,r.egreso_sha,r.ingreso_sha LIMIT 50 OFFSET ?
      SQL
      {"publicado"=>true,"total"=>total,"filas"=>rows,"siguiente"=>offset+rows.size<total}
    end
  end

  def source_number(value)
    raise Invalid,"Referencia de origen inválida." unless value.to_s.match?(/\A-?(?:0|[1-9]\d{0,18})\z/)
    value
  end

  GLOBAL_STATES={
    "mayor"=>["diferencia_mayor_un_centavo"],"centavo"=>["diferencia_hasta_un_centavo"],
    "no_comparable"=>%w[sin_folio_explicito sin_ticket_cn folio_cn_ambiguo sin_importe_ticket],
    "exacto"=>["importe_exacto"]
  }.freeze
  GLOBAL_MONEY=%w[importe_ticket_origen importe_conceptos_xml descuento_xml traslados_xml retenciones_xml importe_xml
    diferencia_xml_menos_ticket importe_partidas_origen importe_cobros_origen].freeze
  GLOBAL_ORDER={"severidad"=>"s.gravedad","dia_xml"=>"s.dia_xml","factura"=>"s.folio_xml","ticket"=>"s.folio_ticket",
    "conceptos"=>"s.conceptos","importe_xml"=>"s.importe_xml","importe_ticket_origen"=>"s.importe_ticket_origen",
    "diferencia"=>"s.diferencia_xml_menos_ticket","magnitud"=>"ABS(s.diferencia_xml_menos_ticket)"}.freeze

  def global_invoice_tables?
    db.postgres && db.one(<<~SQL).fetch("installed")
      SELECT to_regclass('public.pilot_hist_globales_publicacion') IS NOT NULL AND
        to_regclass('public.pilot_hist_globales_tickets') IS NOT NULL AND
        to_regclass('public.pilot_hist_globales_facturas') IS NOT NULL AS installed
    SQL
  end

  def global_invoice_publication
    return unless global_invoice_tables?
    active=<<~SQL
      SELECT p.snapshot,p.archivo_sha FROM public.pilot_hist_globales_publicacion p
      JOIN public.pilot_hist_publicacion h ON h.singleton AND h.location=p.location AND h.snapshot=p.snapshot
      JOIN public.pilot_opening o ON o.singleton AND o.snapshot=p.snapshot AND o.center_code='10'
    SQL
    marker=db.one(active+" WHERE p.location=?",location)
    raise Forbidden if !marker && db.one(active+" WHERE p.location<>? LIMIT 1",location)
    marker if marker && history_publication&.fetch("fuentes_fiscales",false)
  end

  def historical_global_invoices(query,offset,&export)
    allow("gerencia","contabilidad")
    integer(offset,0,2_147_483_647)
    severity=query.fetch("severidad","discrepancias")
    statuses=case severity
      when "todos" then []
      when "discrepancias" then GLOBAL_STATES.values_at("mayor","centavo","no_comparable").flatten
      else GLOBAL_STATES.fetch(severity){raise Invalid,"Seleccione una gravedad válida."}
    end
    where=[]
    args=[]
    unless statuses.empty?
      where<<"r.estado IN ("+Array.new(statuses.size,"?").join(",")+")"
      args.concat(statuses)
    end
    {"factura"=>"x.folio_xml","ticket"=>"r.folio_ticket","huella_xml"=>"r.huella_xml","archivo_sha"=>"r.archivo_sha"}.each do |field,column|
      next unless query.key?(field)
      value=query[field]
      valid=field=="archivo_sha" || field=="huella_xml" ? value.is_a?(String) && value.match?(/\A[0-9a-f]{64}\z/) :
        value.is_a?(String) && value.size.between?(1,120) && !value.match?(/[[:cntrl:]]/)
      raise Invalid,"Referencia de documento inválida." unless valid
      where<<column+"=?";args<<value
    end
    if query.key?("ordinal")
      ordinal=query["ordinal"].to_s
      raise Invalid,"Indique la factura y una posición válida." unless query.key?("huella_xml") && ordinal.match?(/\A[1-9][0-9]{0,8}\z/)
      where<<"r.ordinal=?";args<<ordinal.to_i
    end
    order=TableOrder.sql(query,GLOBAL_ORDER,"s.gravedad DESC,ABS(s.diferencia_xml_menos_ticket) DESC NULLS LAST,s.dia_xml DESC,s.huella_xml,s.ordinal")
    empty=%w[facturas conceptos exactos centavo mayores no_comparables comparables].to_h{|k|[k,0]}
    %w[importe_xml importe_xml_comparable importe_tickets_comparables diferencia magnitud].each{|k|empty[k]=nil}
    db.transaction(read_only:true) do
      marker=global_invoice_publication
      raise Invalid,"La conciliación de facturas globales aún no está publicada." if export && !marker
      next({"publicado"=>false,"total"=>0,"siguiente"=>false,"totales"=>empty,"filas"=>[]}) unless marker
      scope=<<~SQL
        WITH invoices AS MATERIALIZED (
          SELECT f.archivo_sha,f.huella_xml,f.albaran_rt,f.folio_rt,x.serie_xml,x.folio_xml
          FROM public.pilot_hist_globales_facturas f JOIN (#{BRANCH_XML}) x
            ON x.archivo_sha=f.archivo_sha AND x.huella_xml=f.huella_xml AND x.tipo_xml='I' AND x.moneda_xml='MXN' AND CAST(x.documentos_verificados AS integer)=1
          JOIN public.pilot_hist_xml_documentos v ON v.archivo_sha=f.archivo_sha AND v.huella_xml=f.huella_xml AND v.albaran=f.albaran_rt AND v.tipo_vinculo='documento_resumen'
          JOIN public.pilot_hist_documentos d ON d.albaran=f.albaran_rt AND d.folio IS NOT DISTINCT FROM f.folio_rt AND d.tipo LIKE 'RT · %'
          WHERE f.location=? AND f.archivo_sha=?
        ), selected AS (
          SELECT r.archivo_sha,r.huella_xml,x.serie_xml,x.folio_xml,x.albaran_rt,x.folio_rt,
            r.dia_xml,r.version,r.ordinal,r.folio_ticket,r.albaran,r.dia_ticket,r.estado,r.conceptos,r.candidatos_cn,
            #{GLOBAL_MONEY.map{|field|"r."+field}.join(",")},
            CASE r.estado WHEN 'importe_exacto' THEN 0 WHEN 'diferencia_hasta_un_centavo' THEN 1
              WHEN 'diferencia_mayor_un_centavo' THEN 2 ELSE 3 END AS gravedad
          FROM public.pilot_hist_globales_tickets r JOIN invoices x ON x.archivo_sha=r.archivo_sha AND x.huella_xml=r.huella_xml
          LEFT JOIN public.pilot_hist_documentos t ON t.albaran=r.albaran AND t.folio=r.folio_ticket AND t.tipo LIKE 'CN · %'
          WHERE r.location=? AND (r.albaran IS NULL OR (r.candidatos_cn=1 AND t.albaran IS NOT NULL))
          #{where.empty? ? "" : "AND "+where.join(" AND ")}
        )
      SQL
      binds=[location,marker.fetch("archivo_sha"),location,*args]
      page_sql=scope+<<~SQL
        SELECT archivo_sha,huella_xml,serie_xml,folio_xml,albaran_rt,folio_rt,CAST(dia_xml AS text) AS dia_xml,version,ordinal,folio_ticket,albaran,
          CAST(dia_ticket AS text) AS dia_ticket,estado,conceptos,candidatos_cn,#{GLOBAL_MONEY.map{|field|"CAST(s.#{field} AS text) AS #{field}"}.join(",")}
        FROM selected s ORDER BY #{order}
      SQL
      if export
        db.each_export_batch(page_sql,binds,&export)
        next
      end
      totals=db.one(scope+<<~SQL,*binds)
        SELECT count(*) AS total,count(DISTINCT huella_xml) AS facturas,COALESCE(sum(conceptos),0) AS conceptos,
          count(CASE WHEN gravedad=0 THEN 1 END) AS exactos,count(CASE WHEN gravedad=1 THEN 1 END) AS centavo,
          count(CASE WHEN gravedad=2 THEN 1 END) AS mayores,count(CASE WHEN gravedad=3 THEN 1 END) AS no_comparables,
          count(diferencia_xml_menos_ticket) AS comparables,
          CAST(COALESCE(sum(importe_xml),0) AS text) AS importe_xml,
          CAST(sum(CASE WHEN diferencia_xml_menos_ticket IS NOT NULL THEN importe_xml END) AS text) AS importe_xml_comparable,
          CAST(sum(CASE WHEN diferencia_xml_menos_ticket IS NOT NULL THEN importe_ticket_origen END) AS text) AS importe_tickets_comparables,
          CAST(sum(diferencia_xml_menos_ticket) AS text) AS diferencia,CAST(sum(ABS(diferencia_xml_menos_ticket)) AS text) AS magnitud
        FROM selected
      SQL
      total=totals.delete("total").to_i
      empty.each{|key,value|totals[key]=totals.fetch(key).to_i if value==0}
      rows=db.rows(page_sql+" LIMIT 50 OFFSET ?",*binds,offset)
      {"publicado"=>true,"total"=>total,"siguiente"=>offset+rows.length<total,"totales"=>totals,"filas"=>rows}
    end
  end

  HISTORY_PERIODS={
    "ventas"=>{"dia"=>"Fecha","tipo"=>"Tipo de documento","documentos"=>"Documentos","positivos"=>"Importes positivos","negativos"=>"Importes negativos","neto"=>"Neto"},
    "pagos"=>{"dia"=>"Fecha","forma"=>"Forma de pago","vinculo"=>"Vínculo","partidas"=>"Partidas","entradas"=>"Positivos de origen","salidas"=>"Negativos de origen","neto"=>"Neto"}
  }.freeze

  def history_period(query,publication,extended:)
    if extended && !query.key?("desde") && !query.key?("hasta")
      return publication.values_at("inicio","fin")
    end
    bounds=[query.fetch("desde"),query.fetch("hasta")]
    raise Invalid,"Escriba fechas válidas." unless bounds.all?{|v|v.to_s.match?(/\A\d{4}-\d{2}-\d{2}\z/)}
    first,last=bounds.map{|v|Date.iso8601(v)}
    raise Invalid,"La fecha final debe ser posterior o igual a la inicial." if first>last
    if extended
      raise Invalid,"Fecha fuera de alcance." unless first.year>=1900 && last.year<=2100
      # Preserve legacy one-year queries even when they cross publication bounds.
      # Longer calendar ranges must lie inside the known historical publication.
      if last-first>365 && (bounds[0]<publication.fetch("inicio") || bounds[1]>publication.fetch("fin"))
        raise Invalid,"Para consultar varios años, use las fechas del archivo publicado."
      end
    elsif last-first>365
      raise Invalid,"Consulte un período de hasta un año."
    end
    bounds
  end

  def history_period_totals(mode,query)
    allow("gerencia","contabilidad")
    publication=history_publication
    raise Forbidden unless publication
    HISTORY_PERIODS.fetch(mode)
    bounds=history_period(query,publication,extended:true)
    count=mode=="ventas" ? "documentos" : "partidas"
    amounts=mode=="ventas" ? %w[positivos negativos neto] : %w[entradas salidas neto]
    fields=[count,*amounts].map{|key|"CAST(COALESCE(SUM(CAST("+key+" AS NUMERIC)),0) AS TEXT) AS "+key}
    payment=mode=="pagos"
    sql="SELECT "+(payment ? "vinculo," : "")+"COUNT(*) AS grupos,"+fields.join(",")+" FROM public.pilot_hist_"+mode+" WHERE dia BETWEEN ? AND ?"
    rows=db.rows(sql+(payment ? " GROUP BY vinculo" : ""),*bounds)
    # PostgreSQL returns the exact numeric sum as text. Only the two payment
    # link subtotals need to be added in Ruby, without binary floating point.
    build=lambda do |parts|
      totals={count=>parts.sum{|r|Integer(r.fetch(count))}}
      amounts.each do |k|
        scaled=parts.sum(0){|r|Rational(r.fetch(k))*10_000}
        raise Invalid,"Precisión histórica inesperada." unless scaled.denominator==1
        whole,fraction=scaled.to_i.abs.divmod(10_000)
        totals[k]=format("%s%d.%04d",scaled.negative? ? "-" : "",whole,fraction)
      end
      totals
    end
    out={"desde"=>bounds[0],"hasta"=>bounds[1],"grupos"=>rows.sum{|r|Integer(r.fetch("grupos"))},"totales"=>build.call(rows)}
    if payment
      out["por_vinculo"]=["Con documento","Sin documento"].map{|label|{"vinculo"=>label}.merge(build.call(rows.select{|r|r["vinculo"]==label}))}
    end
    out
  end

  def history_period_csv(mode,query,csv)
    allow("gerencia","contabilidad")
    fields=HISTORY_PERIODS.fetch(mode)
    db.transaction(read_only:true) do
      publication=history_publication
      raise Forbidden unless publication
      bounds=history_period(query,publication,extended:true)
      csv << fields.values
      offset=0
      loop do
        batch=db.rows("SELECT "+fields.keys.join(",")+" FROM public.pilot_hist_"+mode+" WHERE dia BETWEEN ? AND ? ORDER BY "+HISTORY_MODES.fetch(mode)+" LIMIT 500 OFFSET ?",*bounds,offset)
        batch.each do |row|
          csv << fields.keys.map do |k|
            v=row[k]
            %w[tipo forma vinculo].include?(k) && v.to_s.match?(/\A(?:[\t\r\n]|\s*[=+@-])/) ? "'"+v : v
          end
        end
        break if batch.size<500
        offset+=batch.size
      end
    end
  end

  def historical_report(mode,query,offset)
    allow("gerencia","contabilidad")
    publication=history_publication
    raise Forbidden unless publication
    if publication["resumen_comercial"]
      return publication.merge("resumen_periodo"=>true,"facturas_globales"=>false,"balance"=>nil) if mode.nil?
      raise Forbidden unless %w[ventas pagos].include?(mode)
    end
    return publication.merge("resumen_periodo"=>true,"facturas_globales"=>!!global_invoice_publication,"balance"=>db.one("SELECT pedidos,unidades_pedidas,propuestas,unidades_propuestas FROM public.pilot_hist_balance")) if mode.nil?
    order=HISTORY_MODES.fetch(mode)
    args=[]
    predicate=""
    if %w[ventas pagos excepciones].include?(mode)
      args=history_period(query,publication,extended:HISTORY_PERIODS.key?(mode))
      predicate=" WHERE dia BETWEEN ? AND ?"
    end
    name=mode
    if mode=="diferencias"
      name="excepciones"
      predicate=" WHERE diferencia::numeric<>0"
    end
    rows=db.rows("SELECT * FROM public.pilot_hist_"+name+predicate+" ORDER BY "+order+" LIMIT 51 OFFSET ?",*args,offset)
    {"filas"=>rows.first(50),"siguiente"=>rows.size>50}
  end
end
