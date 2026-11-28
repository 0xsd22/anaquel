require_relative "../bin/ensayo_navegador"

class AgentKeysBrowser < BrowserRehearsal
  def account_keys
    @web.click("#account")
    @web.click("#agent-keys-open")
    @web.until_js("lista personal de claves","return document.querySelector('#agent-keys-dialog').open && !document.querySelector('#agent-key-new').disabled")
  end

  def make_key(name,mode)
    @web.click("#agent-key-new");@web.type("#agent-key-name",name)
    @web.js("document.querySelector('#agent-key-mode').value=arguments[0]",mode)
    @web.click("#agent-key-form button[type=submit],#agent-key-form button:not([type])")
  end

  def login(token)
    @web.until_js("acceso individual","return document.querySelector('#signin')?.hidden===false")
    @web.type("#key",token+ENTER)
    @web.until_js("cuenta autenticada","return !document.querySelector('#tools').hidden")
  end

  def exercise
    @web.viewport(390,844);@web.go(@origin+"/app/inicio");login(@manager);account_keys
    @web.until_js("lista vacía de la cuenta","return document.querySelector('#agent-keys-status').textContent.includes('Aún no tiene')")
    assert(@web.js(<<~'JS'),"guía y CLI disponibles dentro de la cuenta")
      return !!document.querySelector('#agent-keys-dialog a[href="/guia-de-agentes"]') &&
        !!document.querySelector('#agent-keys-dialog a[download][href="/descargas/anaquel"]');
    JS
    make_key("Consulta del catálogo","lectura")
    @web.until_js("clave de lectura revelada","return !document.querySelector('#agent-key-reveal').hidden && document.querySelector('#agent-key-value').value.length>24")
    proof=@web.js(<<~'JS')
      const value=document.querySelector('#agent-key-value').value;window.testDelegated=value;
      const stored=[sessionStorage,localStorage].some(store=>Object.keys(store).some(k=>store.getItem(k).includes(value)));
      Object.defineProperty(navigator,'clipboard',{configurable:true,value:{async writeText(text){window.testCopied=text===value;}}});
      return fetch('/api/v1/sesion',{headers:{Authorization:'Bearer '+value}}).then(r=>r.json()).then(s=>!stored && s.agente && s.alcance==='lectura');
    JS
    assert(proof,"la clave revelada autentica un agente de lectura y no se guarda en el navegador")
    @web.click("#agent-key-copy")
    @web.until_js("copia explícita","return window.testCopied && document.querySelector('#agent-keys-status').textContent==='Clave copiada.'")
    @web.click("#agent-key-done")
    @web.until_js("solo metadatos después de copiar","return document.querySelector('#agent-key-value').value==='' && document.querySelector('#agent-key-list').innerText.includes('Solo lectura') && !document.body.textContent.includes(window.testDelegated)")
    @web.click("#agent-key-list button")
    @web.until_js("confirmación de revocación","return document.querySelector('.ak-confirm').innerText.includes('Consulta del catálogo')")
    @web.click(".ak-confirm button:first-child")
    assert(@web.js("return !document.querySelector('.ak-confirm') && !document.querySelector('#agent-key-list button').hidden"),"cancelar conserva la clave")
    @web.click("#agent-key-list button");@web.click(".ak-confirm button:last-child")
    @web.until_js("revocación confirmada","return document.querySelector('#agent-key-list').innerText.includes('Revocada el') && !document.querySelector('#agent-key-list button')")
    assert(@web.js("return fetch('/api/v1/sesion',{headers:{Authorization:'Bearer '+window.testDelegated}}).then(r=>r.status===401)"),"la revocación surte efecto al siguiente uso")
    @web.js(<<~'JS')
      const original=window.fetch;
      window.fetch=async function(url,params){
        const response=await original.call(window,url,params);
        if(new URL(url,location.origin).pathname==='/api/v1/cuenta/claves' && params?.method==='POST' && response.ok){
          window.fetch=original;throw new TypeError('Sin respuesta simulada');
        }
        return response;
      };
    JS
    make_key("Envíos del almacén","lectura_escritura")
    @web.until_js("recuperación de creación incierta","return !document.querySelector('#agent-key-form').hidden && document.querySelector('#agent-key-name').disabled && document.querySelector('#agent-keys-status').textContent.includes('Reintente')")
    @web.click("#agent-key-form button:not([type])")
    @web.until_js("reintento único sin repetir el secreto",<<~'JS')
      const list=document.querySelector('#agent-key-list');
      return list.children.length===2 && list.innerText.includes('Lectura y escritura') &&
        document.querySelector('#agent-key-value').value==='' && document.querySelector('#agent-keys-status').textContent.includes('revóquela');
    JS
    assert(@web.js("const d=document.querySelector('#agent-keys-dialog');return document.documentElement.scrollWidth<=innerWidth && d.scrollWidth<=d.clientWidth+1"),"lista y acciones legibles a 390 px")
    @web.viewport(1280,900);make_key("Otra consulta","lectura")
    @web.until_js("nueva clave revelada","return document.querySelector('#agent-key-value').value.length>24")
    @web.press("Escape","Escape",27)
    @web.until_js("cerrar borra revelación y devuelve el foco","return !document.querySelector('#agent-keys-dialog').open && !document.querySelector('#agent-key-value').value && document.activeElement.id==='agent-keys-open'")
    @web.click("#signout");login(@cash);account_keys
    @web.until_js("separación por cuenta","return document.querySelector('#agent-keys-status').textContent.includes('Aún no tiene') && !document.body.textContent.includes('Consulta del catálogo')")
    @web.viewport(390,844);@web.go(@origin+"/guia-de-agentes")
    @web.until_js("la guía usa el origen de esta instalación",<<~'JS')
      return document.querySelectorAll('[data-api-base]').length>=3 &&
        [...document.querySelectorAll('[data-api-base]')].every(e=>e.textContent===location.origin+'/api/v1') &&
        [...document.querySelectorAll('[data-cli-url]')].length===3 &&
        [...document.querySelectorAll('[data-cli-url]')].every(e=>e.textContent===location.origin+'/descargas/anaquel') &&
        document.querySelector('a.guide-download').href===location.origin+'/descargas/anaquel' &&
        document.documentElement.scrollWidth<=innerWidth;
    JS
    @web.js("Object.defineProperty(navigator,'clipboard',{value:{async writeText(s){window.copiedBrief=s;}}});")
    @web.click("#copy-brief")
    @web.until_js("encargo copiado sin credenciales","return window.copiedBrief?.includes('discover --mine') && window.copiedBrief.includes(location.origin+'/descargas/anaquel') && !window.copiedBrief.includes('cla_ag_') && document.querySelector('#brief-status').textContent.includes('copiado')")
    puts "Claves personales de agente comprobadas en cuenta individual, incluidos lectura/escritura, copia, revocación, pérdida de respuesta, cierre y aislamiento entre cuentas."
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-claves-"){|tmp|AgentKeysBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
