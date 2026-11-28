require "base64"
require_relative "mesa_operaciones_navegador"
require_relative "penguin_pdf"

class SupplierOrdersBrowser < MesaOperationCheck
  def initialize(*args)
    super
    @warehouse=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@warehouse)]={role:"almacen",operator:"Almacén ficticio",location:"Sala de ensayo"}
    @account=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@account)]={role:"contabilidad",operator:"Contabilidad ficticia",location:"Sala de ensayo"}
  end
  def seed(db)
    service=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    create=->(path,body){service.write(path,SecureRandom.uuid,body)}
    books=%w[PED-A PED-B].map{|code|create.call("catalogo/alta",{"code"=>code,"title"=>"Producto "+code,"price"=>1250})["id"]}
    requests=%w[Azul Verde].map do |supplier|
      ordered=[{"book"=>books.first,"quantity"=>10}]
      ordered << {"book"=>books.last,"quantity"=>2} if supplier=="Verde"
      draft=create.call("compras/borradores",{"lines"=>ordered})
      order=create.call("compras/pedidos",{"draft"=>draft.fetch("id"),"supplier"=>"Proveedor "+supplier})
      receipts=supplier=="Azul" ? [[3],[2],[3]] : [[4,2]]
      receipts.each_with_index do |quantities,index|
        lines=quantities.each_with_index.map{|quantity,i|{"book"=>books.fetch(i),"quantity"=>quantity}}
        create.call("compras/recepciones",{"purchase_order"=>order.fetch("id"),"reference"=>supplier+"-"+(index+1).to_s,"lines"=>lines})
      end
      order.fetch("id")
    end
    pdf=service.preview_supplier_import({"tipo"=>"recepcion","nombre"=>"documento-sintetico.pdf","contenido"=>Base64.strict_encode64(SupplierLayoutCheck.pdf)})
    [books,requests,pdf,service]
  end
  def choose_receipt(index,document)
    @web.until_js("remisión disponible",<<~'JS',index,document)
      const selects=document.querySelectorAll('tr[data-order-book] [data-return-receipt]');
      const select=selects[arguments[0]];
      if (!select || ![...select.options].some(o=>o.value===arguments[1])) return false;
      select.value=arguments[1];select.dispatchEvent(new Event('change',{bubbles:true}));return true;
    JS
  end
  def check_review
    rows=@web.js("return [...document.querySelectorAll('.sp-review li')].map(e=>e.innerText)")
    assert(rows.length==2 && [["Azul-1",1],["Azul-3",2]].all?{|ref,n|rows.any?{|r|r.include?("Producto PED-A") && r.include?(ref) && r.match?(/\b#{n} unidad/)}},
      "confirmación identifica el título, la remisión y la cantidad de ambas partidas")
  end
  def reopen_sources(document)
    @web.click("[data-return-sources='"+document+"']")
    sees("Recepciones de la devolución","#sp-return-sources")
    @web.until_js("las remisiones y unidades coinciden con las partidas guardadas",<<~'JS',document)
      const panel=document.querySelector('#sp-return-sources');
      if (!panel.innerText.includes(arguments[0]) || !panel.innerText.includes('DEV-PED-1'))return false;
      const rows=[...panel.querySelectorAll('tbody tr')].map(tr=>[...tr.cells].map(td=>td.innerText.trim()));
      return rows.length===2 && [['Azul-1','1'],['Azul-3','2']].every(([ref,n])=>
        rows.some(([title,receipt,qty])=>title.includes('Producto PED-A') && receipt===ref && qty===n));
    JS
    click_text("#sp-return-sources","Cerrar detalle")
  end
  def interrupt_first_reply
    script=<<~'JS'
      const original=window.fetch.bind(window);
      window.fetch=async(input,opts)=>{
        const response=await original(input,opts);
        if(new URL(input,location.origin).pathname!=='/api/v1/proveedores/pedidos/devolver' || opts?.method!=='POST')return response;
        const attempts=JSON.parse(sessionStorage.getItem('test/devolucion-intentos')||'[]');
        const reply=await response.clone().json();
        attempts.push({status:response.status,document:reply.documento,key:new Headers(opts.headers).get('Idempotency-Key'),body:opts.body});
        sessionStorage.setItem('test/devolucion-intentos',JSON.stringify(attempts));
        if(response.ok && attempts.length===1)throw new TypeError('Respuesta perdida después de registrar la salida.');
        return response;
      };
    JS
    @web.command("Page.addScriptToEvaluateOnNewDocument",{source:script})
    @web.js(script)
  end
  def check_movement(db,books,orders,sources,svc)
    posted=svc.supplier_order_detail(orders.first)
    assert(posted.fetch("devoluciones").size==1,"una sola devolución para el pedido")
    id=posted.fetch("devoluciones").first.fetch("id")
    stored=db.rows("SELECT receipt,book,quantity FROM supplier_order_return_lines WHERE document=? ORDER BY receipt",id)
    assert(stored.map{|r|[r["receipt"],r["book"],r["quantity"].to_i]}.sort==
      [[sources.fetch("Azul-1"),books.first,1],[sources.fetch("Azul-3"),books.first,2]].sort,"partidas aplicadas a las dos remisiones indicadas")
    balances=db.rows("SELECT book,quantity FROM stock WHERE location=?","Sala de ensayo").map{|r|[r["book"],r["quantity"].to_i]}.to_h
    assert(balances=={books.first=>9,books.last=>2},"existencias finales de ambos títulos")
    deltas=db.rows("SELECT book,delta FROM movements WHERE source_id=?",id)
    assert(deltas.map{|r|[r["book"],r["delta"].to_i]}==[[books.first,-3]],"el diario registra una sola salida de tres unidades ligada al folio")
    audits=db.rows("SELECT operator FROM audit_events WHERE action=?", "proveedores/pedidos/devolver")
    assert(audits.map{|row|row["operator"]}==["Almacén ficticio"],"una sola confirmación atribuida a almacén")
    line=posted.fetch("partidas").find{|r|r["articulo"]==books.first}
    returned=line.fetch("recepciones").map{|r|[r["referencia"],r["devueltas"].to_i]}.to_h
    assert(returned=={"Azul-1"=>1,"Azul-2"=>0,"Azul-3"=>2} && line.values_at("recibidas","devueltas","devolvibles").map(&:to_i)==[8,3,5],"la remisión intermedia conserva todas sus unidades")
    other=svc.supplier_order_detail(orders.last)
    assert(other.fetch("devoluciones").empty? && other.fetch("partidas").all?{|r|r["devueltas"].to_i==0},"el otro pedido conserva íntegros ambos títulos")
  end
  def change_account(key)
    @web.click("#account");@web.click("#signout")
    @web.until_js("formulario de acceso","return document.querySelector('#key')?.getClientRects().length>0")
    @web.type("#key",key+ENTER)
  end

  def recover_split_scans(db,book,orders,sources,service)
    draft_url=@web.js("return location.href")
    @web.js(<<~'JS')
      document.querySelectorAll('[data-scan-target]')[1].click();
      const original=window.fetch.bind(window);
      window.fetch=async (url,options)=>{
        const response=await original(url,options);
        if(new URL(url,location.origin).pathname==='/api/v1/inventario/escanear'){
          window.lookupHeld=true;
          await new Promise(()=>{});
        }
        return response;
      };
    JS
    @web.type("[data-order-scan]","PED-A"+ENTER)
    @web.until_js("primera lectura pendiente de respuesta","return window.lookupHeld===true")
    @web.type("[data-order-scan]","PED-A"+ENTER)
    assert(@web.js("return !document.querySelector('[data-order-scan]').value && document.querySelector('[data-order-review]').disabled"),"segunda lectura recibida mientras se consulta la primera")
    @web.go(@origin+"/app/pedidos-proveedor?id="+orders.last)
    sees("Proveedor Verde",".sp-stage")
    @web.until_js("el segundo pedido abre sin lecturas del primero","return document.querySelector('[data-order-review]') && !document.querySelector('tr[data-order-book]') && !document.querySelector('.sp-issues h3')")
    change_account(@manager)
    sees("Proveedor Verde",".sp-stage")
    @web.go(draft_url)
    sees("Proveedor Azul",".sp-stage")
    @web.until_js("gerencia abre el mismo pedido con un borrador propio vacío","return document.querySelector('[data-order-review]') && !document.querySelector('tr[data-order-book]') && !document.querySelector('.sp-issues h3')")
    @web.command("Page.addScriptToEvaluateOnNewDocument",{source:<<~'JS'})
      const fetchForRetry=window.fetch.bind(window);
      window.fetch=(input,options)=>{
        const url=new URL(input,location.origin);
        if(url.pathname==='/api/v1/inventario/escanear' && url.searchParams.get('codigo')==='PED-A' && !sessionStorage.getItem('test/fallo-lectura')){
          sessionStorage.setItem('test/fallo-lectura','1');
          return Promise.reject(new TypeError('Interrupción temporal de consulta'));
        }
        return fetchForRetry(input,options);
      };
    JS
    change_account(@warehouse)
    @web.until_js("una lectura recuperada se puede reintentar","return [...document.querySelectorAll('.sp-issue button')].some(b=>b.textContent==='Reintentar lectura'&&!b.disabled)")
    assert(@web.js(<<~'JS'),"la remisión elegida se conserva mientras falta confirmar la lectura")
      const rows=[...document.querySelectorAll('tr[data-order-book]')];
      const target=rows[0].querySelector('[data-scan-target]');
      target.click();
      return rows.length===2 && rows.every(r=>[...r.querySelectorAll('select,input,button')].every(c=>c.disabled))
        && !target.checked && rows[1].querySelector('[data-scan-target]').checked
        && document.querySelector('[data-order-review]').disabled;
    JS
    click_text(".sp-issues","Reintentar lectura")
    @web.until_js("las dos lecturas interrumpidas se recuperan en la remisión elegida",<<~'JS',sources.fetch("Azul-1"),sources.fetch("Azul-3"))
      const rows=[...document.querySelectorAll('tr[data-order-book]')];
      return rows.length===2 && rows.every((r,i)=>r.querySelector('[data-return-receipt]').value===arguments[i]
        && r.querySelector('.sp-return-qty').value===String(i+1) && r.querySelector('[data-scan-target]').checked===(i===1))
        && !document.querySelector('[data-order-review]').disabled;
    JS
    @web.emulate("Page.reload",{})
    @web.until_js("la segunda apertura no vuelve a añadir las lecturas","return [...document.querySelectorAll('.sp-return-qty')].map(e=>e.value).join(',')==='1,2' && !document.querySelector('[data-order-review]').disabled")
    balances=db.one("SELECT quantity FROM stock WHERE book=? AND location=?",book,"Sala de ensayo")
    receipts=service.supplier_order_detail(orders.first).fetch("partidas").find{|r|r["articulo"]==book}.fetch("recepciones")
    assert(balances.fetch("quantity")==12 && receipts.all?{|r|r.fetch("devueltas")==0},"las lecturas recuperadas sólo modifican el borrador hasta confirmar")
  end

  def verify_product_scanner(db,books)
    isbn="9786076411100"
    db.rows("UPDATE books SET isbn=? WHERE id=?",isbn,books.first)
    db.rows("UPDATE books SET isbn=? WHERE id=?","9780131103627",books.last)
    db.rows("INSERT INTO book_aliases(book,kind,value) VALUES(?,'codigo',?),(?,'codigo',?)",books.last,isbn,books.first,"ALIAS-ENSAYO")
    input="[data-order-product]"
    [["PED-B",books.last,1],["0-13-110362-8",books.last,1],["ALIAS-ENSAYO",books.first,2]].each do |code,id,count|
      @web.type(input,code+ENTER)
      @web.until_js("escaneo directo de código o alias",<<~'JS',id,count)
        return new URL(location).searchParams.get('articulo')===arguments[0] &&
          document.querySelectorAll('.sp-table tbody tr').length===arguments[1];
      JS
      @web.click("[data-clear-order-product]")
    end
    @web.type(input,isbn+ENTER)
    @web.until_js("un ISBN compartido requiere elegir edición",<<~'JS')
      const rows=[...document.querySelectorAll('.mac-product:not([hidden]) [role=option]')];
      return rows.length===2 && rows.some(r=>r.textContent.includes('PED-B')) &&
        rows.some(r=>r.textContent.includes('PED-A')) && !new URL(location).searchParams.has('articulo');
    JS
    @web.type(input,"Producto PED-B"+ENTER)
    @web.until_js("título que identifica una sola ficha requiere elección","return document.querySelectorAll('.mac-product:not([hidden]) [role=option]').length===1 && !new URL(location).searchParams.has('articulo')")
    @web.js(<<~'JS')
      const fetchOriginal=window.fetch;
      window.fetch=async function(url,options){
        const path=new URL(url,location.origin);
        const response=await fetchOriginal.apply(this,arguments);
        if(path.pathname==='/api/v1/catalogo' && path.searchParams.get('preferir_codigo')==='1'){
          await new Promise(resolve=>window.finishSlowLookup=resolve);
          window.slowLookupFinished=true;
        }
        return response;
      };
    JS
    @web.type(input,"PED-B"+ENTER)
    @web.until_js("consulta de escaneo retenida","return typeof window.finishSlowLookup==='function'")
    @web.type(input,"Producto PED-A")
    @web.js("window.finishSlowLookup()")
    @web.until_js("la edición anterior no reemplazó el texto nuevo",<<~'JS')
      return window.slowLookupFinished && !new URL(location).searchParams.has('articulo') &&
        document.querySelector('.mac-product:not([hidden]) [role=option]')?.textContent.includes('PED-A');
    JS
    @web.go(@origin+"/app/pedidos-proveedor")
    sees("Proveedor Azul",".sp-table")
  end

  def exercise
    db=Database.new(@dbfile);books,requests,pdf,svc=seed(db)
    @web.go(@origin+"/app/pedidos-proveedor");@web.type("#key",@warehouse+ENTER)
    sees("Proveedor Azul",".sp-table");sees("Borrador",".sp-table")
    [1280,390].each do |width|
      @web.viewport(width,844);assert(@web.js("return document.documentElement.scrollWidth<=innerWidth && [...document.querySelectorAll('.sp-table td,.sp-table .mesa-sort')].every(n=>n.getBoundingClientRect().right<=innerWidth+1 && n.getBoundingClientRect().width>0)"),"listado y orden dentro de #{width} px")
    end
    verify_product_scanner(db,books)
    @web.type("[data-order-product]","PED-B")
    @web.until_js("edición por código","return document.querySelector('.mac-product:not([hidden]) [role=option]')?.textContent.includes('Producto PED-B')")
    @web.press("ArrowDown","ArrowDown",40);@web.press("Enter","Enter",13,"\r")
    @web.until_js("sólo el pedido que contiene la edición elegida",<<~'JS',books.last,requests.last)
      const rows=document.querySelectorAll('.sp-table tbody tr');
      return new URL(location).searchParams.get('articulo')===arguments[0] && rows.length===1 &&
        rows[0].querySelector('a').href.includes(arguments[1]) && document.querySelector('[data-clear-order-product]').textContent.includes('PED-B');
    JS
    @web.type(".sp-toolbar > label:first-child input","Verde"+ENTER)
    @web.until_js("texto independiente del producto","return ['q','articulo'].every(k=>new URL(location).searchParams.has(k)) && document.querySelector('.sp-table tbody a')")
    @web.click(".sp-table tbody a");sees("Proveedor Verde",".sp-stage")
    @web.click(".sp-workspace header a")
    @web.until_js("volver al listado por proveedor y edición","return document.querySelector('[data-clear-order-product]')?.innerText.includes('PED-B') && document.querySelector('.sp-table tbody a') && new URL(location).searchParams.get('q')==='Verde'")
    @web.click("[data-clear-order-product]")
    @web.until_js("limpiar sólo la edición","return !new URL(location).searchParams.has('articulo') && new URL(location).searchParams.get('q')==='Verde' && document.querySelectorAll('.sp-table tbody tr').length===1")
    @web.go(@origin+"/app/pedidos-proveedor");sees("Proveedor Azul",".sp-table")
    @web.click(".sp-toolbar select");@web.js("const s=document.querySelector('.sp-toolbar select');s.value='borrador';s.dispatchEvent(new Event('change'))")
    @web.until_js("sólo borrador del PDF","return document.querySelectorAll('.sp-table tbody tr').length===1 && document.querySelector('.sp-table tbody a').href.includes(arguments[0])",pdf["id"])
    @web.click(".sp-table tbody a");sees("Continuar revisión del documento",".sp-stage")
    assert(@web.js("return !!document.querySelector('[data-original=download]') && !document.querySelector('.sp-returns')"),"original del PDF y borrador sin devolución")
    @web.js(<<~'JS')
      const before=HTMLAnchorElement.prototype.click,create=URL.createObjectURL;
      let downloaded;
      URL.createObjectURL=function(blob){downloaded=blob;return create.call(URL,blob);};
      HTMLAnchorElement.prototype.click=function(){
        if(!this.download)return before.call(this);
        const filename=this.download;
        URL.createObjectURL=create;
        downloaded.arrayBuffer().then(bytes=>crypto.subtle.digest("SHA-256",bytes)).then(d=>window.orderOriginal=[filename,Array.from(new Uint8Array(d),v=>v.toString(16).padStart(2,"0")).join("")]);
        HTMLAnchorElement.prototype.click=before;
      };
    JS
    @web.click("[data-original=download]")
    assert(@web.until_js("original del pedido descargado","return window.orderOriginal")==
      ["documento-sintetico.pdf",Digest::SHA256.hexdigest(SupplierLayoutCheck.pdf)],"bytes y nombre del PDF original desde el pedido")
    @web.go(@origin+"/app/pedidos-proveedor?q=PED-A")
    @web.until_js("los dos pedidos que recibieron el mismo producto","return document.querySelectorAll('.sp-table tbody tr').length===2 && arguments[0].every(id=>Array.from(document.querySelectorAll('.sp-table tbody a')).some(a=>a.href.includes(id)))",requests)
    @web.click(".sp-table tbody a[href*='"+requests.first+"']")
    @web.until_js("detalle recibido y control de devolución disponibles","const s=document.querySelector('.sp-returns summary');return document.querySelector('.sp-facts')?.textContent.includes('Recepción parcial') && s?.getBoundingClientRect().width>0")
    @web.click(".sp-returns summary")
    @web.type("[data-order-search]","Producto")
    @web.until_js("se sugiere sólo el artículo devuelto por este pedido",<<~'JS')
      const options=[...document.querySelectorAll('.mac-product:not([hidden]) [role=option]')];
      return options.length===1 && options[0].textContent.includes('Producto PED-A');
    JS
    @web.press("ArrowDown","ArrowDown",40);@web.press("Enter","Enter",13,"\r")
    @web.until_js("selección del título por teclado","return document.querySelector('.sp-return-qty')?.value==='1'")
    @web.type("[data-order-scan]","PED-B"+ENTER)
    sees("Este código no corresponde",".sp-issues")
    assert(@web.js("return document.querySelector('[data-order-review]').disabled"),"la lectura ajena requiere resolución")
    click_text(".sp-issues","Descartar lectura")
    sources=db.rows("SELECT reference,document FROM receipts WHERE purchase_order=?",requests.first).map{|r|r.values_at("reference","document")}.to_h
    choose_receipt(0,sources.fetch("Azul-1"))
    @web.click("[data-add-receipt]")
    choose_receipt(1,sources.fetch("Azul-3"))
    assert(@web.js(<<~'JS',sources.fetch("Azul-1"),sources.fetch("Azul-3")),"cada remisión se puede usar una sola vez por título")
      const selectors=[...document.querySelectorAll('tr[data-order-book] [data-return-receipt]')];
      return selectors.length===2 && selectors.every((s,i)=>![...s.options].some(o=>o.value===arguments[1-i]));
    JS
    recover_split_scans(db,books.first,requests,sources,svc)
    @web.type("[data-order-reference]","DEV-PED-1");@web.type("[data-order-reason]","Daño verificado de ensayo")
    @web.type("[data-order-scan]","PED-B")
    @web.click("[data-order-review]")
    @web.until_js("revisar comprueba el último código sin Intro","return document.querySelector('.sp-issues')?.textContent.includes('PED-B')&&!document.querySelector('[data-order-confirm]')")
    click_text(".sp-issues","Descartar lectura")
    @web.click("[data-order-review]");sees("Confirmar devolución",".sp-review");check_review
    assert(@web.js("return document.documentElement.scrollWidth<=innerWidth"),"las cantidades y ambas remisiones caben en la revisión móvil")
    assert(svc.supplier_order_detail(requests.first)["unidades_devueltas"].to_i==0,"revisión preliminar sin salida")
    interrupt_first_reply
    @web.click("[data-order-confirm]")
    @web.until_js("respuesta confirmada en el servidor y perdida en la caja","return JSON.parse(sessionStorage.getItem('test/devolucion-intentos')||'[]')[0]?.status===200 && document.querySelector('[data-order-confirm]')?.textContent.includes('Recuperar')")
    check_movement(db,books,requests,sources,svc)
    @web.emulate("Page.reload",{});sees("Recuperar la devolución",".sp-review");check_review
    @web.click("[data-order-confirm]");sees("Devolución registrada",".sp-proof")
    attempts=@web.js("return JSON.parse(sessionStorage.getItem('test/devolucion-intentos'))")
    assert(attempts.size==2 && attempts.uniq.size==1 && !attempts.first.fetch("key").to_s.empty?,"recuperación conserva clave, partidas y folio del documento confirmado")
    check_movement(db,books,requests,sources,svc)
    assert(@web.js("return document.documentElement.scrollWidth<=innerWidth"),"detalle y resguardo a 390 px")
    @web.emulate("Page.reload",{});sees("DEV-PED-1",".sp-stage")
    reopen_sources(attempts.first.fetch("document"))
    change_account(@account);sees("DEV-PED-1",".sp-stage")
    @web.go(@origin+"/app/pedidos-proveedor?id="+requests.first);sees("DEV-PED-1",".sp-stage")
    assert(@web.js("return !document.querySelector('.sp-returns')"),"contabilidad consulta sin preparar una salida")
    reopen_sources(attempts.first.fetch("document"))
    @web.go(@origin+"/app/pedidos-proveedor?articulo="+books.first)
    @web.until_js("contabilidad abre el producto exacto desde su enlace","return document.querySelector('[data-clear-order-product]')?.innerText.includes('Producto PED-A · PED-A') && document.querySelectorAll('.sp-table tbody tr').length===2")
    puts "Pedidos de proveedor en Chromium: búsqueda y estado, PDF original, propiedad por pedido y recepción, un título en dos pedidos, tres remisiones, lectura ajena, devolución por dos remisiones, recuperación de respuesta perdida, saldos y contabilidad en 390/1280 px."
  ensure
    db&.close
  end
end
if __FILE__==$PROGRAM_NAME
  Dir.mktmpdir("anaquel-pedidos-proveedor-"){|d|SupplierOrdersBrowser.new(d,d).run{|suite,_|suite.exercise}}
end
