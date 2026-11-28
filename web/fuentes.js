"use strict";

const reportSources=(()=>{
  const names={venta:"Ticket de venta",devolucion:"Devolución",turno:"Arqueo del turno",articulo:"Movimientos del artículo",
    inventario:"Documento de inventario",pedido:"Pedido de compra"};
  const dialog=el("reportSource"), content=el("sourceContent");
  let trail=[],revision=0;

  function element(tag,text) {
    const node=document.createElement(tag);
    if(text!==undefined)node.textContent=text;
    return node;
  }
  function link(kind,id,label=id) {
    const button=element("button",label);
    button.type="button";button.className="source-link";
    button.dataset.source=kind;
    button.setAttribute("aria-label","Ver "+names[kind].toLowerCase()+" · "+label);
    button.onclick=()=>{if(!dialog.open)trail=[];trail.push({kind,id,offset:0});load();};
    return button;
  }
  function addValue(node,value) {
    if(value instanceof Node)node.append(value);
    else node.textContent=value??"Sin registrar";
  }
  function zoneFact(location){const zone=stockZoneName(location);return zone?[["Zona de inventario",zone]]:[];}
  function facts(fields) {
    const list=element("dl");list.className="source-facts";
    for(const [label,value] of fields){
      const term=element("dt",label),item=element("dd"),pair=element("div");
      addValue(item,value);pair.append(term,item);list.append(pair);
    }
    content.append(list);
  }
  function table(title,headers,rows) {
    content.append(element("h3",title));
    if(!rows.length){content.append(element("p","Sin movimientos registrados."));return;}
    const wrapper=element("div");wrapper.className="table-scroll";
    const table=element("table"),head=table.createTHead().insertRow();
    for(const h of headers){const th=element("th",h);th.scope="col";head.append(th);}
    const body=table.createTBody();
    for(const row of rows){
      const tr=body.insertRow();
      for(const value of row)addValue(tr.insertCell(),value);
    }
    wrapper.append(MesaOrden.labelRows(table));content.append(wrapper);
  }
  function payments(data) {
    table("Medios de pago",["Medio","Importe (MXN)"],data.map(p=>[cardTypes.payment(p)+(p.referencia_terminal?" · Ref. terminal: "+p.referencia_terminal:""),money(p.amount)]));
  }
  function transaction(kind,d) {
    const isSale=kind==="venta";
    const fields=[["Folio",d.id],["Fecha y hora",reportValue("at",d.at)],["Cajero",d.cashier],...zoneFact(d.location),
      ["Turno",link("turno",d.shift)],[isSale?"Total de venta":"Total devuelto",money(isSale?d.total:d.amount)]];
    if(isSale)fields.push(...AnaquelTicketBarcode.cashDetails(d,money));
    if(!isSale)fields.push(["Ticket original",link("venta",d.sale)],["Motivo",d.reason]);
    facts(fields);
    const lines=isSale?d.lines:[{title:d.title,code:d.code,quantity:d.quantity,price:d.price}];
    table(isSale?"Partidas vendidas":"Partida devuelta",["Título","Código","Unidades","Precio (MXN)","Importe (MXN)"],
      lines.map(l=>[l.title,l.code,l.quantity,l.price==null?null:money(l.price),l.price==null?null:money(l.quantity*l.price)]));
    payments(d.payments);
  }
  function shift(d) {
    const s=d.turno;
    el("sourceTitle").textContent="Arqueo de "+s.cashier;
    facts([["Folio de turno",s.id],...zoneFact(s.location),["Apertura",reportValue("apertura",s.opened)],
      ["Cierre",reportValue("cierre",s.closed)]]);
    content.append(element("h3","Efectivo en caja"));
    facts([...shiftCash.basis(d).map(([,label,cents])=>[label,money(cents || 0)]),
      ["Efectivo contado",s.counted==null?"Pendiente":money(s.counted)],
      ["Diferencia de efectivo",d.diferencia==null?"Pendiente":signedMoney(d.diferencia)]]);
    content.append(element("h3","Corte de terminal"));
    const terminal=d.terminal;
    const net=(d.pagos.tarjeta||0)-(d.devoluciones.tarjeta||0);
    const terminalFacts=[["Neto de tarjeta en Anaquel",money(terminal?.esperado??net)]];
    if(terminal){
      terminalFacts.push(["Total reportado por la terminal",money(terminal.reportado)],
        ["Diferencia (terminal menos Anaquel)",signedMoney(terminal.diferencia)],
        ["Referencia del lote",terminal.referencia??"Sin registrar"]);
    }else{
      terminalFacts.push(["Registro de terminal",s.closed?"Sin corte de terminal registrado":"Turno abierto"]);
    }
    facts(terminalFacts);
    const cards=cardTypes.breakdown(d.tarjeta_detalle);
    if(cards.length)table("Tarjetas del turno",["Tipo","Cobrado (MXN)","Devuelto (MXN)","Neto (MXN)"],cards.map(r=>[r.text,money(r.paid),money(r.refunded),money(r.net)]));
    const labels={venta:"Venta",devolucion:"Devolución",movimiento_efectivo:"Movimiento de efectivo"};
    table("Operaciones del turno",["Fecha y hora","Operación","Importe (MXN)","Folio","Motivo"],
      d.movimientos.map(m=>[reportValue("at",m.at),(labels[m.tipo]||m.tipo)+(m.referencia_terminal?" · Ref. terminal: "+m.referencia_terminal:""),money(m.importe),
        m.tipo==="movimiento_efectivo"?m.folio:link(m.tipo,m.folio),m.motivo||"—"]));
  }
  const movementNames={venta:"Venta",devolucion_cliente:"Devolución de cliente",recepcion:"Recepción",traslado:"Traslado",
      apertura:"Saldo inicial",conteo:"Conteo físico",ajuste:"Ajuste",devolucion_proveedor:"Devolución a proveedor",
    consignacion_recepcion:"Recepción en consignación",consignacion_devolucion:"Devolución de consignación"};

  function inventoryDocument(d) {
    el("sourceTitle").textContent=movementNames[d.kind]||names.inventario;
    const fields=[["Folio",d.id],["Referencia",d.reference],["Fecha y hora",reportValue("at",d.at)],
      ["Operador",d.operator],...(d.kind==="traslado"?[["Origen del traslado",MesaNav.transferZone(d.location)]]:zoneFact(d.location))];
    if(d.reason)fields.push(["Motivo",d.reason]);
    if(d.proveedor)fields.push(["Proveedor",d.proveedor]);
    if(d.pedido)fields.push(["Pedido de compra",link("pedido",d.pedido)]);
    if(d.pedido_proveedor){
      const anchor=element("a","Ver entregas y devoluciones");anchor.href="/app/pedidos-proveedor?"+new URLSearchParams({id:d.pedido_proveedor});
      fields.push(["Pedido de proveedor",anchor]);
    }
    if(d.lote){
      const anchor=element("a",d.referencia_lote || d.lote);anchor.href="/app/consignaciones?"+new URLSearchParams({vista:"lotes",lote:d.lote});
      fields.push(["Lote en consignación",anchor]);
    }
    facts(fields);
    if(d.importacion_proveedor){
      const owner=actor,version=revision;
      const ctx={member:owner,active:()=>actor===owner && dialog.open && revision===version,
        csv:async(path,filename,active)=>{
          const blob=await request(path.slice(1),{cache:"no-store"},"blob");if(!active())return;
          const url=URL.createObjectURL(blob),a=document.createElement("a");a.href=url;a.download=filename;a.click();setTimeout(()=>URL.revokeObjectURL(url),1500);
        },
        restoreImport:(id,body)=>request("inventario/importaciones/"+encodeURIComponent(id)+"/original",{method:"POST",cache:"no-store",headers:{"Content-Type":"application/json"},body:JSON.stringify(body)})};
      MesaImportarInventario.original(ctx,content,d.importacion_proveedor);
    }
    if(d.kind==="traslado"){
      table("Partidas trasladadas",["Título","Código","Salida en origen","Destino","Entrada en destino"],
        d.movimientos.map(m=>[m.title,m.code,m.delta,MesaNav.transferZone(m.destino),m.entrada]));
    } else if(d.kind==="conteo"){
      table("Artículos contados",["Título","Código","Saldo al contar","Ejemplares contados","Diferencia"],
        d.movimientos.map(m=>[m.title,m.code,m.expected??"Sin registro",m.counted??"Sin registro",m.delta]));
    } else {
      table("Partidas del documento",["Título","Código","Variación en unidades"],d.movimientos.map(m=>[m.title,m.code,m.delta]));
    }
  }
  function purchaseOrder(d) {
    facts([["Folio de pedido",d.id],["Proveedor",d.supplier],...zoneFact(d.location),
      ["Fecha y hora",reportValue("at",d.at)],["Operador",d.operator],["Estado",d.state]]);
    table("Partidas del pedido",["Título","Código","Solicitadas","Recibidas","Pendientes"],
      d.lines.map(l=>[l.title,l.code,l.ordered,l.received,l.pending]));
    table("Recepciones del pedido",["Referencia","Folio"],d.receipts.map(r=>[r.reference,r.document]));
  }
  function stock(d) {
    el("sourceTitle").textContent=d.title;
    facts([["Código",d.code],["ISBN",d.isbn],...zoneFact(d.location),["Ejemplares en tienda",d.quantity],["Saldo de apertura",d.saldo_apertura??"Sin apertura registrada"]]);
    table("Movimientos del artículo",["Fecha y hora","Movimiento","Variación en unidades","Folio de origen","Operador"],d.movimientos.map(m=>{
      const type={venta:"venta",devolucion_cliente:"devolucion"}[m.source_kind];
      let source=m.source_id;
      if(m.movimiento_documentado)source=link("inventario",m.movimiento_documentado,m.source_id);
      else if(type && actor.role!=="almacen")source=link(type,m.source_id);
      return [reportValue("at",m.at),movementNames[m.source_kind]||m.source_kind.replaceAll("_"," "),m.delta,source,m.operator];
    }));
  }
  async function load(){
    const current=trail[trail.length-1],stamp=++revision;
    if(!dialog.open)dialog.showModal();
    const {kind,id,offset}=current;
    el("sourceTitle").textContent=names[kind];
    el("sourceStatus").textContent="Consultando documento…";
    el("sourceBack").hidden=trail.length<2;el("sourcePaging").hidden=true;content.replaceChildren();
    try {
      const resource={venta:"ventas/",pedido:"compras/pedidos/"}[kind];
      const path=resource?resource+encodeURIComponent(id):"informes/fuentes/"+kind+"?id="+encodeURIComponent(id)+"&offset="+offset;
      const data=await request(path);
      if(stamp!==revision || !dialog.open)return;
      el("sourceStatus").textContent="";
      if(kind==="turno")shift(data);
      else if(kind==="articulo")stock(data);
      else if(kind==="inventario")inventoryDocument(data);
      else if(kind==="pedido")purchaseOrder(data);
      else transaction(kind,data);
      if(Array.isArray(data.movimientos) && (offset>0 || data.siguiente!=null)){
        el("sourcePaging").hidden=false;el("sourcePrev").disabled=offset===0;el("sourceNext").disabled=data.siguiente==null;
        el("sourcePage").textContent="Página "+(Math.floor(offset/50)+1);
      }
    } catch(err){if(stamp===revision && dialog.open)el("sourceStatus").textContent=err.message;}
  }
  function cell(td,key,row,report) {
    if(key==="medio" && row.medio==="tarjeta")td.textContent=cardTypes.payment({method:row.medio,tarjeta_tipo:row.tarjeta_tipo})+(row.referencia_terminal?" · Ref. terminal: "+row.referencia_terminal:"");
    else if(key==="terminal_esperado" && row[key]==null)td.textContent=money(row.ventas_tarjeta-row.devolucion_tarjeta);
    else if(key==="terminal_reportado" && row[key]==null && !row.cierre)td.textContent="Turno abierto";
    else if(key==="turno")td.append(link("turno",row.turno));
    else if(key==="documento"){
      const kind=report==="margen"?(row.unidades<0?"devolucion":"venta"):row.tipo;
      td.append(link(kind,row.documento));
    } else if(key==="titulo" && row.articulo)td.append(link("articulo",row.articulo,row.titulo));
    else td.textContent=reportValue(key,row[key]);
  }
  el("sourceClose").onclick=()=>dialog.close();
  dialog.addEventListener("close",()=>{if(!dialog.open){revision++;trail=[];content.replaceChildren();}});
  el("sourceBack").onclick=()=>{trail.pop();load();};
  el("sourcePrev").onclick=()=>{trail[trail.length-1].offset-=50;load();};
  el("sourceNext").onclick=()=>{trail[trail.length-1].offset+=50;load();};
  return {cell,openArticle(id){trail=[{kind:"articulo",id,offset:0}];load();}};
})();
