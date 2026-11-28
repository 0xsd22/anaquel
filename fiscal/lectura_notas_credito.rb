module RefundCreditNotes
  CREDIT_FIELDS = %w[devolucion venta solicitud uuid_ingreso total fecha estado uuid documento_disponible preparacion_habilitada].freeze
  CREDIT_SORT = %w[fecha devolucion venta total estado].freeze

  def refund_credit_notes(query,offset=0)
    allow("gerencia","contabilidad")
    raise Invalid,"Paginación inválida" unless offset.between?(0,2_147_483_647)
    term=query.fetch("q","").strip.downcase
    sort=query.fetch("ordenar","fecha")
    order=query.fetch("direccion",sort=="fecha" ? "desc" : "asc")
    raise Invalid,"Búsqueda de folio inválida" if term.size>100
    raise Invalid,"Orden de notas desconocido" unless CREDIT_SORT.include?(sort) && %w[asc desc].include?(order)
    condition=case query.fetch("estado","todas")
    when "todas" then "1=1"
    when "pendientes" then "estado='pendiente'"
    when "en_proceso" then "estado NOT IN ('pendiente','timbrado','cancelado')"
    when "finalizadas" then "estado IN ('timbrado','cancelado')"
    else raise Invalid,"Estado de nota desconocido"
    end
    args=[location]
    unless term.empty?
      pattern=term.gsub(/[!_%]/){|char|"!"+char}+"%"
      fields=%w[devolucion venta solicitud uuid_ingreso uuid]
      condition+=" AND ("+fields.map{|f|"LOWER("+f+") LIKE ? ESCAPE '!'"}.join(" OR ")+")"
      args.concat([pattern]*fields.size)
    end
    db.transaction(read_only:true) do
      installed=credit_tables?
      page=if installed
        sql="SELECT * FROM ("+credit_read_sql+") notes WHERE "+condition+" ORDER BY "+sort+" "+order.upcase+",devolucion ASC LIMIT 51 OFFSET ?"
        db.rows(sql,*args,offset)
      else
        []
      end
      {"filas"=>page.first(50).map {|row| credit_public_row(row).slice(*CREDIT_FIELDS)},
       "siguiente"=>page.size>50,"offset"=>offset,"preparacion_habilitada"=>!!(installed && credit_preparation_configured?)}
    end
  end

  # May run inside the idempotent write transaction.
  def refund_credit_note_summary(refund)
    allow("contabilidad","gerencia")
    credit_public_row(credit_read_one(refund)).slice(*CREDIT_FIELDS)
  end

  def refund_credit_note_detail(refund)
    allow("contabilidad","gerencia")
    db.transaction(read_only:true) do
      row=credit_public_row(credit_read_one(refund))
      row.merge(credit_generation_status(row))
    end
  end

  def refund_credit_note_xml(refund)
    allow("contabilidad","gerencia")
    row=db.transaction(read_only:true){credit_read_one(refund,artifact:true)}
    raise Invalid,"El XML timbrado de la nota aún no está disponible" unless row.fetch("descargable")==1 && invoice_uuid?(row["uuid"])
    require_relative "credit_worker"
    bytes=Base64.strict_decode64(row.fetch("stamped_b64"))
    original=Base64.strict_decode64(row.fetch("original_b64"))
    raise Invalid,"El XML original de la nota cambió" unless Digest::SHA256.hexdigest(original)==row.fetch("xml_sha")
    source=credit_xml_root(original,row)
    stamped=credit_xml_root(bytes,row)
    ns=Fiscal::CreditWorker::NS
    marks=stamped.xpath("./c:Complemento/t:TimbreFiscalDigital",ns)
    valid=source.xpath(".//t:TimbreFiscalDigital",ns).empty? && marks.size==1 &&
      stamped.xpath(".//t:TimbreFiscalDigital",ns).size==1 && marks.first["UUID"].to_s.upcase==row.fetch("uuid").upcase &&
      !source["Sello"].to_s.empty? && marks.first["SelloCFD"]==source["Sello"] &&
      row.fetch("uuid").upcase!=row.fetch("uuid_ingreso").upcase && Fiscal::CreditWorker.same_fiscal_content?(source,stamped)
    raise Invalid,"El XML timbrado difiere de la nota de crédito registrada" unless valid
    {bytes:bytes,uuid:row.fetch("uuid"),sha256:Digest::SHA256.hexdigest(bytes)}
  rescue ArgumentError
    raise Invalid,"El XML timbrado de la nota no se pudo leer"
  end

  private

  def credit_xml_root(bytes,row)
    doc=Nokogiri::XML(bytes){|options| options.strict.nonet}
    root=doc.root
    ns={"c"=>"http://www.sat.gob.mx/cfd/4"}
    valid=root && !doc.internal_subset && root.name=="Comprobante" && root.namespace&.href==ns["c"] &&
      root["TipoDeComprobante"]=="E" && root["Version"]=="4.0" && root["Moneda"]=="MXN"
    raise Invalid,"Se requiere el egreso registrado de esta devolución" unless valid
    groups=root.xpath("./c:CfdiRelacionados",ns)
    refs=root.xpath("./c:CfdiRelacionados/c:CfdiRelacionado",ns)
    valid=groups.size==1 && groups.first["TipoRelacion"]=="01" && refs.size==1 &&
      refs.first["UUID"].to_s.upcase==row.fetch("uuid_ingreso").upcase &&
      [row.fetch("devolucion"),row.fetch("devolucion").delete("-").upcase].include?(root["Folio"]) &&
      root["Total"].to_s.match?(/\A\d+(?:\.\d+)?\z/) && Rational(root["Total"])*100==row.fetch("total")
    raise Invalid,"El egreso no coincide con su factura o devolución" unless valid
    root
  rescue Nokogiri::XML::SyntaxError
    raise Invalid,"El XML de la nota no se pudo leer"
  end

  def credit_read_one(refund,artifact:false)
    raise Invalid,"Folio de devolución inválido" unless invoice_uuid?(refund)
    row=credit_tables? && db.one(credit_read_sql(artifact:artifact)+" AND r.id=?",location,refund)
    raise Invalid,"Devolución sin nota o factura de origen disponible" unless row
    row
  end

  def credit_generation_status(row)
    require_relative "firma_ensayo"
    return {"generacion_habilitada"=>false} unless row.fetch("preparacion_habilitada") && Fiscal::SandboxSigner.configured?
    require_relative "generar_egreso"
    refund=row.fetch("devolucion")
    source=refund_credit_worker.source(refund,location,lock:false)
    Fiscal::CreditGenerator.build(db:db,refund:refund,source:source,issued_at:Time.now.getlocal)
    {"generacion_habilitada"=>true}
  rescue Fiscal::CreditGenerator::Invalid=>error
    {"generacion_habilitada"=>false,"generacion_revision"=>error.message}
  rescue Fiscal::ContractError
    {"generacion_habilitada"=>false,"generacion_revision"=>"Revise la factura de ingreso original y el reembolso registrado."}
  end

  def credit_preparation_configured?
    ENV["ANAQUEL_FACTURA_ENSAYO"]=="1" && %w[SF_TEST_ISSUER SF_TEST_RECIPIENT].all?{|name| !ENV[name].to_s.strip.empty?}
  end

  def credit_public_row(row)
    row=row.dup
    row["preparacion_habilitada"]=row.delete("admite_preparacion")==1 && credit_preparation_configured?
    row["documento_disponible"]=row.delete("descargable")==1 && invoice_uuid?(row["uuid"])
    row
  end

  def credit_tables?
    if db.postgres
      db.one("SELECT to_regclass('public.fiscal_test_credit_notes') IS NOT NULL AND to_regclass('public.fiscal_test_invoices') IS NOT NULL AS ok").fetch("ok")
    else
      db.one("SELECT COUNT(*) AS n FROM sqlite_master WHERE type='table' AND name IN ('fiscal_test_credit_notes','fiscal_test_invoices')").fetch("n")==2
    end
  end

  def credit_read_sql(artifact:false)
    # A prior E retains its proof when the income subsequently changes state.
    # A misplaced E cannot stand in for a different sale, branch or invoice.
    <<~SQL
      SELECT r.id AS devolucion,s.id AS venta,i.id AS solicitud,f.uuid AS uuid_ingreso,r.amount AS total,
        r.at AS fecha,COALESCE(c.state,'pendiente') AS estado,c.uuid,
        r.book AS articulo,line.title AS titulo,line.code AS codigo,r.quantity AS cantidad,
        CASE WHEN c.refund IS NULL AND f.state='timbrado' THEN 1 ELSE 0 END AS admite_preparacion,
        CASE WHEN c.state IN ('timbrado','cancelado') AND c.uuid IS NOT NULL AND c.stamped_b64<>'' THEN 1 ELSE 0 END AS descargable
        #{",c.stamped_b64,c.original_b64,c.xml_sha" if artifact}
      FROM refunds r JOIN shifts turn ON turn.id=r.shift
      JOIN sales s ON s.id=r.sale JOIN shifts orig ON orig.id=s.shift AND orig.location=turn.location
      JOIN sale_lines line ON line.sale=s.id AND line.book=r.book
      JOIN invoice_requests i ON i.sale=s.id AND i.location=turn.location
      JOIN invoice_request_documents p ON p.request_id=i.id
      JOIN fiscal_test_invoices f ON f.sale=s.id AND f.xml_sha=p.xml_sha
      LEFT JOIN fiscal_test_credit_notes c ON c.refund=r.id
      WHERE turn.location=? AND r.amount>0 AND f.uuid IS NOT NULL AND f.stamped_b64<>''
        AND (c.refund IS NOT NULL OR f.state='timbrado')
        AND (c.refund IS NULL OR (c.sale=s.id AND c.request_id=i.id AND c.source_uuid=f.uuid AND c.source_xml_sha=p.xml_sha))
    SQL
  end
end
