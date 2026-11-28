require "base64"

module SupplierImports
  MAX_BYTES=5*1024*1024
  JSON_LIMIT=((MAX_BYTES+2)/3)*4+4096
  KINDS=%w[recepcion devolucion_proveedor].freeze

  def preview_supplier_import(body)
    allow("almacen","gerencia")
    kind=body["tipo"]
    raise Invalid,"Seleccione recepción o devolución a proveedor" unless KINDS.include?(kind)
    name,bytes,encoded,sha=decode_original_upload(body)
    key=[location,kind,sha]
    existing=db.one(<<~SQL,*key)
      SELECT i.id,i.stock_document,r.import_id AS reviewed FROM supplier_imports i
      LEFT JOIN supplier_import_reviews r ON r.import_id=i.id WHERE i.location=? AND i.kind=? AND i.file_sha=?
    SQL
    if existing
      # Explicitly uploading the same PDF can upgrade an untouched draft parsed by the generic reader.
      candidate=!existing["stock_document"] && !existing["reviewed"] && File.extname(name).downcase==".pdf"
      begin
        replacement=read_supplier_document(name,bytes) if candidate
      rescue Invalid
        # A parser upgrade must not prevent retrieving an existing draft and retaining its exact original.
        replacement=nil
      end
      db.transaction do
        check_agent_write!
        record=import_record(existing.fetch("id"),true)
        retain_original(record,name,bytes,encoded,sha)
        if replacement && replacement["tipo_referencia"]=="Entrega SAP" && !record["stock_document"] && !record.key?("revision")
          db.rows("DELETE FROM supplier_import_lines WHERE import_id=?",record["id"])
          store_parsed_supplier_document(record["id"],replacement)
        end
        audit_agent_write("inventario/importaciones/previsualizar",record.fetch("id"))
      end
      return supplier_import_detail(existing.fetch("id"))
    end
    document=read_supplier_document(name,bytes)
    id=db.transaction do
      check_agent_write!
      new_id=SecureRandom.uuid
      inserted=db.one(<<~SQL,new_id,*key,name,now,operator)
        INSERT INTO supplier_imports(id,location,kind,file_sha,filename,created_at,created_by)
        VALUES(?,?,?,?,?,?,?) ON CONFLICT(location,kind,file_sha) DO NOTHING RETURNING id
      SQL
      retained_id=if inserted
        store_parsed_supplier_document(new_id,document)
        new_id
      else
        db.one("SELECT id FROM supplier_imports WHERE location=? AND kind=? AND file_sha=?",*key).fetch("id")
      end
      retain_original(import_record(retained_id,true),name,bytes,encoded,sha)
      audit_agent_write("inventario/importaciones/previsualizar",retained_id)
      retained_id
    end
    supplier_import_detail(id)
  end

  ORIGINAL_MIMES={
    ".xlsx"=>"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    ".xls"=>"application/vnd.ms-excel",".pdf"=>"application/pdf"
  }.freeze
  ORIGINAL_METADATA=<<~SQL.freeze
    CASE WHEN EXISTS (
      SELECT 1 FROM supplier_import_originals link JOIN supplier_original_objects object ON object.sha256=link.sha256
      WHERE link.import_id=i.id AND link.sha256=i.file_sha
    ) THEN 1 ELSE 0 END AS original_disponible
  SQL

  def supplier_receipt_reference(query)
    db.transaction(read_only:true) do
      {"recepcion_existente"=>existing_supplier_receipt_reference(query["proveedor"],query["referencia"])}
    end
  end

  def restore_supplier_original(id,body)
    allow("almacen","gerencia")
    db.transaction do
      check_agent_write!
      record=import_record(id,true)
      name,bytes,encoded,sha=decode_original_upload(body)
      retain_original(record,name,bytes,encoded,sha)
      audit_agent_write("inventario/importaciones/original",id)
    end
    supplier_import_detail(id)
  end

  def supplier_original_file(id)
    allow("almacen","gerencia","contabilidad")
    db.transaction(read_only:true) do
      record=import_record(id)
      raise Forbidden if role=="contabilidad" && !record["stock_document"]
      object=db.one(<<~SQL,id)
        SELECT l.sha256,o.byte_size,o.content_b64 FROM supplier_import_originals l
        LEFT JOIN supplier_original_objects o ON o.sha256=l.sha256 WHERE l.import_id=?
      SQL
      next nil unless object
      size=object["byte_size"];encoded=object["content_b64"]
      unless object["sha256"]==record["file_sha"] && size.is_a?(Integer) && size.between?(1,MAX_BYTES) &&
             encoded.is_a?(String) && encoded.bytesize==4*((size+2)/3)
        raise IOError,"El original no supera la verificación de integridad"
      end
      begin
        bytes=Base64.strict_decode64(encoded)
      rescue ArgumentError
        raise IOError,"El original no supera la verificación de integridad"
      end
      mime=ORIGINAL_MIMES[File.extname(record.fetch("filename")).downcase]
      unless mime && bytes.bytesize==size && Digest::SHA256.hexdigest(bytes)==record["file_sha"]
        raise IOError,"El original no supera la verificación de integridad"
      end
      {"nombre"=>record["filename"],"tipo_mime"=>mime,"bytes"=>bytes,"sha256"=>record["file_sha"]}
    end
  end

  def supplier_import_list(offset)
    allow("almacen","gerencia")
    rows=db.rows("SELECT i.*,r.revision,r.source_header,r.reviewed_by,r.reviewed_at,t.modality,po.purchase_order,"+ORIGINAL_METADATA+" FROM supplier_imports i LEFT JOIN supplier_import_reviews r ON r.import_id=i.id LEFT JOIN effective_supplier_import_terms t ON t.import_id=i.id LEFT JOIN supplier_import_orders po ON po.import_id=i.id WHERE i.location=? ORDER BY i.created_at DESC,i.id DESC LIMIT 51 OFFSET ?",location,offset)
    {"filas"=>rows.first(50).map { |record| import_header(record) },"siguiente"=>rows.size>50}
  end

  def supplier_import_detail(id)
    allow("almacen","gerencia")
    db.transaction(read_only:true){ assemble_supplier_import(import_record(id)) }
  end

  RECEIPT_COUNTS={"igual"=>"iguales","menos"=>"menos","mas"=>"mas","omitida"=>"omitidas","sin_cantidad"=>"sin_cantidad"}.freeze

  def supplier_receipt_comparison(id,query={},offset=0)
    allow("almacen","gerencia","contabilidad")
    integer(offset,0,2_147_483_647)
    filter=query.fetch("estado","todos")
    unless RECEIPT_COUNTS.key?(filter) || %w[todos diferencias].include?(filter)
      raise Invalid,"Estado de cotejo desconocido."
    end
    db.transaction(read_only:true) do
      record=db.one(<<~SQL,id,location)
        SELECT i.id,i.stock_document AS documento,i.reference AS referencia,r.decisions FROM supplier_imports i
        JOIN stock_documents d ON d.id=i.stock_document AND d.kind=i.kind AND d.location=i.location
        LEFT JOIN supplier_import_reviews r ON r.import_id=i.id WHERE i.id=? AND i.location=? AND i.kind='recepcion'
      SQL
      raise Invalid,"Recepción de archivo no disponible." unless record
      # One import has at most 500 rows. Count the whole document before filtering the page.
      rows=supplier_comparison_rows(id,record.delete("decisions"))
      totals=RECEIPT_COUNTS.values.to_h{|key|[key,0]}.merge("renglones"=>rows.size,"unidades_menos"=>0,"unidades_mas"=>0)
      rows.each do |row|
        state=row.fetch("estado")
        totals[RECEIPT_COUNTS.fetch(state)]+=1
        totals["unidades_menos"]+=row.fetch("documentadas")-row.fetch("recibidas") if state=="menos"
        totals["unidades_mas"]+=row.fetch("recibidas")-row.fetch("documentadas") if state=="mas"
      end
      if filter=="diferencias"
        rows.reject!{|r|r.fetch("estado")=="igual"}
      elsif filter!="todos"
        rows.select!{|r|r.fetch("estado")==filter}
      end
      record.merge("resumen"=>totals,"filas"=>rows.slice(offset,50)||[],"siguiente"=>offset+50<rows.size ? offset+50 : nil)
    end
  end

  def supplier_scan_candidates(code,offset=0,count:false)
    allow("gerencia","almacen")
    raise Invalid,"Escanee un código de hasta 240 caracteres" unless code.is_a?(String) && code.strip.size.between?(1,240)
    raise Invalid,"El código contiene caracteres no válidos" if code.include?("\0") || code.strip.match?(/[[:cntrl:]]/)
    integer(offset,0,2_147_483_647)
    code=code.strip
    db.transaction(read_only:true) do
      rows=import_candidates([code],limit:50,offset:offset,scan:true).fetch(code,[])
      if count
        revisions=physical_movement_revisions(rows.map{|r|r.fetch("id")})
        rows.each{|r|r["revision_movimientos"]=revisions.fetch(r.fetch("id"),0)}
      end
      first=rows.first
      first=import_candidates([code],limit:1,scan:true).fetch(code,[]).first if !first && offset>0
      total=first ? first.fetch("total_coincidencias") : 0
      {"codigo"=>code,"offset"=>offset,"total"=>total,"siguiente"=>offset+rows.size<total,"candidatos"=>rows}
    end
  end

  # The registry covers current writes. Before it existed, a posted file or a
  # purchase receipt could establish the same reference. A stock entry with
  # only free-text motive cannot establish which supplier sent a delivery.
  def existing_supplier_receipt_reference(supplier,reference)
    allow("almacen","gerencia")
    inputs={"proveedor"=>supplier,"referencia"=>reference}
    supplier_key=BookFilters.normalize(description(inputs,"proveedor"))
    reference_key=BookFilters.normalize(description(inputs,"referencia"))
    scope=[location,supplier_key,reference_key]
    found=db.rows(<<~SQL,*scope,*scope,*scope,location,location,location)
      WITH candidates AS (
        SELECT stock_document AS document FROM supplier_document_references
        WHERE location=? AND kind='recepcion' AND supplier_key=? AND reference_key=?
        UNION
        SELECT i.stock_document FROM supplier_imports i WHERE i.location=? AND i.kind='recepcion'
          AND i.stock_document IS NOT NULL AND anaquel_buscar(i.supplier)=? AND anaquel_buscar(i.reference)=?
        UNION
        SELECT r.document FROM receipts r JOIN purchase_orders p ON p.id=r.purchase_order
        WHERE p.location=? AND anaquel_buscar(p.supplier)=? AND anaquel_buscar(r.reference)=?
      )
      SELECT d.id AS documento,d.reference AS referencia,d.at AS fecha,i.id AS importacion,p.id AS pedido,
        i.supplier AS file_supplier,i.reference AS file_reference,p.supplier AS order_supplier,r.reference AS order_reference,
        (SELECT CASE WHEN MIN(m.delta)>0 THEN CAST(SUM(m.delta) AS bigint) END FROM movements m
         WHERE m.location=d.location AND m.source_kind='recepcion' AND m.source_id=d.id) AS unidades
      FROM candidates c LEFT JOIN stock_documents d ON d.id=c.document AND d.location=? AND d.kind='recepcion'
      LEFT JOIN supplier_imports i ON i.stock_document=d.id AND i.location=? AND i.kind='recepcion'
      LEFT JOIN receipts r ON r.document=d.id LEFT JOIN purchase_orders p ON p.id=r.purchase_order AND p.location=?
      LIMIT 2
    SQL
    return if found.empty?
    raise Invalid,"Hay varias recepciones con esa referencia. Revise el registro de pedidos." if found.size>1
    row=found.first
    identities=[]
    identities<<row.values_at("file_supplier","file_reference") if row["importacion"]
    identities<<row.values_at("order_supplier","order_reference") if row["order_reference"]
    unless row["documento"] && row["unidades"] && !identities.empty? && BookFilters.normalize(row["referencia"])==reference_key &&
        identities.all?{|pair|pair.map{|s|BookFilters.normalize(s)}==[supplier_key,reference_key]}
      raise Invalid,"La referencia está registrada, pero no se pudo verificar la recepción."
    end
    row.slice("documento","referencia","fecha","unidades","importacion","pedido").merge("proveedor"=>identities.first.first)
  end

  private

  def documented_supplier_quantity(source)
    units=source["quantity"]
    units if units.is_a?(Integer) && units>=0
  end

  def supplier_comparison_rows(id,decisions)
    reviews=JSON.parse(decisions || "[]").to_h{|r|[r.fetch("linea"),r]}
    lines=db.rows(<<~SQL,id)
      SELECT l.*,COALESCE(lt.modality,t.modality) AS modalidad FROM supplier_import_lines l
      LEFT JOIN supplier_import_line_terms lt ON lt.import_id=l.import_id AND lt.line_number=l.line_number
      LEFT JOIN supplier_import_terms t ON t.import_id=l.import_id
      WHERE l.import_id=? ORDER BY l.line_number
    SQL
    lines.map do |line|
      source=JSON.parse(line.fetch("source_data"))
      number=line.fetch("line_number")
      documented=documented_supplier_quantity(source)
      omitted=line["omitted_reason"]
      received=omitted ? 0 : line.fetch("quantity")
      state=if omitted
        "omitida"
      elsif documented.nil?
        "sin_cantidad"
      elsif received<documented
        "menos"
      elsif received>documented
        "mas"
      else
        "igual"
      end
      {"linea"=>number,"codigo"=>source["codigo"],"titulo"=>source["titulo"],"articulo"=>line["book"],"documentadas"=>documented,
       "recibidas"=>received,"estado"=>state,"modalidad"=>omitted ? nil : line["modalidad"],"motivo"=>omitted || reviews.dig(number,"nota_cantidad")}
    end
  end

  def read_supplier_document(name,bytes)
    require_relative "inventory_file_reader"
    document=SupplierFile.extract_document(name,bytes)
    raise Invalid,"El archivo debe contener entre 1 y 500 renglones" unless document.fetch("filas").size.between?(1,500)
    document
  rescue SupplierFile::Error => error
    raise Invalid,error.message
  end

  def store_parsed_supplier_document(id,document)
    header=document.slice("proveedor","referencia","tipo_referencia")
    db.rows("INSERT INTO supplier_import_reviews(import_id,revision,source_header,decisions) VALUES(?,0,?,?)",id,JSON.generate(header),"[]")
    document.fetch("filas").each do |row|
      db.rows("INSERT INTO supplier_import_lines(import_id,line_number,source_data) VALUES(?,?,?)",id,row.fetch("line"),JSON.generate(row))
    end
  end

  def decode_original_upload(body)
    name=body["nombre"]
    raise Invalid,"Nombre de archivo inválido" unless name.is_a?(String) && name.size.between?(1,240) && !name.match?(/[[:cntrl:]\\\/]/)
    raise Invalid,"Elija un archivo PDF, XLS o XLSX" unless ORIGINAL_MIMES.key?(File.extname(name).downcase)
    encoded=body["contenido"]
    raise Invalid,"El archivo debe tener entre 1 byte y 5 MiB" unless encoded.is_a?(String) && encoded.bytesize.between?(1,((MAX_BYTES+2)/3)*4)
    begin
      bytes=Base64.strict_decode64(encoded)
    rescue ArgumentError
      raise Invalid,"El contenido del archivo no es válido"
    end
    raise Invalid,"El archivo debe tener entre 1 byte y 5 MiB" unless bytes.bytesize.between?(1,MAX_BYTES)
    sha=Digest::SHA256.hexdigest(bytes)
    [name,bytes,encoded,sha]
  end

  def retain_original(record,name,bytes,encoded,sha)
    unless sha==record.fetch("file_sha") && File.extname(name).downcase==File.extname(record.fetch("filename")).downcase
      raise Invalid,"El archivo debe coincidir exactamente con el original de esta importación"
    end
    inserted=db.one("INSERT INTO supplier_original_objects(sha256,byte_size,content_b64) VALUES(?,?,?) ON CONFLICT(sha256) DO NOTHING RETURNING sha256",sha,bytes.bytesize,encoded)
    unless inserted || db.one("SELECT 1 FROM supplier_original_objects WHERE sha256=? AND byte_size=? AND content_b64=?",sha,bytes.bytesize,encoded)
      raise IOError,"El original no supera la verificación de integridad"
    end
    db.rows("INSERT INTO supplier_import_originals(import_id,sha256) VALUES(?,?) ON CONFLICT(import_id) DO NOTHING",record["id"],sha)
    unless db.one("SELECT 1 FROM supplier_import_originals WHERE import_id=? AND sha256=?",record["id"],sha)
      raise IOError,"El vínculo del original no supera la verificación de integridad"
    end
  end

  def import_header(record)
    header=JSON.parse(record["source_header"] || "{}")
    revised=record.fetch("revision",0).to_i>0 || record["stock_document"]
    {"id"=>record["id"],"tipo"=>record["kind"],"nombre"=>record["filename"],"documento"=>record["stock_document"],
     "estado"=>record["stock_document"] ? "registrado" : "borrador","cabecera_origen"=>header,"modalidad"=>record["modality"],"purchase_order"=>record["purchase_order"],
     "revision"=>record.fetch("revision",0).to_i,"revisado_por"=>record["reviewed_by"],"revisado_en"=>record["reviewed_at"],"proveedor"=>revised ? record["supplier"] : header["proveedor"],
     "referencia"=>revised ? record["reference"] : header["referencia"],
     "creado"=>record["created_at"],"registrado"=>record["posted_at"],"original_disponible"=>record.fetch("original_disponible")==1}
  end

  def import_record(id,lock=false)
    record=db.one("SELECT i.*,"+ORIGINAL_METADATA+" FROM supplier_imports i WHERE i.id=? AND i.location=?"+(lock ? db.lock : ""),id,location)
    raise Invalid,"Importación no disponible" unless record
    review=db.one("SELECT revision,source_header,decisions,reviewed_by,reviewed_at FROM supplier_import_reviews WHERE import_id=?",id)
    terms=db.one("SELECT modality FROM effective_supplier_import_terms WHERE import_id=?",id)
    purchase=db.one("SELECT purchase_order FROM supplier_import_orders WHERE import_id=?",id)
    record.merge(review || {}).merge(terms || {}).merge(purchase || {})
  end

  # Match identifiers only. All variants are bound and each branch can use its catalog index.
  def import_candidates(codes,limit:17,offset:0,only_ids:nil,scan:false)
    results=Hash.new { |h,k| h[k]=[] }
    codes.compact.uniq.reject(&:empty?).each_slice(scan ? 1 : 60) do |slice|
      hits,bindings=scan ? BookISBN.scan_hits(slice.fetch(0)) : BookISBN.catalog_hits(slice)
      order=scan ? "scan_priority DESC,book" : "book"
      restriction=only_ids ? " WHERE book IN ("+(["?"]*only_ids.size).join(",")+")" : ""
      rows=db.rows(<<~SQL,*bindings,*Array(only_ids),location,now,location,location,offset,offset+limit)
        WITH hits AS (#{hits}), ranked AS (
          SELECT input,book,COUNT(*) OVER (PARTITION BY input) AS total_coincidencias,ROW_NUMBER() OVER (PARTITION BY input ORDER BY #{order}) AS pos FROM hits#{restriction}
        )
        SELECT r.input,r.total_coincidencias,b.id,b.code,b.title,b.isbn,COALESCE(s.quantity,0) AS physical_quantity,
          COALESCE(s.quantity,0)-COALESCE((SELECT CAST(SUM(l.quantity) AS BIGINT) FROM hold_lines l JOIN customer_holds h ON h.id=l.hold_id
            WHERE l.book=r.book AND h.location=? AND h.state='activo' AND h.expires_at>?),0) AS quantity,
          COALESCE((SELECT CAST(SUM(c.on_hand) AS BIGINT) FROM consignment_lots c WHERE c.book=r.book AND c.location=?),0) AS consigned
        FROM ranked r JOIN books b ON b.id=r.book LEFT JOIN stock s ON s.book=b.id AND s.location=?
        WHERE r.pos>? AND r.pos<=? ORDER BY r.input,r.pos
      SQL
      rows.each do |row|
        owned=row.fetch("physical_quantity")-row.delete("consigned")
        row["unidades_devolvibles"]=[[row.fetch("quantity"),owned].min,0].max
        results[row.delete("input")]<<row
      end
    end
    results
  end

  def assemble_supplier_import(record)
    submitted=!!record["stock_document"]
    lines=db.rows(<<~SQL,record.fetch("id"))
      SELECT l.*,lt.modality AS modalidad,t.lot AS lote_consignacion FROM supplier_import_lines l
      LEFT JOIN supplier_import_line_terms lt ON lt.import_id=l.import_id AND lt.line_number=l.line_number
      LEFT JOIN effective_supplier_import_line_lots t ON t.import_id=l.import_id AND t.line_number=l.line_number
      WHERE l.import_id=? ORDER BY l.line_number
    SQL
    decisions=JSON.parse(record["decisions"] || "[]").to_h{|r|[r.fetch("linea"),r]}
    mapped=lines.map do |line|
      source=JSON.parse(line.fetch("source_data"))
      number=line.fetch("line_number")
      decision=decisions[number]
      original=%w[codigo titulo precio_unitario tipo_precio moneda importe_bruto descuento importe_linea].to_h{|k|[k,source[k]]}
      original.merge!(source.slice("autor","editorial","distribuidor","materia"))
      original["cantidad"]=source["quantity"]
      correction=decision&.fetch("correccion",{}) || {}
      quantity=submitted ? line["quantity"] : (decision ? decision["cantidad"] : source["quantity"])
      omission=submitted ? line["omitted_reason"] : decision&.fetch("motivo",nil)
      row_mode=record["modality"]=="mixta" ? (submitted ? line["modalidad"] : decision&.fetch("modalidad",nil)) : record["modality"]
      {"linea"=>number,"codigo"=>source["codigo"],"titulo"=>source["titulo"],"origen"=>source["origen"],
       "modalidad"=>(omission || (decision && decision["omitir"])) ? nil : row_mode,
       "texto"=>source["texto"],"ocr"=>source["ocr"]==true,"advertencias"=>source["advertencias"]||[],"cantidad_origen"=>source["quantity"],
       "importe_proveedor_unitario"=>decision&.fetch("importe_proveedor_unitario",nil),"lote_consignacion"=>line["lote_consignacion"],
       "cantidad"=>quantity,"book"=>submitted ? line["book"] : decision&.fetch("book",nil),"motivo"=>omission,
       "nota_cantidad"=>decision&.fetch("nota_cantidad",nil),
       "omitir"=>submitted ? !omission.nil? : !!(decision && (decision["motivo"] || decision["omitir"])),"alta"=>decision&.fetch("alta",nil),
       "revision_guardada"=>!decision.nil?,"verificada"=>decision&.fetch("verificada",false)==true,"correccion"=>correction,
       "documento_origen"=>original,"documento_revisado"=>original.merge(correction).merge("cantidad"=>quantity)}
    end
    candidates=submitted ? {} : import_candidates(mapped.map{|r|r["documento_revisado"]["codigo"]})
    selections={}
    unless submitted
      chosen=mapped.map{|r|r["book"]}.compact.uniq
      chosen.each_slice(65) do |ids|
        details=db.rows("SELECT id,code FROM books WHERE id IN ("+(["?"]*ids.size).join(",")+")",*ids)
        matches=import_candidates(details.map{|r|r["code"]},only_ids:ids,limit:ids.size)
        details.each do |recorded|
          hit=matches.fetch(recorded["code"],[]).find{|item|item["id"]==recorded["id"]}
          selections[recorded["id"]]=hit if hit
        end
      end
    end
    duplicate_keys=mapped.map do |row|
      code=row["documento_revisado"]["codigo"]
      hits=candidates.fetch(code,[])
      row["candidatos"]=hits.first(16)
      if (chosen=selections[row["book"]]) && row["candidatos"].none?{|b|b["id"]==chosen["id"]}
        row["candidatos"]<<chosen
      end
      row["mas_candidatos"]=hits.size>16
      row["book"]=hits.first["id"] if hits.size==1 && !submitted && !row["revision_guardada"]
      row["estado"]=if row["omitir"]
        "omitida"
      elsif submitted
        "registrada"
      elsif !row["cantidad"].is_a?(Integer) || !row["cantidad"].between?(1,9999)
        "invalida"
      elsif row["revision_guardada"] && (row["book"] || row["alta"])
        "revisada"
      elsif hits.empty?
        "desconocida"
      elsif hits.size>1
        "ambigua"
      else
        "exacta"
      end
      row["book"] || (code && (BookISBN.ean13(code) || code))
    end
    frequencies=duplicate_keys.compact.group_by(&:itself).transform_values(&:size)
    mapped.each_with_index { |row,i| row["duplicada"]=frequencies.fetch(duplicate_keys[i],0)>1 }
    articles=if submitted && record["kind"]=="recepcion"
      books=db.rows(<<~SQL,record["id"])
        SELECT b.id,b.title,b.code,b.isbn,b.price,SUM(l.quantity) AS cantidad FROM supplier_import_lines l JOIN books b ON b.id=l.book
        WHERE l.import_id=? GROUP BY b.id,b.title,b.code,b.isbn,b.price ORDER BY MIN(l.line_number)
      SQL
      apply_discounts(books,now)
      books
    else
      []
    end
    import_header(record).merge("filas"=>mapped,"advertencias"=>[],"articulos"=>articles)
  end

  def review_text(row,key,optional:false)
    value=row[key]
    return nil if optional && (value.nil? || (value.is_a?(String) && value.strip.empty?))
    value=description(row,key)
    raise Invalid,"El campo #{key} contiene caracteres no válidos" if value.match?(/[[:cntrl:]]/)
    value
  end

  def import_corrections(row)
    edits=row.fetch("correccion",{})
    fields=%w[codigo titulo precio_unitario]
    raise Invalid,"Revise los campos corregidos de la partida" unless edits.is_a?(Hash) && (edits.keys-fields).empty?
    fields.each_with_object({}) do |key,save|
      next unless edits.key?(key)
      value=edits[key]
      save[key]=key=="precio_unitario" ? (value.nil? ? nil : integer(value)) : review_text(edits,key)
    end
  end

  def import_review(rows,draft:false,mode:nil,kind:)
    raise Invalid,"Revise todas las partidas de la importación" unless rows.is_a?(Array) && rows.size.between?(1,500)
    rows.map do |row|
      raise Invalid,"Partida de importación inválida" unless row.is_a?(Hash)
      result={"linea"=>integer(row["linea"],1)}
      if row["omitir"]==true
        raise Invalid,"Una partida omitida no puede incluir artículo o cantidad" if %w[book alta cantidad].any?{|key|!row[key].nil?}
        reason=review_text(row,"motivo",optional:draft)
        reason ? result["motivo"]=reason : result["omitir"]=true
      else
        raise Invalid,"Seleccione un artículo existente o un alta por partida" if row["alta"] && row["book"]
        result["cantidad"]=draft && row["cantidad"].nil? ? nil : integer(row["cantidad"],1,9999)
        result["verificada"]=true if row["verificada"]==true
        if (info=row["alta"])
          allow("gerencia")
          raise Invalid,"Revise los datos del artículo nuevo" unless info.is_a?(Hash) && (info.keys-%w[code title price author isbn]-BookBibliography::CATALOG_CLASSIFICATION_FIELDS).empty?
          result["alta"]={"code"=>review_text(info,"code"),"title"=>review_text(info,"title"),"price"=>integer(info["price"]),
                          "author"=>info.fetch("author",""),"isbn"=>info["isbn"]}
          result["alta"].merge!(normalized_bibliography_names(info.slice(*BookBibliography::BIBLIOGRAPHY_NAMES)))
          business=info.slice("area","subcategoria")
          unless business.empty?
            result["alta"]["area"],result["alta"]["subcategoria"]=normalized_business_classification(business,"sin_clasificar",nil)
          end
        else
          result["book"]=review_text(row,"book",optional:draft)
        end
      end
      if (note=review_text(row,"nota_cantidad",optional:true))
        unless kind=="recepcion" && row["omitir"]!=true
          raise Invalid,"La nota de cantidad sólo corresponde a partidas incluidas de una recepción."
        end
        result["nota_cantidad"]=note
      end
      included=row["omitir"]!=true
      line_mode=row["modalidad"]
      if mode=="mixta" && included
        unless %w[en_firme consignacion].include?(line_mode) || (draft && line_mode.nil?)
          raise Invalid,"Seleccione En firme o Consignación para el renglón #{result['linea']}"
        end
        result["modalidad"]=line_mode unless line_mode.nil?
      elsif !line_mode.nil? && (!included || line_mode!=mode)
        raise Invalid,"La modalidad del renglón #{result['linea']} no corresponde a la recepción"
      end
      payable=row["importe_proveedor_unitario"]
      if included && (mode=="consignacion" || result["modalidad"]=="consignacion")
        result["importe_proveedor_unitario"]=integer(payable) unless payable.nil?
        if payable.nil? && !draft
          raise Invalid,"Indique el importe unitario a pagar al proveedor en el renglón #{result['linea']}"
        end
      elsif !payable.nil?
        raise Invalid,"El importe unitario a liquidar sólo corresponde a partidas incluidas de consignación"
      end
      edits=import_corrections(row)
      result["correccion"]=edits unless edits.empty?
      result
    end.sort_by{|r|r["linea"]}
  end

  def validate_supplier_review(record,rows,draft:false)
    originals=db.rows("SELECT line_number,source_data FROM supplier_import_lines WHERE import_id=? ORDER BY line_number",record["id"])
    unless rows.map{|r|r.fetch("linea")}==originals.map{|r|r.fetch("line_number")}
      raise Invalid,"Debe revisar cada renglón de origen exactamente una vez"
    end
    selected=rows.map{|r|r["book"]}.compact.uniq
    selected.each_slice(100) do |ids|
      found=db.rows("SELECT id FROM books WHERE id IN ("+(["?"]*ids.size).join(",")+")",*ids)
      raise Invalid,"El artículo seleccionado ya no está disponible" unless found.size==ids.size
    end
    changed=[]
    originals.zip(rows).each do |stored,row|
      next if row["omitir"] || row["motivo"]
      source=JSON.parse(stored.fetch("source_data"))
      if source["ocr"] && !draft && !row["verificada"]
        raise Invalid,"Confirme la lectura OCR del renglón #{row['linea']} antes de registrar"
      end
      raise Invalid,"Solo se permiten altas en recepciones" if row["alta"] && record["kind"]!="recepcion"
      code=row.dig("correccion","codigo")
      next if !code || code==source["codigo"]
      if (info=row["alta"])
        unless code==info["code"] || (info["isbn"].is_a?(String) && (BookISBN.equivalents(code)+[code]).include?(info["isbn"]))
          raise Invalid,"El identificador del alta no corresponde al código corregido del renglón #{row['linea']}"
        end
      elsif row["book"]
        changed<<[code,row]
      end
    end
    changed.each_slice(50) do |batch|
      codes=batch.map(&:first)
      ids=batch.map{|_,r|r.fetch("book")}.uniq
      known=import_candidates(codes,limit:1)
      matches=import_candidates(codes,only_ids:ids,limit:ids.size)
      batch.each do |code,row|
        if known.fetch(code,[]).empty?
          unless draft || row["verificada"]
            raise Invalid,"Verifique la selección manual del código corregido en el renglón #{row['linea']}"
          end
        elsif matches.fetch(code,[]).none?{|r|r["id"]==row["book"]}
          raise Invalid,"El artículo seleccionado no corresponde al código corregido del renglón #{row['linea']}"
        end
      end
    end
  end

  def supplier_receipt_mode(record,body,draft:false)
    mode=body["modalidad"]
    if record["kind"]!="recepcion"
      raise Invalid,"La modalidad sólo corresponde a recepciones" unless mode.nil?
      return nil
    end
    # Older receipt clients did not send revisions or commercial terms and always received owned stock.
    return "en_firme" if !draft && !body.key?("modalidad") && !body.key?("revision") && [nil,"en_firme"].include?(record["modality"])
    return nil if mode.nil? && draft
    raise Invalid,"Seleccione En firme, Consignación o Mixta para la recepción" unless %w[en_firme consignacion mixta].include?(mode)
    mode
  end

  def save_supplier_terms(id,mode)
    if mode=="mixta"
      db.rows("DELETE FROM supplier_import_terms WHERE import_id=?",id)
      db.rows("INSERT INTO supplier_import_mixed(import_id) VALUES(?) ON CONFLICT(import_id) DO NOTHING",id)
      return
    end
    db.rows("DELETE FROM supplier_import_mixed WHERE import_id=?",id)
    if mode
      db.rows("INSERT INTO supplier_import_terms(import_id,modality) VALUES(?,?) ON CONFLICT(import_id) DO UPDATE SET modality=excluded.modality",id,mode)
    else
      db.rows("DELETE FROM supplier_import_terms WHERE import_id=?",id)
    end
  end

  def current_supplier_revision!(record,revision)
    unless integer(revision)==record.fetch("revision",0)
      raise Invalid,"La revisión cambió. Vuelva a abrir el borrador para revisar los cambios."
    end
  end

  def persist_supplier_review(record,decisions_json)
    db.rows(<<~SQL,record["id"],record.fetch("revision",0)+1,record.fetch("source_header","{}"),decisions_json,operator,now)
      INSERT INTO supplier_import_reviews(import_id,revision,source_header,decisions,reviewed_by,reviewed_at) VALUES(?,?,?,?,?,?)
      ON CONFLICT(import_id) DO UPDATE SET revision=excluded.revision,decisions=excluded.decisions,
        reviewed_by=excluded.reviewed_by,reviewed_at=excluded.reviewed_at
    SQL
  end

  def selected_import_purchase(record,body)
    id=body.fetch("purchase_order",record["purchase_order"])
    return nil if id.nil?
    raise Invalid,"El pedido sólo se vincula a una recepción" unless record["kind"]=="recepcion"
    raise Invalid,"Identificador de pedido inválido" unless id.is_a?(String) && id.match?(/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i)
    id.downcase
  end

  def matching_import_purchase(id,supplier,receipt_reference:nil)
    return unless id
    open_supplier_purchase(id) do |order|
      if supplier && BookFilters.normalize(order.fetch("supplier"))!=BookFilters.normalize(supplier)
        raise Invalid,"El proveedor del archivo debe coincidir con el del pedido seleccionado"
      end
      check_supplier_receipt_reference!(supplier,receipt_reference) if receipt_reference
    end
  end

  def store_import_purchase(record,id)
    return if record["purchase_order"]==id
    if id
      db.rows("INSERT INTO supplier_import_orders(import_id,purchase_order) VALUES(?,?) ON CONFLICT(import_id) DO UPDATE SET purchase_order=excluded.purchase_order",record.fetch("id"),id)
    else
      db.rows("DELETE FROM supplier_import_orders WHERE import_id=?",record.fetch("id"))
    end
  end

  def save_supplier_review(body)
    allow("gerencia","almacen")
    record=import_record(description(body,"id"),true)
    raise Invalid,"El archivo ya fue registrado" if record["stock_document"]
    current_supplier_revision!(record,body["revision"])
    supplier=review_text(body,"proveedor",optional:true)
    reference=review_text(body,"referencia",optional:true)
    order_id=selected_import_purchase(record,body)
    matching_import_purchase(order_id,supplier)
    mode=supplier_receipt_mode(record,body,draft:true)
    rows=import_review(body["filas"],draft:true,mode:mode,kind:record.fetch("kind"))
    validate_supplier_review(record,rows,draft:true)
    db.rows("UPDATE supplier_imports SET supplier=?,reference=? WHERE id=?",supplier,reference,record["id"])
    save_supplier_terms(record["id"],mode)
    store_import_purchase(record,order_id)
    persist_supplier_review(record,JSON.generate(rows))
    assemble_supplier_import(import_record(record["id"]))
  end

  def confirm_supplier_import(body)
    allow("gerencia","almacen")
    record=import_record(description(body,"id"),true)
    supplier=description(body,"proveedor")
    reference=description(body,"referencia")
    mode=supplier_receipt_mode(record,body)
    rows=import_review(body["filas"],mode:mode,kind:record.fetch("kind"))
    order_id=selected_import_purchase(record,body)
    content=[supplier,reference,rows]
    content<<mode if %w[consignacion mixta].include?(mode)
    content<<{"purchase_order"=>order_id} if order_id
    digest=Digest::SHA256.hexdigest(JSON.generate(content))
    if record["stock_document"]
      raise Invalid,"Este archivo ya fue registrado con otra revisión" unless digest==record["review_sha"]
      return assemble_supplier_import(record)
    end
    current_supplier_revision!(record,body.fetch("revision",0))
    order=matching_import_purchase(order_id,supplier,receipt_reference:reference)
    check_supplier_receipt_reference!(supplier,reference) if !order && record["kind"]=="recepcion"
    validate_supplier_review(record,rows)
    decisions_json=JSON.generate(rows)
    included=rows.reject { |r| r["motivo"] }
    raise Invalid,"Incluya al menos una partida con mercancía" if included.empty?
    new_books=included.map { |r| r["alta"] }.compact.group_by { |info| info["code"] }
    raise Invalid,"Solo se permiten altas en recepciones" if !new_books.empty? && record["kind"]!="recepcion"
    raise Invalid,"Los artículos nuevos deben estar dados de alta y pedidos antes de recibirlos contra una orden" if order && !new_books.empty?
    created={}
    new_books.sort.each do |code,definitions|
      raise Invalid,"Las partidas con un mismo código nuevo deben usar los mismos datos" unless definitions.uniq.size==1
      info=definitions.first
      identifiers=[code,info["isbn"]].compact
      raise Invalid,"ISBN inválido" unless identifiers.all? { |v| v.is_a?(String) && v.bytesize<=960 }
      raise Invalid,"El identificador ya corresponde a un artículo. Selecciónelo en el catálogo." if import_candidates(identifiers).any? { |_,hits| !hits.empty? }
      created[code]=add_book(info).fetch("id")
    end
    included.each { |row| row["book"]=created.fetch(row["alta"]["code"]) if row["alta"] }
    lines=included.group_by { |r| r.fetch("book") }.map do |book,entries|
      {"book"=>book,"quantity"=>integer(entries.sum { |r| r.fetch("cantidad") },1,9999)}
    end
    doc=inventory("kind"=>record["kind"],"reference"=>reference,"reason"=>supplier,"lines"=>lines)
    claim_supplier_reference(record["kind"],supplier,reference,doc.fetch("id"))
    record_purchase_receipt(order,reference,doc.fetch("id"),lines) if order
    store_import_purchase(record,order_id)
    consigned=included.select{|r| mode=="consignacion" || r["modalidad"]=="consignacion"}
    consigned.group_by{|r|r.fetch("book")}.sort.each do |book,items|
      ensure_new_lot_reference!(book,supplier,reference)
      quantity=items.sum{|r|r.fetch("cantidad")}
      physical=db.one("SELECT quantity FROM stock WHERE location=? AND book=?",location,book).fetch("quantity")
      if physical-quantity<consigned_quantity(book,location)
        raise Invalid,"La existencia previa de este artículo no cubre los ejemplares en consignación. Revise el saldo antes de registrar."
      end
      items.group_by{|r|r.fetch("importe_proveedor_unitario")}.each do |rate,partidas|
        units=partidas.sum{|r|r.fetch("cantidad")}
        lot=record_received_lot(book,supplier,reference,units,rate,now,source:doc.fetch("id"))
        db.rows("INSERT INTO supplier_import_lots(import_id,book,lot) VALUES(?,?,?)",record["id"],book,lot)
        partidas.each do |line|
          db.rows("INSERT INTO supplier_import_line_lots(import_id,line_number,lot) VALUES(?,?,?)",record["id"],line.fetch("linea"),lot)
        end
      end
    end
    save_supplier_terms(record["id"],mode)
    rows.each do |r|
      if mode=="mixta" && r["modalidad"]
        db.rows("INSERT INTO supplier_import_line_terms(import_id,line_number,modality) VALUES(?,?,?)",record["id"],r["linea"],r["modalidad"])
      end
      db.rows("UPDATE supplier_import_lines SET book=?,quantity=?,omitted_reason=? WHERE import_id=? AND line_number=?",r["book"],r["cantidad"],r["motivo"],record["id"],r["linea"])
    end
    db.rows("UPDATE supplier_imports SET stock_document=?,supplier=?,reference=?,review_sha=?,posted_at=?,posted_by=? WHERE id=?",doc.fetch("id"),supplier,reference,digest,now,operator,record["id"])
    persist_supplier_review(record,decisions_json)
    assemble_supplier_import(import_record(record["id"]))
  end

  def check_supplier_receipt_reference!(supplier,reference)
    # Serialize the same delivery before either clerk can create its new titles.
    # Linked receipts already hold their purchase order lock at this point.
    if db.postgres
      key=JSON.generate([location,BookFilters.normalize(supplier),BookFilters.normalize(reference)])
      db.rows("SELECT 1 FROM pg_advisory_xact_lock(657303,hashtext(?))",key)
    end
    existing=existing_supplier_receipt_reference(supplier,reference)
    raise DuplicateSupplierReceipt.new(existing) if existing
  end

  def claim_supplier_reference(kind,supplier,reference,document)
    supplier_key=BookFilters.normalize(supplier)
    reference_key=BookFilters.normalize(reference)
    proof=db.one(<<~SQL,location,kind,supplier_key,reference_key,document)
      INSERT INTO supplier_document_references(location,kind,supplier_key,reference_key,stock_document)
      VALUES(?,?,?,?,?) ON CONFLICT(location,kind,supplier_key,reference_key) DO NOTHING RETURNING stock_document
    SQL
    return if proof
    # A concurrent transaction may have posted after the preflight query.
    check_supplier_receipt_reference!(supplier,reference) if kind=="recepcion"
    raise Invalid,"Ya se registró esa referencia para este proveedor"
  end

  def scanned_supplier_return(body)
    allow("almacen","gerencia")
    intent=body.fetch("borrador")
    raise Invalid,"Identificador de borrador inválido" unless intent.is_a?(String) && intent.match?(/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i)
    intent=intent.downcase
    supplier=description(body,"proveedor")
    submitted=body["referencia"]
    reference=if submitted.nil? || (submitted.is_a?(String) && submitted.strip.empty?)
      "DEV-"+intent.upcase
    else
      description(body,"referencia")
    end
    lines=body["lines"]
    raise Invalid,"Revise de 1 a 500 artículos para la devolución" unless lines.is_a?(Array) && lines.size.between?(1,500)
    lines=lines.map do |row|
      raise Invalid,"Revise las partidas de la devolución" unless row.is_a?(Hash)
      {"book"=>description(row,"book"),"quantity"=>integer(row["quantity"],1,9999)}
    end.sort_by { |row| row.fetch("book") }
    raise Invalid,"Agrupe las unidades del mismo artículo" unless lines.map { |row| row["book"] }.uniq.size==lines.size
    sha=Digest::SHA256.hexdigest(JSON.generate([supplier,reference,lines]))
    db.rows("INSERT INTO supplier_scanned_returns(location,draft_id,review_sha) VALUES(?,?,?) ON CONFLICT(location,draft_id) DO NOTHING",location,intent,sha)
    saved=db.one("SELECT review_sha,response FROM supplier_scanned_returns WHERE location=? AND draft_id=?"+db.lock,location,intent)
    raise Invalid,"El borrador ya fue registrado con otras partidas o referencia" unless saved.fetch("review_sha")==sha
    return JSON.parse(saved["response"]) if saved["response"]
    kind="devolucion_proveedor"
    doc=inventory("kind"=>kind,"reference"=>reference,"reason"=>supplier,"lines"=>lines)
    claim_supplier_reference(kind,supplier,reference,doc.fetch("id"))
    items=db.rows(<<~SQL,kind,doc.fetch("id"),location)
      SELECT b.id,b.title,b.code,b.isbn,-m.delta AS cantidad,s.quantity AS existencia_al_confirmar
      FROM movements m JOIN books b ON b.id=m.book JOIN stock s ON s.book=m.book AND s.location=m.location
      WHERE m.source_kind=? AND m.source_id=? AND m.location=? ORDER BY b.id
    SQL
    result={"id"=>doc.fetch("id"),"referencia"=>reference,"proveedor"=>supplier,"unidades"=>items.sum { |r| r.fetch("cantidad") },"articulos"=>items}
    db.rows("UPDATE supplier_scanned_returns SET stock_document=?,response=? WHERE location=? AND draft_id=?",doc.fetch("id"),JSON.generate(result),location,intent)
    result
  end

end
