require_relative "mesa_operaciones_navegador"
require "csv"

class DailyGlobalBrowser < MesaOperationCheck
  LOCATION="Anaquel · Sucursal de ejemplo" # Internal identity in this disposable store.
  FIRST="2025-10-20"
  SECOND="2025-10-21"
  def initialize(tmp,out)
    super
    @accountant=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@accountant)]={operator:"Contabilidad de ensayo",role:"contabilidad",location:LOCATION}
  end

  def stats(group,n)
    @web.until_js("conteo #{group}=#{n}","const c=document.querySelector('[data-daily-group=\"'+arguments[0]+'\"] small');return c && parseInt(c.textContent,10)===arguments[1]",group,n)
  end

  def review_day(day)
    @web.until_js("selector de día","return !!document.querySelector('#daily-day')")
    @web.js("const e=document.querySelector('#daily-day');e.value=arguments[0];e.form.requestSubmit()",day)
    @web.until_js("consulta del día #{day}","return location.search.includes(arguments[0]) && document.getElementById('daily-day')?.value===arguments[0] && !!document.querySelector('.daily-cards')",day)
  end

  def exercise
    db=Database.new(@dbfile);shop=LOCATION
    owner=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>shop})
    stamp=FIRST+"T18:30:00.000000Z";owner.define_singleton_method(:now){stamp}
    write=->(path,body){owner.write(path,SecureRandom.uuid,body)}
    book=write.call("catalogo/alta",{"code"=>"GLOBAL-01","title"=>"Cuaderno de ensayo","price"=>1000}).fetch("id")
    line={"book"=>book,"quantity"=>1,"price"=>1000}
    write.call("inventario/documentos",{"kind"=>"recepcion","reason"=>"Ensayo","reference"=>"ARR-GLOBAL","lines"=>[{"book"=>book,"quantity"=>6}]})
    hold=write.call("apartados",{"customer_ref"=>"Ensayo","expires_at"=>"2025-10-25T18:00:00Z","lines"=>[{"book"=>book,"quantity"=>1}]}).fetch("id")
    shift=write.call("turnos/abrir",{"opening"=>0}).dig("turno","id")
    sale_body={"shift"=>shift,"items"=>[line],"payments"=>{"efectivo"=>1000}}
    held=write.call("apartados/entregar",sale_body.merge("hold"=>hold)).fetch("id")
    late=write.call("ventas",sale_body).fetch("id")
    returned=write.call("ventas",sale_body).fetch("id")
    write.call("turnos/cerrar",{"shift"=>shift,"counted"=>3000})
    @web.viewport(1280,800);@web.go(@origin+"/app/facturacion");@web.type("#key",@accountant+ENTER)
    @web.until_js("entrada de contabilidad","return !!document.querySelector('#invoice-daily-open')")
    @web.click("#invoice-daily-open");review_day(FIRST);stats("candidatos",3)
    assert(@web.js("return !/Sucursal principal|Sucursal de ejemplo/.test(document.body.innerText) && !document.getElementById('branch') && document.querySelectorAll('.daily-rows tbody tr').length===3 && document.querySelector('.daily-reconciliation').textContent.includes('$30.00')"),"entrega de apartado y ventas contadas una vez")
    stamp=SECOND+"T18:30:00.000000Z"
    request=write.call("facturacion/solicitudes",{"venta"=>late,"receptor"=>{"rfc"=>"XAXX010101000","nombre"=>"Receptor de ensayo","cp"=>"01000","regimen"=>"616","uso"=>"S01"}}).fetch("folio")
    shift=write.call("turnos/abrir",{"opening"=>1000}).dig("turno","id")
    refund=write.call("devoluciones",{"shift"=>shift,"sale"=>returned,"book"=>book,"quantity"=>1,"reason"=>"Devolución de ensayo","payments"=>{"efectivo"=>1000}}).fetch("id")
    write.call("turnos/cerrar",{"shift"=>shift,"counted"=>0})
    review_day(FIRST);stats("candidatos",1);stats("individuales",1);stats("revisar",1);stats("devoluciones",0)
    @web.click("[data-daily-group=candidatos]")
    @web.until_js("selección de candidatos","return document.querySelectorAll('.daily-rows tbody tr').length===1 && document.querySelector('.daily-rows tbody tr').textContent.includes(arguments[0])",held)
    @web.type(".daily-rows a",ENTER,clear:false);sees(held,"#daily-source-title");sees("Cuaderno de ensayo","#daily-global")
    click_text("#daily-global","Volver a la revisión del día");stats("candidatos",1)
    @web.click("[data-daily-group=individuales]");@web.until_js("solicitud individual enlazada","return !!document.querySelector('.daily-rows a[href*=\"solicitud=\"]')")
    @web.click(".daily-rows a[href*='solicitud=']");sees(request,".invoice-detail")
    click_text(".invoice-work","Volver a la revisión diaria");stats("individuales",1)
    review_day(SECOND);@web.click("[data-daily-group=devoluciones]")
    @web.until_js("folio correcto de devolución","return document.querySelector('.daily-rows tbody tr')?.textContent.includes(arguments[0])",refund)
    @web.click(".daily-rows td:nth-child(2) a:first-child");sees(refund,"#daily-source-title");sees("Cuaderno de ensayo","#daily-global")
    click_text("#daily-global","Ver ticket de origen");sees(returned,"#daily-source-title")
    click_text("#daily-global","Volver a la revisión del día");stats("devoluciones",1)
    @web.viewport(390,844);@web.click("#daily-global .mo-sort-toggle");@web.click(".daily-rows button[data-sort=total]")
    @web.until_js("orden global y pantalla móvil","return location.search.includes('orden=total') && !!document.querySelector('#daily-csv') && document.documentElement.scrollWidth<=innerWidth")
    @web.js(<<~'JS')
      const fetchOriginal=window.fetch;let fail=true;
      window.fetch=function(url,opts){
        const u=new URL(url,location.href);
        if(u.pathname.endsWith('/diario.csv')){
          window.csvRequest=u.href;
          if(fail){fail=false;return Promise.resolve(new Response(JSON.stringify({error:'Fallo de descarga de ensayo'}),{status:503}));}
        }
        return fetchOriginal.apply(this,arguments);
      };
      const create=URL.createObjectURL;let blob;URL.createObjectURL=b=>{blob=b;return create.call(URL,b)};
      const click=HTMLAnchorElement.prototype.click;
      HTMLAnchorElement.prototype.click=function(){if(!this.download)return click.apply(this,arguments);blob.text().then(t=>window.csvText=t);};
    JS
    @web.click("#daily-csv");sees("Fallo de descarga de ensayo","#daily-global")
    @web.click("#daily-csv");@web.until_js("descarga con filtro y orden de pantalla","return !!window.csvText && new URL(window.csvRequest).searchParams.get('grupo')==='devoluciones' && new URL(window.csvRequest).searchParams.get('orden')==='total' && !new URL(window.csvRequest).searchParams.has('offset')")
    csv=CSV.parse(@web.js("return window.csvText"),headers:true)
    assert(csv.size==1 && csv[0].fields.include?(refund),"CSV contiene una sola devolución y el folio correcto")
    @web.click(".daily-month summary");sees("$20.00",".daily-month section")
    click_text(".daily-month","20 de octubre de 2025");stats("individuales",1)
    review_day("2025-10-18");sees("Sin ventas ni devoluciones","#daily-empty")
    @web.until_js("último día con actividad","return !!document.querySelector('#daily-last')");@web.click("#daily-last");stats("devoluciones",1)
    @web.js(<<~'JS')
      const original=window.fetch;let failDay=true,failMonth=true;
      window.fetch=function(url,opts){
        const path=new URL(url,location.href).pathname,fail=message=>Promise.resolve(new Response(JSON.stringify({error:message}),{status:503}));
        if(path.endsWith('/global/diario') && failDay){failDay=false;return fail('Consulta diaria de ensayo interrumpida');}
        if(path.endsWith('/global/mes') && failMonth){failMonth=false;return fail('Consulta mensual de ensayo interrumpida');}
        return original.apply(this,arguments);
      };
    JS
    @web.js("document.querySelector('.daily-date').requestSubmit()")
    sees("Consulta diaria de ensayo interrumpida","#daily-global")
    click_text("#daily-global","Volver a consultar");stats("devoluciones",1)
    @web.click(".daily-month summary");sees("Consulta mensual de ensayo interrumpida",".daily-month")
    assert(@web.js("return !!document.querySelector('#daily-csv') && document.querySelectorAll('.daily-rows tbody tr').length===1"),"fallo mensual conserva la revisión diaria")
    click_text(".daily-month","Consultar mes");sees("$20.00",".daily-month section")
    assert(db.one("SELECT COUNT(*) AS n FROM sales").fetch("n").to_i==3 && db.one("SELECT COUNT(*) AS n FROM refunds").fetch("n").to_i==1,"consulta conserva el diario")
    puts "Revisión global diaria verificada a 1280 y 390 px con apartado, solicitud y devolución del día siguiente, ticket, selección, CSV, mes y día sin movimientos."
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-global-diaria-"){|d|DailyGlobalBrowser.new(d,d).run{|suite,_|suite.exercise}}
end
