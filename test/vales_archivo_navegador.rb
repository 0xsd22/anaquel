require "csv"
require_relative "mesa_operaciones_navegador"
require_relative "fixtures/archived_vouchers"

class ArchivedVouchersBrowser < MesaOperationCheck
  AREA=".mo-vouchers"
  PATH="/app/informes?tipo=vales_archivo"
  def initialize(tmp,out)
    super
    @office,@warehouse=2.times.map{SecureRandom.hex(20)}
    [[@office,"contabilidad"],[@warehouse,"almacen"]].each do |key,role|
      @actors[Digest::SHA256.hexdigest(key)]={operator:"Ensayo "+role,role:role,location:"Sala de ensayo"}
    end
  end

  def sign_in(path,key)
    @web.go(@origin+path)
    @web.until_js("acceso individual","return document.querySelector('#signin') && !document.querySelector('#signin').hidden")
    @web.type("#key",key+ENTER)
  end

  def sign_out
    @web.click("#account");@web.click("#signout")
    @web.until_js("salida","return !document.querySelector('#signin').hidden")
  end

  def exercise
    db=Database.new(@dbfile)
    @web.viewport(1280,880);sign_in("/app/informes",@office)
    @web.until_js("enlace desde informes","return !!document.querySelector('.mo-report-picker a[href*=vales_archivo]')")
    @web.click(".mo-report-picker a[href*=vales_archivo]")
    sees("aún no está publicado",AREA)
    assert(@web.js("return !document.querySelector('[data-voucher-csv]') && !document.querySelector('.mo-vouchers tbody')"),"archivo ausente sin cifras ni exportación")
    ArchivedVoucherFixture.seed(db,location:"Sala de ensayo")
    @web.command("Page.reload",{ignoreCache:true})
    @web.until_js("primera página del archivo","return document.querySelectorAll('.mo-vouchers tbody tr').length===50")
    @web.click(".mo-vouchers .mo-pages a")
    @web.until_js("página siguiente","return new URL(location.href).searchParams.get('offset')==='50' && document.querySelector('.mo-vouchers td')")
    position=@web.js("const b=document.querySelector('[data-sort=importe]');b.scrollIntoView({block:'center'});b.focus({preventScroll:true});return b.getBoundingClientRect().top")
    @web.press("Enter","Enter",13,"\r")
    @web.until_js("orden aplicado a las 53 emisiones desde la segunda página",<<~'JS',position)
      const table=document.querySelector('.mo-vouchers table'),b=table?.querySelector('[data-sort=importe]');
      return table?.tBodies[0].rows.length===50 && table.tBodies[0].rows[0].textContent.includes('7001') &&
        table.tBodies[0].rows[1].textContent.includes('7002') && b.closest('th').getAttribute('aria-sort')==='ascending' &&
        document.activeElement===b && Math.abs(b.getBoundingClientRect().top-arguments[0])<=4 && !new URL(location.href).searchParams.has('offset');
    JS
    @web.type("[data-sort=importe]",ENTER,clear:false)
    @web.until_js("orden inverso con cantidades sin registrar al final","return document.querySelector('.mo-vouchers tbody tr')?.textContent.includes('7002') && document.querySelector('[data-sort=importe]').closest('th').getAttribute('aria-sort')==='descending'")
    assert(@web.js("return document.querySelector('.mo-vouchers tbody').textContent.includes('Vale de canjeo') && document.querySelector('.mo-vouchers tbody').textContent.includes('Vale de descuento')"),"tipos documentales del vale legibles")
    @web.type(".mo-vouchers [name=numdoc]","42"+ENTER)
    @web.until_js("dos emisiones con un mismo impreso","return document.querySelectorAll('.mo-vouchers tbody tr').length===2 && document.querySelector('.mo-vouchers tbody').textContent.includes('7001') && document.querySelector('.mo-vouchers tbody').textContent.includes('7002') && !new URL(location.href).searchParams.has('offset')")
    assert(@web.js("return document.querySelector('.mo-vouchers tbody').textContent.includes('-10.1250') && document.querySelector('.mo-vouchers tbody').textContent.includes('125.4000')"),"signo y cuatro decimales de origen")
    @web.viewport(390,844)
    @web.click(".mo-vouchers .mo-sort-toggle")
    @web.type("[data-sort=vencimiento]",ENTER,clear:false)
    @web.until_js("ordenación del vencimiento por teclado en móvil","const b=document.querySelector('[data-sort=vencimiento]');return document.activeElement===b && b.closest('th').getAttribute('aria-sort')==='ascending' && document.querySelector('.mo-vouchers .mo-sort-toggle').getAttribute('aria-expanded')==='true' && b.getClientRects().length>0")
    @web.js("const f=document.querySelector('.mo-vouchers form');f.elements.registro.value='historico';f.elements.vencimiento.value='posterior';f.requestSubmit()")
    @web.until_js("estado del registro y vencimiento combinados","return document.querySelectorAll('.mo-vouchers tbody tr').length===1 && document.querySelector('.mo-vouchers tbody').textContent.includes('7002')")
    @web.click(".mo-vouchers td summary");sees("Albarán 8102",AREA)
    assert(@web.js("return document.documentElement.scrollWidth<=innerWidth && !document.querySelector('[data-voucher-source]')"),"sin desbordar o enlazar a un detalle no publicado en la base de prueba")
    @web.js(<<~'JS')
      const real=window.fetch.bind(window),create=URL.createObjectURL,click=HTMLAnchorElement.prototype.click;let blob;
      window.fetch=(raw,...args)=>{const url=new URL(raw,location);if(url.pathname.endsWith('/vales.csv'))window.voucherRequest=url.search;return real(raw,...args);};
      URL.createObjectURL=v=>{blob=v;return create.call(URL,v)};
      HTMLAnchorElement.prototype.click=function(){HTMLAnchorElement.prototype.click=click;URL.createObjectURL=create;blob.text().then(text=>window.voucherCsv=text);};
    JS
    @web.click("[data-voucher-csv]")
    @web.until_js("CSV de toda la selección","return !!window.voucherCsv")
    csv=CSV.parse(@web.js("return window.voucherCsv").sub(/\A\uFEFF/,""),headers:true)
    assert(csv.length==1 && csv.first.fields.include?("7002") && csv.first.fields.include?("125.4000"),"CSV exacto del histórico filtrado")
    assert(@web.js("const p=new URLSearchParams(window.voucherRequest);return p.get('numdoc')==='42' && p.get('registro')==='historico' && p.get('vencimiento')==='posterior' && p.get('orden')==='vencimiento' && p.get('direccion')==='asc' && !p.has('offset')"),"los filtros de la pantalla se aplican a la exportación completa")
    @web.type(".mo-vouchers [name=albaran]","999999999"+ENTER);sees("Sin vales para esta búsqueda.",AREA)
    @web.click(".mo-vouchers form a")
    @web.type(".mo-vouchers [name=albaran]","7001"+ENTER);sees("-10.1250",AREA)
    # SQLite lacks the separate published commercial-document projection. Simulate only this optional detail.
    @web.js(<<~'JS')
      const real=window.fetch.bind(window);
      window.fetch=async(raw,opts)=>{
        const url=new URL(raw,location);
        if(url.pathname==='/api/v1/historia/fuentes/documento'){
          window.voucherOpened=url.search;
          return new Response(JSON.stringify({resumen:{albaran:'7001',folio:'42',tipo:'VA',dia:'2025-10-03',importe:'-10.1250'},filas:[{linea:1,titulo:'Partida ficticia',cantidad:'-1',importe:'-10.1250'}],siguiente:false}));
        }
        const resp=await real(raw,opts);
        if(url.pathname==='/api/v1/historico/vales' && resp.ok){const j=await resp.json();j.filas.forEach(r=>{if(r.albaran_emision==='7001')r.detalle_emision=true});return new Response(JSON.stringify(j));}
        return resp;
      };
      document.querySelector('.mo-vouchers form').requestSubmit();
    JS
    @web.until_js("documento de emisión disponible","return !!document.querySelector('[data-voucher-source]')")
    @web.type("[data-voucher-source]",ENTER,clear:false)
    @web.until_js("partida exacta con teclado","return document.querySelector('.mo-voucher-document')?.open && document.querySelector('.mo-voucher-document').textContent.includes('Partida ficticia') && new URLSearchParams(window.voucherOpened).get('albaran')==='7001'")
    @web.press("Escape","Escape",27)
    @web.until_js("vuelta al folio sin perder la consulta","return !document.querySelector('.mo-voucher-document').open && document.activeElement.hasAttribute('data-voucher-source') && document.querySelector('[name=albaran]').value==='7001'")
    sign_out;sign_in(PATH,@manager);sees("Vales del archivo",AREA+" h1")
    sign_out;sign_in("/app/informes",@warehouse)
    @web.until_js("informes de almacén","return !!document.querySelector('.mo-report-picker')")
    assert(@web.js("return !document.querySelector('.mo-report-picker a[href*=vales_archivo]')"),"acceso restringido")
    @web.go(@origin+PATH);sees("requiere acceso de contabilidad o gerencia",AREA)
    puts "Vales del archivo: acceso por rol, ausencia de publicación, folio repetido, importes con signo, filtros, páginas, CSV, vínculo opcional y navegación a 390/1280 px."
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-vales-"){|tmp| ArchivedVouchersBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
