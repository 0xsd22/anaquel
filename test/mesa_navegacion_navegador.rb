# Real Chromium, synthetic staff and a disposable store.
require_relative "../bin/ensayo_navegador"
require_relative "../store"

class MesaNavigationBrowser < BrowserRehearsal
  def initialize(tmp,output)
    super
    @warehouse,@accounting=SecureRandom.hex(24),SecureRandom.hex(24)
    [[@warehouse,"Almacén de prueba","almacen"],[@accounting,"Contabilidad de prueba","contabilidad"]].each do |key,name,role|
      @actors[Digest::SHA256.hexdigest(key)]={operator:name,role:role,location:"Sala de ensayo"}
    end
  end
  def signed_out
    @web.until_js("login individual","return !!document.querySelector('#signin') && !document.querySelector('#signin').hidden")
  end
  def sign(key,path="/app")
    @web.go(@origin+path);signed_out
    @web.type("#key",key+ENTER)
    @web.until_js("barra del puesto","return !document.querySelector('#tools').hidden && !document.querySelector('#section-bar').hidden")
  end
  def leave
    @web.click("#account");@web.click("#signout");signed_out
    assert(@web.js("return document.querySelector('#section-bar').hidden && document.querySelector('#tools').hidden"),"cierre oculta menús del usuario anterior")
  end
  def sees_link(route)
    @web.until_js("acceso visible "+route,"const a=document.querySelector('#section-bar a[href='+JSON.stringify(arguments[0])+']');return a && a.getClientRects().length>0",route)
  end
  def routes(allowed,forbidden)
    @web.until_js("menús autorizados",<<~'JS',allowed,forbidden)
      const nav=document.querySelector('#section-bar'),shown=[...nav.querySelectorAll('a[href]')].filter(a=>a.getClientRects().length).map(a=>a.pathname);
      return arguments[0].every(p=>shown.includes('/app/'+p)) && arguments[1].every(p=>!shown.includes('/app/'+p));
    JS
  end
  def check_hierarchy(expected,section,small:false)
    assert(@web.js(<<~'JS',expected,section,small),"grupos de navegación y página actual #{section}")
      const nav=document.getElementById('section-bar'),groups=[...nav.querySelectorAll('.side-group')],actual=nav.querySelectorAll('[aria-current=page]');
      if(JSON.stringify(groups.map(g=>g.querySelector('h2').textContent))!==JSON.stringify(arguments[0]) || actual.length!==1 || actual[0].pathname!=='/app/'+arguments[1])return false;
      const style=getComputedStyle(actual[0]),plain=nav.querySelector('.side-group .side-link:not([aria-current])');
      if(!plain || style.backgroundColor===getComputedStyle(plain).backgroundColor || style.fontWeight<=getComputedStyle(plain).fontWeight)return false;
      return groups.every(g=>{
        const h=g.querySelector('h2'),list=g.querySelector('ul'),a=list?.querySelector('li > a:not([aria-current])') || plain,hs=getComputedStyle(h),as=getComputedStyle(a);
        return list?.getAttribute('aria-labelledby')===h.id && list.children.length && Number(hs.fontWeight)>Number(as.fontWeight) &&
          parseFloat(hs.fontSize)>parseFloat(as.fontSize) && (!arguments[2] || [...list.querySelectorAll('a')].every(x=>x.getBoundingClientRect().height>=44));
      });
    JS
  end
  def search_product(id)
    @web.emulate("Input.dispatchKeyEvent",{type:"rawKeyDown",key:"k",code:"KeyK",windowsVirtualKeyCode:75,modifiers:2})
    @web.emulate("Input.dispatchKeyEvent",{type:"keyUp",key:"k",code:"KeyK",windowsVirtualKeyCode:75,modifiers:2})
    @web.until_js("atajo de búsqueda con foco","return document.querySelector('#finder').open && document.activeElement.id==='finder-input'")
    @web.type("#finder-input","NAV-FICHA")
    @web.until_js("producto encontrado", "return [...document.querySelectorAll('#finder-results button')].some(b=>b.querySelector('span')?.textContent==='Cuaderno de prueba')")
    @web.press("ArrowDown","ArrowDown",40)
    @web.type("#finder-results button:focus",ENTER,clear:false)
    @web.until_js("enlace público a la ficha", "return location.pathname==='/app/producto' && new URL(location.href).searchParams.get('id')===arguments[0] && document.querySelector('.mp-head h1')?.textContent==='Cuaderno de prueba'",id)
  end
  def purchase_finder
    @web.click("#search-open")
    @web.type("#finder-input","compras")
    @web.until_js("compras dirige a una sola sección de proveedores",<<~'JS')
      const group=[...document.querySelectorAll('#finder-results section')].find(s=>s.querySelector('h3,h2')?.textContent==='Secciones');
      const buttons=group && [...group.querySelectorAll('button')];
      if(!buttons || buttons.length!==1 || buttons[0].querySelector('span')?.textContent!=='Pedidos y entregas')return false;
      buttons[0].click();return true;
    JS
    sees_link("/app/pedidos-proveedor")
    @web.until_js("registro único de proveedor","return location.pathname==='/app/pedidos-proveedor' && document.querySelector('.sp-workspace h1')?.textContent==='Pedidos y entregas'")
    @web.js("history.back()")
    @web.until_js("regreso desde el buscador","return location.pathname==='/app/inventario' && document.querySelector('[data-inv=state]')?.value==='negativo'")
  end
  def open_drawer
    @web.click("#menu-open")
    @web.until_js("cajón móvil con el menú activo",<<~'JS')
      const d=document.querySelector('#nav-drawer');
      return d.open && d.contains(document.querySelector('#section-bar')) &&
        document.querySelector('#menu-open').getAttribute('aria-expanded')==='true' && d.contains(document.activeElement);
    JS
  end
  def dismissed
    @web.until_js("menú cerrado y foco devuelto","return !document.querySelector('#nav-drawer').open && document.activeElement.id==='menu-open'")
  end
  def mobile
    @web.viewport(390,844)
    @web.until_js("menú móvil sin desbordamiento","return document.querySelector('#menu-open').getClientRects().length && !document.querySelector('#nav-drawer').open && document.documentElement.scrollWidth<=innerWidth")
    open_drawer;sees_link("/app/informes")
    assert(@web.js("return !!document.querySelector('#nav-drawer a[href=\"/app/pedidos-proveedor\"]') && !document.querySelector('#nav-drawer a[href=\"/app/compras\"]')"),"un solo destino de pedidos en el menú móvil")
    check_hierarchy(["Ventas y caja","Productos","Proveedores","Consultas"],"inventario",small:true)
    assert(@web.js("return document.activeElement.getAttribute('href')==='/app/inventario'"),"el cajón enfoca la sección actual")
    20.times do
      @web.press("Tab","Tab",9)
      assert(@web.js("return document.querySelector('#nav-drawer').contains(document.activeElement)"),"Tab conserva el foco en el cajón")
    end
    @web.press("Escape","Escape",27);dismissed
    open_drawer;@web.click("#nav-close");dismissed
    open_drawer
    point=@web.js(<<~'JS')
      const r=document.querySelector('#nav-drawer').getBoundingClientRect(),y=Math.floor(innerHeight/2);
      if(r.right<innerWidth-3)return [innerWidth-2,y];if(r.left>3)return [1,y];return null;
    JS
    if point
      x,y=point
      %w[mousePressed mouseReleased].each{|event|@web.emulate("Input.dispatchMouseEvent",{type:event,x:x,y:y,button:"left",clickCount:1})}
      dismissed;open_drawer
    end
    @web.click('#nav-drawer #section-bar a[href="/app/informes"]')
    @web.until_js("abrir informes conserva foco en contenido y cierra menú",<<~'JS')
      return location.pathname==='/app/informes' && !document.querySelector('#nav-drawer').open &&
        document.activeElement.id==='contenido' && document.documentElement.scrollWidth<=innerWidth;
    JS
  end
  def register_sidebar
    @web.viewport(390,844)
    open_drawer;@web.click("#nav-drawer #cash-link")
    @web.until_js("puesto individual con navegación", "return location.pathname==='/app/caja' && document.querySelector('#workspace') && !document.querySelector('#workspace').hidden && !!document.querySelector('#nav-drawer')")
    @web.type("#cash","50"+ENTER)
    @web.until_js("turno preparado","return !document.querySelector('#checkout').hidden && document.activeElement.id==='q'")
    @web.type("#q","NAV-FICHA"+ENTER)
    @web.until_js("artículo pendiente de cobro","return document.querySelector('#itemCount').textContent==='1 ejemplar'")
    @web.type("#q","consulta sin enviar")
    open_drawer
    routes(%w[inicio apartados documentos caja],%w[inventario compras pedidos-proveedor historia ventas informes catalogo precios consignaciones])
    @web.click("#nav-drawer #cash-link")
    @web.until_js("punto de venta conserva lectura y carrito",<<~'JS')
      return !document.querySelector('#nav-drawer').open && document.activeElement.id==='q' &&
        document.querySelector('#q').value==='consulta sin enviar' && document.querySelector('#itemCount').textContent==='1 ejemplar';
    JS
    open_drawer;@web.click('#nav-drawer #section-bar a[href="/app/inicio"]')
    @web.until_js("inicio del mismo puesto","return location.pathname==='/app/inicio' && document.querySelector('#tasks .work-number')")
    open_drawer;@web.click("#nav-drawer #cash-link")
    @web.until_js("regreso al carrito de la misma cajera",<<~'JS')
      return location.pathname==='/app/caja' && document.querySelector('#itemCount')?.textContent==='1 ejemplar' &&
        document.querySelector('#cart').textContent.includes('Cuaderno de prueba') && document.querySelector('#cashIdentity').textContent.includes('Caja ficticia') &&
        document.documentElement.scrollWidth<=innerWidth;
    JS
  end
  def exercise
    db=Database.new(@dbfile);mgr=Store.new(db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
    book=mgr.write("catalogo/alta",SecureRandom.uuid,{"title"=>"Cuaderno de prueba","code"=>"NAV-FICHA","price"=>2400}).fetch("id")
    mgr.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reason"=>"Ensayo de navegación","reference"=>"NAV-R","lines"=>[{"book"=>book,"quantity"=>2}]})
    @web.viewport(1440,1000);sign(@manager,"/app/inventario?saldo=negativo")
    @web.until_js("filtro inicial del enlace directo","return document.querySelector('[data-inv=state]')?.value==='negativo'")
    routes(%w[inicio ventas inventario pedidos-proveedor consignaciones en-firme apartados facturacion informes catalogo precios documentos caja],%w[compras historia producto])
    check_hierarchy(["Ventas y caja","Productos","Proveedores","Consultas"],"inventario")
    assert(@web.js(<<~'JS'),"menú lateral a la izquierda en escritorio, enlace actual accesible")
      const nav=document.querySelector('#section-bar'),bar=nav.getBoundingClientRect(),main=document.querySelector('#workspace-root').getBoundingClientRect(),
            item=nav.querySelector('a[href="/app/inventario"][aria-current=page]');
      return !!item && bar.left>=0 && bar.right<=main.left+2 && bar.height>innerHeight/2 && document.documentElement.scrollWidth<=innerWidth;
    JS
    [1280,1024].each do |width|
      @web.viewport(width,800)
      assert(@web.js(<<~'JS'),"todo el menú del puesto se lee sin cortes a #{width} px")
        const nav=document.querySelector('#section-bar'),controls=[...nav.querySelectorAll('.side-group h2,.side-link')];
        const last=controls.at(-1).getBoundingClientRect();
        return controls.every(el=>{
          const range=document.createRange();range.selectNodeContents(el);const lines=[...range.getClientRects()];
          return lines.length && Math.max(...lines.map(r=>r.bottom))-Math.min(...lines.map(r=>r.top))<=parseFloat(getComputedStyle(el).lineHeight)+2;
        }) && last.bottom<=innerHeight && nav.scrollHeight<=nav.clientHeight+1 && document.documentElement.scrollWidth<=innerWidth+1;
      JS
    end
    purchase_finder
    search_product(book)
    check_hierarchy(["Ventas y caja","Productos","Proveedores","Consultas"],"producto")
    assert(@web.js("return document.querySelector('#nav-main [aria-current=page]')?.search.includes(arguments[0])",book),"ficha indicada conserva la edición consultada")
    @web.js("history.back()")
    @web.until_js("volver mantiene la selección de inventario","return location.pathname==='/app/inventario' && document.querySelector('[data-inv=state]')?.value==='negativo'")
    mobile
    @web.viewport(1440,1000);leave
    sign(@warehouse)
    @web.until_js("entrada general de almacén","return location.pathname==='/app/inventario'")
    routes(%w[inicio inventario pedidos-proveedor consignaciones en-firme apartados informes documentos],%w[compras ventas caja catalogo precios facturacion historia producto])
    leave;sign(@accounting,"/app/")
    @web.until_js("entrada general de contabilidad","return location.pathname==='/app/ventas'")
    routes(%w[inicio ventas pedidos-proveedor consignaciones en-firme facturacion informes documentos],%w[compras inventario caja apartados catalogo precios historia producto])
    leave;sign(@cash,"/app/precios")
    routes(%w[inicio apartados documentos caja],%w[ventas inventario compras pedidos-proveedor informes consignaciones catalogo precios historia producto])
    check_hierarchy(["Ventas y caja","Consultas"],"inicio")
    @web.until_js("enlace restringido lleva al inicio","return location.pathname==='/app/inicio' && document.querySelector('#workspace-root h1')?.textContent==='Inicio'")
    register_sidebar
    assert(db.one("SELECT count(*) AS n FROM sales")["n"]==0,"navegar no crea operaciones")
  ensure
    db&.close
  end
end
if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-sidebar-") do |tmp|
    MesaNavigationBrowser.new(tmp,tmp).run do |suite,version|
      suite.exercise
      puts "Navegación principal en "+version+": escritorio, cuatro roles, búsquedas y enlaces profundos, móvil a 390 px, Escape, Tab y destinos."
    end
  end
end
