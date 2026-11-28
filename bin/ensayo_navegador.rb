# Usage: ruby bin/ensayo_navegador.rb /absolute/private/screenshot-directory
# Override CHROMIUM_BINARY and CHROMEDRIVER_BINARY for another matching pair.
# Requires the same Ruby, WEBrick and sqlite3 adapter used by the local app.
require "base64"
require "digest"
require "fileutils"
require "json"
require "net/http"
require "open3"
require "rbconfig"
require "securerandom"
require "socket"
require "tmpdir"
require "timeout"
require "io/nonblock"
require_relative "../db"

class Driver
  ELEMENT = "element-6066-11e4-a52e-4f735466cecf"
  def initialize(port)
    @port = port
    @session = nil
  end

  def request(method,path,data=nil)
    client = Net::HTTP.new("127.0.0.1",@port,nil)
    client.open_timeout = 3
    # ChromeDriver's own browser launch deadline can exceed an ordinary command.
    client.read_timeout = path=="/session" ? 90 : 25
    req = Net::HTTP.const_get(method.capitalize).new(path)
    if data
      req["Content-Type"] = "application/json"
      req.body = JSON.generate(data)
    end
    response = client.request(req)
    result = JSON.parse(response.body).fetch("value")
    unless response.is_a?(Net::HTTPSuccess)
      raise "WebDriver #{method} #{path}: #{result.fetch("error","error")} · #{result.fetch("message","")[0,350]}"
    end
    result
  end

  def open(binary,profile)
    options = {binary:binary,args:[
      "--user-data-dir="+profile, "--window-size=1440,1100",
      "--remote-debugging-pipe", "--disable-gpu", "--disable-background-networking",
      "--disable-extensions", "--disable-sync", "--no-first-run"
    ]}
    caps = {"browserName"=>"chrome","goog:chromeOptions"=>options}
    result = request("post","/session",{capabilities:{alwaysMatch:caps}})
    @session = result.fetch("sessionId")
    result.fetch("capabilities").fetch("browserVersion")
  end

  def call(method,route,data=nil)
    request(method,"/session/"+@session+route,data)
  end
  def go(url)
    call("post","/url",{url:url})
  end
  def element(css)
    call("post","/element",{using:"css selector",value:css}).fetch(ELEMENT)
  end
  def click(css)
    call("post","/element/"+element(css)+"/click",{})
  end
  def type(css,value,clear:true)
    prefix = "/element/"+element(css)
    call("post",prefix+"/clear",{}) if clear
    call("post",prefix+"/value",{text:value,value:value.chars})
  end
  def js(script,*args)
    call("post","/execute/sync",{script:script,args:args})
  end
  def viewport(width,height)
    params={width:width,height:height,deviceScaleFactor:1,mobile:false}
    emulate("Emulation.setDeviceMetricsOverride",params)
  end
  def emulate(method,params)
    call("post","/goog/cdp/execute",{cmd:method,params:params})
  end
  def press(key,code,keycode,text=nil)
    event={key:key,code:code,windowsVirtualKeyCode:keycode}
    down=text ? event.merge(type:"keyDown",text:text,unmodifiedText:text) : event.merge(type:"rawKeyDown")
    emulate("Input.dispatchKeyEvent",down)
    emulate("Input.dispatchKeyEvent",event.merge(type:"keyUp"))
  end
  def until_js(label,script,*args)
    limit = Process.clock_gettime(Process::CLOCK_MONOTONIC)+15
    loop do
      value = js(script,*args)
      return value if value
      if Process.clock_gettime(Process::CLOCK_MONOTONIC)>=limit
        message = js("return ['message','status','scanState'].map(id=>document.getElementById(id)?.textContent).filter(Boolean).join(' / ')")
        raise "Tiempo agotado: #{label}. #{message}"
      end
      sleep 0.1
    end
  end
  def shot(path)
    bytes = Base64.strict_decode64(call("get","/screenshot"))
    raise "Captura inválida" unless bytes.start_with?("\x89PNG\r\n\x1a\n".b)
    File.open(path,"wb",0600){|f|f.write(bytes)}
  end
  def close
    call("delete","") if @session
  end
end

# chrome-headless-shell exposes page targets over CDP. Some ChromeDriver
# versions look exclusively for tab targets when creating a WebDriver session.
class PipeDriver < Driver
  def initialize(log)
    @log=log
    @sequence=0
  end
  def open(binary,profile)
    read_command,@send_command=IO.pipe
    @read_message,write_message=IO.pipe
    # Chromium expects blocking file descriptors. Recent Ruby versions create
    # nonblocking pipes and Chrome can otherwise treat EAGAIN as a closed pipe.
    read_command.nonblock=false
    write_message.nonblock=false
    begin
      @pid=Process.spawn(binary,"--remote-debugging-pipe","--disable-gpu","--disable-background-networking",
        "--disable-extensions","--disable-sync","--no-first-run","--window-size=1440,1100","--user-data-dir="+profile,
        3=>read_command,4=>write_message,out:@log,err:@log,pgroup:true)
    ensure
      read_command.close
      write_message.close
    end
    version=command("Browser.getVersion").fetch("product")
    target=command("Target.createTarget",{url:"about:blank"}).fetch("targetId")
    @session=command("Target.attachToTarget",{targetId:target,flatten:true}).fetch("sessionId")
    command("Page.enable")
    command("Runtime.enable")
    version
  end
  def command(method,params={})
    @sequence+=1
    packet={id:@sequence,method:method,params:params}
    packet[:sessionId]=@session if @session && !method.start_with?("Browser.","Target.")
    @send_command.write(JSON.generate(packet)+"\0")
    @send_command.flush
    Timeout.timeout(20) do
      loop do
        message=@read_message.gets("\0")
        raise "Chromium cerró la sesión durante "+method unless message
        parsed=JSON.parse(message.chomp("\0"))
        next unless parsed["id"]==@sequence
        raise "CDP #{method}: #{parsed['error']['message']}" if parsed["error"]
        return parsed.fetch("result")
      end
    end
  rescue Timeout::Error
    raise "Tiempo agotado en Chromium: "+method
  end
  def go(url)
    response=command("Page.navigate",{url:url})
    raise "Falló la navegación: "+response["errorText"] if response["errorText"]
    until_js("navegación a "+url,"return location.href===arguments[0] && document.readyState==='complete'",url)
  end
  def js(script,*args)
    expression="(function(){"+script+"}).apply(null,"+JSON.generate(args)+")"
    value=command("Runtime.evaluate",{expression:expression,returnByValue:true,awaitPromise:true})
    if value["exceptionDetails"]
      raise "Error de navegador: "+value["exceptionDetails"].dig("exception","description").to_s[0,300]
    end
    value.fetch("result")["value"]
  end
  def click(css)
    point=js(<<~'JS',css)
      const e=document.querySelector(arguments[0]);
      if(!e || e.disabled) return null;
      e.scrollIntoView({block:'center',inline:'nearest',behavior:'instant'});
      const r=e.getBoundingClientRect(),x=r.x+r.width/2,y=r.y+r.height/2;
      return r.width && r.height && e.contains(document.elementFromPoint(x,y)) ? {x,y} : null;
    JS
    raise "Control no disponible: "+css unless point
    command("Input.dispatchMouseEvent",point.merge("type"=>"mousePressed","button"=>"left","clickCount"=>1))
    command("Input.dispatchMouseEvent",point.merge("type"=>"mouseReleased","button"=>"left","clickCount"=>1))
  end
  def emulate(method,params)
    command(method,params)
  end
  def type(css,value,clear:true)
    focused=js(<<~'JS',css,clear)
      const e=document.querySelector(arguments[0]);
      if(!e || e.disabled || !e.getClientRects().length) return false;
      e.focus();
      if(arguments[1] && e.select) e.select();
      return document.activeElement===e;
    JS
    raise "Control no disponible: "+css unless focused
    press("Backspace","Backspace",8) if clear
    value.split(/([\uE007\uE034])/).reject(&:empty?).each do |part|
      case part
      when "\uE007" then press("Enter","Enter",13,"\r")
      when "\uE034" then press("F4","F4",115)
      else command("Input.insertText",{text:part})
      end
    end
  end
  def shot(path)
    data=command("Page.captureScreenshot",{format:"png",fromSurface:true}).fetch("data")
    bytes=Base64.strict_decode64(data)
    raise "Captura inválida" unless bytes.start_with?("\x89PNG\r\n\x1a\n".b)
    File.open(path,"wb",0600){|f|f.write(bytes)}
  end
  def close
    @send_command.close if @send_command && !@send_command.closed?
    @read_message.close if @read_message && !@read_message.closed?
    return unless @pid
    begin
      Timeout.timeout(2){Process.waitpid(@pid)}
    rescue Timeout::Error
      Process.kill("TERM",-@pid)
      begin
        Timeout.timeout(2){Process.waitpid(@pid)}
      rescue Timeout::Error
        Process.kill("KILL",-@pid)
        Process.waitpid(@pid)
      end
    rescue Errno::ESRCH,Errno::ECHILD
    end
  end
end

class BrowserRehearsal
  ENTER = "\uE007"
  F4 = "\uE034"
  RUNTIME = "/private/tmp/anaquel-runtime"

  def initialize(tmp,output)
    @tmp,@output = tmp,output
    @dbfile = File.join(tmp,"tienda.sqlite")
    @manager,@cash = [SecureRandom.hex(24),SecureRandom.hex(24)]
    @actors = [[@manager,"Gerencia ficticia","gerencia"],[@cash,"Caja ficticia","caja"]].to_h do |key,user,role|
      [Digest::SHA256.hexdigest(key),{operator:user,role:role,location:"Sala de ensayo"}]
    end
    @children = []
    @browser = ENV.fetch("CHROMIUM_BINARY",RUNTIME+"/chrome-headless-shell-mac-arm64/chrome-headless-shell")
    @driver_binary = ENV.fetch("CHROMEDRIVER_BINARY",RUNTIME+"/chromedriver-mac-arm64/chromedriver")
    @protocol=ENV.fetch("ANAQUEL_BROWSER_PROTOCOL",File.basename(@browser)=="chrome-headless-shell" ? "cdp" : "webdriver")
    raise "Protocolo de navegador desconocido" unless %w[cdp webdriver].include?(@protocol)
  end
  def assert(condition,label)
    raise "Verificación fallida: "+label unless condition
  end
  def port
    TCPServer.open("127.0.0.1",0){|s|s.addr[1]}
  end
  def start(env,log,*argv)
    pid = Process.spawn(env,*argv,out:log,err:log,pgroup:true)
    @children << pid
    pid
  end
  def ready(pid,label)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC)+20
    loop do
      raise "Terminó #{label} antes de estar disponible" if Process.waitpid(pid,Process::WNOHANG)
      begin
        return if yield
      rescue Errno::ECONNREFUSED,Errno::ECONNRESET,EOFError,Net::OpenTimeout,Net::ReadTimeout
        # A process can be alive while the fresh listener is starting.
      end
      raise "Tiempo agotado al iniciar #{label}" if Process.clock_gettime(Process::CLOCK_MONOTONIC)>=deadline
      sleep 0.1
    end
  end
  def run
    (@protocol=="cdp" ? [@browser] : [@browser,@driver_binary]).each { |path| assert(File.executable?(path),File.basename(path)+" disponible") }
    db=Database.new(@dbfile)
    begin
      db.setup
      %w[books stock shifts sales].each{|table|assert(db.one("SELECT COUNT(*) AS n FROM "+table)["n"]==0,"base vacía "+table)}
    ensure
      db.close
    end
    app_port=port
    env={"DATABASE_URL"=>@dbfile,"ANAQUEL_ACTORES"=>JSON.generate(@actors),"BIND"=>"127.0.0.1","PORT"=>app_port.to_s}
    app=start(env,File.join(@tmp,"app.log"),RbConfig.ruby,File.expand_path("../app.rb",__dir__))
    @origin="http://127.0.0.1:"+app_port.to_s
    ready(app,"Anaquel") do
      http=Net::HTTP.new("127.0.0.1",app_port,nil)
      http.open_timeout=1;http.read_timeout=2
      r=http.get("/api/v1/sesion",{"Authorization"=>"Bearer "+@manager})
      r.code=="200" && JSON.parse(r.body)["operator"]=="Gerencia ficticia"
    end
    if @protocol=="cdp"
      @driver_log=File.join(@tmp,"chromium.log")
      @web=PipeDriver.new(@driver_log)
    else
      driver_port=port
      @driver_log=File.join(@tmp,"chromedriver.log")
      driver=start({},File.join(@tmp,"webdriver.log"),@driver_binary,
        "--port="+driver_port.to_s,"--verbose","--log-path="+@driver_log)
      @web=Driver.new(driver_port)
      ready(driver,"ChromeDriver"){@web.request("get","/status")["ready"]}
    end
    begin
      version=@web.open(@browser,File.join(@tmp,"chromium-profile"))
    rescue StandardError
      # Only startup diagnostics are retained. No sign-in or business operation has run.
      if File.file?(@driver_log)
        log_copy=File.join(@output,"navegador-inicio.log")
        FileUtils.cp(@driver_log,log_copy)
        warn "Diagnóstico privado de arranque: #{log_copy}"
      end
      raise
    end
    if block_given?
      yield(self,version)
    else
      manager_flow
      cashier_flow
      management_review
      verify_ledger
      puts JSON.pretty_generate({navegador:version,protocolo:@protocol,base_inicial:"vacía",libros:1,ventas:1,
        tarjeta_centavos:7000,efectivo_centavos:5000,existencia_final:0,diferencia_arqueo_centavos:0,
        fuentes_locales:["Libre Baskerville","Montserrat","Source Code Pro"],impresion:"PDF desde la página de caja",ticket_pdf:@pdf_measurement,capturas:@output})
    end
  ensure
    begin
      @web.close if @web
    rescue StandardError
      # Tear down our isolated process groups even after a failed browser session.
    end
    @children.reverse_each do |pid|
      begin
        Process.kill("TERM",-pid)
        limit=Process.clock_gettime(Process::CLOCK_MONOTONIC)+3
        until Process.waitpid(pid,Process::WNOHANG)
          if Process.clock_gettime(Process::CLOCK_MONOTONIC)>=limit
            Process.kill("KILL",-pid)
            Process.waitpid(pid)
            break
          end
          sleep 0.05
        end
      rescue Errno::ESRCH,Errno::ECHILD
      end
    end
  end

  def fonts
    @web.until_js("fuentes locales cargadas",<<~'JS')
      const families=['Libre Baskerville','Montserrat','Source Code Pro'];
      const expected=['libre-baskerville','montserrat','source-code-pro'].map(slug=>location.origin+'/fonts/'+slug+'.woff2');
      const used=['.wordmark','h1','kbd'].map(s=>getComputedStyle(document.querySelector(s)).fontFamily);
      const fetched=performance.getEntriesByType('resource').map(r=>r.name);
      const faces=Array.from(document.fonts);
      return families.every((family,i)=>used[i].includes(family) && faces.some(f=>f.family.replaceAll('"','')===family && f.status==='loaded') && fetched.includes(expected[i])) &&
        fetched.every(url=>new URL(url).origin===location.origin);
    JS
  end
  def enter_area(path,label)
    @web.go(@origin+(path=="/caja" ? "/caja?tarea=1" : path.sub("/gestion#","/gestion?tarea=1#")))
    @web.until_js("entrada a "+label,"return location.pathname+location.hash===arguments[0] && document.readyState==='complete'",path)
  end
  def enter_management(path,panel)
    enter_area(path,panel)
    @web.type("#credential",@manager+ENTER)
    @web.until_js("sesión de gerencia en "+panel,<<~'JS',panel)
      const panel=document.getElementById(arguments[0]);
      return panel && !panel.hidden && !document.querySelector('#desk').hidden && !document.querySelector('#credential').value;
    JS
  end
  def check_inventory(units)
    @web.until_js("saldo físico y disponible de ENS-001",<<~'JS',units.to_s)
      const rows=Array.from(document.querySelectorAll('#items tbody tr'));
      return rows.some(row=>{
        const cells=Array.from(row.cells,c=>c.innerText.trim());
        return cells[0].includes('Libro de ensayo') && cells[1]==='ENS-001' &&
          cells[2]===arguments[0] && cells[3]===arguments[0] && cells[4]==='0' && cells[5].replace(/[^0-9.-]/g,'')==='120.00';
      });
    JS
  end
  def manager_flow
    enter_management("/gestion#inventario","stock")
    @web.click("#sidebar a[href='/gestion#catalogo']")
    @web.click("#catalogCreate")
    fields={"bookCode"=>"ENS-001","isbn"=>"9780000000002","bookTitle"=>"Libro de ensayo","author"=>"Autora ficticia","price"=>"120","cost"=>"60"}
    fields.each{|id,v|@web.type("#"+id,v)}
    @web.click("#createBook button")
    @web.until_js("alta de libro","return document.querySelector('#message').textContent.includes('Libro guardado')")
    @web.click("#sidebar a[href='/gestion#inventario']")
    @web.type("#lookup","ENS-001"+ENTER)
    check_inventory(0)
    @web.click("#items tbody button")
    @web.type("#units","1")
    @web.type("#reference","ENTREGA-FICTICIA-1")
    @web.type("#reason","Recepción de ensayo")
    @web.click("#movement button")
    @web.until_js("recepción confirmada","return document.querySelector('#movement').hidden && document.querySelector('#pending').hidden && document.querySelector('#message').textContent.includes('Movimiento registrado')")
    @web.type("#lookup","ENS-001"+ENTER)
    check_inventory(1)
    fonts
    @web.shot(File.join(@output,"01-inventario.png"))
  end
  def cashier_flow
    enter_area("/caja","Caja")
    @web.type("#token",@cash+ENTER)
    @web.until_js("sesión de caja","return !document.querySelector('#workspace').hidden && !document.querySelector('#token').value")
    @web.type("#cash","150"+ENTER)
    @web.until_js("turno abierto","return !document.querySelector('#checkout').hidden")
    @web.type("#q","9780000000002"+ENTER)
    @web.until_js("escaneo de último ejemplar","return document.querySelector('#itemCount').textContent==='1 ejemplar' && document.activeElement.id==='q'")
    @web.click("#modeSplit")
    @web.type("#card","70")
    @web.type("#tendered","100")
    @web.until_js("pago mixto","return !document.querySelector('#charge').disabled && document.querySelector('#change').textContent.includes('Cambio') && document.querySelector('#change').textContent.includes('50.00')")
    fonts
    @web.shot(File.join(@output,"02-cobro-mixto.png"))
    check_checkout_layouts
    @web.type("#tendered",F4,clear:false)
    @web.until_js("F4 enfoca cobro","return document.activeElement.id==='charge'")
    @web.type("#charge",ENTER,clear:false)
    @web.until_js("ticket confirmado","return !document.querySelector('#ticket').hidden && document.querySelector('#itemCount').textContent==='0 ejemplares' && !document.querySelector('#checkout').hidden")
    original=@web.js("return document.querySelector('#paper').textContent")
    folio=original[/^Folio ([a-f0-9-]{36})$/,1]
    assert(folio,"folio de ticket")
    @sale_folio=folio
    @sale_time=original.lines.fetch(2).strip
    @web.click("#findTicket summary")
    @web.type("#folio",folio+ENTER)
    @web.until_js("ticket recuperado","return !document.querySelector('#findTicket').open && document.activeElement.id==='print'")
    assert(@web.js("return document.querySelector('#paper').textContent")==original,"ticket recuperado coincide")
    @web.js("window.__printCalls=0; window.print=()=>{window.__printCalls++}")
    @web.click("#print")
    assert(@web.js("return window.__printCalls")==1,"invocación de impresión")
    begin
      @web.emulate("Emulation.setEmulatedMedia",{media:"print"})
      @web.until_js("ticket legible y controles ocultos en la hoja de impresión",<<~'JS',folio)
        const paper=document.querySelector('#paper');
        return matchMedia('print').matches && paper.getClientRects().length && paper.innerText.includes(arguments[0]) &&
          ['header','#print','#payment'].every(selector=>!document.querySelector(selector).getClientRects().length);
      JS
      print_receipt_pdf(original)
    ensure
      @web.emulate("Emulation.setEmulatedMedia",{media:"screen"})
    end
    @web.click("#shiftMenu summary")
    @web.type("#cash","200"+ENTER)
    @web.until_js("cierre sin diferencia","return document.querySelector('#turn').textContent==='Turno cerrado' && document.querySelector('#status').textContent.includes('0.00')")
    @web.shot(File.join(@output,"03-cierre.png"))
  end
  def pdf_readback(path)
    if File.directory?("/System/Library/Frameworks/PDFKit.framework")
      script=<<~'JS'
        ObjC.import('PDFKit');ObjC.import('AppKit');
        function run(argv){
          const doc=$.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(argv[0]));
          const page=doc.pageAtIndex(0),box=page.boundsForBox(0),text=ObjC.unwrap(page.string);
          const attributed=page.attributedString,points=[];
          let inside=true;
          for(let i=0;i<text.length;i++){
            if(!text[i].trim())continue;
            const char=page.characterBoundsAtIndex(i),bounds=char.origin,size=char.size;
            if(size.width>0 && size.height>0)inside=inside && bounds.x>=-0.5 && bounds.y>=-0.5 &&
              bounds.x+size.width<=box.size.width+0.5 && bounds.y+size.height<=box.size.height+0.5;
            const font=attributed.attributeAtIndexEffectiveRange($.NSFontAttributeName,i,null);
            if(font && Number(font.pointSize)>0)points.push(Number(font.pointSize));
          }
          return JSON.stringify({pages:Number(doc.pageCount),width:box.size.width,height:box.size.height,text:text,
            inside:inside,min_pt:Math.min(...points)});
        }
      JS
      output,error,status=Open3.capture3("/usr/bin/osascript","-l","JavaScript","-e",script,path)
      raise "No se pudo leer el PDF con PDFKit: "+error[0,180] unless status.success?
      return JSON.parse(output)
    end
    # Poppler's word coordinates are measured in PDF points at its default scale.
    require "rexml/document"
    output,_,status=Open3.capture3("pdftotext","-bbox",path,"-")
    assert(status.success?,"lectura del PDF con Poppler")
    xml=REXML::Document.new(output)
    pages=REXML::XPath.match(xml,"//*[local-name()='page']")
    page=pages.fetch(0);width=page.attributes["width"].to_f;height=page.attributes["height"].to_f
    words=REXML::XPath.match(page,".//*[local-name()='word']")
    inside=words.all? do |w|
      a=w.attributes
      a["xMin"].to_f>=-0.5 && a["xMax"].to_f<=width+0.5 && a["yMin"].to_f>=-0.5 && a["yMax"].to_f<=height+0.5
    end
    {"pages"=>pages.size,"width"=>width,"height"=>height,"text"=>words.map(&:text).join(" "),"inside"=>inside}
  end

  def print_receipt_pdf(original)
    # @page uses 3 mm margins. Measure the same available width as the paper roll.
    @web.viewport(((80-6)*96/25.4).round,900)
    metrics=@web.js(<<~'JS')
      const ticket=document.querySelector('#ticket'),paper=document.querySelector('#paper');
      return {height:ticket.getBoundingClientRect().height,fontPx:parseFloat(getComputedStyle(paper).fontSize),
        heading:ticket.querySelector('h2').innerText};
    JS
    assert(metrics.fetch("fontPx")*72/96>=9.5,"cuerpo legible del ticket")
    height=(metrics.fetch("height")*25.4/96+8).ceil
    result=@web.emulate("Page.printToPDF",{paperWidth:80/25.4,paperHeight:height/25.4,scale:1,
      marginTop:0,marginRight:0,marginBottom:0,marginLeft:0,displayHeaderFooter:false,printBackground:true,preferCSSPageSize:false})
    bytes=Base64.strict_decode64(result.fetch("data"))
    assert(bytes.start_with?("%PDF-"),"documento PDF de Chromium")
    path=File.join(@output,"ticket-80mm.pdf")
    File.open(path,"wb",0600){|f|f.write(bytes)}
    pdf=pdf_readback(path)
    width=pdf.fetch("width")*25.4/72
    assert((width-80).abs<0.5 && pdf.fetch("pages")==1,"un ticket en un rollo de 80 mm (#{width.round(2)} mm, #{pdf['pages']} páginas)")
    normalize=lambda{|s|s.unicode_normalize(:nfkc).gsub(/\s+/,"")}
    expected=metrics.fetch("heading")+" "+original
    assert(normalize.call(pdf.fetch("text"))==normalize.call(expected),"el PDF contiene exclusivamente el ticket completo")
    assert(pdf.fetch("inside"),"texto del PDF dentro del papel")
    assert(pdf["min_pt"]>=9.5,"tipografía del PDF de al menos 9.5 puntos") if pdf.key?("min_pt")
    @pdf_measurement={"ancho_mm"=>width.round(2),"alto_mm"=>(pdf.fetch("height")*25.4/72).round(2),"paginas"=>pdf.fetch("pages")}
    @pdf_measurement["fuente_minima_pt"]=pdf["min_pt"].round(2) if pdf["min_pt"]
  ensure
    @web.viewport(1440,1100)
  end

  def management_review
    enter_management("/gestion#inventario","stock")
    check_inventory(0)
    @web.click(".wordmark")
    @web.until_js("volver al tablero de gerencia","return location.pathname+location.hash==='/gestion#ventas' && !document.querySelector('#salesDashboard').hidden")
    @web.click("#sidebar a[href='/gestion#informes']")
    @web.until_js("informes accesibles desde Inicio con la misma sesión",<<~'JS')
      return location.pathname+location.hash==='/gestion#informes' && !document.querySelector('#reports').hidden &&
        !document.querySelector('#desk').hidden && document.querySelector('#access').hidden && document.querySelector('#reportName').value==='ventas';
    JS
    @web.until_js("fecha local, folio y pagos del informe de ventas",<<~'JS',@sale_folio,@sale_time)
      const format=new Intl.DateTimeFormat('es-MX',{timeZone:'America/Mexico_City',dateStyle:'short',timeStyle:'short'});
      const date=format.format(new Date(arguments[1]));
      const table=document.querySelector('#result table');
      if(!table || !table.tHead || !table.tBodies[0]) return false;
      const heads=Array.from(table.tHead.rows[0].cells,c=>c.innerText.trim());
      const rows=Array.from(table.tBodies[0].rows,row=>Array.from(row.cells,c=>c.innerText.trim()));
      return ['Fecha y hora','Operación','Medio de pago','Importe (MXN)','Folio'].every((name,i)=>heads[i]===name) &&
        rows.length===2 && [['Efectivo','50.00'],['Tarjeta','70.00']].every(([method,amount])=>rows.some(c=>
          c[0]===date && c[1]==='Venta' && c[2]===method && c[3].replace(/[^0-9.-]/g,'')===amount && c[4]===arguments[0]));
    JS
    @web.shot(File.join(@output,"04-informe-ventas.png"))
    @web.click("#result tbody button[data-source='venta']")
    @web.until_js("ticket de origen con título y ambos pagos",<<~'JS',@sale_folio)
      const dialog=document.querySelector('#reportSource');
      const rows=Array.from(dialog.querySelectorAll('tbody tr'),r=>Array.from(r.cells,c=>c.innerText));
      return dialog.open && dialog.innerText.includes(arguments[0]) && rows.some(r=>r.includes('Libro de ensayo') && r.includes('ENS-001') && r.includes('$120.00')) &&
        rows.some(r=>r.includes('Efectivo') && r.includes('$50.00')) && rows.some(r=>r.includes('Tarjeta') && r.includes('$70.00'));
    JS
    @web.shot(File.join(@output,"05-ticket-de-origen.png"))
    @web.click("#sourceClose")
    choose_report("caja")
    @web.until_js("corte y diferencia de caja en el informe",<<~'JS')
      const table=document.querySelector('#result table');
      if(!table || !table.tBodies[0]?.rows[0]) return false;
      const heads=Array.from(table.tHead.rows[0].cells,th=>th.innerText.trim().toLowerCase());
      const cells=Array.from(table.tBodies[0].rows[0].cells,td=>td.innerText.trim());
      const expected=[['fondo','150.00'],['esperado','200.00'],['contado','200.00'],['diferencia','0.00']];
      return expected.every(([field,amount])=>{
        const index=heads.findIndex(h=>h.includes(field));
        return index>=0 && cells[index].replace(/[^0-9.-]/g,'')===amount;
      });
    JS
    @web.click("#result tbody button[data-source='turno']")
    @web.until_js("diario de turno enlaza el ticket",<<~'JS',@sale_folio)
      return document.querySelector('#sourceTitle').innerText.includes('Caja ficticia') &&
        document.querySelector('#sourceContent button[data-source="venta"]')?.innerText===arguments[0];
    JS
    @web.shot(File.join(@output,"06-diario-turno.png"))
    @web.click("#sourceContent button[data-source='venta']")
    @web.until_js("ticket desde el turno","return document.querySelector('#sourceTitle').innerText==='Ticket de venta' && !document.querySelector('#sourceBack').hidden")
    @web.click("#sourceBack")
    @web.until_js("retorno al mismo turno","return document.querySelector('#sourceTitle').innerText.includes('Caja ficticia') && !document.querySelector('#sourceContent').innerText.includes('Consultando')")
    @web.click("#sourceClose")
    choose_report("valoracion")
    @web.until_js("artículo por título","return document.querySelector('#result tbody button[data-source=\"articulo\"]')?.innerText==='Libro de ensayo'")
    @web.click("#result tbody button[data-source='articulo']")
    @web.until_js("entradas y salidas del mismo artículo",<<~'JS')
      const rows=Array.from(document.querySelectorAll('#sourceContent tbody tr'),r=>Array.from(r.cells,c=>c.innerText));
      return document.querySelector('#sourceTitle').innerText==='Libro de ensayo' && rows.length===2 &&
        rows.some(r=>r[1]==='Recepción' && r[2]==='1') && rows.some(r=>r[1]==='Venta' && r[2]==='-1');
    JS
    @web.shot(File.join(@output,"07-movimientos-articulo.png"))
    @web.click("#sourceClose")
  end
  def choose_report(value)
    ok=@web.js(<<~'JS',value)
      const select=document.querySelector('#reportName');
      if(!Array.from(select.options).some(o=>o.value===arguments[0])) return false;
      select.value=arguments[0];select.dispatchEvent(new Event('change',{bubbles:true}));return true;
    JS
    assert(ok,"opción de informe "+value)
    @web.click("#reportForm button")
  end
  def check_checkout_layouts
    [[1280,900],[390,844]].each do |width,height|
      @web.viewport(width,height)
      @web.until_js("controles alcanzables a #{width} px",<<~'JS',width)
        const width=arguments[0], page=document.documentElement;
        const rect=s=>document.querySelector(s).getBoundingClientRect();
        const basket=rect('.basket'),pay=rect('.payment');
        const fields=['#q','#cart','#total','#card','#tendered','#charge'].map(rect);
        const buttons=['#search button',...Array.from(document.querySelectorAll('.modes label'),(_,i)=>'.modes label:nth-child('+(i+1)+')'),'#charge'];
        return innerWidth===width && page.scrollWidth<=width &&
          fields.every(r=>r.width>0 && r.left>=0 && r.right<=width) &&
          buttons.every(s=>rect(s).height>=44) &&
          (width<768 ? pay.top>=basket.bottom : pay.left>=basket.right);
      JS
      @web.js("document.querySelector('.payment').scrollIntoView({block:'start',behavior:'instant'})") if width==390
      @web.shot(File.join(@output,"02-cobro-mixto-"+width.to_s+".png"))
    end
    @web.viewport(1440,1100)
    @web.js("window.scrollTo(0,0)")
  end
  def verify_ledger
    db=Database.new(@dbfile)
    begin
      assert(db.one("SELECT COUNT(*) AS n FROM sales")["n"]==1,"una sola venta")
      assert(db.one("SELECT COUNT(*) AS n FROM stock WHERE quantity=0")["n"]==1,"stock agotado")
      assert(db.one("SELECT COUNT(*) AS n FROM movements WHERE source_kind='venta' AND delta=-1")["n"]==1,"una salida por venta")
      payments=db.rows("SELECT method,amount FROM payments").to_h{|r|[r["method"],r["amount"]]}
      assert(payments=={"efectivo"=>5000,"tarjeta"=>7000},"medios de pago")
      row=db.one("SELECT opened,closed,opening,counted FROM shifts")
      assert(row && row["closed"] && row["opening"]==15000 && row["counted"]==20000,"arqueo confirmado")
    ensure
      db.close
    end
  end
end

if $PROGRAM_NAME==__FILE__
  abort "Uso: ruby bin/ensayo_navegador.rb /directorio/privado/de/capturas" unless ARGV.size==1
  File.umask(0077)
  base=File.expand_path(ARGV.first)
  FileUtils.mkdir_p(base,mode:0700)
  stat=File.stat(base)
  abort "El directorio de capturas debe ser privado y pertenecer al usuario actual." unless stat.uid==Process.uid && (stat.mode & 0077).zero?
  output=Dir.mktmpdir("anaquel-caja-",base)
  Dir.mktmpdir("anaquel-browser-") { |tmp| BrowserRehearsal.new(tmp,output).run }
end
