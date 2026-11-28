# A real browser and native API, confined to a disposable shop and synthetic catalog.
require_relative "../bin/ensayo_navegador"
require_relative "../store"

class ShelfCountBrowser < BrowserRehearsal
  LOCATION = "Sala de ensayo"
  OPERATOR = "Almacén ficticio"
  REFERENCE = "ESTANTE-0007"
  REASON = "Revisión presencial del estante siete"

  def initialize(tmp, output)
    super
    @warehouse = SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@warehouse)] = {operator: OPERATOR, role: "almacen", location: LOCATION}
  end

  def exercise
    db = Database.new(@dbfile)
    manager = Store.new(db, {"operator"=>"Gerencia ficticia", "role"=>"gerencia", "location"=>LOCATION})
    items = {"EST-A"=>5, "EST-B"=>3, "EST-C"=>2, "EST-D"=>7}.to_h do |code, quantity|
      title = code=="EST-C" ? "Amapolas celestes de ensayo" : "Artículo "+code
      product = manager.write("catalogo/alta", SecureRandom.uuid, {"code"=>code, "title"=>title, "price"=>2400})
      [code, {"book"=>product.fetch("id"), "quantity"=>quantity}]
    end
    receive(manager, items.values, "INICIAL-07")
    manager.write("apartados", SecureRandom.uuid, {"customer_ref"=>"Apartado ficticio",
      "expires_at"=>(Time.now.utc+3600).iso8601, "lines"=>[items.fetch("EST-A").merge("quantity"=>1)]})
    intercept_count_responses
    @web.viewport(390,844)
    @web.go(@origin+"/app/inventario")
    @web.type("#key", @warehouse+ENTER)
    click("[data-inv=count]")
    visible("#count-scan")
    assert(@web.js("return new URL(location.href).searchParams.get('vista')==='conteo'"), "conteo desde Inventario")

    # Count A twice, B explicitly absent, C present in its recorded quantity and leave D untouched.
    scan("EST-A", items, 1)
    scan("EST-A", items, 2)
    @web.type("#count-scan", "LECTURA-DESCONOCIDA"+ENTER)
    scan("EST-B", items, 1)
    @web.type(quantity_field(items.fetch("EST-B")), "0")
    @web.type("#count-scan", "Amapolas celestes")
    @web.until_js("sugerencia por título", "return document.querySelector('.mac-product:not([hidden]) [role=option]')?.textContent.includes('Amapolas celestes')")
    @web.press("ArrowDown","ArrowDown",40)
    @web.press("Enter","Enter",13,"\r")
    await_quantity(items.fetch("EST-C"), 1)
    scan("EST-C", items, 2)
    @web.type("#count-reference", REFERENCE)
    @web.type("#count-reason", REASON)
    reload_page
    await_quantity(items["EST-A"], 2)
    await_quantity(items["EST-B"], 0)
    await_quantity(items["EST-C"], 2)
    @web.until_js("lectura pendiente y datos del borrador conservados", <<~'JS', REFERENCE,REASON)
      return document.querySelector('#count-reads .mc-issue')?.textContent.includes('LECTURA-DESCONOCIDA') &&
        document.querySelector('#count-reference').value===arguments[0] && document.querySelector('#count-reason').value===arguments[1] &&
        document.querySelector('#count-review').disabled;
    JS
    @web.until_js("descartar sólo la lectura sin coincidencias", <<~'JS')
      const button=[...document.querySelectorAll('#count-reads button')].find(b=>b.textContent==='Quitar lectura');
      if(!button)return false;button.click();return true;
    JS
    click("#count-review")
    visible("#count-confirm")
    assert(@web.js("return document.documentElement.scrollWidth<=innerWidth"), "revisión accesible a 390 px")

    # While the shelf is being counted, one book sells and comes back; another is received.
    shift=manager.write("turnos/abrir",SecureRandom.uuid,{"opening"=>0}).fetch("turno").fetch("id")
    book=items.fetch("EST-A").fetch("book")
    sale=manager.write("ventas",SecureRandom.uuid,{"shift"=>shift,"items"=>[{"book"=>book,"quantity"=>1,"price"=>2400}],
      "payments"=>{"efectivo"=>2400}}).fetch("id")
    manager.write("devoluciones",SecureRandom.uuid,{"shift"=>shift,"sale"=>sale,"book"=>book,"quantity"=>1,
      "reason"=>"Devuelto al estante","payments"=>{"efectivo"=>2400}})
    receive(manager, [items.fetch("EST-B").merge("quantity"=>1)], "CONCURRENTE-07")
    click("#count-confirm")
    @web.until_js("conflicto de conteo recibido", "return JSON.parse(sessionStorage.getItem('test/count-requests')||'[]').length===1")
    stale = history.first
    submitted = JSON.parse(stale.fetch("body")).fetch("lines").to_h {|line| [line.fetch("book"),line.values_at("expected","quantity","revision_movimientos")]}
    assert(submitted=={items["EST-A"]["book"]=>[5,2,1],items["EST-B"]["book"]=>[3,0,1],items["EST-C"]["book"]=>[2,2,1]}, "se usa el saldo físico completo incluso con un ejemplar apartado")
    assert(stale.fetch("status")==409 && stale["reply"]["conteo_modificado"]==true, "conflicto HTTP con saldos identificables")
    affected=stale["reply"].fetch("cambios").to_h{|line|[line.fetch("book"),line.values_at("expected","current","revision_movimientos")]}
    assert(affected=={book=>[5,5,3],items["EST-B"]["book"]=>[3,4,2]}, "se detecta también la venta que se devolvió al estante")
    balances(db, items, [5,4,2,7])
    assert(documents(db).empty?, "ningún documento tras el conflicto")
    assert(db.one("SELECT COUNT(*) AS n FROM movements WHERE source_kind='conteo'").fetch("n")==0, "ninguna partida parcial")

    await_quantity(items["EST-B"], "")
    await_quantity(items["EST-A"], "")
    assert(@web.js("return document.querySelector(arguments[0]).closest('tr').textContent.includes('el saldo volvió a 5')",quantity_field(items["EST-A"])),
      "el cajero entiende por qué hay que recontar un producto con el mismo saldo")
    await_quantity(items["EST-C"], 2)
    assert(@web.js("const button=document.querySelector('#count-confirm');return !button || button.disabled || !button.getClientRects().length"), "se requiere recuento y nueva revisión")
    reload_page
    await_quantity(items["EST-A"], "")
    scan("EST-A",items,1);scan("EST-A",items,2)
    await_quantity(items["EST-C"], 2)
    @web.type(quantity_field(items["EST-B"]), "0")
    click("#count-review")
    visible("#count-confirm")
    @web.js("window.loseCountReply=true")
    click("#count-confirm")
    @web.until_js("respuesta de la segunda confirmación y reintento disponible", <<~'JS')
      const attempts=JSON.parse(sessionStorage.getItem('test/count-requests')||'[]');
      const retry=document.getElementById('count-recover');
      return attempts.length===2 && retry?.getClientRects().length && !retry.disabled;
    JS
    assert(history.last.fetch("status")==200, "el servidor confirmó antes de la interrupción")
    balances(db, items, [2,0,2,7])
    id = documents(db).fetch(0).fetch("id")

    reload_page
    click("#count-recover")
    visible("#count-posted")
    requests = history
    assert(requests.size==3, "un intento obsoleto, una confirmación y una recuperación")
    confirmed, retried = requests.last(2)
    assert(!confirmed.fetch("key").empty? && confirmed["key"]==retried["key"] && confirmed["body"]==retried["body"], "mismo cuerpo y clave en recuperación")
    refreshed=JSON.parse(confirmed.fetch("body")).fetch("lines").to_h{|line|[line.fetch("book"),line["revision_movimientos"]]}
    assert(refreshed=={book=>3,items["EST-B"]["book"]=>2,items["EST-C"]["book"]=>1},"se verifican las revisiones nuevas y se conserva la del producto sin ventas")
    assert(confirmed.fetch("reply")==retried.fetch("reply") && retried["reply"]["id"]==id, "mismo folio y comprobante")
    assert(@web.js("return document.querySelector('#count-posted').innerText.includes(arguments[0])", REFERENCE), "referencia visible en el comprobante")
    assert(documents(db)==[{"id"=>id,"operator"=>OPERATOR,"reference"=>REFERENCE,"reason"=>REASON}], "un solo documento atribuible al almacén")
    store = Store.new(db, {"operator"=>OPERATOR, "role"=>"almacen", "location"=>LOCATION})
    expected = {"EST-A"=>[5,2,-3],"EST-B"=>[4,0,-4],"EST-C"=>[2,2,0]}
    [id, confirmed.fetch("reply").fetch("movimiento_documentado")].each do |pointer|
      receipt = store.inventory_document(pointer,0)
      lines = receipt.fetch("movimientos")
      details = lines.to_h {|line| [line.fetch("code"),line.values_at("expected","counted","delta")]}
      assert(lines.all? {|line| line["operator"]==OPERATOR && line["reference"]==REFERENCE}, "operador y referencia en cada partida")
      assert(receipt["id"]==id && details==expected, "saldos, cero y partida sin variación en el comprobante")
    end
    balances(db, items, [2,0,2,7])
    assert(db.one("SELECT COUNT(*) AS n FROM movements WHERE source_kind='conteo' AND source_id=?",id).fetch("n")==3, "sólo un movimiento por artículo incluido")
    reload_page
    visible("#count-posted")
    assert(history.size==3 && documents(db).size==1, "la recarga del comprobante conserva el documento sin reenviarlo")
    check_previous_drafts(db,items)
    puts "Conteo en Chromium a 390 px: venta y devolución con saldo idéntico detectadas, recepción simultánea, capturas ajenas conservadas, borrador anterior revisado y dos confirmaciones recuperadas sin duplicarlas."
  ensure
    db&.close
  end

  def check_previous_drafts(db,items)
    click("#count-new")
    ["EST-A","EST-B"].each{|code|scan(code,items,1)}
    @web.type("#count-reference","CONTEO-ANTERIOR")
    @web.type("#count-reason",REASON)
    click("#count-review")
    # The previous release saved review and in-flight drafts without a movement baseline.
    @web.js(<<~'JS',items.fetch("EST-A").fetch("book"))
      const k=Object.keys(localStorage).find(k=>k.startsWith("anaquel/conteo/v1/")),d=JSON.parse(localStorage[k]);
      delete d.lines.find(line=>line.id===arguments[0]).revision_movimientos;localStorage[k]=JSON.stringify(d);
    JS
    reload_page
    @web.until_js("el borrador anterior requiere volver a observar únicamente el artículo sin revisión",<<~'JS')
      return document.querySelectorAll('[data-recount]').length===1 && document.querySelector('#count-review')?.disabled;
    JS
    await_quantity(items["EST-B"],1)
    click("[data-recount]")
    await_quantity(items["EST-A"],"")
    @web.type(quantity_field(items["EST-A"]),"2")
    await_quantity(items["EST-B"],1)
    click("#count-review")
    visible("#count-confirm")
    legacy=@web.js(<<~'JS')
      const k=Object.keys(localStorage).find(k=>k.startsWith("anaquel/conteo/v1/")),d=JSON.parse(localStorage[k]);
      d.lines.forEach(l=>delete l.revision_movimientos);
      d.stage="sent";d.body={kind:"conteo",reference:d.reference,reason:d.reason,lines:d.lines.map(l=>({book:l.id,expected:l.expected,quantity:Number(l.actual)}))};
      localStorage[k]=JSON.stringify(d);return {key:d.key,body:JSON.stringify(d.body)};
    JS
    reload_page
    @web.js("window.loseCountReply=true")
    click("#count-recover")
    @web.until_js("la respuesta del formato anterior quedó pendiente",<<~'JS')
      return JSON.parse(sessionStorage.getItem('test/count-requests')||'[]').length===4 && document.getElementById('count-recover')?.getClientRects().length;
    JS
    reload_page
    click("#count-recover");visible("#count-posted")
    original,retry_attempt=history.last(2)
    assert(original.values_at("key","body")==legacy.values_at("key","body") && retry_attempt==original && documents(db).size==2,
      "una operación ya enviada con la versión anterior conserva la clave, los bytes y el folio después de una respuesta perdida")
  end

  def receive(store, lines, reference)
    store.write("inventario/documentos", SecureRandom.uuid,
      {"kind"=>"recepcion","reference"=>reference,"reason"=>"Recepción de prueba","lines"=>lines})
  end

  def documents(db)
    db.rows("SELECT id,operator,reference,reason FROM stock_documents WHERE location=? AND kind='conteo'", LOCATION)
  end

  def balances(db, items, expected)
    actual = items.values.map {|item| db.one("SELECT quantity FROM stock WHERE location=? AND book=?", LOCATION,item.fetch("book")).fetch("quantity")}
    assert(actual==expected, "existencias físicas de los cuatro títulos: #{actual.inspect}")
  end

  def quantity_field(item)
    '[data-count-book="'+item.fetch("book")+'"] input[data-quantity]'
  end

  def await_quantity(item, quantity)
    @web.until_js("cantidad contada #{quantity.inspect}", "return document.querySelector(arguments[0])?.value===arguments[1]", quantity_field(item),quantity.to_s)
  end

  def visible(selector)
    @web.until_js(selector, "return !!document.querySelector(arguments[0])?.getClientRects().length", selector)
  end

  def click(selector)
    visible(selector)
    @web.click(selector)
  end

  def scan(code, items, expected)
    @web.type("#count-scan", code+ENTER)
    await_quantity(items.fetch(code), expected)
  end

  def reload_page
    @web.js("window.oldCountDocument=true")
    @web.command("Page.reload",{ignoreCache:true})
    @web.until_js("recarga completa", "return !window.oldCountDocument && document.readyState==='complete'")
  end

  def history
    @web.js("return JSON.parse(sessionStorage.getItem('test/count-requests')||'[]')")
  end

  def intercept_count_responses
    @web.command("Page.addScriptToEvaluateOnNewDocument",{source:<<~'JS'})
      const nativeFetch=window.fetch.bind(window);
      window.fetch=async(input,opts)=>{
        const response=await nativeFetch(input,opts);
        if(new URL(input,location.origin).pathname!=='/api/v1/inventario/documentos'||opts?.method!=='POST')return response;
        const body=JSON.parse(opts.body);
        if(body.kind!=='conteo')return response;
        const attempts=JSON.parse(sessionStorage.getItem('test/count-requests')||'[]');
        attempts.push({status:response.status,key:new Headers(opts.headers).get('Idempotency-Key'),body:opts.body,reply:await response.clone().json()});
        sessionStorage.setItem('test/count-requests',JSON.stringify(attempts));
        if(response.ok && window.loseCountReply){window.loseCountReply=false;throw new TypeError('Respuesta perdida durante el ensayo.');}
        return response;
      };
    JS
  end
end

if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-conteo-estante-"){|tmp| ShelfCountBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
