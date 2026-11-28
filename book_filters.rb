require_relative "isbn"

module BookFilters
  TABLES={"editorial"=>"effective_book_publishers","distribuidor"=>"effective_book_distributors","categoria"=>"effective_book_reporting_categories"}.freeze
  FIELDS=%w[titulo autor editorial distribuidor categoria area subcategoria].freeze
  MISSING="__sin_dato__"
  def self.normalize(value)
    value.to_s.tr("ÁÉÍÓÚÜÑÀÈÌÒÙÂÊÎÔÛÄËÏÖÇáéíóúüñàèìòùâêîôûäëïöç","AEIOUUNAEIOUAEIOUAEIOCaeiouunaeiouaeiouaeioc").downcase.strip
  end
  def self.pattern(value)
    "%"+normalize(value).gsub(/[!%_]/){|c|"!"+c}+"%"
  end
  # The PostgreSQL index covers literal two- and three-character fragments.
  # The caller still checks each complete word against the requested fields.
  def self.indexed_fragments(words)
    grams=words.flat_map do |word|
      chars=word.chars
      chars.size<2 ? [] : chars.each_cons([3,chars.size].min).map(&:join)
    end.uniq
    return [nil,[]] if grams.empty?
    slots=Array.new(grams.size,"?").join(",")
    ["anaquel_fragmentos_catalogo(anaquel_buscar(title || ' ' || author)) @> ARRAY[#{slots}]::text[]",grams]
  end
  def self.conditions(params,table: "b")
    args=[]; clauses=[]
    FIELDS.each do |name|
      raw=(params[name] || params[name.to_sym]).to_s.strip
      next if raw.empty?
      raise Invalid,"Filtro de libro demasiado largo." if raw.size>240
      if name=="titulo"
        variants=([raw]+BookISBN.equivalents(raw)).uniq
        slots=Array.new(variants.size,"?").join(",")
        words=raw.split
        title_match=Array.new(words.size,"anaquel_buscar(#{table}.title) LIKE ? ESCAPE '!'").join(" AND ")
        clauses << "((#{title_match}) OR #{table}.code=? OR #{table}.isbn=? OR UPPER(REPLACE(REPLACE(#{table}.isbn,'-',''),' ','')) IN (#{slots}) OR #{table}.id IN (SELECT a.book FROM book_aliases a WHERE a.value IN (#{slots})))"
        args.concat([*words.map{|word|pattern(word)},raw,raw,*variants,*variants])
      elsif name=="area" || name=="subcategoria"
        if name=="area"
          raise Invalid,"Área de negocio desconocida." unless %w[libreria papeleria restaurante sin_clasificar].include?(raw)
          test="#{table}.id IN (SELECT a.book FROM effective_book_business a WHERE a.area=?)"
          clauses<<(raw=="sin_clasificar" ? "(#{table}.id IS NULL OR #{test})" : test)
          args<<raw
        else
          test="#{table}.id IN (SELECT a.book FROM effective_book_business a WHERE anaquel_buscar(a.subcategory)=?)"
          clauses<<(raw==MISSING ? "(#{table}.id IS NULL OR #{test})" : test)
          args<<(raw==MISSING ? "" : normalize(raw))
        end
      elsif name=="autor"
        clauses << "anaquel_buscar(#{table}.author)=?"
        args << (raw==MISSING ? "" : normalize(raw))
      else
        rel=TABLES.fetch(name)
        if raw==MISSING
          clauses << "NOT EXISTS(SELECT 1 FROM #{rel} f WHERE f.book=#{table}.id AND nullif(trim(f.label),'') IS NOT NULL)"
        else
          clauses << "#{table}.id IN (SELECT f.book FROM #{rel} f WHERE anaquel_buscar(f.label)=?)"
          args<<normalize(raw)
        end
      end
    end
    [clauses.empty? ? "1=1" : clauses.join(" AND "),args]
  end
end

module CatalogFacets
  # Search exact identifiers before completing titles, then look for words across
  # title/author and prefixes of printed codes. Apply inventory filters before
  # every LIMIT, including when a barcode identifies several editions.
  def product_suggestions(term,filters)
    allow("caja","gerencia","almacen","contabilidad","compras_agente")
    raise Invalid,"Búsqueda demasiado larga" if !term.is_a?(String) || term.size>240
    term=term.strip
    return [] if term.size<2
    db.transaction(read_only:true) do
      scope,args,=catalog_selection("",filters["saldo"],nil,filters,now)
      if filters["alcance"]=="local" && !filters["saldo"]
        scope+=" AND EXISTS(SELECT 1 FROM stock stock_local WHERE stock_local.book=b.id AND stock_local.location=?)"
        args<<location
      end
      rows=suggest_catalog_rows(term,scope,args)
      attach_open_price(rows,now)
      attach_book_facets(rows)
    end
  end

  def suggest_catalog_rows(term,scope,args)
    norm=BookFilters.normalize(term)
    variants=([term]+BookISBN.equivalents(term)).uniq
    slots=(["?"]*variants.size).join(",")
    code=db.postgres ? 'anaquel_buscar(code) COLLATE "C"' : 'anaquel_buscar(code)'
    ids=<<~SQL
      SELECT id FROM books WHERE code=?
      UNION SELECT id FROM books WHERE #{code}=?
      UNION SELECT id FROM books WHERE isbn=?
      UNION SELECT id FROM books WHERE UPPER(REPLACE(REPLACE(isbn,'-',''),' ','')) IN (#{slots})
      UNION SELECT book FROM book_aliases WHERE value IN (#{slots})
    SQL
    base="SELECT b.id,b.title,b.author,b.code,b.isbn FROM ("+scope+") b WHERE "
    sort=" ORDER BY b.title,b.id LIMIT 8"
    selected=db.rows(base+"b.id IN ("+ids+")"+sort,*args,term,norm,term,*variants,*variants)
    return selected if selected.size==8

    fold=db.postgres ? 'anaquel_buscar(b.title) COLLATE "C"' : 'anaquel_buscar(b.title)'
    prefix=BookFilters.pattern(norm).delete_prefix("%")
    titles=db.rows(base+fold+" LIKE ? ESCAPE '!' ORDER BY "+fold+",b.id LIMIT 8",*args,prefix)
    selected=(selected+titles).uniq{|row|row.fetch("id")}
    return selected.first(8) if selected.size>=8

    words=norm.split.uniq
    combined="anaquel_buscar(title || ' ' || author)"
    conditions=words.map{combined+" LIKE ? ESCAPE '!'"}
    terms=words.map{|word|BookFilters.pattern(word)}
    if db.postgres
      predicate,grams=BookFilters.indexed_fragments(words)
      conditions.unshift(predicate) if predicate
      terms=grams+terms
    end
    more="SELECT id FROM books WHERE "+conditions.join(" AND ")
    if words.size==1
      isbn=db.postgres ? 'isbn COLLATE "C"' : 'isbn'
      more+=" UNION SELECT id FROM books WHERE "+code+" LIKE ? ESCAPE '!' UNION SELECT id FROM books WHERE "+isbn+" LIKE ? ESCAPE '!'"
      terms.concat([prefix,prefix])
    end
    other=db.rows(base+"b.id IN ("+more+")"+sort,*args,*terms)
    (selected+other).uniq{|row|row.fetch("id")}.first(8)
  end
  private :suggest_catalog_rows

  def book_facet_options(query)
    allow("caja","gerencia","almacen","contabilidad","compras_agente")
    field=query.fetch("campo")
    raise Invalid,"Filtro de libro desconocido." unless %w[autor editorial distribuidor categoria subcategoria].include?(field)
    prefix=query.fetch("q","").strip
    raise Invalid,"Búsqueda demasiado larga." if prefix.size>240
    siblings=query.reject{|k,_|k==field}
    if query.key?("fuente")
      return with_article_scope(siblings,0) do |_source,_from,_to,cte,args|
        facet_options(query,field,prefix,["b.id IN (SELECT articulo FROM matching)"],args.dup,cte)
      end
    end
    predicates,args=BookFilters.conditions(siblings)
    facet_options(query,field,prefix,[predicates],args,"")
  end

  def facet_options(query,field,prefix,scope,args,cte)
    # The catalog is shared by branches. Only inventory and pricing opt into local stock.
    saldo=query["saldo"]
    if saldo && !saldo.empty?
      allowed={"local"=>"","positivo"=>" AND s.quantity>0","negativo"=>" AND s.quantity<0","cero"=>" AND s.quantity=0","ultimo"=>" AND s.quantity=1","apartado"=>""}
      raise Invalid,"Filtro de saldo desconocido." unless allowed.key?(saldo)
      allow("gerencia","almacen") unless saldo=="local"
      scope<<"EXISTS(SELECT 1 FROM stock s WHERE s.book=b.id AND s.location=?#{allowed.fetch(saldo)})";args<<location
      if saldo=="apartado"
        scope<<"EXISTS(SELECT 1 FROM hold_lines l JOIN customer_holds h ON h.id=l.hold_id WHERE l.book=b.id AND h.location=? AND h.state='activo' AND h.expires_at>?)"
        args.concat([location,now])
      end
    end
    tables="books b"
    label="b.author"
    if field=="subcategoria"
      tables+=" JOIN effective_book_business a ON a.book=b.id"
      label="a.subcategory"
    elsif field!="autor"
      tables+=" JOIN #{BookFilters::TABLES.fetch(field)} f ON f.book=b.id"
      label="f.label"
    end
    scope<<"nullif(trim(#{label}),'') IS NOT NULL"
    unless prefix.empty?
      scope<<"anaquel_buscar(#{label}) LIKE ? ESCAPE '!'";args<<BookFilters.pattern(prefix)
    end
    grouped="SELECT min(trim(#{label})) AS etiqueta,anaquel_buscar(#{label}) AS clave FROM #{tables} WHERE "+scope.join(" AND ")+" GROUP BY anaquel_buscar(#{label})"
    order="clave"
    unless prefix.empty?
      order="CASE WHEN clave=? THEN 0 WHEN clave LIKE ? ESCAPE '!' THEN 1 ELSE 2 END,clave"
      args.concat([BookFilters.normalize(prefix),BookFilters.pattern(prefix).delete_prefix("%")])
    end
    rows=db.rows(cte+"SELECT etiqueta FROM ("+grouped+") opciones ORDER BY "+order+" LIMIT 21",*args)
    options=rows.first(20).map{|r|r.merge("valor"=>r["etiqueta"])}
    missing={"autor"=>"Sin autor","editorial"=>"Sin editorial","distribuidor"=>"Sin distribuidor","categoria"=>"Sin categoría","subcategoria"=>"Sin subcategoría"}.fetch(field)
    options<<{"valor"=>BookFilters::MISSING,"etiqueta"=>missing} if prefix.empty? || BookFilters.normalize(missing).include?(BookFilters.normalize(prefix))
    {"opciones"=>options,"siguiente"=>rows.size>20}
  end

  def attach_book_facets(rows)
    return rows if rows.empty?
    ids=rows.map{|r|r.fetch("id")}
    slots=Array.new(ids.length,"?").join(",")
    business=db.rows("SELECT book,area,subcategory AS subcategoria FROM effective_book_business WHERE book IN (#{slots})",*ids).to_h{|r|[r.delete("book"),r]}
    rows.each{|r|r.merge!(business.fetch(r.fetch("id")))}
    BookFilters::TABLES.each do |key,table|
      labels=db.rows("SELECT book,min(trim(label)) AS label FROM #{table} WHERE book IN (#{slots}) AND nullif(trim(label),'') IS NOT NULL GROUP BY book,anaquel_buscar(label) ORDER BY anaquel_buscar(label)",*ids).group_by{|r|r["book"]}
      rows.each{|r|r[key]=Array(labels[r["id"]]).map{|x|x["label"]}.uniq.join(" · ")}
    end
    rows
  end
end
