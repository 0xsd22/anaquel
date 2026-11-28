# Synthetic archive responses for published, missing and exceptional cases; native sign-in and navigation.
require_relative "mesa_operaciones_navegador"

class GlobalInvoicesBrowser < MesaOperationCheck
  XML='<cfdi>Factura sintética 002</cfdi>'.freeze
  def initialize(tmp,out)
    super
    @account=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@account)]={operator:"Contabilidad ficticia",role:"contabilidad",location:"Sala de ensayo"}
  end

  def install
    script=<<~'JS'
      const fx=window.fixtureGlobals={enabled:true,failure:false,corrupt:false,saved:[],requests:[]};
      const orig=window.fetch.bind(window),sample=XML_FIXTURE,identity=SHA_FIXTURE,archive='a'.repeat(64);
      const json=(o,status=200)=>new Response(JSON.stringify(o),{status,headers:{'Content-Type':'application/json'}});
      const click=HTMLAnchorElement.prototype.click;
      HTMLAnchorElement.prototype.click=function(){if(this.download){fx.saved.push(this.download);return;}return click.call(this);};
      window.fetch=async(input,options)=>{
        const url=new URL(input,location.origin),p=url.pathname,args=url.searchParams;
        if(p==='/api/v1/sesion'){
          const response=await orig(input,options);if(!response.ok)return response;
          const member=await response.json();return json({...member,historia_migrada:member.role==='contabilidad'});
        }
        if(!p.startsWith('/api/v1/historia'))return orig(input,options);
        fx.requests.push({p,args:Object.fromEntries(args),auth:!!options?.headers?.Authorization,cache:options?.cache});
        if(p==='/api/v1/historia')return json({facturas_globales:fx.enabled});
        if(p.endsWith('/notas-credito'))return json({publicado:false,total:0,filas:[],siguiente:false});
        if(p.endsWith('/facturas-globales.csv'))return new Response('importe_xml,diferencia\n21.5678,1.5678\n',{headers:{'Content-Type':'text/csv'}});
        if(p.endsWith('/xml-original'))return new Response(fx.corrupt?'Alterado':sample,{headers:{'Content-Type':'application/xml'}});
        if(p.endsWith('/facturas-globales')){
          if(fx.failure)return json({error:'Archivo no disponible en el ensayo.'},503);
          const first={archivo_sha:archive,huella_xml:identity,ordinal:1,serie_xml:'FG',folio_xml:'002',albaran_rt:'8501',folio_rt:'R-002',dia_xml:'2026-04-02',version:'4.0',
            folio_ticket:'008',albaran:'7900',dia_ticket:'2026-04-01',estado:'diferencia_mayor_un_centavo',conceptos:2,candidatos_cn:1,
            importe_ticket_origen:'20.0000',importe_xml:'21.5678',diferencia_xml_menos_ticket:'1.5678',importe_conceptos_xml:'25.0000',
            descuento_xml:'4.0000',traslados_xml:'0.5678',retenciones_xml:'0.0000',importe_partidas_origen:'20.0000',importe_cobros_origen:'20.0000'};
          const missing={...first,ordinal:2,folio_ticket:'009',albaran:null,estado:'folio_cn_ambiguo',candidatos_cn:2,importe_ticket_origen:null,diferencia_xml_menos_ticket:null};
          const penny={...first,ordinal:3,folio_ticket:'010',estado:'diferencia_hasta_un_centavo',importe_xml:'20.0100',diferencia_xml_menos_ticket:'0.0100'};
          const exact=Array.from({length:50},(_,i)=>({...first,ordinal:i+4,estado:'importe_exacto',folio_ticket:String(100+i),importe_xml:'20.0000',diferencia_xml_menos_ticket:'0.0000'}));
          const severity=args.get('severidad');let rows=severity==='todos'?[first,missing,penny,...exact]:severity==='exacto'?exact:severity==='no_comparable'?[missing]:severity==='centavo'?[penny]:[first];
          rows=rows.filter(r=>['factura','ticket','ordinal','archivo_sha','huella_xml'].every(k=>!args.has(k)||String(r[({factura:'folio_xml',ticket:'folio_ticket'}[k]||k)])===args.get(k)));
          const included=rows.filter(r=>r.albaran),n=included.length,amount=field=>n?included.reduce((s,r)=>s+Number(r[field]),0).toFixed(4):null;
          const totales={facturas:rows.length?1:0,conceptos:rows.length*2,comparables:n,exactos:rows.filter(r=>r.estado==='importe_exacto').length,
            centavo:rows.filter(r=>r===penny).length,mayores:rows.filter(r=>r===first).length,no_comparables:rows.length-n,
            diferencia:amount('diferencia_xml_menos_ticket'),magnitud:amount('diferencia_xml_menos_ticket'),importe_xml_comparable:amount('importe_xml'),importe_tickets_comparables:amount('importe_ticket_origen')};
          const start=Number(args.get('offset')||0);
          return json({publicado:fx.enabled,total:rows.length,filas:rows.slice(start,start+50),totales,siguiente:start+50<rows.length});
        }
        if(p.endsWith('/comprobante') && args.get('huella_xml')===identity && args.get('archivo_sha')===archive)
          return json({resumen:{archivo_sha:archive,huella_xml:identity,serie_xml:'FG',folio_xml:'002',importe_xml:'2580.0000',moneda_xml:'MXN',emision_xml:'2026-04-02'},filas:[],xml_original_disponible:true});
        if(p.endsWith('/documento') && args.get('albaran')==='7900')
          return json({resumen:{albaran:'7900',folio:'008',dia:'2026-04-01',importe:'20.0000'},filas:args.get('seccion')==='cobros'?[{forma:'TARJETA',asiento:'68',importe:'20.0000'}]:[{linea:'1',articulo:'7',titulo:'Cuaderno de ensayo',cantidad:'1',importe:'20.0000'}],siguiente:false});
        return json({error:'Referencia de ensayo inválida'},400);
      };
    JS
    script=script.sub("XML_FIXTURE",JSON.generate(XML)).sub("SHA_FIXTURE",JSON.generate(Digest::SHA256.hexdigest(XML)))
    @web.command("Page.addScriptToEvaluateOnNewDocument",{source:script})
  end

  def link(label,scope=".invoice-work")
    @web.until_js(label,"const a=[...document.querySelectorAll(arguments[0]+' a')].find(e=>e.textContent===arguments[1]);if(!a?.getClientRects().length)return false;a.click();return true;",scope,label)
  end
  def filter(value)
    @web.js("const e=document.querySelector('#global-severity');e.value=arguments[0];e.dispatchEvent(new Event('change'))",value)
  end
  def sign(key)
    @web.until_js("entrada","return !document.querySelector('#signin').hidden");@web.type("#key",key+ENTER)
    sees("Solicitudes de factura",".invoice-work .mesa-card h2")
  end
  def exercise
    install;@web.viewport(1280,900);@web.go(@origin+"/app/facturacion?estado=pendientes");sign(@account)
    link("Facturas globales y tickets",".invoice-archive-nav")
    sees("+1.5678","#invoice-globals tbody")
    assert(@web.js("return document.querySelector('#global-severity').value==='mayor' && fixtureGlobals.requests.some(r=>r.p.endsWith('/facturas-globales')&&r.args.severidad==='mayor')"),"umbral inicial mayor de un centavo")
    @web.click("#invoice-globals [data-sort=diferencia]");sees("+1.5678","#invoice-globals tbody")
    @web.type("#invoice-globals input[type=search]","002"+ENTER);sees("+1.5678","#invoice-globals tbody")
    click_text("#invoice-globals","Exportar CSV")
    @web.until_js("exportación completa en el orden y filtro activos","const req=fixtureGlobals.requests.find(r=>r.p.endsWith('.csv'));return req?.auth && req.args.factura==='002' && req.args.severidad==='mayor' && req.args.ordenar==='diferencia' && !('offset' in req.args) && fixtureGlobals.saved.includes('anaquel-facturas-globales.csv')")
    link("FG 002","#invoice-globals tbody");sees("2580.00 MXN",".global-source");sees("21.5678 MXN",".global-cards")
    @web.js("fixtureGlobals.corrupt=true");click_text(".global-source","Descargar XML original");sees("no coincide",".global-source")
    assert(@web.js("return !fixtureGlobals.saved.some(s=>s.endsWith('.xml'))"),"XML incorrecto descartado")
    @web.js("fixtureGlobals.corrupt=false");click_text(".global-source","Descargar XML original");sees("Descarga iniciada.",".global-source")
    assert(@web.js("const r=fixtureGlobals.requests.filter(x=>x.p.endsWith('/xml-original')).at(-1);return r.auth && r.cache==='no-store' && fixtureGlobals.saved.includes('cfdi-'+r.args.huella_xml+'.xml')"),"descarga autenticada y verificada")
    link("Ticket CN",".global-tabs");sees("Cuaderno de ensayo",".global-source")
    link("Cobros",".global-source");sees("TARJETA",".global-source");sees("Asiento 68",".global-source")
    link("Volver al cotejo de tickets");sees("+1.5678","#invoice-globals tbody")
    @web.viewport(390,844);filter("no_comparable");sees("Folio con varios tickets CN","#invoice-globals tbody")
    assert(@web.js("return !document.querySelector('#invoice-globals tbody tr').cells[2].querySelector('a') && document.documentElement.scrollWidth<=innerWidth"),"folio ambiguo sin vínculo inventado, legible a 390 px")
    filter("centavo");sees("+0.01","#invoice-globals tbody")
    filter("todos");link("Siguiente","#invoice-globals nav");sees("Página 2","#invoice-globals nav")
    assert(@web.js("return document.querySelectorAll('#invoice-globals tbody tr').length===3 && location.search.includes('pagina_global=50')"),"segunda página del mismo filtro")
    @web.type("#invoice-globals input[type=search]","SIN-DATOS"+ENTER);sees("No hay pares para esta selección.","#invoice-globals")
    @web.js("fixtureGlobals.failure=true");filter("todos");sees("Archivo no disponible","#invoice-globals [role=alert]")
    @web.js("fixtureGlobals.failure=false");click_text("#invoice-globals","Volver a consultar");sees("No hay pares para esta selección.","#invoice-globals")
    link("Volver a las solicitudes");sees("Solicitudes de factura",".invoice-work .mesa-card h2")
    assert(@web.js("return document.querySelector('#invoice-state').value==='pendientes'"),"estado nativo de solicitudes conservado")
    @web.click("#account");@web.click("#signout");sign(@manager)
    assert(@web.js("return !document.querySelector('.invoice-archive-nav')"),"sucursal sin historia oculta el cotejo")
    puts "Facturas globales: filtros, cifras exactas, orden y CSV, original XML verificado y ticket/cobros, excepción sin vínculo y móvil."
  end
end
if $PROGRAM_NAME==__FILE__
  File.umask(0077);Dir.mktmpdir("anaquel-globales-"){|tmp|GlobalInvoicesBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
