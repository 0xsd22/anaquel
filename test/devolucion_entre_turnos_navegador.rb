require_relative "../bin/ensayo_navegador"
require_relative "../store"

class CrossShiftRefundBrowser < BrowserRehearsal
  def exercise
    db=Database.new(@dbfile)
    manager=Store.new(db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
    cashier=Store.new(db,{"operator"=>"Caja ficticia","role"=>"caja","location"=>"Sala de ensayo"})
    write=->(store,path,body){store.write(path,SecureRandom.uuid,body)}
    book=write.call(manager,"catalogo/alta",{"code"=>"DEV-3","title"=>"Tres cuadernos","author"=>"","price"=>15000}).fetch("id")
    write.call(manager,"inventario/documentos",{"kind"=>"recepcion","reference"=>"Ensayo","reason"=>"Ensayo","lines"=>[{"book"=>book,"quantity"=>3}]})
    now=Time.now.utc
    promotion=write.call(manager,"catalogo/descuentos",{"book"=>book,"price"=>12000,"reason"=>"Ensayo",
      "starts"=>(now-3600).iso8601,"ends"=>(now+3600).iso8601})
    original=write.call(manager,"turnos/abrir",{"opening"=>0}).fetch("turno").fetch("id")
    sale=write.call(manager,"ventas",{"shift"=>original,"items"=>[{"book"=>book,"quantity"=>3,"price"=>12000}],"payments"=>{"efectivo"=>15000,"tarjeta"=>21000},"tarjeta_tipo"=>"debito","referencia_terminal"=>"VTA-ORIGEN-09"}).fetch("id")
    write.call(manager,"catalogo/precios",{"book"=>book,"previous"=>15000,"price"=>18000,"reason"=>"Nuevo precio de lista"})
    assert(manager.receipt(sale).fetch("lines").first.values_at("discount","list_price","price","quantity")==[promotion.fetch("id"),15000,12000,3],"reimpresión al precio original")
    base={"sale"=>sale,"book"=>book,"quantity"=>1,"reason"=>"Ensayo"}
    write.call(manager,"devoluciones",base.merge("shift"=>original,"payments"=>{"efectivo"=>12000}))
    write.call(manager,"turnos/cerrar",{"shift"=>original,"counted"=>3000})
    begin
      cashier.refund_availability(sale)
      raise "Saldo accesible con turno cerrado"
    rescue Invalid
    end
    @web.go(@origin+"/app/caja")
    @web.until_js("entrada de caja","return document.querySelector('#token') && !document.querySelector('#token').disabled")
    @web.type("#token",@cash+ENTER)
    @web.until_js("sesión individual","return !document.querySelector('#workspace').hidden")
    @web.type("#cash","100"+ENTER)
    @web.until_js("turno abierto","return !document.querySelector('#checkout').hidden")
    @web.click("#registerTools summary");@web.click("#refundMenu summary");@web.type("#refundFolio",sale+ENTER)
    @web.until_js("devolución de otra caja con saldos reales","return !document.querySelector('#refund').hidden && document.querySelector('#refundBook').textContent.includes('2 de 3') && document.querySelector('#refundBalances').textContent.includes('$210.00')")
    @web.until_js("descuento original antes de devolver", "return document.querySelector('#refundPreview').textContent.includes('Lista $150.00 · Descuento $30.00 por unidad · Cobrado $120.00 por unidad')")
    begin
      cashier.receipt(sale)
      raise "Se expuso el ticket ajeno"
    rescue Forbidden
    end
    @web.type("#refundQty","2")
    @web.until_js("reparto mixto limitado al ticket","return document.querySelector('#refundCard').value==='210.00' && document.querySelector('#refundPreview').textContent.includes('Efectivo $30.00')")
    another=write.call(manager,"turnos/abrir",{"opening"=>0}).fetch("turno").fetch("id")
    write.call(manager,"devoluciones",base.merge("shift"=>another,"payments"=>{"tarjeta"=>12000}))
    @web.type("#refundReason","Ensayo"+ENTER)
    @web.until_js("saldo actualizado después de devolución concurrente","return document.querySelector('#refundBook').textContent.includes('1 de 3') && document.querySelector('#refundCard').value==='90.00' && document.querySelector('#refundPreview').textContent.includes('$120.00')")
    @web.js(<<~'JS')
      const real=window.fetch.bind(window);
      window.fetch=async function(path,...args){
        const response=await real(path,...args);
        if(String(path).endsWith('/devoluciones') && response.ok){window.fetch=real;throw new TypeError('Respuesta interrumpida');}
        return response;
      };
    JS
    assert(@web.js("return !document.querySelector('#refundSlipField').hidden && document.querySelector('#refundSlipReference').value===''"),"el voucher del ticket original no se reutiliza en el reembolso")
    @web.type("#refundSlipReference","DEV/000009")
    @web.type("#refundReason","Ejemplar final"+ENTER)
    @web.until_js("respuesta interrumpida","return !document.querySelector('#retry').hidden && document.querySelector('#recoveryText').textContent.includes('Voucher de devolución DEV/000009')")
    @web.click("#retry")
    @web.until_js("reembolso recuperado","return document.querySelector('#recovery').hidden && document.querySelector('#status').textContent.includes('Voucher de devolución DEV/000009')")
    @web.until_js("comprobante de un ejemplar con su promoción original",<<~'JS')
      const paper=document.querySelector('#cashEntryPaper').textContent;
      return paper.includes('1 × $120.00') && paper.includes('Lista $150.00 · Descuento $30.00 por unidad') &&
        paper.includes('Total devuelto (MXN) $120.00') && !paper.includes('$180.00');
    JS
    @web.click("#refundMenu summary")
    @web.until_js("ticket agotado","return document.querySelector('#refundLookupStatus').textContent.includes('ya se devolvieron') && document.querySelector('#refund').hidden")
    balance=cashier.refund_availability(sale)
    assert(balance.fetch("pagos").all?{|p|p.fetch("disponible")==0} && db.one("SELECT quantity FROM stock WHERE book=? AND location='Sala de ensayo'",book)["quantity"]==3,"saldos finales y tres ejemplares restituidos")
    assert(db.one("SELECT count(*) AS n FROM refunds WHERE sale=?",sale)["n"]==3 && cashier.summary.fetch("devoluciones")=={"efectivo"=>3000,"tarjeta"=>9000},"tres documentos originales y un solo reembolso de la segunda caja")
    other=Store.new(db,{"operator"=>"Otra caja","role"=>"caja","location"=>"Otra sucursal"})
    write.call(other,"turnos/abrir",{"opening"=>0})
    begin
      other.refund_availability(sale)
      raise "Venta de otra sucursal visible"
    rescue Invalid
    end
    @web.click("#logout")
    @web.go(@origin+"/app/caja")
    @web.until_js("acceso de gerencia","return document.querySelector('#token') && !document.querySelector('#token').disabled")
    @web.type("#token",@manager+ENTER)
    @web.until_js("puesto de gerencia","return !document.querySelector('#workspace').hidden")
    @web.click("#registerTools summary");@web.click("#findTicket summary");@web.type("#folio",sale+ENTER)
    @web.until_js("ticket original con descuento",<<~'JS')
      const p=document.querySelector('#paper').textContent;
      return p.includes('3 × Tres cuadernos · $120.00 por unidad  $360.00') && p.includes('Lista $150.00 · Descuento $30.00 por unidad') && !p.includes('$180.00');
    JS
    puts "Folio de otro turno, saldos mixtos, devolución concurrente, recuperación del reembolso y separación de sucursal verificados en Chromium."
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-devolucion-"){|d|CrossShiftRefundBrowser.new(d,d).run{|suite,_|suite.exercise}}
end
