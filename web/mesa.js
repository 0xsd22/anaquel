"use strict";
(()=>{
  const id=s=>document.getElementById(s), root=id("workspace-root");
  const groups=MesaNav.groups, navigation=MesaNav.mount();
  const roles={almacen:"Almacén",caja:"Caja",gerencia:"Gerencia",contabilidad:"Contabilidad"};
  let member=null,key="",slot="",revision=0;
  const moneyFormatter=new Intl.NumberFormat("es-MX",{style:"currency",currency:"MXN"}),numbers=new Intl.NumberFormat("es-MX");
  const money=cents=>cents==null?"—":moneyFormatter.format(Number(cents)/100),num=n=>n==null?"—":numbers.format(n);
  const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"})[c]);
  const permit=section=>MesaNav.permits(member,section);
  function link(section,params={}){
    const query=new URLSearchParams(params).toString();
    return "/app/"+section+(query?"?"+query:"");
  }
  function go(section,params,{keepPosition=false}={}){
    navigation.close(false);
    const path=section.startsWith("/app/")?section:link(section,params);
    if(path!==location.pathname+location.search)history.pushState(null,"",path);
    if(!keepPosition){window.scrollTo(0,0);id("contenido").focus({preventScroll:true});}
    return render();
  }
  function work(section,params={}){
    if(section==="caja"){sessionStorage.setItem("anaquel/origen-tarea",location.pathname+location.search);location.assign("/app/caja");return;}
    if(!permit(section))return;
    sessionStorage.setItem("anaquel/origen-tarea",location.pathname+location.search);
    const args=new URLSearchParams(params).toString();
    location.assign("/gestion?tarea=1#"+section+(args?"?"+args:""));
  }
  async function read(path,options={},body){
    const url=new URL(path.startsWith("/api/v1/")?path:"/api/v1/"+path.replace(/^\//,""),location.origin);
    if(url.origin!==location.origin||!url.pathname.startsWith("/api/v1/"))throw Error("Ruta de consulta desconocida.");
    const request={signal:options.signal,headers:{Authorization:"Bearer "+key}};
    if(url.pathname.startsWith("/api/v1/cuenta/claves") || url.pathname.startsWith("/api/v1/facturacion/") || url.pathname.endsWith("/original") || url.pathname.startsWith("/api/v1/historia/cobertura-facturas") || url.pathname==="/api/v1/historia/fuentes/xml-original")request.cache="no-store";
    if(options.operationKey)request.headers["Idempotency-Key"]=options.operationKey;
    if(body!==undefined){
      request.method="POST";request.headers["Content-Type"]="application/json";request.body=JSON.stringify(body);
    }
    const r=await fetch(url,request);
    if(!r.ok){
      const data=await r.json().catch(()=>({}));
      if(r.status===401 && member)loginScreen("La sesión venció. Entre de nuevo para continuar.");
      const e=Error(data.error||"No se pudieron consultar los datos.");e.status=r.status;
      if(r.status===409 && url.pathname==="/api/v1/facturacion/solicitudes/generar" && typeof data.articulo_sin_clasificacion==="string")e.missingTaxProduct=data.articulo_sin_clasificacion;
      throw e;
    }
    return r;
  }
  const api=async (path,options)=>(await read(path,options)).json();
  async function invoicePrint(folio,signal){
    const response=await read("/facturacion/solicitudes/"+encodeURIComponent(folio)+"/impresion",{signal});
    if(response.headers.get("Content-Type")?.split(";")[0].trim().toLowerCase()!=="text/html")throw Error("La respuesta no contiene una factura imprimible.");
    return response.text();
  }
  const previewImport=async body=>(await read("/inventario/importaciones/previsualizar",{},body)).json();
  const restoreImport=(id,body)=>read("/inventario/importaciones/"+encodeURIComponent(id)+"/original",{},body).then(response=>response.json());
  function saveDownload(blob,filename){
    const url=URL.createObjectURL(blob),a=document.createElement("a");a.href=url;a.download=filename;a.click();setTimeout(()=>URL.revokeObjectURL(url),1500);
  }
  async function csv(path,filename,active=()=>true){
    const account=key,response=await read(path),blob=await response.blob();
    if(key===account && active())saveDownload(blob,filename);
  }
  async function historyXml(archive,sha,active){
    if(![archive,sha].every(v=>/^[a-f0-9]{64}$/.test(v)))throw Error("Referencia de XML inválida.");
    const account=key,params=new URLSearchParams({archivo_sha:archive,huella_xml:sha});
    const response=await read("/historia/fuentes/xml-original?"+params),blob=await response.blob();
    if(key!==account || !active())return;
    const hash=new Uint8Array(await crypto.subtle.digest("SHA-256",await blob.arrayBuffer()));
    if(key!==account || !active())return;
    if([...hash].map(b=>b.toString(16).padStart(2,"0")).join("")!==sha)throw Error("El archivo recibido no coincide con la huella del XML original.");
    saveDownload(blob,"cfdi-"+sha+".xml");
  }
  function pendingWrite(){
    const saved=member && slot && localStorage.getItem(slot);
    if(!saved)return null;
    const {path,body,key:operationKey}=JSON.parse(saved);
    return {path,body,operationKey};
  }
  function pending(){
    id("recovery-text").textContent=cardTypes.pendingMessage(member && slot && localStorage.getItem(slot));id("recover").hidden=false;
    id("pending-command").hidden=!member || !slot || localStorage.getItem(slot)===null;
  }
  async function sendJob(scope){
    const saved=localStorage.getItem(scope),auth=key;
    if(!saved)throw Error("La operación ya se confirmó.");
    const job=JSON.parse(saved);
    const response=await fetch("/api/v1/"+job.path,{method:"POST",headers:{Authorization:"Bearer "+auth,"Content-Type":"application/json","Idempotency-Key":job.key},body:JSON.stringify(job.body)});
    const data=await response.json();
    if(response.ok || [400,403,409].includes(response.status)){
      if(localStorage.getItem(scope)===saved)localStorage.removeItem(scope);
    }
    if(!response.ok){const e=Error(data.error||"No se pudo completar la operación.");e.status=response.status;e.suggestions=data.reposicion_actualizada;
      if(response.status===409 && data.codigo==="REFERENCIA_RECEPCION_DUPLICADA" && ["inventario/importaciones/confirmar","compras/recepciones"].includes(job.path)){
        e.codigo=data.codigo;e.recepcionExistente=data.recepcion_existente;
      }
      if(job.path==="facturacion/global/ensayos/preparar" && typeof data.articulo_sin_clasificacion==="string")e.missingTaxProduct=data.articulo_sin_clasificacion;
      if(job.path==="catalogo/costo" && data.costo_modificado===true)e.costChanged=true;
      if(data.conteo_modificado===true && Array.isArray(data.cambios))e.countChanges=data.cambios;
      throw e;}
    return data;
  }
  async function runJob(path,body,operationKey){
    const scope=slot,account=member;
    if(!scope || !account)throw Error("Entre con su clave individual.");
    if(path && !/^[a-z_-]+(?:\/[a-z_-]+)*$/.test(path))throw Error("Operación desconocida.");
    async function locked(){
      if(scope!==slot || account!==member)throw Error("La cuenta cambió.");
      if(path){
        if(localStorage.getItem(scope))throw Error("Recupere primero la operación pendiente.");
        localStorage.setItem(scope,JSON.stringify({path,body,key:operationKey||crypto.randomUUID(),label:"Operación confirmada"}));
      }
      try{return await sendJob(scope);}
      catch(e){if(e instanceof TypeError)throw Error("Se perdió la conexión. Recupere la operación pendiente.");throw e;}
      finally{pending();}
    }
    if(!navigator.locks)return locked();
    return navigator.locks.request(scope,{ifAvailable:true},lock=>{if(!lock)throw Error("Hay otra operación en curso.");return locked();});
  }
  id("recover").onclick=async()=>{
    const b=id("recover");b.disabled=true;
    try{await runJob();render();}
    catch(e){id("recovery-text").textContent=e.message;if(id("pending-command").hidden){id("pending-command").hidden=false;b.hidden=true;}}
    finally{b.disabled=false;}
  };
  window.addEventListener("storage",e=>{if(slot && e.key===slot)pending();});
  const agentKeys=MesaClaves.mount({
    list:()=>api("/cuenta/claves"),
    post:(path,body,operationKey)=>read(path,{operationKey},body).then(response=>response.json())
  });
  function loginScreen(message=""){
    agentKeys.clear();
    if(id("user-dialog").open)id("user-dialog").close();
    id("agent-keys-open").hidden=true;id("user-facts").textContent="";
    navigation.close(false);
    if(id("finder").open)id("finder").close();
    ++revision;member=null;key="";slot="";pending();root.replaceChildren();root.hidden=true;
    navigation.hide();id("tools").hidden=true;
    id("signin").hidden=false;id("login-status").textContent=message;id("key").focus();
  }
  async function accept(login){
    key=login.clave;member=await api("/sesion");
    if(member.caja_solo){location.replace("/app/caja");return;}
    slot="anaquel/gestion/"+login.espacio;pending();
    if(!Object.hasOwn(roles,member.role))throw Error("Esta cuenta no tiene un espacio de personal.");
    id("signin").hidden=true;root.hidden=false;id("tools").hidden=false;
    id("account").textContent=member.operator.split(/\s+/).slice(0,2).map(s=>s[0]).join("").toUpperCase();
    id("agent-keys-open").hidden=!!member.agente;
    id("user-facts").textContent=member.operator+"\n"+roles[member.role];
    render();
  }
  function taskRow(path,title,amount){
    const count=amount==null?"":'<strong class="work-number">'+esc(amount)+'</strong>';
    return '<a class="work-row" href="'+esc(path)+'"><b>'+esc(title)+'</b>'+count+'</a>';
  }
  async function home(ctx){
    const day=new Intl.DateTimeFormat("es-MX",{dateStyle:"full",timeZone:"America/Mexico_City"}).format(new Date());
    const queue=[
      ["pedidos-proveedor","/panel/compras","borrador","Borradores de pedido por revisar"],
      ["pedidos-proveedor","/panel/compras","por_recibir","Pedidos por recibir"],
      ["apartados","/panel/apartados","vence_pronto","Apartados por vencer"],
      ["inventario","/inventario/resumen","negativos","Artículos con saldo negativo"]
    ].filter(([section,,state])=>permit(section) && !(member.role==="contabilidad" && state==="borrador"));
    const shortcuts=[
      ["ventas","Ver ventas"],
      ["inventario","Buscar un producto"],
      ["informes","Consultar informes"],
      ["documentos","Buscar un documento"]
    ].filter(([s])=>permit(s));
    root.innerHTML='<header class="mesa-hero"><div><div class="work-intro">'+esc(day)+'</div><h1>Inicio</h1></div></header><div id="home-insights" class="home-insights"></div><div class="home-board"><section class="mesa-card"><h2>Pendientes</h2><div id="tasks" aria-live="polite">Consultando pendientes…</div></section><section class="mesa-card"><h2>Accesos rápidos</h2>'+shortcuts.map(([s,t])=>s==="inventario"?'<button type="button" id="home-find-product" class="work-row"><b>'+esc(t)+'</b></button>':taskRow(link(s),t)).join("")+'</section></div>';
    const productSearch=id("home-find-product");
    if(productSearch)productSearch.onclick=openSearch;
    const paths=[...new Set(queue.map(row=>row[1]))];
    const queries=new Map(paths.map(path=>[path,api(path)]));
    window.MesaInicio.mount(id("home-insights"),{...ctx,api:path=>queries.get(path)||api(path)});
    const responses=await Promise.allSettled([...queries.values()]);
    if(!ctx.active())return;
    id("tasks").innerHTML=queue.map(([s,path,state,title])=>{
      const r=responses[paths.indexOf(path)],n=r.status==="fulfilled"?(s==="inventario"?r.value.negativos:r.value.estados.find(x=>x.estado===state)?.registros):null;
      const filter=s==="inventario"?{saldo:"negativo"}:state==="borrador"?{vista:"borradores"}:{estado:state==="por_recibir"?"pedido":state};
      return taskRow(link(s,filter),title,n==null?"Sin dato":num(n));
    }).join("");
  }
  async function archive(ctx){
    const data=await api("historia");if(!ctx.active())return;
    const b=data.balance,fecha=s=>new Intl.DateTimeFormat("es-MX",{dateStyle:"long",timeZone:"UTC"}).format(new Date(s+"T12:00:00Z"));
    const k=(n,label)=>'<div class="mesa-kpi"><span>'+label+'</span><strong>'+num(n)+'</strong></div>';
    root.innerHTML='<header class="mesa-hero"><div><h1>Archivo histórico</h1><p>'+esc(fecha(data.inicio))+' – '+esc(fecha(data.fin))+'</p></div></header><div class="mesa-kpis archive-facts">'+k(b.pedidos,"Pedidos pendientes al corte")+k(b.unidades_pedidas,"Unidades pedidas")+'</div><section class="mesa-card"><h2>Explorar el archivo</h2><div id="archive-modes"></div></section>';
    const entries=[["ventas","Documentos de venta"],["pagos","Cobros"],["fiscal","Comprobantes fiscales"],["diferencias","Diferencias de cobro"],["pedidos","Pedidos pendientes de proveedor"]];
    for(const [mode,title] of entries){
      const button=document.createElement("button");button.type="button";button.className="work-row";
      button.textContent=title;button.onclick=()=>work("historia",{modo:mode});id("archive-modes").append(button);
    }
  }
  async function render(){
    if(!member)return;
    let section=location.pathname.split("/")[2]||({contabilidad:"ventas",almacen:"inventario"}[member.role]||"inicio");
    if(!permit(section))section="inicio";
    if(location.pathname!==link(section))history.replaceState(null,"",link(section)+location.search);
    const run=++revision;navigation.show(member,section);document.title=groups[section][0]+" · Anaquel";
    root.innerHTML='<p class="loading" role="status">Cargando '+groups[section][0].toLowerCase()+'…</p>';
    const ctx={root,api,historyXml,invoicePrint,previewImport,restoreImport,csv,write:runJob,pendingWrite,accountScope:slot,member,go,work,esc,money,num,params:new URLSearchParams(location.search),active:()=>revision===run && !!member};
    try{
      if(section==="producto")await window.MesaProducto.render(ctx);
      else if(section==="inicio")await home(ctx);
      else if(section==="historia")await archive(ctx);
      else if(section==="facturacion")await MesaFacturacion.render(ctx,async (action,body,operationKey)=>(await read("/facturacion/"+action,{operationKey},body)).json());
      else if(section==="ventas")await window.MesaVentas.render(ctx);
      else if(section==="pedidos-proveedor")await window.MesaPedidosProveedor.render(ctx);
      else if(["consignaciones","en-firme"].includes(section))await window.MesaPropiedad.render(ctx,section);
      else if(section==="inventario")await (ctx.params.get("vista")==="reposicion"?window.MesaReposicion:window.MesaInventario).render(ctx);
      else await window.MesaOperaciones.render(ctx,section);
    }catch(e){if(ctx.active()){root.innerHTML='<section class="mesa-card"><h1>'+groups[section][0]+'</h1><p role="alert"></p><button class="mesa-button">Reintentar</button></section>';root.querySelector("p").textContent=e.message;root.querySelector("button").onclick=render;}}
  }
  const fold=s=>s.normalize("NFD").replace(/[\u0300-\u036f]/g,"").toLowerCase();
  let searchTimer,searchRequest;
  function cancelSearch(){
    clearTimeout(searchTimer);
    searchRequest?.abort();
    searchRequest=null;
  }
  function resultGroup(label){
    const section=document.createElement("section"),heading=document.createElement("h3");
    section.className="finder-group";heading.textContent=label;section.append(heading);return section;
  }
  function resultButton(group,label,detail,action){
    const button=document.createElement("button"),name=document.createElement("span");
    button.type="button";button.className="finder-row";name.textContent=label;button.append(name);
    if(detail){const hint=document.createElement("small");hint.textContent=detail;button.append(hint);}
    button.onclick=()=>{id("finder").close();action();};
    group.append(button);return button;
  }
  function search(){
    cancelSearch();
    const term=id("finder-input").value.trim(),list=id("finder-results"),target=permit("inventario")?"inventario":permit("ventas")?"ventas":null;
    if(!term){list.replaceChildren();return;}
    const navigation=resultGroup("Secciones"),hits=document.createElement("div"),actions=resultGroup("Buscar en"),status=document.createElement("p");
    status.className="finder-status";status.setAttribute("role","status");status.hidden=true;
    list.replaceChildren(navigation,hits,actions,status);
    for(const [section,[name]] of Object.entries(groups)){
      const words=section==="pedidos-proveedor"?name+" Compra Compras Pedidos de proveedores":name;
      if(section!=="producto" && permit(section) && fold(words).includes(fold(term)))resultButton(navigation,name,"",()=>go(section));
    }
    navigation.hidden=navigation.childElementCount===1;
    if(term){
      if(target){
        const params=target==="inventario"?{q:term}:{titulo:term};
        resultButton(actions,"Buscar «"+term+"» en "+groups[target][0].toLowerCase(),"",()=>go(target,params));
      }else if(member.role==="caja"){
        resultButton(actions,"Abrir punto de venta","Consultar títulos en caja",()=>work("caja"));
      }
      if(permit("documentos"))resultButton(actions,"Buscar «"+term+"» en documentos","",()=>go("documentos",{q:term}));
    }
    actions.hidden=actions.childElementCount===1;
    if(term.length<2)return;
    const request=new AbortController(),account=member;
    searchRequest=request;
    const sections=[["Productos",""],...(target?[["Autores","autor"],["Editoriales","editorial"],["Distribuidores","distribuidor"],["Categorías","categoria"]]:[])];
    const fresh=()=>!request.signal.aborted && member===account && hits.isConnected && id("finder").open;
    searchTimer=setTimeout(async()=>{
      if(!fresh())return;
      status.hidden=false;status.textContent="Buscando en el catálogo…";
      let count=0;
      const slots=sections.map(([label])=>{const group=resultGroup(label);group.hidden=true;hits.append(group);return group;});
      const results=await Promise.allSettled(sections.map(async([,field],i)=>{
        const params=new URLSearchParams({q:term});
        if(field)params.set("campo",field);
        const response=await api((field?"/catalogo/filtros?":"/catalogo/sugerencias?")+params,{signal:request.signal});
        if(!fresh())return;
        const group=slots[i];
        if(field){
          for(const choice of (response.opciones||[]).filter(o=>o.valor && o.valor!=="__sin_dato__").slice(0,3)){
            resultButton(group,choice.etiqueta,groups[target][0]+" · "+({editorial:"Editorial",distribuidor:"Distribuidor",autor:"Autor",categoria:"Categoría"}[field]),
              ()=>go(target,{[field]:choice.valor}));
          }
        }else{
          for(const book of response.slice(0,5)){
            const button=resultButton(group,book.title,[book.author,book.editorial,book.isbn?"ISBN "+book.isbn:book.code].filter(Boolean).join(" · "),
              ()=>go("producto",{id:book.id}));
            button.dataset.product=book.id;
          }
        }
        if(group.childElementCount>1){count+=group.childElementCount-1;group.hidden=false;}
      }));
      if(!fresh())return;
      const failed=results.some(r=>r.status==="rejected");
      status.textContent=failed?"Parte del catálogo no se pudo consultar.":(count?count+" coincidencias mostradas.":"Sin coincidencias en el catálogo.");
    },140);
  }
  function openSearch(){
    if(!member || document.querySelector("dialog[open]"))return;
    id("finder-input").value="";id("finder").showModal();search();id("finder-input").focus();
  }
  document.addEventListener("click",e=>{
    const a=e.target.closest("a[href]");
    if(e.target.closest("#cash-link"))sessionStorage.setItem("anaquel/origen-tarea",location.pathname+location.search);
    if(a?.pathname==="/app/caja"||a?.pathname==="/app/compras")return;
    if(!member || !a || a.origin!==location.origin || !a.pathname.startsWith("/app/") || e.button!==0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey)return;
    e.preventDefault();go(a.pathname+a.search);
  });
  id("search-open").onclick=openSearch;id("finder-input").oninput=search;
  id("finder").addEventListener("close",()=>{cancelSearch();id("finder-results").replaceChildren();});
  id("finder").addEventListener("keydown",e=>{
    const input=id("finder-input"),buttons=[...id("finder-results").querySelectorAll(".finder-row")].filter(b=>b.getClientRects().length),i=buttons.indexOf(document.activeElement);
    if(e.key==="Enter" && document.activeElement===input){
      e.preventDefault();
      const first=id("finder-results").querySelector("[data-product]") || id("finder-results").querySelector(":scope > .finder-group button");
      first?.click();return;
    }
    if(!["ArrowDown","ArrowUp"].includes(e.key) || (!buttons.includes(document.activeElement) && document.activeElement!==input))return;
    e.preventDefault();
    if(e.key==="ArrowDown")buttons[Math.min(i+1,buttons.length-1)]?.focus();
    else if(i<=0)input.focus();else buttons[i-1].focus();
  });
  document.addEventListener("keydown",e=>{if((e.ctrlKey||e.metaKey)&&e.key.toLowerCase()==="k"){e.preventDefault();openSearch();}});
  id("account").onclick=()=>id("user-dialog").showModal();
  id("agent-keys-open").onclick=()=>{if(member && !member.agente)agentKeys.open(member);};
  document.querySelectorAll(".close-dialog").forEach(b=>b.onclick=()=>b.closest("dialog").close());
  id("signout").onclick=async()=>{agentKeys.clear();try{await MesaSesion.exit();id("user-dialog").close();loginScreen();location.reload();}catch(e){id("logout-status").textContent=e.message;}};
  id("login-form").onsubmit=async e=>{
    e.preventDefault();const b=e.target.querySelector("button");b.disabled=true;
    try{const login=await MesaSesion.enter(id("key").value.trim());id("key").value="";await accept(login);}catch(err){loginScreen(err.message);}finally{b.disabled=false;}
  };
  window.addEventListener("popstate",()=>{const wasOpen=navigation.isOpen();navigation.close(false);render();if(wasOpen)id("contenido").focus({preventScroll:true});});
  window.addEventListener("pageshow",e=>{if(e.persisted)location.reload();});
  (async()=>{
    try{
      const args=new URLSearchParams(location.hash.slice(1)),code=args.get("entrada"),reports=args.get("seccion")==="informes";
      if(location.pathname==="/gestion" && !code){
        const [section,query=""]=location.hash.slice(1).split("?");
        if(section==="compras"){location.replace("/app/compras"+(query?"?"+query:""));return;}
        if(Object.hasOwn(groups,section)){
          const filters=new URLSearchParams(query);
          if([...filters.keys()].some(k=>!["q","estado","saldo"].includes(k))){
            location.replace("/gestion?tarea=1"+location.hash);return;
          }
          history.replaceState(null,"",link(section,filters));
        }
      }
      if(code)history.replaceState(null,"",reports?link("informes"):location.pathname);
      const login=await MesaSesion.resume(code);
      if(login)await accept(login);else loginScreen();
    }catch(e){loginScreen(e.message);}
  })();
})();
