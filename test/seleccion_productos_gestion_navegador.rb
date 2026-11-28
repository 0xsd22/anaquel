require_relative "../bin/ensayo_navegador"
require_relative "../store"

class ManagementProductSelection < BrowserRehearsal
  def choose(selector,term)
    @web.type(selector,term)
    @web.until_js("coincidencia visible del catálogo",<<~'JS',selector)
      const input=document.querySelector(arguments[0]),list=document.getElementById(input?.getAttribute('aria-controls'));
      return input?.getAttribute('aria-expanded')==='true' && list?.querySelector('[role=option]')?.textContent.includes('MG-001');
    JS
    @web.press("ArrowDown","ArrowDown",40);@web.press("Enter","Enter",13)
  end
  def verify
    db=Database.new(@dbfile)
    store=Store.new(db,{"operator"=>"Ensayo","role"=>"gerencia","location"=>"Sala de ensayo"})
    id=store.write("catalogo/alta",SecureRandom.uuid,{"code"=>"MG-001","title"=>"Atlas de playas","price"=>1800}).fetch("id")
    store.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reason"=>"Ensayo","reference"=>"Recepción ficticia","lines"=>[{"book"=>id,"quantity"=>4}]})
    @web.go(@origin+"/gestion?tarea=1#inventario");@web.type("#credential",@manager+ENTER)
    @web.until_js("puesto de gestión","return !document.querySelector('#desk').hidden")
    choose("#lookup","Atlas")
    @web.until_js("producto y saldo de sucursal seleccionados","return !document.querySelector('#selectedBook').hidden && document.querySelector('#selection').textContent.includes('4 disponibles')")
    @web.js("const k=document.querySelector('#kind');k.value='conteo';k.dispatchEvent(new Event('change'))")
    @web.until_js("conteo habilitado","return !document.querySelector('#units').disabled")
    @web.type("#units","2");@web.type("#reference","Conteo estante");@web.type("#reason","Revisión física")
    [-1,1].each do |delta|
      store.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"ajuste","reason"=>"Ensayo","reference"=>"Mov #{delta}","lines"=>[{"book"=>id,"delta"=>delta}]})
    end
    @web.click('#movement button[type="submit"]')
    @web.until_js("recuento requerido con el mismo saldo","return !document.querySelector('#retryCount').hidden && document.querySelector('#units').disabled && document.querySelector('#units').value===''")
    assert(db.one("SELECT COUNT(*) AS n FROM stock_documents WHERE kind='conteo'")["n"]==0,"el conteo desactualizado no se guardó")
    @web.click("#retryCount")
    @web.until_js("recuento listo","return !document.querySelector('#units').disabled && document.querySelector('#reference').value==='Conteo estante' && document.querySelector('#reason').value==='Revisión física'")
    @web.type("#units","3");@web.click('#movement button[type="submit"]')
    @web.until_js("recuento registrado","return document.querySelector('#movement').hidden && document.querySelector('#message').textContent.includes('Movimiento registrado')")
    assert(db.one("SELECT quantity FROM stock WHERE book=? AND location='Sala de ensayo'",id)["quantity"]==3,"el recuento actualizado se guardó")
    @web.js("storeNavigation.go('/gestion#apartados?accion=nuevo')")
    @web.until_js("selector del nuevo apartado","return !!document.querySelector('#documentView form input[role=combobox]')")
    choose("#documentView form input[role=combobox]","MG-0")
    @web.until_js("libro incorporado como renglón sin guardar","return document.querySelector('#documentView').textContent.includes('Atlas de playas · MG-001') && !!document.querySelector('#documentView input[type=number]')")
    @web.js("storeNavigation.go('/gestion#catalogo')")
    @web.until_js("campo de catálogo","return !!document.querySelector('#catalogBoard .erp-filters input[role=combobox]')")
    choose("#catalogBoard .erp-filters input","Atlas")
    @web.until_js("catálogo filtrado por SKU","return document.querySelector('#catalogBoard .erp-filters input').value==='MG-001' && document.querySelector('#catalogBoard .erp-results')?.textContent.includes('Atlas de playas')")
    assert(db.one("SELECT count(*) AS total FROM customer_holds")["total"]==0,"la elección no guarda apartados")
    puts "Selección de productos y recuento tras movimientos compensados verificados en Gestión."
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("seleccion-productos-") do |tmp|
    ManagementProductSelection.new(tmp,tmp).run{|suite,_|suite.verify}
  end
end
