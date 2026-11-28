"use strict";
window.MesaNav=(()=>{
  const groups={producto:["Producto","*"],inicio:["Inicio","*"],ventas:["Ventas","gerencia contabilidad"],inventario:["Inventario","almacen gerencia"],"pedidos-proveedor":["Pedidos y entregas","almacen gerencia contabilidad"],consignaciones:["Consignación","almacen gerencia contabilidad"],"en-firme":["En firme","almacen gerencia contabilidad"],apartados:["Apartados","almacen gerencia caja"],informes:["Informes","almacen gerencia contabilidad"],catalogo:["Catálogo","gerencia"],precios:["Precios","gerencia"],documentos:["Documentos","*"],historia:["Archivo histórico","gerencia contabilidad"],facturacion:["Facturación","gerencia contabilidad"]};
  function permits(account,section){
    return !!account && !account.caja_solo && Object.hasOwn(groups,section) &&
      (groups[section][1]==="*" || groups[section][1].split(" ").includes(account.role)) &&
      (section!=="historia" || !!account.historia_migrada && !account.historia_resumida);
  }
  function mount(){
    const id=s=>document.getElementById(s);
    let member=null;
    const smallScreen=window.matchMedia("(max-width: 959px)");
    const drawer=id("nav-drawer"),sidebar=id("section-bar"),menuButton=id("menu-open");
    const cash=id("cash-link"),list=id("nav-main");
    const sections=[
      ["ventas","Ventas y caja",["caja","ventas","apartados","facturacion"]],
      ["existencias","Productos",["inventario","catalogo","precios","consignaciones","en-firme","producto"]],
      ["proveedores","Proveedores",["pedidos-proveedor"]],
      ["consulta","Consultas",["informes","documentos","historia"]]
    ];
    function show(account,section){
      member=account;
      id("sidebar-host").hidden=menuButton.hidden=sidebar.hidden=false;
      const canCash=["gerencia","caja"].includes(member.role);
      cash.hidden=!canCash;
      function pageLink(slug){
        const anchor=slug==="caja"?cash:document.createElement("a");
        if(slug!=="caja"){
          anchor.href=slug==="producto"?location.pathname+location.search:"/app/"+slug;
          anchor.textContent=slug==="producto"?"Ficha de producto":groups[slug][0];
        }
        anchor.className="side-link";
        if(slug===section)anchor.setAttribute("aria-current","page");else anchor.removeAttribute("aria-current");
        return anchor;
      }
      const items=document.createDocumentFragment(),home=pageLink("inicio");
      if(!member.caja_solo){home.classList.add("side-home");items.append(home);}
      for(const [key,name,entries] of sections){
        const available=entries.filter(slug=>slug==="caja"?canCash:permits(member,slug)&&(slug!=="producto"||section==="producto"));
        if(!available.length)continue;
        const group=document.createElement("section"),label=document.createElement("h2"),links=document.createElement("ul");
        group.className="side-group";label.id="nav-group-"+key;label.textContent=name;
        links.setAttribute("aria-labelledby",label.id);
        group.append(label,links);
        for(const slug of available){
          const item=document.createElement("li");item.append(pageLink(slug));links.append(item);
        }
        items.append(group);
      }
      if(!canCash)sidebar.append(cash);
      list.replaceChildren(items);
      if(!smallScreen.matches){
        const link=sidebar.querySelector('[aria-current="page"]');
        if(link){
          const bounds=sidebar.getBoundingClientRect(),position=link.getBoundingClientRect();
          if(position.bottom>bounds.bottom)sidebar.scrollTop+=position.bottom-bounds.bottom;
          else if(position.top<bounds.top)sidebar.scrollTop+=position.top-bounds.top;
        }
      }
    }
    function hide(){
      closeDrawer(false);member=null;cash.hidden=true;cash.removeAttribute("aria-current");sidebar.append(cash);list.replaceChildren();
      id("sidebar-host").hidden=sidebar.hidden=menuButton.hidden=true;
    }
    function currentLink(){
      return sidebar.querySelector('[aria-current="page"]')||sidebar.querySelector("a:not([hidden])");
    }
    function closeDrawer(restore=true){
      if(!drawer.open)return;
      drawer.close();id("sidebar-host").append(sidebar);
      menuButton.setAttribute("aria-expanded","false");document.body.classList.remove("drawer-open");
      if(restore && member)(smallScreen.matches?menuButton:currentLink())?.focus({preventScroll:true});
    }
    menuButton.onclick=()=>{
      if(!smallScreen.matches||!member||drawer.open)return;
      id("drawer-links").append(sidebar);drawer.showModal();
      menuButton.setAttribute("aria-expanded","true");document.body.classList.add("drawer-open");
      (currentLink()||id("nav-close")).focus();
    };
    id("nav-close").onclick=()=>closeDrawer();
    drawer.addEventListener("cancel",event=>{event.preventDefault();closeDrawer();});
    drawer.addEventListener("click",event=>{
      if(event.target!==drawer)return;
      const edge=drawer.getBoundingClientRect();
      if(event.clientX<edge.left||event.clientX>=edge.right||event.clientY<edge.top||event.clientY>=edge.bottom)closeDrawer();
    });
    drawer.addEventListener("keydown",event=>{
      if(event.key!=="Tab")return;
      const links=[...drawer.querySelectorAll('button,a[href]')].filter(el=>!el.hidden && el.getClientRects().length);
      const first=links[0],last=links[links.length-1];
      if(event.shiftKey && document.activeElement===first){event.preventDefault();last.focus();}
      else if(!event.shiftKey && document.activeElement===last){event.preventDefault();first.focus();}
    });
    smallScreen.addEventListener("change",()=>{
      if(drawer.open)closeDrawer();
      else if(smallScreen.matches && sidebar.contains(document.activeElement))menuButton.focus();
    });
    return {show,hide,close:closeDrawer,isOpen:()=>drawer.open};
  }
  function locationLabel(value){
    return ["Anaquel · Sucursal de ejemplo","Sucursal principal"].includes(value)?"Anaquel":value;
  }
  function stockZone(value){
    const name=locationLabel(value);
    return name && name!=="Anaquel" && value!=="Anaquel · Ensayo"?name:null;
  }
  function transferZone(value){
    return value ? stockZone(value)||"Inventario principal" : null;
  }
  function receiptContext(value,withLabel=false){
    if(value==="Anaquel · Ensayo")return "Entorno de ensayo";
    const zone=stockZone(value);
    return zone && withLabel?"Zona de inventario: "+zone:zone;
  }
  return {groups,permits,mount,locationLabel,stockZone,transferZone,receiptContext};
})();
