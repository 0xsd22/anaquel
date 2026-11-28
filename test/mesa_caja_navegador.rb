# Standalone POS. Both documents are generated on a disposable register, without a print job.
require_relative "comprobante_cierre_pdf"

class MesaCashBrowser < ClosingSlipPrint
  def verify
    db=Database.new(@dbfile)
    manager=Store.new(db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
    article=manager.write("catalogo/alta",SecureRandom.uuid,{"title"=>"Cuaderno del bosque","author"=>"Autor de ensayo","code"=>"CJ-701","price"=>12000}).fetch("id")
    manager.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reason"=>"Ensayo","reference"=>"CJ-FICTICIA","lines"=>[{"book"=>article,"quantity"=>1}]})
    @web.viewport(390,844)
    @web.go(@origin+"/app/caja")
    @web.until_js("acceso individual de caja","return document.querySelector('#token') && !document.querySelector('#token').disabled && !document.querySelector('#sidebar')")
    @web.type("#token",@cash+ENTER)
    @web.until_js("puesto de caja individual","return !document.querySelector('#workspace').hidden && document.querySelector('#cashIdentity').textContent==='Caja ficticia'")
    assert(@web.js("return !!document.querySelector('#cashPractice').getClientRects().length && document.querySelector('#cashPractice').textContent==='Caja de práctica'"),"el puesto indica que está en modo de práctica")
    @web.type("#cash","100"+ENTER)
    @web.until_js("turno abierto","return !document.querySelector('#checkout').hidden && document.activeElement.id==='q'")
    @web.click("#registerTools summary");@web.click("#refundMenu summary")
    assert(@web.js("return !document.querySelector('#refundOrigin').getClientRects().length && !!document.querySelector('#refundLookup').getClientRects().length"),"sólo se ofrece el ticket actual cuando no hay archivo de devoluciones")
    @web.click("#registerTools summary")
    assert(@web.js(<<~'JS'),"una sola entrada a apartados, instrucciones de escaneo y cobro inactivo")
      return document.querySelector('#backToMesa').hidden && !document.querySelector('.cash-mast').textContent.includes('Punto de venta') &&
        document.querySelectorAll('a[href="/app/apartados"]').length===1 && document.querySelector('#cart').childElementCount===0 &&
        !document.querySelector('.cart-heading').getClientRects().length && !document.querySelector('#change').textContent &&
        document.querySelector('#charge').disabled && document.querySelector('label[for=q]').textContent.includes('F2');
    JS
    @web.type("#q","Cuaderno del bosque")
    @web.until_js("sugerencia del artículo en caja","return !!document.querySelector('.mac-product:not([hidden]) [role=option]')")
    @web.press("ArrowDown","ArrowDown",40);@web.press("Enter","Enter",13,"\r")
    @web.until_js("último ejemplar en el carrito","return document.querySelector('#itemCount').textContent==='1 ejemplar' && document.querySelector('#cart').textContent.includes('Último ejemplar')")
    @web.type("#q","consulta en preparación")
    @web.click("#menu-open")
    @web.until_js("apartados disponible en el menú abierto de caja",<<~'JS')
      const drawer=document.querySelector('#nav-drawer'),link=drawer.querySelector("a[href='/app/apartados']");
      return drawer.open && drawer.contains(document.activeElement) && link && link.getClientRects().length>0;
    JS
    @web.click("#nav-drawer a[href='/app/apartados']")
    @web.until_js("apartados en la sesión individual del ERP","return location.pathname==='/app/apartados' && document.querySelector('#signin')?.hidden && !!document.querySelector('.mo-board')")
    @web.go(@origin+"/app/caja")
    @web.until_js("carrito recuperado después de volver del ERP","return !document.querySelector('#checkout')?.hidden && document.querySelector('#itemCount')?.textContent==='1 ejemplar' && document.querySelector('#cashIdentity')?.textContent.includes('Caja ficticia')")
    assert(@web.js("return document.querySelector('#q').value==='consulta en preparación'"),"se conserva la lectura del mismo turno al volver al punto de venta")
    @web.click("#modeSplit");@web.type("#card","70");@web.type("#saleSlipReference","VTA-0070");@web.type("#tendered","100")
    @web.until_js("cambio en pago mixto","return !document.querySelector('#charge').disabled && document.querySelector('#change').textContent.includes('50.00')")
    @web.until_js("tipografía local del puesto", <<~'JS')
      const faces=[...document.fonts].filter(f=>f.status==='loaded').map(f=>f.family.replaceAll('"',''));
      const loaded=performance.getEntriesByType('resource').map(r=>r.name);
      return ['Montserrat','Libre Baskerville','Source Code Pro'].every(f=>faces.includes(f)) &&
        ['montserrat','libre-baskerville','source-code-pro'].every(f=>loaded.includes(location.origin+'/fonts/'+f+'.woff2'));
    JS
    [1024,1280].each do |width|
      @web.viewport(width,900)
      assert(@web.js(<<~'JS'),"carrito y cobro sin desplazamiento horizontal a #{width} px")
        const q=s=>document.querySelector(s), fits=e=>e.scrollWidth<=e.clientWidth+1;
        const sidebar=q('#section-bar').getBoundingClientRect(), cart=q('#cart').getBoundingClientRect();
        const pay=q('.payment').getBoundingClientRect(), amount=q('.line-amount').getBoundingClientRect();
        return sidebar.width>0 && cart.left>=sidebar.right && cart.right<=pay.left && amount.right<=cart.right+1 &&
          pay.right<=innerWidth && [document.documentElement,q('#cart'),q('#checkout'),q('.basket'),q('.payment')].every(fits);
      JS
    end
    @web.viewport(1440,1100)
    @web.shot(File.join(@output,"mesa-caja.png"))
    @web.viewport(390,844)
    assert(@web.js("const r=document.querySelector('.basket').getBoundingClientRect(),p=document.querySelector('.payment').getBoundingClientRect();return document.documentElement.scrollWidth<=innerWidth && p.top>=r.bottom"),"caja legible y sin desbordamiento a 390 px")
    @web.shot(File.join(@output,"mesa-caja-movil.png"));@web.viewport(1440,1100)
    @web.press("F4","F4",115);@web.until_js("confirmación de cobro con teclado","return document.activeElement.id==='charge'")
    @web.type("#charge",ENTER,clear:false)
    @web.until_js("venta registrada","return !document.querySelector('#ticket').hidden && document.querySelector('#itemCount').textContent==='0 ejemplares' && !document.querySelector('#checkout').hidden")
    @web.click("#shiftMenu summary");@web.type("#cash","150");@web.click("#terminalCompare");@web.type("#terminalTotal","70");@web.click("#shiftButton")
    @web.until_js("cierre mostrado junto al ticket","return !document.querySelector('#ticket').hidden && !document.querySelector('#closingSlip').hidden && document.querySelector('#turn').textContent==='Turno cerrado'")
    ticket=rendered_pdf("ticket","print","sale","mesa-ticket-80mm.pdf")
    slip=rendered_pdf("closingSlip","printClosingSlip","close","mesa-cierre-80mm.pdf")
    assert([ticket,slip].all?{|body|body.lines.include?("CAJA DE PRÁCTICA\n")},"ambos impresos se distinguen de una operación real")
    assert(ticket.include?("Cuaderno del bosque") && ticket.include?("VTA-0070") && ["Efectivo recibido $100.00","Cambio $50.00"].all?{|s|ticket.include?(s)} && !slip.include?("VTA-0070") && slip.include?("Total de la terminal $70.00"),"impresos con sus datos correspondientes")
    events=db.one("SELECT (SELECT COUNT(*) FROM sales) AS sales,(SELECT CAST(SUM(amount) AS BIGINT) FROM payments) AS paid,(SELECT quantity FROM stock WHERE book=?) AS stock",article)
    assert(events["sales"]==1 && events["paid"]==12000 && events["stock"]==0,"una venta con su pago y salida de inventario")
    @web.click("#logout")
    @web.until_js("salida al ERP","return location.pathname==='/app/inicio' && document.querySelector('#signin') && !document.querySelector('#signin').hidden")
    @web.type("#key",@manager+ENTER);@web.until_js("acceso de gerencia","return !document.querySelector('#tools').hidden && !!document.querySelector('#cash-link')?.getClientRects().length")
    @web.click("#cash-link")
    @web.until_js("gerencia entra desde el ERP con su propio puesto","return location.pathname==='/app/caja' && document.querySelector('#cashIdentity')?.textContent.includes('Gerencia ficticia') && !document.querySelector('#workspace')?.hidden && document.querySelector('#closingSlip').hidden")
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-mesa-punto-de-venta-") do |tmp|
    output=ENV.fetch("ANAQUEL_PANEL_CAPTURAS",tmp)
    stat=File.stat(output);raise "Indique una carpeta privada propia" unless stat.directory? && stat.uid==Process.uid && (stat.mode&0077).zero?
    MesaCashBrowser.new(tmp,output).run do |suite,version|
      suite.verify
      puts "Caja independiente, sesión y carrito, dos cobros parciales, un ticket, cierre, PDFs de 80 mm y diseño móvil verificados en "+version
    end
  end
end
