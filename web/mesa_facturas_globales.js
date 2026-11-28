"use strict";
window.MesaFacturasGlobales=(()=>{
  const path="/historia/fuentes/facturas-globales",title="Facturas globales y tickets";
  const severities={mayor:"Más de un centavo",centavo:"Hasta un centavo de diferencia",exacto:"Importe exacto",
    no_comparable:"Sin comparación",discrepancias:"Todas las diferencias y casos sin comparar",todos:"Todos los resultados"};
  const states={importe_exacto:"Importe exacto",diferencia_hasta_un_centavo:"Diferencia de hasta un centavo",
    diferencia_mayor_un_centavo:"Diferencia de más de un centavo",sin_folio_explicito:"Sin folio de ticket en el XML",
    sin_ticket_cn:"Ticket CN sin localizar",folio_cn_ambiguo:"Folio con varios tickets CN",sin_importe_ticket:"Ticket sin importe registrado"};
  const columns=[["Factura global","factura"],["Fecha de factura","dia_xml"],["Ticket CN","ticket"],["En el XML (MXN)","importe_xml"],
    ["Total del ticket","importe_ticket_origen"],["Diferencia","diferencia"],["Resultado","severidad"]];
  const detailQuery={archivo_sha:null,huella_xml:null,ordinal:null,fuente_par:null,seccion_ticket:null,pagina_ticket:null};
  const clear={...detailQuery,vista:null,severidad:null,factura:null,ticket:null,pagina_global:null,orden_global:null,direccion_global:null};
  const page=v=>{const n=Number(v);return Number.isSafeInteger(n)&&n>=0&&n<=2147483647?n:0;};
  const sha=v=>/^[a-f0-9]{64}$/.test(v);
  function render(ctx,base,helpers){
    const {add,button,link,facts,originAmount,originDate,originFolio}=helpers;
    const params=ctx.params,detailed=params.has("ordinal")||params.has("huella_xml")||params.has("archivo_sha");
    const go=(changes,opts)=>{const p=new URLSearchParams(params);for(const [k,v] of Object.entries(changes)){if(v==null||v==="")p.delete(k);else p.set(k,v);}return ctx.go("facturacion",Object.fromEntries(p),opts);};
    const active=()=>ctx.active()&&base.isConnected;
    const original=(v)=>v==null?"Sin dato":originAmount(v);
    const delta=v=>v==null?"Sin comparación":(/^[0-9]/.test(String(v)) && /[1-9]/.test(String(v))?"+":"")+original(v);
    const heading=(el,text)=>{const h=add(el,"h2",text);h.tabIndex=-1;h.focus({preventScroll:true});return h;};
    const pull=(p,query)=>ctx.api(p+"?"+new URLSearchParams(query));
    const nav=add(base,"nav",null,"invoice-actions");
    link(nav,detailed?"Volver al cotejo de tickets":"Volver a las solicitudes",detailed?detailQuery:clear);
    const host=add(base,"section",null,"mesa-card invoice-globals");host.id="invoice-globals";
    if(!ctx.member.historia_migrada){add(host,"p","Archivo no disponible para esta cuenta.");return;}
    function waiting(){return add(host,"p","Consultando el archivo…").setAttribute("role","status");}
    function unavailable(){host.replaceChildren();add(host,"h2",title);add(host,"p","El cotejo de facturas globales aún no se ha publicado.");}
    function pager(parent,offset,next,key,cap){
      if(!offset && !next)return;
      const nav=add(parent,"nav",null,"invoice-actions");nav.setAttribute("aria-label",cap);
      if(offset)link(nav,"Anterior",{[key]:Math.max(0,offset-50)||null});
      add(nav,"span","Página "+(Math.floor(offset/50)+1));
      if(next)link(nav,"Siguiente",{[key]:offset+50});
    }
    const summaryAmounts="XML del ticket menos el total del ticket CN. Una diferencia positiva indica que el XML registra más.";
    function cards(parent,items){
      const dl=add(parent,"dl",null,"global-cards");
      for(const [name,value] of items){const box=add(dl,"div");add(box,"dt",name);add(box,"dd",value);}
    }
    async function listing(){
      const severity=Object.hasOwn(severities,params.get("severidad"))?params.get("severidad"):"mayor";
      const filters={severidad:severity},offset=page(params.get("pagina_global"));
      for(const k of ["factura","ticket"])if(params.get(k))filters[k]=params.get(k);
      const sortKey=params.get("orden_global"),dir=params.get("direccion_global");
      const sort=columns.some(col=>col[1]===sortKey)&&["asc","desc"].includes(dir)?{key:sortKey,dir}:null;
      Object.assign(filters,MesaOrden.params(sort));
      waiting();
      const data=await pull(path,{...filters,offset});if(!active())return;
      if(!data.publicado){unavailable();return;}
      host.replaceChildren();heading(host,title);add(host,"p",summaryAmounts,"invoice-meta");
      const form=add(host,"form",null,"global-filter");
      const choose=add(add(form,"label","Resultado"),"select");choose.id="global-severity";
      for(const [k,text] of Object.entries(severities))add(choose,"option",text).value=k;choose.value=severity;
      const inputs={};
      for(const [k,text] of [["factura","Folio exacto de factura"],["ticket","Folio exacto de ticket"]]){
        const input=add(add(form,"label",text),"input");input.type="search";input.maxLength=120;input.autocomplete="off";input.value=filters[k]||"";inputs[k]=input;
      }
      add(form,"button","Aplicar","mesa-button").type="submit";
      form.onsubmit=e=>{e.preventDefault();go({severidad:choose.value,factura:inputs.factura.value.trim(),ticket:inputs.ticket.value.trim(),pagina_global:null});};
      choose.onchange=()=>form.requestSubmit();
      const total=data.totales;
      cards(host,[["Pares en la selección",ctx.num(data.total)],["Facturas globales",ctx.num(total.facturas)],
        ["Diferencia neta",delta(total.comparables?total.diferencia:null)],["Suma de diferencias absolutas",original(total.comparables?total.magnitud:null)]]);
      if(data.total){
        add(host,"p",ctx.num(total.exactos)+" exactos · "+ctx.num(total.centavo)+" hasta un centavo · "+ctx.num(total.mayores)+" mayores de un centavo · "+ctx.num(total.no_comparables)+" sin comparación","invoice-meta");
        const totals=add(host,"details",null,"global-calc");add(totals,"summary","Importes de la selección");
        facts(totals,[["Conceptos XML",ctx.num(total.conceptos)],["Pares con importe comparable",ctx.num(total.comparables)],
          ["XML de los pares comparables",total.importe_xml_comparable==null?"Sin dato":originAmount(total.importe_xml_comparable,"MXN")],
          ["Tickets de los pares comparables",original(total.importe_tickets_comparables)]]);
        const actions=add(host,"div",null,"invoice-actions");
        const download=button(actions,"Exportar CSV",async()=>{
          download.disabled=true;message.textContent="";
          try{await ctx.csv(path+".csv?"+new URLSearchParams(filters),"anaquel-facturas-globales.csv",active);}
          catch(error){if(active())message.textContent=error.message;}finally{if(active())download.disabled=false;}
        });
        const message=add(actions,"span");message.setAttribute("role","status");
      }
      if(data.filas.length){
        const shell=add(host,"div",null,"mo-gridtable"),table=add(shell,"table",null,"invoice-list");
        const head=table.createTHead().insertRow();columns.forEach(([label])=>{add(head,"th",label).scope="col";});
        MesaOrden.headers(table,columns.map(c=>c[1]),sort,(key,dir)=>go({orden_global:key,direccion_global:dir,pagina_global:null},{keepPosition:true}));
        MesaOperaciones.fitTable(shell,table);
        const body=table.createTBody();
        for(const r of data.filas){
          const tr=body.insertRow(),cells=columns.map(([label])=>{const td=tr.insertCell();td.dataset.label=label;return td;});
          const q={archivo_sha:r.archivo_sha,huella_xml:r.huella_xml,ordinal:r.ordinal};
          link(cells[0],originFolio(r.serie_xml,r.folio_xml),{...q,fuente_par:"xml"});
          cells[1].textContent=originDate(r.dia_xml);
          if(r.albaran!=null && Number(r.candidatos_cn)===1)link(cells[2],r.folio_ticket||"Ver ticket",{...q,fuente_par:"ticket"});
          else cells[2].textContent=r.folio_ticket||"Sin folio";
          cells[3].textContent=original(r.importe_xml);cells[4].textContent=original(r.importe_ticket_origen);
          cells[5].textContent=delta(r.diferencia_xml_menos_ticket);cells[6].textContent=states[r.estado]||r.estado;
        }
      }else add(host,"p","No hay pares para esta selección.");
      pager(host,offset,data.siguiente,"pagina_global","Páginas del cotejo");
    }
    async function detail(){
      const archive=params.get("archivo_sha"),xml=params.get("huella_xml"),ordinal=params.get("ordinal");
      if(!sha(archive)||!sha(xml)||!/^[1-9]\d{0,8}$/.test(ordinal))throw Error("Referencia de comparación incompleta.");
      waiting();
      const keys={archivo_sha:archive,huella_xml:xml};
      const group=await pull(path,{...keys,ordinal,severidad:"todos"});if(!active())return;
      if(!group.publicado){unavailable();return;}
      const r=group.filas.find(i=>i.archivo_sha===archive && i.huella_xml===xml && String(i.ordinal)===ordinal);
      if(!r)throw Error("El par seleccionado no figura en esta publicación.");
      host.replaceChildren();heading(host,"Factura "+originFolio(r.serie_xml,r.folio_xml)+" · "+(r.folio_ticket?"Ticket "+r.folio_ticket:"Sin folio de ticket"));
      add(host,"p",states[r.estado]||r.estado,"global-state");
      cards(host,[["En el XML para este ticket",originAmount(r.importe_xml,"MXN")],["Importe del ticket CN",original(r.importe_ticket_origen)],["Diferencia XML menos ticket",delta(r.diferencia_xml_menos_ticket)]]);
      const formula=add(host,"details",null,"global-calc");add(formula,"summary","Ver cálculo del XML para este ticket");
      facts(formula,[["Conceptos XML",ctx.num(r.conceptos)],["Importe de conceptos",original(r.importe_conceptos_xml)],["Descuentos",original(r.descuento_xml)],["Impuestos trasladados",original(r.traslados_xml)],["Impuestos retenidos",original(r.retenciones_xml)]]);
      add(formula,"p","Importe de conceptos − descuentos + trasladados − retenidos.","invoice-meta");
      const tabs=add(host,"nav",null,"global-tabs");tabs.setAttribute("aria-label","Fuentes del cotejo");
      const ticket=params.get("fuente_par")==="ticket",matched=r.albaran!=null && Number(r.candidatos_cn)===1;
      const invoice=link(tabs,"Factura global (XML)",{fuente_par:"xml",seccion_ticket:null,pagina_ticket:null});
      if(!ticket)invoice.setAttribute("aria-current","page");
      if(matched){
        const cn=link(tabs,"Ticket CN",{fuente_par:"ticket",seccion_ticket:null,pagina_ticket:null});if(ticket)cn.setAttribute("aria-current","page");
      }
      if(ticket && !matched){add(host,"p","No hay un ticket único para consultar.");return;}
      const source=add(host,"section",null,"global-source");source.setAttribute("aria-busy","true");
      add(source,"p","Consultando el documento…").setAttribute("role","status");
      if(!ticket){
        const fiscal=await pull("/historia/fuentes/comprobante",{...keys,seccion:"documentos"});if(!active())return;
        const doc=fiscal.resumen;
        if(doc?.archivo_sha!==archive||doc?.huella_xml!==xml)throw Error("El comprobante no coincide con la factura global.");
        source.replaceChildren();source.removeAttribute("aria-busy");add(source,"h3","Factura global del archivo");
        facts(source,[["Serie y folio",originFolio(doc.serie_xml,doc.folio_xml)],["Emisión",originDate(doc.emision_xml)],
          ["Total de la factura global",originAmount(doc.importe_xml,doc.moneda_xml)],["Folio de resumen RT",r.folio_rt]]);
        if(fiscal.xml_original_disponible===true){
          const b=button(source,"Descargar XML original",async()=>{
            b.disabled=true;message.textContent="Preparando el XML original…";
            try{await ctx.historyXml(archive,xml,active);if(active())message.textContent="Descarga iniciada.";}
            catch(err){if(active())message.textContent=err.message;}finally{if(active())b.disabled=false;}
          });const message=add(source,"p",null,"invoice-meta");message.setAttribute("role","status");
        }
      }else{
        const mode=params.get("seccion_ticket")==="cobros"?"cobros":"partidas",offset=page(params.get("pagina_ticket"));
        const data=await pull("/historia/fuentes/documento",{albaran:r.albaran,seccion:mode,offset});if(!active())return;
        if(String(data.resumen?.albaran)!==String(r.albaran))throw Error("El documento recibido no corresponde al ticket seleccionado.");
        source.replaceChildren();source.removeAttribute("aria-busy");add(source,"h3","Ticket de origen · "+(data.resumen.folio||r.folio_ticket));
        facts(source,[["Albarán",r.albaran],["Fecha",originDate(data.resumen.dia)],["Total del ticket",original(data.resumen.importe)],["Suma de partidas de origen",original(r.importe_partidas_origen)],["Suma de cobros de origen",original(r.importe_cobros_origen)]]);
        const views=add(source,"nav",null,"global-tabs");views.setAttribute("aria-label","Detalle del ticket");
        for(const [k,text] of [["partidas","Partidas"],["cobros","Cobros"]]){
          const a=link(views,text,{seccion_ticket:k,pagina_ticket:null});if(mode===k)a.setAttribute("aria-current","page");
        }
        if(!data.filas.length)add(source,"p","Sin "+mode+" en esta página.");
        const rows=add(source,"ul",null,"invoice-credit-docs");
        for(const line of data.filas){
          const li=add(rows,"li");
          if(mode==="partidas"){
            add(li,"strong",line.titulo|| (line.articulo==null?"Partida sin artículo de origen":"Artículo "+line.articulo));
            add(li,"span","Línea "+(line.linea??"—")+" · Unidades "+(line.cantidad??"—")+" · Importe "+original(line.importe));
          }else{
            add(li,"strong",line.forma||"Forma de pago sin registrar");add(li,"span","Asiento "+(line.asiento??"—")+" · Importe "+original(line.importe));
          }
        }
        pager(source,offset,data.siguiente,"pagina_ticket","Páginas del ticket");
      }
    }
    return (detailed?detail():listing()).catch(err=>{
      if(!active())return;
      host.replaceChildren();add(host,"h2",title);add(host,"p",err.message).setAttribute("role","alert");
      button(host,"Volver a consultar",()=>go({}));
    });
  }
  return {render,path,title};
})();
