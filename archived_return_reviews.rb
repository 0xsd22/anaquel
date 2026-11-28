require "date"
require "json"
require "digest"

module ArchivedReturnReviews
  CREATE_ARCHIVED_REVIEW="devoluciones/historicas/solicitudes".freeze
  RESOLVE_ARCHIVED_REVIEW="devoluciones/historicas/resolver".freeze
  REVIEW_ID=/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/.freeze
  ARCHIVE_TABLES=%w[pilot_opening pilot_hist_publicacion pilot_hist_documentos pilot_hist_partidas pilot_hist_cobros].freeze
  CASE_FIELDS="id,folio,dia,albaran,shift AS turno,operator AS operador,created_at AS creada,source_id AS corte_id,importe,estado,revision".freeze

  def archived_return_available?
    %w[caja gerencia].include?(role) && !archived_review_publication.nil?
  end

  def archived_review_schema
    db.postgres ? "public" : "main"
  end

  def archived_review_publication
    present=if db.postgres
      db.one("SELECT "+ARCHIVE_TABLES.map{|t|"to_regclass('public."+t+"') IS NOT NULL"}.join(" AND ")+" AS presente")["presente"]
    else
      db.one("SELECT count(*) AS n FROM sqlite_master WHERE type='table' AND name IN (?,?,?,?,?)",*ARCHIVE_TABLES)["n"]==ARCHIVE_TABLES.length
    end
    return unless present
    marker=db.one(<<~SQL,location)
      SELECT p.snapshot,p.controles FROM #{archived_review_schema}.pilot_hist_publicacion p JOIN #{archived_review_schema}.pilot_opening o ON p.snapshot=o.snapshot
      WHERE p.singleton AND o.singleton AND o.center_code='10' AND p.location=?
    SQL
    return unless marker
    controls=marker.fetch("controles")
    controls=JSON.parse(controls) if controls.is_a?(String)
    sha=[marker.fetch("snapshot")]+%w[documentos partidas cobros].map{|t|controls.dig(t,"sha256")}
    return unless sha.all?{|v|v.is_a?(String) && v.match?(/\A[0-9a-f]{64}\z/)}
    return unless %w[ventas pagos].all?{|t|controls.dig("detalle_conciliado",t,"diferencias")==0}
    {"snapshot"=>sha.first,"corte_id"=>Digest::SHA256.hexdigest(JSON.generate(sha))}
  end

  def historical_ticket_register!(turno=nil,lock:false)
    allow("caja","gerencia")
    shift=current_shift(lock)
    raise Invalid,"Abra su turno para consultar tickets anteriores." unless shift
    raise Forbidden if turno && shift.fetch("id")!=turno
    shift.fetch("id")
  end

  def archived_folio(value)
    raise Invalid,"Escriba el folio numérico completo del ticket." unless value.is_a?(String) && value.match?(/\A[0-9]{1,10}\z/)
    # The archived numdoc is a SQL integer; printed leading zeroes are formatting.
    Integer(value,10).to_s
  end

  def archived_albaran(value)
    raise Invalid,"Seleccione el documento de origen del ticket." unless value.is_a?(String) && value.match?(/\A[0-9]{1,10}\z/)
    value
  end
  def archived_sale_day(value)
    raise Invalid,"Escriba la fecha completa del ticket." unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
    Date.iso8601(value)
    value
  rescue ArgumentError
    raise Invalid,"Fecha de ticket inválida."
  end

  def archived_header_sql
    "SELECT albaran,folio,dia,importe FROM #{archived_review_schema}.pilot_hist_documentos WHERE comercial='1' AND tipo LIKE 'CN · %' AND folio=? AND dia=?"
  end
  def historical_register_matches(query,offset)
    db.transaction(read_only:true) do
      historical_ticket_register!(query["turno"])
      folio=archived_folio(query["folio"]);day=archived_sale_day(query["dia"])
      publication=archived_review_publication
      next({"publicado"=>false,"filas"=>[],"siguiente"=>nil}) unless publication
      records=db.rows(archived_header_sql+" ORDER BY CAST(albaran AS BIGINT) LIMIT 51 OFFSET ?",folio,day,offset)
      {"publicado"=>true,"corte_id"=>publication.fetch("corte_id"),"filas"=>records.first(50),"siguiente"=>records.size>50 ? offset+50 : nil}
    end
  end

  def archived_ticket_header(params)
    source=archived_albaran(params["albaran"])
    db.one(archived_header_sql+" AND albaran=?",archived_folio(params["folio"]),archived_sale_day(params["dia"]),source) ||
      raise(Invalid,"No se encontró ese ticket con el folio y la fecha indicados.")
  end
  def archived_original_payments(source)
    db.rows("SELECT forma,importe,asiento,partida FROM #{archived_review_schema}.pilot_hist_cobros WHERE albaran=? AND vinculo='Con documento' ORDER BY CAST(asiento AS BIGINT),CAST(partida AS BIGINT)",source)
  end

  def archived_ticket_lines(source,header_amount,requested:nil,offset:0)
    sql=<<~SQL
      SELECT l.linea,l.articulo,l.titulo,l.cantidad,l.precio,l.descuento,l.importe,
        CAST(COALESCE(u.usadas,0) AS BIGINT) AS solicitadas FROM #{archived_review_schema}.pilot_hist_partidas l
      LEFT JOIN (SELECT x.linea,SUM(x.requested_quantity) AS usadas FROM archived_return_lines x
        JOIN archived_return_cases c ON c.id=x.case_id WHERE c.location=? AND c.albaran=?
        AND c.estado IN ('pendiente','resuelta') GROUP BY x.linea) u ON CAST(l.linea AS BIGINT)=u.linea WHERE l.albaran=?
    SQL
    args=[location,source,source]
    if requested
      sql+=" AND l.linea IN ("+Array.new(requested.size,"?").join(",")+")"
      args.concat(requested.map(&:to_s))
    end
    sql+=" ORDER BY CAST(l.linea AS BIGINT)"
    unless requested
      sql+=" LIMIT 51 OFFSET ?"
      args<<offset
    end
    db.rows(sql,*args).each do |r|
      r["linea"]=Integer(r.fetch("linea").to_s,10)
      r["cantidad"]=Integer(r.fetch("cantidad").to_s,10) if r["cantidad"]
      r["solicitadas"]=r.fetch("solicitadas").to_i
      eligible=header_amount && Rational(header_amount)>0 && r["articulo"] && r["cantidad"].to_i>0 && r["importe"] && Rational(r["importe"])>0
      r["disponibles"]=eligible ? [r["cantidad"]-r["solicitadas"],0].max : 0
    end
  end

  def historical_register_ticket(query,offset)
    db.transaction(read_only:true) do
      historical_ticket_register!(query["turno"])
      publication=archived_review_publication || raise(Invalid,"No hay tickets anteriores publicados para esta tienda.")
      header=archived_ticket_header(query)
      lines=archived_ticket_lines(header.fetch("albaran"),header["importe"],offset:offset)
      header.merge("corte_id"=>publication.fetch("corte_id"),"partidas"=>lines.first(50),
        "pagos"=>archived_original_payments(header.fetch("albaran")),"siguiente"=>lines.size>50 ? offset+50 : nil)
    end
  end

  def authorize_archived_review!(action,body)
    if action==CREATE_ARCHIVED_REVIEW
      historical_ticket_register!(description(body,"turno"),lock:true)
    else
      allow("gerencia","contabilidad")
      raise Forbidden unless body["id"].is_a?(String) && db.one("SELECT id FROM archived_return_cases WHERE id=? AND location=?",body["id"],location)
    end
  end

  def file_archived_review(body)
    id=body.fetch("intento")
    raise Invalid,"Identificador de solicitud inválido." unless id.is_a?(String) && REVIEW_ID.match?(id)
    reason=description(body,"motivo")
    source=archived_albaran(body["albaran"])
    rows=body.fetch("partidas")
    raise Invalid,"Seleccione de 1 a 100 partidas." unless rows.is_a?(Array) && rows.size.between?(1,100)
    wanted=rows.map do |r|
      raise Invalid,"Revise la partida seleccionada." unless r.is_a?(Hash)
      [integer(r.fetch("linea"),0,2_147_483_647),integer(r.fetch("cantidad"),1)]
    end.sort
    raise Invalid,"La solicitud contiene una partida repetida." unless wanted.map(&:first).uniq.size==wanted.size
    signature=Digest::SHA256.hexdigest(JSON.generate([location,operator,body.fetch("turno"),archived_folio(body["folio"]),archived_sale_day(body["dia"]),source,body.fetch("corte_id"),wanted,reason]))
    if db.postgres
      db.rows("SELECT 1 FROM pg_advisory_xact_lock(657301,hashtext(?))",id)
      db.rows("SELECT 1 FROM pg_advisory_xact_lock(657302,hashtext(?))",JSON.generate([location,source]))
    end
    existing=db.one("SELECT intent_hash FROM archived_return_cases WHERE id=?",id)
    if existing
      raise Invalid,"El identificador corresponde a otra solicitud." unless existing["intent_hash"]==signature
      return archived_case_detail(id)
    end
    db.rows("SELECT 1 FROM pg_advisory_xact_lock_shared(78621501)") if db.postgres
    published=archived_review_publication
    raise Invalid,"El corte histórico cambió. Vuelva a buscar el ticket." unless published && published.fetch("corte_id")==body["corte_id"]
    header=archived_ticket_header(body)
    amounts=wanted.to_h
    lines=archived_ticket_lines(source,header["importe"],requested:amounts.keys)
    raise Invalid,"Alguna partida no pertenece al ticket." unless lines.size==amounts.size
    raise Invalid,"La cantidad supera las unidades disponibles para revisión." unless lines.all?{|r|amounts.fetch(r["linea"])<=r.fetch("disponibles")}
    args=[id,location,body.fetch("turno"),operator,now,published.fetch("snapshot"),published.fetch("corte_id"),source,header.fetch("folio"),header.fetch("dia"),header["importe"],JSON.generate(archived_original_payments(source)),reason,signature]
    db.rows("INSERT INTO archived_return_cases(id,location,shift,operator,created_at,snapshot,source_id,albaran,folio,dia,importe,pagos_json,motivo,intent_hash,estado,revision) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,'pendiente',1)",*args)
    lines.each do |r|
      db.rows("INSERT INTO archived_return_lines(case_id,linea,articulo,titulo,original_quantity,requested_quantity,precio,descuento,importe) VALUES(?,?,?,?,?,?,?,?,?)",
        id,r["linea"],r["articulo"],r["titulo"],r["cantidad"],amounts.fetch(r["linea"]),r["precio"],r["descuento"],r["importe"])
    end
    archived_case_detail(id)
  end

  def archived_case_list(query,offset)
    allow("gerencia","contabilidad")
    state=query.fetch("estado","pendiente")
    raise Invalid,"Estado de solicitud desconocido." unless %w[todos pendiente resuelta rechazada].include?(state)
    args=[location];where=["location=?"]
    unless state=="todos"
      where<<"estado=?";args<<state
    end
    if query["folio"] && !query["folio"].empty?
      where<<"folio=?";args<<archived_folio(query["folio"])
    end
    if query["dia"] && !query["dia"].empty?
      where<<"dia=?";args<<archived_sale_day(query["dia"])
    end
    rows=db.rows("SELECT "+CASE_FIELDS+" FROM archived_return_cases WHERE "+where.join(" AND ")+" ORDER BY created_at DESC,id LIMIT 51 OFFSET ?",*args,offset)
    {"filas"=>rows.first(50),"siguiente"=>rows.size>50 ? offset+50 : nil}
  end

  def archived_case_detail(id)
    allow("caja","gerencia","contabilidad")
    where="id=? AND location=?";args=[id,location]
    if role=="caja"
      where+=" AND shift=? AND operator=?";args+=[historical_ticket_register!,operator]
    end
    r=db.one("SELECT "+CASE_FIELDS+",motivo,pagos_json FROM archived_return_cases WHERE "+where,*args) || raise(Forbidden)
    r["pagos"]=JSON.parse(r.delete("pagos_json"))
    r["partidas"]=db.rows("SELECT linea,articulo,titulo,original_quantity AS cantidad_original,requested_quantity AS cantidad,precio,descuento,importe FROM archived_return_lines WHERE case_id=? ORDER BY linea",id)
    r["resolucion"]=db.one("SELECT estado,referencia,operator AS operador,at AS fecha,revision FROM archived_return_decisions WHERE case_id=? AND revision=?",id,r["revision"])
    r
  end

  def resolve_archived_review(body)
    state=body.fetch("estado")
    raise Invalid,"Resolución inválida." unless %w[resuelta rechazada].include?(state)
    ref=description(body,"referencia")
    revision=integer(body.fetch("revision"),1)
    id=body.fetch("id")
    row=db.one("SELECT revision,estado FROM archived_return_cases WHERE id=? AND location=?"+db.lock,id,location) || raise(Forbidden)
    raise Invalid,"La solicitud ya fue revisada. Actualice el detalle." unless row["estado"]=="pendiente" && row["revision"]==revision
    db.rows("UPDATE archived_return_cases SET estado=?,revision=? WHERE id=?",state,revision+1,id)
    db.rows("INSERT INTO archived_return_decisions(case_id,revision,estado,referencia,operator,at) VALUES(?,?,?,?,?,?)",id,revision+1,state,ref,operator,now)
    archived_case_detail(id)
  end
  private :archived_review_schema, :archived_review_publication, :historical_ticket_register!,
          :archived_folio, :archived_albaran, :archived_sale_day, :archived_header_sql, :archived_ticket_header,
          :archived_original_payments, :archived_ticket_lines, :authorize_archived_review!,
          :file_archived_review, :resolve_archived_review
end
