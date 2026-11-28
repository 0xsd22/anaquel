require_relative "mesa_operaciones_navegador"
class OpenPriceBrowser < MesaOperationCheck
  def exercise
    db=Database.new(@dbfile)
    service=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    write=->(path,body){service.write(path,SecureRandom.uuid,body)}
    product=write.call("catalogo/alta",{"title"=>"Impresión de ensayo","author"=>"","code"=>"PRECIO-01","price"=>900}).fetch("id")
    fixed=write.call("catalogo/alta",{"title"=>"Fijo de ensayo","author"=>"","code"=>"FIJO-02","price"=>100}).fetch("id")
    write.call("inventario/documentos",{"kind"=>"recepcion","reference"=>"PRECIOS-ENSAYO","reason"=>"Prueba aislada","lines"=>[product,fixed].map{|b|{"book"=>b,"quantity"=>8}}})
    hold=write.call("apartados",{"customer_ref"=>"Pedido de ensayo","expires_at"=>(Time.now+3600).iso8601,"lines"=>[{"book"=>product,"quantity"=>1}]}).fetch("id")
    @web.viewport(1280,800)
    @web.emulate("Page.navigate",{url:@origin+"/app/producto?id="+product})
    @web.until_js("acceso","return document.querySelector('#signin') && !document.querySelector('#signin').hidden")
    @web.type("#key",@manager+ENTER)
    @web.until_js("ficha de gerencia","return !!document.querySelector('.mp-open-price summary')")
    @web.click(".mp-open-price summary")
    @web.until_js("configuración vigente","return document.querySelector('.mp-open-price [name=activo]')?.value==='0'")
    @web.js("const s=document.querySelector('.mp-open-price select');s.value='1';s.dispatchEvent(new Event('change'))")
    @web.type(".mp-open-price [name=motivo]","Precio según el trabajo solicitado")
    @web.click(".mp-open-price form button")
    sees("Modalidad guardada.",".mp-open-price")
    assert(@web.js("return document.querySelector('.mp-price strong').textContent==='Precio abierto'"),"modalidad visible")
    @web.click("#account");@web.click("#signout")
    @web.until_js("salida de gerencia","return document.querySelector('#signin') && !document.querySelector('#signin').hidden")
    @web.viewport(390,844);@web.go(@origin+"/app/caja");@web.type("#token",@cash+ENTER)
    @web.until_js("sesión de caja","return !document.querySelector('#workspace').hidden")
    @web.type("#cash","0"+ENTER)
    @web.until_js("turno abierto","return document.activeElement.id==='q'")
    scan=->(code){@web.type("#q",code+ENTER)}
    prompt=->(){@web.until_js("precio explícito con teclado","return document.querySelector('#openPriceDialog').open && document.activeElement.id==='openPriceAmount' && document.activeElement.value===''")}
    scan.call("PRECIO-01");prompt.call
    assert(@web.js("return document.documentElement.scrollWidth<=innerWidth && document.querySelector('#charge').disabled"),"precio abierto en móvil")
    @web.type("#openPriceAmount","0"+ENTER);sees("mayor a cero","#openPriceError")
    @web.press("Escape","Escape",27)
    @web.until_js("cancelado sin añadir","return !document.querySelector('#openPriceDialog').open && document.querySelector('#cart').children.length===0")
    scan.call("PRECIO-01");prompt.call;@web.type("#openPriceAmount","12.34"+ENTER)
    @web.until_js("precio capturado","return document.querySelector('#total').textContent==='$12.34'")
    scan.call("PRECIO-01");prompt.call;@web.type("#openPriceAmount","15"+ENTER);sees("otra venta","#openPriceError")
    @web.type("#openPriceAmount","12.34"+ENTER)
    @web.until_js("dos unidades al precio ingresado","return document.querySelector('#total').textContent==='$24.68' && document.querySelector('#cart').children.length===1")
    @web.command("Page.reload",{ignoreCache:true})
    @web.until_js("carrito después de recarga","return document.querySelector('#total')?.textContent==='$24.68' && !document.querySelector('#checkout').hidden")
    scan.call("FIJO-02")
    @web.until_js("escaneo fijo inmediato","return !document.querySelector('#openPriceDialog').open && document.querySelector('#total').textContent==='$25.68'")
    @web.type("#tendered","25.68");@web.js(<<~'JS')
      const real=window.fetch;window.fetch=async function(url,opts){const result=await real.apply(this,arguments);
        if(new URL(url,location.href).pathname.endsWith('/ventas') && opts?.method==='POST' && result.ok){
          window.fetch=real;throw new TypeError('Respuesta interrumpida de ensayo');
        }return result;};
    JS
    @web.click("#charge");@web.until_js("cobro recuperable","return !document.querySelector('#retry').hidden")
    @web.command("Page.reload",{ignoreCache:true})
    @web.until_js("reintento conservado","return document.querySelector('#retry') && !document.querySelector('#recovery').hidden && !document.querySelector('#retry').hidden")
    @web.click("#retry")
    @web.until_js("ticket exacto","return !document.querySelector('#ticket').hidden && document.querySelector('#paper').textContent.includes('$12.34 por unidad') && document.querySelector('#paper').textContent.includes('Total $25.68')")
    assert(db.one("SELECT COUNT(*) AS n FROM sales")["n"]==1 && db.one("SELECT price,quantity FROM sale_lines WHERE book=?",product)=={"price"=>1234,"quantity"=>2},"un cobro con precio elegido")
    @web.go(@origin+"/app/apartados?apartado="+hold)
    click_text(".mo-dialog","Cobrar y entregar")
    @web.until_js("apartado con importe por ingresar","return !!document.querySelector('.mo-dialog input[name^=precio-]') && document.querySelector('.mo-dialog input[name^=precio-]').value===''")
    @web.type(".mo-dialog input[name^=precio-]","18.75");sees("Total por cobrar $18.75",".mo-dialog")
    click_text(".mo-checkout","Confirmar cobro y entrega");sees("Total $18.75",".mo-hold-ticket")
    assert(db.one("SELECT price FROM books WHERE id=?",product)["price"]==900,"precio de catálogo conservado")
    puts "Precio abierto verificado en ficha, caja móvil y apartado con captura explícita, cancelación, repetición, importe conflictivo, precio fijo, recarga y reintento de cobro."
  ensure
    db&.close
  end
end
if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-precio-abierto-"){|tmp| OpenPriceBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
