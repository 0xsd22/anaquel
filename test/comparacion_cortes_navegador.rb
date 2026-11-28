require_relative "mesa_diario_turno_navegador"

class ParallelCloseBrowser < ShiftJournalBrowser
  PANEL="[data-close-comparison]"
  FIELDS=%w[cobros_efectivo reembolsos_efectivo cobros_tarjeta reembolsos_tarjeta].freeze
  CENTS=[21600,400,40800,800,61200].freeze
  REFERENCE='="Corte,01"'

  def initialize(*args)
    super
    @account=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@account)]={role:"contabilidad",operator:"Contabilidad de prueba",location:"Sala de ensayo"}
  end

  def changes(db)
    checkout_counts(db)+%w[shifts refund_payments shift_terminal_batches].map{|name|db.one("SELECT count(*) AS n FROM "+name).fetch("n")}
  end

  def open_journal(id,query="")
    @web.emulate("Page.navigate",{url:@origin+"/app/informes?tipo=caja&turno="+id+query})
    @web.until_js("diario cargado","const s=document.querySelector('[data-shift-journal]'); return s?.dataset.shiftJournal===arguments[0] && !!s.querySelector('[data-journal-operations] tbody tr,[data-journal-operations] .mo-empty')",id)
  end

  def expand
    assert(@web.js("const d=document.querySelector(arguments[0]); return d && !d.open && d.querySelector('summary').textContent.includes('Comparar con otro corte')",PANEL),"comparación voluntaria en el turno cerrado")
    @web.click(PANEL+" summary")
    @web.until_js("referencia externa disponible","const f=document.querySelector('[data-close-reference]');return f?.getClientRects().length&&!f.disabled")
  end

  def reopen_with_interruption(id)
    @web.js(<<~'JS',id)
      const native=window.fetch.bind(window);
      window.fetch=(url,options)=>{
        const next=new URL(url,location.href);
        if(next.pathname==='/api/v1/informes/fuentes/turno'&&next.searchParams.get('id')===arguments[0]&&
           !next.searchParams.has('pago')&&next.searchParams.get('offset')==='0'){
          window.fetch=native;
          return Promise.resolve(new Response(JSON.stringify({error:"Interrupción de ensayo"}),{status:503}));
        }
        return native(url,options);
      };
    JS
    @web.click(PANEL+" summary")
    sees("Interrupción de ensayo",PANEL)
    assert(@web.js("return !document.querySelector('[data-close-reference],[data-close-csv]')"),"la consulta fallida no hereda datos de otro turno")
    click_text(PANEL,"Volver a consultar")
    @web.until_js("turno recuperado","return !!document.querySelector('[data-close-reference]')?.getClientRects().length")
  end

  def expect_state(expected,exportable)
    @web.until_js("estado de la comparación "+expected,<<~'JS',expected,exportable)
      return document.querySelector('[data-close-verdict]')?.dataset.estado===arguments[0] &&
        !document.querySelector('[data-close-csv]').disabled===arguments[1];
    JS
  end

  def cell_values(key)
    @web.js(<<~'JS',FIELDS+["neto"],key)
      return arguments[0].map(id=>document.querySelector(`[data-close-row="${id}"] [data-close-value="${arguments[1]}"]`)?.dataset.centavos);
    JS
  end

  def fill(data)
    FIELDS.zip(data).each{|field,value|@web.type("[data-close-amount='"+field+"']",value)}
  end

  def verify_download(shift)
    download=@web.js(<<~'JS')
      const create=URL.createObjectURL, click=HTMLAnchorElement.prototype.click;
      let blob, filename;
      try {
        URL.createObjectURL=b=>{blob=b;return create.call(URL,b);};
        HTMLAnchorElement.prototype.click=function(){filename=this.download;};
        document.querySelector('[data-close-csv]').click();
      } finally {URL.createObjectURL=create;HTMLAnchorElement.prototype.click=click;}
      return blob.arrayBuffer().then(bytes=>({filename,bom:[...new Uint8Array(bytes,0,3)],
        text:new TextDecoder('utf-8',{fatal:true}).decode(bytes)}));
    JS
    assert(download.fetch("bom")==[239,187,191] && download.fetch("filename").include?(@shift),"archivo UTF-8 asociado al turno")
    csv=CSV.parse(download.fetch("text"),headers:true)
    assert(csv.headers==%w[turno cajero apertura cierre referencia_externa concepto anaquel_mxn otro_corte_mxn diferencia_mxn],"encabezados de identidad y montos en pesos")
    assert(csv.size==5 && csv.map{|r|r.fetch("concepto")}.uniq.size==5,"cuatro conceptos de cobro y reembolso y un neto")
    rows=csv.to_h{|r|[r.fetch("anaquel_mxn"),r]}
    %w[216.00 4.00 408.00 8.00 612.00].zip(%w[217.25 4.00 406.75 8.00 612.00],%w[-1.25 0.00 1.25 0.00 0.00]).each do |native,external,delta|
      r=rows.fetch(native)
      assert(r.values_at("otro_corte_mxn","diferencia_mxn")==[external,delta],"diferencias por concepto en pesos de "+native)
      assert(r.values_at("turno","cajero","apertura","cierre","referencia_externa")==shift.values_at("id","cashier","opened","closed")+["'"+REFERENCE],"identidad del corte y folio literal en CSV")
    end
  end

  def exercise
    fixture
    db=Database.new(@dbfile)
    manager=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    other=manager.write("turnos/abrir",SecureRandom.uuid,{"opening"=>0}).dig("turno","id")
    manager.write("turnos/cerrar",SecureRandom.uuid,{"shift"=>other,"counted"=>0})
    opened=manager.write("turnos/abrir",SecureRandom.uuid,{"opening"=>0}).dig("turno","id")
    before=changes(db)
    shift=db.one("SELECT id,cashier,opened,closed FROM shifts WHERE id=?",@shift)

    @web.viewport(1280,900)
    @web.go(@origin+"/app/informes?tipo=caja")
    @web.until_js("entrada a informes","return document.querySelector('#key')?.getClientRects().length")
    @web.type("#key",@account+ENTER)
    sees("Gerencia ficticia",".mo-gridtable")
    # The requested grid page has only two mixed payment documents.
    open_journal(@shift,"&pago=mixto&offset_diario=50")
    assert(@web.js("return document.querySelectorAll('[data-journal-operations] tbody tr').length===2"),"diario visible paginado y filtrado")
    expand
    expect_state("pendiente",false)
    @web.until_js("importes del turno completo aunque se vean dos movimientos","return arguments[0].every((id,i)=>document.querySelector('[data-close-row='+id+'] [data-close-value=anaquel]')?.dataset.centavos===String(arguments[1][i]))",FIELDS+["neto"],CENTS)
    @web.type("[data-close-reference]",REFERENCE)
    fill(["217.25","4","406.75","8"])
    expect_state("con_diferencias",true)
    assert(cell_values("diferencia")==%w[-125 0 125 0 0],"dos errores que compensan el neto conservan sus signos")
    verify_download(shift)
    filter("retiro")
    @web.until_js("filtro del retiro aplicado","return document.querySelector('[data-journal-operations] tbody')?.innerText.includes('Retiro ficticio de prueba')")
    assert(@web.js("return document.querySelector('[data-close-reference]').value===arguments[0] && document.querySelector('[data-close-comparison]').open",REFERENCE),"captura conservada al cambiar filtro")
    @web.type("[data-close-amount=reembolsos_tarjeta]","")
    expect_state("pendiente",false)
    @web.type("[data-close-amount=reembolsos_tarjeta]","0")
    expect_state("con_diferencias",true)
    @web.type("[data-close-reference]","")
    expect_state("pendiente",false)
    @web.type("[data-close-reference]","001")
    fill(["216","4","408","8"])
    expect_state("coincide",true)
    assert(cell_values("diferencia")==Array.new(5,"0"),"cada concepto y el neto cuadran")
    @web.viewport(390,844)
    assert(@web.js(<<~'JS'),"campos y montos consultables en móvil sin desplazamiento horizontal")
      const p=document.querySelector('[data-close-comparison]');
      return document.documentElement.scrollWidth<=innerWidth &&
        [...p.querySelectorAll('input,[data-close-value]')].every(el=>{
          const b=el.getBoundingClientRect();return b.width>0&&b.left>=0&&b.right<=innerWidth+1;
        });
    JS
    open_journal(other)
    reopen_with_interruption(other)
    expect_state("pendiente",false)
    assert(@web.js("return [...document.querySelectorAll('[data-close-reference],[data-close-amount]')].every(el=>el.value==='')"),"otro turno comienza sin captura")
    @web.type("[data-close-reference]","0002")
    fill(%w[0 0 0 0]);expect_state("coincide",true)
    open_journal(opened)
    assert(@web.js("return !document.querySelector('[data-close-comparison]')"),"turno abierto no admite comparar cierres")
    @web.click("#account");@web.click("#signout")
    @web.until_js("fin de la sesión de contabilidad","return !document.querySelector('#signin').hidden")
    @web.go(@origin+"/app/inicio")
    @web.until_js("formulario de acceso","return document.querySelector('#key')?.getClientRects().length")
    @web.type("#key",@cash+ENTER)
    @web.until_js("inicio de caja","return !!document.querySelector('#tasks .work-number')")
    @web.emulate("Page.navigate",{url:@origin+"/app/informes?tipo=caja&turno="+@shift})
    @web.until_js("caja no obtiene los importes al abrir el enlace contable","return location.pathname==='/app/inicio' && !!document.querySelector('#tasks .work-number') && !document.querySelector('[data-close-comparison],[data-shift-journal]')")
    assert(changes(db)==before,"comparar y descargar respeta todos los movimientos y saldos originales")
    puts "Cotejo de dos cortes en Chromium con cuatro importes, diferencias compensadas, páginas filtradas, recuperación de lectura, acceso por puesto, CSV y móvil."
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-comparar-cortes-"){|dir|ParallelCloseBrowser.new(dir,dir).run{|suite,_|suite.exercise}}
end
