require_relative "../bin/ensayo_navegador"
require_relative "../store"

class InventorySelectionBrowser < BrowserRehearsal
  def valuation(quantities,amounts,missing)
    labels=["Títulos","Saldo físico neto","Apartados","Disponibles netos","Valor a costo","Valor a precio de lista"]
    expected=labels.zip(quantities.map(&:to_s)+amounts).to_h
    [1280,390].each do |width|
      @web.viewport(width,844)
      @web.until_js("valores de sucursal y selección a #{width} px",<<~'JS',expected,missing)
        const summary=document.querySelector('[data-inv=selection]'),cards=[...document.querySelectorAll('.mi-values .mi-value')];
        if(!summary || cards.length!==2)return false;
        const pairs=Object.fromEntries([...summary.querySelectorAll('dt')].map(dt=>[dt.textContent,dt.nextElementSibling.textContent]));
        const full=cards.map(c=>[c.querySelector('span')?.textContent,c.querySelector('strong')?.textContent,c.querySelector('small')?.textContent]);
        const expected=arguments[0],gaps=arguments[1];
        const summaryText=summary.querySelector('p')?.textContent||'';
        return Object.keys(pairs).length===6 && Object.entries(expected).every(([k,v])=>pairs[k]===v) &&
          full[0][0]==='Valor de inventario a costo' && full[0][1]==='$102.50' && full[0][2].includes('2 productos en existencia sin costo') &&
          full[1][0]==='Valor a precio de lista' && full[1][1]==='$204.00' && full[1][2].includes('2 productos en existencia sin precio') &&
          ['precio','costo'].every((field,i)=>gaps[i] ? summaryText.includes(gaps[i]+(gaps[i]===1?' producto':' productos')+' en existencia sin '+field) : !summaryText.includes('sin '+field)) &&
          document.documentElement.scrollWidth<=innerWidth &&
          [...cards,...summary.querySelectorAll('dt,dd')].every(el=>{const r=el.getBoundingClientRect();return r.width>0 && r.left>=0 && r.right<=innerWidth+1;});
      JS
    end
    @web.viewport(1280,844)
  end

  def exercise
    d=Database.new(@dbfile)
    s=Store.new(d,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    54.times do |i|
      id=i.to_s
      price=[1,2].include?(i) ? nil : 200
      cost=[1,3].include?(i) ? nil : (i.zero? ? 125 : 100)
      d.rows("INSERT INTO books VALUES(?,NULL,?,?,?,?,?)",id,"B-"+id,"Prueba "+id,"Autor",price,cost)
      d.rows("INSERT INTO stock VALUES(?,'Sala de ensayo',?)",id,(i==53 ? -2 : 2))
      area=i<2 ? "papeleria" : i==53 ? "restaurante" : "libreria"
      subtype=i<2 ? "Cuadernos" : i<52 ? "Narrativa" : nil
      d.rows("INSERT INTO book_business_source VALUES(?,?,?,'ensayo')",id,area,subtype)
      d.rows("INSERT INTO book_categories VALUES(?,'M1','Ensayo'),(?,'M2','Ensayo')",id,id)
    end
    s.write("apartados",SecureRandom.uuid,{"customer_ref"=>"Prueba","expires_at"=>(Time.now.utc+3600).iso8601,"lines"=>[{"book"=>"0","quantity"=>2}]})
    @web.go(@origin+"/app/inventario")
    @web.type("#key",@manager+ENTER)
    valuation([54,104,2,102],["$102.50","$204.00"],[2,2])
    @web.go(@origin+"/app/inventario?categoria=Ensayo")
    @web.until_js("resumen multipágina","return document.querySelector('.mi-selection dd')?.textContent==='54' && document.querySelectorAll('.mi-book').length===50")
    assert(@web.js("return document.querySelector('.mi-selection p').textContent.includes('52 con saldo positivo · 1 en cero · 1 con saldo negativo')"),"distribución de disponibles")
    @web.until_js("áreas comerciales navegables","const row=[...document.querySelectorAll('[data-chart-group]')].find(x=>x.textContent.includes('Papelería'));if(!row)return false;row.click();return true")
    @web.until_js("cuatro unidades en cuadernos","const row=document.querySelector('[data-chart-group]');return new URL(location.href).searchParams.get('area')==='papeleria' && row?.textContent.includes('Cuadernos') && row.querySelector('strong').textContent==='4'")
    valuation([2,4,2,2],["$2.50","$4.00"],[1,1])
    @web.click("[data-chart-group]")
    @web.until_js("dos títulos al abrir subcategoría","return new URL(location.href).searchParams.get('subcategoria')==='Cuadernos' && document.querySelectorAll('.mi-book').length===2")
    @web.go(@origin+"/app/inventario?categoria=Ensayo")
    @web.until_js("selección completa de vuelta","return document.querySelector('.mi-selection dd')?.textContent==='54'")
    group='[data-chart-group]'
    @web.until_js("grupos completos","return document.querySelector('[data-chart-group]')?.querySelector('strong').textContent==='102' && document.querySelectorAll('[data-chart-group]').length===3")
    @web.until_js("grupo Librería listo para usar con teclado",<<~'JS')
      if(document.querySelector('[data-inv=overview] h2')===null || document.querySelector('[data-inv=results]')?.getAttribute('aria-busy')==='true')return false;
      const btn=[...document.querySelectorAll('[data-chart-group]')].find(b=>b.querySelector('.mi-chart-label')?.firstChild?.textContent==='Librería');
      if(!btn || !btn.getClientRects().length || btn.querySelector('strong')?.textContent!=='102')return false;
      btn.focus();return document.activeElement===btn;
    JS
    @web.press("Enter","Enter",13,"\r")
    @web.until_js("desglose por subcategorías",<<~'JS')
        const group=document.querySelector('[data-inv=commercial]');
        return new URL(location.href).searchParams.get('area')==='libreria' &&
          group?.querySelector('h3')?.textContent==='Subcategorías de Librería' &&
          [...group.querySelectorAll('[data-chart-group]')].some(b=>b.querySelector('.mi-chart-label')?.firstChild?.textContent==='Narrativa') &&
          document.querySelector('.mi-selection dd')?.textContent==='51';
      JS
    @web.click(group)
    @web.until_js("títulos de la subcategoría","return location.search.includes('subcategoria=Narrativa') && document.querySelector('.mi-selection dd')?.textContent==='50' && document.activeElement?.classList.contains('mi-book')")
    @web.click('[data-chart-back]')
    @web.until_js("volver a Librería","return document.querySelectorAll('[data-chart-group]').length===2 && location.search.includes('area=libreria') && !location.search.includes('subcategoria=')")
    @web.click('[data-chart-back]')
    @web.until_js("volver a las áreas","return document.querySelector('[data-inv=commercial] h3')?.textContent==='Unidades por área' && location.search.includes('categoria=Ensayo')")
    @web.js("const s=document.querySelector('[data-chart-metric]'); s.value='deficit';s.dispatchEvent(new Event('change'));")
    assert(@web.js("return document.querySelector('[data-chart-group]').innerText.includes('Restaurante') && document.querySelector('[data-chart-group] strong').textContent==='2'"),"déficit separado del stock positivo")
    @web.click('[data-sort="disponible"]')
    @web.until_js("menor disponible en el catálogo completo","return document.querySelector('[aria-sort=ascending] [data-sort=disponible]') && document.querySelector('.mi-book')?.textContent==='Prueba 53'")
    @web.click('[data-sort="disponible"]')
    @web.until_js("mayor disponible en el catálogo completo","return document.querySelector('[aria-sort=descending] [data-sort=disponible]') && document.querySelector('.mi-book')?.textContent==='Prueba 1'")
    saved=@web.js("return location.href")
    assert(saved.include?("categoria=Ensayo") && saved.include?("ordenar=disponible") && saved.include?("direccion=desc"),"orden y facetas en el enlace")
    @web.go(saved)
    @web.until_js("orden conservado al volver","return document.querySelector('[aria-sort=descending] [data-sort=disponible]') && document.querySelector('.mi-book')?.textContent==='Prueba 1'")
    @web.click('[data-inv="next"]')
    @web.until_js("totales estables en página dos","return document.querySelectorAll('.mi-book').length===4 && document.querySelector('.mi-selection dd')?.textContent==='54'")
    assert(@web.js("return [...document.querySelectorAll('.mi-book')].pop().textContent==='Prueba 53'"),"menor disponible al final")
    @web.type('[data-inv="term"]',"B-0"+ENTER)
    valuation([1,2,2,0],["$2.50","$4.00"],[0,0])
    assert(@web.js("return document.querySelector('[data-inv=scope] option[value=local]').textContent==='Con ficha de inventario' && !document.querySelector('#branch') && document.querySelector('[data-inv=overview]').textContent.includes('Todo el inventario') && document.querySelector('[data-inv=overview] [data-filter=positivo] strong').textContent==='106'"),"totales de sucursal independientes")
    @web.click('[data-inv="results"] .mi-book')
    @web.until_js("diario del artículo seleccionado","return location.pathname==='/app/producto' && !!document.querySelector('.mp-current [data-inv=journal]') && document.querySelector('.mp-head h1')?.textContent==='Prueba 0'")
    @web.js("history.back()");@web.until_js("búsqueda recuperada","return document.querySelector('[data-inv=term]')?.value==='B-0'")
    @web.type('[data-inv="term"]',"fuera-de-catalogo"+ENTER)
    valuation([0,0,0,0],["$0.00","$0.00"],[0,0])
    @web.viewport(390,844)
    assert(@web.js("return document.querySelector('.mi-selection').getBoundingClientRect().right<=innerWidth && document.documentElement.scrollWidth===innerWidth"),"resumen visible en móvil")
    puts "Totales de inventario y selección, segunda página, apartados, búsqueda vacía y diseño a 390 px verificados."
  ensure
    d&.close
  end
end

if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-resumen-seleccion-"){|tmp|InventorySelectionBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
