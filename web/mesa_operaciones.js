"use strict";

window.MesaRecepcionDuplicada={
  mostrar(host,receipt){
    if(!host || typeof receipt?.documento!=="string" || !receipt.documento)return false;
    const box=document.createElement("span");box.className="mo-receipt-conflict";box.dataset.existingReceipt=receipt.documento;
    function append(tag,text){const el=document.createElement(tag);el.textContent=text;box.append(el);return el;}
    append("strong","Esta remisión ya está registrada.");
    const facts=[receipt.proveedor,receipt.referencia];
    if(receipt.unidades!=null)facts.push(receipt.unidades+" "+(receipt.unidades===1?"unidad":"unidades"));
    if(receipt.fecha && Number.isFinite(Date.parse(receipt.fecha)))facts.push(new Intl.DateTimeFormat("es-MX",{dateStyle:"medium",timeZone:"America/Mexico_City"}).format(new Date(receipt.fecha)));
    append("span",facts.filter(x=>x!=null && x!=="").join(" · "));
    append("small","Folio de recepción "+receipt.documento);
    function link(label,marker,path,params){
      const a=append("a",label);a.dataset[marker]="";a.href=path+"?"+new URLSearchParams(params);
    }
    if(receipt.importacion)link("Ver recepción registrada","existingImport","/app/inventario",{vista:"importar",id:receipt.importacion});
    if(receipt.pedido)link("Ver remisión en el pedido","existingOrder","/app/pedidos-proveedor",{id:receipt.pedido,recepcion:receipt.documento});
    host.replaceChildren(box);return true;
  }
};

window.MesaOperaciones=(()=>{
  const nfmt=new Intl.NumberFormat("es-MX");
  const fmt=n=>nfmt.format(n);
  const calendar=new Intl.DateTimeFormat("es-MX",{dateStyle:"medium",timeZone:"America/Mexico_City"});
  const day=n=>n?calendar.format(new Date(n)):"Sin fecha";
  const states={borrador:"Por aprobar",por_recibir:"Por recibir",parcial:"Recepción parcial",recibido:"Recibido",
    vencido:"Vencido sin cerrar",vence_pronto:"Vence en 48 h",activo:"Vigente",entregado:"Entregado",liberado:"Liberado",caducado_cerrado:"Vencido y cerrado",
    por_liquidar:"Por liquidar",credito:"Crédito",en_tienda:"En tienda",cerrado:"Sin saldo",sin_precio:"Sin precio",
    vigente:"Promoción vigente",programada:"Promoción futura",lista:"Precio de lista",sin_isbn:"Sin ISBN y con precio",catalogado:"Con ISBN y precio"};
  const defs={
    compras:{title:"Pedidos y entregas"},
    apartados:{title:"Apartados",list:"Reservas de clientes",search:"Folio o referencia del cliente",primary:"Crear apartado",action:"nuevo",create:["gerencia","caja"],
      states:["vence_pronto","vencido","activo"],columns:["Referencia del cliente","Estado","Ejemplares","Vencimiento"]},
    catalogo:{title:"Catálogo",list:"Artículos del catálogo",search:"Título o código",primary:"Nuevo artículo",action:"nuevo",create:["gerencia"],
      states:["catalogado","sin_isbn","sin_precio"],columns:["Artículo","Ficha","En tienda","Precio de lista"]},
    precios:{title:"Precios",list:"Precios por artículo",search:"Título o código",primary:"Programar descuento",action:"descuento",create:["gerencia"],
      states:["sin_precio","vigente","programada"],columns:["Artículo","Precio","En tienda","Importe vigente"]}
  };
  const roles={compras:["gerencia","almacen","contabilidad"],apartados:["gerencia","caja","almacen"],
    catalogo:["gerencia"],precios:["gerencia"],informes:["gerencia","almacen","contabilidad"],documentos:["gerencia","caja","almacen","contabilidad"]};
  function node(parent,tag,text,cls){
    const el=document.createElement(tag);if(text!=null)el.textContent=text;if(cls)el.className=cls;parent.append(el);return el;
  }
  function formField(form,labelText,type,name,required=true){
    const x=node(node(form,"label",labelText,"mo-field"),"input");
    x.type=type;x.name=name;x.required=required;x.autocomplete="off";if(type==="text")x.maxLength=240;return x;
  }
  function businessFields(form,data,api){
    const label=node(form,"label","Área de negocio","mo-field"),area=node(label,"select");
    area.name="area";
    const areas=window.MesaFiltrosLibros.areas;
    for(const value of ["sin_clasificar","libreria","papeleria","restaurante"]){
      node(area,"option",areas[value]).value=value;
    }
    const originalArea=data.area||"sin_clasificar",originalSub=data.subcategoria||"";
    area.value=originalArea;
    if(data.origen_area==="archivo")node(label,"small","Área registrada en el archivo de origen.");
    const sub=formField(form,"Subcategoría (opcional)","text","subcategoria",false);
    sub.placeholder="Elegir o escribir una nueva";sub.value=originalSub;sub.disabled=area.value==="sin_clasificar";
    const list=node(form,"datalist");list.id="mo-subcategorias-"+crypto.randomUUID();sub.setAttribute("list",list.id);
    const hints=node(sub.parentElement,"small");hints.setAttribute("role","status");
    let serial=0,timer;
    function suggest(){
      clearTimeout(timer);
      const check=++serial,scope=area.value,term=sub.value.trim();
      list.replaceChildren();hints.textContent="";
      if(sub.disabled)return;
      timer=setTimeout(async()=>{
        try{
          const found=await api("catalogo/subcategorias",{area:scope,q:term});
          if(!form.isConnected || check!==serial)return;
          for(const entry of found.opciones)node(list,"option",entry.etiqueta).value=entry.valor;
        }catch(error){
          if(form.isConnected && check===serial)hints.textContent="No se pudieron consultar las sugerencias. Puede escribir una subcategoría.";
        }
      },160);
    }
    area.onchange=()=>{
      sub.value=area.value===originalArea?originalSub:"";
      sub.disabled=area.value==="sin_clasificar";suggest();
    };
    sub.onfocus=suggest;sub.oninput=suggest;
    return ()=>{
      const result={};
      if(area.value!==originalArea)result.area=area.value;
      if(sub.value.trim()!==originalSub || (result.area && sub.value.trim()))result.subcategoria=sub.value.trim()||null;
      return result;
    };
  }
  function distributorSuggestions(form,field,api) {
    const host=node(form,"div",null,"mo-distributor-options");
    host.hidden=true;
    let generation=0,timer;
    field.oninput=()=>{
      clearTimeout(timer); const revision=++generation;
      host.replaceChildren();host.hidden=true;
      const lines=field.value.split(/\r?\n/), last=lines.pop().trim();
      if(last.length<2)return;
      timer=setTimeout(async()=>{
        try{
          const results=await api("catalogo/filtros",{campo:"distribuidor",q:last});
          if(!form.isConnected || revision!==generation)return;
          const present=new Set(lines.map(v=>v.trim().toLocaleLowerCase("es-MX")));
          const choices=results.opciones.filter(o=>o.valor!=="__sin_dato__" && o.valor!==last && !present.has(o.valor.toLocaleLowerCase("es-MX"))).slice(0,5);
          if(!choices.length)return;
          node(host,"small","Distribuidores coincidentes");
          for(const option of choices){
            const pick=node(host,"button",option.etiqueta,"mo-link");pick.type="button";
            pick.onclick=()=>{field.value=[...lines,option.valor].join("\n");host.replaceChildren();host.hidden=true;field.focus();};
          }
          host.hidden=false;
        }catch{ /* El campo admite el nombre escrito cuando falla la consulta. */ }
      },180);
    };
  }
  function bibliographyFields(form,data,api){
    const readBusiness=businessFields(form,data,api),fields={};
    for(const [key,title] of [["editoriales","Editoriales"],["distribuidores","Distribuidores"],["materias","Categorías"]]){
      const label=node(form,"label",title+(key==="distribuidores"?" (uno por línea)":" (una por línea)"),"mo-field");
      const area=node(label,"textarea");area.name=key;area.rows=2;
      const names=(data[key]||[]).map(x=>typeof x==="string"?x:x.label).filter(Boolean);
      area.value=(key==="distribuidores"?[...new Set(names)]:names).join("\n");
      if(key==="distribuidores")distributorSuggestions(form,area,api);
      const initial=area.value;
      fields[key]=()=>area.value===initial?null:area.value.split(/\r?\n/).map(x=>x.trim()).filter(Boolean);
      const unnamed=(data[key]||[]).filter(x=>typeof x!=="string" && !x.label);
      if(unnamed.length)node(label,"small","Códigos sin nombre: "+unnamed.map(x=>x.code).join(", ")+". Al editar este campo se reemplaza la lista.");
    }
    return ()=>{
      const edits=readBusiness();
      for(const [key,read] of Object.entries(fields)){
        const value=read();if(value!==null)edits[key]=value;
      }
      return edits;
    };
  }
  function button(parent,label,run,cls="mo-btn"){
    const b=node(parent,"button",label,cls);b.type="button";b.onclick=run;return b;
  }
  function select(parent,label,options,value,onchange){
    const field=node(parent,"label",label,"mo-field"),el=node(field,"select");
    for(const [key,text] of options){const o=node(el,"option",text);o.value=key;}
    el.value=value;el.onchange=()=>onchange(el.value);return el;
  }
  function find(parent,caption,term,submit){
    const form=node(parent,"form",null,"mo-find"),label=node(form,"label",caption),input=node(label,"input");
    input.type="search";input.maxLength=120;input.value=term;
    const b=node(form,"button","Buscar","mo-btn");b.type="submit";
    form.onsubmit=e=>{e.preventDefault();submit(input.value.trim());};return input;
  }
  function fitTable(shell,t){
    const cells=[...t.tHead.rows[0].cells];
    const widths=cells.map(cell=>{
      const label=cell.dataset.label||cell.textContent;
      if(["Artículo","Documento","Referencia del cliente","Lote y proveedor","Referencia","Remisión del proveedor"].includes(label))return 2.6;
      if(["Distribuidor","Cajero","Código","Folio","Folio de recepción","Acción","Fecha de registro","Fecha de origen","Fecha y hora"].includes(label))return 1.6;
      return 1;
    });
    const sum=widths.reduce((total,w)=>total+w,0),group=document.createElement("colgroup");
    widths.forEach(w=>{const col=document.createElement("col");col.style.width=(100*w/sum)+"%";group.append(col);});
    t.prepend(group);
    if(!t.tHead.querySelector(".mesa-sort"))return;
    const toggle=document.createElement("button");toggle.type="button";toggle.className="mo-sort-toggle";
    function sortCaption(){
      const selected=t.tHead.querySelector("[aria-sort]");
      toggle.textContent=selected?"Ordenar · "+selected.dataset.label+(selected.getAttribute("aria-sort")==="ascending"?" ↑":" ↓"):"Ordenar columnas";
    }
    sortCaption();t.tHead.addEventListener("click",sortCaption);
    t.tHead.id="mo-columns-"+crypto.randomUUID();
    toggle.setAttribute("aria-controls",t.tHead.id);toggle.setAttribute("aria-expanded","false");
    toggle.onclick=()=>{
      const opened=shell.classList.toggle("mo-sort-open");
      toggle.setAttribute("aria-expanded",String(opened));
    };
    shell.prepend(toggle);
  }
  function table(parent,columns,sorting){
    const shell=node(parent,"div",null,"mo-gridtable"),t=node(shell,"table"),h=t.createTHead().insertRow();
    columns.forEach(item=>{node(h,"th",item).scope="col";});
    const body=t.createTBody();
    if(sorting==="local")MesaOrden.local(t,columns);else if(sorting)MesaOrden.headers(t,...sorting);
    fitTable(shell,t);
    return ()=>{const tr=body.insertRow();return columns.map(label=>{const c=tr.insertCell();c.dataset.label=label;return c;});};
  }
  window.addEventListener("pagehide",()=>{
    document.querySelectorAll("[data-batch-clear]").forEach(control=>control.click());
  });
  function terminalBatch(host,ctx,summary,api,isLive,documentDetail){
    const id=summary.turno.id;
    const panel=node(host,"details",null,"mo-terminal-batch");panel.dataset.terminalCotejo="";
    node(panel,"summary","Cotejo del turno");
    const ui=node(panel,"div",null,"mo-batch-form");
    const hint=node(ui,"p","Usa el lote de este turno con tres columnas: folio, tipo e importe en MXN. El archivo se lee en este navegador. Incluye únicamente folios de operación.","mo-note");
    hint.id="batch-help-"+id;
    const sample=node(ui,"a","Descargar plantilla CSV","mo-link");
    sample.dataset.batchSample="";sample.download="anaquel-plantilla-terminal.csv";
    sample.href="data:text/csv;charset=utf-8,"+encodeURIComponent("folio,tipo,importe\r\nEJ-001,cobro,125.50\r\nEJ-002,devolucion,25.00\r\n");
    const file=node(node(ui,"label","Abrir archivo CSV","mo-field"),"input");
    file.type="file";file.accept=".csv,text/csv";file.dataset.batchFile="";
    const paste=node(node(ui,"label","Pegar o editar el CSV","mo-field"),"textarea");
    paste.dataset.batchPaste="";paste.rows=4;paste.spellcheck=false;paste.autocomplete="off";paste.setAttribute("aria-describedby",hint.id);
    paste.placeholder="folio,tipo,importe";
    node(ui,"small","Escribe cobro o devolucion y el importe positivo con punto decimal. Sólo los encabezados indican un lote vacío.","mo-note");
    const actions=node(ui,"div",null,"mo-head");
    const run=button(actions,"Cotejar comprobantes",compare,"mo-primary");run.dataset.batchRun="";
    button(actions,"Limpiar",()=>{reset();paste.focus();}).dataset.batchClear="";
    const status=node(ui,"p",null,"mo-note");status.setAttribute("role","status");
    const results=node(ui,"section");results.dataset.batchResults="";results.hidden=true;
    let version=0;
    function reset(){
      clearPaper();version++;file.value="";paste.value="";run.disabled=false;status.textContent="";results.replaceChildren();results.hidden=true;
    }
    function invalidate(){
      clearPaper();version++;results.replaceChildren();results.hidden=true;status.textContent="";run.disabled=false;
    }
    const live=nonce=>isLive()&&panel.isConnected&&panel.open&&nonce===version;
    panel.ontoggle=()=>{if(!panel.open)reset();};
    paste.oninput=()=>{file.value="";invalidate();};
    file.onchange=async()=>{
      invalidate();const selected=file.files[0];if(!selected)return;
      paste.value="";
      if(selected.size>2*1024*1024){status.textContent="El archivo debe pesar como máximo 2 MB.";run.disabled=true;return;}
      const nonce=version;run.disabled=true;
      try{
        const csv=new TextDecoder("utf-8",{fatal:true}).decode(await selected.arrayBuffer());
        if(live(nonce)){paste.value=csv;run.disabled=false;status.textContent="Archivo listo para comparar.";}
      }catch{if(live(nonce))status.textContent="No se pudo leer el archivo. Usa un CSV en UTF-8 o pega su contenido.";}
    };
    async function compare(){
      invalidate();const nonce=version;run.disabled=true;
      try{
        const terminal=MesaCotejoTerminal.leer(paste.value);
        const journal=await fullJournal(nonce);
        if(!live(nonce))return;
        const report=MesaCotejoTerminal.comparar(terminal,journal,summary);
        show(report);status.textContent="Cotejo terminado.";
      }catch(err){if(live(nonce))status.textContent=err.message||"No se pudo completar el cotejo.";}
      finally{if(live(nonce))run.disabled=false;}
    }
    async function fullJournal(nonce){
      const fail=()=>{throw Error("No se pudo verificar el diario completo contra el resumen del turno. Vuelve a consultar el arqueo.");};
      const safe=n=>{if(!Number.isSafeInteger(n))fail();return n;};
      function basis(data){
        if(data.turno?.id!==id||!data.turno.closed||!data.pagos||!data.devoluciones)fail();
        const sales=safe(data.pagos.tarjeta??0),refunds=safe(data.devoluciones.tarjeta??0);
        if(sales<0||refunds<0||data.terminal&&data.terminal.esperado!==sales-refunds)fail();
        const cash=safe(data.pagos.efectivo??0)-safe(data.devoluciones.efectivo??0)+safe(data.movimientos_efectivo);
        const batch=data.terminal;
        return {closed:data.turno.closed,sales,refunds,cash:safe(cash),opening:safe(data.turno.opening),
          counted:safe(data.turno.counted),expected:safe(data.esperado),difference:safe(data.diferencia),
          reported:batch?safe(batch.reportado):null,batchDifference:batch?safe(batch.diferencia):null,
          reference:batch?.referencia??null};
      }
      const expected=basis(summary),keys=new Set(),rows=[];
      let offset=0,count=null,charges=0,refunds=0,cash=0;
      do{
        const page=await api("informes/fuentes/turno",{id,pago:"todos",ordenar:"at",direccion:"asc",offset});
        if(!live(nonce))return;
        const fresh=basis(page),selection=page.seleccion;
        if(!Object.keys(expected).every(k=>expected[k]===fresh[k])||!selection||!Array.isArray(page.movimientos))fail();
        if(count===null)count=safe(selection.apuntes);
        if(count<0||count!==selection.apuntes||selection.tarjeta!==expected.sales-expected.refunds||selection.efectivo!==expected.cash)fail();
        const size=page.movimientos.length;
        if(size!==Math.min(50,count-offset))fail();
        for(const row of page.movimientos){
          if(!row||typeof row.folio!=="string"||!row.folio||!["venta","devolucion","movimiento_efectivo"].includes(row.tipo))fail();
          const key=row.tipo+"|"+row.folio;if(keys.has(key))fail();keys.add(key);
          cash=safe(cash+safe(row.efectivo));
          if(safe(row.tarjeta)===0)continue;
          if(row.tipo==="venta"&&row.tarjeta>0)charges=safe(charges+row.tarjeta);
          else if(row.tipo==="devolucion"&&row.tarjeta<0)refunds=safe(refunds-row.tarjeta);
          else fail();
          rows.push({folio:row.folio,tipo:row.tipo,tarjeta:row.tarjeta,referencia_terminal:row.referencia_terminal});
        }
        offset+=size;
        if(page.siguiente!==(offset<count?offset:null))fail();
        status.textContent="Comprobando diario de Anaquel · "+fmt(offset)+" de "+fmt(count)+" operaciones.";
      }while(offset<count);
      if(keys.size!==count||cash!==expected.cash||charges!==expected.sales||refunds!==expected.refunds)fail();
      return rows;
    }
    const labels={incidencias:"Casos por revisar",todos:"Todos los casos",importe:"Importe distinto",solo_terminal:"Sólo en el CSV",solo_anaquel:"Sólo en Anaquel",duplicado:"Folio duplicado",sin_folio:"Sin folio de terminal en Anaquel",coincide:"Coincide"};
    const verdicts={con_diferencias:"Hay diferencias por revisar",sin_corte:"Falta el total de terminal del cierre",cuadrado:"Cotejo cuadrado"};
    const issueTypes=["importe","solo_terminal","solo_anaquel","duplicado","sin_folio","coincide"];
    function controlSummary(host,report,paper){
      const {estado,tarjeta,caja,casos}=report.control;
      const verdict=node(host,"strong",verdicts[estado],"mo-batch-verdict");verdict.dataset.batchStatus="";verdict.dataset.estado=estado;
      if(report.diferencia===0&&report.incidencias)node(host,"p","Los netos del CSV y Anaquel coinciden. Hay diferencias entre comprobantes.");
      function group(title){const section=node(host,"section");node(section,paper?"h2":"h5",title);return node(section,"dl",null,"mo-batch-figures");}
      function entry(list,label,value,key,legacy){
        const pair=node(list,"div");node(pair,"dt",label);
        const cell=node(pair,"dd",value==null?"Sin registrar":ctx.money(value));
        if(key)cell.dataset.batchCheck=key;
        if(legacy)cell.dataset.batchMetric=legacy;
        if(value!=null)cell.dataset.value=value;
        return cell;
      }
      const card=group("Tarjeta · MXN");
      const csv=entry(card,"Comprobantes del CSV",tarjeta.csv,"csv","terminal");
      node(csv,"small","Cobros "+ctx.money(report.terminal.cobros)+" · Devoluciones "+ctx.money(report.terminal.devoluciones));
      entry(card,"Total de terminal reportado al cierre",tarjeta.reportado,"reportado");
      const native=entry(card,"Neto de tarjeta en Anaquel",tarjeta.anaquel,"anaquel","anaquel");
      node(native,"small","Cobros "+ctx.money(report.anaquel.cobros)+" · Devoluciones "+ctx.money(report.anaquel.devoluciones));
      const diffs=group("Diferencias de tarjeta · MXN");
      entry(diffs,"CSV menos Anaquel",tarjeta.csv_menos_anaquel,"csv_menos_anaquel","diferencia");
      entry(diffs,"CSV menos cierre reportado",tarjeta.csv_menos_reportado,"csv_menos_reportado");
      entry(diffs,"Cierre reportado menos Anaquel",tarjeta.reportado_menos_anaquel,"reportado_menos_anaquel");
      node(host,"p","Referencia del lote reportado al cierre: "+(tarjeta.referencia_lote||"Sin registrar"),"mo-note");
      const cash=group("Efectivo en cajón · MXN");
      entry(cash,"Esperado",caja.esperado,"esperado");entry(cash,"Contado",caja.contado,"contado");
      entry(cash,"Contado menos esperado",caja.diferencia,"diferencia_efectivo");
      const counts=group("Comprobantes");
      const total=node(counts,"div");node(total,"dt","Casos por revisar");
      const count=node(total,"dd",fmt(report.incidencias));count.dataset.batchMetric="incidencias";count.dataset.value=report.incidencias;
      for(const key of issueTypes){const pair=node(counts,"div");node(pair,"dt",labels[key]);node(pair,"dd",fmt(casos[key]));}
    }
    let clearPaper=()=>{};
    function printReport(report){
      clearPaper();
      const paper=node(document.body,"article",null,"mo-batch-paper");paper.dataset.batchPaper="";
      function clear(){
        paper.remove();observer.disconnect();window.removeEventListener("afterprint",clear);window.removeEventListener("pagehide",clear);
        clearPaper=()=>{};
      }
      const observer=new MutationObserver(()=>{if(!isLive()||!panel.isConnected||!panel.open)clear();});
      clearPaper=clear;
      window.addEventListener("afterprint",clear);window.addEventListener("pagehide",clear);
      try{
        const shift=summary.turno,stamp=t=>new Intl.DateTimeFormat("es-MX",{dateStyle:"medium",timeStyle:"short",timeZone:"America/Mexico_City"}).format(new Date(t));
        node(paper,"h1","Cotejo del turno");
        node(paper,"p","Turno "+id+" · Cajero: "+shift.cashier);
        node(paper,"p","Apertura "+stamp(shift.opened)+" · Cierre "+stamp(shift.closed)+" · Hora de Ciudad de México");
        controlSummary(paper,report,true);
        if(report.incidencias){
          node(paper,"h2","Detalle de las diferencias");
          const table=node(paper,"table"),head=table.createTHead(),identity=head.insertRow(),title=node(identity,"th","Cotejo del turno "+id);
          title.colSpan=5;
          const headers=head.insertRow();for(const name of ["Folio de terminal","Operación","Resultado","Origen del importe","Importe MXN"])node(headers,"th",name).scope="col";
          const body=table.createTBody();
          for(const row of report.filas){
            if(row.estado==="coincide")continue;
            function detail(origin,value){
              const line=body.insertRow();
              for(const v of [row.folio||"Sin folio",row.tipo==="cobro"?"Cobro":"Devolución",labels[row.estado],origin,ctx.money(value)])node(line,"td",v);
            }
            for(const part of row.partidas_terminal)detail("CSV · línea "+part.linea,part.centavos);
            for(const part of row.partidas_anaquel)detail("Anaquel · "+part.folio,part.centavos);
          }
        }else node(paper,"p","Sin diferencias entre comprobantes.");
        observer.observe(document.body,{childList:true,subtree:true});
        window.print();
      }catch(err){clear();throw err;}
    }
    function show(report){
      results.replaceChildren();results.hidden=false;
      const title=node(results,"h4","Resultado del cotejo");title.tabIndex=-1;title.focus();
      controlSummary(results,report,false);
      const actions=node(results,"div",null,"mo-head");
      button(actions,"Imprimir cotejo del turno",()=>printReport(report)).dataset.batchPrint="";
      button(actions,"Descargar cotejo en CSV",()=>MesaCotejoTerminal.descargarCSV(report,summary)).dataset.batchExport="";
      let mode="incidencias",skip=0,sort={key:null,dir:"asc"};
      const control=select(results,"Mostrar",Object.entries(labels),mode,v=>{mode=v;skip=0;draw();});control.dataset.batchFilter="";
      const body=node(results,"div");body.tabIndex=-1;
      function draw(focusSort){
        body.replaceChildren();
        const rows=report.filas.filter(r=>mode==="todos"||(mode==="incidencias"?r.estado!=="coincide":r.estado===mode));
        if(!rows.length){node(body,"p",mode==="incidencias"?"Sin casos por revisar.":"Sin operaciones para este filtro.","mo-note");return;}
        const columns=[["folio","Folio de terminal"],["tipo","Operación"],["terminal","Terminal · MXN"],["anaquel","Anaquel · MXN"],["estado","Resultado"]];
        if(sort.key)rows.sort((a,b)=>{
          const av=a[sort.key],bv=b[sort.key];if(av==null||bv==null)return (av==null)-(bv==null);
          const n=typeof av==="number"?av-bv:String(av).localeCompare(String(bv),"es");
          return sort.dir==="asc"?n:-n;
        });
        const add=table(body,columns.map(c=>c[1]),[columns.map(c=>c[0]),sort,(key,dir)=>{sort={key,dir};skip=0;draw(key);}]);
        for(const row of rows.slice(skip,skip+25)){
          const [folio,type,terminal,cash,result]=add();folio.parentElement.dataset.batchState=row.estado;
          folio.textContent=row.folio||"Sin folio";type.textContent=row.tipo==="cobro"?"Cobro":"Devolución";
          terminal.textContent=row.terminal==null?"—":ctx.money(row.terminal);cash.textContent=row.anaquel==null?"—":ctx.money(row.anaquel);
          result.textContent=labels[row.estado];if(row.estado==="duplicado")node(result,"small","Terminal: "+fmt(row.operaciones_terminal)+" · Anaquel: "+fmt(row.operaciones_anaquel));
          function docLink(host,folio){const docType=row.tipo==="cobro"?"venta":"devolucion";const b=button(host,folio,()=>documentDetail(docType,folio),"mo-link");b.dataset.batchDocument=folio;b.setAttribute("aria-label",(docType==="venta"?"Ver ticket ":"Ver devolución ")+folio);}
          if(row.estado==="duplicado"){
            const details=node(result,"details");node(details,"summary","Ver importes individuales");
            const list=node(details,"div");let index=0;
            function individualPage(){
              list.replaceChildren();
              const total=row.partidas_terminal.length+row.partidas_anaquel.length;
              for(let i=index;i<Math.min(total,index+10);i++){
                const p=node(list,"p");
                if(i<row.partidas_terminal.length){
                  const part=row.partidas_terminal[i];p.textContent="CSV · línea "+part.linea+" · "+ctx.money(part.centavos);
                }else{
                  const part=row.partidas_anaquel[i-row.partidas_terminal.length];p.textContent="Anaquel · "+ctx.money(part.centavos)+" ";docLink(p,part.folio);
                }
              }
              if(total>10)pagination(list,index,Math.min(10,total-index),total,10,index+10<total,n=>{index=n;individualPage();});
            }
            details.ontoggle=()=>{if(details.open)individualPage();else list.replaceChildren();};
          }else if(row.documentos.length===1)docLink(cash,row.documentos[0]);
        }
        pagination(body,skip,Math.min(25,rows.length-skip),rows.length,25,skip+25<rows.length,n=>{skip=n;draw();body.focus();});
        if(focusSort)body.querySelector('[data-sort="'+focusSort+'"]')?.focus({preventScroll:true});
      }
      draw();
    }
  }
  function heading(base,title,primary,run){
    const top=node(base,"header",null,"mo-head");node(top,"h1",title);
    if(primary)button(top,primary,run,"mo-primary");return top;
  }
  function pagination(parent,offset,number,total,step,next,change){
    const wrap=node(parent,"div",null,"mo-pages");
    node(wrap,"span",number?fmt(offset+1)+"–"+fmt(offset+number)+(total==null?"":" de "+fmt(total)):"0 resultados");
    if(offset||next){button(wrap,"Anterior",()=>change(Math.max(0,offset-step))).disabled=!offset;button(wrap,"Siguiente",()=>change(offset+step)).disabled=!next;}
  }
  function metrics(parent,stats){
    const wrap=node(parent,"div",null,"mo-metrics");
    for(const [label,value,detail,run] of stats){
      const item=run?button(wrap,"",run,"mo-metric"):node(wrap,"div",null,"mo-metric");
      node(item,"span",label);node(item,"strong",value);if(detail)node(item,"small",detail);
    }
  }
  function distribution(parent,title,items,options={}){
    const {selected,onSelect,signed=false,format=fmt}=options;
    const total=items.reduce((sum,i)=>sum+Math.abs(i.value),0);
    if(signed && !total)return;
    const chart=node(parent,"section",null,"mo-chart");chart.setAttribute("aria-label",title);
    const head=node(chart,"div",null,"mo-chart-head");node(head,"h2",title);
    if(!total){
      node(chart,"p","Sin registros con estos filtros.","mo-note");return;
    }
    const mixed=signed && items.some(i=>i.value<0);
    const max=mixed?Math.max(...items.map(i=>Math.abs(i.value))):total;
    if(mixed)node(head,"span","Negativos a la izquierda · Positivos a la derecha");
    const bars=node(chart,"div",null,"mo-chart-bars");
    for(const item of items){
      const row=onSelect?button(bars,"",()=>onSelect(selected===item.key?"todos":item.key),"mo-chart-bar"):node(bars,"div",null,"mo-chart-bar");
      row.dataset.series=item.key;
      if(onSelect){
        row.setAttribute("aria-pressed",String(selected===item.key));
        const unit=item.value===1?(options.unit||"registro"):(options.units||"registros");
        row.setAttribute("aria-label",item.label+", "+format(item.value)+" "+unit+". "+(selected===item.key?"Mostrar todos":"Filtrar lista"));
      }
      node(row,"span",item.label,"mo-chart-label");
      const figures=node(row,"span",null,"mo-chart-value");node(figures,"strong",format(item.value));
      if(!mixed)node(figures,"small",new Intl.NumberFormat("es-MX",{style:"percent",maximumFractionDigits:1}).format(item.value/total));
      const track=node(row,"span",null,mixed?"mo-chart-track mo-diverging":"mo-chart-track");track.setAttribute("aria-hidden","true");
      const lane=mixed?node(track,"span",null,item.value<0?"mo-negative":"mo-positive"):track;
      const meter=node(lane,"progress");meter.max=max;meter.value=Math.abs(item.value);
    }
  }
  function retry(target,error,run){
    target.replaceChildren();node(target,"p",error.message||"No se pudieron consultar los datos.","mo-error");
    button(target,"Volver a consultar",run);
  }
  function render(ctx,section,host){
    const base=host||document.createElement("section");
    if(!host){base.className="mesa-operaciones";base.dataset.section=section;ctx.root.replaceChildren(base);}
    if(!roles[section]?.includes(ctx.member.role)){node(base,"p","Esta sección requiere otra cuenta.");return;}
    const active=()=>base.isConnected && ctx.active();
    const api=(path,params={})=>ctx.api("/"+path+"?"+new URLSearchParams(params));
    const role=ctx.member.role;
    function productOptions(input,choose,params=()=>({})){
      return MesaAutocompletarProducto.mount(input,{activo:()=>active() && input.isConnected,
        buscar:(q,signal)=>ctx.api("/catalogo/sugerencias?"+new URLSearchParams({...params(),q}),{signal}),elegir:choose});
    }
    if(host && section==="compras"){
      const writer=role==="almacen"||role==="gerencia";
      return {create:()=>writer && lineDocument(false),review:id=>writer && draftReview(id),
        receive:(id,refresh)=>writer && orderDetail(id,refresh)};
    }
    const isMerch=["catalogo","precios"].includes(section);
    function launch(row,source=section,updated){
      if(source==="apartados")return holdDetail(row.id,updated);
      if(source==="compras" && row.clase==="borrador")return ctx.go("pedidos-proveedor",{vista:"borradores",borrador:row.id});
      if(source==="precios" || source==="catalogo" && row.estado==="sin_precio")return priceEditor(row.id,false);
      if(source==="compras" && row.clase==="pedido")return ctx.go("pedidos-proveedor",{id:row.id});
      if(source==="catalogo")return ctx.go("producto",{id:row.id});
    }
    function rowAction(row){
      if(row.clase==="borrador")return "Revisar borrador";
      if(row.clase==="pedido")return row.estado==="recibido"||role==="contabilidad"?"Ver pedido":"Recibir pedido";
      if(row.clase==="apartado")return role==="almacen"?"Ver apartado":row.estado==="vencido"?"Cerrar vencimiento":["activo","vence_pronto"].includes(row.estado)?"Gestionar entrega":"Ver apartado";
      return section==="catalogo" && row.estado!=="sin_precio"?"Ver existencias":"Revisar precio";
    }
    if(section==="documentos")return documents();
    if(section==="informes" && ctx.params?.get("tipo")==="vales_archivo")return MesaValesArchivo.render(ctx,base);
    if(section==="informes" && ctx.params?.get("tipo")==="devoluciones_archivo" && ["gerencia","contabilidad"].includes(role))return MesaDevolucionesHistoricas.office(ctx,base);
    if(section==="informes")return reports();
    const def=defs[section],canCreate=def.create.includes(role);
    const primary={apartados:()=>lineDocument(true),catalogo:createArticle,precios:promotionSearch};
    const head=heading(base,def.title,canCreate?def.primary:null,primary[section]);
    const tabs=node(base,"div",null,"mo-tabs");
    if(isMerch){
      for(const [slug,label] of [["catalogo","Fichas de artículos"],["precios","Precios y descuentos"]]){
        button(tabs,label,()=>ctx.go(slug,bookFilters?.values()||{}),"mo-tab").setAttribute("aria-pressed",slug===section);
      }
    }
    const bookFilters=isMerch?window.MesaFiltrosLibros.mount(node(base,"div"),{api:ctx.api,params:ctx.params,active,context:()=>({saldo:"local"}),change:values=>{
      const u=new URL(location.href);for(const k of ["titulo","autor","categoria","editorial","distribuidor","area","subcategoria"])u.searchParams.delete(k);
      for(const [k,v] of Object.entries(values))u.searchParams.set(k,v);
      history.replaceState(history.state,"",u);offset=0;draw();
    }}):null;
    const holds=section==="apartados";
    const holdFilters=holds?node(base,"div",null,"mo-filter mo-hold-filters"):null;
    const body=node(base,"div");
    let status=ctx.params?.get("estado")||"todos",q=ctx.params?.get("q")||"",days="todos",offset=0,version=0;
    let order=ctx.params?.has("ordenar")?{key:ctx.params.get("ordenar"),dir:ctx.params.get("direccion")==="desc"?"desc":"asc"}:null;
    function sortPanel(key,dir){
      order={key,dir};offset=0;const u=new URL(location.href);u.searchParams.set("ordenar",key);u.searchParams.set("direccion",dir);
      history.replaceState(history.state,"",u);return draw();
    }
    const homeStates={por_aprobar:"borrador",pendientes:"por_recibir",proximos:"vence_pronto",vencidos:"vencido"};
    status=homeStates[status]||status;
    const permitted=Object.keys(states);
    if(!permitted.includes(status) && !(holds && status==="vigentes"))status="todos";
    let productPicker,customerSearch,holdState,holdDates,clearHolds;
    const dateOptions=[["todos","Todo el historial"],["7","Últimos 7 días"],["30","Últimos 30 días"],["90","Últimos 90 días"]];
    const holdLabel=s=>s==="activo"?"Vencen después de 48 h":states[s];
    if(holds){
      const initialDays=ctx.params.get("dias");
      if(dateOptions.some(([value])=>value===initialDays))days=initialDays;
      customerSearch=find(holdFilters,def.search,q,term=>{q=term;offset=0;draw();});
      const product=node(holdFilters,"div",null,"mo-hold-product");
      const input=formField(product,"Producto","search","producto",false);
      input.placeholder="Título, autor, ISBN o código";input.maxLength=240;
      const remove=button(product,"");remove.dataset.clearHoldProduct="";
      const feedback=node(product,"p",null,"mo-note");feedback.setAttribute("role","status");
      productPicker=MesaAutocompletarProducto.exact(input,remove,feedback,{api:ctx.api,activo:active,initial:ctx.params.get("articulo")||"",
        changed:()=>{offset=0;draw();}});
      const options=["vence_pronto","activo","vencido","entregado","liberado","caducado_cerrado"];
      holdState=select(holdFilters,"Estado",[["todos","Todos"],["vigentes","Vigentes"],...options.map(s=>[s,holdLabel(s)])],status,s=>{status=s;offset=0;draw();});
      holdDates=select(holdFilters,"Fecha de registro",dateOptions,days,d=>{days=d;offset=0;draw();});
      clearHolds=button(holdFilters,"Limpiar filtros",()=>{
        q="";customerSearch.value="";productPicker.reset();days="todos";status="todos";offset=0;draw();customerSearch.focus();
      },"mo-link");
    }
    const current=key=>active() && key===version;
    async function draw(){
      const key=++version;body.setAttribute("aria-busy","true");
      try{
        const productId=productPicker?.value;
        if(holds){
          const url=new URL(location.href);
          for(const [k,v] of [["articulo",productId],["estado",status==="todos"?"":status],["dias",days==="todos"?"":days]]){
            if(v)url.searchParams.set(k,v);else url.searchParams.delete(k);
          }
          if(url.searchParams.has("q") && url.searchParams.get("q")!==q)url.searchParams.delete("q");
          history.replaceState(history.state,"",url);
          holdState.value=status;holdDates.value=days;clearHolds.hidden=!q && !productId && status==="todos" && days==="todos";
        }
        const data=await api("panel/"+section,{estado:status,dias:days,q,offset,...(productId?{articulo:productId}:{}),...bookFilters?.values(),...MesaOrden.params(order)});
        if(!current(key))return;
        body.replaceChildren();
        const groups=data.estados,all=groups.reduce((n,g)=>n+g.registros,0);
        const pick=(s)=>{status=s;offset=0;draw();};
        const tiles=[[isMerch?"Artículos":"Documentos",fmt(all),null,()=>pick("todos")]];
        for(const s of def.states){
          const g=groups.find(x=>x.estado===s);if(!g)continue;
          const d=
            section==="apartados"?fmt(g.unidades)+" unidades":null;
          tiles.push([holds?holdLabel(s):states[s],fmt(g.registros),d,()=>pick(s)]);
        }
        metrics(body,tiles);
        distribution(body,"Distribución por estado",groups.map(g=>({key:g.estado,label:holds?holdLabel(g.estado):states[g.estado],value:g.registros})),{
          selected:status,onSelect:async value=>{
            status=value;offset=0;await draw();
            if(active())body.querySelector(value==="todos"?".mo-chart-bar":'.mo-chart-bar[aria-pressed="true"]')?.focus({preventScroll:true});
          }
        });
        const board=node(body,"section",null,"mo-board");node(board,"h2",def.list);
        if(!holds){
          const filters=node(board,"div",null,"mo-filter");
          const boardSearch=find(filters,def.search,q,value=>{q=value;offset=0;draw();});
          if(isMerch)productOptions(boardSearch,b=>section==="precios"?priceEditor(b.id,false):ctx.go("producto",{id:b.id}),()=>({...bookFilters.values(),alcance:"local"}));
          select(filters,"Estado",[["todos","Todos"],...groups.map(g=>[g.estado,states[g.estado]])],status,pick);
          if(!isMerch)select(filters,"Fecha de registro",dateOptions,days,d=>{days=d;offset=0;draw();});
        }
        if(!data.filas.length){
          node(board,"p",q||productId||status!=="todos"||days!=="todos"?"Sin coincidencias para estos filtros.":"Sin registros.","mo-empty");
          if(!holds && (q||status!=="todos"||days!=="todos"||Object.keys(bookFilters?.values()||{}).length))button(board,"Limpiar filtros",()=>{q="";days="todos";status="todos";offset=0;if(bookFilters)bookFilters.reset();else draw();});
        }else{
          const row=table(board,[...def.columns,"Acción"],[["titulo","estado",{key:"unidades",first:"desc"},{key:section==="apartados"?"fecha":"importe",first:"desc"},null],order,sortPanel]);
          data.filas.forEach(entry=>{
            const [name,stage,quantity,value,action]=row();node(name,"strong",entry.titulo);node(name,"small",entry.referencia);
            node(stage,"span",states[entry.estado],"mo-status");quantity.textContent=fmt(entry.unidades);
            value.textContent=section==="apartados"?day(entry.fecha):entry.importe==null?"Por verificar":ctx.money(entry.importe);
            button(action,rowAction(entry),()=>launch(entry),"mo-link");
            if(section==="catalogo")button(action,"Editar clasificación",()=>editBibliography(entry),"mo-link");
            if(section==="catalogo" && entry.estado!=="sin_precio")button(action,"Cambiar precio",()=>priceEditor(entry.id,false),"mo-link");
          });
          const total=status==="todos"?all:groups.filter(g=>status==="vigentes"?["activo","vence_pronto"].includes(g.estado):g.estado===status).reduce((n,g)=>n+g.registros,0);
          pagination(board,offset,data.filas.length,total,15,data.siguiente,v=>{offset=v;draw();});
        }
      }catch(e){if(current(key))retry(body,e,draw);}
      finally{if(current(key))body.removeAttribute("aria-busy");}
    }
    function modal(title){
      const dialog=node(base,"dialog",null,"mo-dialog"),bar=node(dialog,"div",null,"mo-head");
      node(bar,"h2",title).id="mo-dialog-title";dialog.setAttribute("aria-labelledby","mo-dialog-title");
      const close=button(bar,"Cerrar",()=>dialog.close());
      const content=node(dialog,"div"),notice=node(dialog,"p",null,"mo-note");notice.setAttribute("role","status");
      dialog.addEventListener("close",()=>{
        dialog.remove();
        if(host && active()){
          const url=new URL(location.href);
          if(url.searchParams.has("borrador") || url.searchParams.has("accion")){
            url.searchParams.delete("borrador");url.searchParams.delete("comparar");url.searchParams.delete("accion");history.replaceState(history.state,"",url);
          }
        }
      },{once:true});
      dialog.addEventListener("cancel",e=>{if(close.disabled)e.preventDefault();});
      dialog.showModal();return {dialog,content,notice,close};
    }
    function moneyInput(form,label,name,required=true){
      const x=formField(form,label,"text",name,required);x.inputMode="decimal";x.pattern="[0-9]{1,7}([.,][0-9]{1,2})?";x.placeholder="0.00";return x;
    }
    function asCents(input){
      if(!input.value.trim()&&!input.required)return null;
      const [whole,fraction=""]=input.value.trim().replace(",",".").split(".");
      return Number(whole)*100+Number(fraction.padEnd(2,"0"));
    }
    function formAction(m,form,label,handle){
      const save=node(form,"button",label,"mo-primary");save.type="submit";
      form.onsubmit=async e=>{
        e.preventDefault();if(m.close.disabled||!form.reportValidity())return;
        const controls=[...form.elements].filter(x=>!x.disabled);
        controls.forEach(x=>x.disabled=true);m.close.disabled=true;m.notice.textContent="Guardando…";
        try{await handle();}
        catch(err){if(active()&&m.dialog.open)m.notice.textContent=err.message;}
        finally{m.close.disabled=false;controls.forEach(x=>x.disabled=false);}
      };
    }
    async function editBibliography(row){
      const m=modal("Clasificación del artículo");node(m.content,"p",row.titulo);
      try{
        const data=await api("catalogo/bibliografia",{id:row.id});if(!active()||!m.dialog.open)return;
        const f=node(m.content,"form",null,"mo-entry-form"),read=bibliographyFields(f,data,api);
        formAction(m,f,"Guardar clasificación",async()=>{
          const edits=read();if(!Object.keys(edits).length){m.dialog.close();return;}
          await ctx.write("catalogo/bibliografia",{book:row.id,version:data.version,...edits});
          m.dialog.close();await draw();
        });
      }catch(err){if(m.dialog.open)m.notice.textContent=err.message;}
    }
    function createArticle(){
      const m=modal("Nuevo artículo"),f=node(m.content,"form",null,"mo-entry-form");
      const code=formField(f,"Código interno","text","code"),isbn=formField(f,"ISBN (opcional)","text","isbn",false);isbn.maxLength=32;
      const title=formField(f,"Título o nombre del artículo","text","title"),author=formField(f,"Autor (opcional)","text","author",false);
      const price=moneyInput(f,"Precio de lista (MXN)","price"),cost=moneyInput(f,"Costo conocido (MXN, opcional)","cost",false);
      const duplicate=node(f,"div",null,"mo-existing-product");
      duplicate.setAttribute("role","status");
      const inspect=book=>{
        duplicate.replaceChildren();
        node(duplicate,"span",book.title+" · "+book.code+" ");
        const link=node(duplicate,"a","Abrir ficha existente en otra pestaña");
        link.href="/app/producto?"+new URLSearchParams({id:book.id});link.target="_blank";link.rel="noopener";
      };
      for(const input of [code,isbn,title]){
        productOptions(input,inspect);
        input.addEventListener("input",()=>duplicate.replaceChildren());
      }
      const readBibliography=bibliographyFields(f,{},api);
      formAction(m,f,"Guardar artículo",async()=>{
        const result=await ctx.write("catalogo/alta",{code:code.value.trim(),isbn:isbn.value.trim()||null,title:title.value.trim(),author:author.value.trim(),price:asCents(price),cost:asCents(cost),...readBibliography()});
        if(!active()||!m.dialog.open)return;
        const name=title.value.trim();q=code.value.trim();status="todos";offset=0;
        f.remove();m.notice.textContent="Artículo registrado · "+name;button(m.content,"Revisar precio",()=>{m.dialog.close();priceEditor(result.id,false);});
        await draw();
      });code.focus();
    }
    function promotionSearch(){
      const m=modal("Programar descuento"),list=node(m.content,"div");let rev=0;
      const input=find(m.content,"Título, autor, ISBN o código","",async term=>{
        const version=++rev;if(!term)return;m.notice.textContent="Consultando artículos…";list.replaceChildren();
        try{
          const result=await api("catalogo",{q:term,saldo:"local"});
          if(!active()||!m.dialog.open||version!==rev)return;
          m.notice.textContent=result.length?"":"Sin coincidencias.";
          for(const r of result){
            const row=node(list,"div",null,"mo-match");node(row,"span",r.title+" · "+r.code);
            button(row,"Seleccionar",()=>{m.dialog.close();priceEditor(r.id,true);});
          }
        }catch(err){if(m.dialog.open&&version===rev)m.notice.textContent=err.message;}
      });
      input.addEventListener("input",()=>{++rev;list.replaceChildren();m.notice.textContent="";});
      productOptions(input,b=>{m.dialog.close();priceEditor(b.id,true);},()=>({alcance:"local"}));
      m.content.append(list);input.focus();
    }
    async function priceEditor(id,promotion){
      const m=modal(promotion?"Programar descuento":"Revisar precio");
      m.notice.textContent="Consultando precio…";
      async function load(){
        try{
          const b=await api("panel/precios/articulo",{id});
          if(!active()||!m.dialog.open)return;
          m.content.replaceChildren();m.notice.textContent="";const previous=b.list_price??b.price;
          node(m.content,"h3",b.title+" · "+b.code);
          const dl=node(m.content,"dl");for(const [label,val] of [["Precio de lista",previous],["Precio vigente",b.price]]){
            node(dl,"dt",label);node(dl,"dd",val==null?"Sin precio registrado":ctx.money(val));
          }
          const tabs=node(m.content,"div",null,"mo-tabs");
          for(const [label,discount] of [["Cambiar precio de lista",false],["Descuento por período",true]]){
            button(tabs,label,()=>{if(!m.close.disabled){promotion=discount;renderFields();}},"mo-tab").dataset.discount=discount;
          }
          const f=node(m.content,"form",null,"mo-entry-form");
          function renderFields(){
            f.replaceChildren();
            for(const t of tabs.children)t.setAttribute("aria-pressed",String(t.dataset.discount===String(promotion)));
            if(promotion&&previous==null){node(f,"p","Registre primero el precio de lista.");return;}
            const price=moneyInput(f,promotion?"Precio promocional (MXN)":"Nuevo precio de lista (MXN)","price");
            const start=promotion&&formField(f,"Desde (hora local)","datetime-local","starts"),end=promotion&&formField(f,"Hasta (hora local)","datetime-local","ends");
            const reason=formField(f,"Motivo","text","reason");
            formAction(m,f,promotion?"Programar descuento":"Guardar precio",async()=>{
              const amount=asCents(price),payload={book:id,price:amount,reason:reason.value.trim()};
              if(promotion){
                payload.starts=new Date(start.value).toISOString();payload.ends=new Date(end.value).toISOString();
                if(amount>=previous||payload.starts>=payload.ends||new Date(end.value)<=new Date())throw Error("Revise el precio promocional y su período.");
              }else payload.previous=previous;
              const action=promotion?"catalogo/descuentos":"catalogo/precios";
              try{await ctx.write(action,payload);}catch(err){
                if(err.status===409 && !m.content.querySelector(".mo-reload-price"))button(m.content,"Volver a consultar el precio",load,"mo-btn mo-reload-price");throw err;
              }
              if(!active()||!m.dialog.open)return;
              const message=promotion?"Descuento registrado":"Precio actualizado";
              await load();if(m.dialog.open)m.notice.textContent=message+" · "+ctx.money(amount);await draw();
            });
            price.focus();
          }
          renderFields();
        }catch(err){if(active()&&m.dialog.open)m.notice.textContent=err.message;}
      }
      return load();
    }
    async function draftReview(id){
      const m=modal("Revisar borrador");m.notice.textContent="Consultando borrador…";
      try{
        if(!/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(id))throw Error("Folio de borrador inválido.");
        const rows=await api("compras/borradores",{q:id});
        if(!active()||!m.dialog.open)return;
        const draft=rows.find(r=>r.id===id);if(!draft)throw Error("Borrador no disponible.");
        if(draft.origen==="reposicion")return MesaRevisionPedido.mount(ctx,m,draft);
        const pending=ctx.pendingWrite();
        const compare=(supplier)=>{
          const u=new URL(location.href);u.searchParams.set("comparar","1");history.replaceState(history.state,"",u);
          return MesaRevisionPedido.mount(ctx,m,draft,{manual:true,supplier,back:plain});
        };
        function plain(supplierValue=""){
          const u=new URL(location.href);u.searchParams.delete("comparar");history.replaceState(history.state,"",u);
          m.content.replaceChildren();m.notice.textContent="";
          const dl=node(m.content,"dl");
          for(const [k,v] of [["Folio",id],["Operador",draft.operator],["Registro",day(draft.at)],["Origen","Borrador sin sugerencia guardada"]]){
            node(dl,"dt",k);node(dl,"dd",v);
          }
          if(!draft.order_id)button(m.content,"Comparar con reposición actual",()=>compare(supplier.value),"mo-link");
          const row=table(m.content,["Artículo","Por pedir"],"local");
          for(const l of draft.items){
            const c=row();node(c[0],"strong",l.title);node(c[0],"small",l.code);c[1].textContent=fmt(l.quantity);
          }
          if(draft.order_id){button(m.content,"Abrir pedido emitido",()=>ctx.go("pedidos-proveedor",{id:draft.order_id}));return;}
          const f=node(m.content,"form",null,"mo-entry-form"),supplier=formField(f,"Proveedor del pedido","text","supplier");supplier.value=supplierValue;
          formAction(m,f,"Aprobar y emitir pedido",async()=>{
            const order=await ctx.write("compras/pedidos",{draft:id,supplier:supplier.value.trim()});
            if(!active()||!m.dialog.open)return;
            m.dialog.close();ctx.go("pedidos-proveedor",{id:order.id});
          });
        }
        if(ctx.params.get("comparar")==="1" || (pending?.body?.draft===id && pending.body.revision_reposicion))return compare();
        plain();
      }catch(err){if(active()&&m.dialog.open)m.notice.textContent=err.message;}
    }
    async function orderDetail(id,updated){
      const {dialog,content,notice,close}=modal("Detalle del pedido");
      const canReceive=["gerencia","almacen"].includes(role);
      function view(order,receipt){
        content.replaceChildren();notice.textContent=receipt?"Recepción registrada · "+receipt:"";
        const dl=node(content,"dl");
        const remaining=order.lines.reduce((sum,l)=>sum+l.pending,0);
        for(const [label,v] of [["Proveedor",order.supplier],["Folio de pedido",order.id],["Estado",order.state==="recibido"?"Recibido":order.lines.some(l=>l.received>0)?"Recepción parcial":"Por recibir"],["Unidades pendientes",fmt(remaining)]]){
          node(dl,"dt",label);node(dl,"dd",v);
        }
        const form=node(content,"form",null,"mo-order-form"),editable=canReceive && order.state==="abierto" && remaining>0;
        const insert=table(form,["Artículo","Pedidas","Recibidas","Pendientes",...(editable?["Recibidas ahora"]:[])],"local");
        const inputs=[];
        for(const l of order.lines){
          const c=insert();node(c[0],"strong",l.title);node(c[0],"small",l.code);
          [l.ordered,l.received,l.pending].forEach((val,i)=>c[i+1].textContent=fmt(val));
          if(editable && l.pending>0){
            const field=node(c[4],"input");field.type="number";field.min=0;field.max=Math.min(9999,l.pending);field.step=1;field.value=0;field.required=true;
            field.setAttribute("aria-label","Recibidos ahora · "+l.title+" · "+l.code);
            inputs.push([l.book,field]);
          }else if(editable)c[4].textContent="—";
        }
        if(editable){
          const source=node(content,"a","Recibir desde PDF o Excel","mesa-button");source.href="/app/inventario?"+new URLSearchParams({vista:"importar",pedido:order.id});
          form.before(source);
          const fill=button(form,"Completar cantidades pendientes",()=>{for(const [,f] of inputs)f.value=f.max;validate();});
          const ref=node(node(form,"label","Referencia de remisión del proveedor","mo-field"),"input");
          ref.id="mo-receipt-reference";ref.required=true;ref.maxLength=240;ref.autocomplete="off";
          const save=node(form,"button","Registrar recepción","mo-primary");save.type="submit";
          function validate(){
            save.disabled=close.disabled || !ref.value.trim() || !inputs.some(([,f])=>f.valueAsNumber>0) || !inputs.every(([,f])=>f.validity.valid);
          }
          form.oninput=validate;validate();
          form.onsubmit=async e=>{
            e.preventDefault();if(close.disabled || save.disabled || !form.reportValidity())return;
            const lines=inputs.filter(([,f])=>f.valueAsNumber>0).map(([book,f])=>({book,quantity:f.valueAsNumber}));
            close.disabled=fill.disabled=save.disabled=true;ref.disabled=true;inputs.forEach(([,f])=>f.disabled=true);notice.textContent="Registrando recepción…";
            try{
              const result=await ctx.write("compras/recepciones",{purchase_order:id,reference:ref.value.trim(),lines});
              if(!active()||!dialog.open)return;
              close.disabled=false;view(result.pedido,result.documento);await updated();
            }catch(err){
              if(active()&&dialog.open){
                notice.textContent=err.message;
                if(err.codigo==="REFERENCIA_RECEPCION_DUPLICADA")MesaRecepcionDuplicada.mostrar(notice,err.recepcionExistente);
                else if(err.status===409)button(notice,"Actualizar pedido",load);
              }
            }finally{
              close.disabled=fill.disabled=ref.disabled=false;inputs.forEach(([,f])=>f.disabled=false);validate();
            }
          };
        }
        if(order.receipts.length){
          node(content,"h3","Recepciones del pedido");const row=table(content,["Remisión del proveedor","Folio de recepción"],"local");
          for(const entry of order.receipts){
            const c=row();c[0].textContent=entry.reference;c[1].textContent=entry.document;
            if(entry.import_id && canReceive){const attachment=node(c[1],"a","Ver documento del proveedor","mo-link");attachment.href="/app/inventario?"+new URLSearchParams({vista:"importar",id:entry.import_id});}
            if(canReceive)button(c[1],"Imprimir etiquetas",()=>stockLabels.batch(entry.document,ctx.api,ctx.money,{autoPrint:true}).catch(err=>{notice.textContent=err.message;}));
          }
        }
      }
      async function load(){
        notice.textContent="Consultando pedido…";
        try{const result=await api("compras/pedidos/"+encodeURIComponent(id));if(active()&&dialog.open)view(result);}
        catch(err){if(active()&&dialog.open)notice.textContent=err.message;}
      }
      return load();
    }
    if(section==="apartados" && /^[0-9a-f-]{36}$/i.test(ctx.params.get("apartado")||""))holdDetail(ctx.params.get("apartado"));
    function lineDocument(reserve){
      const {dialog,content,notice,close}=modal(reserve?"Nuevo apartado":"Nuevo borrador de pedido");
      const chosen=new Map();let searchVersion=0,pendingPicks=0;
      const search=node(content,"form",null,"mo-find");
      const field=node(node(search,"label","Título, autor, ISBN o código"),"input");field.type="search";field.required=true;field.maxLength=120;field.id=reserve?"mo-hold-search":"mo-draft-search";
      node(search,"button","Buscar","mo-btn").type="submit";
      const matches=node(content,"div",null,"mo-matches"),f=node(content,"form",null,"mo-hold-form"),lines=node(f,"div",null,"mo-lines");
      function input(caption,type,id){const x=node(node(f,"label",caption,"mo-field"),"input");x.type=type;x.required=true;x.id=id;return x;}
      const ref=reserve&&input("Referencia del cliente","text","mo-hold-ref");if(ref)ref.maxLength=240;
      const expiry=reserve&&input("Vencimiento (hora local)","datetime-local","mo-hold-expiry");
      const save=node(f,"button",reserve?"Reservar ejemplares":"Guardar borrador","mo-primary");save.type="submit";save.disabled=true;
      const canSave=()=>{save.disabled=!chosen.size || pendingPicks>0 || close.disabled;};
      function clearSearch(){matches.replaceChildren();field.value="";field.focus();}
      function add(book){
        const previous=chosen.get(book.id);
        if(previous){
          if(Number(previous.value)<Number(previous.max))previous.stepUp();
          else notice.textContent="Se alcanzó el máximo disponible.";
        }else{
          const line=node(lines,"div",null,"mo-line");
          const units=node(node(line,"label",book.title+" · "+book.code,"mo-field"),"input");
          units.type="number";units.min=1;units.max=reserve?Math.min(9999,book.quantity):9999;units.value=1;units.step=1;units.required=true;
          node(line,"small",fmt(book.quantity)+" disponibles");button(line,"Quitar",()=>{chosen.delete(book.id);line.remove();canSave();});
          chosen.set(book.id,units);canSave();
        }
      }
      field.addEventListener("input",()=>{++searchVersion;matches.replaceChildren();notice.textContent="";});
      productOptions(field,async chosenBook=>{
        if(close.disabled)return;
        ++searchVersion;pendingPicks++;canSave();clearSearch();notice.textContent="Consultando existencias…";
        try{
          const book=await api("catalogo/producto",{id:chosenBook.id});
          if(!active() || !dialog.open)return;
          if(reserve && book.quantity<1){notice.textContent=book.title+" · Sin unidades disponibles para apartar.";return;}
          notice.textContent="";add(book);
        }catch(err){if(active() && dialog.open)notice.textContent=err.message;}
        finally{pendingPicks--;canSave();}
      });
      search.onsubmit=async e=>{
        e.preventDefault();const seq=++searchVersion,term=field.value.trim();if(!term)return;
        notice.textContent="Buscando…";matches.replaceChildren();
        try{
          const found=await api("catalogo",{q:term});if(!active()||!dialog.open||seq!==searchVersion)return;
          notice.textContent=found.length?"":"Sin coincidencias.";
          for(const b of found){
            const row=node(matches,"div",null,"mo-match");node(row,"span",b.title+" · "+b.code+" · "+fmt(b.quantity)+" disponibles");
            button(row,"Agregar",()=>{add(b);clearSearch();}).disabled=reserve&&b.quantity<1;
          }
        }catch(err){if(active()&&dialog.open&&seq===searchVersion)notice.textContent=err.message;}
      };
      f.onsubmit=async e=>{
        e.preventDefault();if(close.disabled||pendingPicks||!chosen.size)return;
        const payload={lines:[...chosen].map(([book,units])=>({book,quantity:Number(units.value)}))};
        if(reserve){
          const end=new Date(expiry.value);
          if(!Number.isFinite(end.getTime())||end<=new Date()){notice.textContent="Seleccione un vencimiento futuro.";expiry.focus();return;}
          payload.expires_at=end.toISOString();payload.customer_ref=ref.value.trim();
          if(!payload.customer_ref){ref.focus();return;}
        }
        save.disabled=true;close.disabled=true;notice.textContent=reserve?"Registrando apartado…":"Guardando borrador…";
        try{
          const saved=await ctx.write(reserve?"apartados":"compras/borradores",payload);if(!active()||!dialog.open)return;
          dialog.close();
          if(!reserve){ctx.go("pedidos-proveedor",{vista:"borradores",borrador:saved.id});return;}
          q=payload.customer_ref;customerSearch.value=q;productPicker.reset();status="todos";days="todos";offset=0;await draw();
          if(active())holdDetail(saved.id);
        }catch(err){if(dialog.open)notice.textContent=err.message;}
        finally{save.disabled=false;close.disabled=false;}
      };
      field.focus();
    }
    async function holdDetail(id,updated){
      const m=modal("Detalle del apartado"),{dialog,content,notice,close}=m;
      const visible=()=>active()&&dialog.open;
      const refreshBoard=()=>updated?updated():draw();
      const holdPath="apartados/"+encodeURIComponent(id);
      function showTicket(ticket){
        content.replaceChildren();notice.textContent="";
        const receipt=node(content,"section",null,"mo-hold-ticket");
        node(receipt,"h3","Anaquel · Ticket de venta");
        if(AnaquelTicketBarcode.practiceLabel)node(receipt,"p",AnaquelTicketBarcode.practiceLabel);
        node(receipt,"p","Folio "+ticket.id);
        node(receipt,"p",new Date(ticket.at).toLocaleString("es-MX"));
        node(receipt,"p","Cajero: "+ticket.cashier);
        node(receipt,"p","Apartado entregado · "+id);
        for(const l of ticket.lines)node(receipt,"p",l.title+" · "+l.code+" · "+l.quantity+" × "+ctx.money(l.price)+" = "+ctx.money(l.quantity*l.price));
        for(const pay of ticket.payments){
          const method=pay.method==="efectivo"?"Efectivo":"Tarjeta"+({debito:" de débito",credito:" de crédito"}[pay.tarjeta_tipo]||"");
          node(receipt,"p",method+" "+ctx.money(pay.amount));
          if(pay.method==="tarjeta"&&pay.referencia_terminal)node(receipt,"p","Voucher de cobro "+pay.referencia_terminal);
        }
        for(const [label,amount] of AnaquelTicketBarcode.cashDetails(ticket,ctx.money))node(receipt,"p",label+" "+amount);
        node(receipt,"strong","Total "+ctx.money(ticket.total));
        AnaquelTicketBarcode.append(receipt,ticket.id);
        button(content,"Imprimir ticket",()=>window.print());
      }
      async function checkout(previous,message="",tender={}){
        content.replaceChildren();notice.textContent="Consultando el apartado y su turno…";
        let h,shift;
        try{
          const [hold,summary]=await Promise.all([api(holdPath),api("turno")]);
          h=hold;shift=summary.turno;
        }catch(err){
          if(visible()){notice.textContent=err.message;button(content,"Volver a consultar",()=>checkout(previous,message,tender));}
          return;
        }
        if(!visible())return;
        notice.textContent="";
        if(h.state!=="activo"||h.closed_at){
          await show();if(visible())notice.textContent=message||"El apartado ya no está disponible para entrega.";return;
        }
        node(content,"h3","Cobrar apartado · "+h.customer_ref);
        if(!shift){
          node(content,"p","Abra un turno con su cuenta para cobrar este apartado.");
          button(content,"Abrir turno en Punto de venta",()=>ctx.work("caja"),"mo-primary");
          button(content,"Actualizar turno",()=>checkout(h));return;
        }
        if(h.lines.some(l=>l.price==null && !l.precio_abierto)){
          node(content,"p","Gerencia debe registrar el precio de todos los artículos antes del cobro.");
          button(content,"Actualizar precios",()=>checkout(h));return;
        }
        const old=new Map(previous.lines.map(l=>[l.book,l]));
        const changed=h.lines.some(l=>old.get(l.book)?.price!==l.price || !!old.get(l.book)?.precio_abierto!==!!l.precio_abierto || old.get(l.book)?.precio_abierto_revision!==l.precio_abierto_revision);
        if(changed||message)node(content,"p",changed?"Cambió el precio del apartado. Revise las partidas y confirme el nuevo total.":message,"mo-error").setAttribute("role","alert");
        const row=table(content,changed?["Artículo","Unidades","Precio anterior","Precio vigente","Importe"]:["Artículo","Unidades","Precio vigente","Importe"],"local");
        const openFields=[],items=[];
        const formId="checkout-hold-"+id;
        for(const l of h.lines){
          const cells=row();cells[0].textContent=l.title;cells[1].textContent=l.quantity;
          const prior=old.get(l.book);
          if(changed)cells[2].textContent=prior?.precio_abierto?"Precio abierto":prior?.price==null?"Por verificar":ctx.money(prior.price);
          const priceCell=cells[cells.length-2],amountCell=cells[cells.length-1];
          const item={book:l.book,quantity:l.quantity,price:l.precio_abierto?null:l.price};items.push(item);
          if(l.precio_abierto){
            item.precio_abierto_revision=l.precio_abierto_revision;
            const input=moneyInput(priceCell,"Precio por unidad (MXN)","precio-"+l.book);
            input.setAttribute("aria-label","Precio por unidad de "+l.title+" en MXN");input.setAttribute("form",formId);input.placeholder="";
            openFields.push({input,item,amountCell});
          }else{priceCell.textContent=ctx.money(l.price);amountCell.textContent=ctx.money(l.quantity*l.price);}
        }
        let total;const totalLabel=node(content,"strong","");
        function syncPrices(){
          for(const {input,item,amountCell} of openFields){
            const val=asCents(input);
            item.price=input.validity.valid && Number.isInteger(val) && val>0?val:null;
            amountCell.textContent=item.price==null?"Pendiente":ctx.money(item.quantity*item.price);
          }
          total=items.some(l=>l.price==null)?null:items.reduce((sum,l)=>sum+l.price*l.quantity,0);
          totalLabel.textContent=total==null?"Ingrese los precios abiertos para calcular el total.":"Total por cobrar "+ctx.money(total);
        }
        syncPrices();
        const form=node(content,"form",null,"mo-checkout");form.id=formId;
        const mode=select(form,"Medio de pago",[["efectivo","Efectivo"],["tarjeta","Tarjeta"],["mixto","Efectivo y tarjeta"]],tender.mode||"efectivo",update);
        mode.name="mode";
        const card=moneyInput(form,"Importe en tarjeta (MXN)","card");
        const cardType=select(form,"Tipo de tarjeta",[["","Sin clasificar"],["debito","Débito"],["credito","Crédito"]],tender.cardType||"",()=>{});
        cardType.name="cardType";
        const ref=node(node(form,"label","Folio del voucher de cobro (opcional)","mo-field"),"input");
        ref.name="referencia_terminal";ref.maxLength=64;ref.autocomplete="off";ref.spellcheck=false;
        const received=moneyInput(form,"Efectivo recibido (MXN, opcional)","received",false);
        card.value=tender.card||"";received.value=tender.received||"";
        const breakdown=node(form,"output");breakdown.setAttribute("aria-live","polite");
        function portions(){
          if(total==null)throw Error("Ingrese un precio por unidad mayor a cero para cada artículo de precio abierto.");
          if(mode.value==="efectivo")return {efectivo:total};
          if(mode.value==="tarjeta")return {tarjeta:total};
          const part=asCents(card);
          if(!Number.isSafeInteger(part)||part<=0||part>=total)throw Error("La parte en tarjeta debe ser mayor a cero y menor al total.");
          return {tarjeta:part,efectivo:total-part};
        }
        function update(){
          card.parentElement.hidden=card.disabled=mode.value!=="mixto";
          cardType.parentElement.hidden=cardType.disabled=mode.value==="efectivo";
          let hasCard=false;try{hasCard=portions().tarjeta>0;}catch{}
          ref.parentElement.hidden=ref.disabled=!hasCard;
          if(!hasCard)ref.value="";
          received.parentElement.hidden=received.disabled=mode.value==="tarjeta";
          try{
            const payments=portions(),cash=payments.efectivo||0,change=received.disabled?0:(asCents(received)??cash)-cash;
            cardTypes.slipFields(payments.tarjeta,ref.value);
            if((!card.disabled&&!card.validity.valid)||(!received.disabled&&!received.validity.valid))throw Error("Use un importe en pesos con hasta dos decimales.");
            breakdown.textContent="Efectivo "+ctx.money(cash)+" · Tarjeta "+ctx.money(payments.tarjeta||0)+(received.disabled||!received.value.trim()||cash<=0?"":change<0?" · Faltan "+ctx.money(-change):" · Cambio "+ctx.money(change));
          }catch(err){breakdown.textContent=err.message;}
        }
        mode.onchange=cardType.onchange=card.oninput=()=>{ref.value="";update();};
        for(const {input} of openFields)input.oninput=()=>{ref.value="";syncPrices();update();};
        received.oninput=ref.oninput=update;update();
        formAction(m,form,changed?"Aceptar precios y cobrar":"Confirmar cobro y entrega",async()=>{
          const payments=portions();
          const tender=payments.efectivo>0?asCents(received):null;
          if(tender!=null && tender<payments.efectivo)throw Error("El efectivo recibido es insuficiente.");
          const request={hold:id,shift:shift.id,items,payments,...cardTypes.slipFields(payments.tarjeta,ref.value)};
          if(tender!=null)request.efectivo_recibido=tender;
          if(payments.tarjeta>0&&cardType.value)request.tarjeta_tipo=cardType.value;
          let ticket;
          try{ticket=await ctx.write("apartados/entregar",request);}
          catch(err){
            if(err.status===409&&visible()){
              await checkout(h,err.message,{mode:mode.value,card:card.value,cardType:cardType.value,received:received.value});return;
            }
            throw err;
          }
          if(!visible())return;
          showTicket(ticket);await refreshBoard();
        });
        (openFields[0]?.input||mode).focus();
      }
      async function show(){
        notice.textContent="Consultando…";
        try{
          const h=await api(holdPath);if(!visible())return;
          content.replaceChildren();notice.textContent="";
          const dl=node(content,"dl");for(const [label,v] of [["Referencia del cliente",h.customer_ref],["Folio",h.id],["Estado",states[h.state]||h.state],["Vencimiento",new Date(h.expires_at).toLocaleString("es-MX")]]){
            node(dl,"dt",label);node(dl,"dd",v);
          }
          const row=table(content,["Artículo","Código","Unidades"],"local");
          for(const l of h.lines){const c=row();[l.title,l.code,l.quantity].forEach((v,i)=>c[i].textContent=v);}
          if(h.sale&&(role==="gerencia"||role==="caja"&&h.closed_by===ctx.member.operator)){
            button(content,"Ver ticket de entrega",async()=>{
              try{const sale=await api("ventas/"+encodeURIComponent(h.sale));if(visible())showTicket(sale);}
              catch(err){if(visible())notice.textContent=err.message;}
            },"mo-primary");
          }
          if(!["gerencia","caja"].includes(role)||h.closed_at)return;
          if(h.state==="activo")button(content,"Cobrar y entregar",()=>checkout(h),"mo-primary");
          const expired=h.state==="vencido",confirm=node(content,"details",null,"mo-release");
          node(confirm,"summary",expired?"Cerrar vencimiento":"Liberar ejemplares");
          node(confirm,"p",expired?"Se cerrará el registro de la reserva vencida.":"Los ejemplares quedarán disponibles para venta.");
          const release=button(confirm,expired?"Confirmar cierre":"Confirmar liberación",async()=>{
            if(close.disabled)return;release.disabled=close.disabled=true;
            try{
              await ctx.write("apartados/liberar",{hold:h.id});if(!active()||!dialog.open)return;
              await show();if(visible())await refreshBoard();
            }catch(err){if(dialog.open)notice.textContent=err.message;}
            finally{release.disabled=close.disabled=false;}
          });
        }catch(err){if(active()&&dialog.open)notice.textContent=err.message;}
      }
      return show();
    }
    function documents(){
      heading(base,"Documentos");
      const allowed=["compras","apartados"].filter(s=>roles[s].includes(role));
      let term=ctx.params?.get("q")||"",kind="todos",request=0;
      const filters=node(base,"div",null,"mo-filter mo-board");
      find(filters,"Folio, referencia o proveedor",term,v=>{term=v;load();});
      select(filters,"Área",[["todos","Todas"],...allowed.map(s=>[s,defs[s].title])],kind,v=>{kind=v;load();});
      const feed=node(base,"div",null,"mo-documents");
      async function load(){
        const stamp=++request;feed.replaceChildren();
        for(const s of allowed.filter(s=>kind==="todos"||s===kind)){
          const group=node(feed,"section",null,"mo-board");node(group,"h2",defs[s].title);
          const list=node(group,"div");let page=0,sort=null,serial=0;
          async function pageOf(offset){
            page=offset;const local=++serial;list.setAttribute("aria-busy","true");
            try{
              const data=await api("panel/"+s,{q:term,offset:page,...MesaOrden.params(sort)});if(!active()||request!==stamp||local!==serial)return;
              list.replaceChildren();
              if(data.filas.length){
                const insert=table(list,["Documento","Folio","Estado","Acción"],[["titulo","id","estado",null],sort,(key,dir)=>{sort={key,dir};return pageOf(0);}]);
                for(const row of data.filas){
                  const [heading,folio,status,action]=insert();node(heading,"strong",row.titulo);
                  if(row.referencia!==row.id)node(heading,"small",row.referencia);
                  folio.textContent=row.id;node(status,"span",states[row.estado],"mo-status");
                  button(action,rowAction(row),()=>launch(row,s,()=>pageOf(offset)),"mo-link");
                }
              }else node(list,"p",term?"Sin documentos que coincidan.":"Sin documentos en esta área.","mo-empty");
              pagination(list,offset,data.filas.length,data.estados.reduce((n,g)=>n+g.registros,0),15,data.siguiente,pageOf);
            }catch(e){if(active() && request===stamp && local===serial)retry(list,e,()=>pageOf(offset));}
            finally{if(active() && request===stamp && local===serial)list.removeAttribute("aria-busy");}
          }
          pageOf(0);
        }
      }
      return load();
    }
    function supplierMovement(id){
      const m=modal("Documento de inventario");
      async function page(offset){
        m.notice.textContent="Consultando documento…";m.content.replaceChildren();
        try{
          const d=await api("informes/fuentes/inventario",{id,offset});
          if(!active()||!m.dialog.open)return;
          const isReturn=["devolucion_proveedor","consignacion_devolucion"].includes(d.kind);
          m.dialog.querySelector("h2").textContent=isReturn?"Devolución a proveedor":"Recepción de mercancía";
          const facts=node(m.content,"dl");
          for(const [name,value] of [["Folio",d.id],["Referencia",d.reference],["Proveedor",d.proveedor],["Zona de inventario",MesaNav.stockZone(d.location)],["Fecha de registro",day(d.at)]]){
            if(value==null)continue;node(facts,"dt",name);node(facts,"dd",value);
          }
          MesaImportarInventario.original(ctx,m.content,d.importacion_proveedor);
          if(isReturn)MesaComprobanteDevolucion.mount(m.content,ctx,d.id);
          if(d.movimientos.length){
            const line=table(m.content,["Artículo","Código","Variación en unidades"],"local");
            for(const movement of d.movimientos){const c=line();c[0].textContent=movement.title;c[1].textContent=movement.code;c[2].textContent=fmt(movement.delta);}
          }
          pagination(m.content,offset,d.movimientos.length,null,50,d.siguiente!=null,page);
          m.notice.textContent="";
        }catch(err){if(active()&&m.dialog.open){m.notice.textContent=err.message;button(m.content,"Volver a consultar",()=>page(offset));}}
      }
      page(0);
    }
    function reports(){
      heading(base,"Informes");
      const financial=role==="gerencia"||role==="contabilidad";
      const options=[...(financial?[["ventas","Ventas y devoluciones"],["caja","Arqueo de caja"],["margen","Margen bruto"]]:[]),
        ["valoracion","Valoración del inventario"],["saldos_negativos","Saldos físicos negativos"],["rotacion","Rotación"],["antiguedad","Antigüedad"]];
      const dateFmt=new Intl.DateTimeFormat("sv-SE",{timeZone:"America/Mexico_City"});
      const today=new Date();let from=dateFmt.format(new Date(today.getTime()-29*864e5)),to=dateFmt.format(today);
      const supplied=ctx.params?.get("tipo");
      const datesInLink=["desde","hasta"].map(k=>ctx.params?.get(k));
      let customPeriod=datesInLink.every(v=>/^\d{4}-\d{2}-\d{2}$/.test(v)) && datesInLink[0]<=datesInLink[1];
      if(customPeriod)[from,to]=datesInLink;
      const covers=[["todos","Todos los saldos"],["con_costo","Existencias con costo"],["sin_costo","Existencias sin costo"],["deficit","Saldos físicos negativos"]];
      let coverage=supplied==="valoracion"?(covers.find(([key])=>key===ctx.params?.get("cobertura"))?.[0]||"todos"):"todos";
      const balanceChoices=[["actual","Saldo negativo hoy"],["apertura","Saldo negativo en la apertura"],["regularizados","Apertura negativa, hoy en cero o positivo"]];
      const balanceEmpty={actual:"No hay artículos con saldo negativo hoy.",apertura:"No hay artículos con saldo de apertura negativo.",regularizados:"No hay artículos con apertura negativa y saldo actual en cero o positivo."};
      let balanceMoment=supplied==="saldos_negativos" && balanceChoices.some(([key])=>key===ctx.params.get("momento"))?ctx.params.get("momento"):"actual";
      const linkedReports=["rotacion","antiguedad","margen","saldos_negativos"];
      const marginChoices=[["todos","Todas","partidas"],["con_costo","Con costo registrado","partidas_con_costo"],["sin_costo","Sin costo registrado","partidas_sin_costo"]];
      let marginCoverage=supplied==="margen"?(marginChoices.find(([key])=>key===ctx.params.get("cobertura"))?.[0]||"todos"):"todos";
      let marginBasis=supplied==="margen" && ctx.params.get("base")==="capturado"?"capturado":"acuerdos";
      const ageBands=[["hasta_30","Hasta 30 días"],["dias_31_a_90","31–90 días"],["mas_de_90","Más de 90 días"],["edad_desconocida","Edad desconocida"]];
      const ageChoices=[["con_existencias","Artículos con existencias"],...ageBands,["deficit","Artículos con déficit"],["todos","Todos los artículos"]];
      let ageBand=ageChoices.find(([key])=>key===ctx.params?.get("tramo"))?.[0]||"con_existencias",ageSummary=null;
      function ageSort(band){
        if(band==="todos")return {key:"titulo",dir:"asc"};
        return {key:ageBands.some(([key])=>key===band)?band:"unidades",dir:band==="deficit"?"asc":"desc"};
      }
      let reportSort=null,closeDraft=null;
      let view=options.some(o=>o[0]===supplied)?supplied:options[0][0],offset=0,rev=0;
      const choose=node(base,"div",null,"mo-report-picker");
      if(financial){const vouchers=node(choose,"a","Vales del archivo","mo-tab");vouchers.href="/app/informes?tipo=vales_archivo";const link=node(choose,"a","Solicitudes de tickets anteriores","mo-tab");link.href="/app/informes?tipo=devoluciones_archivo";}
      const filters=node(base,"form",null,"mo-filter");
      const inputs=["Desde","Hasta"].map((s,i)=>{const x=node(node(filters,"label",s,"mo-field"),"input");x.type="date";x.required=true;x.value=i?to:from;return x;});
      const slipField=node(filters,"label","Folio exacto de terminal","mo-field");
      const slipInput=node(slipField,"input");slipInput.type="search";slipInput.maxLength=64;slipInput.autocomplete="off";slipInput.placeholder="Como aparece en el comprobante";
      let slip="",slipError="";
      try{slip=cardTypes.slip(ctx.params?.get("referencia_terminal")||"");}catch(error){slipError=error.message;}
      slipInput.value=slip;slipInput.oninput=()=>slipInput.setCustomValidity("");
      const costBasis=select(filters,"Costo para calcular el margen",[["acuerdos","Usar acuerdos de consignación"],["capturado","Usar costo de catálogo al vender"]],marginBasis,key=>{
        marginBasis=key;offset=0;load();
      });
      costBasis.dataset.marginBasis="";
      const apply=node(filters,"button","Aplicar filtros","mo-btn");apply.type="submit";
      const turnoverFilters=node(base,"section",null,"mo-turnover-filters");
      turnoverFilters.setAttribute("aria-label","Filtrar rotación por producto");turnoverFilters.hidden=true;
      const turnoverKeys=["q","articulo","titulo","autor","categoria","distribuidor","editorial","area","subcategoria"];
      let turnoverBooks,turnoverField,turnoverChip,exact="",term="";
      const defaultTurnoverSort={key:"proporcion_vendida",dir:"desc"};
      const percentage=new Intl.NumberFormat("es-MX",{style:"percent",maximumFractionDigits:2});
      const body=node(base,"div");
      const columns={
        ventas:[["at","Fecha y hora"],["tipo","Operación"],["medio","Medio"],["centavos","Importe"],["documento","Folio"]],
        caja:[["cajero","Cajero"],["apertura","Apertura"],["esperado","Efectivo esperado"],["contado","Efectivo contado"],["terminal_reportado","Terminal reportada"],["terminal_diferencia","Diferencia de terminal"]],
        margen:[["at","Fecha y hora"],["titulo","Artículo"],["unidades","Unidades"],["precio_unitario","Precio unitario"],["costo_unitario","Costo unitario"],["margen_centavos","Utilidad bruta"]],
        valoracion:[["titulo","Artículo"],["unidades","Existencias"],["valor_centavos","Valor"]],
        saldos_negativos:[["titulo","Artículo"],["codigo","Código"],["saldo_apertura","Apertura"],["unidades","Saldo actual"],["variacion_desde_apertura","Variación"]],
        rotacion:[["titulo","Artículo"],["proporcion_vendida","% vendido"],["venta_neta","Vendidas netas"],["recibido","Recibidas"],["stock_inicial","Saldo anterior"],["stock_actual","Saldo actual"]],
        antiguedad:[["titulo","Artículo"],["unidades","Saldo físico"],...ageBands]
      };
      if(linkedReports.includes(view)){
        const key=ctx.params.get("ordenar"),dir=ctx.params.get("direccion");
        reportSort=columns[view].some(([k])=>k===key) && ["asc","desc"].includes(dir)?{key,dir}:(view==="antiguedad"?ageSort(ageBand):view==="rotacion"?defaultTurnoverSort:null);
        const page=Number(ctx.params.get("offset"));if(Number.isSafeInteger(page)&&page>=0&&page<=2147483647)offset=page;
      }
      function marginOverview(total){
        const area=node(body,"section",null,"mo-margin-summary");
        node(area,"h2","Margen bruto de la caja de Anaquel");
        const priced=total.partidas_con_costo>0;
        metrics(area,[
          ["Utilidad bruta · MXN",priced?ctx.money(total.utilidad_conocida_centavos):"Sin calcular","Partidas con costo registrado"],
          ["Margen sobre ventas",total.margen_porcentaje==null?"Sin calcular":percentage.format(total.margen_porcentaje/100),
            priced && total.margen_porcentaje==null?"Las ventas netas con costo deben ser positivas.":"Utilidad ÷ ventas netas con costo"],
          ["Ventas netas con costo · MXN",ctx.money(total.ingreso_con_costo_centavos),priced?"Costo de venta · "+ctx.money(total.costo_conocido_centavos):"Sin partidas con costo"]
        ]);
        const noun=marginBasis==="acuerdos"?(total.partidas===1?" renglón de costo.":" renglones de costo."):(total.partidas===1?" partida.":" partidas.");
        const note=total.partidas?"Costo registrado en "+fmt(total.partidas_con_costo)+" de "+fmt(total.partidas)+noun:"Sin ventas ni devoluciones en estas fechas.";
        node(area,"p",note+(total.partidas_sin_costo?" Las partidas sin costo registrado suman "+ctx.money(total.ingreso_sin_costo_centavos)+" MXN en ventas netas y quedan fuera del margen.":""),"mo-margin-coverage");
        if(total.partidas_costo_cero>0){
          const count=total.partidas_costo_cero;
          node(area,"p",(count===1?"1 partida tiene":fmt(count)+" partidas tienen")+" costo registrado en $0.00. Revise esos costos al interpretar el margen.","mo-margin-warning");
        }
      }
      function marginFilters(board,total){
        const group=node(board,"div",null,"mo-margin-filter");group.setAttribute("role","group");group.setAttribute("aria-label","Filtrar partidas por costo");
        for(const [key,label,count] of marginChoices){
          const tab=button(group,label+" ("+fmt(total[count])+")",async()=>{
            marginCoverage=key;offset=0;await load(true);
            if(active()&&view==="margen"&&key===marginCoverage)body.querySelector('[data-margin-filter="'+key+'"]')?.focus({preventScroll:true});
          },"mo-tab");
          tab.dataset.marginFilter=key;tab.setAttribute("aria-pressed",String(key===marginCoverage));
        }
      }
      function pickAge(key,focusCard){
        ageBand=key;reportSort=ageSort(key);offset=0;
        return load().then(()=>{
          if(active() && view==="antiguedad" && key===ageBand){
            const control=focusCard?body.querySelector('[data-age-band="'+key+'"]'):body.querySelector(".mo-aging select");
            control?.focus({preventScroll:true});
          }
        });
      }
      function ageOverview(total){
        const area=node(body,"section",null,"mo-age-summary");
        node(area,"h2","Edad de las existencias");
        const units=total.unidades_con_existencias,titles=total.productos_con_existencias;
        node(area,"p",fmt(units)+(units===1?" unidad":" unidades")+" con saldo positivo en "+fmt(titles)+(titles===1?" artículo.":" artículos."));
        const cards=node(area,"div",null,"mo-age-bands");
        for(const [key,label] of ageBands){
          const item=button(cards,"",()=>pickAge(key,true),"mo-metric");
          item.dataset.ageBand=key;item.setAttribute("aria-pressed",String(ageBand===key));
          node(item,"span",label);node(item,"strong",fmt(total[key])+" "+(Number(total[key])===1?"unidad":"unidades"));
          const titles=total.productos_por_tramo[key];node(item,"small",fmt(titles)+" "+(Number(titles)===1?"artículo":"artículos"));
        }
        const help=node(area,"details");node(help,"summary","Cómo se calcula la antigüedad");
        node(help,"p","Las salidas se descuentan primero de las unidades más antiguas. Para el inventario de apertura se usa la fecha de recepción si consta en una entrega histórica. Las unidades sin fecha comprobada aparecen en «Edad desconocida». Un producto puede tener unidades en varios tramos.","mo-note");
        if(total.unidades_en_deficit>0){
          const deficit=button(area,fmt(total.unidades_en_deficit)+(total.unidades_en_deficit===1?" unidad":" unidades")+" de déficit · Ver artículos",()=>pickAge("deficit",true),"mo-link");
          deficit.dataset.ageBand="deficit";deficit.setAttribute("aria-pressed",String(ageBand==="deficit"));
        }
      }
      function mountTurnoverFilters(){
        const params=supplied==="rotacion"?ctx.params:new URLSearchParams();
        exact=params.get("articulo")||"";term=exact?"":params.get("q")||"";
        const row=node(turnoverFilters,"div",null,"mo-filter");
        const search=value=>{exact="";term=value;turnoverChip.hidden=true;offset=0;load();};
        turnoverField=find(row,"Buscar por título, autor, ISBN o código",term,search);
        turnoverField.id="mo-turnover-product";
        turnoverChip=button(row,"",()=>{turnoverField.value="";search("");turnoverField.focus();},"bf-chip");
        turnoverChip.textContent="Quitar producto · "+exact;turnoverChip.hidden=!exact;
        const facets=node(turnoverFilters,"div");
        turnoverBooks=MesaFiltrosLibros.mount(facets,{api:ctx.api,params,active:()=>active()&&view==="rotacion",
          context:()=>({alcance:"local",...(exact?{articulo:exact}:{})}),change:()=>{offset=0;load();}});
        productOptions(turnoverField,b=>{
          exact=b.id;term="";turnoverField.value=b.title;
          turnoverChip.hidden=false;turnoverChip.textContent="Quitar producto · "+b.code;offset=0;load();
        },()=>({...turnoverBooks.values(),alcance:"local"}));
      }
      function turnoverTable(board,rows,sort){
        board.classList.add("mo-turnover");
        const help=node(board,"details");node(help,"summary","Cómo se calcula el porcentaje vendido");
        node(help,"p","% vendido = unidades vendidas netas ÷ (saldo anterior + apertura registrada en el período + unidades recibidas) × 100. Las devoluciones de clientes reducen las ventas netas. Si la base es cero o negativa, se muestra «Sin base».","mo-turnover-formula");
        node(help,"p","Se incluyen los movimientos registrados en Anaquel. El saldo anterior corresponde al inicio del período y el saldo actual se consulta al día de hoy.","mo-note");
        if(!rows.length){node(board,"p",offset?"No hay más artículos en esta página.":"Sin artículos para esta selección.","mo-empty");}
        else{
          const cols=columns.rotacion;
          const cells=table(board,cols.map(c=>c[1]),[cols.map(([key])=>({key,first:key==="titulo"?"asc":"desc"})),sort,async(key,dir)=>{
            const mobile=!!board.querySelector(".mo-sort-open");
            reportSort={key,dir};offset=0;await load(true);
            if(active() && view==="rotacion" && reportSort?.key===key){
              if(mobile)body.querySelector(".mo-sort-toggle")?.click();
              body.querySelector('[data-sort="'+key+'"]')?.focus({preventScroll:true});
            }
          }]);
          for(const record of rows){
            const row=cells(),link=node(row[0],"a",record.titulo);link.href="/app/producto?"+new URLSearchParams({id:record.articulo});
            row[1].textContent=record.proporcion_vendida==null?"Sin base":percentage.format(record.proporcion_vendida);
            if(record.proporcion_vendida==null)row[1].classList.add("mo-note");
            cols.slice(2).forEach(([k],i)=>{row[i+2].textContent=fmt(record[k]);});
            if(record.apertura_en_periodo!=null)node(row[4],"small",(record.apertura_en_periodo>0?"+":"")+fmt(record.apertura_en_periodo)+" de apertura");
          }
          if(exact && rows[0].articulo===exact){turnoverChip.textContent="Quitar producto · "+rows[0].titulo;}
        }
        pagination(board,offset,rows.length,null,50,rows.length===50,v=>{offset=v;load();});
      }
      const moneyFields=["centavos","esperado","contado","terminal_reportado","terminal_diferencia","margen_centavos","valor_centavos"];
      function value(k,v){
        if(v==null)return "Sin registrar";
        if(moneyFields.includes(k))return (k==="terminal_diferencia"&&v>0?"+":"")+ctx.money(v);
        if(k==="medio")return ({efectivo:"Efectivo",tarjeta:"Tarjeta"})[v]||v;
        if(k==="tipo")return ({venta:"Venta",devolucion:"Devolución"})[v]||v;
        if(k==="at"||k==="apertura")return new Date(v).toLocaleString("es-MX",{dateStyle:"short",timeStyle:"short",timeZone:"America/Mexico_City"});
        return v;
      }
      const tenderFilters=[["todos","Todos los movimientos"],["mixto","Pago mixto"],["efectivo","Solo efectivo"],["tarjeta","Solo tarjeta"],["caja","Entradas y salidas de caja"],
        ["entrada","Otras entradas"],["retiro","Retiros"],["cobros_efectivo","Cobros en efectivo"],["reembolsos_efectivo","Reembolsos en efectivo"]];
      const cashFilters={charges:"cobros_efectivo",refunds:"reembolsos_efectivo",entries:"entrada",withdrawals:"retiro",net:"caja"};
      const journalColumns=[["at","Fecha y hora"],["tipo","Operación"],["efectivo","Efectivo"],["tarjeta","Tarjeta"],["importe","Importe neto"],["folio","Folio"]];
      const cardName=t=>({debito:"Débito",credito:"Crédito"}[t]||"Sin tipo registrado");
      function terminalSlip(cell,reference){
        if(!reference)return;
        if(cell.tagName==="P")cell.append(document.createElement("br"));
        node(cell,"small","Ref. terminal: "+reference);
      }
      function saveJournal(params){
        const url=new URL(location.href);
        for(const key of ["turno","pago","orden_diario","direccion_diario","offset_diario"])url.searchParams.delete(key);
        if(params)for(const [key,val] of Object.entries(params))url.searchParams.set(key,val);
        history.replaceState(history.state,"",url);
      }
      async function journalDocument(type,id,shiftId){
        const cash=type==="movimiento_efectivo",sale=type==="venta";
        const m=modal(cash?"Comprobante de movimiento de caja":sale?"Ticket de venta":"Devolución");
        m.dialog.dataset.journalDocument=type;m.notice.textContent="Consultando documento…";
        try{
          if(cash){
            const entry=await api("turnos/efectivo/"+encodeURIComponent(id));
            if(!active() || !m.dialog.open)return;
            if(entry.id!==id || entry.turno!==shiftId || !["entrada","salida"].includes(entry.tipo))throw Error("No se pudo verificar el movimiento de este turno.");
            const facts=node(m.content,"dl");
            const amount=(entry.importe_centavos>0?"+":"")+ctx.money(entry.importe_centavos);
            for(const [label,detail] of [["Movimiento",entry.tipo==="entrada"?"Entrada de efectivo":"Salida de efectivo"],["Importe",amount],
              ["Motivo",entry.motivo],["Folio",entry.id],["Fecha y hora",value("at",entry.fecha)],["Turno",entry.turno],["Cajero",entry.cajero],
              ...(entry.operador!==entry.cajero?[["Registró",entry.operador]]:[])]){
              node(facts,"dt",label);node(facts,"dd",detail);
            }
            const print=button(m.content,"Reimprimir comprobante",()=>AnaquelTicketBarcode.printCashEntry(entry,ctx.money));
            print.dataset.cashEntryPrint="";m.notice.textContent="";return;
          }
          const d=sale?await api("ventas/"+encodeURIComponent(id)):await api("informes/fuentes/devolucion",{id});
          if(!active() || !m.dialog.open)return;
          if(d.id!==id || (shiftId && d.shift!==shiftId))throw Error("No se pudo verificar el documento seleccionado.");
          const facts=node(m.content,"dl");
          for(const [key,v] of [["Folio",id],["Fecha y hora",value("at",d.at)],["Cajero",d.cashier],["Importe",ctx.money(sale?d.total:-d.amount)],...(sale?AnaquelTicketBarcode.cashDetails(d,ctx.money):[])]){
            node(facts,"dt",key);node(facts,"dd",v);
          }
          if(sale){
            const add=table(m.content,["Artículo","Código","Unidades","Precio"],"local");
            for(const l of d.lines){
              const c=add();[l.title,l.code,fmt(l.quantity),ctx.money(l.price)].forEach((v,i)=>c[i].textContent=v);
              const detail=AnaquelTicketBarcode.discountDetail(l.list_price,l.price,ctx.money);
              if(detail){c[3].append(document.createElement("br"));node(c[3],"small",detail);}
            }
          }else{
            for(const [key,v] of [["Artículo",d.title??"Sin registrar"],["Código",d.code??"Sin registrar"],["Unidades",fmt(d.quantity)],
              ["Precio original cobrado",d.price==null?"Sin registrar":ctx.money(d.price)],
              ...(d.discount?[["Precio de lista por unidad",ctx.money(d.list_price)],["Descuento por unidad",ctx.money(d.list_price-d.price)]]:[]),["Motivo",d.reason],["Ticket de origen",d.sale]]){
              node(facts,"dt",key);node(facts,"dd",v);
            }
          }
          for(const p of d.payments||[]){
            const label=p.method==="tarjeta"?"Tarjeta · "+cardName(p.tarjeta_tipo):"Efectivo";
            const entry=node(m.content,"p",label+" · "+ctx.money(sale?p.amount:-p.amount));
            terminalSlip(entry,p.referencia_terminal);
          }
          if(sale)printSaleButton(m.content,d);
          else{
            const print=button(m.content,"Reimprimir comprobante",async()=>{
              print.disabled=true;m.notice.textContent="Consultando comprobante…";
              try{
                const receipt=await api("devoluciones/"+encodeURIComponent(id)+"/comprobante");
                if(!active() || !m.dialog.open)return;
                if(receipt.id!==id || receipt.sale!==d.sale || receipt.shift!==d.shift)throw Error("El comprobante no corresponde a esta devolución.");
                m.notice.textContent="";AnaquelTicketBarcode.printRefund(receipt,ctx.money);
              }catch(err){if(active() && m.dialog.open)m.notice.textContent=err.message;}
              finally{print.disabled=false;}
            });
            print.dataset.refundPrint="";
          }
          m.notice.textContent="";
        }catch(err){if(active() && m.dialog.open)m.notice.textContent=err.message;}
      }
      function printSaleButton(parent,receipt){
        const print=button(parent,"Reimprimir ticket",()=>AnaquelTicketBarcode.printSale(receipt,ctx.money));
        print.setAttribute("data-sale-print","");
      }
      function printRegisterSheet(d,live){
        const shift=d.turno,terminal=d.terminal;
        const sheet=node(document.body,"article",null,"mo-register-sheet");
        sheet.dataset.registerSheet="";sheet.dataset.sheetShift=shift.id;
        const stamp=time=>value("at",time);
        const money=cents=>cents==null?"Sin registrar":ctx.money(cents);
        function field(group,label,text){
          const pair=node(group,"div");node(pair,"dt",label);node(pair,"dd",text);
        }
        function blank(parent,tag,id){
          const space=node(parent,tag);space.dataset.observation=id;return space;
        }
        function writingFields(parent,items){
          const list=node(parent,"dl",null,"mo-sheet-write");
          for(const [id,label] of items){
            const pair=node(list,"div");node(pair,"dt",label);blank(pair,"dd",id);
          }
        }
        node(sheet,"p","Anaquel · Punto de venta","mo-sheet-brand");
        node(sheet,"h1","Verificación del puesto de caja");
        const identity=node(sheet,"dl",null,"mo-sheet-identity");
        for(const [label,text] of [["Folio del turno",shift.id],["Cajero",shift.cashier],["Apertura",stamp(shift.opened)],["Cierre",shift.closed?stamp(shift.closed):"Turno abierto"]])field(identity,label,text);
        node(sheet,"h2","Importes registrados en Anaquel · MXN");
        const totals=node(sheet,"div",null,"mo-sheet-totals");
        const charges=d.pagos,refunds=d.devoluciones;
        const cash=node(totals,"dl"),card=node(totals,"dl");
        for(const [,label,cents] of shiftCash.basis(d))field(cash,label,money(cents || 0));
        field(cash,"Conteo registrado",money(shift.counted));
        field(cash,"Diferencia de efectivo",money(d.diferencia));
        for(const [label,cents] of [["Cobros con tarjeta",charges.tarjeta??0],["Reembolsos en tarjeta",refunds.tarjeta??0],["Neto con tarjeta",(charges.tarjeta??0)-(refunds.tarjeta??0)],
          ["Neto de terminal reportado",terminal?.reportado],["Diferencia de terminal",terminal?.diferencia]])field(card,label,money(cents));
        field(card,"Lote de terminal registrado",terminal?.referencia||"Sin registrar");
        node(sheet,"p","Consulta del "+stamp(new Date())+" · Hora de Ciudad de México.","mo-sheet-asof");
        node(sheet,"h2","Comprobaciones en el puesto");
        node(sheet,"p","Complete a mano con lo observado y conserve los comprobantes de respaldo.");
        writingFields(sheet,[["puesto","Puesto y cajón"],["testigo","Nombre del testigo"],["fecha","Fecha y hora de la prueba"],["efectivo","Efectivo contado en el cajón (MXN)"],
          ["lote","Lote en el corte de terminal"],["neto","Neto en el corte de terminal (MXN)"],["ticket","Folio del ticket impreso"],["reimpresion","Folio de la reimpresión"],
          ["isbn","ISBN leído con el escáner"],["antes","Unidades antes de la prueba"],["despues","Unidades después de la prueba"]]);
        node(sheet,"h2","Resultado por equipo");
        const devices=node(sheet,"table"),head=node(node(devices,"thead"),"tr"),body=node(devices,"tbody");
        for(const label of ["Equipo","Modelo","Resultado observado","Referencia del comprobante"])node(head,"th",label).scope="col";
        for(const [key,label] of [["ticket","Impresora de tickets"],["etiqueta","Impresora de etiquetas"],["factura","Impresora de facturas"],["lector","Escáner"],["cajon","Cajón de efectivo"],["terminal","Terminal de tarjeta"]]){
          const row=node(body,"tr");node(row,"th",label).scope="row";
          for(const part of ["modelo","resultado","referencia"])blank(row,"td",key+"-"+part);
        }
        function clear(){
          sheet.remove();window.removeEventListener("afterprint",clear);window.removeEventListener("beforeprint",check);
        }
        function check(){if(!live())clear();}
        window.addEventListener("beforeprint",check);
        window.addEventListener("afterprint",clear);
        try{window.print();}catch(err){clear();throw err;}
      }
      function compareRegisterClose(host,id,live,draft){
        const panel=node(host,"details",null,"mo-terminal-batch mo-close-comparison");
        panel.dataset.closeComparison="";
        node(panel,"summary","Comparar con otro corte");
        const body=node(panel,"div",null,"mo-close-body");
        let loading=false,ready=false;
        function show(info){
          const reference=formField(body,"Referencia del otro corte","text","referencia");
          reference.maxLength=120;reference.placeholder="Folio o fecha y puesto";reference.dataset.closeReference="";reference.value=draft.reference;
          const addRow=table(body,["Concepto","Anaquel (MXN)","Otro corte (MXN)","Anaquel menos otro corte (MXN)"]);
          const inputs={},cells=new Map();
          let report=shiftCash.compareClose(info,"",{});
          for(const row of report.filas){
            const [metric,native,observed,delta]=addRow();
            metric.parentElement.dataset.closeRow=row.id;
            metric.textContent=row.label;
            native.dataset.closeValue="anaquel";delta.dataset.closeValue="diferencia";observed.dataset.closeValue="observado";
            cells.set(row.id,{native,observed,delta});
            if(row.id!=="neto"){
              const input=node(observed,"input");
              input.type="text";input.inputMode="decimal";input.required=true;input.autocomplete="off";
              input.dataset.closeAmount=row.id;input.value=draft.values[row.id]||"";
              input.setAttribute("aria-label",row.label+" del otro corte en pesos");
              inputs[row.id]=input;input.oninput=update;
            }
          }
          const actions=node(body,"div",null,"mo-head");
          const verdict=node(actions,"strong");verdict.dataset.closeVerdict="";verdict.setAttribute("role","status");
          const download=button(actions,"Descargar comparación en CSV",()=>{
            if(!live()||report.estado==="pendiente")return;
            const url=URL.createObjectURL(new Blob([shiftCash.closeCSV(report)],{type:"text/csv;charset=utf-8"}));
            const link=document.createElement("a");link.href=url;link.download="anaquel-comparacion-corte-"+id+".csv";
            try{link.click();}finally{setTimeout(()=>URL.revokeObjectURL(url),1500);}
          });download.dataset.closeCsv="";
          function amount(cell,cents,show=true){
            if(cents==null)delete cell.dataset.centavos;else cell.dataset.centavos=cents;
            if(show)cell.textContent=cents==null?"Pendiente":ctx.money(cents);
          }
          function update(){
            const values=Object.fromEntries(Object.entries(inputs).map(([key,input])=>[key,input.value]));
            draft.reference=reference.value;draft.values=values;
            report=shiftCash.compareClose(info,reference.value,values);
            let invalidAmount=false;
            for(const row of report.filas){
              const {native,observed,delta}=cells.get(row.id),input=inputs[row.id];
              amount(native,row.anaquel);amount(observed,row.observado,!input);amount(delta,row.diferencia);
              delta.classList.toggle("mo-close-difference",row.diferencia!==null&&row.diferencia!==0);
              if(input){
                const invalid=!!input.value.trim()&&row.observado==null;
                input.setAttribute("aria-invalid",String(invalid));
                invalidAmount=invalidAmount||invalid;
              }
            }
            verdict.dataset.estado=report.estado;
            verdict.textContent=invalidAmount?"Indique importes positivos o cero con hasta dos decimales.":
              {coincide:"Los importes coinciden",con_diferencias:"Hay diferencias por revisar",pendiente:"Comparación pendiente"}[report.estado];
            download.disabled=report.estado==="pendiente";
          }
          reference.oninput=update;update();
        }
        async function load(){
          if(loading||ready||!live())return;
          loading=true;body.replaceChildren();
          node(body,"p","Consultando el turno completo…","mo-note").setAttribute("role","status");
          try{
            const info=await api("informes/fuentes/turno",{id,offset:0});
            if(!live())return;
            if(info.turno?.id!==id||!info.turno.closed)throw Error("No se pudo verificar el cierre del turno.");
            body.replaceChildren();show(info);ready=true;
          }catch(err){if(live())retry(body,err,load);}
          finally{loading=false;}
        }
        panel.ontoggle=()=>{draft.open=panel.open;if(panel.open)load();};
        panel.open=draft.open;
      }
      function openShift(detail,id,trigger,version,restored){
        if(closeDraft?.id!==id)closeDraft={id,reference:"",values:{},open:false};
        const setup=restored?new URL(location.href).searchParams:new URLSearchParams();
        let tender=tenderFilters.find(([k])=>k===setup.get("pago"))?.[0]||"todos";
        let order={key:journalColumns.find(([k])=>k===setup.get("orden_diario"))?.[0]||"at",dir:setup.get("direccion_diario")==="desc"?"desc":"asc"};
        let skip=Number(setup.get("offset_diario")||0),ticket=0;
        if(!Number.isSafeInteger(skip)||skip<0||skip>2147483647)skip=0;
        detail.hidden=false;detail.replaceChildren();
        const pane=node(detail,"div");pane.dataset.shiftJournal=id;
        const live=()=>active() && version===rev && pane.isConnected;
        const bar=node(pane,"div",null,"mo-head");node(bar,"h3","Arqueo del turno");
        button(bar,"Cerrar detalle",()=>{closeDraft=null;saveJournal(null);detail.replaceChildren();detail.hidden=true;trigger?.focus();});
        const full=node(pane,"section");node(full,"h4","Resumen del turno completo");
        const printStatus=node(full,"p",null,"mo-note");printStatus.setAttribute("role","status");printStatus.hidden=true;
        const printSheet=button(bar,"Imprimir hoja de verificación del puesto",async()=>{
          printSheet.disabled=true;printStatus.hidden=false;printStatus.textContent="Consultando el turno para imprimir…";
          try{
            const [summary]=await Promise.all([
              api("informes/fuentes/turno",{id,offset:0}),
              ...['700 18pt "Libre Baskerville"','600 10pt "Source Code Pro"','400 10pt Montserrat'].map(font=>document.fonts.load(font).catch(()=>[]))
            ]);
            if(!live())return;
            if(summary.turno?.id!==id || !summary.pagos || !summary.devoluciones)throw Error("No se pudo verificar el resumen de este turno.");
            printStatus.hidden=true;printRegisterSheet(summary,live);
          }catch(err){if(live()){printStatus.hidden=false;printStatus.textContent=err.message;}}
          finally{if(live())printSheet.disabled=false;}
        });
        printSheet.dataset.printRegisterSheet="";
        const facts=node(full,"dl"),area=node(pane,"section");area.dataset.journalOperations="";
        const head=node(area,"div",null,"mo-head");node(head,"h4","Diario de operaciones");
        const filter=select(head,"Mostrar",tenderFilters,tender,key=>{tender=key;skip=0;refresh();});filter.dataset.journalFilter="";
        const csv=ctx.csv && button(head,"Descargar CSV de la selección",async e=>{
          const b=e.currentTarget,requested=ticket;b.disabled=true;
          try{await ctx.csv("/informes/fuentes/turno?"+new URLSearchParams({...params(),format:"csv",incluir_terminal:"1"}),"anaquel-diario-"+id+"-"+tender+".csv",()=>live() && requested===ticket);}
          catch(err){if(live())feedback.textContent=err.message;}
          finally{if(live())b.disabled=false;}
        });
        const feedback=node(area,"p",null,"mo-note");feedback.setAttribute("role","status");
        const results=node(area,"div");
        const params=()=>({id,pago:tender,...MesaOrden.params(order)});
        function refresh(focusSort){
          const showSort=focusSort && !!results.querySelector(".mo-sort-open");
          const token=++ticket;const current=()=>live() && token===ticket;
          saveJournal({turno:id,pago:tender,orden_diario:order.key,direccion_diario:order.dir,...(skip?{offset_diario:skip}:{})});
          feedback.textContent="Consultando operaciones…";results.replaceChildren();if(csv)csv.disabled=true;
          api("informes/fuentes/turno",{...params(),offset:skip}).then(d=>{
            if(!current())return;
            facts.replaceChildren();
            {
              const terminal=d.terminal;
              for(const [label,v,basisFilter] of [["Folio",id],["Cajero",d.turno.cashier],["Apertura",value("at",d.turno.opened)],["Cierre",d.turno.closed?value("at",d.turno.closed):"Turno abierto"],
                ...shiftCash.basis(d).map(([key,label,cents])=>[label,ctx.money(cents || 0),cents && cashFilters[key]]),["Efectivo contado",d.turno.counted==null?"Pendiente":ctx.money(d.turno.counted)],
                ["Diferencia de efectivo",d.diferencia==null?"Pendiente":ctx.money(d.diferencia)],["Neto de tarjeta",ctx.money(terminal?.esperado??((d.pagos.tarjeta||0)-(d.devoluciones.tarjeta||0)))],
                ["Total de terminal",terminal?ctx.money(terminal.reportado):"Sin registrar"],["Diferencia de terminal",terminal?(terminal.diferencia>0?"+":"")+ctx.money(terminal.diferencia):"—"],
                ["Referencia de lote",terminal?.referencia||"Sin registrar"]]){
                node(facts,"dt",label);
                const amount=node(facts,"dd");
                if(!basisFilter){amount.textContent=v;continue;}
                const link=button(amount,v,()=>{
                  filter.value=basisFilter;filter.onchange();filter.focus();
                },"mo-link");
                link.dataset.cashFilter=basisFilter;
                link.setAttribute("aria-label",label+" "+v+" · Ver operaciones");
              }
              if(d.desglose_efectivo){
                node(facts,"dt","Billetes y monedas");
                const pieces=Object.entries(d.desglose_efectivo).sort(([a],[b])=>Number(b)-Number(a));
                node(facts,"dd",pieces.map(([value,count])=>count+" × "+ctx.money(Number(value))).join(" · ")||"0 piezas");
              }
            }
            if(d.turno.closed&&!full.querySelector("[data-terminal-cotejo]"))terminalBatch(full,ctx,d,api,live,journalDocument);
            if(financial&&d.turno.closed&&!full.querySelector("[data-close-comparison]"))compareRegisterClose(full,id,live,closeDraft);
            metrics(results,[["Operaciones seleccionadas",fmt(d.seleccion.apuntes)],["Efectivo neto seleccionado",ctx.money(d.seleccion.efectivo)],["Tarjeta neta seleccionada",ctx.money(d.seleccion.tarjeta)]]);
            if(d.movimientos.length){
              const insert=table(results,journalColumns.map(([,label])=>label),[journalColumns.map(([key])=>key),order,(key,dir)=>{order={key,dir};skip=0;return refresh(key);}]);
              for(const row of d.movimientos){
                const c=insert(),cash=row.tipo==="movimiento_efectivo",sale=row.tipo==="venta";
                c[0].textContent=value("at",row.at);c[1].textContent=cash?(row.importe<0?"Salida de caja":"Entrada de caja"):sale?"Venta":"Devolución";
                if(row.motivo)node(c[1],"small",row.motivo);
                c[2].textContent=ctx.money(row.efectivo);c[3].textContent=ctx.money(row.tarjeta);
                if(row.tarjeta!==0){node(c[3],"small",cardName(row.tarjeta_tipo));terminalSlip(c[3],row.referencia_terminal);}
                c[4].textContent=ctx.money(row.importe);
                const link=button(c[5],row.folio,()=>journalDocument(row.tipo,row.folio,id),"mo-link");
                link.setAttribute("aria-label",(cash?"Ver comprobante de caja ":sale?"Ver ticket ":"Ver devolución ")+row.folio);
                link.dataset.documentType=row.tipo;
              }
            }else node(results,"p","Sin operaciones para este medio de pago.","mo-empty");
            pagination(results,skip,d.movimientos.length,d.seleccion.apuntes,50,d.siguiente!=null,n=>{skip=n;refresh();});
            if(focusSort){
              if(showSort)results.querySelector(".mo-sort-toggle")?.click();
              results.querySelector('[data-sort="'+focusSort+'"]')?.focus({preventScroll:true});
            }
            feedback.textContent="";if(csv)csv.disabled=false;
          }).catch(err=>{if(current()){feedback.textContent=err.message;button(results,"Volver a consultar",()=>refresh());}});
        }
        refresh();detail.tabIndex=-1;if(!restored)detail.focus();
      }
      async function load(keepTable=false){
        const version=++rev,selected=view;
        if(view!=="caja")closeDraft=null;
        for(const b of choose.querySelectorAll("button"))b.setAttribute("aria-pressed",b.dataset.report===view);
        const dated=!["saldos_negativos","valoracion","antiguedad"].includes(view);
        filters.hidden=!dated;const dates=dated?{desde:from,hasta:to}:{};
        slipField.hidden=view!=="ventas";slipInput.disabled=view!=="ventas";apply.textContent=view==="ventas"?"Aplicar filtros":"Aplicar fechas";
        costBasis.parentElement.hidden=view!=="margen";costBasis.disabled=view!=="margen";
        turnoverFilters.hidden=view!=="rotacion";
        if(view==="ventas" && slipError){
          body.replaceChildren();node(body,"p",slipError+" Revise el folio y aplique los filtros.");
          return;
        }
        if(view==="rotacion" && !turnoverBooks)mountTurnoverFilters();
        const selection=view==="rotacion"?{...turnoverBooks.values(),incluir_apertura:"1",...(exact?{articulo:exact}:term?{q:term}:{})}:view==="saldos_negativos"?{momento:balanceMoment}:view==="antiguedad"?{tramo:ageBand}:view==="margen"?{base:marginBasis,...(marginCoverage==="todos"?{}:{cobertura:marginCoverage})}:view==="ventas" && slip?{referencia_terminal:slip}:view==="valoracion" && coverage!=="todos"?{cobertura:coverage}:{};
        const link=new URL(location.href);
        for(const key of ["base","cobertura","tramo","momento","desde","hasta","referencia_terminal"])link.searchParams.delete(key);
        if(linkedReports.includes(view) || linkedReports.includes(link.searchParams.get("tipo"))){
          for(const key of [...turnoverKeys,"ordenar","direccion","offset","incluir_apertura"])link.searchParams.delete(key);
          if(linkedReports.includes(view)){
            for(const [k,v] of Object.entries(MesaOrden.params(reportSort)))link.searchParams.set(k,v);
            if(offset)link.searchParams.set("offset",offset);
          }
        }
        if(view!=="caja")for(const key of ["turno","pago","orden_diario","direccion_diario","offset_diario"])link.searchParams.delete(key);
        if(link.searchParams.has("tipo") || view!==options[0][0])link.searchParams.set("tipo",view);
        for(const [key,value] of Object.entries({...(customPeriod?dates:{}),...selection}))link.searchParams.set(key,value);
        history.replaceState(history.state,"",link);
        body.setAttribute("aria-busy","true");
        if(!keepTable && ["rotacion","antiguedad","margen"].includes(view)){body.replaceChildren();node(body,"p","Consultando "+({rotacion:"rotación",antiguedad:"antigüedad",margen:"margen"}[view])+"…","mo-note").setAttribute("role","status");}
        const sortAtLoad=reportSort;
        try{
          const summary=view==="antiguedad"?(ageSummary||api("informes/antiguedad/resumen",{})):["ventas","valoracion","margen"].includes(view)?api("informes/"+view+"/resumen",view==="ventas"?{...dates,...selection}:view==="margen"?{...dates,base:marginBasis}:dates):null;
          const [rows,total]=await Promise.all([api("informes/"+view,{...dates,...selection,offset,...MesaOrden.params(reportSort)}),summary]);
          if(!active()||version!==rev)return;
          body.replaceChildren();
          if(view==="ventas" && slip){
            metrics(body,[["Partidas con este folio",fmt(total.partidas)],["Importe neto en tarjeta",ctx.money(total.tarjeta)]]);
          }else if(view==="ventas"){
            metrics(body,[["Venta neta",ctx.money(total.neto)],["Efectivo neto",ctx.money(total.efectivo)],["Tarjeta neta",ctx.money(total.tarjeta)]]);
            distribution(body,"Cobro neto por medio de pago",[{key:"efectivo",label:"Efectivo",value:total.efectivo},
              {key:"tarjeta",label:"Tarjeta",value:total.tarjeta}],{signed:true,format:ctx.money});
          }
          if(view==="margen")marginOverview(total);
          if(view==="antiguedad"){ageSummary=total;ageOverview(total);}
          function selectCoverage(key){coverage=key;offset=0;load();}
          if(view==="valoracion"){
            metrics(body,[["Valor a costo registrado",ctx.money(total.valor_positivo_centavos),"Unidades con saldo positivo",()=>selectCoverage("con_costo")],
              ["Unidades sin costo",fmt(total.unidades_sin_costo),"Pendientes de valorar",()=>selectCoverage("sin_costo")],
              ["Déficit físico",fmt(total.unidades_en_deficit),"Unidades con saldo negativo",()=>selectCoverage("deficit")]]);
            distribution(body,"Cobertura de costo de las existencias",[
              {key:"con_costo",label:"Con costo registrado",value:total.unidades_con_costo},
              {key:"sin_costo",label:"Sin costo registrado",value:total.unidades_sin_costo}
            ],{selected:coverage,onSelect:selectCoverage,unit:"unidad",units:"unidades"});
          }
          const board=node(body,"section",null,"mo-board");const header=node(board,"div",null,"mo-head");
          node(header,"h2",view==="margen"?"Ventas y devoluciones por artículo":options.find(o=>o[0]===view)[1]);
          if(view==="antiguedad"){
            board.classList.add("mo-aging");
            select(header,"Mostrar",ageChoices,ageBand,key=>pickAge(key,false));
          }
          if(view==="saldos_negativos"){
            const control=select(header,"Mostrar",balanceChoices,balanceMoment,async key=>{
              balanceMoment=key;offset=0;await load(true);
              if(active() && view==="saldos_negativos" && balanceMoment===key && document.activeElement===document.body)body.querySelector("[data-balance-moment]")?.focus({preventScroll:true});
            });
            control.dataset.balanceMoment="";
          }
          if(view==="valoracion")select(header,"Mostrar",covers,coverage,selectCoverage);
          if(view!=="rotacion" && (!Object.keys(selection).length || view==="saldos_negativos" && balanceMoment==="actual"))button(header,"Abrir informe completo",()=>ctx.work("informes",{tipo:selected,...dates}));
          if((rows.length || ["antiguedad","margen","saldos_negativos"].includes(view)) && ctx.csv)button(header,linkedReports.includes(view)?"Descargar CSV de la selección":"Descargar CSV",async e=>{
            const b=e.currentTarget;b.disabled=true;
            try{await ctx.csv("/informes/"+selected+"?"+new URLSearchParams({...dates,...selection,...MesaOrden.params(sortAtLoad),format:"csv",alcance:"completo",...(["caja","ventas"].includes(selected)?{incluir_terminal:"1"}:{})}),"anaquel-"+selected+"-"+(dated?from+"-"+to:selected==="saldos_negativos"?selection.momento:"actual")+".csv");}
            catch(err){if(active() && version===rev)node(board,"p",err.message,"mo-error");}finally{b.disabled=false;}
          });
          node(board,"p",dated?"Del "+from+" al "+to+" · Ciudad de México":"Corte actual","mo-note");
          if(view==="margen"){board.classList.add("mo-margin");marginFilters(board,total);}
          if(view==="rotacion"){turnoverTable(board,rows,sortAtLoad);return;}
          const detail=document.createElement("section");detail.className="mo-detail";detail.hidden=true;
          let restoredTrigger=null;
          const restoredId=view==="caja"?new URL(location.href).searchParams.get("turno"):null;
          if(rows.length){
            const insert=table(board,[...columns[view].map(c=>c[1]),"Detalle"],[[...columns[view].map(c=>c[0]),null],reportSort,(key,dir)=>{reportSort={key,dir};offset=0;return load(true);}]);
            let serial=0;
            for(const row of rows){
              const cells=insert();columns[view].forEach(([k],i)=>{
                cells[i].textContent=value(k,row[k]);
                if(view==="margen" && ["precio_unitario","costo_unitario","margen_centavos"].includes(k)){
                  cells[i].textContent=row[k]==null?(k==="costo_unitario"?"Sin costo registrado":"Sin calcular"):ctx.money(row[k]);
                }
                if(view==="margen" && k==="costo_unitario" && row.origen_costo){
                  const source=node(cells[i],"small");
                  if(row.origen_costo==="consignacion" && row.lote){
                    const lot=node(source,"a","Lote en consignación");
                    lot.href="/app/consignaciones?"+new URLSearchParams({lote:row.lote});
                  }else source.textContent=row.origen_costo==="sin_conciliar"?"Asignación por revisar":"Catálogo al vender";
                }
                if(view==="margen" && k==="at")node(cells[i],"small",row.unidades<0?"Devolución":"Venta");
                if((view==="antiguedad" || view==="saldos_negativos") && k==="titulo"){
                  cells[i].replaceChildren();const product=node(cells[i],"a",row.titulo);product.href="/app/producto?"+new URLSearchParams({id:row.articulo});
                }
                if(k==="medio" && row.medio==="tarjeta"){
                  if(row.tarjeta_tipo)cells[i].textContent="Tarjeta · "+cardName(row.tarjeta_tipo);
                  terminalSlip(cells[i],row.referencia_terminal);
                }
              });
              if(view==="caja"){
                const launch=button(cells.at(-1),"Ver detalle",()=>openShift(detail,row.turno,launch,version,false),"mo-link");
                if(row.turno===restoredId)restoredTrigger=launch;
                continue;
              }
              const kind=row.documento?(row.tipo==="devolucion" || view==="margen" && row.unidades<0?"devolucion":"venta"):"articulo";
              const id=kind==="articulo"?row.articulo:row.documento;
              async function openEntry(movementOffset=0){
                const selected=++serial;detail.hidden=false;detail.replaceChildren();node(detail,"p","Consultando documento…");
                try{
                  const d=await api(kind==="venta"?"ventas/"+encodeURIComponent(id):"informes/fuentes/"+kind,kind==="venta"?{}:{id,offset:movementOffset});
                  if(!active()||version!==rev||serial!==selected)return;
                  detail.replaceChildren();const title=kind==="articulo"?d.title:kind==="venta"?"Ticket de venta":"Devolución";
                  const bar=node(detail,"div",null,"mo-head");node(bar,"h3",title);button(bar,"Cerrar detalle",()=>{++serial;detail.hidden=true;});
                  const facts=kind==="articulo"?[["Código",d.code],["ISBN",d.isbn||"Sin registrar"],["Existencia",fmt(d.quantity)]]:
                    [["Cajero",d.cashier],["Fecha",value("at",d.at)],["Importe",ctx.money(d.total??d.amount)],...(kind==="venta"?AnaquelTicketBarcode.cashDetails(d,ctx.money):[])];
                  const dl=node(detail,"dl");for(const [name,v] of [["Folio",id],...facts]){node(dl,"dt",name);node(dl,"dd",v);}
                  if(d.lines?.length){const line=table(detail,["Artículo","Código","Unidades","Precio"],"local");for(const l of d.lines){const c=line();[l.title,l.code,l.quantity,ctx.money(l.price)].forEach((v,i)=>c[i].textContent=v);}}
                  if(d.payments?.length)for(const payment of d.payments){
                    const label=payment.method==="tarjeta"?"Tarjeta · "+cardName(payment.tarjeta_tipo):"Efectivo";
                    const entry=node(detail,"p",label+" "+ctx.money(kind==="devolucion"?-payment.amount:payment.amount));
                    terminalSlip(entry,payment.referencia_terminal);
                  }
                  if(kind==="venta")printSaleButton(detail,d);
                  if(d.movimientos?.length){
                    const line=table(detail,["Movimiento","Fecha","Cantidad o importe"]);
                    for(const m of d.movimientos){
                      const c=line(),source=m.tipo||m.source_kind;
                      c[0].textContent=source;c[1].textContent=value("at",m.at);c[2].textContent=m.importe==null?fmt(m.delta):ctx.money(m.importe);
                      if(m.movimiento_documentado && ["recepcion","devolucion_proveedor","consignacion_devolucion"].includes(m.source_kind)){
                        c[0].textContent="";
                        button(c[0],m.source_kind==="recepcion"?"Ver recepción":"Ver devolución a proveedor",()=>supplierMovement(m.movimiento_documentado),"mo-link").dataset.originalMovement=m.movimiento_documentado;
                      }
                    }
                    if(movementOffset || d.siguiente!=null)pagination(detail,movementOffset,d.movimientos.length,null,50,d.siguiente!=null,openEntry);
                  }
                  detail.tabIndex=-1;detail.focus();
                }catch(err){if(active() && version===rev && serial===selected){detail.replaceChildren();node(detail,"p",err.message,"mo-error");}}
              }
              button(cells.at(-1),"Ver detalle",()=>openEntry(),"mo-link");
            }
          }else node(board,"p",view==="saldos_negativos" && !offset?balanceEmpty[balanceMoment]:view==="ventas" && slip?"No se encontraron cobros ni devoluciones con ese folio en las fechas seleccionadas.":"Sin registros para esta consulta.","mo-empty");
          board.append(detail);
          if(restoredId && /^[a-f0-9-]{36}$/i.test(restoredId))openShift(detail,restoredId,restoredTrigger,version,true);
          const titles=view==="antiguedad"?total.productos_por_tramo[ageBand]:view==="margen"?total[marginChoices.find(([key])=>key===marginCoverage)[2]]:null;
          pagination(board,offset,rows.length,titles,50,titles==null?rows.length===50:offset+rows.length<titles,v=>{offset=v;load();});
        }catch(e){if(active() && version===rev)retry(body,e,load);}
        finally{if(active() && version===rev)body.removeAttribute("aria-busy");}
      }
      for(const [k,text] of options)button(choose,text,()=>{view=k;offset=0;ageSummary=null;reportSort=k==="rotacion"?defaultTurnoverSort:k==="antiguedad"?ageSort(ageBand):null;load();},"mo-tab").dataset.report=k;
      filters.onsubmit=e=>{e.preventDefault();inputs[1].setCustomValidity(inputs[0].value>inputs[1].value?"Revise el intervalo.":"");
        if(view==="ventas"){
          try{slipInput.value=cardTypes.slip(slipInput.value);}catch(error){slipInput.setCustomValidity(error.message);}
        }
        if(!filters.reportValidity())return;if(view==="ventas"){slip=slipInput.value;slipError="";}
        saveJournal(null);[from,to]=inputs.map(f=>f.value);customPeriod=true;offset=0;load();};
      inputs[1].oninput=inputs[0].oninput=()=>inputs[1].setCustomValidity("");
      return load();
    }
    return draw();
  }
  return {render,fitTable,bibliographyFields,orderActions:(ctx,host)=>render(ctx,"compras",host)};
})();
