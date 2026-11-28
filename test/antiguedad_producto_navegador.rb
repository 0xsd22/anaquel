require_relative "mesa_producto_navegador"
require_relative "fixtures/archived_supplier_receipts"

class ProductAgeBrowser < ProductPageBrowser
  def seed_age(db)
    place="Sala de ensayo"
    ArchivedSupplierReceiptFixture.seed(db,location:place)
    db.rows("INSERT INTO stock VALUES('archived-sku',?,5)",place)
    db.rows("INSERT INTO movements VALUES('age-open','archived-sku',?,6,'apertura','corte','Ensayo','2025-12-01T12:00:00Z')",place)
    db.rows("INSERT INTO opening_age_parts VALUES('age-open',0,4,'2025-11-20','881','7001'),('age-open',1,2,NULL,NULL,NULL)")
    db.rows("INSERT INTO movements VALUES('age-sale','archived-sku',?,-1,'venta','ticket','Ensayo','2025-12-02T12:00:00Z')",place)
    service=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>place})
    49.times do |n|
      service.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reference"=>"RC-%02d"%n,"reason"=>"Surtido de ensayo","lines"=>[{"book"=>"archived-sku","quantity"=>1}]})
    end
    [["cero",0],["deficit",-4],["sin-ficha",nil]].each do |id,qty|
      db.rows("INSERT INTO books(id,code,title,author,price) VALUES(?,?,?,'Ensayo',100)",id,id,"Artículo "+id)
      db.rows("INSERT INTO stock VALUES(?,?,?)",id,place,qty) unless qty.nil?
      db.rows("INSERT INTO movements VALUES('neg-test',?,?,-4,'apertura','corte','Ensayo','2025-12-01T12:00:00Z')",id,place) if qty && qty<0
    end
    service
  end

  def open_age
    @web.until_js("control de antigüedad disponible","return !!document.querySelector('.mp-age summary')")
    @web.click(".mp-age summary")
  end

  def age_ready(n)
    @web.until_js("recepciones restantes visibles","return document.querySelectorAll('.mp-age-table tbody tr').length===arguments[0] && !document.querySelector('.mp-age [aria-busy=true]')",n)
  end

  def verify_age
    db=Database.new(@dbfile);seed_age(db)
    @web.emulate("Page.addScriptToEvaluateOnNewDocument",{source:<<~'JS'})
      const saved=window.fetch;window.ageReadCount=0;
      window.fetch=function(input,...args){
        if(new URL(input,location.href).pathname.endsWith('/informes/antiguedad/articulo'))window.ageReadCount++;
        return saved.call(this,input,...args);
      };
    JS
    @web.viewport(1280,800);visit("archived-sku");login(@manager)
    @web.until_js("ficha cargada","return !!document.querySelector('.mp-current [data-inv=journal] tbody tr')")
    assert(@web.js("return !document.querySelector('.mp-age').open && window.ageReadCount===0"),"sin lectura de edad hasta abrir el panel")
    open_age;age_ready(50)
    assert(@web.js(<<~'JS'),"FIFO de apertura comprobada y parte sin fecha")
      const rows=[...document.querySelectorAll('.mp-age-table tbody tr')];
      const past=rows.find(r=>r.querySelector('a[href="/app/pedidos-proveedor?origen=historico&id=7001"]'));
      return document.querySelector('.mp-age [data-age-state]').textContent.startsWith('54 ') &&
        [...document.querySelectorAll('.mp-age-bands dd')].map(d=>d.textContent).join(',')==='49,0,3,2' &&
        past.cells[1].textContent==='3' && past.cells[0].textContent.includes('2025') &&
        past.cells[2].textContent.includes('881') && rows.some(r=>r.cells[0].textContent==='Edad desconocida'&&r.cells[1].textContent==='2');
    JS
    @web.click(".mp-age-table a")
    @web.until_js("entrega histórica subyacente","return location.pathname==='/app/pedidos-proveedor' && new URL(location.href).searchParams.get('id')==='7001' && document.querySelector('.sp-archive tbody')?.textContent.includes('Título impreso 1')")
    @web.js("history.back()");@web.until_js("regreso al artículo","return !!document.querySelector('.mp-age')")
    @web.js("const p=document.querySelector('.mp-age');if(!p.open)p.querySelector('summary').click()");age_ready(50)
    @web.viewport(390,844)
    @web.click(".mp-age nav button:last-child");age_ready(1)
    assert(@web.js("return document.documentElement.scrollWidth<=innerWidth+1 && document.querySelector('.mp-age-table td .mp-link').textContent==='Ver documento'"),"última recepción disponible en móvil")
    @web.click(".mp-age-table .mp-link")
    @web.until_js("documento nativo de recepción","return document.querySelector('.mp-current dialog[open]')?.textContent.includes('RC-')")
    @web.click(".mp-current [data-inv=close]")
    position=@web.js(<<~'JS')
      const b=document.querySelector('.mp-age [data-sort=unidades]');b.scrollIntoView({block:'center'});b.focus({preventScroll:true});
      return b.getBoundingClientRect().top;
    JS
    @web.press("Enter","Enter",13,"\r")
    @web.until_js("orden global ascendente en las 51 porciones, página inicial",<<~'JS',position)
      const b=document.querySelector('.mp-age th[aria-sort=ascending] [data-sort=unidades]');
      const rows=document.querySelectorAll('.mp-age-table tbody tr');
      return b && document.activeElement===b && Math.abs(b.getBoundingClientRect().top-arguments[0])<=4 &&
        rows.length===50 && rows[0].cells[1].textContent==='1' && rows[49].cells[1].textContent==='2' &&
        document.querySelector('.mp-age nav button').disabled;
    JS
    @web.click(".mp-age nav button:last-child");age_ready(1)
    assert(@web.js("return document.querySelector('.mp-age-table tbody tr').cells[1].textContent==='3'"),"la porción mayor está en la página 2")
    @web.click(".mp-age [data-sort=unidades]");age_ready(50)
    assert(@web.js("return !!document.querySelector('.mp-age th[aria-sort=descending] [data-sort=unidades]') && document.querySelector('.mp-age-table tbody tr').cells[1].textContent==='3' && document.querySelectorAll('.mp-age th [data-sort]').length===3"),"orden inverso de unidades y tres encabezados accesibles")
    @web.click(".mp-age nav button:last-child");age_ready(1)
    @web.click(".mp-current [data-inv=book-op]")
    @web.type("[name=units]","2");@web.type("[name=reference]","EDAD-ADICIONAL");@web.type("[name=reason]","Recepción de ensayo")
    @web.click("[data-inv=move-save]")
    @web.until_js("nuevo movimiento conserva el orden en página inicial","return document.querySelector('.mp-age [data-age-state]')?.textContent.startsWith('56 ') && document.querySelector('.mp-age-bands dd')?.textContent==='51' && document.querySelector('.mp-age nav button')?.disabled && !!document.querySelector('.mp-age th[aria-sort=descending] [data-sort=unidades]')")
    [["cero","Saldo físico cero"],["deficit","Déficit de 4"],["sin-ficha","Sin saldo registrado"]].each do |id,phrase|
      visit(id);open_age
      @web.until_js("explicación de "+id,"return document.querySelector('.mp-age [data-age-state]')?.textContent.includes(arguments[0]) && !document.querySelector('.mp-age-table')",phrase)
      assert(@web.js("return window.ageReadCount===0"),"artículo sin registro no consulta antigüedad") if id=="sin-ficha"
    end
    puts "Antigüedad por artículo comprobada: lectura bajo demanda, apertura fechada y sin fecha, entrega original, recepción actual, paginación y recálculo tras recibir, saldo cero, déficit y ausencia de stock."
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  Dir.mktmpdir("anaquel-edad-producto-"){|tmp|ProductAgeBrowser.new(tmp,tmp).run{|suite,_|suite.verify_age}}
end
