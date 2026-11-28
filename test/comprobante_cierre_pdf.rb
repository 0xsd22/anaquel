# Headless Chromium creates the PDFs on disk. The system print dialog is never opened.
require_relative "corte_terminal_informes_navegador"

class ClosingSlipPrint < TerminalReportBrowser
  def initialize(tmp,output)
    super
    @second=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@second)]={operator:"Segundo puesto",role:"caja",location:"Sala de ensayo"}
  end
  def rendered_pdf(id,button,mode,filename)
    @web.js("window.print=()=>{window.printSelection=document.querySelector('#workspace').dataset.print}")
    @web.click("#"+button)
    assert(@web.js("return window.printSelection") == mode,"impresión seleccionada desde el botón "+mode)
    @web.emulate("Emulation.setEmulatedMedia",{media:"print"})
    @web.viewport(((80-6)*96/25.4).round,900)
    current=@web.js(<<~'JS',id)
      const region=document.getElementById(arguments[0]),body=region.querySelector("pre");
      return {height:region.getBoundingClientRect().height,heading:region.querySelector("h2").innerText,text:body.innerText,
        width:body.getBoundingClientRect().width,scroll:body.scrollWidth,
        other:document.querySelector(arguments[0]==="ticket"?"#closingSlip":"#ticket").getClientRects().length};
    JS
    assert(current["other"]==0 && current["height"]>0 && current["width"]+1>=current["scroll"],"comprobante único sin desborde")
    height=(current["height"]*25.4/96+8).ceil
    file=File.join(@output,filename)
    pdf=@web.emulate("Page.printToPDF",{paperWidth:80/25.4,paperHeight:height/25.4,scale:1,marginTop:0,marginBottom:0,marginLeft:0,marginRight:0,
      displayHeaderFooter:false,printBackground:true,preferCSSPageSize:false})
    File.open(file,"wb",0600){|f|f.write(Base64.strict_decode64(pdf.fetch("data")))}
    read=pdf_readback(file)
    normalize=->(s){s.unicode_normalize(:nfkc).gsub(/\s+/,"")}
    assert(read["pages"]==1 && (read["width"]*25.4/72-80).abs<0.5 && (read["height"]*25.4/72-height).abs<0.5,"dimensiones del papel y una página")
    assert(read["inside"] && (!read["min_pt"] || read["min_pt"]>=9.5),"texto completo dentro del papel con tipografía legible")
    assert(normalize.call(read["text"])==normalize.call(current["heading"]+current["text"]),"el PDF contiene exclusivamente cada línea del comprobante")
    puts "#{filename} · #{(read['width']*25.4/72).round(2)} × #{(read['height']*25.4/72).round(2)} mm · #{read['min_pt'] || 'PDF'} pt"
    current.fetch("text")
  ensure
    @web.emulate("Emulation.setEmulatedMedia",{media:"screen"})
    @web.viewport(1440,1100)
  end
  def own_login
    @web.go("about:blank");cash_login
  end
  def exercise
    @db=Database.new(@dbfile)
    manager=Store.new(@db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
    id=manager.write("catalogo/alta",SecureRandom.uuid,{"code"=>"ENS-001","title"=>"Libro de ensayo","author"=>"Autora","price"=>12000}).fetch("id")
    manager.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reference"=>"Comprobantes","reason"=>"Ensayo","lines"=>[{"book"=>id,"quantity"=>1}]})
    own_login;first=open_shift("20")
    scan;@web.click("#modeSplit");@web.type("#card","70");pick(1,"debito");charge("Tarjeta de débito $70.00")
    [["entrada","Entrada para cambio"],["salida","Entrega de cambio"]].each do |direction,reason|
      @web.click("#drawerMenu > summary")
      @web.js("document.querySelector('#direction').value=arguments[0]",direction)
      @web.type("#drawerAmount","5.40");@web.type("#drawerReason",reason+ENTER)
      @web.until_js("movimiento registrado","return !document.querySelector('#drawerMenu').open && document.querySelector('#drawerAmount').value===''")
    end
    shift_menu
    @web.viewport(390,844);@web.click("#cashBasis > summary")
    expected={"opening"=>"$20.00","charges"=>"+$50.00","refunds"=>"$0.00","entries"=>"+$5.40","withdrawals"=>"-$5.40","total"=>"$70.00"}
    assert(@web.js(<<~'JS',expected),"el efectivo de la venta mixta y ambos movimientos se ven antes de cerrar")
      const basis=document.querySelector('#cashBasis');
      return basis.open && document.documentElement.scrollWidth<=innerWidth && Object.entries(arguments[0]).every(([key,text])=>{
        const cell=basis.querySelector('[data-cash-component="'+key+'"]');
        return cell && cell.getClientRects().length && cell.innerText===text;
      });
    JS
    close_shift("69.50","71.25","ENSAYO-042",pieces:{"5000"=>1,"1000"=>1,"100"=>9,"50"=>1})
    @web.until_js("comprobante confirmado","return !document.querySelector('#closingSlip').hidden && document.querySelector('#closingPaper').textContent.includes(arguments[0])",first)
    slip=rendered_pdf("closingSlip","printClosingSlip","close","cierre-terminal-80mm.pdf")
    ["$50.00 × 1 = $50.00","$10.00 × 1 = $10.00","$1.00 × 9 = $9.00","$0.50 × 1 = $0.50"].each{|line|assert(slip.include?(line),line)}
    %w[Anaquel].concat(["Caja ficticia","Sala de ensayo",first,"Otras entradas +$5.40","Retiros -$5.40","Efectivo esperado $70.00","Efectivo contado $69.50","Diferencia de efectivo -$0.50",
      "Tarjeta neta registrada $70.00","Total de la terminal $71.25","Referencia de lote: ENSAYO-042","Diferencia de terminal +$1.25"]).each{|s|assert(slip.include?(s),s)}
    ticket=rendered_pdf("ticket","print","sale","ticket-independiente-80mm.pdf")
    assert(ticket.include?("Libro de ensayo") && ticket.include?("Total $120.00") && !ticket.include?(first) && !ticket.include?("ENSAYO-042"),"ticket normal independiente del cierre")
    other=Store.new(@db,{"role"=>"caja","operator"=>"Segundo puesto","location"=>"Sala de ensayo"})
    other_id=other.write("turnos/abrir",SecureRandom.uuid,{"opening"=>0}).fetch("turno").fetch("id")
    other.write("turnos/cerrar",SecureRandom.uuid,{"shift"=>other_id,"counted"=>0})
    own_login
    @web.until_js("último cierre propio después del reingreso","return document.querySelector('#closingPaper').textContent.includes(arguments[0])",first)
    @web.click("#findClosingSlip summary");@web.click("#lastClosingSlip")
    @web.until_js("recuperación por cuenta y sucursal","return document.querySelector('#closingPaper').textContent===arguments[0] && document.activeElement.id==='viewClosingSlip'",slip)
    @web.go("about:blank");@web.go(@origin+"/caja?tarea=1");@web.type("#token",@second+ENTER)
    @web.until_js("otro cajero sólo ve su cierre","return document.querySelector('#closingPaper').textContent.includes(arguments[0])",other_id)
    second=rendered_pdf("closingSlip","printClosingSlip","close","cierre-sin-cotejo-80mm.pdf")
    assert(second.include?("Sin cotejo de terminal") && second.include?("Segundo puesto") && !second.include?(first) && !second.include?("Total de la terminal"),"comprobante anterior sin reporte de terminal")
  ensure
    @db&.close
  end
end
if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-cierre-pdf-") do |tmp|
    dir=ENV.fetch("ANAQUEL_PANEL_CAPTURAS",tmp)
    s=File.lstat(dir);raise "Se requiere un directorio privado" unless s.directory? && s.uid==Process.uid && (s.mode&0077).zero?
    ClosingSlipPrint.new(tmp,dir).run{|suite,_|suite.exercise}
  end
end
