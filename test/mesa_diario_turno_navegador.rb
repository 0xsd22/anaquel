require "csv"
require_relative "mesa_operaciones_navegador"
require_relative "codigo_ticket_navegador"

class ShiftJournalBrowser < MesaOperationCheck
  OPS="[data-journal-operations]"
  def fixture
    db=Database.new(@dbfile)
    manager=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    write=->(path,body){ manager.write(path,SecureRandom.uuid,body) }
    book=write.call("catalogo/alta",{"code"=>"JRN-1","title"=>"Cuaderno del turno","price"=>1200}).fetch("id")
    write.call("inventario/documentos",{"kind"=>"recepcion","reason"=>"Prueba","reference"=>"JRN-1","lines"=>[{"book"=>book,"quantity"=>60}]})
    @shift=write.call("turnos/abrir",{"opening"=>5000}).fetch("turno").fetch("id")
    items=[{"book"=>book,"quantity"=>1,"price"=>1200}]
    first=nil
    51.times do |i|
      sale=write.call("ventas",{"shift"=>@shift,"items"=>items,"payments"=>{"efectivo"=>400,"tarjeta"=>800},"tarjeta_tipo"=>i.zero? ? "credito" : "debito","referencia_terminal"=>format("VENTA-%03d",i)})
      first||=sale["id"]
    end
    write.call("ventas",{"shift"=>@shift,"items"=>items,"payments"=>{"efectivo"=>1200}})
    @refund=write.call("devoluciones",{"shift"=>@shift,"sale"=>first,"book"=>book,"quantity"=>1,"reason"=>"Devolución de ensayo",
      "payments"=>{"efectivo"=>400,"tarjeta"=>800},"referencia_terminal"=>"DEV-0001"}).fetch("id")
    write.call("turnos/efectivo",{"shift"=>@shift,"direction"=>"salida","reason"=>"Retiro ficticio de prueba","amount"=>300})
    write.call("turnos/cerrar",{"shift"=>@shift,"counted"=>25900,"desglose_efectivo"=>{"20000"=>1,"5000"=>1,"100"=>9},"terminal_total"=>39800,"terminal_referencia"=>"LOTE DIARIO"})
  ensure
    db&.close
  end
  def filter(value)
    @web.js("const s=document.querySelector('[data-journal-filter]');s.value=arguments[0];s.dispatchEvent(new Event('change'));",value)
  end
  def download(scope,label)
    @web.js(<<~'JS')
      const original=URL.createObjectURL,click=HTMLAnchorElement.prototype.click;
      let blob;window.testShiftCSV=null;
      URL.createObjectURL=function(value){blob=value;return original.call(URL,value);};
      HTMLAnchorElement.prototype.click=function(){
        window.testShiftCSV=blob.text();URL.createObjectURL=original;HTMLAnchorElement.prototype.click=click;
      };
    JS
    click_text(scope,label)
    @web.until_js("CSV recibido","return !!window.testShiftCSV")
    CSV.parse(@web.js("return window.testShiftCSV"),headers:true)
  end
  def check_register_sheet
    @web.js(<<~'JS')
      window.sheetPrintCalls=0;
      window.print=()=>{ window.sheetPrintCalls++; };
    JS
    @web.click("[data-print-register-sheet]")
    @web.until_js("una hoja del turno elegido, sin observaciones prellenadas",<<~'JS',@shift)
      const sheets=document.querySelectorAll('body > [data-register-sheet]'),sheet=sheets[0];if(!sheet)return false;
      const blanks=[...sheet.querySelectorAll('[data-observation]')];
      return window.sheetPrintCalls===1 && sheets.length===1 && sheet.dataset.sheetShift===arguments[0] &&
        blanks.length===29 && blanks.every(item=>item.textContent==='') &&
        sheet.querySelector('[data-observation="factura-modelo"]') && sheet.querySelector('[data-observation="testigo"]') &&
        !sheet.getClientRects().length;
    JS
    pdf=@web.emulate("Page.printToPDF",{preferCSSPageSize:true,displayHeaderFooter:false,printBackground:false})
    path=File.join(@output,"verificacion-puesto.pdf")
    File.open(path,"wb",0600){|f|f.write(Base64.strict_decode64(pdf.fetch("data")))}
    read=pdf_readback(path)
    assert(read.fetch("pages")==1 && (read["width"]-612).abs<1 && (read["height"]-792).abs<1 && read["inside"],"una página carta con el texto dentro del papel")
    text=read.fetch("text").unicode_normalize(:nfkc).gsub(/\s+/,"")
    ["Verificación del puesto de caja",@shift,"Gerencia ficticia","$216.00","$259.00","$408.00","$400.00","$398.00","LOTE DIARIO",
      "Efectivo contado en el cajón","ISBN leído","Folio de la reimpresión","Unidades antes","Unidades después","Impresora de facturas","Terminal de tarjeta"].each do |expected|
      assert(text.include?(expected.gsub(/\s+/,"")),"PDF contiene "+expected)
    end
    assert(!text.include?("Diariodeoperaciones") && !text.include?("VENTA-") && !text.include?("DescargarCSV"),"el diario filtrado y los controles no se imprimen")
    @web.until_js("se retira la copia al terminar de imprimir","return !document.querySelector('[data-register-sheet]') && !!document.querySelector('[data-print-register-sheet]')")
  end
  def checkout_counts(db)
    %w[sales sale_lines payments refunds movements cash_entries requests audit_events].map do |table|
      db.one("SELECT COUNT(*) AS n FROM "+table).fetch("n")
    end+[db.one("SELECT SUM(quantity) AS n FROM stock").fetch("n")]
  end
  def item_amount_on_paper?(path,item,amount)
    # PDFKit can return a right-aligned price after all the left-hand text.
    # Check that both strings occupy the same printed row, with the price on its right.
    script=<<~'JS'
      ObjC.import('PDFKit');
      function run(args){
        const doc=$.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(args[0])),page=doc.pageAtIndex(0);
        const parts=page.selectionForRect(page.boundsForBox(0)).selectionsByLine,lines=[];
        for(let i=0;i<parts.count;i++){
          const s=parts.objectAtIndex(i),r=s.boundsForPage(page);
          lines.push({x:r.origin.x,y:r.origin.y,text:ObjC.unwrap(s.string)});
        }
        const selected=lines.find(l=>l.text.includes(args[1]));
        if(!selected)return 'false';
        const row=lines.filter(l=>Math.abs(l.y-selected.y)<2).sort((a,b)=>a.x-b.x).map(l=>l.text).join(' ').replace(/\s+/g,' ').trim();
        return row===args[1]+' '+args[2]?'true':'false';
      }
    JS
    answer,_,status=Open3.capture3("/usr/bin/osascript","-l","JavaScript","-e",script,path,item,amount)
    status.success? && answer.strip=="true"
  end
  def check_sale_copy
    # Read the folio the operator is actually selecting. Equal-value sales
    # have different payment references and may sort differently between runs.
    selector=OPS+" [data-document-type='venta']"
    folio=@web.js("return document.querySelector(arguments[0]).textContent",selector)
    db=Database.new(@dbfile)
    store=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    sale=store.receipt(folio)
    db.rows("INSERT INTO invoice_requests(id,sale,location,created_at,created_by,rfc,nombre,cp,regimen,uso) VALUES(?,?,?,?,?,?,?,?,?,?)",
      SecureRandom.uuid,folio,sale.fetch("location"),sale.fetch("at"),sale.fetch("cashier"),"XAXX010101000","Cliente privado de ensayo","00000","616","S01")
    before=checkout_counts(db)
    @web.click(selector)
    sees("Cuaderno del turno","[data-journal-document=venta]");sees("$4.00","[data-journal-document=venta]")
    card=sale.fetch("payments").find{|p|p["method"]=="tarjeta"}
    sees("Ref. terminal: "+card.fetch("referencia_terminal"),"[data-journal-document=venta]")
    @web.js("window.saleCopyPrints=0; window.print=()=>{window.saleCopyPrints++}")
    @web.click("[data-journal-document=venta] [data-sale-print]")
    digits=Integer(folio.delete("-"),16).to_s.rjust(40,"0")
    @web.until_js("una sola copia del folio seleccionado",<<~'JS',digits)
      const papers=document.querySelectorAll('body > [data-report-sale-paper]');
      return window.saleCopyPrints===1 && papers.length===1 &&
        papers[0].querySelector('[data-ticket-barcode]')?.dataset.ticketBarcode===arguments[0];
    JS
    @web.emulate("Emulation.setEmulatedMedia",{media:"print"})
    millimeters=@web.js("return Math.ceil(document.querySelector('body > [data-report-sale-paper]').getBoundingClientRect().height*25.4/96)+14")
    response=@web.emulate("Page.printToPDF",{preferCSSPageSize:false,paperWidth:80/25.4,paperHeight:millimeters/25.4,
      marginTop:0,marginBottom:0,marginLeft:0,marginRight:0,displayHeaderFooter:false,printBackground:true})
    pdf=Base64.strict_decode64(response.fetch("data"))
    path=File.join(@output,"copia-venta-desde-diario.pdf")
    File.open(path,"wb",0600){|f|f.write(pdf)}
    paper=pdf_readback(path)
    assert(paper.fetch("pages")==1 && paper.fetch("inside"),"copia de un ticket en una página sin recortes")
    text=paper.fetch("text").unicode_normalize(:nfkc).gsub(/[[:space:]]+/,"")
    label=card.fetch("tarjeta_tipo")=="credito" ? "Tarjetadecrédito" : "Tarjetadedébito"
    assert(item_amount_on_paper?(path,"1 × Cuaderno del turno","$12.00"),"el importe de la partida aparece junto a su cantidad y título en el papel")
    ["Folio"+folio,"Total$12.00","Efectivo$4.00",label+"$8.00",
      "Voucherdecobro"+card.fetch("referencia_terminal")].each do |value|
      assert(text.include?(value),"la copia PDF contiene "+value)
    end
    excluded=[@refund,@shift,"DEV-0001","LOTEDIARIO","Retiroficticio","Diariodeoperaciones","DescargarCSV","XAXX010101000","Clienteprivadodeensayo"]
    assert(excluded.none?{|word|text.include?(word)},"la copia excluye otros comprobantes, controles y datos fiscales del cliente")
    assert(ReceiptCodeReader.decode(pdf,dpi:203)==digits,"un Code 128 rasterizado identifica el ticket elegido a 203 dpi")
    assert(checkout_counts(db)==before,"la reimpresión conserva todos los movimientos, pagos, escrituras y unidades")
    @web.emulate("Emulation.setEmulatedMedia",{media:"screen"})
    @web.until_js("diario disponible después de imprimir","return !document.querySelector('[data-report-sale-paper]') && document.querySelector('[data-journal-document=venta]')?.open")
  ensure
    db&.close
  end
  def check_ui
    fixture
    @web.viewport(390,844)
    @web.go(@origin+"/app/informes?tipo=caja")
    @web.until_js("entrada a informes","return document.getElementById('key') && !document.getElementById('signin').hidden")
    @web.type("#key",@manager+ENTER)
    sees("Gerencia ficticia");click_text(".mo-gridtable","Ver detalle")
    sees("LOTE DIARIO","[data-shift-journal]");sees("54","#{OPS} .mo-metrics")
    sees("1 × $200.00 · 1 × $50.00 · 9 × $1.00","[data-shift-journal]")
    [["retiro","1|-$3.00|$0.00"],["cobros_efectivo","52|$216.00|$408.00"],["reembolsos_efectivo","1|-$4.00|-$8.00"]].each do |kind,totals|
      @web.click("[data-cash-filter='"+kind+"']")
      @web.until_js("los documentos explican el importe de efectivo seleccionado",<<~'JS',kind,totals)
        const filter=document.querySelector('[data-journal-filter]'),area=document.querySelector('[data-journal-operations]');
        return filter.value===arguments[0] && document.activeElement===filter &&
          [...area.querySelectorAll('.mo-metric strong')].map(el=>el.innerText).join('|')===arguments[1];
      JS
    end
    filter("mixto")
    @web.until_js("totales de todos los pagos mixtos independientes de la página",<<~JS)
      const wrap=document.querySelector('#{OPS}');
      const stats=Array.from(wrap.querySelectorAll('.mo-metric strong'),e=>e.textContent);
      return stats.join('|')==='52|$200.00|$400.00' && wrap.querySelectorAll('tbody tr').length===50 &&
        document.querySelector('[data-shift-journal] dl').textContent.includes('$259.00') &&
        document.documentElement.scrollWidth<=innerWidth;
    JS
    check_register_sheet
    @web.click(OPS+" .mo-sort-toggle")
    @web.click(OPS+" [data-sort='importe']")
    @web.until_js("orden ascendente con devolución negativa","return document.querySelector('[data-journal-operations] tbody tr')?.innerText.includes('-$12.00') && document.activeElement.dataset.sort==='importe'")
    sees("Ref. terminal: DEV-0001",OPS)
    @web.click(OPS+" [data-document-type='devolucion']")
    sees("Devolución de ensayo","[data-journal-document=devolucion]");sees("-$8.00","[data-journal-document=devolucion]")
    sees("Ref. terminal: DEV-0001","[data-journal-document=devolucion]")
    assert(@web.js("return !document.querySelector('[data-journal-document=devolucion] [data-sale-print], [data-journal-document=devolucion] [data-ticket-barcode], body > [data-report-sale-paper]')"),"la devolución no ofrece una copia de ticket de venta")
    click_text("[data-journal-document]","Cerrar")
    @web.click(OPS+" [data-sort='importe']")
    @web.until_js("importe descendente","return document.querySelector('[data-journal-operations] th[aria-sort=descending] [data-sort=importe]') && document.querySelector('[data-journal-operations] tbody tr button')?.dataset.documentType==='venta'")
    check_sale_copy
    click_text("[data-journal-document]","Cerrar");click_text(OPS+" .mo-pages","Siguiente")
    @web.until_js("segunda página filtrada","return document.querySelectorAll('[data-journal-operations] tbody tr').length===2 && new URL(location.href).searchParams.get('offset_diario')==='50'")
    @web.go(@web.js("return location.href"))
    @web.until_js("recarga conserva turno, filtro y orden","return document.querySelector('[data-journal-filter]')?.value==='mixto' && document.querySelectorAll('[data-journal-operations] tbody tr').length===2 && document.querySelector('[data-journal-operations] th[aria-sort=descending] [data-sort=importe]')")
    rows=download(OPS,"Descargar CSV de la selección")
    assert(rows.size==52 && rows.map { |r| r["folio"] }.uniq.size==52 && rows[-1]["folio"]==@refund && rows[-1]["importe"]=="-1200","CSV íntegro en el orden seleccionado desde la página dos")
    assert(rows.sum { |r| Integer(r["efectivo"]) }==20000 && rows.sum { |r| Integer(r["tarjeta"]) }==40000,"sumas del CSV y del diario coinciden")
    assert(rows[-1]["referencia_terminal"]=="DEV-0001" && rows.map{|r|r["referencia_terminal"]}.uniq.size==52,"folio de terminal propio en cada operación del CSV")
    filter("caja");sees("Retiro ficticio de prueba",OPS);sees("-$3.00",OPS)
    filter("tarjeta");sees("Sin operaciones para este medio de pago.",OPS)
    assert(@web.js("return document.documentElement.scrollWidth<=innerWidth"),"ancho de la consulta en móvil")
    @web.click("[data-report=ventas]")
    @web.type(".mo-filter input[type=search]","DEV-0001"+ENTER)
    sees("Partidas con este folio",".mo-metrics");sees("DEV-0001",".mo-gridtable");sees("-$8.00",".mo-gridtable")
    assert(@web.js("return document.querySelectorAll('.mo-gridtable tbody tr').length===1 && !document.querySelector('.mo-gridtable').innerText.includes('LOTE DIARIO')"),"cotejo por referencia del reembolso, sin efectivo ni lote")
    csv=download(".mesa-operaciones","Descargar CSV")
    assert(csv.size==1 && csv[0].values_at("documento","medio","centavos","referencia_terminal")==[@refund,"tarjeta","-800","DEV-0001"],"exportación del folio exacto aplicado")
    @web.go(@web.js("return location.href"));sees("DEV-0001",".mo-gridtable")
    @web.type(".mo-filter input[type=search]","dev-0001"+ENTER);sees("No se encontraron cobros ni devoluciones")
    @web.go(@web.js("const u=new URL(location.href);u.searchParams.set('referencia_terminal','FOLIO!');return u.href"))
    sees("Revise el folio y aplique los filtros")
    assert(@web.js("return !document.querySelector('.mo-gridtable')"),"un enlace con folio inválido no muestra operaciones ajenas al filtro")
    @web.type(".mo-filter input[type=search]","DEV-0001"+ENTER);sees("DEV-0001",".mo-gridtable")
    puts "Diario de turno verificado en Chromium a 390 px. Se revisaron 52 operaciones mixtas, folios por comprobante, búsqueda exacta, recarga y ambos CSV."
  end
end
if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-diario-"){|d|ShiftJournalBrowser.new(d,d).run{|suite,_|suite.check_ui}}
end
