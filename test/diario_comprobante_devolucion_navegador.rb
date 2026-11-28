# Pago, devolución, catálogo y perfiles sintéticos. Sólo se imprime a PDF.
require_relative "mesa_operaciones_navegador"
require_relative "codigo_ticket_navegador"

class JournalRefundReceiptBrowser < MesaOperationCheck
  ROW="[data-journal-operations] [data-document-type=devolucion]"
  DIALOG="[data-journal-document=devolucion]"
  PAPER="body > [data-report-refund-paper]"
  TITLE="Libro vendido antes del cambio"
  CODE="DEV-LIB-01"
  REASON="Revisión interna del ejemplar"
  SLIP="000004157"
  SALE_SLIP="000008999"
  LOCATION="Sala de ensayo"

  def initialize(tmp,output)
    super
    @accounting=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@accounting)]={operator:"Contabilidad ficticia",role:"contabilidad",location:LOCATION}
  end

  def fixture(db)
    manager=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>LOCATION})
    cashier=Store.new(db,{"role"=>"caja","operator"=>"Caja ficticia","location"=>LOCATION})
    post=->(actor,path,data){actor.write(path,SecureRandom.uuid,data)}
    id=post.call(manager,"catalogo/alta",{"code"=>CODE,"title"=>TITLE,"price"=>6000}).fetch("id")
    post.call(manager,"inventario/documentos",{"kind"=>"recepcion","reference"=>"REF-PRUEBA","reason"=>"Compra de ensayo","lines"=>[{"book"=>id,"quantity"=>3}]})
    now=Time.now.utc
    post.call(manager,"catalogo/descuentos",{"book"=>id,"price"=>4850,"starts"=>(now-3600).iso8601,"ends"=>(now+3600).iso8601,"reason"=>"Feria"})
    original=post.call(manager,"turnos/abrir",{"opening"=>0}).fetch("turno").fetch("id")
    @sale=post.call(manager,"ventas",{"shift"=>original,"items"=>[{"book"=>id,"quantity"=>2,"price"=>4850}],
      "payments"=>{"efectivo"=>3000,"tarjeta"=>6700},"tarjeta_tipo"=>"credito","referencia_terminal"=>SALE_SLIP}).fetch("id")
    post.call(manager,"turnos/cerrar",{"shift"=>original,"counted"=>3000})
    post.call(manager,"catalogo/precios",{"book"=>id,"previous"=>6000,"price"=>9900,"reason"=>"Edición de catálogo de ensayo"})
    db.rows("UPDATE books SET title=?,code=? WHERE id=?","Nombre que cambió después","NUEVO-COD",id)
    @shift=post.call(cashier,"turnos/abrir",{"opening"=>10000}).fetch("turno").fetch("id")
    args={"shift"=>@shift,"sale"=>@sale,"book"=>id,"quantity"=>1,"reason"=>REASON,"payments"=>{"efectivo"=>1500,"tarjeta"=>3350}}
    @refund=post.call(cashier,"devoluciones",args.merge("referencia_terminal"=>SLIP)).fetch("id")
    @no_voucher=post.call(cashier,"devoluciones",args).fetch("id")
    closed=post.call(cashier,"turnos/cerrar",{"shift"=>@shift,"counted"=>7000})
    assert(closed["diferencia"]==0 && closed["esperado"]==7000 && @shift!=original,"turnos distintos y segundo turno cerrado")
  end

  def state(db)
    %w[refunds refund_payments refund_terminal_refs sales sale_lines payments shifts movements stock requests audit_events].map do |table|
      db.rows("SELECT * FROM "+table+" ORDER BY rowid")
    end
  end

  def login(token)
    @web.go("about:blank")
    @web.go(@origin+"/app/informes?tipo=caja&turno="+@shift)
    @web.type("#key",token+ENTER)
    @web.until_js("turno de la devolución","return document.querySelector('[data-shift-journal]')?.dataset.shiftJournal===arguments[0] && document.querySelectorAll(arguments[1]).length===2",@shift,ROW)
  end

  def open_refund(id)
    @web.js("[...document.querySelectorAll(arguments[0])].find(b=>b.textContent===arguments[1]).click()",ROW,id)
    sees("Ticket de origen",DIALOG);sees(@sale,DIALOG);sees(TITLE,DIALOG);sees("Precio original cobrado",DIALOG);sees("$48.50",DIALOG)
    sees("Precio de lista por unidad",DIALOG);sees("$60.00",DIALOG);sees("Descuento por unidad",DIALOG);sees("$11.50",DIALOG)
    sees(REASON,DIALOG)
    @web.js("window.refundPrints=0;window.print=()=>window.refundPrints++")
  end

  def pdf_receipt(id,has_slip:)
    open_refund(id)
    if has_slip
      sees(SLIP,DIALOG)
    else
      assert(!@web.js("return document.querySelector(arguments[0]).innerText.includes(arguments[1])",DIALOG,SALE_SLIP),"no toma el voucher de la venta")
    end
    @web.click(DIALOG+" [data-refund-print]")
    @web.until_js("único comprobante seleccionado para imprimir",<<~'JS',PAPER,id)
      const p=document.querySelector(arguments[0]);
      return window.refundPrints===1 && p?.innerText.includes(arguments[1]) && p.querySelectorAll('svg').length===1 &&
        !document.querySelector('body > [data-report-cash-paper], body > [data-report-sale-paper], body > [data-register-sheet]');
    JS
    @web.emulate("Emulation.setEmulatedMedia",{media:"print"})
    height=@web.js("return Math.ceil(document.querySelector(arguments[0]).getBoundingClientRect().height*25.4/96)+14",PAPER)
    encoded=@web.emulate("Page.printToPDF",{paperWidth:80/25.4,paperHeight:height/25.4,preferCSSPageSize:false,
      marginTop:0,marginBottom:0,marginLeft:0,marginRight:0,printBackground:true,displayHeaderFooter:false}).fetch("data")
    bytes=Base64.strict_decode64(encoded)
    file=File.join(@output,id+".pdf");File.open(file,"wb",0600){|f|f.write(bytes)}
    read=pdf_readback(file)
    assert(read["pages"]==1 && read["inside"] && (read["width"]*25.4/72-80).abs<0.5,"una página de 80 mm sin cortes")
    assert(ReceiptCodeReader.decode(bytes,dpi:203)==Integer(id.delete("-"),16).to_s.rjust(40,"0"),"único código de barras, correspondiente al reembolso")
    strip=->(s){s.unicode_normalize(:nfkc).downcase.gsub(/[[:space:]]+/,"")}
    text=strip.call(read.fetch("text"))
    expected=["Comprobante de devolución","Folio de devolución "+id,"Ticket de origen "+@sale,TITLE,"Código: "+CODE,"1 × $48.50",
      "Lista $60.00 · Descuento $11.50 por unidad","Total devuelto (MXN) $48.50","Efectivo $15.00","Tarjeta de crédito $33.50"]
    expected<<"Voucher de devolución "+SLIP if has_slip
    assert(expected.all?{|s|text.include?(strip.call(s))},"el papel conserva la venta original y ambos medios de reembolso")
    excluded=[REASON,SALE_SLIP,@shift,"Caja ficticia","Nombre que cambió después","NUEVO-COD","$99.00","$97.00",
      id==@refund ? @no_voucher : @refund,"Diario de operaciones"]
    excluded.concat([SLIP,"Voucher de devolución"]) unless has_slip
    assert(excluded.none?{|s|text.include?(strip.call(s))},"no imprime el catálogo vigente, otro folio ni datos internos")
    @web.emulate("Emulation.setEmulatedMedia",{media:"screen"})
    @web.until_js("papel temporal retirado","return !document.querySelector(arguments[0]) && document.querySelector(arguments[1])?.open",PAPER,DIALOG)
    click_text(DIALOG,"Cerrar")
  end

  def exercise
    db=Database.new(@dbfile);fixture(db)
    original=state(db)
    @web.viewport(390,844);login(@manager);pdf_receipt(@refund,has_slip:true)
    @web.js("window.antesDeSalir=true");@web.click("#account");@web.click("#signout")
    @web.until_js("salida de gerencia","return !window.antesDeSalir && !!document.querySelector('#key')?.getClientRects().length")
    @web.viewport(1280,900);login(@accounting);pdf_receipt(@refund,has_slip:true);pdf_receipt(@no_voucher,has_slip:false)
    assert(state(db)==original,"los documentos, pagos, movimientos y auditoría permanecen iguales después de las tres impresiones")

    # Simula evidencia antigua incompleta únicamente después de comprobar la caja y los PDF íntegros.
    db.rows("DELETE FROM refund_payments WHERE refund=? AND method='efectivo'",@no_voucher)
    incomplete=state(db);open_refund(@no_voucher)
    @web.click(DIALOG+" [data-refund-print]");sees("No se puede verificar",DIALOG)
    assert(@web.js("return window.refundPrints===0 && !document.querySelector(arguments[0])",PAPER) && state(db)==incomplete,
      "la partida sin desglose conciliable sigue consultable y no emite comprobante")
    puts "Dos turnos cerrados y tres PDF de 80 mm. Reembolso de 48.50 MXN, 15.00 en efectivo y 33.50 en crédito. Folios impresos decodificados a 203 dpi."
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-diario-devolucion-"){|d|JournalRefundReceiptBrowser.new(d,d).run{|suite,_|suite.exercise}}
end
