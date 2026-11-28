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
