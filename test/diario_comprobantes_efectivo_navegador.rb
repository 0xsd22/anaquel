# Turno cerrado de un cajero ficticio. Chromium genera PDF locales sin invocar ninguna impresora.
require_relative "mesa_operaciones_navegador"
require_relative "codigo_ticket_navegador"

class CashEntryJournalPrint < MesaOperationCheck
  ROW="[data-journal-operations] [data-document-type=movimiento_efectivo]"
  DIALOG="[data-journal-document=movimiento_efectivo]"
  PAPER="body > [data-report-cash-paper]"

  def initialize(tmp,output)
    super
    @accounting=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@accounting)]={operator:"Contabilidad ficticia",role:"contabilidad",location:"Sala de ensayo"}
  end

  def fixture(db)
    cashier=Store.new(db,{"operator"=>"Caja ficticia","role"=>"caja","location"=>"Sala de ensayo"})
    post=->(path,body){cashier.write(path,SecureRandom.uuid,body)}
    @shift=post.call("turnos/abrir",{"opening"=>10000}).fetch("turno").fetch("id")
    @incoming=post.call("turnos/efectivo",{"shift"=>@shift,"direction"=>"entrada","amount"=>3525,"reason"=>"Cambio de fondo de ensayo"}).fetch("id")
    @withdrawal=post.call("turnos/efectivo",{"shift"=>@shift,"direction"=>"salida","amount"=>725,"reason"=>"Retiro para resguardo ficticio"}).fetch("id")
    close=post.call("turnos/cerrar",{"shift"=>@shift,"counted"=>12800})
    assert(close.values_at("esperado","diferencia")==[12800,0],"arqueo del turno cerrado")
  end

  def native_state(db)
    %w[cash_entries shifts sales sale_lines payments refunds movements stock audit_events requests].map do |table|
      db.rows("SELECT * FROM "+table+" ORDER BY rowid")
    end
  end

  def login(token)
    @web.go(@origin+"/app/informes?tipo=caja")
    @web.until_js("ingreso independiente","return document.querySelector('#key')?.getClientRects().length")
    @web.type("#key",token+ENTER)
    click_text(".mo-gridtable","Ver detalle")
    @web.until_js("diario del turno cerrado","return document.querySelector('[data-shift-journal]')?.dataset.shiftJournal===arguments[0] && !!document.querySelector('[data-journal-filter]')",@shift)
    @web.js("const s=document.querySelector('[data-journal-filter]');s.value='caja';s.dispatchEvent(new Event('change'))")
    @web.until_js("ambos folios tienen comprobante","return document.querySelectorAll(arguments[0]).length===2",ROW)
  end

  def open_entry(id)
    @web.js("const b=[...document.querySelectorAll(arguments[0])].find(b=>b.textContent===arguments[1]);b.click()",ROW,id)
  end

  def read_failure
    @web.js(<<~'JS',@withdrawal)
      const url='/api/v1/turnos/efectivo/'+arguments[0],normal=window.fetch;
      window.fetch=function(resource,...options){
        if(new URL(resource instanceof Request?resource.url:resource,location.href).pathname===url){
          window.fetch=normal;return Promise.resolve(new Response(JSON.stringify({error:'Consulta no disponible en este ensayo'}),{status:403}));
        }
        return normal.call(this,resource,...options);
      };
    JS
    open_entry(@withdrawal)
    sees("Consulta no disponible en este ensayo",DIALOG)
    assert(@web.js("return !document.querySelector('[data-cash-entry-print],body > [data-report-cash-paper]')"),"una lectura rechazada no produce comprobante")
    click_text(DIALOG,"Cerrar")
  end

  def print_receipt(id,other,caption,amount,reason,other_reason)
    open_entry(id)
    sees(amount,DIALOG);sees(reason,DIALOG);sees(@shift,DIALOG)
    @web.js("window.journalPrints=0;window.print=()=>{window.journalPrints++}")
    @web.click(DIALOG+" [data-cash-entry-print]")
    @web.until_js("un único comprobante imprimible","return window.journalPrints===1 && document.querySelectorAll(arguments[0]).length===1 && !document.querySelector('body > [data-report-sale-paper],body > [data-register-sheet]')",PAPER)
    @web.emulate("Emulation.setEmulatedMedia",{media:"print"})
    height=@web.js("return Math.ceil(document.querySelector(arguments[0]).getBoundingClientRect().height*25.4/96)+14",PAPER)
    response=@web.emulate("Page.printToPDF",{preferCSSPageSize:false,paperWidth:80/25.4,paperHeight:height/25.4,
      marginTop:0,marginBottom:0,marginLeft:0,marginRight:0,displayHeaderFooter:false,printBackground:true})
    path=File.join(@output,id+".pdf")
    File.open(path,"wb",0600){|f|f.write(Base64.strict_decode64(response.fetch("data")))}
    digits=ReceiptCodeReader.decode(File.binread(path),dpi:203)
    assert(digits==Integer(id.delete("-"),16).to_s.rjust(40,"0"),"lectura del folio elegido en el comprobante a 203 dpi")
    paper=pdf_readback(path)
    assert(paper["pages"]==1 && paper["inside"] && (paper["width"]*25.4/72-80).abs<0.5,"una hoja de 80 mm sin texto cortado")
    normalized=->(s){s.unicode_normalize(:nfkc).downcase.gsub(/[[:space:]]+/,"")}
    text=normalized.call(paper.fetch("text"))
    assert([caption,amount,reason,id,@shift,"Caja ficticia"].all?{|word|text.include?(normalized.call(word))},"datos y signo del movimiento seleccionado en el papel")
    assert([other,other_reason,"Diario de operaciones","$128.00","Descargar CSV","Ticket de venta"].none?{|word|text.include?(normalized.call(word))},"el papel sólo contiene el movimiento elegido")
    @web.emulate("Emulation.setEmulatedMedia",{media:"screen"})
    @web.until_js("el comprobante temporal se retira tras la impresión","return !document.querySelector(arguments[0]) && document.querySelector(arguments[1]).open",PAPER,DIALOG)
    click_text(DIALOG,"Cerrar")
  end

  def exercise
    db=Database.new(@dbfile)
    fixture(db)
    baseline=native_state(db)
    @web.viewport(390,844)
    login(@manager)
    read_failure
    print_receipt(@withdrawal,@incoming,"Comprobante de salida de efectivo","-$7.25","Retiro para resguardo ficticio","Cambio de fondo de ensayo")
    @web.js("window.beforeCashSignout=true")
    @web.click("#account");@web.click("#signout")
    @web.until_js("sesión de gerencia cerrada","return !window.beforeCashSignout && !!document.querySelector('#key')?.getClientRects().length")
    @web.viewport(1280,900)
    login(@accounting)
    print_receipt(@incoming,@withdrawal,"Comprobante de entrada de efectivo","+$35.25","Cambio de fondo de ensayo","Retiro para resguardo ficticio")
    print_receipt(@withdrawal,@incoming,"Comprobante de salida de efectivo","-$7.25","Retiro para resguardo ficticio","Cambio de fondo de ensayo")
    assert(native_state(db)==baseline,"consultas e impresiones conservan ambas partidas, el turno cerrado, stock, pagos y auditoría")
    puts "Turno cerrado: entrada +35.25, salida −7.25, cierre 128.00 MXN. Gerencia y contabilidad verificadas en Chromium, 3 PDF de 80 mm."
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-comprobantes-diario-"){|d|CashEntryJournalPrint.new(d,d).run{|suite,_|suite.exercise}}
end
