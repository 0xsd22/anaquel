"use strict";

window.MesaFacturacion=(()=>{
  const labels={solicitada:"Pendiente de preparación",pendiente:"Pendiente de preparación",preparado:"Preparado para timbrar",
    revisar_pago:"Revisar forma de pago",timbrado_pendiente:"Timbrado en proceso",timbrado_por_verificar:"Timbrado por verificar",timbrado:"Timbrado",
    cancelacion_por_verificar:"Cancelación por verificar",cancelacion_no_registrada:"Cancelación sin registrar",cancelacion_rechazada:"Cancelación rechazada",
    cancelacion_solicitada:"Cancelación solicitada",cancelacion_en_proceso:"Cancelación en proceso",cancelado:"Cancelado"};
  const state=value=>labels[value]||String(value||"Por verificar").replaceAll("_"," ");
  const date=value=>value?new Intl.DateTimeFormat("es-MX",{dateStyle:"medium",timeStyle:"short",timeZone:"America/Mexico_City"}).format(new Date(value)):"Sin fecha";
  const receiverFields=[["rfc","RFC"],["nombre","Nombre o razón social"],["cp","Código postal fiscal"],["regimen","Régimen fiscal (clave)"],["uso","Uso del CFDI (clave)"]];
  function add(parent,tag,text,cls){
    const n=document.createElement(tag);if(text!=null)n.textContent=text;if(cls)n.className=cls;parent.append(n);return n;
  }
  function button(parent,text,run,cls="mesa-button"){
    const b=add(parent,"button",text,cls);b.type="button";b.onclick=run;return b;
  }
  function facts(parent,entries){
    const dl=add(parent,"dl",null,"invoice-facts");
    for(const [label,value] of entries){add(dl,"dt",label);add(dl,"dd",value??"Sin registrar");}
  }

  let revision=0,openForm=null,restoreTicket=null;
  function closeForm(){
    if(!openForm)return;
    const d=openForm;openForm=null;d.close();d.remove();
  }
  window.addEventListener("pagehide",()=>{++revision;closeForm();});
  window.addEventListener("pageshow",e=>{if(e.persisted)restoreTicket?.();});

  function requestForm(host,id,send,existing=null){
    closeForm();
    const d=add(host,"dialog",null,"invoice-dialog");openForm=d;d.id="invoice-form-dialog";
    d.setAttribute("aria-labelledby","invoice-form-title");
    add(d,"h2",existing?"Corregir datos del receptor":"Solicitar factura").id="invoice-form-title";
    add(d,"p","Ticket "+id,"invoice-meta");
    const form=add(d,"form");form.autocomplete="off";
    const specs={rfc:{minLength:12,maxLength:13,pattern:"[A-ZÑ&]{3,4}[0-9]{6}[A-Z0-9]{3}"},
      nombre:{maxLength:240},cp:{maxLength:5,pattern:"[0-9]{5}",inputMode:"numeric"},
      regimen:{maxLength:3,pattern:"[0-9]{3}",inputMode:"numeric"},uso:{maxLength:4,pattern:"[A-Z]{1,2}[0-9]{2}"}};
    for(const [key,caption] of receiverFields){
      const input=add(add(form,"label",caption),"input");Object.assign(input,{id:"invoice-"+key,name:key,required:true,autocomplete:"off",spellcheck:false},specs[key]);
      if(existing)input.value=existing[key]||"";
      if(key==="rfc"||key==="uso")input.oninput=()=>{const start=input.selectionStart;input.value=input.value.toUpperCase();input.setSelectionRange(start,start);};
    }
    const message=add(form,"p",null,"invoice-message");message.setAttribute("role","status");
    const actions=add(form,"div",null,"invoice-actions");
    const submit=add(actions,"button",existing?"Guardar corrección":"Enviar solicitud","mesa-button primary");submit.type="submit";
    button(actions,"Cerrar",closeForm,"mesa-button");
    d.onclose=()=>{if(openForm===d)openForm=null;d.remove();};
    form.onsubmit=async e=>{
      e.preventDefault();if(submit.disabled)return;
      const values=Object.fromEntries(receiverFields.map(([k])=>[k,form.elements[k].value.trim()]));
      if(!values.nombre){form.elements.nombre.focus();message.textContent="Escriba el nombre o razón social.";return;}
      submit.disabled=true;for(const input of form.querySelectorAll("input"))input.readOnly=true;
      message.textContent="Enviando solicitud…";
      try{await send(values);}
      catch(err){if(!d.isConnected)return;message.textContent=err.message;submit.disabled=false;for(const input of form.querySelectorAll("input"))input.readOnly=false;}
    };
    d.showModal();form.elements.rfc.focus();
  }
  async function ticket(receipt,api){
    const box=document.getElementById("invoiceTicket");if(!box)return;
    const current=++revision;closeForm();
    const id=receipt.id,endpoint="facturacion/tickets/"+encodeURIComponent(id);
    restoreTicket=()=>ticket(receipt,api);
    box.hidden=false;box.replaceChildren();
    const note=add(box,"span","Consultando facturación…");note.setAttribute("role","status");note.id="invoice-ticket-status";
    const active=()=>current===revision && box.isConnected;
    const check=()=>api(endpoint,{cache:"no-store"});
    const showRequest=request=>{
      if(!active())return;closeForm();box.replaceChildren(note);
      note.textContent="Solicitud "+request.folio+" · "+state(request.estado)+(request.uuid?" · UUID "+request.uuid:"");
      button(box,"Actualizar estado",restoreTicket,"secondary");
    };
    try{
      const result=await check();if(!active())return;
      if(result.solicitud){showRequest(result.solicitud);return;}
      note.textContent="";
      const start=button(box,"Solicitar factura",()=>requestForm(box,id,async receiver=>{
        const fingerprint=JSON.stringify(receiver);
        if(lastBody!==fingerprint){lastBody=fingerprint;operationKey=crypto.randomUUID();}
        try{
          const accepted=await api("facturacion/solicitudes",{method:"POST",cache:"no-store",headers:{"Idempotency-Key":operationKey},body:JSON.stringify({venta:id,receptor:receiver})});
          showRequest(accepted);
        }catch(err){
          if(!active())return;
          // A reply can be lost after the request is committed. Read the sale before offering a retry.
          const detail=await check().catch(()=>null);
          if(detail?.solicitud){
            showRequest(detail.solicitud);
            if(active() && err.status===409)note.textContent+=" · Ya existe una solicitud. Contabilidad puede verificar los datos del receptor.";
            return;
          }
          throw err;
        }
      }),"secondary");start.id="invoice-request";
      let lastBody=null,operationKey=null;
    }catch(err){
      if(!active())return;
      note.textContent="Facturación · "+err.message;button(box,"Volver a consultar",restoreTicket,"secondary");
    }
  }

  function printPreview(ctx,panel,info){
    const d=add(panel,"dialog",null,"invoice-print-dialog");d.id="invoice-print-dialog";
    d.setAttribute("aria-labelledby","invoice-print-title");
    add(d,"h2","Factura de prueba").id="invoice-print-title";
    add(d,"p","Solicitud "+info.folio+" · "+state(info.estado),"invoice-meta");
    const status=add(d,"p","", "invoice-message");status.setAttribute("role","status");
    const actions=add(d,"div",null,"invoice-actions");
    const print=button(actions,"Imprimir",()=>{
      if(!frame?.contentWindow||!active())return;
      try{frame.contentWindow.focus();frame.contentWindow.print();}
      catch{status.textContent="El navegador no pudo abrir la impresión. Vuelve a intentarlo.";}
      finally{if(active())print.focus({preventScroll:true});}
    },"mesa-button primary");print.id="invoice-print-confirm";print.disabled=true;
    const retry=button(actions,"Volver a consultar",load);retry.hidden=true;
    const close=button(actions,"Cerrar",()=>d.close());
    const active=()=>d.open&&d.isConnected&&ctx.active();
    let frame,controller;
    function dispose(){controller?.abort();window.removeEventListener("pagehide",dispose);d.remove();}
    function fail(text){
      if(!active())return;
      frame?.remove();frame=null;print.disabled=true;retry.hidden=false;status.textContent=text;
    }
    async function load(){
      controller?.abort();controller=new AbortController();
      const signal=controller.signal;
      print.disabled=true;retry.hidden=true;frame?.remove();frame=null;status.textContent="Preparando la vista de impresión…";
      try{
        const html=await ctx.invoicePrint(info.folio,signal);
        if(!active()||signal.aborted)return;
        // The sandbox is set before loading the signed document's representation.
        frame=document.createElement("iframe");frame.id="invoice-print-frame";frame.title="Representación impresa de la factura de prueba";
        frame.setAttribute("sandbox","allow-same-origin allow-modals");frame.referrerPolicy="no-referrer";frame.hidden=true;
        frame.onload=()=>{
          if(!active()||signal.aborted)return;
          try{
            const invoice=frame.contentDocument?.querySelector("main");
            if(!invoice || invoice.querySelector(".uuid")?.textContent.trim().toUpperCase()!==String(info.uuid).toUpperCase()){
              fail("La vista recibida no corresponde al folio fiscal de esta solicitud.");return;
            }
            frame.contentDocument.addEventListener("keydown",event=>{
              if(event.key==="Escape"){event.preventDefault();d.close();}
            });
            frame.hidden=false;print.disabled=false;status.textContent="Vista lista para imprimir.";
          }catch{fail("No se pudo abrir la vista de esta factura.");}
        };
        frame.onerror=()=>fail("No se pudo cargar la factura. Vuelve a consultar la solicitud.");
        frame.srcdoc=html;d.append(frame);
      }catch(err){if(!signal.aborted)fail(err.message);}
    }
    d.addEventListener("close",dispose,{once:true});window.addEventListener("pagehide",dispose,{once:true});
    d.showModal();close.focus();load();
  }

  const creditPath="/historia/fuentes/notas-credito";
  const creditTitle="Notas de crédito del archivo";
  const creditViews={egreso:"Nota de crédito",ingreso:"Factura relacionada"};
  const hashPattern=/^[a-f0-9]{64}$/;
  function originAmount(value,currency){
    if(value==null || value==="")return "Sin importe";
    const text=String(value).replace(/\.(\d{2})(\d+)$/,(_,first,rest)=>"."+first+rest.replace(/0+$/,""));
    return currency?text+" "+currency:text;
  }
  const originFolio=(serie,folio)=>[serie,folio].filter(v=>v!=null && v!=="").join(" ") || "Sin serie ni folio";
  const originDate=value=>value?String(value).replace("T"," "):"Sin fecha";
  async function creditArchive(ctx,base,link){
    const params=ctx.params,side=params.get("xml"),archive=params.get("archivo_sha"),xml=params.get("huella_xml");
    const documentId=params.get("albaran");
    const all={vista:null,pagina_notas:null,xml:null,archivo_sha:null,huella_xml:null,pagina_xml:null,albaran:null,pagina_partidas:null};
    const list={...all,vista:"notas-credito",pagina_notas:params.get("pagina_notas")};
    const source={albaran:null,pagina_partidas:null};
    const page=key=>{const n=Number(params.get(key));return Number.isSafeInteger(n)&&n>=0&&n<=2147483647?n:0;};
    function heading(panel,text){
      const h=add(panel,"h2",text);h.tabIndex=-1;h.focus({preventScroll:true});return h;
    }
    function pages(panel,key,offset,data){
      if(!offset && !data.siguiente)return;
      const nav=add(panel,"nav",null,"invoice-actions");nav.setAttribute("aria-label","Páginas de "+panel.querySelector("h2").textContent);
      if(offset)link(nav,"Anterior",{[key]:Math.max(0,offset-50)||null});
      add(nav,"span","Página "+(Math.floor(offset/50)+1));
      if(data.siguiente)link(nav,"Siguiente",{[key]:offset+50});
    }
    const parent=add(base,"nav",null,"invoice-actions");
    link(parent,documentId?"Volver al comprobante":side?"Volver a notas de crédito":"Volver a las solicitudes",documentId?source:side?list:all);
    const panel=add(base,"section",null,"mesa-card invoice-credit");panel.id="invoice-credit";
    const loading=add(panel,"p","Consultando el archivo…");loading.setAttribute("role","status");
    try{
      if(!ctx.member.historia_migrada){loading.textContent="Archivo no disponible para esta cuenta.";return;}
      if((side||archive||xml||documentId) && (!Object.hasOwn(creditViews,side)||!hashPattern.test(archive)||!hashPattern.test(xml)))throw Error("La referencia al comprobante está incompleta.");
      const pair={archivo_sha:archive,huella_xml:xml};
      const offset=page("pagina_notas");
      const data=await ctx.api(creditPath+"?"+new URLSearchParams(side?pair:{offset}));
      if(!ctx.active())return;
      if(!data.publicado){loading.textContent="Las notas de crédito aún no están publicadas en el archivo.";return;}
      if(!side){
        panel.replaceChildren();heading(panel,creditTitle);
        if(!data.total){add(panel,"p","No hay notas de crédito relacionadas en el archivo.");return;}
        add(panel,"p",ctx.num(data.total)+(data.total===1?" relación entre nota de crédito y factura.":" relaciones entre notas de crédito y facturas."),"invoice-meta");
        const pairs=add(panel,"ul",null,"invoice-credit-pairs");
        for(const row of data.filas){
          const item=add(pairs,"li");
          for(const [kind,label] of Object.entries(creditViews)){
            const group=add(item,"div"),folio=originFolio(row[kind+"_serie"],row[kind+"_folio"]);
            add(group,"small",label);
            const a=link(group,folio,{...list,archivo_sha:row.archivo_sha,huella_xml:row[kind+"_sha"],xml:kind});
            a.setAttribute("aria-label","Abrir "+label.toLowerCase()+" · "+folio);
            add(group,"span",originAmount(row[kind+"_importe"],row.moneda)+" · "+originDate(row[kind+"_fecha"]));
          }
          if(row.tipo_relacion)add(item,"small","Relación "+row.tipo_relacion,"invoice-relation");
        }
        if(!data.filas.length)add(panel,"p","No hay relaciones en esta página.");
        pages(panel,"pagina_notas",offset,data);return;
      }
      if(!data.filas.some(row=>row.archivo_sha===archive && row[side+"_sha"]===xml))throw Error("El comprobante no pertenece a esta relación del archivo.");
      const xmlOffset=page("pagina_xml");
      const fiscal=await ctx.api("/historia/fuentes/comprobante?"+new URLSearchParams({...pair,seccion:"documentos",offset:xmlOffset}));
      if(!ctx.active())return;
      const doc=fiscal.resumen;
      if(doc?.archivo_sha!==archive || doc?.huella_xml!==xml)throw Error("La referencia del comprobante no coincide con el archivo.");
      if(!documentId){
        panel.replaceChildren();heading(panel,creditViews[side]+" · "+originFolio(doc.serie_xml,doc.folio_xml));
        facts(panel,[["Fecha de emisión",originDate(doc.emision_xml)],["Importe del XML",originAmount(doc.importe_xml,doc.moneda_xml)]]);
        add(panel,"h3","Documentos de origen verificados");
        if(!fiscal.filas.length)add(panel,"p","No hay documentos de origen con vínculo verificado en esta página.");
        const docs=add(panel,"ul",null,"invoice-credit-docs");
        for(const row of fiscal.filas){
          const item=add(docs,"li"),name=[row.tipo,row.folio].filter(Boolean).join(" · ")||"Documento de origen";
          if(row.albaran!=null)link(item,name,{albaran:row.albaran,pagina_partidas:null});else add(item,"strong",name);
          const relation={documento_resumen:"Documento de resumen",documento_facturado:"Documento facturado"}[row.tipo_vinculo]||row.tipo_vinculo;
          add(item,"span",[relation,row.albaran==null?null:"Albarán "+row.albaran,originDate(row.dia),"Importe de origen "+originAmount(row.importe)].filter(Boolean).join(" · "));
        }
        pages(panel,"pagina_xml",xmlOffset,fiscal);return;
      }
      if(!fiscal.filas.some(row=>String(row.albaran)===documentId))throw Error("El albarán no figura entre los documentos verificados del comprobante.");
      const lineOffset=page("pagina_partidas");
      const sale=await ctx.api("/historia/fuentes/documento?"+new URLSearchParams({albaran:documentId,seccion:"partidas",offset:lineOffset}));
      if(!ctx.active())return;
      if(String(sale.resumen?.albaran)!==documentId)throw Error("El documento recibido no corresponde al albarán seleccionado.");
      panel.replaceChildren();heading(panel,sale.resumen.tipo||"Documento de origen");
      facts(panel,[["Folio",sale.resumen.folio],["Albarán",documentId],["Fecha",originDate(sale.resumen.dia)],["Importe de origen",originAmount(sale.resumen.importe)]]);
      add(panel,"h3","Partidas del documento");
      if(!sale.filas.length)add(panel,"p","No hay partidas registradas en esta página.");
      const lines=add(panel,"ul",null,"invoice-credit-docs");
      for(const row of sale.filas){
        const item=add(lines,"li");add(item,"strong",row.titulo|| (row.articulo==null?"Partida sin artículo de origen":"Artículo "+row.articulo));
        add(item,"span","Línea "+(row.linea??"—")+" · Unidades "+(row.cantidad??"—")+" · Importe de origen "+originAmount(row.importe));
      }
      pages(panel,"pagina_partidas",lineOffset,sale);
    }catch(error){
      if(!ctx.active())return;
      panel.replaceChildren();heading(panel,creditTitle);add(panel,"p",error.message).setAttribute("role","alert");
      button(panel,"Volver a consultar",()=>ctx.go("facturacion",Object.fromEntries(params)));
    }
  }

  async function render(ctx,writePrivate){
    if(!["gerencia","contabilidad"].includes(ctx.member.role))return;
    const base=document.createElement("section");base.className="invoice-work";ctx.root.replaceChildren(base);
    const args=ctx.params,folio=args.get("solicitud");
    const url=(changes={})=>{const p=new URLSearchParams(args);for(const [k,v] of Object.entries(changes)){if(v==null||v==="")p.delete(k);else p.set(k,v);}return Object.fromEntries(p);};
    function link(parent,label,changes){
      const to=url(changes),a=add(parent,"a",label,"invoice-link");a.href="/app/facturacion?"+new URLSearchParams(to);
      return a;
    }
    add(base,"h1","Facturación");
    if(args.get("vista")==="facturas-globales")return MesaFacturasGlobales.render(ctx,base,{add,button,link,facts,originAmount,originDate,originFolio});
    if(args.get("vista")==="cobertura-facturas")return MesaCoberturaFacturas.render(ctx,base,{add,button,originFolio,originAmount});
    if(args.get("vista")==="notas-credito")return creditArchive(ctx,base,link);
    const creditDesk=args.get("vista")==="devoluciones",taxDesk=args.get("vista")==="clasificacion",dailyDesk=args.get("vista")==="global-diaria";
    if(!folio || creditDesk || taxDesk || dailyDesk){
      const tabs=add(base,"nav",null,"global-tabs");tabs.setAttribute("aria-label","Secciones de Facturación");
      const invoices=add(tabs,"a","Solicitudes de factura","invoice-link");invoices.href="/app/facturacion";
      const daily=add(tabs,"a","Revisión global diaria","invoice-link");daily.id="invoice-daily-open";daily.href="/app/facturacion?vista=global-diaria";
      const credits=add(tabs,"a","Notas de crédito por devolución","invoice-link");credits.href="/app/facturacion?vista=devoluciones";credits.id="credit-refunds-open";
      const taxes=add(tabs,"a","Clasificación fiscal","invoice-link");taxes.id="invoice-tax-open";taxes.href="/app/facturacion?vista=clasificacion";
      (dailyDesk?daily:taxDesk?taxes:creditDesk?credits:invoices).setAttribute("aria-current","page");
    }
    if(dailyDesk)return MesaGlobalDiaria.render(ctx,base,{add,button,facts,state,date});
    if(taxDesk)return MesaClasificacionFiscal.render(ctx,base,{add,button,facts,date});
    if(creditDesk)return MesaEgresos.render(ctx,base,{add,button,facts,state,date,writePrivate});
    if(folio){
      if(/^\d{4}-\d{2}-\d{2}$/.test(args.get("volver_global")||"")){
        const back=add(base,"a","Volver a la revisión diaria","invoice-link");
        const p=new URLSearchParams(args);p.delete("solicitud");p.delete("volver_global");p.set("vista","global-diaria");p.set("dia",args.get("volver_global"));back.href="/app/facturacion?"+p;
      }else link(base,"Volver a las solicitudes",{solicitud:null});
      const info=await ctx.api("/facturacion/solicitudes/"+encodeURIComponent(folio));if(!ctx.active())return;
      if(info.folio!==folio)throw Error("La respuesta no corresponde a la solicitud seleccionada.");
      const panel=add(base,"section",null,"mesa-card invoice-detail");add(panel,"h2","Solicitud "+info.folio);
      facts(panel,[["Estado",state(info.estado)],["Ticket",info.venta],["Importe",ctx.money(info.total)],["Fecha de solicitud",date(info.creada)],...(info.uuid?[["Folio fiscal (UUID)",info.uuid]]:[])]);
      add(panel,"h3","Datos del receptor");facts(panel,receiverFields.map(([k,name])=>[name,info.receptor[k]]));
      const status=add(panel,"p","","invoice-message");status.id="invoice-detail-status";status.setAttribute("role","status");
      const preparing=["pendiente","revisar_pago"].includes(info.estado);
      const canGenerate=info.generacion_habilitada===true && preparing;
      let working=false,needsRefresh=false,uncertain=false;
      function authorizeInputs(busy){
        working=busy;
        for(const control of panel.querySelectorAll("#invoice-generate,#invoice-correct,#invoice-xml,.invoice-prepare [type=submit],.invoice-voucher-form :is(input,select,button)"))control.disabled=busy||needsRefresh||(uncertain && control.id!=="invoice-generate");
      }
      const refresh=()=>ctx.go("facturacion",url());
      if(info.estado==="pendiente"){
        const correct=button(panel,"Corregir datos del receptor",()=>{
          let key=null,last=null;
          requestForm(panel,info.venta,async receptor=>{
            const encoded=JSON.stringify(receptor);
            if(last!==encoded){last=encoded;key=crypto.randomUUID();}
            try{
              await writePrivate("solicitudes/corregir",{folio,revision:info.revision,receptor},key);
              if(ctx.active()){closeForm();ctx.go("facturacion",url());}
            }catch(err){
              if(!ctx.active())return;
              const latest=await ctx.api("/facturacion/solicitudes/"+encodeURIComponent(folio)).catch(()=>null);
              if(!ctx.active())return;
              if(latest && receiverFields.every(([k])=>latest.receptor[k]===receptor[k])){
                closeForm();ctx.go("facturacion",url());return;
              }
              if(latest && (latest.revision!==info.revision || latest.estado!=="pendiente")){
                closeForm();status.textContent="La solicitud cambió. Actualice el estado antes de corregir los datos.";
                correct.disabled=true;return;
              }
              throw err;
            }
          },info.receptor);
        });correct.id="invoice-correct";
      }
      const evidence=info.comprobacion_tarjeta;
      if(evidence){
        const section=add(panel,"section",null,"invoice-voucher");
        add(section,"h3","Voucher de la terminal");
        const charge=["Cargo a tarjeta",ctx.money(evidence.importe_tarjeta)];
        if(evidence.tarjeta_tipo){
          facts(section,[charge,["Forma de pago comprobada",cardTypes.label(evidence.tarjeta_tipo)],["Folio del voucher",evidence.referencia_terminal],
            ["Comprobado por",evidence.actor],["Fecha de comprobación",date(evidence.at)]]);
        }else{
          facts(section,[charge]);
          const form=add(section,"form",null,"invoice-voucher-form");
          const type=add(add(form,"label","Tipo de tarjeta del voucher"),"select");
          type.id="invoice-card-type";type.required=true;
          for(const [value,label] of [["","Seleccionar"],["debito","Débito"],["credito","Crédito"]])add(type,"option",label).value=value;
          const ref=add(add(form,"label","Folio del voucher"),"input");
          Object.assign(ref,{id:"invoice-card-ref",required:true,maxLength:64,autocomplete:"off",spellcheck:false,
            value:evidence.referencia_terminal||"",readOnly:!!evidence.referencia_terminal});
          const save=add(form,"button","Guardar comprobación","mesa-button");save.type="submit";
          const notice=add(form,"p",null,"invoice-message");notice.setAttribute("role","status");
          let last=null,key=null;
          form.onsubmit=async event=>{
            event.preventDefault();if(working||save.disabled)return;
            let reference;
            try{reference=cardTypes.slip(ref.value);if(!reference)throw Error("Escriba el folio del voucher.");}
            catch(error){notice.textContent=error.message;ref.focus();return;}
            const body={folio,tarjeta_tipo:type.value,referencia_terminal:reference};
            const fingerprint=JSON.stringify(body);
            if(last!==fingerprint){last=fingerprint;key=crypto.randomUUID();}
            authorizeInputs(true);notice.textContent="Guardando comprobación…";
            try{
              await writePrivate("solicitudes/comprobar-tarjeta",body,key);
              if(ctx.active())await refresh();
            }catch(error){
              if(!ctx.active())return;
              const latest=await ctx.api("/facturacion/solicitudes/"+encodeURIComponent(folio)).catch(()=>null);
              if(!ctx.active())return;
              if(latest?.comprobacion_tarjeta && !latest.comprobacion_tarjeta.tarjeta_tipo){
                notice.textContent=error.message;
              }else if(latest){await refresh();}
              else{notice.textContent=error.message+" Actualice el estado o reintente la comprobación.";}
            }finally{if(ctx.active())authorizeInputs(false);}
          };
        }
      }
      if(canGenerate){
        const action=add(panel,"div",null,"invoice-generation");
        const operationKey=crypto.randomUUID();
        const generate=button(action,"Generar factura de prueba",async()=>{
          if(working||needsRefresh)return;
          authorizeInputs(true);status.textContent="Generando la factura con el ticket y los datos del receptor…";
          try{
            await writePrivate("solicitudes/generar",{folio:info.folio,revision:info.revision},operationKey);
            if(ctx.active())await refresh();
          }catch(error){
            if(!ctx.active())return;
            const latest=await ctx.api("/facturacion/solicitudes/"+encodeURIComponent(folio)).catch(()=>null);
            if(!ctx.active())return;
            if(latest && latest.estado!==info.estado){await refresh();return;}
            if(latest && (latest.revision!==info.revision || latest.generacion_habilitada!==true)){
              needsRefresh=true;status.textContent="La solicitud cambió. Actualiza el estado y revisa los datos antes de generar la factura.";
              panel.querySelector("#invoice-refresh")?.focus();return;
            }
            uncertain=!latest && (!error.status || error.status>=500);
            status.textContent=error.message;
            if(error.missingTaxProduct){
              status.append(" ");
              const jump=add(status,"a","Revisar clasificación del artículo","invoice-link");
              jump.id="invoice-tax-missing";jump.href="/app/facturacion?"+new URLSearchParams({vista:"clasificacion",articulo:error.missingTaxProduct,volver_solicitud:folio});
            }
            if(uncertain){
              generate.textContent="Reintentar generación";
              status.textContent+=" Actualiza el estado o reintenta para recuperar esta generación.";
            }
          }finally{if(ctx.active())authorizeInputs(false);}
        },"mesa-button primary");
        generate.id="invoice-generate";generate.setAttribute("aria-describedby",status.id);
      }
      function downloadXml(label,id,artifact,filename){
        const download=button(panel,label,async()=>{
          download.disabled=true;status.textContent="";
          try{await ctx.csv("/facturacion/solicitudes/"+encodeURIComponent(folio)+"/"+artifact,filename,ctx.active);}
          catch(e){if(ctx.active())status.textContent=e.message;}
          finally{if(ctx.active())download.disabled=false;}
        });
        download.id=id;
      }
      if(info.documento_disponible && info.uuid){
        downloadXml("Descargar XML timbrado","invoice-download","xml","cfdi-"+info.uuid+".xml");
      }
      if(info.acuse_disponible && info.uuid){
        downloadXml("Descargar acuse de cancelación","invoice-ack-download","acuse","acuse-cancelacion-"+info.uuid+".xml");
      }
      if(info.uuid){
        const a=add(panel,"a","Ver devoluciones de este ticket","invoice-link");
        a.href="/app/facturacion?"+new URLSearchParams({vista:"devoluciones",q:info.venta});
      }
      if(info.impresion_disponible===true && info.uuid){
        button(panel,"Imprimir factura de prueba",()=>printPreview(ctx,panel,info)).id="invoice-print";
      }
      if(info.preparacion_habilitada && preparing){
        let uploadHost=panel;
        if(canGenerate){
          uploadHost=add(panel,"details",null,"invoice-upload-option");
          add(uploadHost,"summary","Usar un XML de prueba ya firmado");
        }
        const form=add(uploadHost,"form",null,"invoice-prepare");
        if(info.estado==="revisar_pago")add(form,"p","Adjunte el XML firmado que coincida con el pago principal comprobado y el método PUE.");
        const input=add(add(form,"label","XML firmado con el certificado de sello digital de prueba (máx. 512 KiB)"),"input");
        input.type="file";input.accept=".xml,application/xml,text/xml";input.required=true;input.id="invoice-xml";
        const submit=add(form,"button","Preparar para timbrado de prueba","mesa-button primary");submit.type="submit";
        let operationKey=crypto.randomUUID();input.onchange=()=>{operationKey=crypto.randomUUID();status.textContent="";};
        form.onsubmit=async e=>{
          e.preventDefault();const file=input.files[0];if(!file || submit.disabled || working || needsRefresh)return;
          if(!file.size || file.size>512*1024){status.textContent="Elija un XML de prueba de hasta 512 KiB.";return;}
          authorizeInputs(true);status.textContent="Preparando comprobante de prueba…";
          try{
            const bytes=new Uint8Array(await file.arrayBuffer());let binary="";
            for(let start=0;start<bytes.length;start+=16384)binary+=String.fromCharCode(...bytes.subarray(start,start+16384));
            if(!ctx.active())return;
            await writePrivate("solicitudes/preparar",{folio,xml_base64:btoa(binary)},operationKey);
            if(ctx.active())ctx.go("facturacion",url());
          }catch(err){if(ctx.active()){status.textContent=err.message;authorizeInputs(false);}}
        };
      }
      button(panel,"Actualizar estado",refresh).id="invoice-refresh";return;
    }
    if(ctx.member.historia_migrada){
      const nav=add(base,"nav",null,"invoice-archive-nav");nav.hidden=true;
      function archiveLink(path,flag,title,view,changes={}){
        const slot=add(nav,"span");slot.hidden=true;
        const update=()=>{nav.hidden=[...nav.children].every(el=>el.hidden);};
        async function check(){
          slot.hidden=true;slot.replaceChildren();update();
          try{
            const data=await ctx.api(path);
            if(ctx.active() && data[flag]===true){link(slot,title,{vista:view,...changes});slot.hidden=false;update();}
          }catch(error){
            if(!ctx.active() || [400,401,403,404].includes(error.status))return;
            add(slot,"span","No se pudo consultar "+title.toLowerCase()+". ");button(slot,"Reintentar",check);slot.hidden=false;update();
          }
        }
        check();
      }
      archiveLink("/historia/cobertura-facturas?limit=1","disponible","Facturas históricas y XML","cobertura-facturas",{q:null,estado:null,ordenar:null,direccion:null,offset:null});
      archiveLink(creditPath+"?offset=0","publicado",creditTitle,"notas-credito");
      archiveLink("/historia","facturas_globales",MesaFacturasGlobales.title,"facturas-globales");
    }
    const filters=add(base,"form",null,"invoice-filters"),options={todas:"Todas",pendientes:"Pendientes",en_proceso:"En proceso",finalizadas:"Finalizadas"};
    const selected=Object.hasOwn(options,args.get("estado"))?args.get("estado"):"todas";
    const field=add(add(filters,"label","Estado"),"select");field.id="invoice-state";
    Object.entries(options).forEach(([k,v])=>{add(field,"option",v).value=k;});field.value=selected;
    const q=add(add(filters,"label","Folio de solicitud, ticket o UUID"),"input");q.type="search";q.maxLength=100;q.value=args.get("q")||"";q.id="invoice-search";
    add(filters,"button","Buscar","mesa-button").type="submit";
    const apply=()=>ctx.go("facturacion",url({q:q.value.trim(),estado:field.value,offset:null}));
    filters.onsubmit=e=>{e.preventDefault();apply();};field.onchange=apply;
    const sortKeys=["folio","venta","total","estado","creada"],sort={key:sortKeys.includes(args.get("ordenar"))?args.get("ordenar"):"creada",
      dir:["asc","desc"].includes(args.get("direccion"))?args.get("direccion"):"desc"};
    const offset=Math.max(0,parseInt(args.get("offset"),10)||0);
    const loading=add(base,"p","Consultando solicitudes…");loading.setAttribute("role","status");
    const result=await ctx.api("/facturacion/solicitudes?"+new URLSearchParams({estado:selected,q:q.value,offset,...MesaOrden.params(sort)}));
    if(!ctx.active())return;loading.remove();
    const panel=add(base,"section",null,"mesa-card");add(panel,"h2","Solicitudes de factura");
    if(result.filas.length){
      const shell=add(panel,"div",null,"mo-gridtable");const t=add(shell,"table",null,"invoice-list");const columns=["Solicitud","Ticket","Importe","Estado","Fecha de solicitud"];
      const tr=t.createTHead().insertRow();columns.forEach(label=>{add(tr,"th",label).scope="col";});
      MesaOrden.headers(t,sortKeys,sort,(key,dir)=>ctx.go("facturacion",url({ordenar:key,direccion:dir,offset:null}),{keepPosition:true}));
      MesaOperaciones.fitTable(shell,t);
      const tbody=t.createTBody();
      for(const row of result.filas){
        const tr=tbody.insertRow(),cells=columns.map(c=>{const td=tr.insertCell();td.dataset.label=c;return td;});
        link(cells[0],row.folio,{solicitud:row.folio});cells[1].textContent=row.venta;cells[2].textContent=ctx.money(row.total);
        cells[3].textContent=state(row.estado);cells[4].textContent=date(row.creada);
      }
    }else add(panel,"p",q.value||selected!=="todas"?"No hay solicitudes con estos filtros.":"Aún no hay solicitudes.");
    const pager=add(panel,"div",null,"invoice-actions");
    if(result.filas.length)add(pager,"span","Solicitudes "+(offset+1)+"–"+(offset+result.filas.length));
    if(offset)link(pager,"Anterior",{offset:Math.max(0,offset-50)||null});
    if(result.siguiente)link(pager,"Siguiente",{offset:offset+50});
  }
  return {ticket,render};
})();
