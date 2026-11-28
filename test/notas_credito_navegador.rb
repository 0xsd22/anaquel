# Real staff login, workspace and native requests. Only the archive responses are synthetic.
require_relative "mesa_operaciones_navegador"

class ArchivedCreditBrowser < MesaOperationCheck
  def initialize(tmp,output)
    super
    @account=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@account)]={role:"contabilidad",operator:"Contabilidad de ensayo",location:"Sala de ensayo"}
  end
  def archive_fixture
    @web.command("Page.addScriptToEvaluateOnNewDocument",{source:<<~'JS'})
      const originalFetch=window.fetch.bind(window),reply=(value,status=200)=>new Response(JSON.stringify(value),{status,headers:{"Content-Type":"application/json"}});
      const fx=window.testCredit={state:"ready",archive:"a".repeat(64),note:"b".repeat(64),invoice:"c".repeat(64),calls:[]};
      window.fetch=async(input,options)=>{
        const u=new URL(input,location.origin),params=u.searchParams,path=u.pathname;
        if(path==="/api/v1/sesion"){
          const r=await originalFetch(input,options);if(!r.ok)return r;
          const member=await r.json();return reply({...member,historia_migrada:member.role==="contabilidad"});
        }
        if(!path.startsWith("/api/v1/historia/fuentes/"))return originalFetch(input,options);
        const mode=path.split("/").at(-1),offset=Number(params.get("offset")||0);
        fx.calls.push([mode,params.get("archivo_sha"),params.get("huella_xml"),params.get("albaran")]);
        const row={archivo_sha:fx.archive,egreso_sha:fx.note,ingreso_sha:fx.invoice,tipo_relacion:"01",
          egreso_serie:"NC",egreso_folio:"004",egreso_fecha:"2026-03-11T10:15:12",egreso_importe:"35.2000",
          ingreso_serie:"F",ingreso_folio:"017",ingreso_fecha:"2026-02-22T16:20:00",ingreso_importe:"123.1234",moneda:"MXN"};
        if(mode==="notas-credito"){
          if(fx.state==="error")return reply({error:"Fallo temporal del archivo de ensayo."},503);
          const filtered=params.has("archivo_sha"),valid=!filtered || (params.get("archivo_sha")===fx.archive && [fx.note,fx.invoice].includes(params.get("huella_xml")));
          const total=fx.state==="empty"||fx.state==="absent"||!valid?0:filtered?1:51;
          const filas=Array.from({length:Math.max(0,Math.min(50,total-offset))},(_,i)=>i===0?row:{...row,egreso_folio:String(100+i),egreso_sha:i.toString(16).padStart(64,"0")});
          return reply({publicado:fx.state!=="absent",total,filas,siguiente:offset+50<total});
        }
        if(mode==="comprobante" && params.get("archivo_sha")===fx.archive && params.get("seccion")==="documentos"){
          const sha=params.get("huella_xml"),isNote=sha===fx.note;if(!isNote && sha!==fx.invoice)return reply({error:"Comprobante desconocido."},404);
          const prefix=isNote?"egreso":"ingreso";
          const resumen={archivo_sha:fx.archive,huella_xml:sha,serie_xml:row[prefix+"_serie"],folio_xml:row[prefix+"_folio"],moneda_xml:"MXN",importe_xml:row[prefix+"_importe"],emision_xml:row[prefix+"_fecha"]};
          const filas=isNote?[]:[{albaran:"700015",tipo:"T · Ticket",folio:"V-083",dia:"2026-02-22",importe:"123.1234",tipo_vinculo:"documento_facturado"}];
          return reply({resumen,filas,siguiente:false});
        }
        if(mode==="documento" && params.get("albaran")==="700015" && params.get("seccion")==="partidas")
          return reply({resumen:{albaran:"700015",tipo:"T · Ticket",folio:"V-083",dia:"2026-02-22",importe:"123.1234"},filas:[{linea:"1",titulo:"Título de ensayo",cantidad:"2",importe:"123.1234"}],siguiente:false});
        return reply({error:"Referencia incorrecta en el ensayo."},400);
      };
    JS
  end

  def wait_for(label,script)
    @web.until_js(label,script)
  end
  def link_text(area,label)
    @web.until_js(label,"const a=[...document.querySelectorAll(arguments[0]+' a')].find(el=>el.textContent===arguments[1]);if(!a||!a.getClientRects().length)return false;a.click();return true",area,label)
  end
  def exercise
    archive_fixture
    @web.viewport(1280,900);@web.go(@origin+"/app/facturacion?estado=pendientes")
    wait_for("entrada a facturación","return document.querySelector('#signin')?.hidden===false")
    @web.type("#key",@account+ENTER);sees("Solicitudes de factura",".invoice-work .mesa-card h2")
    link_text(".invoice-archive-nav","Notas de crédito del archivo")
    sees("51 relaciones","#invoice-credit")
    link_text("#invoice-credit","Siguiente");sees("Página 2","#invoice-credit nav")
    link_text("#invoice-credit","NC 004");sees("Nota de crédito · NC 004","#invoice-credit h2")
    sees("No hay documentos de origen","#invoice-credit")
    assert(@web.js("return testCredit.calls.some(([k,a,h])=>k==='comprobante'&&a===testCredit.archive&&h===testCredit.note)"),"la nota consulta sus propios vínculos de origen")
    link_text(".invoice-work > nav","Volver a notas de crédito");sees("Página 2","#invoice-credit nav")
    @web.viewport(390,844);link_text("#invoice-credit","F 017");sees("Factura relacionada · F 017","#invoice-credit h2");sees("123.1234 MXN","#invoice-credit")
    assert(@web.js("return testCredit.calls.some(([k,a,h])=>k==='comprobante'&&a===testCredit.archive&&h===testCredit.invoice) && document.documentElement.scrollWidth<=innerWidth"),"la factura consulta su identidad exacta y conserva la precisión a 390 px")
    link_text("#invoice-credit","T · Ticket · V-083");sees("Título de ensayo","#invoice-credit");sees("700015","#invoice-credit")
    link_text(".invoice-work > nav","Volver al comprobante");sees("Documentos de origen verificados","#invoice-credit h3")
    @web.js("history.back()");sees("Título de ensayo","#invoice-credit")
    @web.js("history.forward()");sees("Factura relacionada · F 017","#invoice-credit h2")
    link_text(".invoice-work > nav","Volver a notas de crédito");sees("Página 2","#invoice-credit nav")
    @web.js("testCredit.state='error'");link_text("#invoice-credit nav","Anterior");sees("Fallo temporal","#invoice-credit [role=alert]")
    @web.js("testCredit.state='empty'");click_text("#invoice-credit","Volver a consultar");sees("No hay notas de crédito relacionadas","#invoice-credit")
    @web.js("testCredit.state='absent'");link_text(".invoice-work > nav","Volver a las solicitudes");sees("No hay solicitudes con estos filtros.",".invoice-work")
    wait_for("la vista nativa conserva filtros y oculta el archivo no publicado","return !document.querySelector('.invoice-archive-nav a') && document.querySelector('#invoice-state').value==='pendientes'")
    @web.click("#account");@web.click("#signout");wait_for("salida individual","return !document.querySelector('#signin')?.hidden")
    @web.type("#key",@manager+ENTER);sees("Solicitudes de factura",".invoice-work .mesa-card h2")
    assert(@web.js("return !document.querySelector('.invoice-archive-nav') && !testCredit.calls.length"),"una cuenta sin historia no consulta ni ofrece el archivo")
    puts "Facturación conserva solicitudes y filtros; notas e ingresos consultan sus propios XML, el albarán verificado y sus partidas, con páginas, regreso, límites de acceso y vista móvil."
  end
end
if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-notas-"){|tmp|ArchivedCreditBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
