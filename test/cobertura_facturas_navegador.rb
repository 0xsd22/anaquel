require_relative "mesa_operaciones_navegador"
require_relative "fixtures/invoice_coverage"
require "csv"

class InvoiceCoverageBrowser < MesaOperationCheck
  def initialize(tmp,out)
    super
    @account=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@account)]={operator:"Contabilidad de ensayo",role:"contabilidad",location:"Sala de ensayo"}
  end

  def exercise
    db=Database.new(@dbfile)
    InvoiceCoverageFixture.seed(db,location:"Sala de ensayo")
    (5..59).each do |id|
      db.rows("INSERT INTO pilot_hist_cobertura_facturas VALUES(?,?,?,?,?,?,?,?,?,?)","Sala de ensayo",id,
        "2026-11-01","ENSAYO",id.to_s,"15.7500",nil,"sin_xml",0,nil)
    end
    db.rows("UPDATE pilot_hist_cobertura_publicacion SET cabeceras=59")
    # SQLite has no migrated-history session flag. Exercise the real coverage API, CSV and authorization.
    @web.command("Page.addScriptToEvaluateOnNewDocument",{source:<<~'JS'})
      const real=window.fetch.bind(window);
      window.fetch=async(input,options)=>{
        const res=await real(input,options);
        const path=new URL(input,location.origin).pathname;
        if(path==='/api/v1/historia/cobertura-facturas.csv' && res.ok)window.lastDownload=await res.clone().text();
        if(path==='/api/v1/sesion' && res.ok){
          const member=await res.json();
          return new Response(JSON.stringify({...member,historia_migrada:member.role==='contabilidad'}),{headers:{'Content-Type':'application/json'}});
        }
        return res;
      };
      const realClick=HTMLAnchorElement.prototype.click;
      HTMLAnchorElement.prototype.click=function(){
        if(!this.download || !this.href.startsWith('blob:'))return realClick.call(this);
        window.fileName=this.download;
      };
    JS
    @web.go(@origin+"/app/facturacion");@web.type("#key",@account+ENTER)
    click_text(".invoice-archive-nav","Facturas históricas y XML")
    sees("58 facturas",".coverage-actions")
    assert(@web.js("return document.querySelectorAll('.coverage-table tbody tr').length===50 && document.querySelector('.global-cards').innerText.includes('59')"),"totales del corte y primera página pendiente")
    click_text(".coverage-panel nav","Siguiente")
    sees("51–58 de 58",".coverage-panel nav")
    click_text(".coverage-panel","Exportar CSV");sees("Descarga iniciada.",".coverage-actions")
    @web.until_js("CSV descargado","return typeof window.lastDownload==='string' && window.fileName==='facturas-historicas.csv'")
    csv=CSV.parse(@web.js("return window.lastDownload"),headers:true)
    assert(csv.size==58 && csv.none?{|r|r["estado"]=="verificada"},"exportación de todas las filas filtradas incluso al abrirla desde la segunda página")
    @web.click(".coverage-table th button[data-sort=importe_origen]")
    @web.until_js("orden ascendente de la selección completa",<<~'JS')
      const head=document.querySelector('.coverage-table th:nth-child(3)');
      return head?.getAttribute('aria-sort')==='ascending' &&
        document.querySelector('.coverage-table tbody tr td:nth-child(3)').textContent==='-12.25';
    JS
    @web.viewport(390,844)
    @web.js(<<~'JS')
      const f=document.querySelector('.coverage-filters');f.elements.q.value='FC-2';
      f.elements.desde.value='2026-02-03';f.elements.hasta.value='2026-02-03';f.requestSubmit();
    JS
    sees("Revisar 2 coincidencias",".coverage-table")
    assert(@web.js("return document.querySelectorAll('.coverage-table tbody tr').length===1 && !document.querySelector('.coverage-table [aria-label^=Descargar]') && document.documentElement.scrollWidth<=innerWidth"),"coincidencia por revisar sin descarga y sin desplazamiento horizontal")
    click_text(".coverage-table","Revisar 2 coincidencias")
    sees("Diferencia de moneda o importe",".coverage-candidates");sees("9.00 USD",".coverage-candidates")
    assert(@web.js("return document.querySelectorAll('.coverage-matches li').length===2 && !document.querySelector('.coverage-candidates a[download]') && !document.querySelector('.coverage-candidates').textContent.includes('Descargar') && document.documentElement.scrollWidth<=innerWidth"),"XML candidatos, moneda y motivo en móvil sin originales atribuibles")
    click_text(".coverage-candidates","Cerrar")
    @web.go(@web.js("return location.href"));sees("FC 2",".coverage-table")
    assert(@web.js("return document.querySelector('.coverage-filters [name=desde]').value==='2026-02-03'"),"filtros conservados al recargar")
    @web.js(<<~'JS')
      const f=document.querySelector('.coverage-filters');f.elements.q.value='000000000abc';
      f.elements.estado.value='todas';f.elements.desde.value='';f.elements.hasta.value='';f.requestSubmit();
    JS
    sees("XML verificado",".coverage-table")
    assert(@web.js("return !document.querySelector('.coverage-table .mo-link') && document.querySelector('.coverage-table tbody').textContent.includes('000000000ABC')"),"búsqueda por UUID y permiso independiente para descargar el original")
    @web.type(".coverage-filters input[type=search]","FOLIO-AUSENTE"+ENTER);sees("No hay facturas en esta selección.",".coverage-panel")
    click_text(".coverage-panel","Limpiar");sees("58 facturas",".coverage-actions")
    puts "Facturas históricas en Chromium: filtros, fecha, UUID, estado, orden global, paginación, CSV filtrado y móvil."
  ensure
    db&.close
  end
end
if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-cobertura-web-"){|dir|InvoiceCoverageBrowser.new(dir,dir).run{|suite,_|suite.exercise}}
end
