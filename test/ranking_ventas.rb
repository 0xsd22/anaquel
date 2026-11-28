require_relative "../store"
require "tmpdir"
require "csv"

Dir.mktmpdir("anaquel-ranking-") do |tmp|
  db=Database.new(File.join(tmp,"prueba.db"));db.setup
  begin
    store=Store.new(db,{"role"=>"contabilidad","location"=>"Local","operator"=>"Analista"})
    now=Time.now.utc.iso8601(6);query={"fuente"=>"actual","desde"=>Date.today.iso8601,"hasta"=>Date.today.iso8601}
    db.rows("INSERT INTO shifts VALUES('turno','Caja','Local',?,0,NULL,NULL)",now)
    56.times do |i|
      id="art-%02d"%i;price=i.even? ? 9900+i : 1099+i
      db.rows("INSERT INTO books(id,code,title,author,price) VALUES(?,?,?,?,?)",id,id,"Título %02d"%(55-i),i<2 ? "AUTOR Ñ" : "Autor #{i}",price)
      area=%w[libreria papeleria restaurante][i%3]
      db.rows("INSERT INTO book_business_source VALUES(?,?,?,?)",id,area,i%5==0 ? nil : "Mostrador","ejemplo") unless i==55
      pub="Sello %02d"%(55-i)
      db.rows("INSERT INTO book_publishers VALUES(?,?,?)",id,"P",pub) unless i==55
      db.rows("INSERT INTO book_publishers VALUES(?,?,?)",id,"P2",pub.upcase) if i==1
      db.rows("INSERT INTO book_distributors(book,code,label) VALUES(?,?,NULL)",id,"D9") if i==3
      if [1,2].include?(i)
        db.rows("INSERT INTO book_distributors(book,code,label) VALUES(?,?,?)",id,"D1","Distribución Ñandú")
      end
      if i==1
        db.rows("INSERT INTO book_distributors(book,code,label) VALUES(?,?,?)",id,"D2","Red del Cerro")
        db.rows("INSERT INTO book_distributors(book,code,label) VALUES(?,?,?)",id,"D3","DISTRIBUCIÓN ÑANDÚ")
      end
      if i.zero?
        db.rows("INSERT INTO book_publishers VALUES(?,?,?)",id,"P3","Otro sello")
        db.rows("INSERT INTO book_categories VALUES(?,?,?)",id,"M1","Ciencia")
        db.rows("INSERT INTO book_categories VALUES(?,?,?)",id,"M2","Laboratorio")
      end
      doc=i<2 ? "cesta" : "ticket-%02d"%i
      if i!=1
        db.rows("INSERT INTO sales VALUES(?,?,?,?)",doc,"turno",now,price)
      else
        db.rows("UPDATE sales SET total=total+? WHERE id=?",price,doc)
      end
      db.rows("INSERT INTO sale_lines VALUES(?,?,?,?,?,?,?)",doc,id,"Artículo de prueba",id,price,100,1)
    end
    db.rows("INSERT INTO refunds VALUES(?,?,?,?,?,?,?,?)","devolucion","turno","cesta","art-00",1,9900,now,"Prueba")
    db.rows("INSERT INTO book_categories VALUES('art-01','M1','Ciencia')")
    all=store.sales_articles(query);net=Rational(all["totales"]["importe"])
    %w[area subcategoria editorial distribuidor categoria autor titulo].each do |dimension|
      rank=store.sales_article_ranking(query.merge("dimension"=>dimension,"limit"=>"50"))
      raise "Totales cambian por agrupación" unless rank["totales"]==all["totales"]
      rows=rank["filas"]
      rows+=store.sales_article_ranking(query.merge("dimension"=>dimension,"limit"=>"50"),50)["filas"] if rank["siguiente"]
      raise "Grupos repetidos o perdidos" unless rows.size==rank["grupos"] && rows.map{|r|r["filtro"]}.uniq.size==rows.size
      raise "Orden incorrecto" unless rows.map{|r|Rational(r["importe"])}==rows.map{|r|Rational(r["importe"])}.sort.reverse
      raise "Clasificación incorrecta" unless rank["aditivo"]==!%w[editorial distribuidor categoria].include?(dimension)
      raise "Importe aditivo no concilia" if rank["aditivo"] && rows.sum{|r|Rational(r["importe"])}!=net
      rows.each do |row|
        totals=store.sales_articles(query.merge(row["filtro"]))["totales"]
        raise "Filtro de grupo diferente para #{dimension} #{row['valor']}" unless row.values_at("importe","unidades","documentos","articulos")==totals.values_at("importe","unidades","documentos","articulos")
      end
      if dimension=="subcategoria"
        raise "Se mezclaron subcategorías de varias áreas" unless rows.count{|r|r["etiqueta"]=="Mostrador"}==3
      elsif dimension=="autor"
        raise "Documentos duplicados entre títulos" unless rows.find{|r|r["valor"]=="autor n"}.values_at("documentos","articulos")==[2,2]
      elsif dimension=="distribuidor"
        multi=rows.find{|r|r["valor"]=="distribucion nandu"}
        second=rows.find{|r|r["valor"]=="red del cerro"}
        raise "Atribución de varias distribuidoras" unless multi.values_at("unidades","documentos","articulos","importe")==[2,2,2,"110.0200"] && second["importe"]=="11.0000"
        options=store.book_facet_options(query.merge("campo"=>"distribuidor","q"=>"nandu","categoria"=>"Ciencia"))["opciones"].map{|r|BookFilters.normalize(r["valor"])}
        raise "La faceta de distribuidor no respetó filtros" unless options==["distribucion nandu"] && store.book_facet_options(query.merge("campo"=>"distribuidor","q"=>"nandu","categoria"=>"Laboratorio"))["opciones"].empty?
        catalog=store.catalog("",0,filtros:{"distribuidor"=>"distribucion nandu"})
        raise "Filtro de catálogo incorrecto" unless catalog.map{|r|r["id"]}.sort==%w[art-01 art-02]
        with_code=store.sales_article_summary(query.merge("distribuidor"=>"Distribuidor D9"))
        raise "Se confundió un vínculo sin nombre con un artículo sin distribuidor" unless with_code["totales"]["articulos"]==1 && rows.find{|r|r["valor"]=="__sin_dato__"}["articulos"]==53
        whole=store.sales_article_summary(query.merge("distribuidor"=>"Red del Cerro"))
        raise "Importe duplicado por dos distribuidores" unless whole["totales"]["importe"]==second["importe"]
        csv=CSV.parse(CSV.generate{|out|store.sales_articles_csv(query.merge("distribuidor"=>"Red del Cerro"),out)},headers:true)
        raise "Falta atribución en el CSV" unless csv.size==1 && csv[0]["Distribuidor"].include?("Red del Cerro")
      elsif dimension=="editorial"
        raise "La coedición duplicó valores normalizados" unless rows.find{|r|r["valor"]=="sello 54"}["unidades"]==1
        selected=store.sales_article_ranking(query.merge("dimension"=>dimension,"editorial"=>"Sello 55"))
        raise "Se añadió un coeditor que no coincide con el filtro" unless selected["grupos"]==1
      end
      empty=store.sales_article_ranking(query.merge("dimension"=>dimension,"codigo"=>"ausente"))
      raise "Actividad inventada" unless empty["grupos"]==0 && empty["totales"]["importe"]=="0.0000"
    end
    base=query.merge("dimension"=>"titulo","limit"=>"50","metrica"=>"unidades")
    first=store.sales_article_ranking(base);second=store.sales_article_ranking(base,50)
    raise "Paginación de grupos" unless first["siguiente"] && second["filas"].size==6 && !second["siguiente"]
    expected_groups=store.sales_article_ranking(base,100)
    raise "Total en página fuera de rango" unless expected_groups["grupos"]==56 && expected_groups["filas"].empty?
    %w[importe titulo editorial distribuidor categoria documentos].each do |key|
      %w[asc desc].each do |dir|
        options=query.merge("ordenar"=>key,"direccion"=>dir)
        rows=store.sales_articles(options)["filas"]+store.sales_articles(options,50)["filas"]
        csv=CSV.parse(CSV.generate{|out|store.sales_articles_csv(options,out)},headers:true)
        raise "El CSV no refleja el orden completo #{key}" unless rows.size==56 && csv.map{|r|r["Artículo"]}==rows.map{|r|r["articulo"]}
        if key=="importe"
          ordered=rows.map{|r|Rational(r[key])}
          raise "Orden de importe lexicográfico" unless ordered==(dir=="asc" ? ordered.sort : ordered.sort.reverse)
        end
        if key=="editorial"
          raise "Nulos primero" unless rows.last["editorial"].nil?
        end
      end
    end
    55.times do |i|
      id="documento-#{i}"
      db.rows("INSERT INTO sales VALUES(?,?,?,?)",id,"turno",now,50+i)
      db.rows("INSERT INTO sale_lines VALUES(?,?,?,?,?,?,?)",id,"art-00","Otro movimiento","art-00",50+i,10,1)
    end
    %w[dia documento folio tipo movimiento linea unidades importe].each do |key|
      opts=query.merge("ordenar"=>key,"direccion"=>"asc","articulo"=>"art-00")
      part=store.sales_article_documents(opts)
      refs=part["filas"]+store.sales_article_documents(opts,50)["filas"]
      raise "Faltan movimientos entre páginas" unless part["siguiente"] && refs.size==57 && refs.map{|r|[r["origen"],r["documento"]]}.uniq.size==57
      next unless key=="importe"
      values=refs.map{|r|Rational(r["importe"])}
      raise "Orden de movimientos incorrecto" unless values==values.sort && values.first==-99 && values.last==99
    end
    raise "Campo inválido admitido" unless (begin;store.sales_articles(query.merge("ordenar"=>"no existe"));false;rescue Invalid;true;end)
    puts "Siete dimensiones, distribuidor de catálogo y ventas, filtros por grupo, cobro compartido, coediciones, faltantes, importes con signo y CSV ordenado entre dos páginas verificados."
  ensure
    db.close
  end
end
