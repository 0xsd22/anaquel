"use strict";

window.MesaGlobalDiaria=(()=>{
  const path="/facturacion/global/diario",monthPath="/facturacion/global/mes";
  const groups={todos:"Todos",candidatos:"Candidatos a global",individuales:"Con solicitud individual",globales:"En factura global",revisar:"Por revisar",devoluciones:"Devoluciones"};
  const labels={sin_solicitud:"Sin solicitud individual",solicitud_pendiente:"Solicitud individual pendiente",individual_preparado:"Factura individual preparada",
    individual_timbrado:"Factura individual timbrada",global_preparada:"Global preparada",global_timbrada:"Global timbrada",global_por_verificar:"Global por verificar",por_verificar:"Comprobante por verificar",cancelado:"Comprobante cancelado"};
  const cols=[["Hora","fecha"],["Folio","folio"],["Clasificación","grupo"],["Importe MXN","total"]];
  const fmtDay=new Intl.DateTimeFormat("es-MX",{dateStyle:"long",timeZone:"UTC"});
  function render(ctx,base,{add,button,facts,date}){
    const p=ctx.params,initial=new Intl.DateTimeFormat("en-CA",{year:"numeric",month:"2-digit",day:"2-digit",timeZone:"America/Mexico_City"}).formatToParts(new Date());
    const parts=Object.fromEntries(initial.map(i=>[i.type,i.value]));
    const today=[parts.year,parts.month,parts.day].join("-");
    const day=p.get("dia")||today,group=Object.hasOwn(groups,p.get("grupo"))?p.get("grupo"):"todos";
    const offset=Math.max(0,Number.parseInt(p.get("offset"),10)||0),active=()=>ctx.active()&&base.isConnected;
    const order=cols.some(c=>c[1]===p.get("orden"))?p.get("orden"):"fecha",dir=p.get("direccion")==="desc"?"desc":"asc";
    const query={dia:day,grupo:group,orden:order,direccion:dir};
    const listParams={vista:"global-diaria",...query,...(offset?{offset}:{})};
    function anchor(el,text,params,cls="invoice-link"){
      const a=add(el,"a",text,cls);a.href="/app/facturacion?"+new URLSearchParams(params);return a;
    }
    function displayDay(value){return fmtDay.format(new Date(value+"T12:00:00Z"));}
    function dayParams(value){return {vista:"global-diaria",dia:value,grupo:group,orden:order,direccion:dir};}
    function docParams(tipo,folio){return {...listParams,fuente_diaria:tipo,folio_diario:folio};}
    function resultLink(el,text,changes){return anchor(el,text,{...listParams,...changes});}
    const host=add(base,"section",null,"mesa-card invoice-globals invoice-daily");host.id="daily-global";
    add(host,"h2","Revisión global diaria");
    const status=add(host,"p","Consultando la caja…","invoice-message");status.setAttribute("role","status");
    async function source(){
      const refund=p.get("fuente_diaria")==="devolucion",id=p.get("folio_diario");
      if(p.has("volver_ensayo"))anchor(host,"Volver a la factura de prueba",{...listParams,global_ensayo:p.get("volver_ensayo")});
      else anchor(host,"Volver a la revisión del día",listParams);
      const row=await ctx.api(refund?"/informes/fuentes/devolucion?"+new URLSearchParams({id}):"/ventas/"+encodeURIComponent(id));
      if(!active())return;
      if(row.id!==id)throw Error("El documento no corresponde al folio seleccionado.");
      status.textContent="";
      add(host,"h3",(refund?"Devolución ":"Ticket ")+id).id="daily-source-title";
      facts(host,[["Fecha",date(row.at)],["Turno",row.shift],[refund?"Importe devuelto":"Importe cobrado",ctx.money(refund?-row.amount:row.total)]]);
      if(!refund && row.efectivo_recibido!=null)facts(host,AnaquelTicketBarcode.cashDetails(row,ctx.money));
      if(refund){
        facts(host,[["Producto",row.title||row.code],["Unidades devueltas",ctx.num(row.quantity)],["Motivo",row.reason]]);
        anchor(host,"Ver ticket de origen",docParams("venta",row.sale));
      }else{
        add(host,"h3","Partidas del ticket");
        const list=add(host,"ul",null,"daily-lines");
        for(const line of row.lines){
          const li=add(list,"li");add(li,"strong",line.title||line.code);
          add(li,"span",line.code+" · "+ctx.num(line.quantity)+" × "+ctx.money(line.price)+" = "+ctx.money(line.quantity*line.price));
        }
      }
      add(host,"h3",refund?"Medios de reembolso":"Medios de pago");
      facts(host,row.payments.map(v=>[v.method==="efectivo"?"Efectivo":v.tarjeta_tipo==="debito"?"Tarjeta de débito":v.tarjeta_tipo==="credito"?"Tarjeta de crédito":"Tarjeta",ctx.money(refund?-v.amount:v.amount)]));
    }
    function monthPanel(data){
      const month=add(host,"details",null,"daily-month global-calc");add(month,"summary","Ver días del mes");
      const form=add(month,"form",null,"invoice-filters");
      const input=add(add(form,"label","Mes de actividad"),"input");input.type="month";input.id="daily-month-input";input.required=true;input.value=day.slice(0,7);
      add(form,"button","Consultar mes","mesa-button").type="submit";
      const result=add(month,"section"),jump=add(host,"div",null,"invoice-actions");
      let version=0,loaded="";
      async function load(value){
        const stamp=++version;loaded=value;result.replaceChildren();result.setAttribute("aria-busy","true");
        try{
          const response=await ctx.api(monthPath+"?"+new URLSearchParams({mes:value}));
          if(!active()||stamp!==version)return;
          if(response.mes!==value)throw Error("El resumen no corresponde al mes seleccionado.");
          result.setAttribute("aria-busy","false");jump.replaceChildren();
          if(!data.resumen.todos.documentos && response.ultimo_dia_con_actividad && response.ultimo_dia_con_actividad!==day)
            anchor(jump,"Ir al último día con actividad · "+displayDay(response.ultimo_dia_con_actividad),dayParams(response.ultimo_dia_con_actividad)).id="daily-last";
          const totals=response.totales;
          if(!response.dias.length){add(result,"p","Sin ventas ni devoluciones en este mes.");return;}
          add(result,"p",ctx.num(totals.ventas)+" ventas · "+ctx.num(totals.devoluciones)+" devoluciones · "+ctx.money(totals.neto_centavos)+" netos en el mes.");
          const ul=add(result,"ul",null,"daily-lines");
          for(const row of response.dias){
            const li=add(ul,"li");anchor(li,displayDay(row.dia),dayParams(row.dia));
            add(li,"span",ctx.num(row.ventas)+" ventas · "+ctx.num(row.devoluciones)+" devoluciones · "+ctx.money(row.neto_centavos)+" netos");
          }
        }catch(error){if(active()&&stamp===version){loaded="";result.setAttribute("aria-busy","false");add(result,"p",error.message).setAttribute("role","alert");}}
      }
      month.ontoggle=()=>{if(month.open && !loaded)load(input.value);};
      form.onsubmit=e=>{e.preventDefault();if(form.reportValidity())load(input.value);};
      if(!data.resumen.todos.documentos)load(input.value);
    }
    function navDates(){
      const nav=add(host,"form",null,"invoice-filters daily-date");
      const choose=add(add(nav,"label","Día de caja"),"input");choose.type="date";choose.required=true;choose.value=day;choose.id="daily-day";
      add(nav,"button","Consultar día","mesa-button").type="submit";
      nav.onsubmit=e=>{e.preventDefault();if(nav.reportValidity())ctx.go("facturacion",dayParams(choose.value));};
      for(const [label,step] of [["Día anterior",-1],["Día siguiente",1]]){
        const d=new Date(day+"T12:00:00Z");if(Number.isNaN(+d))continue;
        d.setUTCDate(d.getUTCDate()+step);anchor(nav,label,dayParams(d.toISOString().slice(0,10)));
      }
      if(day!==today)anchor(nav,"Hoy",dayParams(today));
    }
    async function listing(){
      navDates();
      const data=await ctx.api(path+"?"+new URLSearchParams({...query,offset}));
      if(!active())return;
      if(data.dia!==day || data.grupo!==group)throw Error("La revisión recibida corresponde a otra selección.");
      status.textContent="";
      add(host,"p",displayDay(day)+" · MXN"+(data.calculado_en?" · Actualizado "+date(data.calculado_en):""),"invoice-meta");
      add(host,"p","Los candidatos son tickets conciliados de turnos cerrados, sin solicitud individual ni devolución. Vuelve a consultar el día para incorporar cambios.","daily-basis");
      const cards=add(host,"nav",null,"daily-cards");cards.setAttribute("aria-label","Documentos por clasificación");
      for(const k of ["candidatos","individuales","revisar","devoluciones",...(data.resumen.globales?.documentos || group==="globales"?["globales"]:[])]){
        const r=data.resumen[k],a=resultLink(cards,"",{grupo:k,offset:0});a.dataset.dailyGroup=k;
        add(a,"span",groups[k]);add(a,"strong",ctx.money(r.importe_centavos));
        add(a,"small",ctx.num(r.documentos)+(k==="devoluciones"?(r.documentos===1?" devolución":" devoluciones"):(r.documentos===1?" ticket":" tickets")));
        if(k===group)a.setAttribute("aria-current","true");
      }
      const recon=data.conciliacion;
      const check=recon.cuadra?"Cobros conciliados":recon.documentos_con_diferencia===1?"1 documento con diferencia":ctx.num(recon.documentos_con_diferencia)+" documentos con diferencia";
      const sum=add(host,"details",null,"global-calc daily-reconciliation");add(sum,"summary","Neto de caja "+ctx.money(recon.neto_centavos)+" · "+check);
      facts(sum,[["Ventas",ctx.money(recon.ventas_centavos)],["Devoluciones",ctx.money(recon.devoluciones_centavos)],["Cobros menos reembolsos",ctx.money(recon.pagos_centavos)],["Cobros menos neto de caja",ctx.money(recon.diferencia_centavos)]]);
      const totals=data.resumen.todos;
      facts(sum,[["Efectivo",ctx.money(totals.efectivo_centavos)],["Débito",ctx.money(totals.debito_centavos)],["Crédito",ctx.money(totals.credito_centavos)],["Tarjeta sin especificar",ctx.money(totals.tarjeta_sin_tipo_centavos)]]);
      const batch=MesaGlobalEnsayo.mount(ctx,host,{day,group,candidates:data.resumen.candidatos.documentos,listParams,active,add,button,anchor,date,facts,docParams});
      const selection=add(host,"div",null,"daily-selection");
      const top=add(selection,"div",null,"daily-table-title");
      add(top,"h3",group==="todos"?"Ventas y devoluciones del día":groups[group]);
      if(group!=="todos")resultLink(top,"Ver todos",{grupo:"todos",offset:0});
      if(data.resumen[group].documentos){
        const csv=button(top,"Exportar CSV",async()=>{
          csv.disabled=true;status.textContent="";
          try{await ctx.csv(path+".csv?"+new URLSearchParams(query),"anaquel-revision-global-"+day+".csv",active);}
          catch(err){if(active())status.textContent=err.message;}finally{if(active())csv.disabled=false;}
        });csv.id="daily-csv";
      }
      if(data.filas.length){
        const shell=add(selection,"div",null,"mo-gridtable"),table=add(shell,"table",null,"invoice-list daily-rows");
        const head=table.createTHead().insertRow();cols.forEach(([label])=>{add(head,"th",label).scope="col";});
        MesaOrden.headers(table,cols.map(([,k])=>k),{key:order,dir},(key,direction)=>ctx.go("facturacion",{...listParams,orden:key,direccion:direction,offset:0},{keepPosition:true}));
        MesaOperaciones.fitTable(shell,table);const tbody=table.createTBody();
        for(const r of data.filas){
          const tr=tbody.insertRow(),cells=cols.map(([label])=>{const td=tr.insertCell();td.dataset.label=label;return td;});
          const t=add(cells[0],"time",new Intl.DateTimeFormat("es-MX",{hour:"2-digit",minute:"2-digit",timeZone:data.zona_horaria}).format(new Date(r.fecha)));t.dateTime=r.fecha;
          anchor(cells[1],r.folio,docParams(r.tipo,r.folio)).setAttribute("aria-label",(r.tipo==="devolucion"?"Abrir devolución ":"Abrir ticket ")+r.folio);
          batch.offer(cells[1],r);
          if(r.tipo==="devolucion")anchor(cells[1],"Ticket de origen",docParams("venta",r.venta));
          add(cells[2],"strong",groups[r.grupo]);
          if(r.grupo!=="candidatos" && labels[r.estado_fiscal] && r.estado_fiscal!=="sin_solicitud" && !r.motivos.includes(r.estado_fiscal))add(cells[2],"small",labels[r.estado_fiscal]);
          for(const reason of r.motivos_texto||r.motivos||[])add(cells[2],"small",reason);
          if(r.devoluciones_relacionadas && r.tipo==="venta")add(cells[2],"small","Devoluciones asociadas: "+ctx.num(r.devoluciones_relacionadas));
          if(r.global_id)anchor(cells[2],"Ver factura global de prueba",{...listParams,global_ensayo:r.global_id});
          if(r.solicitud){
            const request={...listParams,solicitud:r.solicitud,volver_global:day};delete request.vista;
            anchor(cells[2],"Ver solicitud individual",request);
          }
          cells[3].textContent=ctx.money(r.total_centavos);
        }
      }else add(selection,"p",!totals.documentos?"Sin ventas ni devoluciones registradas en este día.":"Sin documentos en esta selección.").id="daily-empty";
      if(offset || data.siguiente){
        const nav=add(selection,"nav",null,"invoice-actions");nav.setAttribute("aria-label","Páginas del día");
        if(offset)resultLink(nav,"Anterior",{offset:Math.max(0,offset-50)});
        add(nav,"span","Página "+(Math.floor(offset/50)+1));
        if(data.siguiente!=null)resultLink(nav,"Siguiente",{offset:data.siguiente});
      }
      monthPanel(data);
      if(ctx.member.historia_migrada){
        const slot=add(host,"div");
        ctx.api("/historia").then(meta=>{if(active() && meta.facturas_globales)anchor(slot,"Consultar facturas globales del archivo",{vista:"facturas-globales"});}).catch(()=>{});
      }
    }
    const globalId=p.get("global_ensayo");
    const run=globalId?()=>MesaGlobalEnsayo.detail(ctx,host,globalId,{day,listParams,active,add,button,anchor,date,facts,status,docParams}):p.has("folio_diario")?source:listing;
    return run().catch(error=>{
      if(!active())return;status.textContent=error.message;
      button(host,"Volver a consultar",()=>ctx.go("facturacion",Object.fromEntries(p)));
    });
  }
  return {render};
})();
