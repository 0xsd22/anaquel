# A disposable native shop. The final historical case uses synthetic archive rows.
require_relative "../bin/ensayo_navegador"
require_relative "../store"

class ProductPageBrowser < BrowserRehearsal
  def login(key)
    @web.until_js("entrada individual","return !!document.querySelector('#key') && !document.querySelector('#signin').hidden")
    @web.type("#key",key+ENTER)
  end
  def logout
    @web.click("#account");@web.click("#signout")
    @web.until_js("cierre de sesión","return !!document.querySelector('#signin') && !document.querySelector('#signin').hidden")
  end
  def link(id,params={})
    @origin+"/app/producto?"+URI.encode_www_form({id:id}.merge(params))
  end
  def visit(id,params={})
    response=@web.emulate("Page.navigate",{url:link(id,params)})
    raise "No se pudo abrir la ficha" if response["errorText"]
    @web.until_js("ruta de la edición con fechas normalizadas",<<~'JS',id,params)
      const u=new URL(location.href);
      return document.readyState==='complete' && u.pathname==='/app/producto' && u.searchParams.get('id')===arguments[0] &&
        Object.entries(arguments[1]).every(([k,v])=>u.searchParams.get(k)===v);
    JS
  end
  def totals(list)
    @web.until_js("resumen de una sola edición",<<~'JS',list)
      const v=[...document.querySelectorAll('.mp-totals dd')].map(n=>n.textContent);
      return JSON.stringify(v)===JSON.stringify(arguments[0]);
    JS
  end
  def exercise
    db=Database.new(@dbfile);staff=Store.new(db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
    write=->(path,body){staff.write(path,SecureRandom.uuid,body)}
    a,b=%w[ED-001 ED-002].map{|code|write.call("catalogo/alta",{"title"=>"Ediciones con el mismo nombre","code"=>code,"price"=>2750})["id"]}
    write.call("inventario/documentos",{"kind"=>"recepcion","reason"=>"Ensayo","reference"=>"ED-R","lines"=>[{"book"=>a,"quantity"=>6},{"book"=>b,"quantity"=>5}]})
    sh=write.call("turnos/abrir",{"opening"=>10000}).fetch("turno").fetch("id")
    write.call("ventas",{"shift"=>sh,"items"=>[{"book"=>a,"quantity"=>2,"price"=>2750},{"book"=>b,"quantity"=>3,"price"=>2750}],"payments"=>{"efectivo"=>13750}})
    write.call("apartados",{"customer_ref"=>"Apartado de ensayo","expires_at"=>(Time.now.utc+3600).iso8601,"lines"=>[{"book"=>a,"quantity"=>1}]})
    @web.viewport(390,844);visit(a);login(@manager)
    totals(["2","$55.00","1"])
    assert(@web.js(<<~'JS'),"ficha exacta, reservas actuales, metadatos ausentes y móvil")
      const fields=document.querySelector('[data-product=facts]');
      return document.querySelector('.mp-head h1').textContent==='Ediciones con el mismo nombre' &&
        [...document.querySelectorAll('[data-product=stock] dd')].map(n=>n.textContent).join(',')==='4,1,3' &&
        [...fields.querySelectorAll('dt')].find(n=>n.textContent==='ISBN').nextElementSibling.textContent==='Sin registrar' &&
        [...document.querySelectorAll('.mp-values dd:first-of-type')].map(n=>n.textContent).join('|')==='$110.00|$82.50|Sin costo registrado' &&
        fields.textContent.includes('ED-001') && !fields.textContent.includes('ED-002') &&
        !!document.querySelector('.mp-current [data-inv=book-op]') && !!document.querySelector('.mp-current [data-inv=journal]') &&
        document.documentElement.scrollWidth<=innerWidth;
    JS
    @web.js("const p=document.querySelector('[data-product=period]');p.value='7';p.dispatchEvent(new Event('change'))")
    @web.until_js("siete columnas diarias","return document.querySelectorAll('.mp-plot button').length===7 && new URL(location.href).searchParams.get('periodo')==='7'")
    @web.click("[data-metric=revenue]");@web.click(".mp-plot button:last-child")
    @web.until_js("documento de la fecha y la edición","return document.querySelector('.mp-docs tbody tr')?.textContent.includes('$55.00')")
    [390,1024,1280].each do |width|
      @web.viewport(width,900)
      assert(@web.js(<<~'JS',width),"documentos completos y ordenables a #{width} px")
        const table=document.querySelector('.mp-document-table'),parent=table.parentElement,row=table.tBodies[0].rows[0],heads=[...table.tHead.rows[0].cells];
        return document.documentElement.scrollWidth<=innerWidth && parent.scrollWidth<=parent.clientWidth+2 &&
          row.cells.length===5 && [...row.cells].every((c,i)=>c.offsetWidth>0 && c.textContent.trim() && c.dataset.label===heads[i].dataset.label) &&
          heads.every(h=>h.querySelector('button[data-sort]')?.getBoundingClientRect().width>0) &&
          (arguments[0]>650 || getComputedStyle(row).display==='grid');
      JS
    end
    @web.viewport(390,844);@web.click('.mp-docs [data-sort=importe]')
    @web.until_js("orden de importe en teléfono","return !!document.querySelector('.mp-docs th[aria-sort=ascending] [data-sort=importe]') && !!document.querySelector('.mp-docs tbody tr')")
    visit(a,{periodo:"7",fuente:"actual"});totals(["2","$55.00","1"])
    visit("identificador-inexistente")
    @web.until_js("artículo inexistente","return document.querySelector('.mp-page [role=alert]')?.textContent.includes('Producto no encontrado')")
    logout;visit(b);login(@cash)
    @web.until_js("consulta limitada de caja","return document.querySelector('[data-product=facts]')?.textContent.includes('ED-002') && !document.querySelector('[data-product=sales]')")
    assert(@web.js("return document.querySelector('.mp-values')?.textContent.includes('$55.00') && !document.querySelector('.mp-values').textContent.includes('costo')"),"caja ve los importes de lista")
    logout
    fake_history=<<~'JS'
      const real=window.fetch.bind(window);
      const json=v=>new Response(JSON.stringify(v),{headers:{'Content-Type':'application/json'}});
      window.fetch=async(input,options)=>{
        const u=new URL(input,location.origin),path=u.pathname;
        if(path==='/api/v1/sesion'){const r=await real(input,options);return r.ok?json({...await r.json(),historia_migrada:true}):r;}
        if(path==='/api/v1/historia')return json({inicio:'2026-05-07',fin:'2026-05-09'});
        if(path==='/api/v1/informes/ventas/articulos' && u.searchParams.get('fuente')==='historico'){
          if(u.searchParams.get('articulo')!==new URL(location.href).searchParams.get('id'))throw Error('Identidad de artículo inesperada.');
          return json({totales:{unidades:-1,importe:'-3.0712',documentos:1},diario:[{dia:'2026-05-08',unidades:-1,importe:'-3.0712',documentos:1}]});
        }
        return real(input,options);
      };
    JS
    @web.command("Page.addScriptToEvaluateOnNewDocument",{source:fake_history})
    visit(a);login(@manager);totals(["-1","−$3.0712","1"])
    assert(@web.js(<<~'JS'),"último día histórico parcial con negativos y límites válidos")
      return document.querySelector('[data-product=range]').textContent.includes('puede ser parcial') && document.querySelector('.mp-plot i.negative') &&
        document.querySelector('[data-product=from]').value==='2026-05-07' && document.querySelector('[data-product=to]').max==='2026-05-09';
    JS
    @web.js("const s=document.querySelector('[data-product=source]');s.value='actual';s.dispatchEvent(new Event('change'))")
    totals(["2","$55.00","1"])
  ensure
    db&.close
  end
end
if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-producto-") do |tmp|
    ProductPageBrowser.new(tmp,tmp).run do |suite,version|
      suite.exercise;puts "Ficha de producto comprobada en "+version+" con dos ediciones, stock, apartados, fechas, gráfico, documento, permisos, fuente histórica y móvil."
    end
  end
end
