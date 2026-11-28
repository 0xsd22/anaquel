# Chromium and PDFKit on the pilot Mac. All documents and accounts are disposable.
require_relative "../bin/ensayo_navegador"
require_relative "../store"
require_relative "leer_hojas_carta"

class SupplierDispatchPages < BrowserRehearsal
  include CartaPDFReadback
  COUNT=63
  PRIVATE_REASON="Anotación interna de pruebas de almacén"
  REFERENCE="DEV-CAJAS-2026"
  REMISSION="REM-LOTE-073"

  def posted_order(db)
    store=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    post=->(action,body){store.write(action,SecureRandom.uuid,body)}
    lines=(1..COUNT).map do |n|
      code=format("VOL-%03d",n)
      title="Cuaderno de la biblioteca "+n.to_s+" · edición encuadernada"
      id=post.call("catalogo/alta",{"code"=>code,"title"=>title,"price"=>98765}).fetch("id")
      {"book"=>id,"quantity"=>n.even? ? 2 : 1}
    end
    draft=post.call("compras/borradores",{"lines"=>lines})
    order=post.call("compras/pedidos",{"supplier"=>"Editorial de prueba","draft"=>draft.fetch("id")}).fetch("id")
    receipt=post.call("compras/recepciones",{"purchase_order"=>order,"reference"=>REMISSION,"lines"=>lines}).fetch("documento")
    returned=post.call("proveedores/pedidos/devolver",{"id"=>order,"referencia"=>REFERENCE,"motivo"=>PRIVATE_REASON,
      "partidas"=>lines.map{|r|{"articulo"=>r.fetch("book"),"cantidad"=>r.fetch("quantity"),"documento_origen"=>receipt}}})
    [order,returned.fetch("documento"),lines.sum{|r|r.fetch("quantity")}]
  end

  def movement_state(db,doc)
    db.rows("SELECT book,delta FROM movements WHERE source_id=? AND source_kind='devolucion_proveedor' ORDER BY book",doc)
  end

  def exercise
    db=Database.new(@dbfile)
    order,doc,total=posted_order(db)
    before=movement_state(db,doc)
    assert(before.size==COUNT && before.sum{|r|-r.fetch("delta")}==total,"un movimiento por producto devuelto")
    labels=db.one("SELECT COUNT(*) AS n FROM supplier_return_item_snapshots p JOIN movements m ON m.id=p.movement WHERE m.source_id=?",doc)
    assert(labels.fetch("n")==COUNT,"identidad de los 63 productos capturada con sus salidas")
    db.rows("UPDATE books SET title='Título corregido después del envío',code='NUEVO-'||code WHERE id IN (SELECT book FROM movements WHERE source_id=?)",doc)
    @web.viewport(390,844)
    @web.go(@origin+"/app/pedidos-proveedor?id="+order)
    @web.type("#key",@manager+ENTER)
    button='[data-supplier-dispatch="'+doc+'"]'
    @web.until_js("reimpresión desde el pedido","return !!document.querySelector(arguments[0])?.getClientRects().length",button)
    @web.click(button)
    @web.until_js("documento preparado para imprimir","return !!document.querySelector('[data-dispatch-print]:not(:disabled)')?.getClientRects().length")
    assert(@web.js("return document.documentElement.scrollWidth<=innerWidth+1"),"vista móvil dentro de la pantalla")
    @web.js("window.dispatchPrints=0;window.print=()=>window.dispatchPrints++")
    @web.click("[data-dispatch-print]")
    @web.until_js("impresión solicitada por el operador","return window.dispatchPrints===1")
    pdf=@web.emulate("Page.printToPDF",{preferCSSPageSize:true,displayHeaderFooter:false,printBackground:true})
    pages=pdf_pages(Base64.strict_decode64(pdf.fetch("data")))
    assert(pages.size>1 && pages.all?{|p|(p.fetch("width")-612).abs<1 && (p.fetch("height")-792).abs<1},"todas las hojas son Carta")
    texts=pages.map{|p|p.fetch("text")}
    all=texts.join("\n")
    codes=all.scan(/VOL-\d{3}/)
    assert(codes==(1..COUNT).map{|n|format("VOL-%03d",n)},"los 63 artículos impresos una vez en orden por título dentro de la remisión")
    assert(texts.reject{|t|!t.include?("VOL-")}.all?{|t|t.match?(/Cantidad|Unidades/i)},"encabezado de cantidades en cada hoja con partidas")
    compact=->(s){s.gsub(/[[:space:]]/,"")}
    assert([REFERENCE,REMISSION,"Editorial de prueba","Total de unidades · "+total.to_s].all?{|s|compact.call(all).include?(compact.call(s))},"referencia, remisión, proveedor y total impresos")
    assert(texts.all?{|page|compact.call(page).include?(REFERENCE)},"cada hoja suelta identifica la devolución")
    assert(texts.last.include?("VOL-063") && texts.last.include?("Recibió"),"el último producto acompaña las firmas")
    assert([PRIVATE_REASON,"987.65","NUEVO-","Título corregido"].none?{|s|all.include?(s)},"copia con datos del envío y sin anotaciones internas")
    assert(movement_state(db,doc)==before,"el documento de salida conserva todas sus partidas")
    # Simulate an older manual dispatch that predates capture. Its paper can
    # only identify the product from the current catalog.
    db.rows("DELETE FROM supplier_return_item_snapshots WHERE movement IN (SELECT id FROM movements WHERE source_id=?)",doc)
    reader=Store.new(db,{"role"=>"almacen","operator"=>"Almacén de prueba","location"=>"Sala de ensayo"})
    old=reader.supplier_return_slip(doc).fetch("partidas")
    assert(old.size==COUNT && old.all?{|r|r["datos_articulo"]=="catalogo_actual" && r["codigo"].start_with?("NUEVO-")},"documento anterior sin instantánea usa el catálogo actual")
    puts JSON.generate(hojas_carta:pages.size,articulos:codes.size,unidades_devueltas:total)
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-devolucion-proveedor-"){|tmp|SupplierDispatchPages.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
