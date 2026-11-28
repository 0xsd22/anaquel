require "csv"
require_relative "mesa_operaciones_navegador"

class RotationBrowser < MesaOperationCheck
  def rows_match(expected)
    @web.until_js("rotación por artículo",<<~'JS',expected)
      const rows=[...document.querySelectorAll('.mo-turnover tbody tr')].map(r=>[...r.cells].map(c=>c.textContent));
      return arguments[0].every((row,index)=>JSON.stringify(rows[index])===JSON.stringify(row));
    JS
  end

  def download
    @web.js(<<~'JS')
      const create=URL.createObjectURL,click=HTMLAnchorElement.prototype.click;let blob;
      window.rotationCSV=null;URL.createObjectURL=function(file){blob=file;return create.call(URL,file);};
      HTMLAnchorElement.prototype.click=function(){
        if(!this.download)return click.call(this);
        blob.text().then(text=>window.rotationCSV=text);URL.createObjectURL=create;HTMLAnchorElement.prototype.click=click;
      };
    JS
    click_text(".mo-turnover","Descargar CSV de la selección")
    text=@web.until_js("CSV completo","return window.rotationCSV")
    CSV.parse(text.sub(/\A\uFEFF/,""),headers:true)
  end

  def exercise
    db=Database.new(@dbfile)
    location="Sala de ensayo"
    rows=[
      ["a","Atlas de arena",19,[["apertura",10,0],["recepcion",10,1],["venta",-6,1],["devolucion_cliente",2,1],["recepcion",3,2]]],
      ["b","Brújula del norte",0,[["apertura",4,1],["venta",-4,1]]],
      ["c","Cuaderno de notas",1,[["traslado",3,1],["venta",-2,1]]],
      ["d","Diario de viaje",3,[["apertura",2,0],["devolucion_cliente",1,1]]]
    ]
    50.times{|i|rows<<["z#{i}","Reposo #{i}",3,[["apertura",3,0]]]}
    rows.each do |id,title,now,events|
      db.rows("INSERT INTO books(id,title,code,author,price) VALUES(?,?,?,'Autora',1200)",id,title,"E-"+id)
      db.rows("INSERT INTO stock VALUES(?,?,?)",id,location,now)
      db.rows("INSERT INTO book_business_source VALUES(?,?,?,'ensayo')",id,id.start_with?("z") ? "papeleria" : "libreria","Viajes")
      events.each do |kind,delta,t|
        date=["2026-01-01","2026-01-08","2026-02-03"][t]+"T15:00:00.000000Z"
        db.rows("INSERT INTO movements VALUES(?,?,?,?,?,'prueba','Ensayo',?)",SecureRandom.uuid,id,location,delta,kind,date)
      end
    end
    @web.go(@origin+"/app/informes?tipo=rotacion&desde=2026-01-07&hasta=2026-01-09")
    @web.until_js("acceso individual","return !document.querySelector('#signin').hidden");@web.type("#key",@manager+ENTER)
    first=["Brújula del norte","100%","4","0","0+4 de apertura","0"]
    atlas=["Atlas de arena","20%","4","10","10","19"]
    rows_match([first,atlas])
    assert(@web.js("return !!document.querySelector('.mo-turnover [aria-sort=descending] [data-sort=proporcion_vendida]') && !document.querySelector('.mo-turnover-formula').closest('details').open"),"orden inicial y ayuda de cálculo plegada")
    @web.click(".mo-turnover details summary")
    assert(@web.js("return document.querySelector('.mo-turnover-formula').closest('details').open && document.querySelector('.mo-turnover-formula').textContent.includes('saldo anterior + apertura registrada en el período + unidades recibidas')"),"la ayuda muestra el cálculo completo")
    click_text(".mo-turnover","Siguiente")
    @web.until_js("sin base al final, después de valores negativos","const rows=[...document.querySelectorAll('.mo-turnover tbody tr')];return rows.length===4 && rows.at(-2).cells[1].textContent==='-50%' && rows.at(-1).cells[1].textContent==='Sin base'")
    csv=download
    assert(csv.size==54 && csv[0]["titulo"]=="Brújula del norte" && csv[0]["apertura_en_periodo"]=="4" &&
      csv[0]["recibido"]=="0" && Float(csv[0]["proporcion_vendida"])==1.0 && csv[-1]["titulo"]=="Cuaderno de notas" &&
      csv[-1]["proporcion_vendida"].nil?,"CSV con la apertura separada y todas las páginas en el mismo orden")
    @web.click(".mo-turnover-filters details summary")
    @web.js("const el=document.querySelector('.mo-turnover-filters [data-book-filter=area]');el.value='libreria';el.dispatchEvent(new Event('change',{bubbles:true}));")
    rows_match([first,atlas])
    @web.until_js("faceta y página inicial","return document.querySelectorAll('.mo-turnover tbody tr').length===4 && !new URL(location.href).searchParams.has('offset')")
    @web.viewport(390,844);@web.click(".mo-turnover .mo-sort-toggle");@web.click(".mo-turnover [data-sort=recibido]")
    rows_match([atlas])
    @web.until_js("orden de recepción móvil","const table=document.querySelector('.mo-turnover table');return !!table.querySelector('th[aria-sort=descending] [data-sort=recibido]') && table.tBodies[0].rows[0].cells.length===6 && document.documentElement.scrollWidth<=innerWidth")
    csv=download
    assert(csv.size==4 && csv[0].fields.include?("Atlas de arena"),"CSV de la selección conserva filtros de libros y orden")
    @web.type("#mo-turnover-product","Cuaderno");@web.until_js("opción de edición","return !!document.querySelector('.mac-product:not([hidden]) [role=option]')")
    @web.press("ArrowDown","ArrowDown",40);@web.press("Enter","Enter",13,"\r")
    rows_match([["Cuaderno de notas","Sin base","2","0","0","1"]])
    @web.click(".mo-turnover tbody a")
    @web.until_js("ficha completa del producto","return location.pathname==='/app/producto' && document.querySelector('.mp-head h1')?.textContent==='Cuaderno de notas'")
    @web.js("history.back()")
    rows_match([["Cuaderno de notas","Sin base","2","0","0","1"]])
    assert(@web.js("const q=new URL(location.href).searchParams;return q.get('area')==='libreria' && q.get('articulo')==='c' && q.get('ordenar')==='recibido' && q.get('desde')==='2026-01-07'"),"volver restaura el período y la edición")
    @web.click("[data-report=valoracion]");sees("Valoración del inventario",".mo-board")
    assert(@web.js("return document.querySelector('.mo-turnover-filters').hidden && !new URL(location.href).searchParams.has('articulo')"),"filtros aislados del resto de informes")
    puts "Rotación comprobada con 54 artículos, porcentajes negativos y sin base, paginación, edición, filtros, CSV completo y móvil."
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-rotacion-"){|tmp|RotationBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
