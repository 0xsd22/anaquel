require_relative "../bin/ensayo_navegador"
require_relative "../store"

class MyReceiptsBrowser < BrowserRehearsal
  DIALOG="#myReceiptDialog"

  def results(count)
    @web.until_js("comprobantes confirmados","return document.querySelectorAll('#myReceiptDialog tbody tr').length===arguments[0] && !document.querySelector('#myReceiptDialog [data-status]').textContent.includes('Consultando')",count)
  end

  def search(voucher,amount,field)
    @web.js(<<~'JS',voucher,amount,field)
      const f=document.querySelector('#myReceiptDialog form'),e=f.elements;
      e.voucher.value=arguments[0];e.importe.value=arguments[1];e.campo.value=arguments[2];f.requestSubmit();
    JS
  end

  def test_receipt_scan(selected,other)
    scope=DIALOG+" [data-receipt-scan]"
    assert(@web.js("const d=document.querySelector(arguments[0]);return !d.open && !d.querySelector('input').value",scope),"prueba plegada y lectura vacía")
    @web.click(scope+" summary")
    @web.until_js("lector listo","return document.activeElement===document.querySelector(arguments[0]+' input')",scope)
    encode=->(id){id.delete("-").to_i(16).to_s.rjust(40,"0")}
    @web.js(<<~'JS')
      window.scanFetchCount=0;
      window.scanOriginalFetch=window.fetch;
      window.fetch=function(...args){window.scanFetchCount++;return window.scanOriginalFetch.apply(this,args)};
    JS
    begin
      [[encode.call(other),"distinto"],["9"*40,"invalido"],[selected,"invalido"],
        ["]E0"+encode.call(selected),"invalido"],["]C0"+encode.call(selected),"coincide"],[encode.call(selected),"coincide"]].each do |value,state|
        @web.type(scope+" input",value+ENTER)
        @web.until_js("resultado local para "+state,<<~'JS',scope,state,selected)
          const panel=document.querySelector(arguments[0]),field=panel.querySelector('input');
          return panel.querySelector('[data-scan-result]').dataset.state===arguments[1] &&
            document.activeElement===field && field.value==='' &&
            document.querySelector('#myReceiptDialog [data-detail] pre').textContent.includes(arguments[2]);
        JS
      end
      assert(@web.js("return window.scanFetchCount===0"),"la comprobación no consulta otros documentos ni registra operaciones")
      assert(@web.js("const d=document.querySelector('#myReceiptDialog');return d.scrollWidth<=d.clientWidth"),"lectura cabe en la ventana del comprobante")
    ensure
      @web.js("window.fetch=window.scanOriginalFetch")
    end
    @web.click(scope+" summary")
  end

  def unchanged_data(db)
    %w[sales sale_lines payments movements refunds refund_payments requests audit_events].to_h{|t|[t,db.one("SELECT count(*) AS n FROM "+t).fetch("n")]}
  end

  def verify
    db=Database.new(@dbfile)
    staff=->(role,who){Store.new(db,{"role"=>role,"operator"=>who,"location"=>"Sala de ensayo"})}
    manager=staff.call("gerencia","Gerencia ficticia")
    cashier=staff.call("caja","Caja ficticia")
    write=->(actor,action,body){actor.write(action,SecureRandom.uuid,body)}
    book=write.call(manager,"catalogo/alta",{"code"=>"CJ-710","title"=>"Libro de la luna","author"=>"Ensayo","price"=>12000}).fetch("id")
    write.call(manager,"inventario/documentos",{"kind"=>"recepcion","reason"=>"Ensayo","reference"=>"LOTE-MC","lines"=>[{"book"=>book,"quantity"=>80}]})
    shift=write.call(cashier,"turnos/abrir",{"opening"=>0}).fetch("turno").fetch("id")
    sale={"shift"=>shift,"items"=>[{"book"=>book,"quantity"=>1,"price"=>12000}],"payments"=>{"efectivo"=>12000}}
    high=write.call(cashier,"ventas",sale.merge("items"=>[sale["items"].first.merge("quantity"=>2)],"payments"=>{"efectivo"=>24000}))
    24.times{write.call(cashier,"ventas",sale)}
    mixed=write.call(cashier,"ventas",sale.merge("payments"=>{"efectivo"=>5000,"tarjeta"=>7000},"referencia_terminal"=>"VCH-700","tarjeta_tipo"=>"debito"))
    refund=write.call(cashier,"devoluciones",{"shift"=>shift,"sale"=>mixed["id"],"book"=>book,"quantity"=>1,"payments"=>{"tarjeta"=>7000,"efectivo"=>5000},"referencia_terminal"=>"DEV-700","reason"=>"Ensayo"})
    @web.go(@origin+"/app/caja");@web.type("#token",@cash+ENTER)
    @web.until_js("sesión de caja","return document.querySelector('#workspace')?.hidden===false")
    @web.type("#q","CJ-710"+ENTER)
    @web.until_js("carrito activo","return document.querySelector('#itemCount').textContent==='1 ejemplar'")
    before=unchanged_data(db)
    state=@web.js("return JSON.stringify(Object.entries(localStorage).filter(([k])=>k.startsWith('anaquel/')).sort())")
    @web.click("#myReceipts");results(25)
    @web.click(DIALOG+" [data-pages] button:last-child");results(2)
    assert(@web.js("return [...document.querySelectorAll('#myReceiptDialog tbody button')].some(b=>b.ariaLabel.includes(arguments[0]))",high["id"]),"venta mayor en la segunda página por hora")
    sort=DIALOG+" button[data-sort=total_centavos]"
    @web.js("document.querySelector(arguments[0]).focus()",sort)
    @web.type(sort,ENTER,clear:false)
    results(25)
    @web.until_js("orden total global con foco en la misma columna","return document.querySelector('#myReceiptDialog th[aria-sort=descending] button')?.dataset.sort==='total_centavos' && document.activeElement.dataset.sort==='total_centavos' && document.querySelector('#myReceiptDialog tbody button')?.ariaLabel.includes(arguments[0])",high["id"])
    @web.click(sort);results(25)
    @web.until_js("orden inverso visible","return document.querySelector('#myReceiptDialog th[aria-sort=ascending] button')?.dataset.sort==='total_centavos' && !document.querySelector('#myReceiptDialog tbody button')?.ariaLabel.includes(arguments[0])",high["id"])
    assert(@web.js("return document.querySelectorAll('#myReceiptDialog th button[data-sort]').length===5"),"todas las columnas admiten orden")
    search("vch-700","70,00","tarjeta");results(1)
    @web.click(DIALOG+" tbody button");@web.until_js("ticket consultado","return document.querySelector('#myReceiptDialog pre')?.textContent.includes(arguments[0])",mixed["id"])
    test_receipt_scan(mixed["id"],refund["id"])
    @web.js("window.print=()=>{}")
    @web.click(DIALOG+" [data-detail] button:last-child")
    @web.emulate("Emulation.setEmulatedMedia",{media:"print"})
    assert(@web.js(<<~'JS',mixed["id"]),"solo se imprime el ticket elegido")
      const p=document.querySelector('body>[data-register-slip-paper]');
      return p?.getClientRects().length>0 && p.textContent.includes(arguments[0]) && !document.querySelector('#workspace').getClientRects().length && !document.querySelector('#myReceiptDialog').getClientRects().length;
    JS
    @web.emulate("Emulation.setEmulatedMedia",{media:"screen"});@web.js("window.dispatchEvent(new Event('afterprint'))")
    @web.click(DIALOG+" [data-detail] button");search("vch-700","70","total");results(0)
    assert(@web.js("return document.querySelector('#myReceiptDialog [data-status]').textContent.includes('terminal')"),"sin coincidencias se indica cotejar el cargo")
    @web.viewport(390,844)
    search("DEV-700","70","tarjeta");results(1)
    assert(@web.js("const d=document.querySelector('#myReceiptDialog');return d.scrollWidth<=d.clientWidth && d.getBoundingClientRect().right<=innerWidth"),"consulta sin desplazamiento horizontal")
    @web.click(DIALOG+" tbody button");@web.until_js("comprobante de devolución","return document.querySelector('#myReceiptDialog pre')?.textContent.includes(arguments[0])",refund["id"])
    test_receipt_scan(refund["id"],mixed["id"])
    @web.click(DIALOG+" [data-close]")
    assert(state==@web.js("return JSON.stringify(Object.entries(localStorage).filter(([k])=>k.startsWith('anaquel/')).sort())") && unchanged_data(db)==before,"consultar y reimprimir conservan el carrito y todas las operaciones")
    # Drop only the browser response after the server confirmed the new cash sale.
    @web.js(<<~'JS')
      const original=window.fetch;window.fetch=async function(url,options){
        const res=await original.apply(this,arguments);
        if(String(url).endsWith('/api/v1/ventas') && options?.method==='POST'){
          window.fetch=original;await res.text();throw new TypeError('Respuesta interrumpida en el ensayo');
        }
        return res;
      };
    JS
    @web.click("#charge")
    @web.until_js("pendiente recuperable","return !document.querySelector('#pendingReceipts').hidden && !document.querySelector('#recovery').hidden")
    pending=@web.js("return Object.entries(localStorage).find(([k])=>k.endsWith('/pendiente'))?.[1]")
    before=unchanged_data(db)
    @web.click("#pendingReceipts");results(25)
    assert(@web.js("const f=document.querySelector('#myReceiptDialog form').elements;return f.tipo.value==='venta' && f.importe.value==='120.00'"),"importe y tipo de la operación pendiente")
    @web.click(DIALOG+" tbody button")
    @web.until_js("ticket confirmado tras interrupción","return !!document.querySelector('#myReceiptDialog pre') && !document.querySelector('#myReceiptDialog pre').textContent.includes('VCH-700')")
    @web.click(DIALOG+" [data-close]")
    assert(before==unchanged_data(db) && pending==@web.js("return Object.entries(localStorage).find(([k])=>k.endsWith('/pendiente'))?.[1]"),"consulta de resultado conserva la clave original")
    @web.click("#retry")
    @web.until_js("mismo ticket al reintentar","return document.querySelector('#recovery').hidden && document.querySelector('#itemCount').textContent==='0 ejemplares'")
    assert(before==unchanged_data(db),"reintentar no duplica operaciones")
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-comprobantes-") do |tmp|
    MyReceiptsBrowser.new(tmp,tmp).run do |suite,version|
      suite.verify
      puts "Consulta, importes mixtos, reimpresión y recuperación del cobro verificados en "+version
    end
  end
end
