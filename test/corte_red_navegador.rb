# Browser-only outage against a fresh, synthetic store on ephemeral loopback.
require_relative "../bin/ensayo_navegador"
require_relative "../app"

class NetworkOutageRehearsal < BrowserRehearsal
  def network(offline)
    @web.emulate("Network.emulateNetworkConditions",{
      offline:offline,latency:0,downloadThroughput:-1,uploadThroughput:-1
    })
  end

  def stored(suffix)
    @web.js(<<~'JS',suffix)
      const names=Object.keys(localStorage).filter(k=>k.endsWith('/'+arguments[0]));
      if(names.length!==1)return null;
      return {slot:names[0],value:JSON.parse(localStorage.getItem(names[0]))};
    JS
  end

  # Send real HTTP headers and a prefix of the committed sale's JSON. Keep that
  # connection open even as the cashier retries on a second connection.
  def verify_stalled_receipt
    db=Database.new(@dbfile)
    actors=JSON.parse(JSON.generate(@actors))
    warehouse=Store.new(db,actors.fetch(Digest::SHA256.hexdigest(@manager)))
    book=db.one("SELECT id FROM books WHERE code='ENS-001'").fetch("id")
    warehouse.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reason"=>"Ensayo","reference"=>"REC-2","lines"=>[{"book"=>book,"quantity"=>1}]})
    app=App.new(@dbfile,actors)
    server=WEBrick::HTTPServer.new(BindAddress:"127.0.0.1",Port:0,Logger:WEBrick::Log.new(File::NULL),AccessLog:[])
    release=Queue.new
    prefix_sent=Queue.new
    requests=[]
    server.mount_proc("/") do |req,res|
      app.call(req,res)
      if req.path=="/api/v1/ventas" && req.request_method=="POST" && res.status==200
        requests<<[req["idempotency-key"],JSON.parse(res.body).fetch("id")]
        if requests.size==1
          res.chunked=true
          res.body=proc do |socket|
            socket.write('{"id":')
            prefix_sent<<true
            release.pop
          end
        end
      end
    end
    thread=Thread.new{server.start}
    @web.go("http://127.0.0.1:#{server.config[:Port]}/app/caja")
    @web.type("#token",@cash+ENTER)
    @web.until_js("puesto abierto","return !document.querySelector('#workspace').hidden")
    @web.type("#cash","30"+ENTER)
    @web.until_js("turno para la prueba del acuse","return !document.querySelector('#checkout').hidden")
    @web.type("#q","ENS-001"+ENTER)
    @web.until_js("ejemplar listo","return document.querySelector('#itemCount').textContent==='1 ejemplar'")
    @web.click("#modeCard")
    @web.click("#charge")
    Timeout.timeout(5){prefix_sent.pop}
    pending=stored("pendiente")
    key,id=requests.first
    assert(pending.dig("value","key")==key && pending.dig("value","body","payments")=={"tarjeta"=>12000},"el cobro ya registrado conserva su intento")
    began=Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @web.until_js("recuperación por tiempo agotado con respuesta HTTP incompleta",<<~'JS')
      return !document.querySelector('#retry').hidden && document.querySelector('#checkout').hidden &&
        document.querySelector('#status').textContent.includes('La caja tardó en responder');
    JS
    elapsed=Process.clock_gettime(Process::CLOCK_MONOTONIC)-began
    assert(stored("pendiente")==pending && requests.size==1,"misma clave y sin reenvíos automáticos")
    @web.click("#retry")
    @web.until_js("mismo comprobante tras el reintento","return document.querySelector('#paper').textContent.includes(arguments[0]) && document.querySelector('#recovery').hidden",id)
    assert(requests==[[key,id],[key,id]] && stored("pendiente").nil?,"folio y clave idénticos")
    @web.click("#shiftMenu summary")
    @web.type("#cash","30"+ENTER)
    @web.until_js("cierre después de recuperar el ticket","return document.querySelector('#turn').textContent==='Turno cerrado' && document.querySelector('#status').textContent.includes('Diferencia $0.00')")
    shift=pending.dig("value","body","shift")
    totals=db.one(<<~SQL,shift)
      SELECT COUNT(*) AS sales,COUNT(p.sale) AS payments,SUM(p.amount) AS amount,COUNT(m.id) AS movements,SUM(m.delta) AS delta
      FROM sales s JOIN payments p ON p.sale=s.id JOIN movements m ON m.source_kind='venta' AND m.source_id=s.id WHERE s.shift=?
    SQL
    assert(totals=={"sales"=>1,"payments"=>1,"amount"=>12000,"movements"=>1,"delta"=>-1},"una venta de tarjeta y una salida")
    assert(db.one("SELECT quantity FROM stock WHERE book=?",book).fetch("quantity")==0,"saldo final sin doble salida")
    {espera_segundos:elapsed.round(1),reintentos:1,tickets:1,pagos_tarjeta_centavos:12000,salidas:1,diferencia_centavos:0}
  ensure
    release<<true if release
    server&.shutdown
    thread&.join
    db&.close
  end

  def verify_outage
    manager_flow
    @web.go(@origin+"/caja?tarea=1")
    @web.type("#token",@cash+ENTER)
    @web.until_js("sesión de ensayo","return !document.querySelector('#workspace').hidden")
    @web.type("#cash","30"+ENTER)
    @web.until_js("turno abierto","return !document.querySelector('#checkout').hidden")
    @web.type("#q","ENS-001"+ENTER)
    @web.until_js("un ejemplar","return document.querySelector('#itemCount').textContent==='1 ejemplar'")
    @web.click("#modeCard")
    @web.until_js("cargo en tarjeta de ensayo","return document.querySelector('#modeCard').checked && document.querySelector('#change').textContent.includes('120.00')")
    @web.js("document.querySelector('#cardType').focus()")
    @web.press("1","Digit1",49)
    @web.until_js("débito elegido en teclado","return document.querySelector('#cardType').value==='debito'")
    cart=stored("carrito")
    assert(cart && cart.fetch("value").fetch("lines").size==1,"carrito guardado antes del corte")
    @web.emulate("Network.enable",{})
    network(true)
    @web.click("#charge")
    @web.until_js("fallo HTTP del navegador y recuperación disponible",<<~'JS')
      return document.querySelector('#checkout').hidden && !document.querySelector('#retry').hidden &&
        document.querySelector('#status').textContent.includes('Se perdió la conexión');
    JS
    pending=stored("pendiente")
    command=pending.fetch("value")
    key=command.fetch("key")
    assert(command.fetch("path")=="ventas" && command.dig("body","tarjeta_tipo")=="debito" && command.dig("body","payments")=={"tarjeta"=>12000} &&
      command.dig("body","shift")==cart.dig("value","shift"),"intento de la misma venta de tarjeta")
    db=Database.new(@dbfile)
    before=db.one("SELECT (SELECT count(*) FROM sales) AS sales,(SELECT count(*) FROM payments) AS payments,(SELECT sum(quantity) FROM stock) AS stock,(SELECT count(*) FROM requests WHERE CAST(request_key AS TEXT)=?) AS accepted",key)
    assert(before=={"sales"=>0,"payments"=>0,"stock"=>1,"accepted"=>0},"el servidor no recibió el intento sin conexión")

    # Unload the entire cashier page, including its in-memory token and cart.
    @web.go("about:blank")
    network(false)
    @web.go(@origin+"/caja?tarea=1")
    @web.until_js("se requiere acceso de caja de nuevo","return !document.querySelector('#login').hidden && document.querySelector('#workspace').hidden")
    @web.type("#token",@cash+ENTER)
    @web.until_js("caja reabierta sobre el intento anterior",<<~'JS')
      return !document.querySelector('#workspace').hidden && !document.querySelector('#retry').hidden &&
        document.querySelector('#checkout').hidden && document.querySelector('#itemCount').textContent==='1 ejemplar' &&
        document.querySelector('#recoveryText').textContent.includes('Tarjeta de débito');
    JS
    assert(stored("pendiente")==pending && stored("carrito")==cart,"misma clave, cuerpo, carrito y ámbito después de reabrir")
    @web.click("#retry")
    @web.until_js("ticket confirmado tras un reintento",<<~'JS')
      return !document.querySelector('#ticket').hidden && !document.querySelector('#checkout').hidden &&
        document.querySelector('#retry').hidden && document.querySelector('#itemCount').textContent==='0 ejemplares';
    JS
    assert(stored("pendiente").nil?,"se retiró el intento confirmado")
    paper=@web.js("return document.querySelector('#paper').textContent")
    sale=paper[/^Folio ([a-f0-9-]{36})$/,1]
    assert(sale && paper.include?("Tarjeta de débito $120.00"),"ticket de tarjeta recuperado")
    @web.click("#shiftMenu summary")
    @web.type("#cash","30"+ENTER)
    @web.until_js("cierre sin diferencia","return document.querySelector('#turn').textContent==='Turno cerrado' && document.querySelector('#status').textContent.includes('Diferencia $0.00')")
    totals=db.one("SELECT (SELECT count(*) FROM sales) AS sales,(SELECT count(*) FROM payments) AS payments,(SELECT count(*) FROM movements WHERE source_kind='venta') AS outputs,(SELECT sum(quantity) FROM stock) AS stock")
    assert(totals=={"sales"=>1,"payments"=>1,"outputs"=>1,"stock"=>0},"un ticket, un pago y una salida")
    ticket=db.one(<<~SQL)
      SELECT s.id,s.total,p.method,p.amount,m.delta,t.opening,t.counted,t.closed
      FROM sales s JOIN shifts t ON t.id=s.shift JOIN payments p ON p.sale=s.id
      JOIN movements m ON m.source_kind='venta' AND m.source_id=s.id
    SQL
    assert(ticket && ticket["id"]==sale,"el folio impreso coincide con el único asiento de venta")
    expected={"total"=>12000,"method"=>"tarjeta","amount"=>12000,"delta"=>-1,"opening"=>3000,"counted"=>3000}
    expected.each do |field,value|
      actual=ticket.fetch(field)
      assert(actual==value,"#{field}: se esperaba #{value.inspect}, se recibió #{actual.inspect} (#{actual.class})")
    end
    assert(ticket["closed"],"turno cerrado en servidor")
    # Header bytes can be stored as a SQLite blob depending on the WEBrick version.
    # Compare the original request key byte for byte in Ruby, independent of that storage class.
    response=db.rows("SELECT request_key,response FROM requests").find{|r|r["request_key"].b==key.b}
    assert(response,"el servidor conservó la clave exacta del intento sin red")
    assert(JSON.parse(response.fetch("response")).fetch("id")==sale,"el reintento devolvió el mismo folio que el ticket")
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-red-") do |tmp|
    NetworkOutageRehearsal.new(tmp,tmp).run do |suite,version|
      suite.verify_outage
      partial=suite.verify_stalled_receipt
      puts JSON.generate({chromium:version,interrupcion:"HTTP sin conexión en el navegador",intentos_recibidos_sin_red:0,
        respuesta_parcial:partial,reintentos:1,tickets:1,pagos_tarjeta:1,importe_centavos:12000,salidas:1,existencia_final:0,diferencia_centavos:0})
    end
  end
end
