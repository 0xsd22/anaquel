"use strict";
window.MesaRevisionPedido=(()=>{
  const endpoint="compras/pedidos";
  const dimensions=[["existencia","Existencias"],["venta_neta_30d","Ventas netas de 30 días"],["apartadas","Apartadas"],["en_pedido","En pedidos abiertos"]];
  function changes(line,fmt){
    const before=line.guardada,now=line.actual;
    if(!line.cambio)return "";
    if(!now)return "El producto ya no tiene una recomendación disponible.";
    return dimensions.filter(([field])=>before?.[field]!==now[field]).map(([field,label])=>label+": "+fmt(before?.[field])+" → "+fmt(now[field])).join(" · ") || "Cambio en la sugerencia.";
  }
  function currentBasis(line,fmt){
    return line.actual?dimensions.map(([field,label])=>label+": "+fmt(line.actual[field])).join(" · "):"Sin información actual de reposición.";
  }
  function mount(ctx,modal,draft,options={}){
    const id=draft.id;
    const {content,notice,dialog,close}=modal,key=ctx.accountScope+"/revision-pedido/"+id;
    const active=()=>ctx.active() && dialog.isConnected && dialog.open;
    const create=(host,tag,text,cls)=>{const e=document.createElement(tag);if(cls)e.className=cls;if(text!=null)e.textContent=text;host.append(e);return e;};
    const button=(host,text,run)=>{const e=create(host,"button",text,"mo-link");e.type="button";e.onclick=run;return e;};
    const fmt=v=>v==null?"Sin sugerencia":ctx.num(v);
    let supplier="",choices={},busy=false,version=0,onlyPending=false;
    try{const saved=JSON.parse(sessionStorage.getItem(key)||"null");if(saved){supplier=saved.supplier||"";choices=saved.choices||{};onlyPending=saved.onlyPending===true;}}catch{}
    if(options.supplier!=null)supplier=options.supplier;
    const persist=()=>sessionStorage.setItem(key,JSON.stringify({supplier,choices,onlyPending}));
    if(options.manual)persist();
    const pending=()=>{const job=ctx.pendingWrite();return job?.path===endpoint && job.body?.draft===id?job:null;};
    function issued(order){
      sessionStorage.removeItem(key);
      if(active()){dialog.close();ctx.go("pedidos-proveedor",{id:order});}
    }
    function recovery(){
      const job=pending();if(!job)return false;
      content.replaceChildren();
      create(content,"h3","Confirmación pendiente");
      create(content,"p","Proveedor: "+job.body.supplier);
      const lines=job.body.partidas||[];
      if(lines.length)create(content,"p",ctx.num(lines.filter(x=>x.quantity>0).length)+" productos · "+ctx.num(lines.reduce((n,x)=>n+x.quantity,0))+" unidades");
      const retry=button(content,"Recuperar pedido",async()=>{
        if(!pending()){load();return;}
        retry.disabled=close.disabled=true;
        try{const result=await ctx.write();issued(result.id);}
        catch(err){if(active()){if(pending())notice.textContent=err.message;else await load(err.message);}}
        finally{retry.disabled=close.disabled=false;}
      });retry.className="mo-primary";
      notice.textContent="Consulte el resultado de la emisión con los datos ya enviados.";
      return true;
    }
    async function load(message=""){
      if(recovery())return;
      const mine=++version;content.replaceChildren();notice.textContent="Consultando la reposición actual…";
      try{
        const data=await ctx.api("/compras/borradores/"+encodeURIComponent(id)+"/revision"+(options.manual?"?comparar=1":""));
        if(!active() || mine!==version)return;
        if(data.order_id){
          sessionStorage.removeItem(key);notice.textContent="El borrador ya tiene un pedido.";
          button(content,"Abrir pedido emitido",()=>issued(data.order_id));return;
        }
        show(data,message);
      }catch(err){
        if(!active() || mine!==version)return;
        notice.textContent=err.message;button(content,"Volver a consultar",()=>load(message));
      }
    }
    function show(data,message){
      content.replaceChildren();notice.textContent=message;
      const changed=data.partidas.filter(l=>l.cambio);
      const heading=create(content,"h3",options.manual?"Comparación con reposición actual":changed.length?"Revisar cambios de reposición":"Revisión de reposición");
      if(options.manual){heading.tabIndex=-1;heading.focus();}
      create(content,"p",options.manual?"El borrador no tiene una sugerencia guardada. Compare las unidades solicitadas con la recomendación actual.":changed.length?ctx.num(changed.length)+(changed.length===1?" producto cambió":" productos cambiaron")+" desde que se guardó el borrador.":"Las sugerencias coinciden con el borrador.");
      const back=options.back?button(content,"Volver al borrador sin comparar",()=>{if(!busy)options.back(supplier);}):null;
      const metadata=create(content,"details");create(metadata,"summary","Datos del borrador");
      create(metadata,"p","Folio "+id);
      create(metadata,"p",[draft.operator,draft.at && new Date(draft.at).toLocaleString("es-MX",{timeZone:"America/Mexico_City"})].filter(Boolean).join(" · "));
      const form=create(content,"form",null,"mo-review-order"),identity=create(form,"label","Proveedor del pedido","mo-field");
      const name=create(identity,"input");name.name="supplier";name.maxLength=240;name.required=true;name.value=supplier;
      const filters=create(form,"div",null,"mo-order-filter"),view=create(create(filters,"label","Mostrar partidas","mo-field"),"select");
      view.name="ver_partidas";create(view,"option","Todas").value="todas";const outstanding=create(view,"option","Por decidir");outstanding.value="pendientes";view.value=onlyPending?"pendientes":"todas";
      const empty=create(form,"p","Todas las partidas tienen una decisión.");empty.hidden=true;
      const rows=create(form,"div",null,"mo-reorder-lines");
      const controls=new Map();
      for(const line of [...changed,...data.partidas.filter(l=>!l.cambio)]){
        const before=line.guardada,now=line.actual,book=line.book;
        const saved=Object.hasOwn(choices,book)?choices[book]:null;
        const basis=JSON.stringify(now);
        const entry={quantity:saved?.quantity??String(line.quantity),keep:saved?.basis===basis && saved.keep===true,basis};
        Object.defineProperty(choices,book,{value:entry,enumerable:true,writable:true,configurable:true});
        const item=create(rows,"section",null,"mo-reorder-line");item.dataset.reviewBook=book;
        const head=create(item,"header");create(head,"h4",line.title);create(head,"small",line.code);
        const figures=create(item,"dl",null,"mo-order-figures");
        for(const [label,v] of [...(options.manual?[]:[["Sugerencia guardada",before?.sugerida]]),["Sugerencia actual",now?.sugerida],["En el borrador",line.quantity]]){
          const pair=create(figures,"div");create(pair,"dt",label);create(pair,"dd",fmt(v));
        }
        if(options.manual)create(item,"p",currentBasis(line,fmt),"mo-reorder-changes");
        else if(line.cambio)create(item,"p",changes(line,fmt),"mo-reorder-changes");
        const lineControls=create(item,"div",null,"mo-reorder-controls");
        const qty=create(create(lineControls,"label","Unidades a pedir","mo-field"),"input");
        qty.type="number";qty.inputMode="numeric";qty.min="0";qty.max=String(line.quantity);qty.step="1";qty.required=true;qty.value=entry.quantity;
        qty.setAttribute("aria-label","Unidades a pedir de "+line.title);
        if(now?.sugerida>0 && now.sugerida<=line.quantity)button(lineControls,"Usar "+fmt(now.sugerida),()=>setUnits(String(now.sugerida)));
        button(lineControls,"Omitir",()=>setUnits("0"));
        const approval=create(item,"label",null,"mo-approve-excess"),keep=create(approval,"input");keep.type="checkbox";keep.checked=entry.keep;
        create(approval,"span",now?"Confirmo pedir más unidades que la sugerencia actual.":"Confirmo pedir este producto sin sugerencia actual.");
        controls.set(book,{qty,approval,keep,line,entry,item});
        function setUnits(value){qty.value=value;entry.quantity=qty.value;entry.keep=keep.checked=false;persist();refresh();}
        qty.oninput=()=>setUnits(qty.value);keep.onchange=()=>{entry.keep=keep.checked;persist();refresh();};
      }
      const foot=create(form,"div",null,"mo-order-final"),status=create(foot,"output");status.setAttribute("aria-live","polite");
      const save=create(foot,"button","Aprobar y emitir pedido","mo-primary");save.type="submit";
      filters.after(foot);
      view.onchange=()=>{onlyPending=view.value==="pendientes";persist();refresh();};
      function refresh(){
        let items=0,units=0,complete=true,decisions=0,visible=0;
        for(const {qty,approval,keep,line,item} of controls.values()){
          const v=qty.valueAsNumber,valid=qty.validity.valid && Number.isInteger(v);
          const excess=valid && (options.manual || line.guardada!=null) && v>(line.actual?.sugerida||0);approval.hidden=!excess;
          const needsDecision=!valid || (excess && !keep.checked);
          if(needsDecision){decisions++;complete=false;}
          item.hidden=onlyPending && !needsDecision && !item.contains(document.activeElement);
          if(!item.hidden)visible++;
          if(valid && v>0){items++;units+=v;}
        }
        outstanding.textContent="Por decidir ("+ctx.num(decisions)+")";empty.hidden=!onlyPending || visible>0;
        status.textContent="Pedido completo: "+ctx.num(items)+(items===1?" producto":" productos")+" · "+ctx.num(units)+(units===1?" unidad a pedir":" unidades a pedir");
        save.disabled=busy || !complete || items===0 || !name.value.trim();
      }
      name.oninput=()=>{supplier=name.value;persist();refresh();};form.onfocusin=()=>{if(onlyPending)refresh();};refresh();
      form.onsubmit=async event=>{
        event.preventDefault();if(busy || save.disabled || !form.reportValidity())return;
        const partidas=data.partidas.map(line=>{
          const {qty,keep,approval}=controls.get(line.book);
          return {book:line.book,quantity:qty.valueAsNumber,...(!approval.hidden&&keep.checked?{conservar_exceso:true}:{})};
        });
        const body={draft:id,supplier:name.value.trim(),revision_reposicion:data.revision_reposicion,partidas};
        persist();busy=true;close.disabled=true;if(back)back.disabled=true;
        const fields=[...form.elements].filter(x=>!x.disabled);fields.forEach(x=>x.disabled=true);notice.textContent="Emitiendo pedido…";
        try{const result=await ctx.write(endpoint,body);issued(result.id);}
        catch(err){
          if(!active())return;
          if(!recovery()){
            if(err.status===409){busy=false;await load(err.message+" Revise los datos y confirme de nuevo.");}
            else notice.textContent=err.message;
          }
        }finally{busy=false;close.disabled=false;if(back)back.disabled=false;fields.forEach(x=>x.disabled=false);if(form.isConnected)refresh();}
      };
    }
    return load();
  }
  return {mount,changes,currentBasis};
})();
