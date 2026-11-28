"use strict";
window.MesaDevolucionesHistoricas=(()=>{
  const path="/devoluciones/historicas/solicitudes";
  const explanation="Esta solicitud documenta la revisión. El efectivo y las existencias conservan su saldo.";
  const states={pendiente:"Pendiente",resuelta:"Resuelta",rechazada:"Rechazada"};
  const value=v=>v==null || v===""?"—":String(v);
  function el(parent,tag,text,attrs={}){
    const item=document.createElement(tag);
    if(text!=null)item.textContent=text;
    Object.entries(attrs).forEach(([k,v])=>item.setAttribute(k,v));
    parent.append(item);return item;
  }
  function field(parent,label,id,attrs={}){
    const wrap=el(parent,"label",label,{for:id});return el(wrap,"input",null,{id,...attrs});
  }
  function button(parent,text,click,attrs={}){
    const b=el(parent,"button",text,{type:"button",...attrs});b.onclick=click;return b;
  }
  function stateLine(parent){return el(parent,"p",null,{role:"status","aria-live":"polite"});}
  function table(parent,headers){
    const t=el(parent,"table");const h=el(el(t,"thead"),"tr");
    for(const label of headers)el(h,"th",label,{scope:"col"});
    const body=el(t,"tbody");
    return cells=>{const row=el(body,"tr");cells.forEach((v,i)=>{const td=el(row,"td",null,{"data-label":headers[i]});if(v instanceof Node)td.append(v);else td.textContent=value(v);});};
  }
  function navigation(parent,previous,next){
    if(!previous&&!next)return;
    const nav=el(parent,"nav",null,{"aria-label":"Páginas"});
    if(previous)button(nav,"Anterior",previous);
    if(next)button(nav,"Siguiente",next);
  }
  function paymentList(host,payments){
    el(host,"h4","Pagos registrados en el ticket");
    if(!payments?.length){el(host,"p","Sin partidas de pago en el archivo.");return;}
    const add=table(host,["Forma de pago de origen","Importe de origen"]);
    payments.forEach(row=>add([row.forma??"Forma sin registrar",row.importe??"Importe sin registrar"]));
  }
  function caseView(host,c){
    el(host,"h3","Solicitud "+c.id,{tabindex:"-1"});
    el(host,"p",states[c.estado]+" · Ticket "+c.folio+" · "+c.dia+" · Documento "+c.albaran);
    el(host,"p","Motivo: "+c.motivo);
    const add=table(host,["Partida","Artículo de origen","Unidades originales","Unidades solicitadas","Importe de la partida original"]);
    c.partidas.forEach(r=>add([r.linea,r.titulo||r.articulo,r.cantidad_original,r.cantidad,r.importe]));
    if(c.resolucion)el(host,"p","Referencia de resolución: "+c.resolucion.referencia+" · "+c.resolucion.operador+" · "+c.resolucion.fecha);
  }
  let run=0;
  const origin=document.getElementById("refundOrigin"),panel=document.getElementById("archiveRefundPanel");
  function resetCash(){
    ++run;
    if(!origin)return;
    origin.value="actual";panel.hidden=true;panel.replaceChildren();document.getElementById("nativeRefundPanel").hidden=false;
  }
  function registered(c){
    if(!origin)return;
    ++run;origin.value="archivo";panel.hidden=false;panel.replaceChildren();
    document.getElementById("nativeRefundPanel").hidden=true;
    document.getElementById("registerTools").open=true;document.getElementById("refundMenu").open=true;
    caseView(panel,c);el(panel,"p",explanation);
    button(panel,"Buscar otro ticket",openCash);
  }
  function openCash(){
    const epoch=++run;panel.replaceChildren();
    const cash=window.cashWorkspace,shift=cash.shiftId(),active=()=>run===epoch && cash.shiftId()===shift;
    el(panel,"p","Consulte el ticket impreso y envíe las partidas a revisión.");
    const search=el(panel,"form"),folio=field(search,"Folio numérico del ticket","archiveReturnFolio",{required:"",maxlength:"10",pattern:"[0-9]{1,10}",inputmode:"numeric",autocomplete:"off"}),day=field(search,"Fecha impresa","archiveReturnDay",{required:"",type:"date"});
    el(search,"button","Buscar ticket",{type:"submit"});
    const status=stateLine(panel),results=el(panel,"div"),detail=el(panel,"section");
    let serial=0;
    const current=seq=>active() && seq===serial;
    const prior=cash.lastHistoricalCase();if(prior)button(panel,"Ver última solicitud de este turno",async()=>{
      const seq=++serial;
      try{const c=await cash.historicalCase(prior);if(current(seq))registered(c);}
      catch(e){if(current(seq))status.textContent=e.message;}
    });
    search.onsubmit=e=>{e.preventDefault();matches({folio:folio.value.trim(),dia:day.value});};
    async function matches(query,offset=0){
      const seq=++serial;results.replaceChildren();detail.replaceChildren();status.textContent="Buscando ticket…";
      try{
        const r=await cash.historicalTickets({...query,offset});if(!current(seq))return;
        if(!offset && r.filas.length===1 && r.siguiente==null){await ticket(query,r.filas[0]);return;}
        status.textContent=r.publicado===false?"El archivo de tickets aún no está disponible.":!r.filas.length?"Sin tickets con ese folio y fecha.":"Hay varios documentos. Elija el que corresponda al ticket.";
        for(const candidate of r.filas)button(results,"Documento "+candidate.albaran+" · Importe de origen "+value(candidate.importe),()=>ticket(query,candidate),{"data-archive-document":candidate.albaran});
        navigation(results,offset?()=>matches(query,Math.max(0,offset-50)):null,r.siguiente==null?null:()=>matches(query,r.siguiente));
      }catch(err){if(current(seq))status.textContent=err.message;}
    }
    folio.oninput=day.oninput=()=>{++serial;results.replaceChildren();detail.replaceChildren();status.textContent="";};
    async function ticket(query,chosen){
      const selected=new Map(),intent=crypto.randomUUID(),pages=[];
      let reason="",cutoff=null;
      async function page(offset=0){
        const seq=++serial;detail.replaceChildren();status.textContent="Consultando documento…";
        try{
          const d=await cash.historicalTickets({...query,albaran:chosen.albaran,offset},true);if(!current(seq))return;
          if(cutoff!=null && cutoff!==d.corte_id)throw Error("Cambió el archivo de origen. Consulte nuevamente el ticket.");
          cutoff=d.corte_id;status.textContent="";
          el(detail,"h3","Ticket "+d.folio+" · "+d.dia);
          el(detail,"p","Documento "+d.albaran+" · Importe de origen "+value(d.importe));
          paymentList(detail,d.pagos);
          el(detail,"h4","Partidas a revisar");
          const add=table(detail,["Partida","Artículo de origen","Unidades originales","Importe de origen","Ya solicitadas","Por solicitar","Solicitar"]);
          const inputs=[];
          for(const row of d.partidas){
            const max=Number(row.disponibles),input=document.createElement("input");input.type="number";input.min="0";input.step="1";input.max=String(max);input.inputMode="numeric";input.value=selected.get(row.linea)??"";input.placeholder="0";input.dataset.archiveLine=row.linea;input.setAttribute("aria-label","Solicitar unidades de la partida "+row.linea);input.disabled=!(max>0) && !selected.has(row.linea);
            input.oninput=()=>{if(input.value==="")selected.delete(row.linea);else selected.set(row.linea,input.value);update();};
            inputs.push(input);add([row.linea,row.titulo||row.articulo,row.cantidad,row.importe,row.solicitadas,row.disponibles,input]);
          }
          const valid=()=>inputs.every(input=>input.disabled || input.reportValidity());
          navigation(detail,offset?()=>{if(valid())page(pages.pop()??0);}:null,d.siguiente?()=>{if(valid()){pages.push(offset);page(d.siguiente===true?offset+d.partidas.length:d.siguiente);}}:null);
          const f=el(detail,"form");const msg=el(f,"label","Motivo de la solicitud",{for:"archiveReturnReason"});
          const why=el(msg,"textarea",null,{id:"archiveReturnReason",required:"",maxlength:"240"});why.value=reason;why.oninput=()=>{reason=why.value;update();};
          const selection=el(f,"output"),send=el(f,"button","Enviar a revisión",{type:"submit",id:"archiveReturnSend"});
          function chosenRows(){return [...selected].filter(([,n])=>Number(n)>0).map(([linea,n])=>({linea,cantidad:Number(n)}));}
          function update(){
            const rows=chosenRows();selection.textContent=rows.length+" partidas · "+rows.reduce((n,r)=>n+r.cantidad,0)+" unidades seleccionadas";
            if(rows.length>100)selection.textContent+=" · Máximo 100 partidas por solicitud";
            send.disabled=!rows.length||rows.length>100||!reason.trim()||!inputs.every(i=>i.disabled||i.validity.valid);
          }
          update();el(detail,"p","Contabilidad revisa las devoluciones previas. Enviar la solicitud conserva los saldos de caja e inventario.");
          f.onsubmit=async e=>{
            e.preventDefault();if(!valid()||send.disabled)return;send.disabled=true;
            try{await cash.requestHistoricalCase({...query,folio:d.folio,turno:shift,albaran:d.albaran,corte_id:cutoff,intento:intent,motivo:reason.trim(),partidas:chosenRows()});}
            catch(err){if(current(seq)){status.textContent=err.message;update();if(err.status===409)button(f,"Actualizar saldos de las partidas",()=>page(offset));}}
          };
        }catch(err){if(current(seq)){status.textContent=err.message;button(detail,"Volver a consultar",()=>page(offset));}}
      }
      return page();
    }
  }
  if(origin)origin.onchange=()=>{const archive=origin.value==="archivo";panel.hidden=!archive;document.getElementById("nativeRefundPanel").hidden=archive;if(archive){openCash();document.getElementById("archiveReturnFolio")?.focus();}else resetCash();};

  async function office(ctx,host){
    const params=ctx.params,caseId=params.get("caso");host.classList.add("historic-return");
    const filters={estado:params.get("estado")||"pendiente",folio:params.get("folio")||"",dia:params.get("dia")||"",offset:Number(params.get("offset"))||0};
    function url(values){return "/app/informes?"+new URLSearchParams({tipo:"devoluciones_archivo",...Object.fromEntries(Object.entries(values).filter(([,v])=>v!==""&&v!=null))});}
    const link=(p,text,v)=>el(p,"a",text,{href:url(v)});
    el(host,"a","Informes",{href:"/app/informes"});el(host,"h1","Solicitudes de tickets anteriores");
    el(host,"p",explanation);const status=stateLine(host);
    if(caseId){
      link(host,"Volver a las solicitudes",filters);
      const detail=el(host,"section");async function load(){
        status.textContent="Consultando solicitud…";detail.replaceChildren();
        try{const c=await ctx.api(path+"/"+encodeURIComponent(caseId));if(!ctx.active())return;
          status.textContent="";caseView(detail,c);
          el(detail,"a","Ver vales vinculados a este ticket",{href:"/app/informes?"+new URLSearchParams({tipo:"vales_archivo",caso_devolucion:c.id})});
          paymentList(detail,c.pagos);
          el(detail,"p","Registrada por "+c.operador+" · "+c.creada);
          if(c.estado!=="pendiente")return;
          const f=el(detail,"form"),stateLabel=el(f,"label","Resultado",{for:"historicDecision"}),state=el(stateLabel,"select",null,{id:"historicDecision",required:""});
          for(const [key,text] of [["","Elija el resultado"],["resuelta","Resuelta"],["rechazada","Rechazada"]])el(state,"option",text,{value:key});
          const ref=field(f,"Referencia del documento que respalda el resultado","historicReference",{required:"",maxlength:"240"});
          const save=el(f,"button","Registrar resolución",{type:"submit"});
          f.onsubmit=async e=>{e.preventDefault();if(!ref.value.trim()){ref.focus();return;}save.disabled=true;
            try{await ctx.write("devoluciones/historicas/resolver",{id:c.id,revision:c.revision,estado:state.value,referencia:ref.value.trim()});if(ctx.active())await load();}
            catch(err){if(ctx.active()){status.textContent=err.message;save.disabled=false;if(err.status===409){save.disabled=true;button(f,"Consultar estado actualizado",load);}}}
          };
        }catch(err){if(ctx.active()){status.textContent=err.message;button(detail,"Reintentar consulta",load);}}
      }return load();
    }
    const f=el(host,"form"),lab=el(f,"label","Estado",{for:"archiveCaseState"}),sel=el(lab,"select",null,{id:"archiveCaseState"});
    for(const [key,name] of Object.entries({...states,todos:"Todos"}))el(sel,"option",name,{value:key});sel.value=filters.estado;
    const ticket=field(f,"Folio del ticket","archiveCaseFolio",{inputmode:"numeric",maxlength:"10",pattern:"[0-9]{1,10}"}),date=field(f,"Fecha del ticket","archiveCaseDay",{type:"date"});
    ticket.value=filters.folio;date.value=filters.dia;el(f,"button","Buscar",{type:"submit"});
    f.onsubmit=e=>{e.preventDefault();location.assign(url({estado:sel.value,folio:ticket.value.trim(),dia:date.value}));};
    const board=el(host,"section");async function list(){
      board.replaceChildren();status.textContent="Cargando solicitudes…";
      try{const r=await ctx.api(path+"?"+new URLSearchParams(Object.entries(filters).filter(([,v])=>v!=="")));if(!ctx.active())return;
        status.textContent=r.filas.length?"":"Sin solicitudes con estos filtros.";
        if(r.filas.length){const add=table(board,["Solicitud","Ticket","Fecha del ticket","Documento original","Estado"]);for(const c of r.filas){
          const anchor=document.createElement("a");anchor.href=url({...filters,caso:c.id});anchor.textContent=c.id;add([anchor,c.folio,c.dia,c.albaran,states[c.estado]]);
        }}
        const page=el(board,"nav",null,{"aria-label":"Páginas de solicitudes"});
        if(filters.offset)link(page,"Anterior",{...filters,offset:Math.max(0,filters.offset-50)});
        if(r.siguiente!=null)link(page,"Siguiente",{...filters,offset:r.siguiente});
      }catch(err){if(ctx.active()){status.textContent=err.message;button(board,"Reintentar consulta",list);}}
    }return list();
  }
  return {office,registered,resetCash};
})();
