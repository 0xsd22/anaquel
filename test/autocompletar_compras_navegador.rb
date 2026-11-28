require_relative "mesa_operaciones_navegador"

class PurchaseSuggestionsBrowser < MesaOperationCheck
  def options(term)
    @web.until_js("opciones de "+term,"return document.querySelector('.mac-product:not([hidden]) [role=option]') && [...document.querySelectorAll('.mac-product:not([hidden]) [role=option]')].every(n=>n.textContent.includes(arguments[0]))",term)
  end
  def choose_first
    @web.press("ArrowDown","ArrowDown",40)
    assert(@web.js("const id=document.activeElement.getAttribute('aria-activedescendant');return id && document.getElementById(id)?.getAttribute('aria-selected')==='true'"),"opción anunciada con el foco en el campo")
    @web.press("Enter","Enter",13,"\r")
  end
  def exercise
    db=Database.new(@dbfile)
    svc=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    write=->(p,h){svc.write(p,SecureRandom.uuid,h)}
    ids=%w[AZ-01 AZ-02].map{|code|write.call("catalogo/alta",{"code"=>code,"title"=>"Atlas de ensayo","author"=>code=="AZ-01" ? "Autora Abedul" : "Autor Zarco","price"=>1200}).fetch("id")}
    db.rows("INSERT INTO book_aliases(book,kind,value) VALUES(?,?,?)",ids[1],"interno","ESCANER-002")
    @web.viewport(390,844);@web.go(@origin+"/app/pedidos-proveedor")
    @web.until_js("acceso","return !document.querySelector('#signin').hidden");@web.type("#key",@manager+ENTER)
    click_text(".sp-links","Nuevo borrador")
    @web.js(<<~'JS')
      const native=window.fetch.bind(window);window.fetch=(url,opts)=>{
        const u=new URL(url,location.origin);
        if(u.pathname.endsWith('/catalogo/sugerencias') && u.searchParams.get('q')==='Atlas'){
          // A late response from a server/proxy that already finished before cancellation.
          const result=native(url,{...opts,signal:undefined});window.oldSignal=opts.signal;
          return new Promise(resolve=>{window.releaseAtlas=()=>resolve(result);});
        }
        return native(url,opts);
      };
    JS
    input="#mo-draft-search"
    @web.type(input,"Atlas");@web.until_js("primera consulta pendiente","return !!window.releaseAtlas")
    @web.type(input,"Abedul");options("AZ-01")
    @web.js("window.releaseAtlas()")
    assert(@web.js("return window.oldSignal.aborted"),"solicitud anterior abortada")
    assert(@web.js(<<~'JS'),"resultados móviles en la pantalla, cada edición identificada")
      const p=document.querySelector('.mac-product:not([hidden])'),r=p.getBoundingClientRect();
      return document.documentElement.scrollWidth<=innerWidth && r.left>=0 && r.right<=innerWidth && !!r.height &&
        p.querySelector('[role=option]').textContent.includes('Autora Abedul') && p.querySelectorAll('[role=option]').length===1;
    JS
    choose_first;sees("AZ-01",".mo-lines")
    assert(@web.js("return document.querySelectorAll('.mo-lines input').length===1 && document.activeElement.id==='mo-draft-search' && !document.querySelector('.mac-product:not([hidden])')"),"agregar por teclado deja listo el siguiente escaneo")
    @web.type(input,"ESCANER-002"+ENTER);click_text(".mo-matches","Agregar");sees("AZ-02",".mo-lines")
    @web.type(input,"Abedul");options("AZ-01");@web.press("Escape","Escape",27)
    assert(@web.js("return !!document.querySelector('.mo-dialog[open]') && !document.querySelector('.mac-product:not([hidden])')"),"Escape cierra solo sugerencias")
    click_text(".mo-dialog","Guardar borrador");sees("Aprobar y emitir pedido",".mo-dialog")
    rows=JSON.parse(db.one("SELECT lines FROM purchase_drafts")["lines"])
    assert(rows.map{|r|r.values_at("book","quantity")}==ids.map{|id|[id,1]},"dos productos distintos, uno por escaneo de alias y otro por autor")
    visit("apartados");click_text(".mo-head","Crear apartado");@web.type("#mo-hold-search","Abedul");options("AZ-01");choose_first
    sees("Sin unidades disponibles para apartar.",".mo-dialog")
    click_text(".mo-dialog","Cerrar");visit("catalogo");click_text(".mo-head","Nuevo artículo")
    @web.type(".mo-dialog [name=title]","Zarco");options("AZ-02");@web.click(".mac-product:not([hidden]) [role=option]")
    @web.until_js("ficha existente consultable sin duplicar el alta","return document.querySelector('.mo-existing-product a')?.search.includes(arguments[0]) && document.querySelector('.mo-dialog [name=title]').value==='Zarco'",ids.last)
    assert(db.one("SELECT count(*) AS n FROM books")["n"]==2,"seleccionar una ficha para revisarla no crea un producto")
    click_text(".mo-dialog","Cerrar");visit("precios");click_text(".mo-head","Programar descuento")
    @web.type(".mo-dialog input[type=search]","Zarco");options("AZ-02");choose_first
    sees("AZ-02",".mo-dialog");sees("Precio promocional",".mo-entry-form")
    puts "Autocompletado comprobado en Pedidos y entregas, Apartados, Catálogo y Precios, incluida respuesta tardía, teclado, pantalla de 390 px y escaneo exacto por alias."
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  Dir.mktmpdir("anaquel-autocompletar-"){|temp|PurchaseSuggestionsBrowser.new(temp,temp).run{|suite,_|suite.exercise}}
end
