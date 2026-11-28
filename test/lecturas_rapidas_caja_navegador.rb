# Real cashier form and Store, disposable stock. Only the timing of one lookup and
# a single transient failure are simulated. Each Enter goes through Chromium.
require_relative "../bin/ensayo_navegador"
require_relative "../store"

class RapidCheckoutBrowser < BrowserRehearsal
  A,B,C,D,E=%w[LEC-A LEC-B LEC-C LEC-D LEC-E]
  SHARED="000417"
  UNKNOWN="SIN-ARTICULO-09"
  PRICES={A=>710,B=>1225,C=>2030,D=>255,E=>1870}.freeze

  def seed
    @db=Database.new(@dbfile)
    manager=Store.new(@db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    @items=PRICES.map do |code,price|
      entry=manager.write("catalogo/alta",SecureRandom.uuid,{"code"=>code,"price"=>price,"title"=>"Producto de ensayo "+code})
      [code,entry.fetch("id")]
    end.to_h
    [C,E].each{|code|@db.rows("INSERT INTO book_aliases VALUES(?,?,?)",@items.fetch(code),"referencia_interna",SHARED)}
    manager.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reference"=>"Entrada para lectura","reason"=>"Ensayo de caja",
      "lines"=>@items.values.map{|book|{"book"=>book,"quantity"=>7}}})
  end

  def control_responses
    js=<<~'JS'
      const send=window.fetch.bind(window);
      window.fetch=async(input,init)=>{
        const url=new URL(input instanceof Request?input.url:input,location.origin);
        if(url.pathname!=='/api/v1/catalogo')return send(input,init);
        const term=url.searchParams.get('q'),log=JSON.parse(sessionStorage.getItem('ensayo/consultas')||'[]');
        log.push(term);sessionStorage.setItem('ensayo/consultas',JSON.stringify(log));
        if(term==='LEC-B'&&!window.reintentoAutorizado){
          return new Response(JSON.stringify({error:"Interrupción de lectura de ensayo"}),{status:503,headers:{"Content-Type":"application/json"}});
        }
        const reply=await send(input,init);
        if(term==='LEC-A'&&log.length===1)await new Promise(resolve=>{window.primeraRespuesta=resolve});
        return reply;
      };
    JS
    @web.command("Page.addScriptToEvaluateOnNewDocument",{source:js});@web.js(js)
  end

  def scan_burst(terms)
    terms.each do |term|
      term.each_char do |char|
        code=char=="-" ? "Minus" : (char.match?(/[0-9]/) ? "Digit"+char : "Key"+char)
        @web.press(char,code,char=="-" ? 189 : char.ord,char)
      end
      @web.press("Enter","Enter",13,"\r")
    end
  end

  def wait_head(state)
    @web.until_js("lectura pendiente "+state,"return document.querySelector('#scanQueue [data-scan-reading]')?.dataset.scanState===arguments[0]",state)
  end

  def assert_unpaid
    assert(@web.js("return document.querySelector('#charge').disabled"),"el cobro espera la resolución explícita")
    @web.press("F4","F4",115)
    assert(@web.js("return document.activeElement.id!=='charge'"),"F4 no habilita un cobro pendiente")
    assert(@db.one("SELECT COUNT(*) AS n FROM sales").fetch("n")==0,"ninguna venta anticipada")
  end

  def activate(selector)
    @web.type(selector,ENTER,clear:false)
  end

  def check_settlement
    counts={A=>2,B=>1,C=>1,D=>1}
    sale=@db.rows("SELECT id,total FROM sales")
    assert(sale.size==1 && sale.first["total"]==4930,"un solo ticket por 49.30")
    id=sale.first.fetch("id")
    assert(@web.js("return document.querySelector('#paper').textContent.includes(arguments[0])",id),"el folio impreso corresponde al único ticket")
    actual=@db.rows("SELECT code,quantity,price FROM sale_lines WHERE sale=? ORDER BY code",id).map{|l|l.values_at("code","quantity","price")}
    assert(actual==counts.map{|code,n|[code,n,PRICES.fetch(code)]},"sólo las cinco unidades elegidas a los cuatro precios originales")
    assert(@db.rows("SELECT method,amount FROM payments WHERE sale=?",id)==[{"method"=>"efectivo","amount"=>4930}],"un pago por el importe exacto")
    stock=@db.rows("SELECT b.code,s.quantity FROM stock s JOIN books b ON b.id=s.book ORDER BY b.code").map{|r|r.values_at("code","quantity")}.to_h
    assert(stock==PRICES.keys.to_h{|code|[code,7-counts.fetch(code,0)]},"saldo de cada producto, incluido el candidato descartado")
    moves=@db.rows("SELECT b.code,m.delta FROM movements m JOIN books b ON b.id=m.book WHERE m.source_kind='venta' AND m.source_id=? ORDER BY b.code",id)
    assert(moves.map{|r|r.values_at("code","delta")}==counts.map{|code,n|[code,-n]},"una salida por título y cantidad exacta en almacén")
  end

  def exercise
    seed;@web.viewport(1280,900);@web.go(@origin+"/app/caja");@web.type("#token",@cash+ENTER)
    @web.until_js("caja disponible","return !document.querySelector('#workspace').hidden")
    @web.type("#cash","50"+ENTER)
    @web.until_js("lector listo","return document.activeElement.id==='q' && !document.querySelector('#checkout').hidden")
    control_responses
    terms=[A,SHARED,UNKNOWN,B,A,D]
    # The open shift already focused the scan field. Send actual keydown/up for
    # every character with no response waits or refocusing between codes.
    scan_burst(terms)
    @web.until_js("respuesta exacta retenida","return typeof window.primeraRespuesta==='function'")
    assert(@web.js(<<~'JS',terms),"la cola conserva cada código en orden y mantiene el foco del escáner")
      const rows=[...document.querySelectorAll('#scanQueue [data-scan-reading]')];
      return rows.length===arguments[0].length&&rows.every((r,i)=>r.dataset.scanReading===arguments[0][i])&&
        document.activeElement.id==='q'&&!document.querySelector('#q').value&&
        document.querySelector('#cart').children.length===0;
    JS
    assert_unpaid;@web.js("window.primeraRespuesta();return true")
    wait_head("ambiguous");assert_unpaid
    @web.until_js("dos títulos reales para el mismo alias","return document.querySelectorAll('#matches [data-scan-pick]').length===2")
    assert(@web.js("return document.querySelector('#itemCount').textContent==='1 ejemplar'"),"la ambigüedad no agrega un título ni procesa las lecturas posteriores")
    activate("#matches [data-scan-pick='"+@items.fetch(C)+"']")
    wait_head("unknown");assert_unpaid
    @web.emulate("Page.reload",{ignoreCache:true})
    @web.until_js("código desconocido preservado al recargar","const el=document.querySelector('#scanQueue [data-scan-reading]');return el?.textContent.includes(arguments[0])&&!!document.querySelector('[data-scan-discard]')?.offsetWidth",UNKNOWN)
    @web.viewport(390,844)
    assert(@web.js("return document.documentElement.scrollWidth<=innerWidth+1 && document.querySelector('#itemCount').textContent==='2 ejemplares'"),"lecturas y carrito conservados en móvil")
    activate("[data-scan-discard]");wait_head("failed");assert_unpaid
    assert(@web.js("return document.querySelector('#scanQueue').textContent.includes(arguments[0]) && !!document.querySelector('[data-scan-retry]')?.offsetWidth",B),"el fallo identifica el código y permite reintentarlo")
    before=@web.js("return JSON.parse(sessionStorage.getItem('ensayo/consultas')).filter(q=>q===arguments[0]).length",B)
    @web.js("window.reintentoAutorizado=true");activate("[data-scan-retry]")
    @web.until_js("las lecturas reanudadas completan cinco unidades","return document.querySelector('#itemCount').textContent==='5 ejemplares' && document.querySelector('#cart').children.length===4 && !document.querySelector('#charge').disabled && !document.querySelector('#scanQueue [data-scan-reading]')")
    assert(@web.js("return document.querySelector('#total').textContent.includes('49.30') && document.activeElement.id==='q'"),"importe y foco listos para el siguiente escaneo")
    log=@web.js("return JSON.parse(sessionStorage.getItem('ensayo/consultas'))")
    assert(log.count(B)==before+1 && [A,SHARED,UNKNOWN,D].all?{|v|log.include?(v)},"el reintento explícito vuelve a consultar sólo el código pendiente")
    assert(@db.one("SELECT COUNT(*) AS n FROM sales").fetch("n")==0,"resolver la última lectura nunca cobra por sí solo")
    @web.press("F4","F4",115)
    @web.until_js("tecla de cobro disponible","return document.activeElement.id==='charge'")
    @web.press("Enter","Enter",13,"\r")
    @web.until_js("ticket disponible","return !document.querySelector('#ticket').hidden && document.querySelector('#paper').textContent.includes('49.30')")
    check_settlement
    puts "Seis lecturas seguidas en caja, alias ambiguo, código desconocido descartado, reintento de red, recarga y teclado: cinco unidades, cuatro productos, un ticket y un pago de 49.30 MXN. Chromium 390/1280 px."
  ensure
    @db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-escaneo-rapido-"){|dir|RapidCheckoutBrowser.new(dir,dir).run{|s,_|s.exercise}}
end
