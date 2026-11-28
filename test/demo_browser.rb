require_relative "../bin/ensayo_navegador"

url=ENV.fetch("ANAQUEL_DEMO_URL","http://127.0.0.1:9393")
binary=ENV.fetch("CHROMIUM_BINARY")
output=ENV.fetch("ANAQUEL_SCREENSHOTS",File.join(Dir.tmpdir,"anaquel-screenshots"))
FileUtils.mkdir_p(output)
Dir.mktmpdir("anaquel-browser-") do |tmp|
  log=File.open(File.join(tmp,"browser.log"),"w")
  driver=PipeDriver.new(log)
  begin
    driver.open(binary,File.join(tmp,"profile"))
    driver.go(url+"/")
    driver.until_js("demo welcome","return !!document.querySelector('.demo-roles button') && !document.querySelector('#signin').hidden")
    driver.shot(File.join(output,"welcome.png"))
    driver.click(".demo-roles button")
    driver.until_js("manager dashboard","return document.querySelector('#signin').hidden && document.querySelector('#workspace-root').innerText.includes('Ventas')")
    raise "Horizontal desktop overflow" if driver.js("return document.documentElement.scrollWidth>innerWidth+1")
    driver.shot(File.join(output,"dashboard.png"))
    driver.command("Page.navigate",{url:url+"/app/ventas?fuente=archivo"})
    driver.until_js("sales without source picker","return !!document.querySelector('.ms-plot') && !document.querySelector('[data-ms=body]').hidden")
    raise "Source selection remains" if driver.js("return !!document.querySelector('[data-ms=source]')")
    raise "Old sales labels" if driver.js("return /jornada|Importes en negativo/.test(document.querySelector('.ms-sales').textContent)")
    driver.command("Page.reload",{ignoreCache:true})
    driver.until_js("session survives reload","return !!document.querySelector('.ms-plot') && document.querySelector('#signin').hidden")
    driver.go(url+"/app/pedidos-proveedor")
    driver.until_js("updated order labels","return [...document.querySelectorAll('.sp-links button')].some(e=>e.textContent==='Nuevo pedido') && [...document.querySelectorAll('.sp-sources a')].some(e=>e.textContent==='Entregas históricas')")
    driver.js("[...document.querySelectorAll('.sp-links button')].find(e=>e.textContent==='Nuevo pedido').click()")
    driver.until_js("new order dialog","return [...document.querySelectorAll('dialog[open] h2')].some(e=>e.textContent==='Nuevo pedido')")
    driver.js("document.querySelector('dialog[open]').close()")
    puts "PASS browser: sales source, labels, order dialog, session reload"
    %w[inventario catalogo pedidos-proveedor apartados consignaciones en-firme precios informes facturacion caja].each do |section|
      driver.go(url+"/app/"+section)
      driver.until_js(section,"return !document.body.innerText.includes('Abriendo Anaquel') && !document.body.innerText.includes('Cargando…')")
      text=driver.js("return document.body.innerText")
      raise "Unavailable section #{section}" if text.match?(/Servicio temporalmente no disponible|No se pudo cargar|Acceso requerido/)
      puts "PASS browser: #{section}"
    end
    driver.go(url+"/app/inicio")
    driver.viewport(390,844)
    driver.until_js("mobile layout","return innerWidth===390")
    raise "Horizontal mobile overflow" if driver.js("return document.documentElement.scrollWidth>innerWidth+1")
    driver.shot(File.join(output,"mobile.png"))
    puts "PASS browser: desktop and mobile layouts"
  ensure
    driver.close
    log.close
  end
end
