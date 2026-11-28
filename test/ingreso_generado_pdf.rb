# Render the private generated-income rehearsal through its regular print representation.
require_relative "../app"
require_relative "../bin/ensayo_navegador"

if __FILE__==$PROGRAM_NAME
  abort "Uso: ingreso_generado_pdf.rb CARPETA_PRIVADA_DEL_ENSAYO" unless ARGV.size==1
  File.umask(0077)
  dir=ARGV.first
  db=Database.new(File.join(dir,"generado.sqlite"))
  db.rows("PRAGMA query_only=ON")
  record=db.one("SELECT id FROM invoice_requests")
  accounting=Store.new(db,{"role"=>"contabilidad","operator"=>"Ensayo","location"=>"Ensayo fiscal"})
  page=accounting.invoice_request_print(record.fetch("id"))
  Dir.mktmpdir("anaquel-ingreso-pdf") do |tmp|
    html=File.join(tmp,"factura.html")
    File.write(html,page.fetch(:html))
    web=PipeDriver.new(File.join(tmp,"chromium.log"))
    begin
      web.open(ENV.fetch("CHROMIUM_BINARY",BrowserRehearsal::RUNTIME+"/chrome-headless-shell-mac-arm64/chrome-headless-shell"),File.join(tmp,"perfil"))
      web.go("file://"+html)
      web.until_js("factura sellada","return document.querySelector('main')?.innerText.includes(arguments[0]) && !!document.querySelector('svg')",page.fetch(:uuid))
      out=web.emulate("Page.printToPDF",{preferCSSPageSize:true,paperWidth:8.5,paperHeight:11,displayHeaderFooter:false})
      pdf=File.join(tmp,"factura.pdf")
      File.binwrite(pdf,Base64.strict_decode64(out.fetch("data")))
      metric=BrowserRehearsal.allocate.pdf_readback(pdf)
      required=[page.fetch(:uuid),"356.00","Papel de ensayo","Libro de ensayo","16.00","20.00","representación impresa"]
      raise "Página Carta incompleta #{metric.slice('pages','width','height','inside')} campos ausentes #{required.reject{|s|metric.fetch('text').include?(s)}}" unless metric.fetch("pages")==1 && metric.fetch("inside") &&
        metric.values_at("width","height")==[612,792] && required.all?{|s|metric.fetch("text").include?(s)}
      FileUtils.cp(pdf,File.join(dir,"Factura de prueba Anaquel.pdf"))
      puts JSON.generate(metric.slice("pages","inside","width","height").merge("sha256"=>Digest::SHA256.file(pdf).hexdigest))
    ensure
      web.close
      db.close
    end
  end
end
