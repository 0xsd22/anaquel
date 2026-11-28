# Store and Chromium are disposable. The other staff action reserves stock after scanning.
require_relative "mesa_operaciones_navegador"

class CheckoutStockConflictBrowser < MesaOperationCheck
  def exercise
    db=Database.new(@dbfile)
    store=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    write=->(path,body){store.write(path,SecureRandom.uuid,body)}
    open_item=write.call("catalogo/alta",{"title"=>"Impresión de ensayo","author"=>"","code"=>"CON-AB","price"=>900}).fetch("id")
    fixed=write.call("catalogo/alta",{"title"=>"Carpeta azul","author"=>"","code"=>"CON-FI","price"=>900}).fetch("id")
    write.call("inventario/documentos",{"kind"=>"recepcion","reference"=>"ENSAYO-CON","reason"=>"Ensayo",
      "lines"=>[{"book"=>open_item,"quantity"=>3},{"book"=>fixed,"quantity"=>2}]})
    write.call("catalogo/precio-abierto",{"articulo"=>open_item,"revision"=>0,"activo"=>true,"motivo"=>"Impresión por unidad"})
    reserve=->(book,n){write.call("apartados",{"customer_ref"=>"Reserva de ensayo","expires_at"=>(Time.now+3600).iso8601,"lines"=>[{"book"=>book,"quantity"=>n}]})}
    @web.viewport(390,844)
    @web.go(@origin+"/app/caja")
    @web.type("#token",@cash+ENTER)
    @web.until_js("sesión de caja","return !document.querySelector('#workspace').hidden")
    @web.type("#cash","0"+ENTER)
    @web.until_js("turno abierto","return document.activeElement.id==='q'")
    3.times do |i|
      @web.type("#q","CON-AB"+ENTER)
      @web.until_js("precio abierto","return document.querySelector('#openPriceDialog').open")
      @web.type("#openPriceAmount","12.34"+ENTER)
      @web.until_js("unidad capturada","return document.querySelector('#itemCount').textContent.startsWith('#{i+1} ')")
    end
    @web.type("#q","CON-FI"+ENTER)
    @web.until_js("ambos productos","return document.querySelector('#total').textContent==='$46.02'")
    @web.click("#modeSplit");@web.type("#card","30");@web.type("#tendered","40")
    @web.js("const s=document.querySelector('#cardType');s.value='debito';s.dispatchEvent(new Event('change'))")
    @web.type("#saleSlipReference","ENS-10")
    reservation=reserve.call(open_item,2).fetch("id")
    @web.js(<<~'JS')
      const real=window.fetch;window.stockTestKeys=[];
      window.fetch=async (...args)=>{
        const [url,o]=args;const sale=new URL(url,location).pathname==='/api/v1/ventas' && o?.method==='POST';
        if(sale)window.stockTestKeys.push(o.headers['Idempotency-Key']);
        const response=await real(...args);
        if(sale && response.status===409 && window.stockTestKeys.length===1)throw new TypeError('Respuesta interrumpida de ensayo');
        return response;
      }
    JS
    @web.click("#charge")
    @web.until_js("respuesta desconocida bloquea cambios","return !document.querySelector('#recovery').hidden && !document.querySelector('#retry').hidden && document.querySelector('#checkout').hidden && !document.querySelector('[data-stock-conflict]')")
    @web.click("#retry")
    @web.until_js("conflicto confirmado señala el producto","return document.activeElement.hasAttribute('data-stock-adjust') && document.querySelector('[data-stock-conflict]')?.textContent.includes('3 en el carrito · 1 disponible') && document.querySelector('#charge').disabled")
    assert(@web.js("return window.stockTestKeys.length===2 && window.stockTestKeys[0]===window.stockTestKeys[1] && document.querySelector('#saleSlipReference').value==='ENS-10'"),"se recupera el mismo intento antes de editar")
    assert(db.one("SELECT COUNT(*) AS n FROM sales")["n"]==0,"ningún cobro en el primer conflicto")
    @web.command("Page.reload",{ignoreCache:true})
    @web.until_js("corrección pendiente recuperada","return document.activeElement.hasAttribute('data-stock-adjust') && document.querySelector('#total').textContent==='$46.02'")
    [390,1280].each do |width|
      @web.viewport(width,844)
      assert(@web.js("const r=document.querySelector('[data-stock-adjust]').getBoundingClientRect();return r.height>=44 && r.right<=innerWidth && document.documentElement.scrollWidth<=innerWidth"),"acción legible a #{width}px")
    end
    write.call("apartados/liberar",{"hold"=>reservation})
    @web.type("[data-stock-refresh]",ENTER,clear:false)
    @web.until_js("existencias recuperadas con el mismo carrito","return document.querySelector('#cart').children.length===2 && !document.querySelector('[data-stock-conflict]') && !document.querySelector('#charge').disabled && document.querySelector('#total').textContent==='$46.02'")
    assert(@web.js("return document.querySelector('#cart').textContent.includes('$12.34') && document.querySelector('#saleSlipReference').value==='ENS-10' && document.querySelector('#cardType').value==='debito' && document.querySelector('#card').value==='30' && document.querySelector('#tendered').value==='40'"),"recomprobar conserva el precio capturado, el pago mixto y su voucher")
    assert(db.one("SELECT COUNT(*) AS n FROM sales")["n"]==0,"actualizar existencias nunca cobra")
    reserve.call(open_item,2);@web.click("#charge")
    @web.until_js("la nueva reserva requiere una decisión","return document.activeElement.hasAttribute('data-stock-adjust') && document.querySelector('#charge').disabled")
    @web.type("[data-stock-refresh]",ENTER,clear:false)
    @web.until_js("recomprobación aún insuficiente","return document.querySelector('#status').textContent.includes('aún es menor') && document.activeElement.hasAttribute('data-stock-adjust') && document.querySelector('#charge').disabled")
    @web.press("Enter","Enter",13,"\r")
    @web.until_js("importe mixto necesita corrección","return document.querySelector('#total').textContent==='$21.34' && document.querySelector('#charge').disabled && document.activeElement.id==='card'")
    assert(@web.js("return document.querySelector('#cart').children.length===2 && document.querySelector('#cart').textContent.includes('$12.34') && document.querySelector('#card').value==='30' && document.querySelector('#cardType').value==='debito' && document.querySelector('#tendered').value==='40' && document.querySelector('#saleSlipReference').value===''"),"precios y forma de pago conservados, voucher anterior retirado")
    @web.type("#card","10");reserve.call(fixed,2)
    @web.click("#charge")
    @web.until_js("artículo agotado requiere quitarlo","return document.activeElement.hasAttribute('data-stock-remove') && document.querySelector('[data-stock-conflict]').textContent.includes('Carpeta azul') && !document.querySelector('[data-stock-adjust]')")
    @web.press("Enter","Enter",13,"\r")
    @web.until_js("carrito corregido espera confirmación","return document.querySelector('#total').textContent==='$12.34' && !document.querySelector('#charge').disabled && document.activeElement.id==='q'")
    assert(db.one("SELECT COUNT(*) AS n FROM sales")["n"]==0,"ajustar no confirma un cobro")
    @web.press("F4","F4",115);@web.type("#charge",ENTER,clear:false)
    @web.until_js("cobro explícito confirmado","return !document.querySelector('#ticket').hidden && document.querySelector('#paper').textContent.includes('Total $12.34')")
    assert(db.rows("SELECT book,quantity,price FROM sale_lines")==[{"book"=>open_item,"quantity"=>1,"price"=>1234}],"sólo se cobra la unidad confirmada al precio capturado")
    assert(db.rows("SELECT method,amount FROM payments ORDER BY method").map{|r|r.values_at("method","amount")}==[["efectivo",234],["tarjeta",1000]],"pago mixto final exacto")
    puts "Caja: respuesta incierta, reintento, corrección de dos artículos, precio abierto y cobro mixto comprobados a 390 y 1280 px."
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-caja-conflicto-"){|tmp| CheckoutStockConflictBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
