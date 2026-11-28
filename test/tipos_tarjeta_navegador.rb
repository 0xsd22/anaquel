require_relative "../store"
# Disposable synthetic checkout. No external terminal or existing database.
require_relative "../bin/ensayo_navegador"

class CardTypeBrowser < BrowserRehearsal
  def cash_login
    @web.go(@origin+"/caja?tarea=1")
    @web.type("#token",@cash+ENTER)
    @web.until_js("sesión del cajero","return !document.querySelector('#workspace').hidden")
  end
  def scan
    @web.type("#q","ENS-001"+ENTER)
    @web.until_js("ejemplar listo","return document.querySelector('#itemCount').textContent==='1 ejemplar'")
  end
  def pick(number,type)
    @web.js("document.querySelector('#cardType').focus()")
    @web.press(number.to_s,"Digit"+number.to_s,48+number)
    @web.until_js("tipo elegido con el teclado","return document.querySelector('#cardType').value===arguments[0]",type)
  end
  def charge(label)
    @web.type("#cardType",F4,clear:false)
    @web.until_js("atajo de cobro","return document.activeElement.id==='charge'")
    @web.type("#charge",ENTER,clear:false)
    @web.until_js("ticket y selección reiniciada",<<~'JS',label)
      return !document.querySelector('#ticket').hidden && !document.querySelector('#checkout').hidden &&
        document.querySelector('#itemCount').textContent==='0 ejemplares' &&
        document.querySelector('#paper').textContent.includes(arguments[0]) && document.querySelector('#cardType').value==='' &&
        document.querySelector('#modeCash').checked && document.querySelector('#cardTypeField').hidden;
    JS
  end
  def exercise
    manager_flow
    db=Database.new(@dbfile)
    manager=Store.new(db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
    book=manager.catalog("ENS-001").first.fetch("id")
    manager.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reason"=>"Ensayo de tarjetas","reference"=>"T-2","lines"=>[{"book"=>book,"quantity"=>2}]})
    cash_login
    @web.type("#cash","10"+ENTER)
    @web.until_js("turno","return !document.querySelector('#checkout').hidden")
    scan
    @web.click("#modeSplit")
    @web.type("#card","80")
    pick(1,"debito")
    @web.type("#saleSlipReference","000000000042")
    @web.go("about:blank")
    cash_login
    @web.until_js("recuperar los importes y el tipo antes del cobro",<<~'JS')
      return document.querySelector('#itemCount').textContent==='1 ejemplar' &&
        document.querySelector('#modeSplit').checked && document.querySelector('#card').value==='80' &&
        document.querySelector('#cardType').value==='debito' && document.querySelector('#saleSlipReference').value==='000000000042' && !document.querySelector('#charge').disabled;
    JS
    charge("Tarjeta de débito $80.00")
    assert(@web.js("return document.querySelector('#paper').textContent.includes('Voucher de cobro 000000000042') && !document.querySelector('#saleSlipReference').value"),"voucher conservado en ticket, campo vacío tras el cobro")
    scan;@web.click("#modeCard");pick(2,"credito");charge("Tarjeta de crédito $120.00")
    @web.click("#refundMenu summary")
    @web.until_js("tipo original del reembolso","return document.querySelector('#refundCardLabel').textContent.includes('tarjeta de crédito')")
    @web.type("#refundCard","120")
    @web.type("#refundSlipReference","DEV/007")
    @web.type("#refundReason","Devolución ficticia"+ENTER)
    @web.until_js("reembolso clasificado","return document.querySelector('#status').textContent.includes('Voucher de devolución DEV/007') && !document.querySelector('#paper').textContent.includes('DEV/007') && !document.querySelector('#checkout').hidden")
    scan;@web.click("#modeCard");charge("Tarjeta $120.00")
    @web.click("#shiftMenu summary")
    @web.until_js("netos de tarjeta del turno",<<~'JS')
      const text=document.querySelector('#shiftCards').innerText;
      return ['Débito · Cobrado $80.00 · Devuelto $0.00 · Neto $80.00',
        'Crédito · Cobrado $120.00 · Devuelto $120.00 · Neto $0.00',
        'Sin especificar · Cobrado $120.00 · Devuelto $0.00 · Neto $120.00'].every(s=>text.includes(s));
    JS
    @web.type("#cash","50"+ENTER)
    @web.until_js("arqueo comprobado","return document.querySelector('#turn').textContent==='Turno cerrado' && document.querySelector('#status').textContent.includes('Diferencia $0.00')")
    @web.go(@origin+"/gestion?tarea=1#informes")
    @web.type("#credential",@manager+ENTER)
    @web.until_js("informe de ventas","return !!document.querySelector('#periodCardTypes summary')")
    @web.click("#periodCardTypes summary")
    @web.until_js("desglose neto del período",<<~'JS')
      const s=document.querySelector('#periodCardTypes').innerText,rows=document.querySelector('#result tbody').innerText;
      return s.includes('Débito $80.00') && s.includes('Crédito $0.00') && s.includes('Sin especificar $120.00') &&
        rows.includes('Tarjeta de crédito') && rows.includes('Tarjeta de débito');
    JS
    assert(db.one("SELECT count(*) AS n FROM sales")["n"]==3 && db.one("SELECT count(*) AS n FROM refunds")["n"]==1,"tres ventas y una devolución de ensayo")
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-tarjetas-") do |tmp|
    CardTypeBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}
  end
  puts "Débito mixto, crédito, venta sin tipo, devolución heredada, totales, reingreso y atajos verificados en caja desechable."
end
