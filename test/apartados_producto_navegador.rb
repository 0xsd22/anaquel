require_relative "mesa_operaciones_navegador"

class HoldProductBrowser < MesaOperationCheck
  PICKER=".mo-hold-product input"
  CLEAR="[data-clear-hold-product]"

  def initialize(*args)
    super
    @warehouse=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@warehouse)]={role:"almacen",operator:"Almacén de ensayo",location:"Sala de ensayo"}
  end

  def seed(db)
    store=Store.new(db,{"operator"=>"Gerencia de ensayo","role"=>"gerencia","location"=>"Sala de ensayo"})
    write=->(path,params){store.write(path,SecureRandom.uuid,params)}
    books=%w[Rústica Bolsillo].map.with_index do |edition,i|
      b=write.call("catalogo/alta",{"code"=>"ANA-#{i}","title"=>"Ana Karenina · "+edition,"author"=>"Tolstói","price"=>23000}).fetch("id")
      write.call("inventario/documentos",{"kind"=>"recepcion","reference"=>edition,"reason"=>"Ensayo","lines"=>[{"book"=>b,"quantity"=>24}]})
      db.rows("INSERT INTO book_aliases(book,kind,value) VALUES(?,'codigo',?)",b,"ANA")
      b
    end
    18.times do |i|
      days=i.even? ? 1 : 7
      lines=[{"book"=>i==17 ? books.last : books.first,"quantity"=>1}]
      lines<<{"book"=>books.last,"quantity"=>2} if i.zero?
      hold=write.call("apartados",{"customer_ref"=>format("Prueba %02d",i),"expires_at"=>(Time.now+days*86400).iso8601,"lines"=>lines})
      write.call("apartados/liberar",{"hold"=>hold.fetch("id")}) if i==16
    end
    books
  end

  def page_count(label)
    sees(label,".mo-pages")
  end

  def exercise
    db=Database.new(@dbfile)
    first,second=seed(db)
    @web.viewport(1280,900)
    @web.go(@origin+"/app/apartados?estado=vigentes&dias=7")
    @web.type("#key",@cash+ENTER)
    page_count("1–15 de 17")
    @web.type(PICKER,"]C0ANA"+ENTER)
    @web.until_js("dos ediciones del alias del lector",<<~'JS')
      const choices=[...document.querySelectorAll('.mac-product:not([hidden]) [role=option]')];
      return choices.length===2 && choices.some(x=>x.textContent.includes('ANA-0')) && choices.some(x=>x.textContent.includes('ANA-1')) &&
        !new URL(location).searchParams.has('articulo');
    JS
    @web.type(PICKER,"rustica")
    @web.until_js("sugerencia sin acento","return document.querySelector('.mac-product:not([hidden]) [role=option]')?.textContent.includes('ANA-0')")
    @web.press("ArrowDown","ArrowDown",40);@web.press("Enter","Enter",13,"\r")
    page_count("1–15 de 16")
    @web.until_js("selección por teclado y foco en el filtro","return new URL(location).searchParams.get('articulo')===arguments[0] && document.activeElement.matches('[data-clear-hold-product]')",first)
    click_text(".mo-pages","Siguiente");page_count("16–16 de 16")
    @web.click("[data-sort=titulo]");page_count("1–15 de 16")
    @web.emulate("Page.reload",{ignoreCache:true})
    @web.until_js("nombre de edición, orden, fecha y estado recuperados",<<~'JS',first)
      const u=new URL(location),p=u.searchParams,s=document.querySelectorAll('.mo-hold-filters select');
      return p.get('articulo')===arguments[0] && p.get('ordenar')==='titulo' && s[0]?.value==='vigentes' && s[1]?.value==='7' &&
        document.querySelector('[data-clear-hold-product]')?.textContent.includes('Rústica') && document.querySelector('.mo-pages')?.textContent.includes('de 16');
    JS
    @web.type(".mo-hold-filters .mo-find input","Prueba 00"+ENTER);page_count("1–1 de 1")
    click_text(".mo-gridtable","Gestionar entrega");sees("ANA-1",".mo-dialog")
    click_text(".mo-dialog","Cerrar")
    @web.click(CLEAR);page_count("1–1 de 1")
    @web.until_js("quitar sólo la edición conserva la búsqueda y los demás filtros","return document.querySelector('.mo-hold-filters .mo-find input').value==='Prueba 00' && !new URL(location).searchParams.has('articulo') && new URL(location).searchParams.get('estado')==='vigentes'")
    @web.type(PICKER,"ANA-1"+ENTER)
    @web.until_js("escaneo directo de la segunda edición","return new URL(location).searchParams.get('articulo')===arguments[0]",second)
    @web.type(".mo-hold-filters .mo-find input","Inexistente"+ENTER);sees("Sin coincidencias",".mo-empty")
    click_text(".mo-hold-filters","Limpiar filtros");page_count("1–15 de 18")
    @web.until_js("se limpian edición, estado y fecha","return ['articulo','estado','dias'].every(k=>!new URL(location).searchParams.has(k)) && !document.querySelector('.mo-hold-filters .mo-find input').value")
    @web.viewport(390,844)
    @web.js("sessionStorage.clear()")
    @web.go(@origin+"/app/apartados?articulo="+second+"&estado=vigentes")
    @web.type("#key",@warehouse+ENTER);page_count("1–2 de 2")
    @web.until_js("edición y permisos de almacén en móvil",<<~'JS')
      return document.querySelector('[data-clear-hold-product]')?.textContent.includes('Bolsillo') &&
        ![...document.querySelectorAll('.mo-head button')].some(b=>b.textContent==='Crear apartado') && document.documentElement.scrollWidth<=innerWidth;
    JS
    click_text(".mo-gridtable","Ver apartado");sees("ANA-1",".mo-dialog")
    puts "Apartados verificados en caja y almacén a 1280 y 390 px con edición exacta, escaneo compartido, selección por teclado, 16 reservas vigentes en dos páginas y recuperación de filtros."
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-apartados-producto-"){|tmp|HoldProductBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
