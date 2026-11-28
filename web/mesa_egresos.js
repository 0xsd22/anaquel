"use strict";

window.MesaEgresos=(()=>{
  const endpoint="/facturacion/notas-credito",view="devoluciones";
  const statuses={todas:"Todos",pendientes:"Por preparar",en_proceso:"En proceso",finalizadas:"Finalizadas"};
  const columns={devolucion:"Devolución",venta:"Ticket",total:"Importe",estado:"Estado de la nota",fecha:"Fecha de devolución"};
  const maxFileSize=512*1024;

  async function render(ctx,base,{add,button,facts,state,date,writePrivate}){
    const args=ctx.params,id=args.get("devolucion");
    const filters={
      vista:view,estado:Object.hasOwn(statuses,args.get("estado"))?args.get("estado"):"todas",
      q:(args.get("q")||"").trim().slice(0,100),
      ordenar:Object.hasOwn(columns,args.get("ordenar"))?args.get("ordenar"):"fecha",
      direccion:args.get("direccion")==="asc"?"asc":"desc",
      offset:Math.max(0,Math.min(2147483647,parseInt(args.get("offset"),10)||0))
    };
    const params=changes=>({...filters,...changes});
    const href=(host,label,options)=>{
      const a=add(host,"a",label,"invoice-link");a.href="/app/facturacion?"+new URLSearchParams(options);return a;
    };
    const active=()=>ctx.active() && base.isConnected;
    const progress=()=>{const p=add(base,"p","Consultando devoluciones…");p.setAttribute("role","status");return p;};
    const title=(panel,text)=>{const h=add(panel,"h2",text);h.tabIndex=-1;return h;};
    const statusLabel=raw=>raw==="pendiente"?"Por preparar":state(raw);
    if(id){
      href(base,"← Volver a las devoluciones",filters);
      const path=endpoint+"/"+encodeURIComponent(id),loading=progress();
      const info=await ctx.api(path);
      if(!active())return;
      if(info.devolucion!==id)throw Error("La nota recibida no corresponde a la devolución seleccionada.");
      loading.remove();
      const panel=add(base,"section",null,"mesa-card invoice-detail invoice-refund");
      panel.id="credit-refund-detail";
      const heading=title(panel,"Nota de crédito de prueba");heading.focus({preventScroll:true});
      add(panel,"p",statusLabel(info.estado),"global-state").id="credit-refund-state";
      facts(panel,[["Devolución",info.devolucion],["Fecha",date(info.fecha)],["Ticket",info.venta],["Producto",info.titulo||info.articulo],
        ["Código",info.codigo],["Unidades devueltas",info.cantidad],["Importe de la devolución",ctx.money(info.total)+" MXN"],
        ["UUID de la factura original",info.uuid_ingreso],...(info.uuid?[["UUID de la nota de crédito",info.uuid]]:[])]);
      if(info.solicitud)href(panel,"Ver factura original",{solicitud:info.solicitud}).id="credit-refund-invoice";
      const feedback=add(panel,"p","","invoice-message");feedback.id="credit-refund-status";feedback.setAttribute("role","status");
      const refresh=()=>ctx.go("facturacion",params({devolucion:id}));
      if(info.preparacion_habilitada === true && info.estado==="pendiente"){
        const canGenerate=info.generacion_habilitada===true;
        let generate,working=false,retryOnly=null;
        let uploadHost=panel;
        if(!canGenerate && info.generacion_revision)add(panel,"p",info.generacion_revision,"invoice-meta");
        if(canGenerate){
          const generateKey=crypto.randomUUID();
          generate=button(panel,"Generar nota de crédito de prueba",()=>prepare("generar",generateKey,()=>({
            devolucion:id,uuid_ingreso:info.uuid_ingreso
          })),"mesa-button primary");
          generate.id="credit-refund-generate";generate.setAttribute("aria-describedby",feedback.id);
          uploadHost=add(panel,"details",null,"invoice-upload-option");
          add(uploadHost,"summary","Usar un XML firmado");
        }
        const form=add(uploadHost,"form",null,"invoice-prepare");
        const file=add(add(form,"label","XML firmado con el certificado de prueba (hasta 512 KiB)"),"input");
        file.required=true;file.type="file";file.accept=".xml,application/xml,text/xml";file.id="credit-refund-file";
        const submit=add(form,"button","Preparar nota de crédito",canGenerate?"mesa-button":"mesa-button primary");submit.type="submit";submit.id="credit-refund-prepare";
        let uploadKey=crypto.randomUUID();
        file.onchange=()=>{uploadKey=crypto.randomUUID();feedback.textContent="";};
        form.onsubmit=ev=>{
          ev.preventDefault();const chosen=file.files[0];
          if(!chosen)return;
          if(chosen.size<1 || chosen.size>maxFileSize){feedback.textContent="Selecciona un XML de entre 1 byte y 512 KiB.";return;}
          return prepare("preparar",uploadKey,async()=>{
            const bytes=new Uint8Array(await chosen.arrayBuffer());let binary="";
            for(let i=0;i<bytes.length;i+=16384)binary+=String.fromCharCode(...bytes.subarray(i,i+16384));
            return {devolucion:id,xml_base64:btoa(binary)};
          });
        };
        function controls(){
          if(generate)generate.disabled=working || retryOnly==="preparar" || retryOnly==="actualizar";
          file.disabled=working || !!retryOnly;
          submit.disabled=working || retryOnly==="generar" || retryOnly==="actualizar";
        }
        async function prepare(method,key,body){
          if(working || (retryOnly && retryOnly!==method))return;
          working=true;controls();feedback.textContent="Preparando nota de crédito…";
          try{
            const payload=await body();if(!active())return;
            await writePrivate("notas-credito/"+method,payload,key);
            if(active())await refresh();
          }catch(error){
            if(!active())return;
            if(!error.status || error.status>=500 || error.status===409){
              const latest=await ctx.api(path).catch(()=>null);
              if(!active())return;
              if(latest?.devolucion===id && latest.estado!=="pendiente"){await refresh();return;}
              if(latest && (latest.devolucion!==id || latest.uuid_ingreso!==info.uuid_ingreso)){
                retryOnly="actualizar";feedback.textContent="La factura de origen cambió. Actualiza el estado para revisarla.";return;
              }
              retryOnly=latest?null:method;
            }
            feedback.textContent=error.message+(retryOnly?" Actualiza el estado o reintenta esta operación.":"");
          }finally{working=false;if(active())controls();}
        }
      }else if(info.estado==="pendiente"){
        add(panel,"p","La preparación fiscal de prueba está desactivada.","invoice-meta");
      }
      const actions=add(panel,"div",null,"invoice-actions");
      button(actions,"Actualizar estado",refresh).id="credit-refund-refresh";
      if(info.documento_disponible===true && info.uuid){
        const dl=button(actions,"Descargar XML de la nota",async()=>{
          dl.disabled=true;feedback.textContent="Descargando XML…";
          try{
            await ctx.csv(path+"/xml","nota-credito-"+info.uuid+".xml",active);
            if(active())feedback.textContent="Descarga lista.";
          }catch(error){if(active())feedback.textContent=error.message;}
          finally{if(active())dl.disabled=false;}
        });
        dl.id="credit-refund-download";
      }
      if(["preparado","timbrado_pendiente","timbrado_por_verificar"].includes(info.estado)){
        let timer,controller;
        const stop=()=>{clearTimeout(timer);controller?.abort();};
        async function poll(){
          if(!active())return;
          if(!document.hidden){
            controller=new AbortController();
            try{
              const latest=await ctx.api(path,{signal:controller.signal});
              if(!active())return;
              if(latest.estado!==info.estado || latest.documento_disponible!==info.documento_disponible){refresh();return;}
            }catch(error){
              if(!active() || error.name==="AbortError")return;
              feedback.textContent="No se pudo actualizar el estado. "+error.message;
            }
          }
          if(active())timer=setTimeout(poll,15000);
        }
        timer=setTimeout(poll,15000);
        new MutationObserver(function(_,observer){
          if(!base.isConnected){stop();observer.disconnect();}
        }).observe(ctx.root,{childList:true});
      }
      return;
    }
    const form=add(base,"form",null,"invoice-filters"),select=add(add(form,"label","Estado de la nota"),"select");select.id="credit-refund-filter";
    Object.entries(statuses).forEach(([value,label])=>{add(select,"option",label).value=value;});select.value=filters.estado;
    const q=add(add(form,"label","Devolución, ticket, solicitud o UUID"),"input");q.type="search";q.id="credit-refund-search";q.maxLength=100;q.value=filters.q;
    const apply=()=>ctx.go("facturacion",params({q:q.value.trim(),estado:select.value,offset:0}));
    form.onsubmit=ev=>{ev.preventDefault();apply();};select.onchange=apply;
    add(form,"button","Buscar","mesa-button").type="submit";
    const search=new URLSearchParams(filters);search.delete("vista");const loading=progress();
    const data=await ctx.api(endpoint+"?"+search);
    if(!active())return;
    loading.remove();const panel=add(base,"section",null,"mesa-card invoice-refund");panel.id="credit-refund-list";
    title(panel,"Devoluciones con factura timbrada");
    if(!data.filas.length){
      add(panel,"p",filters.q||filters.estado!=="todas"?"Sin devoluciones con estos filtros.":"No hay devoluciones con factura timbrada.");
    }else{
      const shell=add(panel,"div",null,"mo-gridtable"),t=add(shell,"table",null,"invoice-list");
      const head=t.createTHead().insertRow();Object.values(columns).forEach(c=>{add(head,"th",c).scope="col";});
      MesaOrden.headers(t,Object.keys(columns),{key:filters.ordenar,dir:filters.direccion},
        (key,dir)=>ctx.go("facturacion",params({ordenar:key,direccion:dir,offset:0}),{keepPosition:true}));
      MesaOperaciones.fitTable(shell,t);
      const tbody=t.createTBody();
      for(const row of data.filas){
        const tr=tbody.insertRow(),cells=Object.values(columns).map(c=>{const td=tr.insertCell();td.dataset.label=c;return td;});
        href(cells[0],row.devolucion,params({devolucion:row.devolucion}));
        cells[1].textContent=row.venta;cells[2].textContent=ctx.money(row.total);cells[3].textContent=statusLabel(row.estado);cells[4].textContent=date(row.fecha);
      }
    }
    if(filters.offset||data.siguiente){
      const pager=add(panel,"nav",null,"invoice-actions");pager.setAttribute("aria-label","Páginas de devoluciones");
      if(filters.offset)href(pager,"Anterior",params({offset:Math.max(0,filters.offset-50)}));
      if(data.filas.length)add(pager,"span","Devoluciones "+(filters.offset+1)+"–"+(filters.offset+data.filas.length));
      if(data.siguiente)href(pager,"Siguiente",params({offset:filters.offset+50}));
    }
  }
  return {render};
})();
