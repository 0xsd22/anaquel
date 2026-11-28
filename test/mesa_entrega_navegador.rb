require_relative "mesa_operaciones_navegador"

class MesaHoldPaymentCheck < MesaOperationCheck
  def check_ticket_pdf(filename,expected,cash_recorded)
    @web.js("window.printCalled=false;window.print=()=>{window.printCalled=true}")
    click_text(".mo-dialog","Imprimir ticket");assert(@web.js("return window.printCalled===true"),"impresión del ticket de entrega")
    @web.emulate("Emulation.setEmulatedMedia",{media:"print"})
    @web.viewport(((80-6)*96/25.4).round,900)
    copy=@web.js("const e=document.querySelector('.mo-hold-ticket');return {text:e.innerText,height:e.getBoundingClientRect().height}")
    paper=(copy["height"]*25.4/96+15).ceil
    pdf=@web.emulate("Page.printToPDF",{paperWidth:80/25.4,paperHeight:paper/25.4,marginTop:0,marginRight:0,marginBottom:0,marginLeft:0,displayHeaderFooter:false})
    path=File.join(@output,filename)
    File.open(path,"wb",0600){|f|f.write(Base64.strict_decode64(pdf.fetch("data")))}
    read=pdf_readback(path)
    text=->(s){s.unicode_normalize(:nfkc).gsub(/\s+/,"")}
    assert(read["pages"]==1 && (read["width"]*25.4/72-80).abs<0.5 && read["inside"] && (!read["min_pt"] || read["min_pt"]>=9.5),"papel de 80 mm y ticket legible")
    assert(text.call(read["text"])==text.call(copy["text"]),"PDF con todas las líneas del ticket y sin controles de caja")
    assert(expected.all?{|line|text.call(read["text"]).include?(text.call(line))},"entrega y cobro confirmados en el PDF")
    assert(read["text"].include?("Cambio")==cash_recorded && read["text"].include?("Efectivo recibido")==cash_recorded,"entrega de efectivo sólo cuando quedó registrada")
    puts "#{filename} · #{(read['width']*25.4/72).round(2)} × #{(read['height']*25.4/72).round(2)} mm · #{read['min_pt']&.round(2) || '—'} pt"
  ensure
    @web.emulate("Emulation.setEmulatedMedia",{media:"screen"})
    @web.viewport(390,844)
  end
  def exercise
    db=Database.new(@dbfile)
    staff=->(role,name){Store.new(db,{"role"=>role,"operator"=>name,"location"=>"Sala de ensayo"})}
    manager=staff.call("gerencia","Gerencia ficticia")
    cashier=staff.call("caja","Caja ficticia")
    write=->(service,path,body){service.write(path,SecureRandom.uuid,body)}
    book=write.call(manager,"catalogo/alta",{"code"=>"AP-1","title"=>"Libro reservado","author"=>"Ficticia","price"=>1200}).fetch("id")
    write.call(manager,"inventario/documentos",{"kind"=>"recepcion","reason"=>"Evidencia de prueba","reference"=>"Entrada simulada","lines"=>[{"book"=>book,"quantity"=>4}]})
    hold=->(reference,quantity){write.call(manager,"apartados",{"customer_ref"=>reference,"expires_at"=>(Time.now+3600).iso8601,"lines"=>[{"book"=>book,"quantity"=>quantity}]}).fetch("id")}
    first=hold.call("Entrega simulada",2)
    @web.go(@origin+"/app/apartados?q=Entrega")
    @web.until_js("acceso a caja","return !document.querySelector('#signin').hidden")
    @web.type("#key",@cash+ENTER)
    click_text(".mo-gridtable","Gestionar entrega");click_text(".mo-dialog","Cobrar y entregar")
    sees("Abra un turno con su cuenta",".mo-dialog")
    assert(@web.js("return !document.querySelector('.mo-checkout')"),"cobro impedido sin turno")
    shift=write.call(cashier,"turnos/abrir",{"opening"=>2500}).fetch("turno").fetch("id")
    click_text(".mo-dialog","Actualizar turno");sees("Total por cobrar $24.00",".mo-dialog")
    @web.js("const m=document.querySelector('.mo-checkout [name=mode]');m.value='mixto';m.dispatchEvent(new Event('change'))")
    @web.type(".mo-checkout [name=card]","10.25")
    @web.js("document.querySelector('.mo-checkout [name=cardType]').value='credito'")
    @web.type(".mo-checkout [name=received]","1")
    click_text(".mo-checkout","Confirmar cobro y entrega");sees("El efectivo recibido es insuficiente.",".mo-dialog")
    @web.type(".mo-checkout [name=received]","20")
    @web.type(".mo-checkout [name=referencia_terminal]","ANTERIOR/PRECIO")
    write.call(manager,"catalogo/precios",{"book"=>book,"previous"=>1200,"price"=>1500,"reason"=>"Ensayo tras vista previa"})
    click_text(".mo-checkout","Confirmar cobro y entrega")
    sees("Aceptar precios y cobrar",".mo-dialog");sees("Precio anterior",".mo-dialog");sees("$12.00",".mo-dialog");sees("$15.00",".mo-dialog");sees("Total por cobrar $30.00",".mo-dialog")
    sees("Efectivo $19.75 · Tarjeta $10.25 · Cambio $0.25",".mo-checkout")
    assert(@web.js("return document.querySelector('.mo-checkout [name=referencia_terminal]').value===''"),"se revisa el voucher si el precio cambió")
    @web.type(".mo-checkout [name=referencia_terminal]","#000012345678")
    assert(db.one("SELECT COUNT(*) AS n FROM sales")["n"]==0,"cambio de precios sin cobro ni entrega anticipada")
    @web.js(<<~'JS')
      const original=window.fetch.bind(window);
      window.fetch=async function(path,...args){
        const response=await original(path,...args);
        if(String(path).endsWith('/apartados/entregar') && response.ok){window.fetch=original;throw new TypeError('Respuesta interrumpida');}
        return response;
      };
    JS
    click_text(".mo-checkout","Aceptar precios y cobrar");sees("Recupere la operación pendiente",".mo-dialog")
    sees("Voucher de cobro #000012345678","#pending-command")
    click_text(".mo-dialog","Cerrar");@web.click("#recover")
    @web.until_js("confirmación recuperada","return document.querySelector('#pending-command').hidden && !!document.querySelector('.mo-board tbody tr')")
    click_text(".mo-gridtable","Ver apartado");click_text(".mo-dialog","Ver ticket de entrega")
    sees("Voucher de cobro #000012345678",".mo-hold-ticket");sees("Total $30.00",".mo-hold-ticket");sees("Tarjeta de crédito $10.25",".mo-hold-ticket");sees("Efectivo $19.75",".mo-hold-ticket");sees(first,".mo-hold-ticket")
    sale=db.one("SELECT sale FROM customer_holds WHERE id=?",first).fetch("sale")
    sees(sale,".mo-hold-ticket");sees("Efectivo recibido $20.00",".mo-hold-ticket");sees("Cambio $0.25",".mo-hold-ticket")
    check_ticket_pdf("ticket-entrega-mixto.pdf",["Efectivo $19.75","Tarjeta de crédito $10.25","Efectivo recibido $20.00","Cambio $0.25"],true)
    assert(db.one("SELECT count(*) AS n FROM sales WHERE shift=?",shift)["n"]==1,"un solo ticket recuperado")
    assert(db.rows("SELECT method,amount FROM payments WHERE sale=? ORDER BY method",sale).map{|r|r.values_at("method","amount")}==[["efectivo",1975],["tarjeta",1025]],"partidas exactas de cobro mixto")
    assert(db.one("SELECT quantity FROM stock WHERE book=?",book)["quantity"]==2,"descarga única de dos ejemplares")
    click_text(".mo-dialog","Cerrar")
    second=hold.call("Cobro inmediato",1)
    visit("apartados?q=Cobro");click_text(".mo-gridtable","Gestionar entrega");click_text(".mo-dialog","Cobrar y entregar")
    click_text(".mo-checkout","Confirmar cobro y entrega");sees(second,".mo-hold-ticket");sees("Efectivo $15.00",".mo-hold-ticket")
    assert(@web.js("const t=document.querySelector('.mo-hold-ticket').innerText;return !t.includes('Efectivo recibido') && !t.includes('Cambio')"),"apartado con importe recibido en blanco")
    @web.viewport(390,844)
    assert(@web.js("return document.documentElement.scrollWidth<=innerWidth && location.pathname==='/app/apartados'"),"entrega y ticket en la mesa móvil")
    check_ticket_pdf("ticket-entrega.pdf",["Efectivo $15.00"],false)
    puts "Entrega en Apartados con turno propio, revisión de precios, pago mixto, cambio, recuperación sin duplicado y ticket verificados en Chromium."
  ensure
    db&.close
  end
end
if $PROGRAM_NAME==__FILE__
  File.umask(0077);Dir.mktmpdir("anaquel-mesa-entrega-"){|tmp|MesaHoldPaymentCheck.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
