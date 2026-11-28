module FiscalProductReviews
  ACTION="facturacion/articulos/clasificacion"
  REVIEW_COLUMNS="revision,state,product_code,unit_code,unit_label,vat,reference,operator,at"
  MAP_FIELDS={"clave_prod_serv"=>"product_code","clave_unidad"=>"unit_code","unidad"=>"unit_label","iva"=>"vat"}.freeze
  VAT=%w[16 0 exento no_objeto].freeze

  def fiscal_product_classification(query)
    allow("contabilidad","gerencia")
    before=query["antes_de"]
    if before && !(before.is_a?(String) && before.match?(/\A[1-9][0-9]{0,9}\z/) && before.to_i<=2_147_483_647)
      raise Invalid,"Página del historial fiscal inválida."
    end
    db.transaction(read_only:true) do
      book=authorize_fiscal_product!(query["articulo"])
      fiscal_product_detail(book,before && before.to_i)
    end
  end

  def pending_fiscal_products(offset)
    allow("contabilidad","gerencia")
    raise Invalid,"Paginación inválida." unless offset.between?(0,2_147_483_647)
    db.transaction(read_only:true) do
      available,warning=fiscal_archive_publication
      result={"evidencia_publicada"=>available,"pendientes"=>0,"filas"=>[],"siguiente"=>nil}
      result["aviso_evidencia"]=warning if warning
      if available
        rows=db.rows(<<~SQL,location,offset)
          WITH pendientes AS MATERIALIZED (
            SELECT h.book AS articulo,b.code AS codigo,b.title AS titulo,s.quantity AS existencias,
              SUM(h.conceptos)::bigint AS conceptos,COUNT(*) AS combinaciones,MAX(h.hasta) AS hasta
            FROM public.pilot_hist_fiscal_articulos h
            JOIN stock s ON s.book=h.book AND s.location=h.location JOIN books b ON b.id=s.book
            WHERE h.location=? AND NOT EXISTS (
              SELECT 1 FROM fiscal_product_reviews r WHERE r.book=h.book AND r.location=h.location)
            GROUP BY h.book,b.code,b.title,s.quantity
          ), pagina AS (
            SELECT * FROM pendientes
            ORDER BY (existencias>0) DESC,conceptos DESC,hasta DESC,articulo COLLATE "C" LIMIT 20 OFFSET ?
          )
          SELECT t.total,p.articulo,p.codigo,p.titulo,p.existencias,p.conceptos,p.combinaciones,p.hasta::text AS hasta
          FROM (SELECT COUNT(*) AS total FROM pendientes) t LEFT JOIN pagina p ON TRUE
          ORDER BY (p.existencias>0) DESC,p.conceptos DESC,p.hasta DESC,p.articulo COLLATE "C"
        SQL
        total=rows.first.fetch("total")
        result["pendientes"]=total
        result["filas"]=rows.select{|r|r["articulo"]}.map{|r|r.reject{|key,_|key=="total"}}
        result["siguiente"]=offset+20 if total>offset+20
      end
      result
    end
  end

  def authorize_fiscal_product!(id,lock:false)
    allow("contabilidad","gerencia")
    raise Invalid,"Indique el artículo del catálogo." unless id.is_a?(String) && id.valid_encoding? && id.bytesize.between?(1,200) && !id.match?(/[[:cntrl:]]/)
    sql="SELECT b.id AS articulo,b.code AS codigo,b.title AS titulo FROM books b JOIN stock st ON st.book=b.id WHERE st.location=? AND b.id=?"
    sql+=" FOR UPDATE OF st" if lock && db.postgres
    db.one(sql,location,id) || (raise Invalid,"Artículo no disponible.")
  end

  def record_fiscal_product_classification(body)
    book=authorize_fiscal_product!(body["articulo"],lock:true)
    unless (body.keys-%w[articulo revision estado referencia clasificacion]).empty?
      raise Invalid,"Revise los campos de la clasificación fiscal."
    end
    id=book.fetch("articulo")
    previous=integer(body["revision"],0,2_147_483_646)
    conflict="La clasificación fiscal cambió. Vuelva a consultar la ficha."
    raise Invalid,conflict unless previous==fiscal_product_revision(id)
    state=body["estado"]
    raise Invalid,"Indique si aprueba o retira la clasificación." unless %w[aprobada retirada].include?(state)
    ref=fiscal_text(body["referencia"],120,"Indique una referencia de revisión de hasta 120 caracteres.")
    mapping=if state=="aprobada"
      validated_fiscal_mapping(body["clasificacion"])
    else
      raise Invalid,"Al retirar la clasificación omita los datos fiscales." if body.key?("clasificacion")
      {}
    end
    args=[location,id,previous+1,state]+mapping.values_at("clave_prod_serv","clave_unidad","unidad","iva")+[ref,operator,now]
    saved=db.one(<<~SQL,*args)
      INSERT INTO fiscal_product_reviews(location,book,revision,state,product_code,unit_code,unit_label,vat,reference,operator,at)
      VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(location,book,revision) DO NOTHING RETURNING revision
    SQL
    raise Invalid,conflict unless saved
    fiscal_product_detail(book,nil)
  end

  private

  def fiscal_product_revision(id)
    db.one("SELECT COALESCE(MAX(revision),0) AS revision FROM fiscal_product_reviews WHERE location=? AND book=?",location,id).fetch("revision")
  end

  def fiscal_text(value,length,message)
    raise Invalid,message unless value.is_a?(String) && value.valid_encoding? && !value.match?(/[[:cntrl:]]/) && value.strip.size.between?(1,length)
    value.strip
  end

  def validated_fiscal_mapping(values)
    unless values.is_a?(Hash) && (values.keys-MAP_FIELDS.keys).empty? &&
           values["clave_prod_serv"].is_a?(String) && values["clave_prod_serv"].match?(/\A[0-9]{8}\z/) &&
           values["clave_unidad"].is_a?(String) && values["clave_unidad"].match?(/\A[A-Z0-9]{2,3}\z/) &&
           VAT.include?(values["iva"])
      raise Invalid,"Indique la clave SAT de producto (8 dígitos), la clave de unidad y el tratamiento de IVA."
    end
    result=values.dup
    if result.key?("unidad")
      unit=fiscal_text(result["unidad"],20,"Revise la unidad de medida (máximo 20 caracteres).")
      raise Invalid,"La unidad de medida contiene un carácter no permitido en el CFDI." if unit.match?(/[|\uFFFE\uFFFF]/)
      result["unidad"]=unit
    end
    result
  end

  def fiscal_review_mapping(row)
    return unless row && row.fetch("state")=="aprobada"
    MAP_FIELDS.each_with_object({}){|(key,column),map|map[key]=row.fetch(column) unless row[column].nil?}
  end

  def fiscal_review_entry(row)
    {"revision"=>row.fetch("revision"),"estado"=>row.fetch("state"),"clasificacion"=>fiscal_review_mapping(row),
     "referencia"=>row.fetch("reference"),"operador"=>row.fetch("operator"),"fecha"=>row.fetch("at")}
  end

  def fiscal_product_detail(book,before)
    id=book.fetch("articulo")
    sql="SELECT "+REVIEW_COLUMNS+" FROM fiscal_product_reviews WHERE location=? AND book=?"
    history_sql=sql + (before ? " AND revision<?" : "") + " ORDER BY revision DESC LIMIT 51"
    history=db.rows(history_sql,location,id,*[before].compact)
    latest=before ? db.one(sql+" ORDER BY revision DESC LIMIT 1",location,id) : history.first
    page=history.first(50)
    available,rows,warning=fiscal_archive_suggestions(id)
    result=book.merge("sucursal"=>location,"revision"=>(latest ? latest.fetch("revision") : 0),
               "estado"=>(latest ? latest.fetch("state") : "sin_revisar"),"clasificacion"=>fiscal_review_mapping(latest),
               "historial"=>page.map{|r|fiscal_review_entry(r)},"siguiente"=>(history.size>50 ? page.last.fetch("revision") : nil),
               "evidencia_publicada"=>available,"evidencia"=>rows)
    result["aviso_evidencia"]=warning if warning
    result
  end

  def fiscal_archive_publication
    return [false,nil] unless db.postgres
    installed=db.one(<<~SQL)
      SELECT to_regclass('public.pilot_hist_fiscal_articulos_publicacion') IS NOT NULL AS marcador,
             to_regclass('public.pilot_hist_fiscal_articulos') IS NOT NULL AS filas,
             to_regclass('public.pilot_opening') IS NOT NULL AND to_regclass('public.pilot_hist_publicacion') IS NOT NULL
               AND to_regclass('public.pilot_hist_xml_revision') IS NOT NULL AS origen
    SQL
    return [false,nil] unless installed.fetch("marcador") || installed.fetch("filas")
    return [false,"La publicación de evidencia fiscal está incompleta."] unless installed.values.all?
    marker=db.one(<<~SQL,location)
      SELECT p.manifest,p.archivo_sha,
        EXISTS (SELECT 1 FROM public.pilot_opening o JOIN public.pilot_hist_publicacion h ON h.snapshot=o.snapshot
          WHERE o.singleton AND h.singleton AND o.center_code='10' AND o.snapshot=p.manifest AND h.location=p.location)
          AND EXISTS (SELECT 1 FROM public.pilot_hist_xml_revision x WHERE x.archivo_sha=p.archivo_sha)
          AND NOT EXISTS (SELECT 1 FROM public.pilot_hist_xml_revision x WHERE x.archivo_sha IS DISTINCT FROM p.archivo_sha) AS coincide
      FROM public.pilot_hist_fiscal_articulos_publicacion p WHERE p.location=?
    SQL
    return [false,nil] unless marker
    return [false,"La evidencia fiscal no coincide con el corte de apertura o con el archivo XML."] unless marker.fetch("coincide")
    [true,nil]
  end

  def fiscal_archive_suggestions(id)
    available,warning=fiscal_archive_publication
    return [false,[],warning] unless available
    rows=db.rows(<<~SQL,location,id)
      SELECT clave_prod_serv,clave_unidad,iva,conceptos,documentos,CAST(desde AS text) AS desde,CAST(hasta AS text) AS hasta
      FROM public.pilot_hist_fiscal_articulos WHERE location=? AND book=?
      ORDER BY conceptos DESC,clave_prod_serv,clave_unidad,iva
    SQL
    [true,rows]
  end

  # Called within the generation transaction while the native sale/request is
  # locked. A shared lock on each branch SKU serializes against review changes.
  def fiscal_mappings_for_sale(sale)
    if db.postgres
      db.rows(<<~SQL,location,sale,location)
        SELECT st.book FROM stock st JOIN sale_lines l ON l.book=st.book AND st.location=?
        JOIN sales s ON s.id=l.sale JOIN shifts t ON t.id=s.shift
        WHERE l.sale=? AND t.location=? ORDER BY st.book COLLATE "C" FOR SHARE OF st
      SQL
    end
    rows=db.rows(<<~SQL,location,sale,location)
      SELECT l.book,l.code,v.state,v.product_code,v.unit_code,v.unit_label,v.vat
      FROM sale_lines l JOIN sales s ON s.id=l.sale JOIN shifts t ON t.id=s.shift
      LEFT JOIN fiscal_product_reviews v ON v.book=l.book AND v.location=t.location AND v.revision=(
        SELECT MAX(r.revision) FROM fiscal_product_reviews r WHERE r.location=? AND r.book=l.book)
      WHERE l.sale=? AND t.location=? ORDER BY l.book
    SQL
    fallback=nil
    rows.each_with_object({}) do |row,map|
      id=row.fetch("book")
      mapping=case row["state"]
      when "retirada"
        raise FiscalProductUnmapped.new(id,"La clasificación fiscal de #{row.fetch('code')} fue retirada.")
      when "aprobada"
        fiscal_review_mapping(row)
      else
        fallback ||= yield
        fallback[id]
      end
      raise FiscalProductUnmapped.new(id,"Falta la clasificación fiscal de #{row.fetch('code')}.") unless mapping
      begin
        # Older server-side maps can contain descriptive fields outside the CFDI.
        approved=mapping.is_a?(Hash) ? mapping.slice(*MAP_FIELDS.keys) : mapping
        map[id]=validated_fiscal_mapping(approved)
      rescue Invalid
        raise FiscalProductUnmapped.new(id,"Revise las claves SAT y el IVA del artículo #{row.fetch('code')}.")
      end
    end
  end
end
