require_relative "mesa_operaciones_navegador"

class OwnershipBrowser < MesaOperationCheck
  def initialize(tmp,output)
    super
    @accounting=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@accounting)]={operator:"Contabilidad ficticia",role:"contabilidad",location:"Sala de ensayo"}
  end
  def seed(db)
    s=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    write=->(path,body){s.write(path,SecureRandom.uuid,body)}
    books={}
    [["A","Atlas del ensayo",10000,3000],["M","Manual del ensayo",5000,nil],["X","Mercancía en revisión",2300,nil]].each do |code,title,price,cost|
      books[code]=write.call("catalogo/alta",{"code"=>"LIB-"+code,"title"=>title,"author"=>"Autora de ensayo","price"=>price,"cost"=>cost}.compact)["id"]
    end
    write.call("inventario/documentos",{"kind"=>"recepcion","reason"=>"Recepción de ensayo","reference"=>"ENT-A","lines"=>[{"book"=>books["A"],"quantity"=>5},{"book"=>books["X"],"quantity"=>1}]})
    revision=s.ownership_info(s.ownership_for([books["A"]]).first)["revision"]
    write.call("inventario/propiedad/revisar",{"articulo"=>books["A"],"consignacion"=>0,"firme"=>5,"referencia"=>"Conteo de ensayo","revision"=>revision})
    [["A",3],["M",2]].each{|key,qty|write.call("consignaciones/recibir",{"book"=>books[key],"quantity"=>qty,"unit_due"=>(key=="M" ? 0 : 1200),"supplier"=>"Proveedor de ensayo","reference"=>"CON-"+key})}
    db.rows("INSERT INTO books VALUES('solo-otra',NULL,'EX-88','Producto del ensayo externo','Autora de ensayo',199,10)")
    db.rows("INSERT INTO stock VALUES('solo-otra','Otra sucursal',87)")
    books
  end
  def cards(values)
    @web.until_js("totales de la selección por modalidad","const values=[...document.querySelectorAll('.prop-kpis strong')].map(n=>n.textContent);return JSON.stringify(values)===JSON.stringify(arguments[0])",values)
  end
  def product_review_and_inventory_sort(db,books)
    @web.viewport(1280,844)
    @web.click(".prop-grid tbody a")
    sees("Por revisar",".mp-ownership")
    @web.click(".mp-ownership-review summary")
    @web.type(".mp-ownership [name=firme]","2")
    @web.type(".mp-ownership [name=referencia]","Acta privada de ensayo")
    @web.click(".mp-ownership button[type=submit]")
    sees("La suma debe coincidir",".mp-ownership")
    @web.type(".mp-ownership [name=firme]","1")
    @web.click(".mp-ownership button[type=submit]")
    sees("Modalidad guardada.",".mp-ownership")
    assert(db.one("SELECT quantity FROM stock WHERE book=? AND location='Sala de ensayo'",books["X"])["quantity"]==1,"revisar la modalidad conserva las existencias")
    @web.emulate("Page.reload",{})
    sees("Acta privada de ensayo",".mp-ownership")
    assert(@web.js("return document.querySelector('.mp-ownership strong').textContent==='En firme'"),"la revisión persiste al reabrir la ficha")
    @web.emulate("Page.navigate",{url:@origin+"/app/inventario?saldo=positivo&autor=Autora%20de%20ensayo"})
    @web.until_js("tres productos locales","return document.querySelectorAll('.mi-book').length===3")
    header='[data-inv=results] [data-sort=modalidad]'
    @web.click(header)
    expected=["Manual del ensayo","Mercancía en revisión","Atlas del ensayo"]
    [expected,expected.reverse].each_with_index do |names,i|
      @web.click(header) if i==1
      @web.until_js("columna Modalidad y filtros conservados",<<~'JS',names,i)
        const rows=[...document.querySelectorAll('[data-inv=results] tbody tr')], params=new URL(location.href).searchParams;
        return params.get('ordenar')==='modalidad' && params.get('direccion')===(arguments[1]===0?'asc':'desc') &&
          params.get('autor')==='Autora de ensayo' && params.get('saldo')==='positivo' &&
          JSON.stringify(rows.map(r=>r.querySelector('.mi-book').textContent))===JSON.stringify(arguments[0]) &&
          rows.every(r=>r.cells[r.cells.length-1].dataset.label==='Modalidad');
      JS
    end
    @web.emulate("Page.navigate",{url:@origin+"/app/en-firme?articulo="+books["X"]})
    cards(["1","1","$23.00","Sin valor registrado"])
    @web.click("#account");@web.click("#signout")
    @web.emulate("Page.navigate",{url:@origin+"/app/producto?id="+books["X"]})
    @web.until_js("acceso de caja","return document.querySelector('#key')?.getClientRects().length")
    @web.type("#key",@cash+ENTER)
    sees("Modalidad de inventario",".mp-ownership")
    assert(@web.js("const p=document.querySelector('.mp-ownership');return p.querySelector('strong').textContent==='En firme' && !p.querySelector('form') && !p.textContent.includes('Acta privada de ensayo')"),"caja consulta la clasificación sin datos de revisión ni acción para modificarla")
  end

  def covered_and_unknown(db,books)
    manager=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    row=manager.ownership_info(manager.ownership_for([books.fetch("X")]).first)
    manager.write("inventario/propiedad/revisar",SecureRandom.uuid,{"articulo"=>books["X"],"revision"=>row.fetch("revision"),"consignacion"=>1,"firme"=>0,"referencia"=>"Acuerdo de ensayo sin tarifa"})
    # The disposable fixture retains two units on the original lot against a physical balance of one.
    db.rows("UPDATE stock SET quantity=1 WHERE book=? AND location=?",books.fetch("M"),"Sala de ensayo")
    @web.click("#account");@web.click("#signout")
    @web.emulate("Page.navigate",{url:@origin+"/app/consignaciones"})
    @web.until_js("acceso de contabilidad","return !!document.querySelector('#key')?.getClientRects().length")
    @web.type("#key",@accounting+ENTER)
    sees("$36.00 MXN","[data-agreed-value]");sees("3 de 5 unidades","[data-agreed-value]")
    sees("1 unidad sin tarifa registrada","[data-agreed-value]");sees("Excluidas por diferencia de saldos: 1 unidad","[data-agreed-value]")
    sees("Los lotes superan el saldo atribuido en 1 unidad","[data-agreed-value]")
    [390,1280].each do |width|
      @web.viewport(width,844)
      assert(@web.js("const r=document.querySelector('[data-agreed-value]').getBoundingClientRect();return r.left>=0 && r.right<=innerWidth+1 && document.documentElement.scrollWidth<=innerWidth+1"),"la cobertura cabe en #{width} px")
    end
    @web.emulate("Page.navigate",{url:@origin+"/app/producto?id="+books["X"]})
    sees("Sin importe comprobado",".mp-ownership [data-agreed-value]")
    sees("1 unidad sin tarifa registrada",".mp-ownership [data-agreed-value]")
    assert(@web.js("return !document.querySelector('.mp-ownership-review')"),"contabilidad consulta sin formulario de edición")
  end
  def exercise
    db=Database.new(@dbfile);books=seed(db)
    @web.go(@origin+"/app/consignaciones");@web.type("#key",@manager+ENTER)
    cards(["2","5","$400.00","$90.00","$36.00 MXN"])
    sees("2 unidades sin costo",".prop-kpis")
    sees("Mixto",".prop-grid")
    sees("5 de 5 unidades con tarifa aplicada","[data-agreed-value]")
    @web.click(".prop-grid [data-sort=valor_pactado_centavos]")
    @web.until_js("cero pactado es un importe ordenable","const t=document.querySelector('.prop-grid tbody tr');return t?.innerText.includes('Manual del ensayo') && t.querySelector('[data-label=\"Valor pactado\"]')?.textContent==='$0.00'")
    @web.click(".prop-grid tbody a")
    sees("Tarifa registrada en cero.","[data-agreed-value]")
    @web.js("history.back()");cards(["2","5","$400.00","$90.00","$36.00 MXN"])
    [1280,390].each do |width|
      @web.viewport(width,844)
      assert(@web.js("return document.documentElement.scrollWidth<=innerWidth && [...document.querySelectorAll('.prop-grid td,.prop-grid .mesa-sort,.prop-kpis strong')].every(e=>e.getBoundingClientRect().width>0 && e.getBoundingClientRect().right<=innerWidth+1)"),"productos, controles y valores visibles en #{width} px")
    end
    @web.click(".prop-grid [data-sort=unidades]")
    @web.until_js("orden de unidades","return document.querySelector('.prop-grid tbody tr td a')?.textContent==='Manual del ensayo'")
    @web.type("#prop-query","LIB-A")
    @web.until_js("sugerencia de producto exacto","return document.querySelector('#prop-query').getAttribute('aria-expanded')==='true'")
    @web.press("ArrowDown","ArrowDown",40);@web.press("Enter","Enter",13)
    cards(["1","3","$300.00","$90.00","$36.00 MXN"])
    @web.click(".prop-grid tbody a")
    @web.until_js("ficha del producto seleccionado","return location.pathname==='/app/producto' && new URL(location.href).searchParams.get('id')===arguments[0]",books["A"])
    sees("$36.00 MXN",".mp-ownership [data-agreed-value]")
    @web.click(".mp-ownership [data-agreed-value] a")
    sees("CON-A",".prop-grid")
    assert(@web.js("return new URL(location.href).searchParams.get('articulo')===arguments[0] && !document.querySelector('.prop-grid').innerText.includes('CON-M')",books["A"]),"lotes filtrados por el artículo exacto")
    @web.js("history.back()");sees("$36.00 MXN",".mp-ownership [data-agreed-value]")
    @web.js("history.back()");cards(["1","3","$300.00","$90.00","$36.00 MXN"])
    @web.go(@origin+"/app/en-firme");cards(["1","5","$500.00","$150.00"])
    @web.click(".prop-switch a:last-child");cards(["1","1","$23.00","Sin valor registrado"])
    sees("Mercancía en revisión",".prop-grid")
    assert(@web.js("return new URL(location.href).searchParams.get('vista')==='por_revisar'"),"cola de revisión enlazable")
    product_review_and_inventory_sort(db,books)
    @web.emulate("Page.navigate",{url:@origin+"/app/producto?id="+books["A"]});sees("Modalidad de inventario",".mp-ownership")
    assert(@web.js("return !document.querySelector('[data-agreed-value]') && !document.querySelector('.mp-ownership').textContent.includes('$36.00')"),"caja no puede ver la valoración pactada")
    covered_and_unknown(db,books)
    puts "Consignación, En firme y Por revisar comprobados en Chromium con unidades y valores independientes, costo faltante, producto mixto, orden móvil, autocomplete exacto y navegación a ficha."
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  Dir.mktmpdir("anaquel-modalidad-"){|d|OwnershipBrowser.new(d,d).run{|s,_|s.exercise}}
end
