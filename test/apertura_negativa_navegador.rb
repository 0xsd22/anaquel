require "csv"
require_relative "mesa_operaciones_navegador"

class NegativeOpeningReportBrowser < MesaOperationCheck
  def seed(db)
    # Each recovered balance has a different change from its opening quantity.
    db.transaction do
      53.times do |i|
        id=format("neg-%02d",i)
        opening=i<51 ? -1-i : i==51 ? -5 : nil
        current=i<51 ? 0 : i==51 ? -2 : -8
        db.rows("INSERT INTO books(id,code,title,author,price) VALUES(?,?,?,'Autora',1000)",id,"C-"+id,"Título "+id)
        db.rows("INSERT INTO stock VALUES(?,'Sala de ensayo',?)",id,current)
        moves=[["apertura",opening],["ajuste",current-opening.to_i]]
        moves.each do |kind,delta|
          next unless delta
          db.rows("INSERT INTO movements VALUES(?,?,'Sala de ensayo',?,?,'ensayo','Ensayo',?)",SecureRandom.uuid,id,delta,kind,Time.now.utc.iso8601)
        end
      end
    end
  end

  def select_moment(moment)
    @web.js("const s=document.querySelector('[data-balance-moment]');s.focus();s.value=arguments[0];s.dispatchEvent(new Event('change'));",moment)
  end

  def table_page(moment,first,count)
    @web.until_js("página de "+moment,<<~'JS',moment,first,count)
      const board=document.querySelector('.mo-board'),rows=board?.querySelectorAll('tbody tr');
      return board && !board.closest('[aria-busy=true]') && board.querySelector('[data-balance-moment]').value===arguments[0] &&
        new URL(location.href).searchParams.get('momento')===arguments[0] && rows.length===arguments[2] &&
        rows[0].cells[1].textContent==='C-'+arguments[1];
    JS
  end

  def export_rows
    @web.js(<<~'JS')
      const create=URL.createObjectURL,click=HTMLAnchorElement.prototype.click;let blob;
      URL.createObjectURL=function(file){blob=file;return create.call(URL,file)};
      HTMLAnchorElement.prototype.click=function(){if(!this.download)return click.call(this);
        const name=this.download;blob.text().then(text=>{window.balanceCsv=[name,text]});
        HTMLAnchorElement.prototype.click=click;URL.createObjectURL=create;};
    JS
    click_text(".mo-board","Descargar CSV de la selección")
    name,raw=@web.until_js("archivo CSV de los saldos seleccionados","return window.balanceCsv")
    assert(name.include?("regularizados"),"archivo identificado por el filtro")
    CSV.parse(raw.sub(/\A\uFEFF/,""),headers:true)
  end

  def exercise
    db=Database.new(@dbfile)
    @web.viewport(1280,850)
    @web.go(@origin+"/app/informes?tipo=saldos_negativos")
    @web.type("#key",@manager+ENTER)
    sees("No hay artículos con saldo negativo hoy.",".mo-empty")
    select_moment("regularizados")
    sees("No hay artículos con apertura negativa y saldo actual en cero o positivo.",".mo-empty")
    seed(db)
    select_moment("actual")
    table_page("actual","neg-52",2)
    assert(@web.js("return [...document.querySelector('.mo-board tbody tr').cells].slice(2,5).map(c=>c.textContent).join(',')==='Sin registrar,-8,Sin registrar'"),"saldo negativo sin apertura documentada")
    select_moment("apertura")
    table_page("apertura","neg-51",50)
    select_moment("regularizados")
    @web.click("[data-sort=variacion_desde_apertura]")
    @web.until_js("variación ordenada","return new URL(location.href).searchParams.get('direccion')==='asc' && !document.querySelector('.mo-board')?.closest('[aria-busy=true]')")
    table_page("regularizados","neg-00",50)
    @web.click("[data-sort=variacion_desde_apertura]")
    table_page("regularizados","neg-50",50)
    click_text(".mo-pages","Siguiente")
    table_page("regularizados","neg-00",1)
    @web.viewport(390,844)
    @web.emulate("Page.reload",{})
    table_page("regularizados","neg-00",1)
    rows=export_rows
    assert(rows.map{|r|r["articulo"]}==(0..50).to_a.reverse.map{|i|format("neg-%02d",i)},"CSV completo en el orden de la selección")
    @web.click(".mo-board tbody a")
    sees("Título neg-00",".mp-head")
    @web.js("history.back()")
    table_page("regularizados","neg-00",1)
    assert(@web.js("return document.documentElement.scrollWidth<=innerWidth+1"),"informe legible en móvil")
    click_text(".mo-board","Ver detalle")
    sees("apertura",".mo-detail")
    @web.click("[data-report=valoracion]")
    sees("Cobertura de costo de las existencias")
    assert(@web.js("const q=new URL(location.href).searchParams;return !q.has('momento') && !q.has('offset') && !q.has('ordenar')"),"filtros limitados al informe de saldos")
    puts "Se comprobaron las tres vistas de saldos negativos, la apertura ausente, el detalle de movimientos, la ficha del producto y el CSV completo de 51 artículos desde la segunda página en Chromium a 1280 y 390 px."
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-apertura-negativa-"){|tmp|NegativeOpeningReportBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
