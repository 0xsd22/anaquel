require_relative "mesa_operaciones_navegador"

class MesaCatalogPurchaseCheck < MesaOperationCheck
  def type(name,value)
    selector=".mo-dialog[open] [name="+name+"]"
    @web.until_js("campo editable de la ficha","const f=document.querySelector(arguments[0]);return f && !f.disabled && !!f.getClientRects().length",selector)
    @web.type(selector,value)
  end
  def business_area(value)
    @web.js("const f=document.querySelector('.mo-dialog select[name=area]');f.value=arguments[0];f.dispatchEvent(new Event('change',{bubbles:true}))",value)
  end
  def close;click_text(".mo-dialog","Cerrar");end
  def exercise
    db=Database.new(@dbfile)
    @web.go(@origin+"/app/catalogo");@web.until_js("acceso de gerencia","return document.querySelector('#signin')?.hidden===false")
    @web.type("#key",@manager+ENTER);click_text(".mo-head","Nuevo artículo")
    type("code","EAN-00021");type("title","Novedad de ensayo");type("author","Autora ficticia");type("price","29.95");type("cost","18,25");type("editoriales","Faro");type("materias","Ensayo");type("distribuidores","Ruta inicial")
    business_area("papeleria");type("subcategoria","Cuadernos de ensayo")
    click_text(".mo-entry-form","Guardar artículo");sees("Artículo registrado",".mo-dialog")
    book=db.one("SELECT * FROM books WHERE code=?", "EAN-00021")
    assert(book.values_at("title","price","cost","isbn")==["Novedad de ensayo",2995,1825,nil],"artículo nuevo completo con decimales exactos")
    assert(db.one("SELECT area,subcategory FROM effective_book_business WHERE book=?",book["id"]).values_at("area","subcategory")==["papeleria","Cuadernos de ensayo"],"área y subcategoría propia al crear el artículo")
    assert(db.one("SELECT label FROM effective_book_distributors WHERE book=?",book["id"])["label"]=="Ruta inicial","distribuidor al crear")
    click_text(".mo-dialog","Revisar precio");sees("Novedad de ensayo",".mo-dialog")
    type("price","32.05");type("reason","Actualización ficticia");click_text(".mo-entry-form","Guardar precio");sees("Precio actualizado · $32.05",".mo-dialog")
    close;click_text(".mo-gridtable","Editar clasificación");type("materias","Poesía")
    type("distribuidores","Ruta ini");click_text(".mo-distributor-options","Ruta inicial")
    assert(@web.js("return document.querySelector('.mo-dialog [name=distribuidores]').value==='Ruta inicial'"),"nombre tomado del catálogo")
    type("distribuidores","Ruta corregida");business_area("restaurante");type("subcategoria","Cafetería de ensayo");click_text(".mo-entry-form","Guardar clasificación")
    @web.until_js("clasificación guardada","return !document.querySelector('.mo-dialog[open]')")
    assert(db.one("SELECT area,subcategory FROM effective_book_business WHERE book=?",book["id"]).values_at("area","subcategory")==["restaurante","Cafetería de ensayo"],"edición nativa reemplaza área y subcategoría")
    assert(db.one("SELECT label FROM effective_book_distributors WHERE book=?",book["id"])["label"]=="Ruta corregida","corrección del distribuidor")
    assert(db.one("SELECT label FROM effective_book_categories WHERE book=?",book["id"])["label"]=="Poesía","edición de categoría")
    close if @web.js("return !!document.querySelector('.mo-dialog[open]')")
    visit("precios");sees("Novedad de ensayo");click_text(".mo-head","Programar descuento")
    @web.type(".mo-dialog input[type=search]","EAN-00021"+ENTER);click_text(".mo-dialog","Seleccionar");sees("Precio promocional",".mo-entry-form")
    type("price","27.50");type("reason","Promoción de ensayo")
    @web.js(<<~'JS')
      for(const [n,delta] of [['starts',-60000],['ends',3600000]]){
        const d=new Date(Date.now()+delta);d.setMinutes(d.getMinutes()-d.getTimezoneOffset());
        document.querySelector('.mo-dialog input[name='+n+']').value=d.toISOString().slice(0,16);
      }
    JS
    click_text(".mo-entry-form","Programar descuento");sees("Descuento registrado · $27.50",".mo-dialog")
    close;sees("$27.50",".mo-gridtable")
    visit("pedidos-proveedor");click_text(".sp-links","Nuevo borrador")
    @web.type("#mo-draft-search","EAN-00021"+ENTER);click_text(".mo-matches","Agregar");@web.type(".mo-lines input","3")
    click_text(".mo-dialog","Guardar borrador");sees("Aprobar y emitir pedido",".mo-dialog")
    assert(db.one("SELECT count(*) AS n FROM purchase_orders")["n"]==0,"revisión antes de emitir")
    draft=db.one("SELECT id FROM purchase_drafts").fetch("id")
    visit("precios")
    @web.emulate("Page.navigate",{url:@origin+"/app/compras?borrador="+draft})
    @web.until_js("redirección al folio original","const u=new URL(location.href);return u.pathname==='/app/pedidos-proveedor' && u.searchParams.get('borrador')===arguments[0] && document.readyState==='complete'",draft)
    sees(draft,".mo-dialog")
    assert(@web.js("const u=new URL(location.href);return u.pathname==='/app/pedidos-proveedor' && u.searchParams.get('borrador')===arguments[0]",draft),"el enlace anterior abre el borrador exacto")
    type("supplier","Distribuidora de ensayo");click_text(".mo-entry-form","Aprobar y emitir pedido");sees("Distribuidora de ensayo",".sp-stage")
    assert(db.one("SELECT o.supplier,l.ordered,l.received FROM purchase_orders o JOIN purchase_lines l ON o.id=l.purchase_order").values_at("supplier","ordered","received")==["Distribuidora de ensayo",3,0],"pedido emitido una vez con las unidades solicitadas")
    order=db.one("SELECT id FROM purchase_orders").fetch("id")
    assert(@web.js("return location.pathname==='/app/pedidos-proveedor' && new URL(location.href).searchParams.get('id')===arguments[0]",order),"el borrador emitido abre el pedido exacto")
    click_text(".sp-stage","Recibir manualmente");sees(order,".mo-dialog")
    puts "Alta de artículo, precio, descuento, borrador, revisión por folio y emisión del pedido verificados en la nueva interfaz."
  ensure
    db&.close
  end
end
if __FILE__==$PROGRAM_NAME
  File.umask(0077);Dir.mktmpdir("anaquel-mesa-alta-compra-"){|d|MesaCatalogPurchaseCheck.new(d,d).run{|s,_|s.exercise}}
end
