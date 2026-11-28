"use strict";

window.documentPanels=(()=>{
  const modules={
    compras:{queue:"Seguimiento de compras",scope:"Fecha del borrador o pedido",search:"Folio, proveedor u operador",columns:["Responsable o proveedor","Unidades pendientes","Registro"],states:{borrador:"Borradores por aprobar",parcial:"Recepción parcial",por_recibir:"Por recibir",recibido:"Recibidos"}},
    apartados:{queue:"Reservas y entregas",scope:"Fecha de creación",search:"Folio o referencia de cliente",columns:["Referencia de cliente","Ejemplares","Vencimiento"],states:{vencido:"Vencidos por cerrar",vence_pronto:"Vencen en 48 horas",activo:"Vigentes",entregado:"Entregados",liberado:"Liberados",caducado_cerrado:"Vencidos cerrados"}},
    precios:{queue:"Precios por artículo",search:"Título o código",columns:["Artículo","En tienda","Precio vigente"],states:{sin_precio:"Sin precio de lista",vigente:"Con promoción",programada:"Promoción futura",lista:"Precio de lista"}},
    catalogo:{queue:"Artículos del inventario",search:"Título o código",columns:["Artículo","En tienda","Precio de lista"],states:{sin_precio:"Precio pendiente",sin_isbn:"Sin ISBN y con precio",catalogado:"Con ISBN y precio"}}
  };
  const nf=new Intl.NumberFormat("es-MX");
  const dates=new Intl.DateTimeFormat("es-MX",{year:"numeric",month:"short",day:"numeric",timeZone:"America/Mexico_City"});
  function node(tag,text,parent,cls){
    const x=document.createElement(tag);
    if(text!=null)x.textContent=text;
    if(cls)x.className=cls;
    if(parent)parent.append(x);
    return x;
  }
  function action(parent,text,run,cls){
    const b=node("button",text,parent,cls||"quiet");b.type="button";b.onclick=()=>run();return b;
  }
  function actionLabel(section,row){
    const manager=actor.role==="gerencia",warehouse=actor.role==="almacen";
    if(row.clase==="borrador")return "Revisar borrador";
    if(row.clase==="pedido")return (warehouse||manager)&&row.estado!=="recibido"?"Recibir pedido":"Ver pedido";
    if(row.clase==="apartado"){
      if(warehouse||["entregado","liberado","caducado_cerrado"].includes(row.estado))return "Ver apartado";
      return row.estado==="vencido"?"Cerrar vencimiento":"Gestionar entrega";
    }
    if(section==="precios" || row.estado==="sin_precio")return "Revisar precio";
    return "Ver ficha";
  }
  function panel(section,area,{openRow,primary,primaryLabel},initial="todos"){
    const info=modules[section];let state=initial,page=0,days="todos",term="",revision=0;
    area.replaceChildren();const cover=node("div",null,area,"erp-panel");
    const kpis=node("div",null,cover,"erp-metrics");
    const grid=node("div",null,cover,"erp-workgrid");
    const work=node("div",null,grid,"erp-work");
    const header=node("div",null,work,"erp-queuehead");
    node("h3",info.queue,header);const tally=node("span","",header);
    const filters=node("form",null,work,"erp-filters");filters.setAttribute("aria-label","Filtrar "+info.queue);
    const searchLabel=node("label",info.search,filters),q=node("input",null,searchLabel);
    q.type="search";q.autocomplete="off";q.maxLength=120;q.placeholder=info.search;
    if(section==="catalogo" || section==="precios"){
      window.MesaAutocompletarProducto?.mount(q,{
        activo:()=>!!actor && cover.isConnected && !cover.closest("[hidden]"),
        buscar:(text,signal)=>request("catalogo/sugerencias?"+new URLSearchParams({q:text,alcance:"local"}),{signal}),
        elegir:book=>{q.value=book.code;filters.requestSubmit();}
      });
    }
    const statusLabel=node("label","Estado",filters),select=node("select",null,statusLabel);
    const available=Object.entries(info.states).filter(([id])=>section!=="compras" || actor.role!=="contabilidad" || id!=="borrador");
    for(const [k,v] of [["todos","Todos"],...available])option(select,k,v);
    select.value=state;
    let period=null;
    if(info.scope){
      const l=node("label",info.scope,filters);period=node("select",null,l);
      for(const [k,v] of [["todos","Todo el período"],["7","Últimos 7 días"],["30","Últimos 30 días"],["90","Últimos 90 días"]])option(period,k,v);
    }
    const submit=node("button","Aplicar filtros",filters,"quiet");submit.type="submit";
    const status=node("p","",work,"erp-status");status.setAttribute("role","status");
    const rows=node("div",null,work,"erp-results");const pager=node("div",null,work,"erp-pager");
    const side=node("aside",null,grid,"erp-distribution");
    node("h3","Distribución por estado",side);const bars=node("div",null,side);
    function filter(next){state=next;select.value=next;draw(0);}
    filters.onsubmit=e=>{e.preventDefault();state=select.value;days=period?.value||"todos";term=q.value.trim();draw(0);};
    select.onchange=()=>filters.requestSubmit();if(period)period.onchange=()=>filters.requestSubmit();
    function metric(label,value,id,detail){
      const b=action(kpis,"",()=>filter(id),"erp-metric");b.setAttribute("aria-pressed",state===id);
      node("span",label,b);node("strong",nf.format(value),b);
      if(detail)node("small",detail,b);
    }
    function metrics(data){
      kpis.replaceChildren();bars.replaceChildren();
      const total=data.estados.reduce((n,g)=>n+g.registros,0);
      metric(section==="catalogo"||section==="precios"?"Artículos registrados":"Registros del período",total,"todos");
      for(const group of data.estados.slice(0,3)){
        let detail;
        if(section==="compras" && group.estado!=="recibido")detail=nf.format(group.unidades)+(group.estado==="borrador"?" unidades solicitadas":" unidades por recibir");
        if(section==="apartados")detail=nf.format(group.unidades)+" ejemplares";
        metric(info.states[group.estado],group.registros,group.estado,detail);
      }
      for(const g of data.estados){
        const line=action(bars,"",()=>filter(g.estado),"erp-bar");line.setAttribute("aria-label",info.states[g.estado]+", "+g.registros);
        node("span",info.states[g.estado],line);node("strong",nf.format(g.registros),line);
        const meter=node("progress",null,line);meter.max=Math.max(total,1);meter.value=g.registros;meter.setAttribute("aria-label",info.states[g.estado]);
      }
    }
    function table(list){
      const scroll=node("div",null,rows,"table-scroll"),t=node("table",null,scroll);const h=t.createTHead().insertRow(),body=t.createTBody();
      for(const label of [info.columns[0],"Estado",...info.columns.slice(1),"Acción"]){const th=node("th",label,h);th.scope="col";}
      for(const row of list){
        const tr=body.insertRow(),main=tr.insertCell();
        node("strong",row.titulo,main);node("small",row.referencia,main);
        node("span",info.states[row.estado],tr.insertCell(),"erp-state erp-"+row.estado);
        const quantity=tr.insertCell(),value=tr.insertCell();
        quantity.dataset.label=info.columns[1];quantity.textContent=nf.format(row.unidades);
        value.dataset.label=info.columns[2];value.textContent=["compras","apartados"].includes(section)?dates.format(new Date(row.fecha)):row.importe==null?"Por verificar":money(row.importe);
        const b=action(tr.insertCell(),actionLabel(section,row),async()=>{
          b.disabled=true;
          try{await openRow(row);}catch(e){if(area.isConnected)status.textContent=e.message;}finally{b.disabled=false;}
        },"erp-rowaction");
      }
    }
    async function draw(offset){
      page=offset;const version=++revision;status.textContent="Consultando…";pager.replaceChildren();
      const qs=new URLSearchParams({estado:state,dias:days,q:term,offset:String(offset)});
      try{
        const data=await request("panel/"+section+"?"+qs);
        if(version!==revision || !cover.isConnected)return;
        metrics(data);rows.replaceChildren();
        const filtered=data.estados.filter(g=>state==="todos"||g.estado===state).reduce((n,g)=>n+g.registros,0);
        tally.textContent=nf.format(filtered)+(filtered===1?" registro":" registros");status.textContent="";
        if(!data.filas.length){
          const empty=node("div",null,rows,"erp-empty");
          node("strong",filtered?"Fin de los resultados.":state!=="todos"||term||days!=="todos"?"No hay registros con estos filtros.":"Sin registros.",empty);
          if(state!=="todos"||term||days!=="todos")action(empty,"Quitar filtros",()=>{term="";q.value="";days="todos";if(period)period.value="todos";filter("todos");});
          else if(primary)action(empty,primaryLabel,primary);
        }else table(data.filas);
        if(page || data.siguiente){
          const prev=action(pager,"Anterior",()=>draw(Math.max(0,page-15)));prev.disabled=!page;
          node("span",(page+1)+"–"+(page+data.filas.length)+" de "+nf.format(filtered),pager);
          const next=action(pager,"Siguiente",()=>draw(page+15));next.disabled=!data.siguiente;
        }
      }catch(e){if(version===revision && cover.isConnected){status.textContent=e.message;rows.replaceChildren();kpis.replaceChildren();bars.replaceChildren();action(rows,"Volver a consultar",()=>draw(page));}}
    }
    return draw(0);
  }
  function catalog(mode="board"){
    el("catalogBoard").hidden=mode!=="board";el("catalogBookForm").hidden=mode!=="book";el("catalogLocationForm").hidden=mode!=="location";
    if(mode!=="board"){
      el(mode==="book"?"bookCode":"locationName").focus();return;
    }
    const area=el("catalogBoard");
    return panel("catalogo",area,{primaryLabel:"Nuevo artículo",primary:()=>catalog("book"),openRow:row=>{
      if(row.estado==="sin_precio")storeNavigation.go("/gestion#precios?articulo="+encodeURIComponent(row.id));
      else reportSources.openArticle(row.id);
    }});
  }
  document.addEventListener("DOMContentLoaded",()=>{
    document.getElementById("catalogBack").onclick=()=>catalog();
    document.getElementById("catalogCreate").onclick=()=>catalog("book");
  });
  return {panel,catalog};
})();
