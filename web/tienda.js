"use strict";

const storeNavigation=(()=>{
  const panels={
    ventas:{id:"salesDashboard",name:"Ventas",access:"gerencia o contabilidad"},
    inventario:{id:"stock",name:"Inventario",access:"almacén o gerencia"},
    informes:{id:"reports",name:"Informes",access:"almacén, contabilidad o gerencia"},
    historia:{id:"history",name:"Archivo histórico",access:"gerencia o contabilidad"},
    compras:{id:"compras",name:"Pedidos y entregas",access:"almacén, contabilidad o gerencia"},
    apartados:{id:"apartados",name:"Apartados",access:"caja, almacén o gerencia"},
    precios:{id:"precios",name:"Precios",access:"gerencia"},
    catalogo:{id:"catalog",name:"Catálogo",access:"gerencia"}
  };
  let cashEntering=null,holdsEntering=null,handoffVisit=null,previousPage="",lastSection="";
  let launcherSession=false;
  function slug(id){return Object.keys(panels).find(key=>panels[key].id===id);}
  function requested(){
    if(location.pathname!=="/gestion")return null;
    const raw=location.hash.slice(1).split("?")[0];
    return Object.hasOwn(panels,raw)?panels[raw]:panels[slug(raw)]||null;
  }
  async function openSupplierOrders(path,replace=false){
    try{
      if(actor && token && !launcherSession && !temporaryManagement)await MesaSesion.enter(token);
      if(replace)location.replace(path);else location.assign(path);
    }catch(error){el("message").textContent=error.message;}
  }
  function go(path){
    if(path==="/app/pedidos-proveedor" || path.startsWith("/app/pedidos-proveedor?")){
      openSupplierOrders(path);return;
    }
    const purchases=path.match(/^\/gestion#compras(\?.*)?$/);
    if(purchases){openSupplierOrders("/app/compras"+(purchases[1]||""));return;}
    if(path!==location.pathname+location.hash){
      const managementRoute=new URL(path,location.origin).pathname==="/gestion";
      const target=managementRoute?path.replace("/gestion#","/gestion?tarea=1#"):(path==="/caja"?"/caja?tarea=1":path);
      history.pushState(temporaryManagement && managementRoute?{anaquelVisit:handoffVisit}:null,"",target);
    }
    if(el("reportSource").open)el("reportSource").close();
    render();window.scrollTo(0,0);
  }
  function forgetManagement(){handoffVisit=null;clearManagement();}
  async function signOut(){
    if(launcherSession)await window.MesaSesion.exit();
    location.reload();
  }
  function endManagement(){
    if(!actor || launcherSession || window.cashWorkspace?.sameScope(slot.split("/").pop()))return signOut();
    forgetManagement();render();
  }
  function signedIn(){
    handoffVisit=temporaryManagement?crypto.randomUUID():null;
    if(handoffVisit)history.replaceState({anaquelVisit:handoffVisit},"",location.href);
    render();
  }
  async function cash(){
    if(!window.cashWorkspace)return;
    if(!window.cashWorkspace.active() && actor && ["gerencia","caja"].includes(actor.role)){
      if(!cashEntering)cashEntering=window.cashWorkspace.enter(token,slot.split("/").pop()).finally(()=>{cashEntering=null;});
      await cashEntering;
    }else if(window.cashWorkspace.active())await window.cashWorkspace.refresh();
    else el("token").focus();
    updateAccount();
  }
  function updateAccount(){
    const target=requested(),isCash=location.pathname==="/caja";
    const heading=isCash?"Punto de venta":target?.name||"Acceso";
    erpShell.draw(heading,isCash?"cash":target?.id,isCash?(window.cashWorkspace?.member?.()||actor):actor||window.cashWorkspace?.member?.());
    document.title=heading+" · Anaquel";
  }
  function render(){
    const purchaseRoute=location.pathname==="/gestion" && location.hash.match(/^#compras(\?.*)?$/);
    if(purchaseRoute){openSupplierOrders("/app/compras"+(purchaseRoute[1]||""),true);return;}
    if(temporaryManagement && (location.pathname!=="/gestion" || history.state?.anaquelVisit!==handoffVisit))forgetManagement();
    if((location.pathname==="/" || (location.pathname==="/gestion" && !requested())) && actor){
      const path=actor.role==="caja" && location.pathname==="/"?"/caja":"/gestion#"+slug(authorizedTabs[0]);
      history.replaceState(history.state,"",path.replace("/gestion#","/gestion?tarea=1#"));
    }else if(location.pathname==="/" && window.cashWorkspace?.active())history.replaceState(null,"","/caja");
    const isCash=location.pathname==="/caja",page=isCash?"cashPage":"managementPage";
    el("cashPage").hidden=!isCash;el("managementPage").hidden=isCash;
    const samePage=page===previousPage,changedSection=lastSection!==location.hash;
    lastSection=location.hash;previousPage=page;
    const target=requested();
    updateAccount();
    if(isCash){cash().catch(err=>{el("status").textContent=err.message;});return;}
    if(!actor && target?.id==="apartados" && window.cashWorkspace?.active()){
      if(!holdsEntering)holdsEntering=window.cashWorkspace.openHolds().catch(err=>{el("message").textContent=err.message;}).finally(()=>{holdsEntering=null;});
    }
    const denied=actor && target && !authorizedTabs.includes(target.id);
    if(!actor || denied){
      el("desk").hidden=true;el("access").hidden=false;
      if(el("reportSource").open)el("reportSource").close();
      const alternate=Boolean(denied || window.cashWorkspace?.active());
      el("accessTitle").textContent=target?"Acceso a "+target.name:"Entrar a Anaquel";
      el("accessHint").textContent=target?"Use una clave de "+target.access+" para abrir esta sección.":"Use su clave individual para abrir su espacio de trabajo.";
      el("managementSubmit").textContent=alternate?"Entrar con otra cuenta":"Entrar";
      el("message").textContent="";el("credential").focus();return;
    }
    el("access").hidden=true;el("desk").hidden=false;
    const panel=target.id;
    const enteringStock=panel==="stock" && (activePanel!==panel || changedSection || !samePage);
    if(!samePage || activePanel!==panel)el("message").textContent="";
    activate(panel);
    if(panel==="salesDashboard")window.salesDashboard.open();
    if(panel==="stock"){
      const params=new URLSearchParams(location.hash.split("?")[1]),q=params.get("q");
      if(enteringStock && params.get("accion")==="reposicion")el("invViewRestock").click();
      else if(enteringStock && q!==null){el("lookup").value=q;el("stockBalance").value="";el("invViewStock").click();}
      showStock(el("lookup").value.trim(),samePage&&!changedSection?stockPage:0).catch(err=>{el("items").textContent=err.message;});
    }
    if(panel==="history")window.historicalReports.open();
    if(panel==="reports"){
      const params=new URLSearchParams(location.hash.split("?")[1]),name=params.get("tipo");
      if(changedSection && [...el("reportName").options].some(o=>o.value===name)){
        el("reportName").value=name;
        for(const [key,id] of [["desde","startDate"],["hasta","endDate"]]){
          if(/^\d{4}-\d{2}-\d{2}$/.test(params.get(key)))el(id).value=params.get(key);
        }
      }
      currentReport().catch(err=>{el("result").textContent=err.message;});
    }
  }
  document.addEventListener("click",event=>{
    if(event.defaultPrevented || event.button!==0 || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey)return;
    const a=event.target.closest("a[href]");
    if(a?.origin===location.origin && a.pathname==="/app/pedidos-proveedor" && !a.target && !a.hasAttribute("download")){
      event.preventDefault();openSupplierOrders(a.pathname+a.search);return;
    }
    if(!a || a.classList.contains("skip") || a.hasAttribute("download") || a.target || a.origin!==location.origin || !["/","/caja","/gestion"].includes(a.pathname))return;
    event.preventDefault();go(a.pathname+a.hash);
  });
  window.addEventListener("popstate",render);
  return {go,slug,signedIn,render,requested,endManagement,signOut,updateAccount,markLauncher(){launcherSession=true;}};
})();

(async()=>{
  const origin=sessionStorage.getItem("anaquel/origen-tarea");
  if(origin && /^\/app\/[a-z]+(?:\?.*)?$/.test(origin)){
    document.querySelector(".mesa-return").href=origin;
    document.body.classList.add("mesa-task");
  }
  const code=location.hash.match(/^#entrada=([A-Za-z0-9_-]{32,100})(?:&seccion=(informes))?$/);
  if(code)history.replaceState(null,"",location.pathname);
  try{
    const login=await window.MesaSesion.resume(code?.[1]);
    if(!login){storeNavigation.render();return;}
    storeNavigation.markLauncher();await enterManagement(login.clave,login.espacio);
    if(code?.[2]==="informes")storeNavigation.go("/gestion#informes");
  }catch(err){el("homeNotice").textContent=err.message;storeNavigation.render();}
})();
