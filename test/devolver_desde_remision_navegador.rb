require_relative "pedidos_proveedor_navegador"
require_relative "inventory_file_reader"

class ReceiptReturnBrowser < SupplierOrdersBrowser
  def write(path,body)
    @store.write(path,SecureRandom.uuid,body)
  end

  def book(code)
    write("catalogo/alta",{"code"=>code,"title"=>"Artículo "+code,"price"=>2000}).fetch("id")
  end

  def receipt(order,ref,lines)
    write("compras/recepciones",{"purchase_order"=>order,"reference"=>ref,"lines"=>lines}).fetch("documento")
  end

  def url(id,doc=nil,open=false)
    @origin+"/app/pedidos-proveedor?id="+id+(doc ? "&recepcion="+doc : "")+(open ? "&devolver=1" : "")
  end

  def scan(code)
    @web.type("[data-order-scan]",code+ENTER)
  end

  def hold_scan_lookup
    @web.js(<<~'JS')
      const original=window.fetch;
      window.fetch=async function(url){
        const res=await original.apply(this,arguments);
        if(new URL(url,location.href).pathname==='/api/v1/inventario/escanear'){
          window.scanHeld=true;
          await new Promise(()=>{});
        }
        return res;
      };
    JS
  end

  def recover_scans_on_receipt(order,target,sibling)
    hold_scan_lookup
    scan("Z-COMUN")
    @web.until_js("consulta del primer ejemplar aún pendiente","return window.scanHeld")
    scan("Z-COMUN")
    assert(@web.js("return document.querySelector('[data-order-review]').disabled && !document.querySelector('.sp-return-qty')"),
      "se recibieron dos lecturas antes de resolver la primera")
    @web.go(url(order,sibling,true))
    @web.until_js("la segunda remisión no hereda lecturas en cola",
      "return document.querySelector('[data-order-scan]')?.offsetWidth>0 && !document.querySelector('.sp-return-qty')")
    # Drop the first lookup on reopening. Staff can retry that saved reading from its error.
    hook=@web.emulate("Page.addScriptToEvaluateOnNewDocument",{source:<<~'JS'})
      const scanFetch=window.fetch;
      let failOnce=true;
      window.fetch=function(url){
        if(failOnce && new URL(url,location.href).pathname==='/api/v1/inventario/escanear'){
          failOnce=false;
          return Promise.reject(new TypeError("Lectura sin conexión"));
        }
        return scanFetch.apply(this,arguments);
      };
    JS
    @web.go(url(order,target,true))
    sees("Reintentar lectura",".sp-issues")
    assert(@web.js("return document.querySelector('[data-order-review]').disabled"),"una lectura sin resolver impide confirmar la devolución")
    click_text(".sp-issues","Reintentar lectura")
    @web.emulate("Page.removeScriptToEvaluateOnNewDocument",{identifier:hook.fetch("identifier")})
    @web.until_js("dos lecturas pendientes recuperadas una vez en la remisión de origen",<<~'JS')
      const qty=document.querySelector('.sp-return-qty');
      return qty?.value==='2' && qty.max==='2' && !document.querySelector('[data-order-review]').disabled;
    JS
    @web.emulate("Page.reload",{})
    @web.until_js("el borrador recargado conserva exactamente las dos unidades","return document.querySelector('.sp-return-qty')?.value==='2' && !document.querySelector('[data-order-review]').disabled")
  end

  def manual_order
    # The chosen title sorts onto page two. A second shipment shares it and has a different title of its own.
    many=50.times.map{|i|{"book"=>book(format("A-%02d",i)),"quantity"=>1}}
    common=book("Z-COMUN");other=book("B-OTRA")
    draft=write("compras/borradores",{"lines"=>many+[{"book"=>common,"quantity"=>6},{"book"=>other,"quantity"=>3}]})
    order=write("compras/pedidos",{"draft"=>draft["id"],"supplier"=>"Proveedor de prueba"}).fetch("id")
    target=receipt(order,"000231",many+[{"book"=>common,"quantity"=>2}])
    sibling=receipt(order,"000232",[{"book"=>common,"quantity"=>4},{"book"=>other,"quantity"=>3}])
    @web.go(url(order));@web.type("#key",@warehouse+ENTER)
    @web.until_js("dos remisiones manuales desde el pedido","return document.querySelectorAll('[data-receipt-link]').length===2")
    @web.click("[data-receipt-link='"+target+"']")
    @web.until_js("51 artículos de todas las páginas","const p=document.querySelector('[data-order-receipt]');return p?.querySelectorAll('[data-receipt-items] tbody tr').length===51")
    @web.click("[data-receipt-items] th:nth-child(2) button")
    @web.click("[data-receipt-items] th:nth-child(2) button")
    assert(@web.js("const table=document.querySelector('[data-receipt-items]');return table.tHead.rows[0].cells[1].getAttribute('aria-sort')==='descending'&&table.tBodies[0].rows[0].cells[0].querySelector('a').href.endsWith(arguments[0])",common),"orden por cantidad sobre las dos páginas y enlace a la ficha")
    @web.click("[data-return-this-receipt]")
    assert(@web.js("return document.querySelector('[data-order-pick]').options.length===52 && ![...document.querySelector('[data-order-pick]').options].some(o=>o.value===arguments[0])",other),"solamente saldos de esta remisión")
    @web.type("[data-order-search]","COMUN")
    @web.until_js("búsqueda del artículo de la segunda página","return document.querySelector('.mac-product:not([hidden]) [role=option]')?.textContent.includes('Z-COMUN')")
    @web.press("ArrowDown","ArrowDown",40);@web.press("Enter","Enter",13,"\r")
    @web.until_js("una unidad seleccionada","return document.querySelector('.sp-return-qty')?.value==='1'")
    scan("B-OTRA")
    sees("no tiene unidades devolvibles en esta remisión",".sp-issues");click_text(".sp-issues","Descartar lectura")
    click_text(".sp-return-lines","Quitar")
    recover_scans_on_receipt(order,target,sibling)
    @web.type("[data-order-reference]","DEV-231");@web.type("[data-order-reason]","Revisión de ejemplares")
    @web.go(url(order,sibling,true))
    @web.until_js("otra remisión con un borrador independiente","const p=document.querySelector('[data-order-reference]');return p?.value===''&&!document.querySelector('.sp-return-qty')")
    @web.go(url(order,target,true))
    @web.viewport(390,844)
    @web.until_js("cantidades y referencia conservadas","return document.querySelector('[data-order-reference]')?.value==='DEV-231' && document.querySelector('.sp-return-qty')?.value==='2'")
    @web.click("[data-order-review]")
    sees("000231",".sp-review");assert(@web.js("return document.documentElement.scrollWidth<=innerWidth"),"confirmación cabe en móvil")
    interrupt_first_reply
    @web.click("[data-order-confirm]")
    @web.until_js("primera respuesta perdida tras confirmar","return document.querySelector('[data-order-confirm]')?.textContent.includes('Recuperar')")
    assert(@web.js(<<~'JS',target),"la recuperación puede continuar desde la operación enviada si el borrador está dañado")
      const key=Object.keys(sessionStorage).find(k=>k.startsWith('anaquel/pedido-proveedor/')&&k.endsWith('/'+arguments[0]));
      if(!key || !JSON.parse(sessionStorage.getItem(key)).submitted)return false;
      sessionStorage.setItem(key,'{');return true;
    JS
    @web.go(url(order,sibling,true))
    @web.until_js("operación de otra remisión sigue separada","const a=[...document.querySelectorAll('.sp-stage a')].find(n=>n.textContent.includes('pendiente'));return a?.href.includes(arguments[0])&&!document.querySelector('[data-order-confirm]')",target)
    @web.go(url(order,target,true));sees("Recuperar la devolución",".sp-review")
    @web.click("[data-order-confirm]");sees("Devolución registrada",".sp-proof")
    attempts=@web.js("return JSON.parse(sessionStorage.getItem('test/devolucion-intentos'))")
    assert(attempts.size==2 && attempts.uniq.size==1,"reintento con la misma clave, cuerpo y resultado")
    data=JSON.parse(attempts.first.fetch("body"))
    assert(data["recepcion_origen"]==target && data["partidas"]==[{"articulo"=>common,"cantidad"=>2,"documento_origen"=>target}],"ambas restricciones enviadas sin asignación alternativa")
    doc=attempts.first.fetch("document")
    assert(@db.rows("SELECT receipt,book,quantity FROM supplier_order_return_lines WHERE document=?",doc)==[{"receipt"=>target,"book"=>common,"quantity"=>2}],"una partida devuelta de la remisión elegida")
    assert(@db.rows("SELECT delta FROM movements WHERE source_id=?",doc)==[{"delta"=>-2}] && @store.supplier_receipt_detail(order,sibling)["unidades_devueltas"]==0,"una salida y ningún cargo a la segunda remisión")
    @web.emulate("Page.reload",{})
    @web.until_js("reimpresión tras recargar sin consultar el pedido completo",<<~'JS',order,doc)
      const h=document.querySelector('[data-receipt-returns]'),row=h?.querySelector('tbody tr');
      return row?.cells[0].textContent==='DEV-231'&&row.cells[2].textContent==='2'&&
        row.querySelector('[data-supplier-dispatch]')?.dataset.supplierDispatch===arguments[1]&&
        !document.querySelector('.sp-facts')&&!document.querySelector('.sp-stage').textContent.includes('000232')&&
        !performance.getEntriesByType('resource').some(r=>new URL(r.name).pathname==='/api/v1/proveedores/pedidos/'+arguments[0]);
    JS
    @web.click("[data-receipt-returns] [data-supplier-dispatch]")
    @web.until_js("el comprobante de la remisión contiene las dos unidades devueltas","const p=document.querySelector('[data-dispatch-paper]');return p?.textContent.includes('000231')&&p.textContent.includes('DEV-231')&&!p.textContent.includes('000232')")
    @web.click("[data-dispatch-close]")
    @web.go(url(order,SecureRandom.uuid,true))
    @web.until_js("remisión ajena impide iniciar la salida","return document.querySelector('.sp-stage')?.textContent.includes('no está disponible')&&!document.querySelector('[data-order-scan]')")
  end

  def exhausted_receipt
    code="REC-AGOTADA"
    item=book(code)
    lines=[{"book"=>item,"quantity"=>2}]
    draft=write("compras/borradores",{"lines"=>lines})
    order=write("compras/pedidos",{"draft"=>draft["id"],"supplier"=>"Proveedor de ensayo"}).fetch("id")
    target=receipt(order,"000808",lines)
    @web.go(url(order,target,true))
    @web.until_js("remisión abierta para devolver","return !!document.querySelector('[data-order-scan]')?.offsetWidth")
    scan(code)
    @web.until_js("primer ejemplar en el borrador","return document.querySelector('.sp-return-qty')?.value==='1'")
    hold_scan_lookup
    scan(code)
    @web.until_js("segunda lectura pendiente","return window.scanHeld")
    @web.go(url(order))
    doc=write("proveedores/pedidos/devolver",{"id"=>order,"recepcion_origen"=>target,"referencia"=>"DEV-808-OTRA","motivo"=>"Salida de otro puesto",
      "partidas"=>[{"articulo"=>item,"cantidad"=>2,"documento_origen"=>target}]}).fetch("documento")

    @web.go(url(order,target,true))
    sees("no tiene unidades devolvibles en esta remisión",".sp-issues")
    assert(@web.js("const q=document.querySelector('.sp-return-qty');return q?.value==='1' && q.max==='0' && document.querySelector('[data-order-review]').disabled"),
      "se muestran la cantidad anterior y el nuevo saldo cero")
    click_text(".sp-issues","Descartar lectura")
    click_text(".sp-return-lines","Quitar")
    @web.emulate("Page.reload",{})
    sees("Esta remisión ya no tiene unidades devolvibles.",".sp-stage")
    assert(@web.js("return !document.querySelector('[data-order-review]')"),"el borrador descartado se conserva vacío")
    assert(@store.supplier_order_detail(order).fetch("devoluciones").map{|r|r.fetch("id")}==[doc] &&
      @db.rows("SELECT delta FROM movements WHERE source_id=?",doc)==[{"delta"=>-2}],"una sola salida realizada por el otro puesto")
  end

  def mixed_file
    code="MIX-FICHA";item=book(code)
    xlsx=SupplierFileFixture.xlsx([%w[Código Descripción Cantidad],[code,"Artículo combinado",2],[code,"Artículo combinado",3]])
    draft=@store.preview_supplier_import({"nombre"=>"dos-acuerdos.xlsx","tipo"=>"recepcion","contenido"=>Base64.strict_encode64(xlsx)})
    lines=draft.fetch("filas").map.with_index{|r,i|r.slice("book","linea","cantidad").merge("verificada"=>true,"modalidad"=>i.zero? ? "en_firme" : "consignacion")}
    lines.last["importe_proveedor_unitario"]=1400
    source=write("inventario/importaciones/confirmar",draft.slice("id","revision").merge("proveedor"=>"Proveedor de prueba","referencia"=>"000511","modalidad"=>"mixta","filas"=>lines))
    doc=source.fetch("documento");@web.viewport(1280,844);@web.go(url(source["id"],doc,true))
    @web.until_js("acceso de la recepción independiente","return !!document.querySelector('[data-order-scan]')?.offsetWidth")
    scan(code);@web.until_js("ambas modalidades exigen origen explícito","return document.querySelector('[data-return-receipt]')?.options.length===3 && document.querySelector('[data-order-review]').disabled")
    choose_receipt(0,doc+":"+lines.first.fetch("linea").to_s)
    @web.click("[data-add-receipt]");choose_receipt(1,doc+":"+lines.last.fetch("linea").to_s)
    @web.type("tr[data-order-book]:last-child .sp-return-qty","2")
    @web.type("[data-order-reference]","DEV-511");@web.type("[data-order-reason]","Dos modalidades")
    @web.click("[data-order-review]");sees("Consignación",".sp-review");sees("En firme",".sp-review")
    @web.click("[data-order-confirm]");sees("Devolución registrada",".sp-proof")
    result=@store.supplier_order_detail(source["id"]).fetch("devoluciones").first.fetch("id")
    actual=@db.rows("SELECT receipt,book,source_line,quantity FROM supplier_order_return_lines WHERE document=? ORDER BY source_line",result)
    assert(actual.map{|r|r.values_at("receipt","book","source_line","quantity")}==[[doc,item,lines.first["linea"],1],[doc,item,lines.last["linea"],2]],"dos modalidades conservan línea real de archivo")
  end

  def exercise
    @db=Database.new(@dbfile);@store=Store.new(@db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    manual_order;exhausted_receipt;mixed_file
    puts "Remisión elegida en Chromium: 51 artículos en dos páginas, dos lecturas recuperadas tras cambiar de remisión y reintentar una consulta, borradores aislados, una salida para las dos unidades; archivo independiente con dos modalidades. 390 y 1280 px."
  ensure
    @db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  Dir.mktmpdir("anaquel-devolver-remision-"){|d|ReceiptReturnBrowser.new(d,d).run{|suite,_|suite.exercise}}
end
