"use strict";

const erpShell=(()=>{
  const byId=id=>document.getElementById(id);
  const sidebar=byId("sidebar"),dialog=byId("commandDialog");
  const modules=[...sidebar.querySelectorAll("[data-module]")];
  const roleNames={gerencia:"Gerencia",almacen:"Almacén",contabilidad:"Contabilidad",caja:"Caja"};
  function closeMenu(restore=false){
    const open=document.body.classList.contains("menu-open");
    document.body.classList.remove("menu-open");
    byId("navScrim").hidden=true;byId("openMenu").setAttribute("aria-expanded","false");
    if(open && restore)byId("openMenu").focus();
  }
  byId("openMenu").onclick=()=>{
    document.body.classList.add("menu-open");byId("navScrim").hidden=false;
    byId("openMenu").setAttribute("aria-expanded","true");byId("closeMenu").focus();
  };
  byId("closeMenu").onclick=byId("navScrim").onclick=()=>closeMenu(true);
  const fold=t=>t.normalize("NFD").replace(/[\u0300-\u036f]/g,"").toLowerCase().trim();
  function updateSearch(){
    const list=byId("commandResults"),term=byId("commandQuery").value.trim();list.replaceChildren();
    function item(text,path){
      const button=document.createElement("button");button.type="button";button.className="command-row";button.textContent=text;
      button.onclick=()=>{dialog.close();storeNavigation.go(path);};list.append(button);
    }
    const matches=modules.filter(a=>!a.hidden && fold(a.textContent).includes(fold(term)));
    for(const a of matches)item(a.textContent,a.getAttribute("href"));
    if(term && authorizedTabs.includes("stock"))item("Buscar «"+term+"» en inventario","/gestion#inventario?q="+encodeURIComponent(term));
    if(!list.childElementCount)list.textContent="Sin coincidencias.";
  }
  function search(){
    closeMenu();byId("commandQuery").value="";updateSearch();if(!dialog.open)dialog.showModal();byId("commandQuery").focus();
  }
  byId("openSearch").onclick=search;byId("closeSearch").onclick=()=>dialog.close();byId("commandQuery").oninput=updateSearch;
  dialog.addEventListener("keydown",event=>{
    const result=[...byId("commandResults").querySelectorAll("button")];
    const index=result.indexOf(document.activeElement);
    if(event.key==="Enter" && document.activeElement===byId("commandQuery")){event.preventDefault();result[0]?.click();}
    if(["ArrowDown","ArrowUp"].includes(event.key)&&result.length){event.preventDefault();result[(index+(event.key==="ArrowDown"?1:-1)+result.length)%result.length].focus();}
  });
  document.addEventListener("keydown",e=>{
    if((e.ctrlKey||e.metaKey)&&e.key.toLowerCase()==="k"){e.preventDefault();if(!document.querySelector("dialog[open]")||dialog.open)search();}
    if(e.key==="Escape")closeMenu(true);
    if(e.key==="Tab"&&document.body.classList.contains("menu-open")){
      const controls=[...sidebar.querySelectorAll("button,a[href]")].filter(n=>n.getClientRects().length);
      if(e.shiftKey&&document.activeElement===controls[0]){e.preventDefault();controls.at(-1).focus();}
      if(!e.shiftKey&&document.activeElement===controls.at(-1)){e.preventDefault();controls[0].focus();}
    }
  });
  matchMedia("(min-width:761px)").addEventListener("change",e=>{if(e.matches)closeMenu();});
  function draw(title,panel,member){
    byId("activeTitle").textContent=title;
    byId("operatorLabel").textContent=member?.operator||"Mi cuenta";
    byId("roleLabel").textContent=roleNames[member?.role]||"Acceso de personal";
    byId("avatar").textContent=member?member.operator.trim().split(/\s+/).slice(0,2).map(n=>n[0]).join("").toUpperCase():"C";
    byId("gestionLogout").hidden=!member;
    for(const a of modules){
      const id=a.dataset.module;
      const allowed=id==="cash"?member&&["caja","gerencia"].includes(member.role):authorizedTabs.includes(id);
      a.hidden=id==="history"?!allowed:Boolean(member && !allowed && !(member.role==="caja"&&["reports","apartados"].includes(id)));
      if(allowed)a.dataset.panel=id;else delete a.dataset.panel;
      if(id===panel)a.setAttribute("aria-current","page");else a.removeAttribute("aria-current");
    }
    for(const group of sidebar.querySelectorAll(".nav-group"))group.hidden=![...group.querySelectorAll("a")].some(a=>!a.hidden);
    closeMenu();
  }
  function buildReports(){
    const list=byId("reportLibrary");list.replaceChildren();
    for(const opt of byId("reportName").options){
      const b=document.createElement("button");b.type="button";b.dataset.report=opt.value;b.textContent=opt.text;
      b.onclick=()=>{byId("reportName").value=opt.value;byId("reportName").dispatchEvent(new Event("change"));};
      list.append(b);
    }
  }
  function selectReport(name){
    byId("reportHeading").textContent=byId("reportName").selectedOptions[0]?.text||"Resultados";
    for(const b of byId("reportLibrary").children)b.setAttribute("aria-pressed",String(b.dataset.report===name));
  }
  return {draw,buildReports,selectReport};
})();
