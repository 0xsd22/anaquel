require_relative "../store"
require "tmpdir"
require "csv"

Dir.mktmpdir("anaquel-ventas-articulos-") do |tmp|
  db=Database.new(File.join(tmp,"prueba.db"));db.setup
  actor={"operator"=>"Caja de prueba","role"=>"gerencia","location"=>"Local A"}
  store=Store.new(db,actor)
  write=->(action,body){store.write(action,SecureRandom.uuid,body)}
  begin
    titles=[["AAA","La raíz","Autora Única",1400],["BBB","El segundo","Otra autora",870]]
    a,b=titles.map do |code,title,author,price|
      id=write.call("catalogo/alta",{"code"=>code,"title"=>title,"author"=>author,"price"=>price}).fetch("id")
      write.call("consignaciones/recibir",{"book"=>id,"supplier"=>"Ejemplo","reference"=>"Entrada","quantity"=>5,"unit_due"=>100})
      id
    end
    write.call("catalogo/descuentos",{"book"=>a,"price"=>1234,"starts"=>(Time.now-60).iso8601,"ends"=>(Time.now+3600).iso8601,"reason"=>"Promoción de prueba"})
    db.rows("UPDATE books SET isbn=? WHERE id=?","9780306406157",a)
    db.rows("INSERT INTO book_aliases VALUES(?,?,?)",a,"ref","ALIAS-01")
    [["01","Sello Sur"],["02","Coedición"]].each{|code,label|db.rows("INSERT INTO book_publishers VALUES(?,?,?)",a,code,label)}
    [["A","Ficción"],["B","Novela"]].each{|code,label|db.rows("INSERT INTO book_categories VALUES(?,?,?)",a,code,label)}
    shift=write.call("turnos/abrir",{"opening"=>0}).fetch("turno").fetch("id")
    sale=write.call("ventas",{"shift"=>shift,"items"=>[{"book"=>a,"quantity"=>2,"price"=>1234},{"book"=>b,"quantity"=>1,"price"=>870}],"payments"=>{"efectivo"=>2000,"tarjeta"=>1338}}).fetch("id")
    refund=write.call("devoluciones",{"shift"=>shift,"sale"=>sale,"book"=>a,"quantity"=>1,"reason"=>"Prueba","payments"=>{"efectivo"=>1234}})
    query={"fuente"=>"actual","desde"=>Date.today.iso8601,"hasta"=>Date.today.iso8601}
    filtered=query.merge("autor"=>"autora unica","editorial"=>"sello sur","categoria"=>"ficcion","titulo"=>"RAIZ")
    sample=store.sales_articles(filtered)
    raise "Subtotal por ejemplares distinto" unless sample["totales"]=={"importe"=>"12.3400","unidades"=>1,"documentos"=>2,"articulos"=>1}
    raise "Respuesta cambió de significado por multiplicidad de etiquetas" unless sample["filas"].size==1 && sample["filas"][0].values_at("articulo","editorial","categoria")==[a,"Coedición · Sello Sur","Ficción · Novela"]
    raise "Serie incorrecta" unless sample["diario"].first.values_at("importe","unidades","documentos")==["12.3400",1,2]
    ["ALIAS-01","0-306-40615-2","AAA"].each{|code|raise "Código equivalente" unless store.sales_articles(query.merge("codigo"=>code))["totales"]==sample["totales"]}
    full=store.sales_articles(query)
    raise "Una venta mixta cuenta una sola vez" unless full["totales"]=={"importe"=>"21.0400","unidades"=>2,"documentos"=>2,"articulos"=>2}
    ranked=store.sales_article_ranking(query.merge("dimension"=>"titulo","metrica"=>"unidades"))
    raise "Falta cobertura parcial para el día abierto de caja" unless ranked.values_at("cobertura","desde_cubierto","hasta_cubierto","dias_parciales")==["parcial",query["desde"],query["hasta"],[query["desde"]]]
    without_coverage=Store.new(db,actor.merge("location"=>"Local B")).sales_article_ranking(query)
    raise "Una sucursal sin movimientos no debe afirmar cobertura" unless without_coverage.values_at("cobertura","desde_cubierto","hasta_cubierto","filas")==["sin_datos",nil,nil,[]]
    detail=store.sales_article_documents(filtered.merge("articulo"=>a))
    raise "Las partidas del artículo se inflaron por otros títulos/pagos" unless detail["totales"]=={"importe"=>"12.3400","unidades"=>1,"documentos"=>2,"partidas"=>2}
    docs=detail["filas"].to_h{|r|[r["origen"],r]}
    raise "Documento de venta incorrecto" unless docs["venta"].values_at("documento","folio","unidades","importe","linea")==[sale,sale,2,"24.6800",nil]
    raise "Devolución incorrecta" unless docs["devolucion"].values_at("documento","unidades","importe")==[refund["id"],-1,"-12.3400"]
    raise "El parámetro artículo amplió los filtros" unless store.sales_article_documents(filtered.merge("articulo"=>b))["filas"].empty?
    raise "El detalle reveló otra sucursal" unless Store.new(db,actor.merge("location"=>"Local B")).sales_article_documents(filtered.merge("articulo"=>a))["filas"].empty?
    csv=CSV.parse(CSV.generate{|out|store.sales_articles_csv(filtered,out)},headers:true)
    raise "Exportación parcial o con columnas erróneas" unless csv.size==1 && csv[0].values_at("Artículo","Editorial","Unidades netas","Documentos","Importe neto de artículos (MXN)")==[a,"Coedición · Sello Sur","1","2","12.3400"]
    db.rows("UPDATE books SET title=? WHERE id=?","=1+2",b)
    csv=CSV.parse(CSV.generate{|out|store.sales_articles_csv(query.merge("codigo"=>"BBB"),out)},headers:true)
    raise "Un título pasó como fórmula" unless csv[0]["Título"]=="'=1+2"
    miss=store.sales_articles(query.merge("categoria"=>"__sin_dato__"))
    raise "Categoría ausente" unless miss["totales"]["importe"]=="8.7000" && miss["filas"].first["articulo"]==b
    other=Store.new(db,actor.merge("location"=>"Local B")).sales_articles(query)
    raise "Alcance de ubicación" unless other["filas"].empty? && other["totales"]["importe"]=="0.0000"
    begin
      Store.new(db,actor.merge("role"=>"caja")).sales_articles(query)
      raise "Falta control de acceso"
    rescue Forbidden
    end
    past=(Date.today-2)
    day=Time.local(past.year,past.month,past.day,23,58).utc.iso8601(6)
    db.rows("UPDATE sales SET at=? WHERE id=?",day,sale)
    prior=store.sales_articles(query.merge("desde"=>past.iso8601,"hasta"=>past.iso8601))
    today=store.sales_articles(query)
    raise "La venta y su devolución conservan sus días respectivos" unless prior["totales"].values_at("importe","documentos")==["33.3800",1] && today["totales"].values_at("importe","unidades","documentos")==["-12.3400",-1,1]
    raise "Fecha inválida" unless (begin;store.sales_articles(query.merge("desde"=>"2026-02-30"));false;rescue Invalid;true;end)
    puts "Partidas nativas, devolución, importe sin prorrateo de pagos, filtros combinados, título con acentos, ISBN, categoría ausente, ubicación y acceso verificados."
  ensure
    db.close
  end
end
