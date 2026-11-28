"use strict";
const el = id => document.getElementById(id);
let authorizedTabs=[], activePanel=null, stockPage=0, stockTerm="", stockRevision=0, reportRevision=0;
let token="", slot="", actor=null, selected=null, busy=false, offset=0, lastReport="";
let managementVersion=0,authAttempt=0,temporaryManagement=false;
let countRequest=0, countRevision=null;
const money = n => n==null?"Precio por verificar":new Intl.NumberFormat("es-MX",{style:"currency",currency:"MXN"}).format(n/100);
function cents(value){
  if(!/^\d{1,7}(\.\d{1,2})?$/.test(value.trim())) throw Error("Escriba el importe en pesos y centavos.");
  const [whole,dec=""]=value.trim().split(".");
  return Number(whole)*100+Number(dec.padEnd(2,"0"));
}
function bind(id,event,fn){
  el(id).addEventListener(event,async e=>{
    e.preventDefault();el("message").textContent="";
    try{await fn();}catch(err){el("message").textContent=err.message;}
  });
}
async function request(path,options={},raw=false){
  const version=managementVersion;
  const r=await fetch("/api/v1/"+path,{...options,headers:{Authorization:"Bearer "+token,...options.headers}});
  if(!r.ok){let data={};try{data=await r.json();}catch(_){}const e=Error(data.error||"Servicio temporalmente no disponible.");e.status=r.status;e.reposicionActualizada=data.reposicion_actualizada;e.countChanged=data.conteo_modificado===true;throw e;}
  const value=await (raw==="blob"?r.blob():raw?r.text():r.json());
  if(version!==managementVersion)throw Error("La sesión de gestión cambió.");
  return value;
}
function updatePending(){
  const stored=localStorage.getItem(slot),pending=!!stored;
  el("pending").querySelector("p").textContent=cardTypes.pendingMessage(stored);
  el("pending").hidden=!pending;
  el("gestionRetry").disabled=busy;
  for(const button of document.querySelectorAll("[data-document-write]"))button.disabled=pending || busy;
  for(const form of [el("createBook"),el("createLocation")])form.querySelector("button").disabled=pending||busy;
  el("movement").querySelector('button[type="submit"]').disabled=pending || busy || (el("kind").value==="conteo" && countRevision===null);
}
async function transmit(){
  const stored=localStorage.getItem(slot);
  if(!stored||busy)return;
  busy=true;updatePending();
  const job=JSON.parse(stored);
  let r;
  try{
    r=await request(job.path,{method:"POST",headers:{"Content-Type":"application/json","Idempotency-Key":job.key},body:JSON.stringify(job.body)});
    if(localStorage.getItem(slot)===stored)localStorage.removeItem(slot);
  }catch(err){
    if([400,403,409].includes(err.status)&&localStorage.getItem(slot)===stored)localStorage.removeItem(slot);
    if(err.countChanged && job.path==="inventario/documentos" && job.body.kind==="conteo" && selected?.id===job.body.lines[0].book && el("kind").value==="conteo"){
      resetCount();el("units").disabled=true;
      el("countStatus").hidden=false;el("countStatus").textContent="Hubo movimientos desde que empezaste. Vuelve a contar este artículo.";el("retryCount").hidden=false;
    }
    throw err.status?err:Error("Se perdió la conexión. Recupere la operación cuando vuelva el servicio.");
  }finally{busy=false;updatePending();}
  el("message").textContent=job.label+" · "+(r.documento||r.document||r.id||r.name||"Confirmado");
  if(job.path==="inventario/documentos"){window.inventoryDashboard?.refresh();selected=null;el("movement").hidden=true;el("selectedBook").hidden=true;el("movement").reset();resetCount();el("unitsLabel").textContent="Unidades";el("units").min=1;el("destinationField").hidden=true;showStock(stockTerm,stockPage).catch(err=>{el("items").textContent=err.message;});}
  if(job.path==="catalogo/alta"){el("createBook").reset();if(activePanel==="catalog")window.documentPanels?.catalog();}
  if(job.path==="ubicaciones"){el("createLocation").reset();if(activePanel==="catalog")window.documentPanels?.catalog();}
  if(job.path==="compras/borradores" && job.body.origen==="reposicion"){
    window.inventoryDashboard?.draftConfirmed(r);
    return;
  }
  staffDocuments.confirmed(job.path,r);
}
async function withWriteLock(run){
  if(!navigator.locks)return run();
  return navigator.locks.request(slot,{ifAvailable:true},lock=>{
    if(!lock)throw Error("Otra operación está en curso.");
    return run();
  });
}
function write(path,body,label){
  const version=managementVersion;
  return withWriteLock(async()=>{
    if(version!==managementVersion)throw Error("La sesión de gestión cambió.");
    if(busy||localStorage.getItem(slot))throw Error("Recupere la operación pendiente.");
    localStorage.setItem(slot,JSON.stringify({key:crypto.randomUUID(),path,body,label}));
    await transmit();
  });
}
function option(list,value,text){const o=document.createElement("option");o.value=value;o.textContent=text;list.append(o);}
function activate(id,showDefault=true){
  activePanel=id;
  const documentTab=Object.prototype.hasOwnProperty.call(staffDocuments.tabs,id);
  for(const k of ["stock","catalog","reports","documents","history","salesDashboard"])el(k).hidden=k!==(documentTab?"documents":id);
  if(documentTab)staffDocuments.open(id,showDefault);
  if(id==="catalog" && showDefault){
    const target=new URLSearchParams(location.hash.split("?")[1]).get("accion");
    window.documentPanels?.catalog(target==="nuevo"?"book":target==="ubicacion"?"location":"board");
  }
  if(id==="stock")window.inventoryDashboard?.refresh();

}
function clearManagement(){
  managementVersion++;authAttempt++;
  el("catalogBoard").replaceChildren();el("documentIntro").textContent="";window.inventoryDashboard?.clear();
  window.salesDashboard?.clear();el("salesDashboard").hidden=true;
  window.historicalReports?.clear();el("historyHome").hidden=true;el("historyFromReports").hidden=true;el("history").hidden=true;
  token="";slot="";actor=null;selected=null;authorizedTabs=[];temporaryManagement=false;
  resetCount();
  activePanel=null;stockPage=0;stockTerm="";stockRevision++;reportRevision++;offset=0;lastReport="";
  const detail=el("reportSource");
  if(detail?.open)detail.close();
  for(const form of el("desk").querySelectorAll("form"))form.reset();
  for(const id of ["reportLibrary","reportName","items","result","selection","documentTitle","documentModes","documentView","destination","identity","sourceContent","sourceTitle","sourceStatus"])el(id).replaceChildren();
  el("kind").querySelector('option[value="ajuste"]')?.remove();
  el("kind").querySelector('option[value="traslado"]')?.remove();
  el("unitsLabel").textContent="Unidades";el("units").min=1;
  for(const id of ["stock","catalog","reports","documents","desk","pending","selectedBook","movement","destinationField","reportActions","stockPaging","clearStock"])el(id).hidden=true;
  el("lookup").value="";el("message").textContent="";el("credential").value="";el("access").hidden=false;
}
async function enterManagement(key,stableScope){
  const attempt=++authAttempt, route=location.pathname+location.hash;
  const session=await request("sesion",{headers:{Authorization:"Bearer "+key}});
  if(!["almacen","gerencia","contabilidad","caja"].includes(session.role))throw Error("Esta clave no tiene acceso a los módulos de tienda.");
  const tabs=session.role==="caja"?[]:session.role==="contabilidad"?["salesDashboard","reports"]:session.role==="gerencia"?["salesDashboard","stock","catalog","reports"]:["stock","reports"];
  if(session.historia_migrada && ["gerencia","contabilidad"].includes(session.role))tabs.push("history");
  tabs.push(...Object.keys(staffDocuments.tabs).filter(id=>staffDocuments.tabs[id].roles.includes(session.role)));
  const hash=stableScope || Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(key))),n=>n.toString(16).padStart(2,"0")).join("");
  if(attempt!==authAttempt || route!==location.pathname+location.hash)return;
  const target=storeNavigation.requested();
  if(target && !tabs.includes(target.id)){
    el("credential").value="";el("credential").focus();
    el("managementSubmit").textContent="Entrar con otra cuenta";
    throw Error("Esta cuenta no tiene acceso a "+target.name+". Use una clave de "+target.access+".");
  }
  const separate=(window.cashWorkspace?.active() && !window.cashWorkspace.sameScope(hash)) || (actor && token!==key);
  clearManagement();
  token=key;actor=session;slot="anaquel/gestion/"+hash;authorizedTabs=tabs;
  temporaryManagement=Boolean(separate);
  if(tabs.includes("stock")){
    request("ubicaciones?offset=0").then(places=>{
      if(attempt===authAttempt && places.some(p=>p.name!==session.location) && !el("kind").querySelector('option[value="traslado"]')){
        option(el("kind"),"traslado","Traslado de inventario");
      }
    }).catch(()=>{});
  }
  if(actor.role==="gerencia")option(el("kind"),"ajuste","Ajustar existencias con motivo");
  el("historyHome").hidden=!tabs.includes("history");el("historyFromReports").hidden=!tabs.includes("history");
  const reports={valoracion:"Valoración",antiguedad:"Antigüedad",rotacion:"Rotación",saldos_negativos:"Saldos físicos negativos"};
  if(actor.role!=="almacen")Object.assign(reports,{caja:"Arqueo de caja",ventas:"Ventas y devoluciones",margen:"Margen por partida"});
  for(const [v,t] of Object.entries(reports))option(el("reportName"),v,t);
  erpShell.buildReports();
  const calendar=new Intl.DateTimeFormat("sv-SE",{timeZone:"America/Mexico_City"});
  const today=new Date(),start=new Date(today);start.setUTCDate(start.getUTCDate()-29);
  el("startDate").value=calendar.format(start);el("endDate").value=calendar.format(today);
  if(actor.role==="gerencia" || actor.role==="contabilidad")el("reportName").value="ventas";
  el("identity").textContent=actor.operator;
  el("credential").value="";el("access").hidden=true;el("desk").hidden=false;updatePending();
  storeNavigation.signedIn(actor);
}
bind("signIn","submit",async()=>{
  const button=el("signIn").querySelector("button");
  if(button.disabled)return;
  button.disabled=true;
  try{await enterManagement(el("credential").value.trim());}
  finally{button.disabled=false;}
});
async function showStock(term="",page=0){
  const revision=++stockRevision;
  selected=null;el("movement").hidden=true;el("selectedBook").hidden=true;
  el("items").textContent="Consultando inventario…";el("stockPaging").hidden=true;
  const filter=el("stockBalance").value;
  window.inventoryDashboard?.listLoading(filter);
  const query=new URLSearchParams({q:term,offset:String(page)});
  if(filter)query.set("saldo",filter);
  query.set("orden",el("stockSort").value);
  let rows;
  try{rows=await request("catalogo?"+query);}
  catch(err){if(revision===stockRevision)el("items").textContent=err.message;return;}
  if(revision!==stockRevision) return;
  stockPage=page;stockTerm=term;el("clearStock").hidden=!term && !filter;
  window.inventoryDashboard?.listLoaded(page,rows.length);
  el("stockPaging").hidden=!page && rows.length<50;
  el("stockPrev").disabled=!page;el("stockNext").disabled=rows.length<50;
  el("items").replaceChildren();
  if(!rows.length){el("items").textContent=filter || term?"Sin artículos para esta búsqueda.":"Todavía no hay artículos en esta página.";return;}
  const table=document.createElement("table"),head=table.createTHead().insertRow();
  for(const name of ["Título","Código","En tienda","Disponibles","Apartados","Precio"]){
    const th=document.createElement("th");th.scope="col";th.textContent=name;head.append(th);
  }
  const body=table.createTBody();
  for(const b of rows){
    const row=body.insertRow(),button=document.createElement("button");
    button.className="book-link";button.textContent=b.title;
    button.onclick=()=>selectStockBook(b);
    row.insertCell().append(button);
    for(const value of [b.code,b.physical_quantity,b.quantity,b.physical_quantity-b.quantity,money(b.price)])row.insertCell().textContent=value;
    if(b.physical_quantity<0)row.cells[2].classList.add("inventory-deficit");
  }
  el("items").append(table);
}
function selectStockBook(b){
  selected=b;el("movement").hidden=false;el("selectedBook").hidden=false;
  el("selection").textContent=b.title+" · "+b.physical_quantity+" en tienda · "+b.quantity+" disponibles";
  el("selectedBook").scrollIntoView({block:"start"});el("selection").focus({preventScroll:true});
  if(el("kind").value==="conteo")startCount();
}
function resetCount(){
  ++countRequest;countRevision=null;
  el("units").value="";el("units").disabled=false;
  el("countStatus").hidden=true;el("retryCount").hidden=true;
}
async function startCount(){
  resetCount();
  const requestId=countRequest,book=selected;
  if(!book)return;
  const active=()=>requestId===countRequest && book===selected && el("kind").value==="conteo";
  const status=el("countStatus");
  status.hidden=false;status.textContent="Consultando saldo…";el("units").disabled=true;updatePending();
  try{
    const current=await request("catalogo/producto?"+new URLSearchParams({id:book.id,conteo:"1"}));
    if(!active())return;
    if(!Number.isSafeInteger(current.revision_movimientos) || current.revision_movimientos<0 || !Number.isSafeInteger(current.physical_quantity))throw Error("No se pudo consultar el saldo para el conteo.");
    selected=current;countRevision=current.revision_movimientos;
    el("selection").textContent=current.title+" · "+current.physical_quantity+" en tienda · "+current.quantity+" disponibles";
    status.hidden=true;el("units").disabled=false;updatePending();el("units").focus();
  }catch(err){
    if(active()){status.textContent=err.message;el("retryCount").hidden=false;}
  }
}
bind("retryCount","click",startCount);
const lookup=el("lookup");
window.MesaAutocompletarProducto?.mount(lookup,{
  activo:()=>!!actor && activePanel==="stock" && !lookup.closest("[hidden]"),
  buscar:(q,signal)=>request("catalogo/sugerencias?"+new URLSearchParams({q,saldo:el("stockBalance").value||"local"}),{signal}),
  elegir:async item=>{
    const rev=++stockRevision,typed=lookup.value;
    try{
      const book=await request("catalogo/producto?"+new URLSearchParams({id:item.id}));
      if(rev===stockRevision && lookup.value===typed && activePanel==="stock"){lookup.value=item.code;selectStockBook(book);}
    }catch(err){if(rev===stockRevision)el("message").textContent=err.message;}
  }
});
for(const id of ["bookTitle","bookCode","isbn"]){
  const field=el(id);
  window.MesaAutocompletarProducto?.mount(field,{
    activo:()=>actor?.role==="gerencia" && !field.closest("[hidden]"),
    buscar:(q,signal)=>request("catalogo/sugerencias?"+new URLSearchParams({q}),{signal}),
    elegir:book=>storeNavigation.go("/gestion#inventario?q="+encodeURIComponent(book.code))
  });
}
bind("searchStock","submit",()=>showStock(el("lookup").value.trim(),0));
bind("stockBalance","change",()=>showStock(el("lookup").value.trim(),0));
bind("stockSort","change",()=>showStock(el("lookup").value.trim(),0));
bind("printLabel","click",()=>{
  if(!selected || !["gerencia","almacen"].includes(actor?.role))throw Error("Seleccione un libro en Inventario.");
  return stockLabels.preview(selected,async b=>{
    const rows=await request("catalogo?q="+encodeURIComponent(b.code));
    const current=rows.find(r=>r.id===b.id);
    if(!current)throw Error("No se encontró el artículo. Actualice el inventario antes de imprimir.");
    return current;
  });
});
bind("stockSource","click",()=>{if(selected)reportSources.openArticle(selected.id);});
bind("clearStock","click",()=>{el("lookup").value="";el("stockBalance").value="";return showStock();});
bind("stockPrev","click",()=>showStock(stockTerm,Math.max(0,stockPage-50)));
bind("stockNext","click",()=>showStock(stockTerm,stockPage+50));
bind("kind","change",async()=>{
  const kind=el("kind").value;
  el("units").min=kind==="ajuste"?-9999:kind==="conteo"?0:1;
  el("unitsLabel").textContent=kind==="ajuste"?"Variación en unidades (positiva o negativa)":"Unidades";
  const transfer=kind==="traslado";el("destinationField").hidden=!transfer;
  if(kind==="conteo")return startCount();
  resetCount();updatePending();
  if(transfer){
    el("destination").replaceChildren();let page=0,results;
    do{results=await request("ubicaciones?offset="+page);for(const {name} of results)if(name!==actor.location)option(el("destination"),name,MesaNav.transferZone(name));page+=50;}while(results.length===50);
    if(!el("destination").value)el("message").textContent="Registre la zona de destino antes del traslado.";
  }
});
bind("movement","submit",async()=>{
  if(!selected)throw Error("Seleccione el libro.");
  const kind=el("kind").value,line={book:selected.id,quantity:Number(el("units").value)};
  const body={kind,reference:el("reference").value,reason:el("reason").value,lines:[line]};
  if(kind==="ajuste"){line.delta=line.quantity;delete line.quantity;}
  if(kind==="conteo"){
    if(countRevision===null)throw Error("Consulta el saldo antes de contar.");
    line.expected=selected.physical_quantity;line.revision_movimientos=countRevision;
  }
  if(kind==="traslado"){body.destination=el("destination").value;if(!body.destination)throw Error("Seleccione un destino.");}
  await write("inventario/documentos",body,"Movimiento registrado");
});
bind("createBook","submit",()=>write("catalogo/alta",{code:el("bookCode").value,isbn:el("isbn").value||null,title:el("bookTitle").value,author:el("author").value,price:cents(el("price").value),cost:el("cost").value?cents(el("cost").value):null},"Libro guardado"));
bind("createLocation","submit",()=>write("ubicaciones",{name:el("locationName").value},"Zona de inventario guardada"));
const moneyFields=new Set(["fondo","ventas_efectivo","ventas_tarjeta","devolucion_efectivo","devolucion_tarjeta","otros_movimientos","esperado","contado","diferencia","centavos","precio_unitario","costo_unitario","margen_centavos","valor_centavos"]);
const reportLabels={
  codigo:"Código",saldo_apertura:"Saldo de apertura",unidades:"Unidades",variacion_desde_apertura:"Variación desde la apertura",deficit_pendiente:"Déficit pendiente",at:"Fecha y hora",articulo:"Artículo",titulo:"Título",centavos:"Importe (MXN)",margen_centavos:"Margen (MXN)",valor_centavos:"Valor (MXN)",
  apertura:"Apertura",cierre:"Cierre",tipo:"Operación",medio:"Medio de pago",documento:"Folio",turno:"Turno",cajero:"Cajero",
  esperado:"Efectivo esperado (MXN)",contado:"Efectivo contado (MXN)",diferencia:"Diferencia de efectivo (MXN)",
  terminal_esperado:"Neto de tarjeta en Anaquel (MXN)",terminal_reportado:"Total de terminal (MXN)",terminal_diferencia:"Diferencia de terminal (MXN)",
  hasta_30:"Hasta 30 días",dias_31_a_90:"31 a 90 días",mas_de_90:"Más de 90 días",edad_desconocida:"Sin fecha de ingreso",
  proporcion_vendida:"Proporción vendida",costo_pendiente:"Costo pendiente",venta_neta:"Venta neta",stock_actual:"Existencia actual",stock_inicial:"Existencia inicial"
};
const reportTime=new Intl.DateTimeFormat("es-MX",{timeZone:"America/Mexico_City",dateStyle:"short",timeStyle:"short"});
function stockZoneName(value){return MesaNav.stockZone(value);}

function signedMoney(value){return value>0?"+"+money(value):money(value);}
function reportValue(key,value){
  if(["location","ubicacion"].includes(key))return MesaNav.locationLabel(value);
  if(key==="terminal_reportado")return value==null?"Sin registrar":money(value);
  if(key==="terminal_diferencia")return value==null?"—":signedMoney(value);
  if(key==="terminal_esperado")return money(value);
  if(key==="diferencia" && value!=null)return signedMoney(value);
  if(value===null){if(key==="saldo_apertura")return "Sin apertura registrada";if(key==="variacion_desde_apertura")return "—";return key==="cierre"?"Abierto":"Pendiente";}
  if(moneyFields.has(key))return money(value);
  if(["at","apertura","cierre"].includes(key))return reportTime.format(new Date(value));
  if(key==="proporcion_vendida")return new Intl.NumberFormat("es-MX",{style:"percent",maximumFractionDigits:1}).format(value);
  if(typeof value==="boolean")return value?"Sí":"No";
  if(key==="medio" || key==="tipo")return ({efectivo:"Efectivo",tarjeta:"Tarjeta",venta:"Venta",devolucion:"Devolución"})[value]||value;
  return value;
}
async function report(path,page){
  const revision=++reportRevision;
  el("result").textContent="Consultando informe…";el("reportActions").hidden=true;
  const [resource,filters]=path.split("?");
  const [rows,totals]=await Promise.all([
    request(path+(filters?"&":"")+"offset="+page),
    resource==="informes/ventas"?request(resource+"/resumen?"+filters):null
  ]);
  if(revision!==reportRevision)return;
  el("result").replaceChildren();
  lastReport=path;offset=page;el("reportActions").hidden=false;el("previous").disabled=page===0;el("next").disabled=rows.length<50;el("export").disabled=!rows.length;
  el("export").textContent="Descargar informe completo (CSV)";
  if(totals){
    const summary=document.createElement("div");summary.className="report-totals";
    for(const [label,amount] of [["Venta neta del período",totals.neto],["Efectivo del período",totals.efectivo],["Tarjeta del período",totals.tarjeta]]){
      const box=document.createElement("div"),detail=document.createElement("span"),value=document.createElement("strong");
      detail.textContent=label;value.textContent=money(amount);
      box.append(detail,value);summary.append(box);
    }
    el("result").append(summary);
    if(totals.debito!=null){
      const detail=document.createElement("details"),heading=document.createElement("summary"),values=document.createElement("p");
      detail.id="periodCardTypes";heading.textContent="Neto por tipo de tarjeta";
      values.textContent="Débito "+money(totals.debito)+" · Crédito "+money(totals.credito)+" · Sin especificar "+money(totals.tarjeta_sin_tipo);
      detail.append(heading,values);el("result").append(detail);
    }
  }
  if(!rows.length){el("result").append(resource==="informes/saldos_negativos"?"Sin artículos con saldo negativo en esta página.":"Sin movimientos en esta página.");return;}
  const table=document.createElement("table"),head=table.createTHead().insertRow(),allKeys=Object.keys(rows[0]);
  const shiftColumns=["turno","cajero","apertura","cierre","fondo","esperado","contado","diferencia","terminal_esperado","terminal_reportado","terminal_diferencia"];
  const keys=resource==="informes/caja"?shiftColumns:resource==="informes/ventas"?["at","tipo","medio","centavos","documento","turno"]:resource==="informes/saldos_negativos"?["titulo","codigo","saldo_apertura","unidades","variacion_desde_apertura","articulo"]:allKeys;
  for(const k of keys){const th=document.createElement("th");th.scope="col";const label=(resource==="informes/saldos_negativos" && k==="unidades"?"Saldo actual":reportLabels[k]) || k.replaceAll("_"," ").replace(/^./,c=>c.toUpperCase())+(moneyFields.has(k)?" (MXN)":"");th.textContent=label;head.append(th);}
  const tbody=table.createTBody();for(const r of rows){const tr=tbody.insertRow();for(const k of keys){const cell=tr.insertCell();reportSources.cell(cell,k,r,path.split("/")[1].split("?")[0]);if(["documento","turno","articulo"].includes(k))cell.className="folio-cell";}}
  el("result").append(MesaOrden.labelRows(table));
}
function currentReport(){
  const name=el("reportName").value,current=name==="saldos_negativos";
  erpShell.selectReport(name);
  const scope=el("reportSalesScope");scope.hidden=name!=="ventas";
  scope.textContent=actor?.historia_migrada?"Ventas y devoluciones registradas en el piloto.":"Ventas y devoluciones registradas en Anaquel.";
  for(const id of ["startDate","endDate"]){
    el(id).disabled=current;el(id).hidden=current;
    el("reportForm").querySelector("label[for="+id+"]").hidden=current;
  }
  el("reportContext").textContent=current?"Existencias físicas actuales. Seleccione un título para consultar su apertura y sus movimientos.":"Fechas y horas de Ciudad de México. Importes en pesos mexicanos.";
  if(name==="caja")el("reportContext").textContent="Seleccione un turno para consultar su efectivo y corte de terminal. La diferencia de terminal es el total reportado menos el neto de tarjeta en Anaquel. Importes en pesos mexicanos.";
  const query=current?"":new URLSearchParams({desde:el("startDate").value,hasta:el("endDate").value}).toString();
  return report("informes/"+name+"?"+query,0);
}
bind("reportForm","submit",currentReport);
bind("reportName","change",currentReport);
bind("previous","click",()=>report(lastReport,Math.max(0,offset-50)));
bind("next","click",()=>report(lastReport,offset+50));
bind("export","click",async()=>{
  const revision=reportRevision,button=el("export"),path=lastReport;
  button.disabled=true;button.textContent="Preparando CSV…";
  try{
    const csv=await request(path+(path.endsWith("?")?"":"&")+"format=csv&alcance=completo"+(/^informes\/(caja|ventas)\?/.test(path)?"&incluir_terminal=1":""),{},"blob");
    if(revision!==reportRevision || activePanel!=="reports")return;
    const url=URL.createObjectURL(new Blob(["\uFEFF",csv],{type:"text/csv;charset=utf-8"}));
    const a=document.createElement("a"),[resource,search]=path.split("?"),dates=new URLSearchParams(search);
    a.href=url;a.download="anaquel-"+resource.split("/")[1]+"-"+(dates.has("desde")?dates.get("desde")+"-"+dates.get("hasta"):"actual")+".csv";
    a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);
  }finally{
    if(revision===reportRevision){button.disabled=false;button.textContent="Descargar informe completo (CSV)";}
  }
});
bind("gestionRetry","click",()=>withWriteLock(transmit));bind("gestionLogout","click",()=>storeNavigation.endManagement());
window.addEventListener("storage",e=>{if(e.key===slot)updatePending();});
