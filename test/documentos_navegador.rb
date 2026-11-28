# Uses only an ephemeral native catalog, local server and Chromium profile.
require_relative "../bin/ensayo_navegador"
require_relative "../store"

class DocumentRehearsal < BrowserRehearsal
  def initialize(tmp,output)
    super
    @roles={"gerencia"=>@manager,"caja"=>@cash}
    %w[almacen contabilidad].each do |role|
      key=SecureRandom.hex(24)
      @roles[role]=key
      @actors[Digest::SHA256.hexdigest(key)]={operator:role,role:role,location:"Sala de ensayo"}
    end
  end
  def sign(role)
    @web.go(@origin+"/gestion?tarea=1")
    @web.type("#credential",@roles.fetch(role)+ENTER)
    @web.until_js("sesión "+role,"return !document.querySelector('#desk').hidden")
    @web.js("return Array.from(document.querySelectorAll('#tabs a[data-panel]'),a=>a.dataset.panel)")
  end
  def mark(scope,selector,match,label,exact=true)
    @web.until_js(label,<<~'JS',scope,selector,match,label,exact)
      const [scope,selector,match,label,exact]=arguments;
      const entries=Array.from(document.querySelectorAll(scope+' :is('+selector+')'));
      document.querySelector('[data-verify]')?.removeAttribute('data-verify');
      const e=entries.find(e=>e.getClientRects().length && (exact?e.textContent.trim()===label:e.textContent.includes(label)));
      const target=e && (match?e.querySelector(match):e);
      if(!target) return false;
      target.dataset.verify='true';
      return true;
    JS
    "[data-verify]"
  rescue RuntimeError => err
    raise err.message+" · Vista "+@web.js("return document.querySelector('#documentView').innerText.slice(-600)+' · '+Array.from(document.querySelectorAll('#documentView input'),e=>e.value).join(' / ')+' · '+performance.getEntriesByType('resource').slice(-3).map(e=>new URL(e.name).pathname).join(' / ')")
  end
  def press(label,scope="#documents",exact=true)
    @web.click(mark(scope,"button,summary",nil,label,exact))
  end
  def fill(label,value,enter=false)
    field=mark("#documentView","label","input,select",label)
    @web.type(field,value+(enter ? ENTER : ""))
  end
  def date(label,seconds)
    field=mark("#documentView","label","input",label)
    @web.js("const d=new Date(Date.now()+arguments[1]*1000);d.setMinutes(d.getMinutes()-d.getTimezoneOffset());document.querySelector(arguments[0]).value=d.toISOString().slice(0,16)",field,seconds)
  end
  def visible(label)
    @web.until_js(label,"return document.querySelector('#documentView').innerText.includes(arguments[0])",label)
  end
  def confirmed(label)
    @web.until_js(label,"return document.querySelector('#message').textContent.includes(arguments[0]) && document.querySelector('#pending').hidden",label)
  end
  def tab(name)
    @web.click("#tabs a[data-panel='"+name+"']")
  end
  def search
    fill("ISBN, código, título o autor","DOC-01",true)
  end
  def fixture_flow
    db=Database.new(@dbfile)
    begin
      manager=Store.new(db,{"operator"=>"Preparación ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
      item=manager.write("catalogo/alta",SecureRandom.uuid,{"code"=>"DOC-01","title"=>"Novela de muestra","author"=>"Autora ficticia","price"=>1200})
      cashier=Store.new(db,{"operator"=>"Caja ficticia","role"=>"caja","location"=>"Sala de ensayo"})
      cashier.write("turnos/abrir",SecureRandom.uuid,{"opening"=>0})
      sign("gerencia")
      tab("catalog")
      @web.until_js("catálogo inicial","return document.querySelector('#catalogBoard .erp-results')?.innerText.includes('Novela de muestra')")
      @web.click("#catalogCreate")
      @web.until_js("alta de catálogo","return document.activeElement.id==='bookCode'")
      @web.click("#catalogBack")
      tab("precios")
      press("Revisar precio","#documentView")
      @web.until_js("enlace de precio","return location.hash.includes('?articulo=')")
      fill("Nuevo precio de lista (MXN)","13.00")
      fill("Motivo","Revisión de ensayo")
      press("Guardar precio")
      confirmed("Precio actualizado")
      press("Descuento por período")
      search
      fill("Precio promocional (MXN)","10")
      date("Desde (hora local)",-3600)
      date("Hasta (hora local)",3600)
      fill("Motivo","Promoción de ensayo")
      press("Programar descuento")
      confirmed("Descuento programado")

      manager.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reason"=>"Ensayo",
        "reference"=>"Entrada de ensayo","lines"=>[{"book"=>item.fetch("id"),"quantity"=>4}]})

      tabs=sign("caja")
      assert(tabs.include?("apartados") && !tabs.include?("compras") && !tabs.include?("precios"),"caja puede operar apartados")
      tab("apartados")
      ["Liberar","Cobrar"].each do |label|
        press("Nuevo apartado")
        search
        fill("Novela de muestra · DOC-01",label=="Cobrar" ? "2" : "1")
        fill("Referencia de cliente",label+" ficticio")
        date("Vence el (hora local)",7200)
        press("Reservar ejemplares")
        confirmed("Apartado registrado")
        press("Abrir apartado")
        visible("Cobrar y entregar")
        if label=="Liberar"
          press("Liberar ejemplares")
          press("Confirmar liberación")
          confirmed("Apartado liberado")
          next
        end
        visible("Total por cobrar $20.00")
        select=mark("#documentView","label","select","Medio de pago",false)
        @web.js("const s=document.querySelector(arguments[0]);s.value='mixto';s.dispatchEvent(new Event('change'))",select)
        fill("Importe en tarjeta (MXN)","7.50")
        fill("Efectivo recibido (opcional, MXN)","20.00")
        visible("Cambio $7.50")
        @web.js(<<~'JS')
          const real=window.fetch.bind(window);
          window.fetch=async function(path,opts){
            const r=await real(path,opts);
            if(path.endsWith('/apartados/entregar') && r.ok){
              window.entregaEfectivo=JSON.parse(opts.body).efectivo_recibido;
              window.fetch=real;
              throw new TypeError('Respuesta de ensayo interrumpida');
            }
            return r;
          }
        JS
        press("Cobrar y entregar")
        @web.until_js("resultado pendiente","return !document.querySelector('#pending').hidden && !document.querySelector('#gestionRetry').disabled")
        @web.click("#gestionRetry")
        visible("Anaquel · Ticket de venta")
        visible("Total $20.00")
        assert(@web.js("const t=document.getElementById('documentTicket').innerText;return window.entregaEfectivo===2000 && ['Efectivo $12.50','Efectivo recibido $20.00','Cambio $7.50'].every(v=>t.includes(v))"),"el ticket recuperado del apartado identifica entrega, cobro neto y cambio")
        @web.js("window.print=()=>{window.__printed=true}")
        press("Imprimir copia")
        assert(@web.js("return window.__printed===true"),"se invocó impresión")
      end
      assert(!sign("contabilidad").include?("apartados"),"contabilidad no ve apartados")
      assert(!sign("almacen").include?("precios"),"almacén no administra precios")
      @web.click('#tabs a[href="/app/pedidos-proveedor"]')
      @web.until_js("gestión abre pedidos y entregas con la cuenta de almacén","return location.pathname==='/app/pedidos-proveedor' && !!document.querySelector('.sp-links')")
      press("Nuevo borrador",".sp-links")
      @web.type("#mo-draft-search","DOC-01"+ENTER)
      press("Agregar",".mo-matches");@web.type(".mo-lines input","3")
      press("Guardar borrador",".mo-dialog")
      @web.until_js("revisión de borrador exacto","return [...document.querySelectorAll('.mo-dialog button')].some(b=>b.textContent==='Aprobar y emitir pedido')")
      @web.type(".mo-dialog [name=supplier]","Proveedor de compra")
      press("Aprobar y emitir pedido",".mo-dialog")
      press("Recibir manualmente",".sp-stage")
      @web.until_js("formulario de recepción cargado","return !!document.querySelector('#mo-receipt-reference')?.getClientRects().length")
      @web.type("#mo-receipt-reference","Entrega parcial")
      @web.type(".mo-order-form input[aria-label$='DOC-01']","2")
      press("Registrar recepción",".mo-order-form")
      @web.until_js("recepción registrada con su referencia","return document.querySelector('.mo-dialog')?.innerText.includes('Entrega parcial')")
      press("Cerrar",".mo-dialog")
      @web.viewport(390,844)
      @web.go(@origin+"/app/pedidos-proveedor?estado=parcial")
      @web.until_js("pedido parcial visible en móvil","const a=document.querySelector('.sp-table tbody a');return a && a.getBoundingClientRect().right<=innerWidth && document.documentElement.scrollWidth<=innerWidth && document.querySelector('.sp-table tbody').innerText.includes('Proveedor de compra')")
      @web.click(".sp-table tbody a")
      press("Recibir manualmente",".sp-stage")
      @web.until_js("queda un ejemplar por recibir","return document.querySelector('.mo-order-form input[aria-label$=\"DOC-01\"]')?.max==='1'")
      assert(db.one("SELECT quantity FROM stock")["quantity"]==4,"existencia final")
      assert(db.one("SELECT COUNT(*) AS n FROM sales")["n"]==1,"una sola venta al recuperar")
      assert(db.one("SELECT SUM(amount) AS n FROM payments")["n"]==2000,"importe de la venta")
      assert(db.one("SELECT COUNT(*) AS n FROM receipts")["n"]==1,"una recepción parcial")
    ensure
      db.close
    end
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-documentos-") do |tmp|
    DocumentRehearsal.new(tmp,tmp).run do |suite,version|
      suite.fixture_flow
      puts "Documentos verificados en #{version} con catálogo y caja ficticios."
    end
  end
end
