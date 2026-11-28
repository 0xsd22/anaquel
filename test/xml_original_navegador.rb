# Disposable local app, actual history UI and browser downloads. All fiscal identities and bytes are synthetic.
require_relative "../bin/ensayo_navegador"

class OriginalXmlBrowser < BrowserRehearsal
  def initialize(tmp,output)
    super
    @account=SecureRandom.hex(24)
    @warehouse=SecureRandom.hex(24)
    [[@account,"Contabilidad de ensayo","contabilidad"],[@warehouse,"Almacén de ensayo","almacen"]].each do |key,name,role|
      @actors[Digest::SHA256.hexdigest(key)]={operator:name,role:role,location:"Sala de ensayo"}
    end
    @samples=Array.new(3) do |i|
      bytes="\uFEFF<?xml version=\"1.0\" encoding=\"UTF-8\"?>\r\n<ensayo>Edición sintética #{i}</ensayo>\r\n".encode("UTF-8").b
      {archivo_sha:Digest::SHA256.hexdigest("contenedor ficticio #{i}"),huella_xml:Digest::SHA256.hexdigest(bytes),base64:Base64.strict_encode64(bytes)}
    end
  end

  def install_fixtures
    script=<<~'JS'
      const samples=XML_SAMPLES;
      const outcome="uuid_serie_folio_importe";
      const rows=samples.map(({archivo_sha,huella_xml})=>({archivo_sha,huella_xml,resultado:outcome,serie_xml:"ENS",folio_xml:"1",tipo_xml:"I",moneda_xml:"MXN",importe_xml:"1.0000",emision_xml:"2026-01-12T13:30:31",candidatos:0,documentos_verificados:0}));
      const fx=window.testFiscal={mode:"ok",requests:[],saves:[],release:null,allow:false};
      const native=window.fetch.bind(window);
      const json=(v,status=200)=>new Response(JSON.stringify(v),{status,headers:{"Content-Type":"application/json"}});
      const xml=i=>new Response(Uint8Array.from(atob(samples[i].base64),c=>c.charCodeAt(0)),{headers:{"Content-Type":"application/xml"}});
      const click=HTMLAnchorElement.prototype.click;
      HTMLAnchorElement.prototype.click=function(){if(this.download)fx.saves.push(this.download);return click.call(this);};
      window.fetch=async(input,options)=>{
        const u=new URL(typeof input==="string"?input:input.url,location.href),p=u.pathname;
        if(p==="/api/v1/sesion"){
          const response=await native(input,options);
          if(!response.ok)return response;
          const user=await response.json();fx.allow=user.operator==="Contabilidad de ensayo";return json({...user,historia_migrada:true});
        }
        if(!p.startsWith("/api/v1/historia"))return native(input,options);
        const key=p.slice("/api/v1/historia".length);
        if(!key)return json({inicio:"2026-01-01",fin:"2026-01-30",fuentes:true,fuentes_fiscales:true,xml_original_disponible:fx.allow,balance:{}});
        if(key==="/fiscal")return json({filas:[{resultado:outcome,archivos:rows.length}],siguiente:false});
        if(key==="/fuentes/fiscal")return json({resumen:{resultado:outcome,archivos:rows.length},filas:rows,siguiente:false});
        const ids=[u.searchParams.get("archivo_sha"),u.searchParams.get("huella_xml")];
        const i=rows.findIndex(r=>r.archivo_sha===ids[0] && r.huella_xml===ids[1]);
        if(key==="/fuentes/comprobante" && i>=0)return json({resumen:fx.mode==="wrong-pair"?rows[(i+1)%rows.length]:rows[i],filas:[],siguiente:false,xml_original_disponible:i!==2});
        if(key==="/fuentes/xml-original"){
          fx.requests.push({ids,cache:options?.cache,verb:options?.method||"GET",extra:[...u.searchParams.keys()].sort()});
          if(!fx.allow || i<0 || i===2 || fx.mode==="forbidden")return json({error:"Descarga no autorizada en el ensayo."},403);
          if(fx.mode==="hold")await new Promise(resolve=>{fx.release=()=>{fx.release=null;resolve();};});
          if(fx.mode==="corrupt")return xml((i+1)%rows.length);
          return xml(i);
        }
        return json({filas:[],siguiente:false});
      };
    JS
    @web.command("Page.addScriptToEvaluateOnNewDocument",{source:script.sub("XML_SAMPLES"){JSON.generate(@samples)}})
  end

  def ui_ready(label,script,*args)
    @web.until_js(label,script,*args)
  end

  def sign(key,enabled:true)
    @web.type("#credential",key+ENTER)
    if enabled
      ui_ready("resumen fiscal","return !!document.querySelector('#historyRows [data-history-source=fiscal]') && !document.querySelector('#history').hidden")
      @web.click("#historyRows [data-history-source=fiscal]")
      ui_ready("lista de tres objetos de prueba","return document.querySelectorAll('#historyRows [data-history-source=comprobante]').length===3")
    else
      ui_ready("puesto sin acceso al archivo","return !document.querySelector('#access').hidden && document.querySelector('#message').textContent.includes('no tiene acceso') && !document.querySelector('#historyXmlOriginal').getClientRects().length")
    end
  end

  def select_row(index,available)
    @web.click("#historyRows tbody tr:nth-child(#{index+1}) [data-history-source=comprobante]")
    ui_ready("disponibilidad del archivo vinculado",<<~'JS',available)
      const b=document.querySelector('#historyXmlOriginal');
      return document.querySelector('#historyDetailTitle').textContent.includes('Comprobante XML') &&
        !!document.querySelector('#historyRefList dd') && !!b.getClientRects().length===arguments[0];
    JS
  end

  def back
    @web.click("#historyBack")
    ui_ready("volver a la lista","return document.querySelectorAll('#historyRows [data-history-source=comprobante]').length===3")
  end

  def hold
    @web.js("testFiscal.mode='hold'");@web.click("#historyXmlOriginal")
    ui_ready("respuesta en espera","return typeof testFiscal.release==='function' && document.querySelector('#historyXmlOriginal').disabled")
  end

  def release
    @web.js("testFiscal.mode='ok';testFiscal.release();return new Promise(done=>setTimeout(done,100))")
  end

  def signout
    @web.click("#gestionLogout")
    ui_ready("sesión finalizada sin datos fiscales","return !document.querySelector('#access').hidden && document.querySelector('#historyXmlOriginal').hidden && !document.querySelector('#historyRefList').textContent")
  end

  def verify
    install_fixtures
    download=File.join(@tmp,"descargas");Dir.mkdir(download,0700)
    @web.command("Browser.setDownloadBehavior",{behavior:"allow",downloadPath:download})
    @web.go(@origin+"/gestion?tarea=1#historia?modo=fiscal")
    sign(@account)
    select_row(1,true)
    @web.click("#historyXmlOriginal")
    ui_ready("descarga iniciada","return document.querySelector('#historyStatus').textContent.includes('Descarga del XML original iniciada') && testFiscal.saves.length===1")
    sample=@samples[1];filename="cfdi-"+sample.fetch(:huella_xml)+".xml"
    path=File.join(download,filename)
    deadline=Process.clock_gettime(Process::CLOCK_MONOTONIC)+10
    until File.file?(path)
      raise "Chromium no guardó el archivo de ensayo" if Process.clock_gettime(Process::CLOCK_MONOTONIC)>=deadline
      sleep 0.05
    end
    request=@web.js("return testFiscal.requests[0]")
    assert(request=={"ids"=>[sample[:archivo_sha],sample[:huella_xml]],"cache"=>"no-store","verb"=>"GET","extra"=>%w[archivo_sha huella_xml]},"se consultó sólo el par elegido, sin caché")
    bytes=File.binread(path)
    assert(bytes==Base64.strict_decode64(sample[:base64]) && Digest::SHA256.hexdigest(bytes)==sample[:huella_xml],"contenido descargado idéntico, incluida codificación y terminadores de línea")
    {"corrupt"=>"no coincide con la huella","forbidden"=>"no autorizada"}.each do |mode,error|
      @web.js("testFiscal.mode=arguments[0]",mode);@web.click("#historyXmlOriginal")
      ui_ready("error visible sin descargar","return document.querySelector('#historyStatus').textContent.includes(arguments[0]) && !document.querySelector('#historyXmlOriginal').disabled && testFiscal.saves.length===1",error)
    end
    hold;back;select_row(0,true);release
    assert(@web.js("return testFiscal.saves.length===1 && !document.querySelector('#historyStatus').textContent.includes('Descarga del XML')"),"respuesta del comprobante anterior descartada")
    back;select_row(2,false)
    @web.js("document.querySelector('#historyXmlOriginal').click()")
    assert(@web.js("return testFiscal.requests.length===4"),"objeto sin verificación no solicita bytes")
    back;@web.js("testFiscal.mode='wrong-pair'");select_row(0,false)
    back;@web.js("testFiscal.mode='ok'");select_row(1,true)
    hold;signout;release
    assert(@web.js("return testFiscal.saves.length===1 && !document.querySelector('#historyStatus').textContent"),"respuesta tardía después de salir descartada")
    sign(@manager);select_row(0,false);signout
    sign(@warehouse,enabled:false);sign(@cash,enabled:false)
    assert(Dir.children(download)==[filename],"sólo se descargó un archivo autorizado")
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-xml-original-") do |tmp|
    OriginalXmlBrowser.new(tmp,tmp).run do |suite,version|
      suite.verify
      puts "XML sintético: descarga exacta, huella, permisos, error y respuestas obsoletas verificados en "+version
    end
  end
end
