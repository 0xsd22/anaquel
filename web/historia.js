"use strict";
const archivePeriod=(()=>{
  const daily={ventas:["documentos","positivos","negativos","neto"],pagos:["partidas","entradas","salidas","neto"]};
  function addDays(s,n){const d=new Date(s+"T12:00:00Z");d.setUTCDate(d.getUTCDate()+n);return d.toISOString().slice(0,10);}
  function units(v){
    const m=String(v).match(/^([+-]?)(\d+)(?:\.(\d+))?$/);
    if(!m || (m[3]||"").slice(4).replace(/0/g,""))throw Error("El archivo contiene un importe con precisión inesperada.");
    return (m[1]==="-"?-1n:1n)*(BigInt(m[2])*10000n+BigInt((m[3]||"").slice(0,4).padEnd(4,"0")));
  }
  function exact(v){
    const n=v<0n?-v:v;return (v<0n?"-":"")+(n/10000n)+"."+String(n%10000n).padStart(4,"0");
  }
  async function pages(mode,from,to,alive,preview){
    if(!daily[mode] || !from || !to || from>to)throw Error("Revise las fechas del período.");
    const all=[];
    for(let end=to;end>=from;){
      const start=[from,addDays(end,-364)].sort().pop();
      for(let offset=0;;offset+=50){
        if(!alive())throw Error("La consulta cambió.");
        const page=await request("historia/"+mode+"?"+new URLSearchParams({desde:start,hasta:end,offset:String(offset)}));
        if(!alive())throw Error("La consulta cambió.");
        if(!Array.isArray(page.filas) || page.filas.length>50 || (page.siguiente && page.filas.length!==50) ||
           page.filas.some(r=>r.dia<start || r.dia>end))throw Error("Se recibió una página incompleta del archivo.");
        all.push(...page.filas);
        if(preview && all.length>=50){preview(all.slice(0,50));preview=null;}
        if(!page.siguiente)break;
      }
      end=addDays(start,-1);
    }
    return all;
  }
  function summarize(mode,from,to,rows){
    const keys=daily[mode],[count,...money]=keys;
    function totals(list){
      const sum=Object.fromEntries(keys.map(k=>[k,0n]));
      for(const row of list){sum[count]+=BigInt(row[count]);for(const k of money)sum[k]+=units(row[k]);}
      return Object.fromEntries(keys.map(k=>[k,k===count?Number(sum[k]):exact(sum[k])]));
    }
    const result={desde:from,hasta:to,grupos:rows.length,totales:totals(rows)};
    if(mode==="pagos"){
      const groups=new Set(["Con documento","Sin documento",...rows.map(r=>r.vinculo)]);
      result.por_vinculo=Array.from(groups,vinculo=>({vinculo,...totals(rows.filter(r=>r.vinculo===vinculo))}));
    }
    return result;
  }
  return {pages,summarize,units,exact,addDays};
})();


window.historicalReports=(()=>{
  const labels={
    resultado:"Resultado de la conciliación",archivos:"Archivos XML",dia:"Fecha",tipo:"Tipo de documento",documentos:"Documentos",positivos:"Importes positivos",negativos:"Importes negativos",neto:"Neto",
    forma:"Forma de pago",vinculo:"Vínculo del asiento",partidas:"Partidas",entradas:"Positivos de origen",salidas:"Negativos de origen",
    folio:"Folio de origen",albaran:"Albarán de origen",motivo:"Revisión",documento:"Importe de documento",cobrado:"Cobro asociado",diferencia:"Diferencia",
    pedido:"Pedido de origen",articulo:"Artículo de origen",solicitadas:"Solicitadas",recibidas:"Recibidas",pendientes:"Pendientes",
    archivo_sha:"Huella SHA-256 del archivo",huella_xml:"Huella SHA-256 del XML",emision_xml:"Emisión del XML",serie_xml:"Serie XML",folio_xml:"Folio XML",moneda_xml:"Moneda XML",importe_xml:"Total XML",tipo_xml:"Tipo de comprobante",candidatos:"Facturas para cotejar",documentos_verificados:"Documentos verificados",
    estado_factura:"Vínculo con la factura",factura:"Factura de origen",fecha_origen:"Fecha de factura",serie_origen:"Serie de factura",folio_origen:"Folio de factura",tipo_origen:"Tipo de factura",importe_origen:"Importe de factura (MXN)",procedencia:"Coincidencia de identificadores",cotejo_importe:"Comparación de importes",tipo_vinculo:"Relación con el documento",
    turno_origen:"Turno de origen",puesto_origen:"Puesto de caja de origen",tipo_movimiento_origen:"Tipo de movimiento de origen",
    concepto_origen:"Concepto de origen",denominacion_origen:"Denominación de origen",apertura_turno_origen:"Apertura del turno",cierre_turno_origen:"Cierre del turno",
    asiento:"Asiento",partida:"Partida de cobro",linea:"Línea",titulo:"Título",cantidad:"Cantidad",costo_medio_origen:"Costo medio unitario de origen",precio:"Precio de origen",descuento:"Descuento de origen",importe:"Importe de origen",importe_asiento:"Importe del asiento",proveedor:"Código de proveedor",lotes:"Lotes",abiertos:"Lotes con saldo",cargadas:"Cargadas",devueltas:"Devueltas"
  };
  const amounts=new Set(["positivos","negativos","neto","entradas","salidas","documento","cobrado","diferencia","importe","precio","costo_medio_origen","importe_asiento","importe_xml","importe_origen"]);
  const fiscalLabels={uuid_serie_folio_importe:"Factura vinculada por UUID, serie, folio e importe",xml_sin_timbre_valido:"Archivo sin timbre válido",moneda_importe_difieren:"Diferencia de moneda o importe",serie_folio_difieren:"Diferencia de serie o folio",uuid_repetido_en_xml:"UUID repetido en el archivo XML",uuid_ausente_en_geslib:"UUID ausente en el archivo contable",uuid_repetido_en_geslib:"UUID repetido en el archivo contable",firma_sin_confirmar:"Firma pendiente de confirmación",cabecera_factura_ausente:"Falta la cabecera de la factura"};
  const fiscalFields={
    index:["emision_xml","serie_xml","folio_xml","tipo_xml","moneda_xml","importe_xml","candidatos","documentos_verificados"],
    refs:["archivo_sha","huella_xml"],
    candidates:["estado_factura","factura","serie_origen","folio_origen","fecha_origen","importe_xml","moneda_xml","importe_origen","cotejo_importe","procedencia","tipo_origen"],
    documents:["albaran","folio","tipo","dia","importe","tipo_vinculo"]
  };
  const fieldNames={procedencia:{uuid_y_serie_folio:"UUID, serie y folio",solo_uuid:"Sólo UUID",solo_serie_folio:"Sólo serie y folio"},
    tipo_vinculo:{documento_resumen:"Documento de resumen",documento_facturado:"Documento facturado"},tipo_xml:{I:"Ingreso",E:"Egreso",P:"Pago",N:"Nómina",T:"Traslado"}};
  const codes=new Set(["tipo","forma","vinculo","folio","albaran","motivo","pedido","articulo","proveedor","asiento","linea","partida","titulo"]);
  const nums=new Intl.NumberFormat("es-MX");
  const decimals=new Intl.NumberFormat("es-MX",{minimumFractionDigits:2,maximumFractionDigits:4});
  const days=new Intl.DateTimeFormat("es-MX",{day:"numeric",month:"short",year:"numeric",timeZone:"UTC"});
  const dateText=s=>days.format(new Date(s+"T12:00:00Z"));
  const views=new Map();
  let info=null,view=null,revision=0,shown=[],requestedDay=null,originalAvailable=false;
  const isDated=mode=>["ventas","pagos","excepciones"].includes(mode);
  const periodView=()=>info && !view?.kind && ["ventas","pagos"].includes(view?.mode);
  const range=()=>new URLSearchParams({desde:view.from,hasta:view.to});
  const inHistory=()=>actor && activePanel==="history" && location.pathname==="/gestion" && !el("managementPage").hidden && !el("history").hidden;
  function clear(){
    revision++;info=null;view=null;shown=[];requestedDay=null;originalAvailable=false;views.clear();
    for(const id of ["historyRows","historyPeriod","historySummary","historyStatus","historyPage","historyFacts","historyDetailTitle","historyRefList","historyTotals"])el(id).replaceChildren();
    for(const id of ["historyDetail","historyPaging","historyExport","historySections","historyFiscalSections","historyXmlOriginal","historyFileRefs","historyAll","historyTotals"])el(id).hidden=true;
    el("historyFilters").hidden=false;
  }
  function controls(mode){
    for(const id of ["historyStartField","historyEndField"])el(id).hidden=!isDated(mode);
    for(const id of ["historyStart","historyEnd"])el(id).disabled=!isDated(mode);
    el("historyAll").hidden=!periodView();
    const b=info.balance;
    const message={
      ventas:"Cada fila suma los importes comerciales con su signo de origen. Los documentos de resumen se excluyen.",
      pagos:"Los importes conservan el signo del asiento. «Sin documento» indica que falta el albarán. El detalle muestra el concepto de caja cuando está documentado.",
      excepciones:"Documentos comerciales con partidas o cobros sin asociar, o con una diferencia entre documento y cobros. Una celda vacía indica que falta el dato de origen.",
      diferencias:"Documentos comerciales con una diferencia entre el importe del documento y sus cobros asociados. Incluye todo el período histórico.",
      fiscal:"Resultado de cotejar los archivos XML con las facturas históricas por UUID, serie, folio, moneda e importe.",
      pedidos:nums.format(b.pedidos)+" pedidos emitidos pendientes · "+nums.format(b.unidades_pedidas)+" unidades pendientes. El archivo también contiene "+nums.format(b.propuestas)+" propuestas de proveedor por "+nums.format(b.unidades_propuestas)+" unidades."
    };
    el("historySummary").textContent=message[mode];
  }
  function format(key,val){
    if(val==null)return "—";
    if(key==="dia" || key==="fecha_origen")return dateText(val);
    if(key==="apertura_turno_origen" || key==="cierre_turno_origen"){
      const parts=/^(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2}:\d{2})(?:\.\d+)?$/.exec(val);
      return parts?dateText(parts[1])+" · "+parts[2]:"—";
    }
    if(["turno_origen","puesto_origen","tipo_movimiento_origen","concepto_origen","denominacion_origen"].includes(key))return val;
    if(key==="emision_xml")return String(val).replace("T"," ");
    if(fieldNames[key])return fieldNames[key][val]||val;
    if(fiscalFields.refs.includes(key) || ["estado_factura","factura","serie_origen","folio_origen","tipo_origen","serie_xml","folio_xml","moneda_xml","cotejo_importe"].includes(key))return val;
    if(key==="resultado")return fiscalLabels[val]||val;
    if(["positivos","negativos","neto","entradas","salidas"].includes(key)){
      const parts=String(val).match(/^([+-]?)(\d+)(?:\.(\d+))?$/);
      return parts?parts[1]+nums.format(BigInt(parts[2]))+"."+(parts[3]||"").padEnd(4,"0"):String(val);
    }
    if(key==="importe_xml" || key==="importe_origen"){
      const parts=String(val).match(/^([+-]?)(\d+)(?:\.(\d+))?$/);
      return parts?parts[1]+nums.format(BigInt(parts[2]))+"."+(parts[3]||"").replace(/0+$/,"").padEnd(2,"0"):val;
    }
    if(amounts.has(key))return decimals.format(val);
    if(codes.has(key))return val;
    return nums.format(val);
  }
  function showPeriod(data){
    const panel=el("historyTotals"),sales=view.mode==="ventas";
    const heading=document.createElement("h3");heading.id="historyTotalsTitle";
    heading.textContent=(sales?"Ventas migradas":"Cobros migrados")+" del "+dateText(data.desde)+" al "+dateText(data.hasta);
    const cards=document.createElement("dl");cards.className="report-totals historical-totals";
    const fields=sales?["neto","positivos","negativos","documentos"]:["neto","entradas","salidas","partidas"];
    for(const key of fields){
      const item=document.createElement("div"),term=document.createElement("dt"),value=document.createElement("dd");
      term.textContent=key==="neto"?(sales?"Ventas netas":"Neto de origen"):labels[key];value.dataset.total=key;
      value.textContent=format(key,data.totales[key]);item.append(term,value);cards.append(item);
    }
    panel.dataset.groups=String(data.grupos);panel.replaceChildren(heading,cards);
    if(!sales && data.por_vinculo?.length){
      const detail=document.createElement("details"),summary=document.createElement("summary");
      summary.textContent="Cobros con y sin documento";detail.append(summary);
      const wrap=document.createElement("div"),grid=document.createElement("table"),head=grid.createTHead().insertRow(),body=grid.createTBody();
      wrap.className="table-scroll";const columns=["vinculo","partidas","entradas","salidas","neto"];
      for(const key of columns){const th=document.createElement("th");th.scope="col";th.textContent=key==="neto"?"Neto de origen":labels[key];head.append(th);}
      for(const row of data.por_vinculo){const tr=body.insertRow();for(const key of columns)tr.insertCell().textContent=format(key,row[key]);}
      wrap.append(MesaOrden.labelRows(grid));detail.append(wrap);panel.append(detail);
    }
    const count=document.createElement("p");count.className="report-zone";
    count.textContent=nums.format(data.grupos)+(data.grupos===1?" fila diaria en el período.":" filas diarias en el período.");
    panel.append(count);panel.hidden=false;
  }
  function summaryView(){
    return {mode:el("historyMode").value,from:el("historyStart").value,to:el("historyEnd").value,offset:0};
  }
  function remember(next,push){
    const id=crypto.randomUUID();
    views.set(id,next);
    history[push?"pushState":"replaceState"]({...history.state,anaquelHistory:id},"",location.href);
    view=next;
  }
  const titles={ventas:"Documentos de venta",pagos:"Partidas de cobro",documento:"Documento",asiento:"Asiento de cobro",fiscal:"Comprobantes del archivo",comprobante:"Comprobante XML"};
  function source(kind,params,label,accessible){
    const button=document.createElement("button");
    button.type="button";button.className="source-link";button.textContent=label;button.dataset.historySource=kind;
    button.setAttribute("aria-label",accessible||label);
    button.addEventListener("click",()=>{
      const parent=history.state.anaquelHistory;
      const next={kind,params,parent,offset:0};
      if(kind==="documento")next.section="partidas";
      if(kind==="comprobante")next.section="candidatos";
      remember(next,true);
      load(true);
    });
    return button;
  }
  function field(key,row,cell){
    const val=row[key];
    if(view.kind==="comprobante" && view.section==="candidatos" && (key==="factura" || key==="estado_factura")){
      cell.append(document.createTextNode(format(key,val)));
      const note=document.createElement("small");
      note.className="fiscal-origin";
      note.textContent=key==="estado_factura"?format("procedencia",row.procedencia):
        [[row.serie_origen,row.folio_origen].filter(Boolean).join(" "),row.fecha_origen?dateText(row.fecha_origen):null,row.tipo_origen].filter(Boolean).join(" · ");
      if(note.textContent)cell.append(note);
    } else if(info.fuentes && (key==="folio" || key==="albaran" && !row.folio) && val && row.albaran && view.kind!=="documento"){
      cell.append(source("documento",{albaran:row.albaran},String(val),"Ver documento "+val));
    } else if(info.fuentes && key==="asiento" && val && view.kind!=="asiento"){
      cell.append(source("asiento",{asiento:val},String(val),"Ver asiento "+val));
    } else if(key==="titulo" && val==null && row.articulo==null){cell.textContent="Partida sin artículo de origen";}
    else cell.textContent=format(key,val);
  }
  function table(rows){
    if(!rows.length)return;
    const grid=document.createElement("table"),head=grid.createTHead().insertRow(),body=grid.createTBody();
    const fiscalSummary=info.fuentes_fiscales && !view.kind && view.mode==="fiscal";
    const fiscalList=view.kind==="fiscal";
    const annotatedPayments=view.kind==="pagos" && view.params.vinculo==="Sin documento" && rows.some(r=>Object.hasOwn(r,"denominacion_origen"));
    let fields=fiscalList?fiscalFields.index:view.kind==="comprobante" && view.section==="candidatos"?["estado_factura","factura","importe_xml","moneda_xml","importe_origen","cotejo_importe"]:Object.keys(rows[0]);
    if(annotatedPayments){
      fields=["dia","asiento","partida","forma","denominacion_origen","albaran","folio","tipo","importe"].filter(key=>
        !["albaran","folio","tipo"].includes(key) || rows.some(row=>row[key]!=null));
    }
    const daily=info.fuentes && !view.kind && ["ventas","pagos"].includes(view.mode);
    for(const name of fields.map(k=>k==="neto" && view.mode==="pagos"?"Neto de origen":labels[k]||k).concat(daily||fiscalSummary||fiscalList?["Detalle"]:[])){
      const th=document.createElement("th");th.scope="col";th.textContent=name;head.append(th);
    }
    for(const row of rows){
      const line=body.insertRow();
      for(const key of fields)field(key,row,line.insertCell());
      if(fiscalSummary){
        line.insertCell().append(source("fiscal",{resultado:row.resultado},"Ver comprobantes","Ver comprobantes · "+format("resultado",row.resultado)));
      } else if(fiscalList){
        const ref=[row.serie_xml,row.folio_xml].filter(Boolean).join(" ")||row.huella_xml.slice(0,12);
        line.insertCell().append(source("comprobante",{archivo_sha:row.archivo_sha,huella_xml:row.huella_xml},"Abrir comprobante","Abrir comprobante "+ref));
      } else if(daily){
        const sales=view.mode==="ventas",text=sales?"Ver documentos":"Ver cobros";
        const params=sales?{dia:row.dia,tipo:row.tipo}:{dia:row.dia,forma:row.forma,vinculo:row.vinculo};
        line.insertCell().append(source(view.mode,params,text,[text,dateText(row.dia),sales?row.tipo:row.forma,sales?"":row.vinculo].filter(Boolean).join(" · ")));
      }
    }
    el("historyRows").append(MesaOrden.labelRows(grid));
  }
  function facts(record,list=el("historyFacts")){
    list.replaceChildren();
    for(const [key,value] of Object.entries(record)){
      const group=document.createElement("div"),dt=document.createElement("dt"),dd=document.createElement("dd");
      group.dataset.historyField=key;
      dt.textContent=key==="neto" && view.kind==="pagos"?"Neto de origen":labels[key]||key;field(key,record,dd);group.append(dt,dd);list.append(group);
    }
  }
  function project(row,fields){return Object.fromEntries(fields.map(k=>[k,row[k]??null]));}
  function amountMatch(xml,row){
    if(xml.moneda_xml!=="MXN")return "Comparar monedas";
    if(xml.importe_xml==null || row.importe_origen==null)return "Importe ausente";
    // Compare exact decimal strings, including source amounts for credit notes.
    const norm=v=>String(v).replace(/^0+(?=\d)/,"").replace(/(\.\d*?)0+$/,"$1").replace(/\.$/,"");
    return norm(xml.importe_xml)===norm(String(row.importe_origen).replace(/^[-+]/,""))?"Coincide en valor absoluto":"Importes distintos";
  }
  function fiscalRows(result){
    if(view.kind==="fiscal")return result.filas.map(r=>project(r,[...fiscalFields.index,"resultado",...fiscalFields.refs]));
    if(view.kind!=="comprobante")return result.filas;
    const xml=result.resumen;
    const ref=el("historyFileRefs");ref.hidden=false;
    originalAvailable=result.xml_original_disponible===true && xml.archivo_sha===view.params.archivo_sha && xml.huella_xml===view.params.huella_xml;
    if(canDownloadOriginal()){
      const button=el("historyXmlOriginal");button.disabled=false;button.hidden=false;
    }
    facts(project(xml,fiscalFields.refs),el("historyRefList"));
    el("historyDetailTitle").textContent="Comprobante XML · "+([xml.serie_xml,xml.folio_xml].filter(Boolean).join(" ")||xml.huella_xml.slice(0,12));
    facts(project(xml,["resultado",...fiscalFields.index]));
    if(view.section==="documentos"){
      el("historySummary").textContent="Documentos comerciales con vínculo verificado en el archivo.";
      return result.filas.map(r=>project(r,fiscalFields.documents));
    }
    el("historySummary").textContent="El cotejo compara el total XML en MXN con el valor absoluto de la factura. El importe de origen conserva su signo.";
    return result.filas.map(row=>project({...row,
      estado_factura:xml.resultado==="uuid_serie_folio_importe" && row.procedencia==="uuid_y_serie_folio"?"Factura vinculada":"Candidata por verificar",
      importe_xml:xml.importe_xml,moneda_xml:xml.moneda_xml,serie_xml:xml.serie_xml,folio_xml:xml.folio_xml,archivo_sha:xml.archivo_sha,huella_xml:xml.huella_xml,
      cotejo_importe:amountMatch(xml,row)},[...fiscalFields.candidates,"serie_xml","folio_xml",...fiscalFields.refs]));
  }
  async function load(focus=false){
    if(!view || !info || !inHistory())return;
    const task=++revision,detail=!!view.kind;
    shown=[];el("historyExport").hidden=true;el("historyExport").disabled=false;el("historyPaging").hidden=true;
    el("historyTotals").replaceChildren();el("historyTotals").hidden=true;
    el("historyRows").replaceChildren();el("historyFacts").replaceChildren();el("historyRefList").replaceChildren();
    originalAvailable=false;el("historyXmlOriginal").hidden=true;el("historyFileRefs").open=false;el("historyFileRefs").hidden=true;el("historyFiscalSections").hidden=true;
    el("historyFilters").hidden=detail;el("historyDetail").hidden=!detail;
    const args=new URLSearchParams({offset:String(view.offset)});
    let path;
    if(detail){
      for(const [key,value] of Object.entries(view.params))args.set(key,value);
      if(view.section)args.set("seccion",view.section);
      path="historia/fuentes/"+view.kind;
      const parent=views.get(view.parent);
      el("historyBack").textContent=parent?.kind?"Volver a "+titles[parent.kind].toLowerCase():"Volver al resumen";
      const suffix=view.params.dia?dateText(view.params.dia):view.params.albaran||view.params.asiento||(view.params.resultado?format("resultado",view.params.resultado):view.params.huella_xml?.slice(0,12));
      el("historyDetailTitle").textContent=titles[view.kind]+" · "+suffix;
      el("historySections").hidden=view.kind!=="documento";
      el("historyFiscalSections").hidden=view.kind!=="comprobante";
      el("historyCandidates").setAttribute("aria-pressed",String(view.section==="candidatos"));
      el("historyVerifiedDocs").setAttribute("aria-pressed",String(view.section==="documentos"));
      el("historyLines").setAttribute("aria-pressed",String(view.section==="partidas"));
      el("historyCollections").setAttribute("aria-pressed",String(view.section==="cobros"));
      el("historySummary").textContent="";
      if(focus)el("historyDetailTitle").focus();
    } else {
      el("historyMode").value=view.mode;el("historyStart").value=view.from;el("historyEnd").value=view.to;
      controls(view.mode);
      path="historia/"+view.mode;
      if(isDated(view.mode)){args.set("desde",view.from);args.set("hasta",view.to);}
    }
    el("historyStatus").textContent="Consultando el archivo…";
    try{
      const full=periodView();
      const active=()=>task===revision && inHistory();
      let result,summary;
      if(full && !info.resumen_periodo){
        if(!view.allRows){
          const all=await archivePeriod.pages(view.mode,view.from,view.to,active,first=>{
            if(view.offset===0 && active()){el("historyRows").replaceChildren();table(first);el("historyStatus").textContent="Calculando totales del período…";}
          });
          if(!active())return;
          view.allRows=all;view.summary=archivePeriod.summarize(view.mode,view.from,view.to,all);
        }
        result={filas:view.allRows.slice(view.offset,view.offset+50),siguiente:view.offset+50<view.allRows.length};summary=view.summary;
        el("historyRows").replaceChildren();
      }else{
        result=await request(path+"?"+args);
        if(!active())return;
        if(full){
          table(result.filas);el("historyStatus").textContent="Calculando totales del período…";
          try{summary=view.summary||await request(path+"/resumen?"+range());}
          catch(e){
            if(!active())return;
            if(e.status===404){info.resumen_periodo=false;return load();}
            throw e;
          }
          if(!active())return;
          el("historyRows").replaceChildren();
        }
      }
      if(task!==revision || !inHistory())return;
      if(summary){view.summary=summary;showPeriod(summary);}
      if(detail && view.kind!=="comprobante")facts(view.kind==="fiscal"?project(result.resumen,["resultado","archivos"]):result.resumen);
      shown=fiscalRows(result);table(shown);
      el("historyStatus").textContent=shown.length?"":view.section==="documentos"?"Sin documentos con vínculo verificado para este XML.":view.section==="candidatos"?"Sin facturas candidatas en el archivo.":detail?"Sin registros en este detalle.":isDated(view.mode)?"Sin registros en las fechas seleccionadas.":"Sin registros pendientes en el archivo.";
      el("historyPage").textContent="Página "+(1+view.offset/50);
      el("historyPrev").disabled=view.offset===0;el("historyNext").disabled=!result.siguiente;
      el("historyPaging").hidden=view.offset===0 && !result.siguiente;
      el("historyExport").textContent=full?"Descargar período completo (CSV)":"Descargar esta página en CSV";
      el("historyExport").hidden=!full && !shown.length;
    }catch(e){if(task===revision && inHistory())el("historyStatus").textContent=e.message;}
  }
  async function open(){
    if(!info){
      const task=++revision;
      el("historyStatus").textContent="Abriendo la historia migrada…";
      try{
        const result=await request("historia");
        if(task!==revision || !inHistory())return;
        info=result;
        const requestedMode=new URLSearchParams(location.hash.split("?")[1]).get("modo");
        if([...el("historyMode").options].some(o=>o.value===requestedMode))el("historyMode").value=requestedMode;
        el("historyPeriod").textContent="Archivo migrado · Del "+dateText(info.inicio)+" al "+dateText(info.fin)+". Importes de origen.";
        const last=new Date(info.fin+"T12:00:00Z");last.setUTCDate(last.getUTCDate()-29);
        el("historyStart").value=[info.inicio,last.toISOString().slice(0,10)].sort().pop();
        el("historyEnd").value=info.fin;
        for(const id of ["historyStart","historyEnd"]){el(id).min=info.inicio;el(id).max=info.fin;}
      }catch(e){if(task===revision && inHistory())el("historyStatus").textContent=e.message;return;}
    }
    const selected=views.get(history.state?.anaquelHistory);
    if(requestedDay){
      el("historyMode").value=requestedDay.mode;el("historyStart").value=requestedDay.date;el("historyEnd").value=requestedDay.date;requestedDay=null;
      remember(summaryView(),false);
    }else if(selected)view=selected;else remember(summaryView(),false);
    await load();
  }
  function saveFile(blob,name){
    const url=URL.createObjectURL(blob),a=document.createElement("a");
    a.href=url;a.download=name;a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);
  }
  function canDownloadOriginal(){
    return originalAvailable && inHistory() && ["gerencia","contabilidad"].includes(actor.role) && info?.xml_original_disponible===true &&
      view?.kind==="comprobante" && fiscalFields.refs.every(key=>/^[a-f0-9]{64}$/.test(view.params[key]));
  }
  async function downloadOriginal(){
    const button=el("historyXmlOriginal");
    if(button.hidden || button.disabled || !canDownloadOriginal())return;
    const task=revision,{archivo_sha,huella_xml}=view.params;
    button.disabled=true;el("historyStatus").textContent="Preparando el XML original…";
    try{
      const params=new URLSearchParams({archivo_sha,huella_xml});
      const xml=await request("historia/fuentes/xml-original?"+params,{cache:"no-store"},"blob");
      if(task!==revision || !canDownloadOriginal())return;
      const digest=await crypto.subtle.digest("SHA-256",await xml.arrayBuffer());
      if(task!==revision || !canDownloadOriginal())return;
      const downloaded=Array.from(new Uint8Array(digest),byte=>byte.toString(16).padStart(2,"0")).join("");
      if(downloaded!==huella_xml)throw Error("El archivo recibido no coincide con la huella del XML original.");
      saveFile(xml,"cfdi-"+huella_xml+".xml");
      el("historyStatus").textContent="Descarga del XML original iniciada.";
    }catch(e){if(task===revision && canDownloadOriginal())el("historyStatus").textContent=e.message;}
    finally{if(task===revision)button.disabled=false;}
  }
  async function downloadPeriod(){
    const task=revision,button=el("historyExport"),mode=view.mode,from=view.from,to=view.to;
    if(button.disabled)return;
    button.disabled=true;button.textContent="Preparando CSV…";
    try{
      const csv=await request("historia/"+mode+"?"+range()+"&format=csv",{},"blob");
      if(task!==revision || !inHistory())return;
      saveFile(new Blob(["\uFEFF",csv],{type:"text/csv;charset=utf-8"}),"anaquel-historia-"+mode+"-"+from+"-"+to+".csv");
    }catch(e){if(task===revision && inHistory())el("historyStatus").textContent=e.message;}
    finally{if(task===revision){button.disabled=false;button.textContent="Descargar período completo (CSV)";}}
  }
  function download(){
    if(!inHistory())return;
    if(periodView()){
      if(info.resumen_periodo)return downloadPeriod();
      if(!view.allRows)return;
      const sales=view.mode==="ventas",fields=sales?["dia","tipo","documentos","positivos","negativos","neto"]:["dia","forma","vinculo","partidas","entradas","salidas","neto"];
      return exportRows(view.allRows,fields,"anaquel-historia-"+view.mode+"-"+view.from+"-"+view.to+".csv",true);
    }
    if(!shown.length || !inHistory())return;
    const columns=Object.keys(shown[0]);
    if(view.kind==="pagos" && !columns.includes("denominacion_origen") && shown.some(row=>Object.hasOwn(row,"denominacion_origen")))columns.push("denominacion_origen");
    return exportRows(shown,columns,"anaquel-historia-"+(view.kind||view.mode)+(view.section?"-"+view.section:"")+"-p"+(view.offset/50+1)+".csv");
  }
  function exportRows(rows,fields,name,period=false){
    const numberFields=new Set([...amounts,"cantidad","descuento","documentos","archivos","partidas","solicitadas","recibidas","pendientes","lotes","abiertos","cargadas","devueltas"]);
    function quote(val,key){
      let text=val==null?"":String(val);
      const number=numberFields.has(key) && /^[+-]?\d+(\.\d+)?$/.test(text);
      if(!number && (/^[\s\uFEFF]*[=+@-]/.test(text) || /^[\t\r\n]/.test(text)))text="'"+text;
      return '"'+text.replaceAll('"','""')+'"';
    }
    const lines=[fields.map(k=>quote(period && k==="vinculo"?"Vínculo":labels[k]||k)).join(",")];
    for(const row of rows)lines.push(fields.map(k=>quote(row[k],k)).join(","));
    saveFile(new Blob(["\uFEFF"+lines.join("\r\n")+"\r\n"],{type:"text/csv;charset=utf-8"}),
      name);
  }
  function filter(){remember(summaryView(),false);load();}
  function page(delta){view.offset=Math.max(0,view.offset+delta);load();}
  function section(choice){if((view.kind==="documento" || view.kind==="comprobante") && view.section!==choice){view.section=choice;view.offset=0;load();}}
  el("historyAll").addEventListener("click",()=>{el("historyStart").value=info.inicio;el("historyEnd").value=info.fin;filter();});
  el("historyFilters").addEventListener("submit",e=>{e.preventDefault();filter();});
  el("historyMode").addEventListener("change",filter);
  el("historyPrev").addEventListener("click",()=>page(-50));
  el("historyNext").addEventListener("click",()=>page(50));
  el("historyBack").addEventListener("click",()=>history.back());
  el("historyLines").addEventListener("click",()=>section("partidas"));
  el("historyCollections").addEventListener("click",()=>section("cobros"));
  el("historyCandidates").addEventListener("click",()=>section("candidatos"));
  el("historyVerifiedDocs").addEventListener("click",()=>section("documentos"));
  el("historyExport").addEventListener("click",download);
  el("historyXmlOriginal").addEventListener("click",downloadOriginal);
  return {open,clear,day(date,mode="ventas"){requestedDay={date,mode};storeNavigation.go("/gestion#historia");}};
})();
