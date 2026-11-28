# Run with the local app's Ruby and Chromium. Every record belongs to a disposable store.
require_relative "mesa_producto_navegador"
require_relative "fixtures/warehouse_timeline"

class WarehouseTimelineBrowser < ProductPageBrowser
  def initialize(*args)
    super
    @warehouse=SecureRandom.hex(24)
    @accounting=SecureRandom.hex(24)
    [[@warehouse,"almacen"],[@accounting,"contabilidad"]].each do |key,role|
      @actors[Digest::SHA256.hexdigest(key)]={operator:role+" de ensayo",role:role,location:"Sala de ensayo"}
    end
  end

  def open_history
    @web.until_js("panel histórico del producto","return !!document.querySelector('.mp-warehouse')")
    @web.click(".mp-warehouse > summary")
  end

  def shown(text)
    @web.until_js(text,"return document.querySelector('.mp-warehouse [data-status]')?.textContent.includes(arguments[0])",text)
  end

  def exercise
    db=Database.new(@dbfile)
    store=Store.new(db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
    item=store.write("catalogo/alta",SecureRandom.uuid,{"title"=>"Cuaderno de prueba","code"=>"HIST-01","price"=>1400}).fetch("id")
    store.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reason"=>"Ensayo","reference"=>"HIST-R","lines"=>[{"book"=>item,"quantity"=>8}]})
    visit(item);login(@warehouse)
    open_history;shown("Sin historial de almacén publicado")
    WarehouseTimelineFixture.publish(db,location:"Sala de ensayo",article:item)
    visit(item)
    @web.until_js("carga independiente de Ventas","return !!document.querySelector('.mp-warehouse') && !document.querySelector('[data-product=sales]')")
    assert(@web.js("return !document.querySelector('.mp-warehouse').open && !performance.getEntriesByType('resource').some(r=>r.name.includes('historial-articulo'))"),"panel cerrado sin consultas innecesarias")
    # Hold only the next read request, then fail it. Retry and all subsequent reads use the real local API.
    @web.js(<<~'JS')
      const real=window.fetch;window.fetch=(...args)=>{
        if(!String(args[0]).includes('historial-articulo'))return real(...args);
        window.fetch=real;return new Promise(resolve=>{window.finishWarehouseRead=()=>resolve(new Response(JSON.stringify({error:"Fallo de lectura simulado."}),{status:503,headers:{"Content-Type":"application/json"}}));});
      };
    JS
    open_history;shown("Consultando movimientos")
    @web.until_js("lectura en curso","return typeof window.finishWarehouseRead==='function'")
    @web.js("window.finishWarehouseRead()")
    shown("No se pudo consultar")
    @web.click(".mp-warehouse [data-history] button")
    shown("1–50 de 52")
    assert(@web.js(<<~'JS'),"existencia actual, corte y última página de origen diferenciados")
      return document.querySelector('.mp-stock dd').textContent==='8' && document.querySelector('.mp-warehouse [data-cutoff]').textContent.includes('Corte') &&
        document.querySelector('.mp-warehouse tbody').rows.length===50 && !!document.querySelector('.mp-warehouse [aria-sort=descending] [data-sort=fecha]');
    JS
    assert(@web.js(<<~'JS',String(WarehouseTimelineFixture::BASE+151)),"documento exacto más allá del entero seguro de JS, variación y unidades independientes")
      const row=document.querySelector('.mp-warehouse tbody tr');
      return row.querySelector('[data-label="Documento de origen"]').textContent==='Ref. '+arguments[0]+' · Tipo CN' &&
        row.querySelector('[data-label="Variación"]').textContent==='-3' && row.querySelector('[data-label="Unidades de stock"]').textContent==='3';
    JS
    @web.click(".mp-warehouse [data-page=next]");shown("51–52 de 52")
    @web.js("document.querySelector('.mp-warehouse tbody tr:last-child details summary').focus()")
    @web.press("Enter","Enter",13,"\r")
    @web.until_js("detalle de la observación por teclado","return !!document.querySelector('.mp-warehouse tbody tr:last-child details[open]')")
    assert(@web.js(<<~'JS'),"primera observación, operador y referencia de almacén en su contexto")
      const row=document.querySelector('.mp-warehouse tbody tr:last-child');
      return row.querySelector('[data-label="Variación"]').textContent==='Sin saldo anterior' &&
        !!row.querySelector('details[open]') && row.querySelector('dl').textContent.includes('Código de operador') &&
        !row.querySelector('[data-label="Documento de origen"] a');
    JS
    @web.click(".mp-warehouse [data-sort=saldo]");shown("1–50 de 52")
    @web.until_js("orden de saldo aplicado a todo el conjunto",<<~'JS')
      const q=s=>document.querySelector(s);
      return !!q('.mp-warehouse [aria-sort=ascending] [data-sort=saldo]') &&
        performance.getEntriesByType('resource').some(r=>r.name.includes('historial-articulo') && new URL(r.name).searchParams.get('ordenar')==='saldo' && new URL(r.name).searchParams.get('offset')==='0');
    JS
    filter_dates("2026-01-02","2026-01-01")
    assert(@web.js("return !document.querySelector('.mp-warehouse [name=hasta]').validity.valid"),"período invertido señalado")
    filter_dates("","2026-01-01");shown("1–1 de 1")
    assert(@web.js("return document.querySelector('.mp-warehouse tbody').rows[0].textContent.includes('Sin saldo anterior')"),"hasta inclusivo")
    filter_dates("2026-01-03","");shown("Sin movimientos en las fechas")
    @web.click(".mp-warehouse [data-clear]");shown("1–50 de 52")
    [1280,1024,390].each do |width|
      @web.viewport(width,844)
      assert(@web.js(<<~'JS',width),"tabla legible y ordenable a #{width} px")
        const panel=document.querySelector('.mp-warehouse'),table=panel.querySelector('table'),wrap=table.parentElement,row=table.tBodies[0].rows[0];
        return document.documentElement.scrollWidth<=innerWidth && wrap.scrollWidth<=wrap.clientWidth+2 &&
          [...row.cells].every(c=>c.offsetWidth>0 && c.dataset.label) && [...table.tHead.rows[0].cells].every(c=>c.querySelector('button')?.offsetWidth>0) &&
          (arguments[0]>=650 || getComputedStyle(row).display==='grid');
      JS
    end
    logout;visit(item);login(@accounting);open_history;shown("1–50 de 52")
    logout;visit(item);login(@cash)
    @web.until_js("caja conserva ficha sin historial restringido","return !!document.querySelector('.mp-stock') && !document.querySelector('.mp-warehouse')")
    assert(db.one("SELECT quantity FROM stock WHERE book=?",item)["quantity"].to_i==8,"consulta de archivo preserva el saldo actual")
  ensure
    db&.close
  end

  def filter_dates(from,to)
    @web.js(<<~'JS',from,to)
      const f=document.querySelector('.mp-warehouse form');
      f.elements.desde.value=arguments[0];f.elements.hasta.value=arguments[1];
      f.elements.hasta.dispatchEvent(new Event('input',{bubbles:true}));f.requestSubmit();
    JS
  end
end

if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-almacen-historico-") do |tmp|
    WarehouseTimelineBrowser.new(tmp,tmp).run do |suite,version|
      suite.exercise;puts "Historial de almacén por artículo verificado en #{version}, a 390, 1024 y 1280 px."
    end
  end
end
