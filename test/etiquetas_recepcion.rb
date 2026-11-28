require_relative "etiquetas_pdf"

class ReceiptLabelCheck < BrowserRehearsal
  def run_check
    @web.extend(LabelPopup)
    db=Database.new(@dbfile)
    location="Sala de ensayo"
    store=Store.new(db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>location})
    post=->(path,body){store.write(path,SecureRandom.uuid,body)}
    a=post.call("catalogo/alta",{"code"=>"LIB-1","title"=>"A · Libro","isbn"=>"9780000000002","price"=>12500}).fetch("id")
    b=post.call("catalogo/alta",{"code"=>"AB","title"=>"B · Cuaderno","price"=>1500}).fetch("id")
    receipt=post.call("inventario/documentos",{"kind"=>"recepcion","reason"=>"Prueba","reference"=>"R-1","lines"=>[{"book"=>a,"quantity"=>2},{"book"=>b,"quantity"=>1}]}).fetch("id")
    ret=post.call("inventario/documentos",{"kind"=>"devolucion_proveedor","reason"=>"Prueba","reference"=>"D-1","lines"=>[{"book"=>a,"quantity"=>1}]}).fetch("id")
    batch=store.receipt_labels(receipt)
    assert(batch["total"]==3 && batch["articulos"].map{|r|r["cantidad"]}==[2,1],"sólo las unidades de la recepción")
    [[store,ret,Invalid],["almacen","otra",Invalid],["caja",location,Forbidden]].each do |actor,status,error|
      other=actor==store ? actor : Store.new(db,{"role"=>actor,"operator"=>"Ensayo","location"=>status})
      begin
        other.receipt_labels(actor==store ? ret : receipt)
        raise "Acceso inesperado a etiquetas"
      rescue error
      end
    end
    @web.go(@origin+"/app/inventario?q=AB")
    @web.until_js("acceso individual","return !!document.querySelector('#key')?.getClientRects().length")
    @web.type("#key",@manager+ENTER)
    @web.until_js("producto en inventario","return !!document.querySelector('.mi-book')")
    @web.click(".mi-book")
    @web.until_js("movimiento recibido","return !!document.querySelector('[data-inv=journal] button')")
    @web.click("[data-inv=journal] button")
    @web.until_js("reimpresión de la recepción","return !!document.querySelector('[data-receipt-labels]')")
    @web.js("const open=window.open.bind(window);window.open=(...args)=>{const w=open(...args);w.print=()=>w.__printCount=(w.__printCount||0)+1;return w}")
    known=@web.command("Target.getTargets").fetch("targetInfos").map{|t|t["targetId"]}
    @web.click("[data-receipt-labels]")
    @web.with_popup(known) do
      @web.until_js("impresión automática y un código por unidad","return window.__printCount===1 && [...document.querySelectorAll('.readable')].map(n=>n.textContent).join(',')==='9780000000002,9780000000002,AB'")
      all=Base64.strict_decode64(@web.command("Page.printToPDF",{preferCSSPageSize:true}).fetch("data"))
      raise "Etiquetas sin paginar por unidad" unless all.scan(%r{/Type\s*/Page\b}).size==3
      [[1,LabelRehearsal::EAN,11,7,22.5],[3,LabelRehearsal::CODE_B,10,10,15.5]].each do |page,bits,before,after,height|
        pdf=Base64.strict_decode64(@web.command("Page.printToPDF",{preferCSSPageSize:true,pageRanges:page.to_s}).fetch("data"))
        PDFPixels.verify(pdf,bits,before,after,height)
      end
    end
    assert(store.receipt_labels(receipt)==batch && db.one("SELECT quantity FROM stock WHERE book=? AND location=?",a,location)["quantity"]==1,"reimprimir conserva la existencia")
    puts "Recepción de tres unidades, impresión automática, reimpresión por folio, tres páginas físicas, EAN-13 y Code 128 verificados a 600 dpi."
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-etiquetas-recepcion-"){|d|ReceiptLabelCheck.new(d,d).run{|suite,_|suite.run_check}}
end
