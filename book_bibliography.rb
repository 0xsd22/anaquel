# Staff overrides live separately from the verified historical projection.
module BookBibliography
  BIBLIOGRAPHY_FIELDS={
    "editoriales"=>["book_publishers","publishers_set"],
    "materias"=>["book_categories","categories_set"]
  }.freeze

  BIBLIOGRAPHY_NAMES=(BIBLIOGRAPHY_FIELDS.keys+["distribuidores"]).freeze
  CATALOG_CLASSIFICATION_FIELDS=(BIBLIOGRAPHY_NAMES+%w[area subcategoria]).freeze

  BUSINESS_AREAS=%w[libreria papeleria restaurante sin_clasificar].freeze
  def business_subcategories(params)
    allow("gerencia","almacen","contabilidad","caja","compras_agente")
    area=params.fetch("area");prefix=params.fetch("q","").strip
    raise Invalid,"Área comercial desconocida" unless BUSINESS_AREAS.include?(area)
    raise Invalid,"Consulta demasiado larga" if prefix.length>240
    rows=db.rows(<<~SQL,location,area,BookFilters.pattern(prefix))
      SELECT min(v.subcategory) AS etiqueta FROM effective_book_business v JOIN stock st ON st.book=v.book
      WHERE st.location=? AND v.area=? AND v.subcategory IS NOT NULL AND anaquel_buscar(v.subcategory) LIKE ? ESCAPE '!'
      GROUP BY anaquel_buscar(v.subcategory) ORDER BY anaquel_buscar(v.subcategory) LIMIT 21
    SQL
    {"opciones"=>rows.first(20).map{|r|r.merge("valor"=>r["etiqueta"])},"siguiente"=>rows.size>20}
  end

  def book_bibliography(id)
    allow("gerencia","almacen","contabilidad","caja","compras_agente")
    records=db.rows(<<~SQL,id,location)
      WITH target AS (
        SELECT b.id,COALESCE(s.version,0) AS version FROM books b
        LEFT JOIN book_bibliography_state s ON s.book=b.id
        WHERE b.id=? AND EXISTS (SELECT 1 FROM stock st WHERE st.book=b.id AND st.location=?)
      )
      SELECT t.id,t.version,'' AS field,NULL AS code,NULL AS label,v.area,v.subcategory,v.origin FROM target t
      JOIN effective_book_business v ON v.book=t.id
      UNION ALL SELECT t.id,t.version,'editoriales',p.code,p.label,NULL,NULL,NULL FROM target t JOIN effective_book_publishers p ON p.book=t.id
      UNION ALL SELECT t.id,t.version,'materias',c.code,c.label,NULL,NULL,NULL FROM target t JOIN effective_book_categories c ON c.book=t.id
      UNION ALL SELECT t.id,t.version,'distribuidores',d.code,d.label,NULL,NULL,NULL FROM target t JOIN effective_book_distributors d ON d.book=t.id
      ORDER BY field,label,code
    SQL
    raise Invalid,"Artículo no disponible en esta ubicación" if records.empty?
    result={"book"=>id,"version"=>records.first.fetch("version").to_i,"editoriales"=>[],"materias"=>[],"distribuidores"=>[],
      "area"=>records.first["area"],"subcategoria"=>records.first["subcategory"],"origen_area"=>records.first["origin"]}
    records.each{|r|result[r["field"]]<<r.slice("code","label") unless r["field"].empty?}
    result
  end

  private def normalized_bibliography_names(inputs)
    inputs.to_h do |field,names|
      raise Invalid,"Indique hasta 50 nombres por campo" unless names.is_a?(Array) && names.length<=50
      values=names.map do |name|
        raise Invalid,"Nombre bibliográfico inválido" unless name.is_a?(String) && name.strip.length.between?(1,240) && !name.match?(/[[:cntrl:]]/)
        name.strip.unicode_normalize(:nfc)
      end
      raise Invalid,"Nombre repetido en el mismo campo" unless values.map(&:downcase).uniq.length==values.length
      if field=="distribuidores" && values.map{|v|BookFilters.normalize(v)}.uniq.size!=values.size
        raise Invalid,"Distribuidor repetido"
      end
      [field,values]
    end
  end

  private def normalized_business_classification(business,previous_area,previous_subcategory)
    area=business.fetch("area",previous_area)
    area="sin_clasificar" if area.nil? || area==""
    raise Invalid,"Área comercial desconocida" unless BUSINESS_AREAS.include?(area)
    sub=business.fetch("subcategoria",area==previous_area ? previous_subcategory : nil)
    unless sub.nil?
      raise Invalid,"Subcategoría inválida" unless sub.is_a?(String) && sub.strip.length<=240 && !sub.match?(/[[:cntrl:]]/)
      sub=sub.strip.unicode_normalize(:nfc);sub=nil if sub.empty?
    end
    raise Invalid,"Seleccione el área de la subcategoría" if sub && area=="sin_clasificar"
    [area,sub]
  end

  def edit_book_bibliography(body)
    allow("gerencia")
    id=description(body,"book")
    version=integer(body.fetch("version"))
    inputs=body.slice(*BIBLIOGRAPHY_NAMES)
    business=body.slice("area","subcategoria")
    raise Invalid,"Indique un campo de la ficha para actualizar" if inputs.empty? && business.empty?
    cleaned=normalized_bibliography_names(inputs)
    lock=db.one("SELECT b.id FROM books b WHERE b.id=? AND EXISTS (SELECT 1 FROM stock st WHERE st.book=b.id AND st.location=?)"+db.lock,id,location)
    raise Invalid,"Artículo no disponible en esta ubicación" unless lock
    current=db.one("SELECT version,publishers_set,categories_set FROM book_bibliography_state WHERE book=?",id)
    raise Invalid,"La ficha bibliográfica cambió. Actualice antes de guardar." unless version==(current ? current.fetch("version").to_i : 0)
    flags=BIBLIOGRAPHY_FIELDS.map{|field,(_,flag)|cleaned.key?(field) ? 1 : (current && current[flag]).to_i}
    db.rows(<<~SQL,id,version+1,*flags,operator,location,now)
      INSERT INTO book_bibliography_state(book,version,publishers_set,categories_set,operator,location,changed_at)
      VALUES(?,?,?,?,?,?,?) ON CONFLICT(book) DO UPDATE SET version=excluded.version,publishers_set=excluded.publishers_set,
      categories_set=excluded.categories_set,operator=excluded.operator,location=excluded.location,changed_at=excluded.changed_at
    SQL
    unless business.empty?
      current_business=db.one("SELECT area,subcategory FROM effective_book_business WHERE book=?",id)
      area,sub=normalized_business_classification(business,current_business.fetch("area"),current_business["subcategory"])
      db.rows(<<~SQL,id,area,sub)
        INSERT INTO book_business_override(book,area,subcategory) VALUES(?,?,?)
        ON CONFLICT(book) DO UPDATE SET area=excluded.area,subcategory=excluded.subcategory
      SQL
    end
    distributors=cleaned.delete("distribuidores")
    replace_book_distributors(id,distributors) if distributors
    cleaned.each do |field,labels|
      source=BIBLIOGRAPHY_FIELDS.fetch(field).first
      db.rows("DELETE FROM book_bibliography_values WHERE book=? AND field=?",id,field)
      labels.each do |label|
        # Reuse a source code only when the displayed name identifies one dictionary entry.
        matches=db.rows("SELECT DISTINCT code,label FROM "+source+" WHERE lower(label)=lower(?) ORDER BY code LIMIT 2",label)
        code=matches.length==1 ? matches.first.fetch("code") : "anaquel:"+Digest::SHA256.hexdigest(label.downcase)
        name=matches.length==1 ? matches.first.fetch("label") : label
        db.rows("INSERT INTO book_bibliography_values(book,field,code,label) VALUES(?,?,?,?)",id,field,code,name)
      end
    end
    book_bibliography(id)
  end
  def replace_book_distributors(id,labels)
    normalized=labels.map{|name|BookFilters.normalize(name)}
    previous=db.rows("SELECT code,label FROM effective_book_distributors WHERE book=?",id).group_by{|r|BookFilters.normalize(r["label"])}
    unknown=normalized-previous.keys
    dictionary={}
    unless unknown.empty?
      slots=Array.new(unknown.size,"?").join(",")
      dictionary=db.rows(<<~SQL,*unknown).group_by{|r|r.fetch("search_key")}
        SELECT code,MIN(name) AS label,anaquel_buscar(name) AS search_key
        FROM (SELECT DISTINCT code,COALESCE(label,'Distribuidor ' || code) AS name FROM book_distributors) archived
        WHERE anaquel_buscar(name) IN (#{slots})
        GROUP BY code,anaquel_buscar(name)
      SQL
    end
    db.rows("INSERT INTO book_distributor_state(book) VALUES(?) ON CONFLICT(book) DO NOTHING",id)
    db.rows("DELETE FROM book_distributor_values WHERE book=?",id)
    labels.zip(normalized).each do |label,key|
      entries=previous[key]
      unless entries
        # Preserve a genuine archived code only when its displayed name resolves uniquely.
        matches=dictionary.fetch(key,[])
        entries=matches.size==1 ? matches : [{"code"=>"anaquel:"+Digest::SHA256.hexdigest(key),"label"=>label}]
      end
      entries.each{|r|db.rows("INSERT INTO book_distributor_values(book,code,label) VALUES(?,?,?)",id,r.fetch("code"),r.fetch("label"))}
    end
  end

end
