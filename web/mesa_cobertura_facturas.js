"use strict";

window.MesaCoberturaFacturas=(()=>{
  const path="/historia/cobertura-facturas",pageSize=50;
  const states={pendientes:"Pendientes de conciliar",sin_xml:"Sin XML",por_revisar:"Coincidencia por revisar",verificada:"XML verificado",todas:"Todas"};
  const columns=[["Serie y folio","folio"],["Fecha","fecha"],["Importe (MXN)","importe_origen"],["UUID de origen","uuid_origen"],["Estado del XML","estado"]];
  const date=new Intl.DateTimeFormat("es-MX",{dateStyle:"medium",timeZone:"UTC"});
  function day(value){
    const iso=String(value||"").slice(0,10);
    return /^\d{4}-\d{2}-\d{2}$/.test(iso)?date.format(new Date(iso+"T12:00:00Z")):"Sin fecha";
  }
  const reasons={moneda_importe_difieren:"Diferencia de moneda o importe",serie_folio_difieren:"Diferencia de serie o folio",
    uuid_repetido_en_xml:"UUID repetido en los XML",uuid_ausente_en_geslib:"El UUID falta en el archivo contable",
    uuid_repetido_en_geslib:"UUID repetido en el archivo contable",firma_sin_confirmar:"Firma pendiente de confirmar",
    cabecera_factura_ausente:"Falta la cabecera de la factura",xml_sin_timbre_valido:"XML sin timbre válido",
    uuid_serie_folio_importe:"El XML coincide con una factura por UUID, serie, folio e importe"};
  const matches={uuid_y_serie_folio:"UUID, serie y folio",solo_uuid:"Solo el UUID",solo_serie_folio:"Solo la serie y el folio"};

  function showCandidates(ctx,panel,row,{add,button,originFolio,originAmount}){
    const dialog=add(panel,"dialog",null,"invoice-dialog coverage-candidates");dialog.setAttribute("aria-labelledby","candidate-title");
    add(dialog,"h2","Coincidencias de "+originFolio(row.serie,row.folio)).id="candidate-title";
    add(dialog,"p","Factura de origen "+row.factura+" · "+originAmount(row.importe_origen,"MXN"),"invoice-meta");
    const body=add(dialog,"div"),status=add(dialog,"p",null,"invoice-message");status.setAttribute("role","status");
    const pager=add(dialog,"nav",null,"invoice-actions");pager.setAttribute("aria-label","Páginas de coincidencias");
    const close=button(dialog,"Cerrar",()=>dialog.close());
    dialog.onclose=()=>dialog.remove();
    dialog.showModal();close.focus();
    const active=()=>ctx.active()&&dialog.isConnected&&dialog.open;
    async function load(offset){
      body.replaceChildren();pager.replaceChildren();status.textContent="Consultando coincidencias…";
      try{
        const params=new URLSearchParams({factura:row.factura,offset});
        const data=await ctx.api(path+"/candidatos?"+params);
        if(!active())return;
        if(String(data.factura)!==String(row.factura))throw Error("La consulta devolvió otra factura.");
        status.textContent=data.filas.length?"":"Sin XML candidatos en esta página.";
        const list=add(body,"ul",null,"coverage-matches");
        for(const c of data.filas){
          const item=add(list,"li");
          add(item,"h3","XML "+originFolio(c.serie_xml,c.folio_xml));
          const facts=add(item,"dl",null,"invoice-facts");
          for(const [label,value] of [["Importe XML",originAmount(c.importe_xml,c.moneda_xml)],["Coincide en",matches[c.procedencia]||"Por confirmar"],["Resultado",reasons[c.resultado]||"Pendiente de revisión"]]){
            add(facts,"dt",label);add(facts,"dd",value);
          }
        }
        if(offset>0)button(pager,"Anterior",()=>load(Math.max(0,offset-pageSize)));
        if(data.total>pageSize)add(pager,"span",ctx.num(offset+1)+"–"+ctx.num(offset+data.filas.length)+" de "+ctx.num(data.total));
        if(offset+pageSize<data.total)button(pager,"Siguiente",()=>load(offset+pageSize));
      }catch(error){if(active()){status.textContent=error.message;button(pager,"Volver a consultar",()=>load(offset));}}
    }
    load(0);
  }
  async function render(ctx,base,{add,button,originFolio,originAmount}){
    const args=ctx.params,active=()=>ctx.active()&&base.isConnected;
    const back=add(base,"a","Volver a Facturación","invoice-link");back.href="/app/facturacion";
    const panel=add(base,"section",null,"mesa-card invoice-globals coverage-panel");panel.id="invoice-coverage";
    add(panel,"h2","Facturas históricas y XML");
    const msg=add(panel,"p","Consultando facturas…","invoice-meta");msg.setAttribute("role","status");
    if(!ctx.member.historia_migrada){msg.textContent="Archivo histórico no disponible para esta cuenta.";return;}
    const selected=Object.hasOwn(states,args.get("estado"))?args.get("estado"):"pendientes";
    const filters={estado:selected};
    for(const field of ["q","desde","hasta"])if(args.get(field))filters[field]=args.get(field);
    const sort={key:columns.some(([,key])=>key===args.get("ordenar"))?args.get("ordenar"):"fecha",dir:args.get("direccion")==="asc"?"asc":"desc"};
    Object.assign(filters,MesaOrden.params(sort));
    const pageOffset=Number(args.get("offset"));
    const offset=Number.isSafeInteger(pageOffset)&&pageOffset>=0&&pageOffset<=2147483647?pageOffset:0;
    const go=(changes,keepPosition=false)=>{
      const next={vista:"cobertura-facturas",...filters,...changes};
      for(const key of Object.keys(next))if(next[key]==null || next[key]==="")delete next[key];
      return ctx.go("facturacion",next,{keepPosition});
    };
    let data;
    try{data=await ctx.api(path+"?"+new URLSearchParams({...filters,offset,limit:pageSize}));}
    catch(error){
      if(active()){msg.textContent=error.message;button(panel,"Volver a consultar",()=>go({offset}));}return;
    }
    if(!active())return;
    if(!data.disponible){msg.textContent="La conciliación de facturas aún no está publicada.";return;}
    msg.textContent="Corte del "+day(data.corte);
    const cards=add(panel,"dl",null,"global-cards");
    for(const [key,label] of [["total","Facturas al corte"],["sin_xml","Sin XML"],["por_revisar","Por revisar"],["verificada","Con XML verificado"]]){
      const card=add(cards,"div");add(card,"dt",label);add(card,"dd",ctx.num(data.totales[key]));
    }
    const form=add(panel,"form",null,"global-filter coverage-filters");
    const search=add(add(form,"label","Serie, folio, UUID o número de origen"),"input");
    Object.assign(search,{name:"q",type:"search",maxLength:100,autocomplete:"off",value:filters.q||""});
    const status=add(add(form,"label","Estado"),"select");status.name="estado";
    for(const [key,label] of Object.entries(states))add(status,"option",label).value=key;
    status.value=selected;
    const dates={};
    for(const [key,label] of [["desde","Desde"],["hasta","Hasta"]]){
      const input=add(add(form,"label",label),"input");Object.assign(input,{name:key,type:"date",value:filters[key]||""});
      dates[key]=input;
    }
    function dateRange(){dates.hasta.min=dates.desde.value;dates.desde.max=dates.hasta.value;}
    dates.desde.onchange=dates.hasta.onchange=dateRange;dateRange();
    add(form,"button","Buscar","mesa-button primary").type="submit";
    const clear=add(form,"a","Limpiar","invoice-link");clear.href="/app/facturacion?vista=cobertura-facturas";
    form.onsubmit=e=>{e.preventDefault();go({estado:status.value,q:search.value.trim(),desde:dates.desde.value,hasta:dates.hasta.value});};
    status.onchange=()=>form.requestSubmit();
    const actions=add(panel,"div",null,"invoice-actions coverage-actions");
    add(actions,"strong",ctx.num(data.total_filtrado)+(data.total_filtrado===1?" factura":" facturas"));
    const feedback=add(actions,"span",null,"invoice-meta");feedback.setAttribute("role","status");
    if(data.total_filtrado){
      const csv=button(actions,"Exportar CSV",async()=>{
        csv.disabled=true;feedback.textContent="Preparando CSV…";
        try{await ctx.csv(path+".csv?"+new URLSearchParams(filters),"facturas-historicas.csv",active);if(active())feedback.textContent="Descarga iniciada.";}
        catch(error){if(active())feedback.textContent=error.message;}finally{if(active())csv.disabled=false;}
      });
    }
    if(data.filas.length){
      const shell=add(panel,"div",null,"mo-gridtable");const table=add(shell,"table",null,"invoice-list coverage-table");
      table.setAttribute("aria-label","Facturas históricas");
      const head=table.createTHead().insertRow();
      columns.forEach(([label])=>{add(head,"th",label).scope="col";});
      MesaOrden.headers(table,columns.map(([,key])=>key),sort,(key,dir)=>go({ordenar:key,direccion:dir},true));
      MesaOperaciones.fitTable(shell,table);
      const body=table.createTBody();
      for(const r of data.filas){
        const tr=body.insertRow(),cells=columns.map(([label])=>{const td=tr.insertCell();td.dataset.label=label;return td;});
        add(cells[0],"strong",originFolio(r.serie,r.folio));add(cells[0],"small","Origen "+r.factura);
        cells[1].textContent=day(r.fecha);cells[2].textContent=originAmount(r.importe_origen);cells[3].textContent=r.uuid_origen||"Sin UUID registrado";
        add(cells[4],"strong",states[r.estado]||"Sin clasificar");
        if(r.estado==="por_revisar"){
          const caption=r.xml_candidatos===1?"Revisar coincidencia":"Revisar "+ctx.num(r.xml_candidatos)+" coincidencias";
          button(cells[4],caption,()=>showCandidates(ctx,panel,r,{add,button,originFolio,originAmount}),"mo-link");
        }
        if(r.estado==="verificada" && data.xml_original_disponible===true && [data.archivo_sha,r.huella_verificada].every(v=>/^[a-f0-9]{64}$/.test(v))){
          const notice=add(cells[4],"small");notice.setAttribute("role","status");
          const download=button(cells[4],"Descargar XML",async()=>{
            download.disabled=true;notice.textContent="Preparando XML…";
            try{await ctx.historyXml(data.archivo_sha,r.huella_verificada,active);if(active())notice.textContent="Descarga iniciada.";}
            catch(error){if(active())notice.textContent=error.message;}finally{if(active())download.disabled=false;}
          },"mo-link");
          download.setAttribute("aria-label","Descargar XML de "+originFolio(r.serie,r.folio));
        }
      }
    }else add(panel,"p","No hay facturas en esta selección.");
    if(offset>0 || data.total_filtrado>pageSize){
      const pager=add(panel,"nav",null,"invoice-actions");pager.setAttribute("aria-label","Páginas de facturas históricas");
      if(offset>0)button(pager,"Anterior",()=>go({offset:Math.max(0,offset-pageSize)}));
      if(data.filas.length)add(pager,"span",ctx.num(offset+1)+"–"+ctx.num(offset+data.filas.length)+" de "+ctx.num(data.total_filtrado));
      if(offset+pageSize<data.total_filtrado)button(pager,"Siguiente",()=>go({offset:offset+pageSize}));
    }
  }
  return {render};
})();
