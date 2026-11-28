require_relative "../bin/ensayo_navegador"
require_relative "../store"
class MesaOperationCheck < BrowserRehearsal
  def visit(section)
    @web.go(@origin+"/app/"+section)
    @web.until_js("mesa operativa","return !!document.querySelector('.mesa-operaciones,.sp-workspace')")
  end
  def click_text(container,label)
    @web.until_js(label,"const b=[...document.querySelectorAll(arguments[0])].flatMap(c=>[...c.querySelectorAll('button,a')]).find(b=>b.textContent===arguments[1] && b.getClientRects().length);if(!b)return false;b.click();return true",container,label)
  end
  def sees(text,selector=".mesa-operaciones,.sp-workspace")
    @web.until_js(text,"return document.querySelector(arguments[1])?.innerText.includes(arguments[0])",text,selector)
  end
  def run_ui
    db=Database.new(@dbfile)
    svc=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    write=->(p,h){svc.write(p,SecureRandom.uuid,h)}
    book=write.call("catalogo/alta",{"code"=>"MO-01","title"=>"Libro de prueba","author"=>"Autora","price"=>12000})["id"]
    draft=write.call("compras/borradores",{"lines"=>[{"book"=>book,"quantity"=>2}]})["id"]
    write.call("inventario/documentos",{"kind"=>"recepcion","reason"=>"Evidencia de prueba","reference"=>"Entrada simulada","lines"=>[{"book"=>book,"quantity"=>4}]})
    write.call("apartados",{"customer_ref"=>"Referencia de ensayo","expires_at"=>(Time.now+3600).iso8601,"lines"=>[{"book"=>book,"quantity"=>1}]})
    shift=write.call("turnos/abrir",{"opening"=>2500})["turno"]["id"]
    write.call("ventas",{"shift"=>shift,"items"=>[{"book"=>book,"quantity"=>1,"price"=>12000}],"payments"=>{"tarjeta"=>12000},"tarjeta_tipo"=>"debito"})
    write.call("turnos/cerrar",{"shift"=>shift,"counted"=>2500,"terminal_total"=>12125,"terminal_referencia"=>"MESA-1"})
    @web.go(@origin+"/app/pedidos-proveedor?vista=borradores")
    @web.until_js("entrada a la mesa","return !document.querySelector('#signin').hidden")
    @web.type("#key",@manager+ENTER)
    sees("Revisar borrador");assert(@web.js("return new URL(location.href).searchParams.get('vista')==='borradores'"),"filtro inicial de compras")
    click_text(".mo-gridtable","Revisar borrador");sees(draft,".mo-dialog")
    assert(@web.js("return location.pathname==='/app/pedidos-proveedor'"),"revisión del borrador en Pedidos y entregas")
    visit("documentos?q="+draft);sees(draft);assert(@web.js("return document.querySelector('.mo-find input').value===arguments[0]",draft),"búsqueda global precargada")
    visit("apartados?estado=vence_pronto");sees("Referencia de ensayo");click_text(".mo-gridtable","Gestionar entrega");sees("Referencia de ensayo",".mo-dialog")
    click_text(".mo-dialog","Cerrar")
    click_text(".mo-head","Crear apartado")
    @web.type("#mo-hold-search","MO-01"+ENTER);click_text(".mo-matches","Agregar")
    @web.type("#mo-hold-ref","Mesa local")
    @web.js("const d=new Date(Date.now()+3600000);d.setMinutes(d.getMinutes()-d.getTimezoneOffset());document.querySelector('#mo-hold-expiry').value=d.toISOString().slice(0,16)")
    click_text(".mo-hold-form","Reservar ejemplares");sees("Mesa local",".mo-dialog dl")
    click_text(".mo-dialog","Cerrar");sees("Mesa local",".mo-gridtable");assert(@web.js("return location.pathname==='/app/apartados'"),"reserva íntegramente en Mesa")
    @web.type(".mo-filter input[type=search]","Mesa local"+ENTER)
    click_text(".mo-gridtable","Gestionar entrega");sees("Mesa local",".mo-dialog dl")
    @web.click(".mo-release summary");click_text(".mo-release","Confirmar liberación");sees("Liberado",".mo-dialog")
    assert(db.one("SELECT state FROM customer_holds WHERE customer_ref=?", "Mesa local").fetch("state")=="liberado","reserva liberada una sola vez")
    click_text(".mo-dialog","Cerrar")
    visit("catalogo");sees("Libro de prueba");click_text(".mo-head","Nuevo artículo");@web.until_js("alta directa","return !!document.querySelector('.mo-dialog input[name=code]') && document.activeElement.name==='code'")
    visit("precios");sees("Libro de prueba");click_text(".mo-gridtable","Revisar precio");sees("Guardar precio",".mo-dialog")
    visit("informes?tipo=valoracion");sees("Cobertura de costo de las existencias")
    @web.click("[data-series=sin_costo]");sees("Libro de prueba",".mo-gridtable")
    @web.until_js("unidades sin costo seleccionadas","return document.querySelector('[data-series=sin_costo]').getAttribute('aria-pressed')==='true' && document.querySelector('.mo-board select').value==='sin_costo'")
    @web.go(@web.js("return location.href"))
    @web.until_js("enlace de valoración conservado","return document.querySelector('.mo-board select')?.value==='sin_costo' && document.querySelector('.mo-gridtable')?.textContent.includes('Libro de prueba')")
    visit("informes?tipo=caja");sees("Gerencia ficticia");click_text(".mo-gridtable","Ver detalle");sees("MESA-1",".mo-detail");sees("+$1.25",".mo-detail")
    @web.viewport(390,844)
    @web.until_js("consulta móvil sin desbordamiento horizontal","return document.documentElement.scrollWidth<=innerWidth")
    click_text(".mo-head","Abrir informe completo");@web.until_js("informe específico","return document.querySelector('#reportName')?.value==='caja' && !!document.querySelector('#result [data-source=turno]')")
    puts "Mesas conectadas a datos nativos, búsqueda por folio, fecha de vencimiento, enlace a tareas y reporte de arqueo comprobados en Chromium."
  ensure
    db&.close
  end
end
if $PROGRAM_NAME==__FILE__
  File.umask(0077);Dir.mktmpdir("anaquel-mesa-operaciones-"){|d|MesaOperationCheck.new(d,d).run{|suite,_|suite.run_ui}}
end
