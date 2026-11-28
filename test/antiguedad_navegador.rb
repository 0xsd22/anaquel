require "csv"
require_relative "mesa_operaciones_navegador"

class StockAgeBrowser < MesaOperationCheck
  def seed_ages(db)
    samples=[
      ["atlas","Atlas mixto",[["recepcion",3,91],["recepcion",2,30]]],
      ["mapas","Mapas",[["recepcion",2,90]]],
      ["origen","Tomo de apertura",[["apertura",5,200]]],
      ["def","Déficit de apertura",[["apertura",-2,100]]],
      ["cero","Saldo cero",[]]
    ]
    51.times{|n|samples<<[format("her-%02d",n),format("Fondo %02d",n),[["apertura",1,200]]]}
    db.transaction do
      samples.each do |id,title,events|
        db.rows("INSERT INTO books(id,title,code,author,price) VALUES(?, ?,?,'Autor',1200)",id,title,"E-"+id)
        db.rows("INSERT INTO stock VALUES(?,'Sala de ensayo',?)",id,events.sum{|_,units,_| units})
        events.each do |kind,units,days|
          db.rows("INSERT INTO movements VALUES(?,?,'Sala de ensayo',?,?,'ensayo','Ensayo',?)",SecureRandom.uuid,id,units,kind,(Date.today-days).iso8601+"T15:00:00Z")
        end
      end
    end
  end

  def chosen(key,count,first)
    @web.until_js("tabla del tramo "+key,<<~'JS',key,count,first)
      const t=document.querySelector('.mo-aging table'),q=new URL(location.href).searchParams;
      return q.get('tramo')===arguments[0] && t?.tBodies[0]?.rows.length===arguments[1] &&
        t.tBodies[0].rows[0].cells[0].textContent===arguments[2] && !t.closest('[aria-busy=true]');
    JS
  end

  def selected_csv
    @web.js(<<~'JS')
      const create=URL.createObjectURL,click=HTMLAnchorElement.prototype.click;let blob;
      window.ageCsv=null;URL.createObjectURL=function(file){blob=file;return create.call(URL,file)};
      HTMLAnchorElement.prototype.click=function(){if(!this.download)return click.call(this);
        blob.text().then(text=>window.ageCsv=text);HTMLAnchorElement.prototype.click=click;URL.createObjectURL=create;};
    JS
    click_text(".mo-aging","Descargar CSV de la selección")
    CSV.parse(@web.until_js("CSV del tramo","return window.ageCsv").sub(/\A\uFEFF/,""), headers:true)
  end

  def exercise
    db=Database.new(@dbfile);seed_ages(db)
    @web.viewport(1280,800);@web.go(@origin+"/app/informes?tipo=antiguedad");@web.type("#key",@manager+ENTER)
    @web.until_js("resumen de todas las páginas","return document.querySelector('.mo-age-summary')?.textContent.includes('63 unidades con saldo positivo en 54 artículos')")
    expected={"hasta_30"=>[2,1],"dias_31_a_90"=>[2,1],"mas_de_90"=>[3,1],"edad_desconocida"=>[56,52]}
    expected.each do |band,(units,titles)|
      assert(@web.js("const b=document.querySelector('[data-age-band='+arguments[0]+']');return parseInt(b.querySelector('strong').textContent)===arguments[1] && parseInt(b.querySelector('small').textContent)===arguments[2]",band,units,titles),"resumen nativo #{band}")
    end
    assert(@web.js("return document.querySelector('.mo-aging select').value==='con_existencias' && document.querySelectorAll('.mo-aging tbody tr').length===50"),"solo artículos con saldo positivo por defecto")
    @web.click("[data-age-band=mas_de_90]");chosen("mas_de_90",1,"Atlas mixto")
    assert(@web.js("return [...document.querySelector('.mo-aging tbody tr').cells].slice(1,6).map(c=>c.textContent).join(',')==='5,2,0,3,0'"),"saldo físico repartido entre edades")
    click_text(".mo-aging","Ver detalle");sees("Atlas mixto",".mo-detail")
    assert(@web.js("return document.querySelector('.mo-detail').textContent.includes('E-atlas')"),"diario subyacente del producto")
    @web.click(".mo-aging tbody a");@web.until_js("ficha del artículo","return location.pathname==='/app/producto' && document.querySelector('.mp-head h1')?.textContent==='Atlas mixto'")
    @web.js("history.back()");chosen("mas_de_90",1,"Atlas mixto")
    @web.viewport(390,844);@web.click("[data-age-band=edad_desconocida]");chosen("edad_desconocida",50,"Tomo de apertura")
    @web.click(".mo-aging .mo-sort-toggle");@web.click(".mo-aging [data-sort=titulo]");chosen("edad_desconocida",50,"Fondo 00")
    click_text(".mo-aging","Siguiente");chosen("edad_desconocida",2,"Fondo 50")
    @web.emulate("Page.reload",{});chosen("edad_desconocida",2,"Fondo 50")
    csv=selected_csv
    assert(csv.size==52 && csv.first["titulo"]=="Fondo 00" && csv[-1]["titulo"]=="Tomo de apertura" && csv.all?{|r|r["edad_desconocida"].to_i>0},"exportación completa, filtrada y ordenada desde la página 2")
    @web.click("[data-age-band=deficit]");chosen("deficit",1,"Déficit de apertura")
    assert(@web.js("return document.querySelector('.mo-aging tbody tr').cells[1].textContent==='-2' && document.documentElement.scrollWidth<=innerWidth+1"),"saldo con signo y controles a 390 px")
    @web.click("[data-report=valoracion]");sees("Valoración del inventario",".mo-board")
    assert(@web.js("const p=new URL(location.href).searchParams;return !p.has('tramo') && !p.has('ordenar') && !document.querySelector('.mo-age-summary')"),"cambio de informe sin filtros de antigüedad")
    @web.js(<<~'JS')
      const original=window.fetch;window.fetch=function(input,...options){
        if(new URL(input,location.href).pathname.endsWith('/informes/antiguedad/resumen')){
          window.fetch=original;return Promise.resolve(new Response(JSON.stringify({error:'Corte no disponible en este ensayo'}),{status:503}));
        }
        return original.call(this,input,...options);
      };
    JS
    @web.click("[data-report=antiguedad]");sees("Corte no disponible en este ensayo",".mo-error")
    click_text(".mesa-operaciones","Volver a consultar");chosen("deficit",1,"Déficit de apertura")
    puts "Antigüedad verificada en Chromium: 56 títulos, cuatro tramos, déficit, resumen global, CSV completo de 52 artículos, paginación, ficha y diario a 1280/390 px."
  ensure
    db&.close
  end
end
if __FILE__==$PROGRAM_NAME
  Dir.mktmpdir("anaquel-antiguedad-"){|tmp|StockAgeBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
