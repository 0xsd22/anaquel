"use strict";

window.MesaGlobalEnsayo=(()=>{
  const route="facturacion/global/ensayos",post=route+"/preparar",limit=200;
  const methods={"01":["Efectivo","efectivo_centavos"],"04":["Tarjeta de crédito","credito_centavos"],"28":["Tarjeta de débito","debito_centavos"]};
  const states={preparado:"Preparada para timbrar",timbrado_pendiente:"Timbrado en proceso",timbrado_por_verificar:"Timbrado por verificar",timbrado:"Timbrada",cancelado:"Cancelada"};
  const label=v=>states[v]||String(v||"Por verificar").replaceAll("_"," ");
  const list=(ctx,day,offset)=>ctx.api("/"+route+"?"+new URLSearchParams({dia:day,offset}));
  const uuid=v=>typeof v==="string" && /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(v);
  function eligibleMethods(rows){
    const highest=Math.max(...rows.map(r=>r.total_centavos)),allowed=new Set();
    for(const row of rows.filter(r=>r.total_centavos===highest)){
      const largest=Math.max(...Object.values(methods).map(([,key])=>row[key]));
      for(const [code,[,key]] of Object.entries(methods))if(row[key]>0 && row[key]===largest)allowed.add(code);
    }
    return allowed;
  }
  function mount(ctx,host,{day,group,candidates,listParams,active,add,button,anchor,date}){
    const panel=add(host,"section",null,"daily-batch");panel.id="daily-batch";
    const controls=add(panel,"div"),message=add(panel,"p","","invoice-message"),saved=add(panel,"div");
    message.id="batch-message";message.setAttribute("role","status");
    let enabled=false,busy=false,reviewed=false,warning="",offset=0;
    const boxes=new Map(),selected=new Map();
    const storage="anaquel/seleccion-global/"+ctx.accountScope+"/"+day;
    let form="",reference="";
    try{
      const d=JSON.parse(sessionStorage.getItem(storage)||"null");
      if(d && Array.isArray(d.rows) && d.rows.length<=limit){
        for(const r of d.rows)if(uuid(r.folio)&&Number.isSafeInteger(r.total_centavos)&&r.total_centavos>0)selected.set(r.folio,r);
        form=d.form||"";reference=d.reference||"";
      }
    }catch(_){/* An unreadable draft can be rebuilt from this day's tickets. */}
    function persist(){
      if(!selected.size){sessionStorage.removeItem(storage);form="";reference="";return;}
      sessionStorage.setItem(storage,JSON.stringify({rows:[...selected.values()],form,reference}));
    }
    function remember(r){
      return {folio:r.folio,total_centavos:r.total_centavos,efectivo_centavos:r.efectivo_centavos,credito_centavos:r.credito_centavos,debito_centavos:r.debito_centavos};
    }
    function sum(k){return [...selected.values()].reduce((a,r)=>a+r[k],0);}
    function syncBoxes(){
      const pending=ctx.pendingWrite();
      for(const [id,{wrap,input}] of boxes){wrap.hidden=!enabled;input.checked=selected.has(id);input.disabled=busy||!!pending||(!input.checked && selected.size>=limit);}
    }
    function offer(cell,row){
      if(row.tipo!=="venta")return;
      if(row.grupo!=="candidatos"){
        if(selected.delete(row.folio)){persist();warning="Se quitó un ticket que ya no es candidato. Revisa los tickets restantes.";}
        return;
      }
      if(selected.has(row.folio) && selected.get(row.folio).total_centavos!==row.total_centavos){selected.delete(row.folio);persist();warning="Cambió el importe de un ticket. Vuelve a seleccionarlo.";}
      const wrap=add(cell,"label",null,"batch-pick");wrap.hidden=true;
      const input=add(wrap,"input");input.type="checkbox";input.dataset.batchPick=row.folio;
      input.setAttribute("aria-label","Incluir ticket "+row.folio+" por "+ctx.money(row.total_centavos));
      wrap.append("Incluir");boxes.set(row.folio,{wrap,input,row:remember(row)});
      input.onchange=()=>{
        if(busy || ctx.pendingWrite() || !enabled){syncBoxes();return;}
        if(!input.checked)selected.delete(row.folio);
        else if(selected.size<limit)selected.set(row.folio,remember(row));
        reviewed=false;form="";persist();draw();
      };
      syncBoxes();
    }
    function validPending(){const pending=ctx.pendingWrite();return pending?.path===post && pending.body.dia===day;}
    async function submit(recover){
      if(busy || (!recover && (!enabled || !reviewed || !selected.size)))return;
      if(recover && !validPending()){message.textContent="La operación pendiente cambió. Vuelve a consultar el día.";draw();return;}
      const body={dia:day,tickets:[...selected.keys()].sort(),forma_pago:form,referencia:reference.trim()};
      busy=true;draw();message.textContent=recover?"Recuperando la factura de prueba…":"Preparando la factura de prueba…";
      try{
        const result=recover?await ctx.write():await ctx.write(post,body);
        if(!uuid(result.id))throw Error("No se pudo identificar la factura. Consulta las facturas de prueba del día.");
        selected.clear();persist();if(active())ctx.go("facturacion",{...listParams,global_ensayo:result.id});
      }catch(err){
        if(!active())return;
        reviewed=false;busy=false;draw();message.textContent=err.message;
        if(err.missingTaxProduct){
          message.append(" ");anchor(message,"Revisar clasificación del artículo",{vista:"clasificacion",articulo:err.missingTaxProduct,volver_dia_global:day});
        }
        if(err.status===409)message.append(" Vuelve a revisar la selección antes de preparar.");
      }finally{busy=false;}
    }
    async function review(){
      if(busy||!enabled||!selected.size || ctx.pendingWrite())return;
      busy=true;draw();message.textContent="Comprobando los tickets seleccionados…";
      try{
        const found=new Map();let next=0;
        while(next!=null && found.size<selected.size){
          const input=await ctx.api("/facturacion/global/diario?"+new URLSearchParams({dia:day,grupo:"candidatos",orden:"folio",direccion:"asc",offset:next}));
          if(!active())return;
          if(input.dia!==day||input.grupo!=="candidatos")throw Error("No se pudo verificar la selección para el día indicado.");
          for(const row of input.filas)if(row.tipo==="venta" && row.grupo==="candidatos" && selected.has(row.folio))found.set(row.folio,remember(row));
          if(input.siguiente!=null && (!Number.isInteger(input.siguiente)||input.siguiente<=next))throw Error("Paginación de tickets no válida.");
          next=input.siguiente;
        }
        const removed=[];
        for(const [id,prior] of selected){
          const actual=found.get(id);
          if(!actual || actual.total_centavos!==prior.total_centavos){selected.delete(id);removed.push(id);const box=boxes.get(id);if(box){box.wrap.remove();boxes.delete(id);}}
          else selected.set(id,actual);
        }
        persist();reviewed=removed.length===0;
        warning=removed.length?"Se quitaron "+removed.length+" tickets que dejaron de ser candidatos o cambiaron de importe. Revisa la selección.":"";
        busy=false;draw();
        if(reviewed)controls.querySelector("#batch-payment")?.focus();else{message.tabIndex=-1;message.focus();}
      }catch(err){if(active()){busy=false;draw();message.textContent=err.message;}}
    }
    function draw(){
      controls.replaceChildren();message.textContent=warning;syncBoxes();
      const pending=ctx.pendingWrite();
      if(pending?.path===post){
        if(pending.body.dia===day){
          add(controls,"h3","Preparación pendiente de confirmar");
          add(controls,"p",pending.body.tickets.length+" tickets · "+pending.body.referencia);
          const retry=button(controls,"Recuperar la misma factura",()=>submit(true));retry.id="batch-recover";retry.disabled=busy;
        }else anchor(controls,"Recuperar preparación del "+pending.body.dia,{vista:"global-diaria",dia:pending.body.dia});
        return;
      }
      if(!enabled || !candidates && !selected.size)return;
      add(controls,"h3","Factura global de prueba");
      if(pending){add(controls,"p","Recupera primero la operación pendiente de tu cuenta.");return;}
      const available=[...boxes.values()].filter(({row})=>!selected.has(row.folio));
      if(!reviewed && available.length>1 && selected.size+available.length<=limit){
        const page=button(controls,"Incluir los "+ctx.num(available.length)+" candidatos de esta página",()=>{
          if(busy || ctx.pendingWrite())return;
          for(const {row} of available)selected.set(row.folio,row);
          form="";reviewed=false;persist();draw();
        });page.disabled=busy;page.id="batch-add-page";
      }
      if(!selected.size){
        add(controls,"p","Marca «Incluir» en los tickets candidatos para preparar una factura de prueba (hasta 200).");
        if(group!=="candidatos" && group!=="todos")anchor(controls,"Ver tickets candidatos",{...listParams,grupo:"candidatos",offset:0});
        return;
      }
      const summary=add(controls,"p",ctx.num(selected.size)+(selected.size===1?" ticket seleccionado":" tickets seleccionados")+" · "+ctx.money(sum("total_centavos"))+" MXN");
      summary.id="batch-total";summary.setAttribute("role","status");
      const picks=add(controls,"details",null,"batch-picks");add(picks,"summary","Ver tickets seleccionados");
      if(selected.size>1){
        const clear=button(picks,"Vaciar selección",()=>{
          if(clear.dataset.confirm!=="true"){clear.dataset.confirm="true";clear.textContent="Confirmar que se quitan los "+ctx.num(selected.size)+" tickets";return;}
          selected.clear();form="";reviewed=false;persist();draw();
        });clear.disabled=busy;
      }
      const ul=add(picks,"ul",null,"daily-lines");
      for(const r of selected.values()){
        const li=add(ul,"li");add(li,"span",r.folio+" · "+ctx.money(r.total_centavos));
        const remove=button(li,"Quitar",()=>{selected.delete(r.folio);form="";reviewed=false;persist();draw();});remove.disabled=busy;
        remove.setAttribute("aria-label","Quitar ticket "+r.folio);
      }
      if(!reviewed){const b=button(controls,"Revisar selección",review,"mesa-button primary");b.id="batch-review";b.disabled=busy;return;}
      const editor=add(controls,"form",null,"batch-form"),pay=add(add(editor,"label","Forma de pago declarada"),"select");
      pay.id="batch-payment";pay.required=true;add(pay,"option","Elige la forma de pago").value="";
      const allowed=eligibleMethods([...selected.values()]);
      for(const [code,[name]] of Object.entries(methods))if(allowed.has(code))add(pay,"option",name+" ("+code+")").value=code;
      pay.setAttribute("aria-describedby","batch-payment-hint");add(controls,"p","Elige entre los pagos de mayor importe del ticket más alto de la selección. Si hay empate se muestran las opciones válidas.","invoice-meta").id="batch-payment-hint";
      if(!allowed.has(form))form="";
      pay.value=form;pay.onchange=()=>{form=pay.value;persist();};pay.disabled=busy;
      const ref=add(add(editor,"label","Referencia de la revisión"),"input");Object.assign(ref,{id:"batch-reference",required:true,maxLength:120,value:reference,disabled:busy});
      ref.oninput=()=>{reference=ref.value;persist();};
      const b=add(editor,"button","Preparar factura global de prueba","mesa-button primary");b.id="batch-submit";b.type="submit";b.disabled=busy;
      editor.onsubmit=e=>{e.preventDefault();if(!editor.reportValidity())return;reference=ref.value.trim();form=pay.value;if(!reference){message.textContent="Escribe una referencia para esta revisión.";ref.focus();return;}submit(false);};
    }
    async function load(start){
      try{
        const data=await list(ctx,day,start);if(!active())return;
        if(data.dia!==day)throw Error("La lista no corresponde al día seleccionado.");
        offset=start;enabled=data.generacion_habilitada===true;draw();saved.replaceChildren();
        if(!data.filas.length && !offset)return;
        add(saved,"h3","Facturas de prueba del día");const ul=add(saved,"ul",null,"daily-lines");ul.id="batch-saved";
        for(const row of data.filas){
          const li=add(ul,"li");anchor(li,row.referencia||row.id,{...listParams,global_ensayo:row.id});
          add(li,"span",label(row.estado)+" · "+ctx.num(row.cantidad_tickets)+" tickets · "+ctx.money(row.total_centavos));
        }
        if(offset || data.siguiente!=null && data.siguiente!==false){
          const nav=add(saved,"nav",null,"invoice-actions");nav.setAttribute("aria-label","Facturas de prueba del día");
          if(offset)button(nav,"Anteriores",()=>load(Math.max(0,offset-50)));
          if(data.siguiente)button(nav,"Siguientes",()=>load(typeof data.siguiente==="number"?data.siguiente:offset+50));
        }
      }catch(err){
        if(!active())return;saved.replaceChildren();draw();add(saved,"p",err.message).setAttribute("role","alert");
        button(saved,"Volver a consultar facturas de prueba",()=>load(start));
      }
    }
    draw();load(0);
    return {offer};
  }
  async function detail(ctx,host,id,{day,listParams,active,add,button,anchor,date,facts,status,docParams}){
    anchor(host,"Volver a la revisión del día",listParams);
    if(!uuid(id))throw Error("Folio de factura de prueba inválido.");
    const row=await ctx.api("/"+route+"/"+encodeURIComponent(id));if(!active())return;
    if(row.id!==id)throw Error("El folio recibido no corresponde a la factura seleccionada.");
    status.textContent="";const panel=add(host,"section",null,"batch-detail");panel.id="batch-detail";
    add(panel,"h3","Factura global de prueba");
    facts(panel,[["Día de caja",row.dia],["Referencia",row.referencia],["Folio",row.id],["Estado",label(row.estado)],["Importe",ctx.money(row.total_centavos)+" MXN"],
      ["Forma de pago",methods[row.forma_pago]?.[0]||row.forma_pago],["Revisó",row.operador],["Fecha de preparación",date(row.fecha)],...(row.uuid?[["UUID del timbre",row.uuid]]:[])]);
    const actions=add(panel,"div",null,"invoice-actions");
    button(actions,"Actualizar estado",()=>ctx.go("facturacion",{...listParams,global_ensayo:id})).id="batch-refresh";
    for(const [available,suffix,name,key] of [[row.original_disponible,"original","Descargar XML original","original"],[row.timbrado_disponible,"xml","Descargar XML timbrado","timbrado"]]){
      if(!available)continue;
      const b=button(actions,name,async()=>{
        b.disabled=true;status.textContent="";
        try{await ctx.csv("/"+route+"/"+encodeURIComponent(id)+"/"+suffix,"global-"+(key==="timbrado"&&row.uuid||id)+"-"+key+".xml",active);}
        catch(err){if(active())status.textContent=err.message;}finally{if(active())b.disabled=false;}
      });b.id="batch-download-"+key;
    }
    add(panel,"h3","Tickets incluidos ("+ctx.num(row.cantidad_tickets)+")");
    const ul=add(panel,"ul",null,"daily-lines");ul.id="batch-members";
    for(const item of row.tickets){
      const li=add(ul,"li");anchor(li,item.venta,{...docParams("venta",item.venta),volver_ensayo:id});
      add(li,"span",ctx.money(item.total_centavos));
    }
  }
  return {mount,detail};
})();
