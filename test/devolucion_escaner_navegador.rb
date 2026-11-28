# Synthetic receiving branch. Browser submits real native transactions to a disposable local database.
require_relative "../bin/ensayo_navegador"
require_relative "../store"

class ScannedReturnBrowser < BrowserRehearsal
  def scan(code)
    @web.type('[data-sr=input]',code+ENTER)
  end
  def balance(db,id)
    db.one("SELECT quantity FROM stock WHERE book=? AND location=?",id,"Sala de ensayo")["quantity"]
  end
  def quantity(id)
    '[data-book="'+id+'"] [data-quantity]'
  end
  def scan_ready
    @web.until_js("escáner preparado","return !!document.querySelector('[data-sr=input]') && document.activeElement.matches('[data-sr=input]')")
  end
  def reload_fresh
    @web.js("window.priorScanDocument=true")
    @web.command("Page.reload",{ignoreCache:true})
    @web.until_js("nuevo documento cargado","return !window.priorScanDocument && document.readyState==='complete'")
  end
  def issue(code)
    @web.js("return [...document.querySelectorAll('[data-ticket]')].find(i=>i.querySelector('h3').textContent===arguments[0])?.dataset.ticket",code) || raise("Lectura pendiente ausente")
  end
  def settled(codes,ids,counts)
    @web.until_js("lista y lecturas pendientes en orden",<<~'JS',codes,ids,counts)
      const list=[...document.querySelectorAll('[data-book]')],issues=[...document.querySelectorAll('[data-ticket] h3')].map(e=>e.textContent);
      return !document.querySelector('[data-sr=pending]')?.textContent && JSON.stringify(issues)===JSON.stringify(arguments[0]) &&
        JSON.stringify(list.map(e=>e.dataset.book))===JSON.stringify(arguments[1]) && JSON.stringify(list.map(e=>e.querySelector('input').value))===JSON.stringify(arguments[2]);
    JS
  end
  def exercise
    db=Database.new(@dbfile);shop=Store.new(db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
    write=->(path,body){shop.write(path,SecureRandom.uuid,body)}
    a=write.call("catalogo/alta",{"code"=>"RT-A","isbn"=>"9780000000002","title"=>"Edición A de prueba","price"=>1800})["id"]
    b=write.call("catalogo/alta",{"code"=>"RT-B","title"=>"Edición B de prueba","price"=>2100})["id"]
    db.rows("INSERT INTO book_aliases VALUES(?,?,?),(?,?,?),(?,?,?)",a,"isbn","COMPARTIDO",b,"isbn","COMPARTIDO",b,"interno","ALIAS-B")
    write.call("inventario/documentos",{"kind"=>"recepcion","reason"=>"Ensayo","reference"=>"RET-0","lines"=>[{"book"=>a,"quantity"=>6},{"book"=>b,"quantity"=>3}]})
    write.call("apartados",{"customer_ref"=>"Apartado de prueba","expires_at"=>(Time.now.utc+3600).iso8601,"lines"=>[{"book"=>a,"quantity"=>1}]})
    @web.command("Page.addScriptToEvaluateOnNewDocument",{source:<<~'JS'})
      const native=window.fetch.bind(window);window.receivedCodes=[];window.simultaneous=0;window.maxConcurrent=0;
      window.fetch=async(input,opts)=>{
        const u=new URL(input,location.origin);
        if(u.pathname==='/api/v1/inventario/escanear'){
          receivedCodes.push(u.searchParams.get('codigo'));maxConcurrent=Math.max(maxConcurrent,++simultaneous);
          try{await new Promise(done=>setTimeout(done,160));return await native(input,opts);}finally{simultaneous--;}
        }
        const r=await native(input,opts);
        if(window.loseReturnOnce && opts?.method==='POST' && u.pathname==='/api/v1/inventario/devoluciones/escanear' && r.ok){
          window.loseReturnOnce=false;throw new TypeError('Respuesta perdida durante el ensayo.');
        }
        return r;
      };
    JS
    @web.viewport(390,844);@web.go(@origin+"/app/inventario");@web.type("#key",@manager+ENTER)
    @web.until_js("acceso de inventario","return !!document.querySelector('[data-inv=scan-return]')")
    @web.click("[data-inv=scan-return]");scan_ready
    scan("RT-A");scan("ALIAS-B");scan("9780000000002");scan("DESCONOCIDO");scan("COMPARTIDO");scan("RT-A")
    assert(@web.js("return document.querySelector('[data-sr=review]').disabled"),"no confirma con lecturas en cola")
    settled(%w[DESCONOCIDO COMPARTIDO],[a,b],%w[3 1])
    assert(@web.js("return JSON.stringify(receivedCodes)===JSON.stringify(arguments[0]) && maxConcurrent===1",%w[RT-A ALIAS-B 9780000000002 DESCONOCIDO COMPARTIDO RT-A]),"ráfaga de códigos e ISBN en orden de lectura")
    reload_fresh;scan_ready
    settled(%w[DESCONOCIDO COMPARTIDO],[a,b],%w[3 1])
    unknown='[data-ticket="'+issue("DESCONOCIDO")+'"]';multi='[data-ticket="'+issue("COMPARTIDO")+'"]'
    @web.type(unknown+" [data-scan-fix]","RT-B")
    @web.until_js("coincidencia para corregir la lectura","return !!document.querySelector('.mac-product:not([hidden]) [role=option]')")
    @web.press("ArrowDown","ArrowDown",40);@web.press("Enter","Enter",13,"\r")
    @web.until_js("corrección explícita a B","return document.querySelector(arguments[0]).value==='2' && !document.querySelector(arguments[1])",quantity(b),unknown)
    @web.js("const issue=document.querySelector(arguments[0]);[...issue.querySelectorAll('[data-choose]')].find(b=>b.textContent.includes('RT-A')).click()",multi)
    settled([],[a,b],%w[4 2])
    @web.type(quantity(a),"7");@web.click("[data-sr=review]")
    @web.until_js("bloqueo de unidades propias insuficientes","return !document.querySelector('[data-sr=post]') && document.querySelector('[data-sr=validation]').textContent.includes('5 unidades')")
    @web.type(quantity(a),"2");@web.click('[data-book="'+b+'"] [data-remove]')
    @web.type("[data-sr=input]","RT-B");@web.click("[data-sr=review]")
    settled([],[a,b],%w[2 1])
    @web.click("[data-sr=review]")
    @web.until_js("proveedor requerido al terminar","return document.activeElement.matches('[data-sr=supplier]')")
    @web.type("[data-sr=supplier]","Proveedor ficticio")
    @web.press("F2","F2",113);scan_ready
    @web.click("[data-sr=review]")
    @web.until_js("revisión con referencia opcional","return !!document.querySelector('[data-sr=post]') && document.querySelector('.sr-workspace').textContent.includes('3 unidades')")
    assert(@web.js("return [...document.querySelectorAll('.sr-summary li')].map(e=>e.textContent).every((text,i)=>text.includes(['Quedarían 4','Quedarían 2'][i]))"),"existencias previstas para cada producto antes de confirmar")
    assert([balance(db,a),balance(db,b)]==[6,3],"ningún movimiento antes de confirmar")
    [390,1024].each do |width|
      @web.viewport(width,850)
      assert(@web.js("return document.documentElement.scrollWidth<=innerWidth && document.querySelector('[data-sr=post]').getBoundingClientRect().width>0"),"confirmación accesible a #{width} px")
    end
    @web.js("window.loseReturnOnce=true");@web.click("[data-sr=post]")
    @web.until_js("resultado incierto sin perder el borrador","return document.querySelector('[data-sr=title]')?.textContent==='Recuperar devolución'")
    assert([balance(db,a),balance(db,b)]==[4,2],"el servidor descontó una sola vez antes del corte")
    reload_fresh
    @web.until_js("misma operación tras reiniciar","return document.querySelector('[data-sr=title]')?.textContent==='Recuperar devolución'")
    @web.click("[data-sr=post]")
    @web.until_js("folio recuperado","return !!document.querySelector('[data-sr=posted]') && document.querySelector('.sr-workspace').textContent.includes('DEV-')")
    assert([balance(db,a),balance(db,b)]==[4,2],"recuperar no repite el descuento")
    [ [a,4], [b,2] ].each do |id,left|
      assert(@web.js("return [...document.querySelectorAll('.sr-summary a')].some(a=>new URL(a.href).searchParams.get('id')===arguments[0] && a.closest('li').textContent.includes('En tienda al confirmar: '+arguments[1]))",id,left),"saldo del artículo en el comprobante recuperado")
    end
    assert(db.one("SELECT count(*) AS n FROM stock_documents WHERE kind='devolucion_proveedor'")["n"]==1,"un solo documento de devolución")
    reload_fresh
    @web.until_js("comprobante permanece al recargar","return !!document.querySelector('[data-sr=posted]')")
    @web.click("[data-sr=new]");scan_ready;settled([],[],[])
    @web.type("[data-sr=input]","Edición A de prueba")
    @web.until_js("producto devuelto por nombre","return !!document.querySelector('.mac-product:not([hidden]) [role=option]')")
    @web.press("ArrowDown","ArrowDown",40);@web.press("Enter","Enter",13)
    settled([],[a],["1"])
    assert(balance(db,a)==4,"seleccionar por nombre no registra la devolución")
    puts "Escáner: códigos seguidos, ISBN y alias, ambiguos y desconocidos, corrección y eliminación, apartado, borrador y recuperación idempotente comprobados."
  ensure
    db&.close
  end
end
if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-devolucion-scan-"){|tmp|ScannedReturnBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
