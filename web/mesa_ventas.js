"use strict";

window.MesaVentas=(()=>{
  const nfmt=new Intl.NumberFormat("es-MX"),axisFmt=new Intl.NumberFormat("es-MX",{notation:"compact",maximumFractionDigits:1});
  const localDay=new Intl.DateTimeFormat("sv-SE",{timeZone:"America/Mexico_City"});
  const fullDate=new Intl.DateTimeFormat("es-MX",{day:"numeric",month:"short",year:"numeric",timeZone:"UTC"});
  const shortDate=new Intl.DateTimeFormat("es-MX",{day:"numeric",month:"short",timeZone:"UTC"});
  const date=(d,short=false)=>(short?shortDate:fullDate).format(new Date(d+"T12:00:00Z"));
  const move=(d,n)=>new Date(Date.parse(d+"T12:00:00Z")+n*86400000).toISOString().slice(0,10);
  const countDays=(a,b)=>Math.round((Date.parse(b)-Date.parse(a))/86400000)+1;
  const query=(path,fields)=>path+"?"+new URLSearchParams(fields);
  function units(value){
    const match=String(value).match(/^(-?)(\d+)(?:\.(\d+))?$/);
    if(!match || (match[3]||"").slice(4).replace(/0/g,""))throw Error("El origen entregó un importe con una precisión inesperada.");
    return (match[1]?-1n:1n)*(BigInt(match[2])*10000n+BigInt((match[3]||"").slice(0,4).padEnd(4,"0")));
  }
  function money(value){
    const mag=value<0n?-value:value,fx=String(mag%10000n).padStart(4,"0").replace(/0+$/,"").padEnd(2,"0");
    return (value<0n?"−":"")+"$"+nfmt.format(mag/10000n)+"."+fx;
  }
  function human(raw){
    const pieces=String(raw||"Sin descripción").split("·");
    const name=pieces.at(-1).trim().toLocaleLowerCase("es-MX");
    const terms={credito:"crédito",debito:"débito",deposito:"depósito",devolucion:"devolución",electronica:"electrónica",spei:"SPEI"};
    return name.replace(/\b(credito|debito|deposito|devolucion|electronica|spei)\b/g,w=>terms[w]).replace(/american express/g,"American Express").replace(/^./,l=>l.toLocaleUpperCase("es-MX"));
  }
  function nativeMethod(r){
    if(r.medio==="efectivo")return "Efectivo";
    return {debito:"Tarjeta de débito",credito:"Tarjeta de crédito"}[r.tarjeta_tipo]||"Tarjeta";
  }
  async function pages(ctx,archive,resource,from,to,alive){
    const rows=[];
    for(let end=to;end>=from;){
      const start=move(end,-364)<from?from:move(end,-364);
      for(let offset=0;;offset+=50){
        if(!alive())return [];
        const data=await ctx.api(query(resource,{desde:start,hasta:end,offset}));
        if(!alive())return [];
        const batch=archive?data.filas:data;
        if(!Array.isArray(batch) || batch.length>50 || (archive && data.siguiente && batch.length!==50))throw Error("El servidor entregó una página incompleta.");
        rows.push(...batch);
        if(archive?!data.siguiente:batch.length<50)break;
      }
      end=move(start,-1);
    }
    return rows;
  }
  function assemble(archive,sales,payments){
    const result={days:new Map(),payments:new Map(),net:0n,positive:0n,negative:0n,documents:0};
    const day=d=>{
      if(!result.days.has(d))result.days.set(d,{date:d,net:0n,positive:0n,negative:0n,documents:0,groups:[],payments:[],folios:new Map()});
      return result.days.get(d);
    };
    const addPay=(name,v)=>result.payments.set(name,(result.payments.get(name)||0n)+v);
    for(const r of sales){
      if(archive){
        const d=day(r.dia);d.net+=units(r.neto);d.positive+=units(r.positivos);d.negative+=units(r.negativos);d.documents+=Number(r.documentos);d.groups.push(r);
      }else{
        const d=day(localDay.format(new Date(r.at))),val=BigInt(r.centavos)*100n;
        d.net+=val;if(val>=0n)d.positive+=val;else d.negative+=val;
        if(!d.folios.has(r.documento))d.folios.set(r.documento,{id:r.documento,kind:r.tipo,net:0n});
        d.folios.get(r.documento).net+=val;d.documents=d.folios.size;addPay(nativeMethod(r),val);
      }
    }
    for(const r of payments){day(r.dia).payments.push(r);addPay(r.forma,units(r.neto));}
    for(const d of result.days.values()){
      result.net+=d.net;result.positive+=d.positive;result.negative+=d.negative;result.documents+=d.documents;
    }
    return result;
  }

  async function render(ctx){
    const root=ctx.root,e=ctx.esc;
    root.innerHTML=`<section class="ms-sales" aria-labelledby="ms-sales-title">
      <header class="ms-sales-head"><div><h1 id="ms-sales-title">Ventas</h1><p data-ms="context">Consultando ventas…</p></div>
      <div class="ms-header-actions"><button type="button" class="mesa-button" data-ms="toCash" hidden>Abrir punto de venta</button><label class="ms-source">Fuente<select data-ms="source"><option value="archivo">Historial de la tienda</option><option value="piloto">Caja del piloto</option></select></label></div></header>
      <nav class="ms-area-tabs" aria-label="Ventas por área de negocio" data-ms="areaTabs"></nav>
      <form class="ms-filters" data-ms="filters"><div class="ms-ranges" role="group" aria-label="Período de ventas"><button type="button" data-range="day">Última jornada</button><button type="button" data-range="month">Mes a la fecha</button><button type="button" data-range="7">7 días</button><button type="button" data-range="cerrados">30 días cerrados</button><button type="button" data-range="30">30 días al corte</button><button type="button" data-range="90">90 días</button><button type="button" data-range="custom">Por fechas</button></div>
      <label class="ms-source ms-baseline">Comparar con<select data-ms="compare"><option value="anual">Mismo período del año anterior</option><option value="anterior">Período anterior</option><option value="ninguno">Sin comparación</option></select></label><div data-ms="custom" class="ms-dates" hidden><label>Desde<input type="date" data-ms="from" required></label><label>Hasta<input type="date" data-ms="to" required></label><button class="mesa-button" type="submit">Aplicar</button></div><span data-ms="period"></span></form>
      <p data-ms="comparisonDates" class="ms-comparison-dates" role="status"></p><div data-ms="bookFilters"></div>
      <div class="ms-analysis-source"><label class="ms-source" data-ms="basisLabel">Ver ventas por<select data-ms="basis"><option value="caja">Documentos de caja</option><option value="articulos">Artículos vendidos</option></select></label><button type="button" data-ms="clearScope" class="ms-link" hidden>Quitar filtros y ver toda la caja</button></div>
      <div data-ms="status" role="status"></div><button data-ms="retry" class="mesa-button" hidden>Reintentar</button>
      <div data-ms="body" hidden>
      <dl class="mesa-kpis ms-kpis" data-ms="kpis"></dl>
      <section class="mesa-card ms-area-breakdown" data-ms="breakdown" hidden><header><h2 data-ms="breakdownTitle"></h2><div data-ms="breakdownTools"></div></header><div data-ms="series"></div></section>
      <div class="mesa-grid ms-overview"><article class="mesa-card ms-trend">
        <div class="ms-trend-heading"><div><h2><span class="ms-heading-label" data-ms="trendTitle">Ventas netas</span> <span data-ms="unit">MXN</span></h2><p class="ms-primary" data-ms="net"></p><p class="ms-comparison" data-ms="comparison"></p></div>
        <label class="ms-metric">Gráfica de<select data-ms="metric"><option value="net">Ventas netas</option><option value="documents">Documentos</option><option value="units" hidden>Unidades netas</option></select></label></div>
        <div class="ms-chart-frame" data-ms="chart"></div></article>
        <aside class="mesa-card ms-ranking" data-ms="ranking"></aside></div>
      <details class="mesa-card ms-tender-detail" data-ms="tenderDetail"><summary>Cobros por medio de pago</summary><div data-ms="payments"></div></details>
      <section class="mesa-card ms-list"><header><div><h2 data-ms="listTitle">Detalle de ventas</h2><p data-ms="daysCount"></p></div></header>
      <div class="ms-table-toolbar"><div class="ms-ranges ms-detail-selector" role="group" aria-label="Agrupar el detalle de ventas"><button type="button" aria-controls="ms-sales-rows" data-ms="overview">Por día</button><button type="button" aria-controls="ms-sales-rows" data-ms="byBook">Por artículo</button></div><button type="button" class="mesa-button" data-ms="export" hidden>Descargar CSV</button></div>
      <div id="ms-sales-rows" class="ms-table" data-ms="rows"></div><nav data-ms="paging" class="ms-paging" aria-label="Páginas del detalle"></nav></section></div>
      <dialog data-ms="detail" aria-labelledby="ms-detail-title"><header><div><p data-ms="detailTag"></p><h2 id="ms-detail-title"></h2></div><button type="button" data-ms="close" aria-label="Cerrar detalle">Cerrar</button></header><div data-ms="detailBody"></div></dialog></section>`;
    const box=root.querySelector(".ms-sales"),q=k=>box.querySelector('[data-ms="'+k+'"]');
    const active=()=>ctx.active() && box.isConnected;
    let publication=null,source=ctx.member.historia_migrada?"archivo":"piloto",preset="cerrados",revision=0,drillRevision=0,page=0,result=null,from,to;
    const saved=ctx.params||new URLSearchParams(location.search);
    q("compare").value=["anual","anterior","ninguno"].includes(saved.get("comparar"))?saved.get("comparar"):"anual";
    let comparison=null,currentOnly=null,currentDays=null,comparisonCache=new Map();
    let storeSelection=["comparar","fuente","periodo","desde","hasta","grafica","agrupar","medir","area","subcategoria"].some(k=>saved.has(k));
    let exact=saved.get("articulo")||"",articleView=!!exact||saved.get("vista")==="libros",articleOffset=0,articlePageVersion=0;
    let detailChosen=["dia","articulo"].includes(saved.get("detalle")),detailArticles=detailChosen?saved.get("detalle")==="articulo":articleView;
    let itemPages=new Map();
    const bookFilters=window.MesaFiltrosLibros.mount(q("bookFilters"),{api:ctx.api,params:saved,active,context:()=>from && to?{fuente:source==="archivo"?"historico":"actual",desde:from,hasta:to}:{},change:fields=>{
      if(Object.keys(fields).length){articleView=true;if(!detailChosen)detailArticles=true;}
      storeSelection=true;load();
    }});
    if(Object.keys(bookFilters.values()).length){articleView=true;if(!detailChosen)detailArticles=true;}
    let dailyOrder={key:"date",dir:"desc"};
    let itemOrder={key:saved.get("ordenar")||"importe",dir:saved.get("direccion")==="asc"?"asc":"desc"};
    const isArchive=()=>source==="archivo";
    const ranking=window.MesaRanking.mount(q("ranking"),{api:ctx.api,params:saved,active,
      read:()=>articleFields(from,to),
      comparison:(dimension,metrica,offset,limit)=>requestComparison(dimension,metrica,offset,limit),
      compareValue:(data,now,previous,monetary)=>comparisonText(data,now,previous,monetary),
      amount:v=>money(units(v)),onChange:()=>{storeSelection=true;remember();loadSeries();},
      onPick:(row,isTitle)=>{
        if(isTitle){openArticleDocuments({articulo:row.valor,titulo:row.etiqueta},from,to);return;}
        articleView=true;if(!detailChosen)detailArticles=true;storeSelection=true;if(!bookFilters.apply(row.filtro))load();
      }
    });
    const areaNames={"":"General",libreria:"Librería",papeleria:"Papelería",restaurante:"Comida"};
    const areaButtons=new Map();
    const breakdown=window.MesaSeriesVentas.mount(q("series"),{api:ctx.api,active,onChange:filter=>{
      if(filter?.articulo){openArticleDocuments({articulo:filter.articulo,titulo:"Artículo"},from,to);return;}
      if(filter)bookFilters.apply(filter);
    }});
    const rankControls=q("ranking").querySelector(".mr-controls");
    let previousArea;
    function selectedArea(){
      const area=bookFilters.values().area;
      return Object.hasOwn(areaNames,area)?area:"";
    }
    for(const [area,label] of Object.entries(areaNames)){
      const tab=document.createElement("button");tab.type="button";tab.textContent=label;tab.dataset.salesArea=area;
      tab.onclick=()=>{
        if(area===selectedArea() && !(!area && bookFilters.values().area))return;
        bookFilters.reset(false);exact="";storeSelection=true;articleView=!!area;
        if(!detailChosen)detailArticles=articleView;
        if(area)bookFilters.apply({area});else load();
      };
      areaButtons.set(area,tab);q("areaTabs").append(tab);
    }
    function syncArea(){
      const area=selectedArea();
      for(const [key,b] of areaButtons)b.setAttribute("aria-pressed",String(key===area));
      if(area!==previousArea){
        const preferred=previousArea===undefined?saved.get("agrupar"):null;
        ranking.configureArea(area,preferred);
        if(area){
          q("breakdownTitle").textContent="Evolución de ventas · "+areaNames[area];
          q("breakdownTools").append(rankControls);
        }else q("ranking").querySelector("header").after(rankControls);
        previousArea=area;
      }
      q("breakdown").hidden=!area;
      if(!area)breakdown.clear();
    }
    function loadSeries(){
      if(selectedArea() && from && to){
        const {agrupar,medir}=ranking.settings();
        breakdown.load(articleFields(from,to),agrupar,medir);
      }
    }
    function remember(){
      if(!active() || !storeSelection || !from || !to)return;
      const url=new URL(location.href);
      const values={fuente:source,comparar:q("compare").value,periodo:preset==="custom"?"fechas":preset,desde:from,hasta:to,grafica:({documents:"documentos",units:"unidades",net:"neto"})[q("metric").value]};
      url.searchParams.delete("vista");
      for(const k of ["titulo","editorial","distribuidor","autor","categoria","area","subcategoria","articulo"])url.searchParams.delete(k);
      if(exact)values.articulo=exact;
      if(articleView)values.vista="libros";
      if(detailChosen)values.detalle=detailArticles?"articulo":"dia";
      Object.assign(values,bookFilters.values(),ranking.settings());
      url.searchParams.delete("ordenar");url.searchParams.delete("direccion");if(detailArticles)Object.assign(values,MesaOrden.params(itemOrder));
      for(const [name,value] of Object.entries(values))url.searchParams.set(name,value);
      if(url.href!==location.href)history.replaceState(history.state,"",url);
    }
    function inRange(a,b){
      const valid=v=>/^\d{4}-\d{2}-\d{2}$/.test(v) && Number.isFinite(Date.parse(v)) && new Date(Date.parse(v)).toISOString().slice(0,10)===v;
      return valid(a) && valid(b) && a<=b && (!q("from").min || a>=q("from").min) && b<=q("to").max && (isArchive() || articleView || countDays(a,b)<=366);
    }
    function table(labels,rows,kind=""){
      const classes=["mesa-compact-table",labels.length>=5?"mesa-dense-table":"",kind].join(" ");
      const head=labels.map(label=>'<th role="columnheader" scope="col">'+e(label)+'</th>').join("");
      const body=rows.map(cells=>'<tr role="row">'+cells.map((value,i)=>'<td role="cell" data-label="'+e(labels[i])+'">'+value+'</td>').join("")+'</tr>').join("");
      return '<table class="'+classes+'" role="table"><thead role="rowgroup"><tr role="row">'+head+'</tr></thead><tbody role="rowgroup">'+body+'</tbody></table>';
    }
    const button=(title,attr,v)=>'<button type="button" class="ms-link" '+attr+'="'+e(String(v))+'">'+e(String(title))+'</button>';
    function applyPreset(value,focus=true){
      preset=value;q("custom").hidden=value!=="custom";
      box.querySelectorAll("[data-range]").forEach(b=>b.setAttribute("aria-pressed",String(b.dataset.range===value)));
      if(value==="custom"){if(focus)q("from").focus();return;}
      const cut=isArchive()?publication.fin:localDay.format(new Date());
      const end=value==="cerrados"&&(!isArchive()||cut>publication.inicio)?move(cut,-1):cut;
      q("to").value=end;
      const start=value==="day"?end:value==="month"?end.slice(0,8)+"01":move(end,1-(value==="cerrados"?30:Number(value)));q("from").value=isArchive() && start<publication.inicio?publication.inicio:start;
    }
    function chooseSource(){
      source=q("source").value;box.querySelector('[data-range="day"]').textContent=isArchive()?"Última jornada":"Hoy";q("toCash").hidden=isArchive() || ctx.member.role!=="gerencia";
      q("context").textContent=isArchive()?"Archivo hasta el "+date(publication.fin):"";
      q("context").hidden=!isArchive();
      for(const k of ["from","to"]){q(k).min=isArchive()?publication.inicio:"";q(k).max=isArchive()?publication.fin:localDay.format(new Date());}
      if(preset==="custom" && inRange(q("from").value,q("to").value))applyPreset("custom",false);
      else applyPreset(preset==="custom"?"30":preset);
    }
    const articleFields=(a,b)=>({fuente:isArchive()?"historico":"actual",desde:a,hasta:b,...bookFilters.values(),...(exact?{articulo:exact}:{})});
    const articleQuery=(a,b,offset)=>query("/informes/ventas/articulos",{...articleFields(a,b),...MesaOrden.params(itemOrder),offset});
    function refocusSort(host,key){
      if(active() && (document.activeElement===document.body || host.contains(document.activeElement))){
        host.querySelector('button[data-sort="'+key+'"]')?.focus({preventScroll:true});
      }
    }
    function articleTable(rows){
      return table(["Título y autor","Editorial","Distribuidor","Categoría","Unidades netas","Documentos","Importe neto"],rows.map(r=>[
        button(r.titulo||r.codigo||r.articulo,"data-sold-article",r.articulo)+'<br><small>'+e(r.autor||"Sin autor")+'</small>',
        e(r.editorial||"Sin editorial"),e(r.distribuidor||"Sin distribuidor"),e(r.categoria||"Sin categoría"),nfmt.format(r.unidades),nfmt.format(r.documentos),money(units(r.importe))]),"ms-article-table");
    }
    function linkArticleRows(host,rows,start,end){
      host.querySelectorAll("[data-sold-article]").forEach((b,i)=>{b.onclick=()=>openArticleDocuments(rows[i],start,end);});
    }
    async function openArticleDocuments(article,start,end,offset=0,order={key:"dia",dir:"desc"}){
      const stamp=++drillRevision,alive=()=>active() && stamp===drillRevision && dialog.open;
      setDetail(start,article.titulo||article.codigo||article.articulo);
      q("detailTag").textContent=(isArchive()?"Historial de la tienda":"Caja del piloto")+" · "+date(start)+(start===end?"":" — "+date(end));
      const productUrl="/app/producto?"+new URLSearchParams({id:article.articulo,fuente:isArchive()?"historico":"actual",desde:start,hasta:end});
      if(isArchive() && publication.resumen_comercial){
        detail.innerHTML='<a class="ms-link" data-sales-product href="'+e(productUrl)+'">Ver evolución del producto</a>';
        return;
      }
      detail.textContent="Buscando los documentos de este artículo…";
      try{
        const fields={fuente:isArchive()?"historico":"actual",desde:start,hasta:end,...bookFilters.values(),articulo:article.articulo,offset,...MesaOrden.params(order)};
        const d=await ctx.api(query("/informes/ventas/articulos/documentos",fields));if(!alive())return;
        detail.innerHTML='<a class="ms-link" data-sales-product href="'+e(productUrl)+'">Abrir ficha del producto</a><p>'+nfmt.format(d.totales.documentos)+' documentos · '+nfmt.format(d.totales.unidades)+' unidades netas · '+money(units(d.totales.importe))+'</p><div class="ms-table">'+
          (d.filas.length?table(["Fecha","Folio","Operación","Unidades","Importe del artículo"],d.filas.map((r,i)=>[e(date(r.dia)),button(r.folio||r.documento,"data-sold-doc",i),e(human(r.tipo||r.movimiento)),nfmt.format(r.unidades),money(units(r.importe))])):"<p>Sin documentos en el período.</p>")+'</div>';
        MesaOrden.headers(detail.querySelector("table"),["dia","folio","tipo","unidades","importe"],order,async(key,dir)=>{
          await openArticleDocuments(article,start,end,0,{key,dir});if(dialog.open)refocusSort(detail,key);
        });
        const back=()=>openArticleDocuments(article,start,end,offset,order);
        detail.querySelectorAll("[data-sold-doc]").forEach((b,i)=>{
          const r=d.filas[i];b.onclick=()=>r.origen==="documento"?openArchiveDoc(r.dia,r.documento,back):openNative(r.dia,{id:r.documento,kind:r.origen},0,back);
        });
        detailPaging(detail,offset,d.siguiente,i=>openArticleDocuments(article,start,end,i,order));
      }catch(err){if(alive())detailError(detail,err,()=>openArticleDocuments(article,start,end,offset,order));}
    }
    function renderDetailControls(){
      q("overview").setAttribute("aria-pressed",String(!detailArticles));
      q("byBook").setAttribute("aria-pressed",String(detailArticles));
      q("export").hidden=!detailArticles;
    }
    function fetchItemPage(offset){
      const path=articleQuery(from,to,offset);
      if(!itemPages.has(path)){
        const pool=itemPages;
        const request=ctx.api(path).catch(err=>{pool.delete(path);throw err;});
        pool.set(path,request);
      }
      return itemPages.get(path);
    }
    async function renderDetail(offset=0){
      const run=++articlePageVersion,generation=revision;
      const alive=()=>active() && run===articlePageVersion && generation===revision;
      renderDetailControls();
      if(!result)return;
      if(!detailArticles){q("rows").removeAttribute("aria-busy");drawDays();return;}
      q("rows").setAttribute("aria-busy","true");
      try{
        const data=await fetchItemPage(offset);
        if(!alive())return;
        articleOffset=offset;articleRows(data);
      }catch(err){
        if(!alive())return;
        q("daysCount").textContent="No se pudo cargar el detalle por artículo.";
        q("paging").replaceChildren();
        detailError(q("rows"),err,()=>renderDetail(offset));
      }finally{if(alive())q("rows").removeAttribute("aria-busy");}
    }
    // Keep the live column controls in place when sorting or paging the same table.
    function showDetailRows(markup){
      const host=q("rows"),template=document.createElement("template");
      template.innerHTML=markup;
      const current=host.querySelector("table"),next=template.content.querySelector("table");
      const existing=current?.tHead.rows[0].cells,fresh=next?.tHead.rows[0].cells;
      if(existing && fresh && existing.length===fresh.length &&
          Array.from(existing).every((cell,i)=>cell.dataset.label===fresh[i].textContent)){
        current.tBodies[0].replaceWith(next.tBodies[0]);
      }else{
        host.replaceChildren(template.content);
      }
    }
    function articleRows(data){
      q("daysCount").textContent=nfmt.format(data.totales.articulos)+(Number(data.totales.articulos)===1?" artículo":" artículos")+(articleView?"":" · Solo artículos");
      showDetailRows(data.filas.length?articleTable(data.filas):"<p>Sin artículos vendidos con esta selección.</p>");
      linkArticleRows(q("rows"),data.filas,from,to);
      MesaOrden.headers(q("rows").querySelector("table"),["titulo","editorial","distribuidor","categoria",{key:"unidades",first:"desc"},{key:"documentos",first:"desc"},{key:"importe",first:"desc"}],itemOrder,(key,dir)=>{
        itemOrder={key,dir};storeSelection=true;remember();return renderDetail();
      });
      const nav=q("paging");nav.replaceChildren();
      if(!articleOffset && !data.siguiente)return;
      for(const [label,next,enabled] of [["Anterior",articleOffset-50,articleOffset>0],["Siguiente",articleOffset+50,!!data.siguiente]]){
        const b=document.createElement("button");b.type="button";b.textContent=label;b.disabled=!enabled;nav.append(b);
        b.onclick=()=>renderDetail(next);
      }
    }
    function requestComparison(dimension,metrica,offset=0,limit=6){
      if(q("compare").value==="ninguno")return null;
      const params={...articleFields(from,to),vista:articleView?"articulos":"caja",comparar:q("compare").value,dimension,metrica,offset,limit};
      const path=query("/ventas/comparativo",params);
      if(!comparisonCache.has(path))comparisonCache.set(path,ctx.api(path));
      return comparisonCache.get(path);
    }
    const periodName=p=>p.fuente==="historico"?"Historial de la tienda":"Caja del piloto";
    const currency=p=>p.unidad_monetaria==="MXN"?"MXN":"de origen";
    const retail=value=>money((value<0n?-1n:1n)*(((value<0n?-value:value)+50n)/100n)*100n);
    const pretty=(value,monetary,ticket=false)=>monetary?(ticket?retail:money)(value):nfmt.format(value);
    function comparisonText(data,now,old,monetary,ticket=false){
      if(!data)return "";
      if(old==null||data.base.cobertura==="sin_datos")return ticket&&data.base.totales?.tickets_positivos===0?"Sin tickets de venta anteriores":"Sin datos del período anterior";
      const a=now==null?null:(monetary?units(now):BigInt(now)),b=monetary?units(old):BigInt(old);
      const label="Anterior "+pretty(b,monetary,ticket)+(monetary&&data.actual.unidad_monetaria!==data.base.unidad_monetaria?" "+currency(data.base):"");
      if(a==null||data.actual.cobertura==="sin_datos")return label+(ticket&&data.actual.totales?.tickets_positivos===0?" · Sin tickets de venta en estas fechas":" · Sin datos actuales");
      if(data.actual.cobertura!=="completa"||data.base.cobertura!=="completa")return label+" · Datos parciales";
      if(monetary&&!data.importe_comparable)return label+" · Moneda del archivo sin confirmar";
      const delta=a-b,signed=(delta>0n?"+":"")+pretty(delta,monetary,ticket);
      if(b===0n)return label+" · "+signed;
      const percent=Number(delta)*100/Number(b<0n?-b:b);
      return label+" · "+signed+" ("+(percent>0?"+":"")+nfmt.format(Number(percent.toFixed(1)))+"%)";
    }
    function comparisonPeriod(data){
      const range=p=>date(p.desde)+(p.hasta===p.desde?"":" – "+date(p.hasta));
      const coverage=p=>p.cobertura==="sin_datos"?" · sin datos":p.cobertura==="parcial"?
        " · datos parciales"+(p.desde_cubierto&&p.hasta_cubierto?" del "+date(p.desde_cubierto)+" al "+date(p.hasta_cubierto):""):"";
      const extra=data.dias_base_sin_par?.length?" El período anterior incluye "+data.dias_base_sin_par.map(r=>date(r.dia_base)).join(", ")+" sin equivalente diario.":"";
      const partial=p=>p.dias_parciales?.length?" · jornada parcial "+p.dias_parciales.map(d=>date(d,true)).join(", "):"";
      const source=data.base.fuente!==data.actual.fuente?" · "+periodName(data.base):"";
      const currentCoverage=coverage(data.actual)+partial(data.actual);
      return "Período anterior · "+range(data.base)+source+coverage(data.base)+partial(data.base)+"."+(currentCoverage?" Período actual"+currentCoverage+".":"")+extra;
    }
    async function comparePeriods(alive){
      const off=q("compare").value==="ninguno";
      q("comparison").textContent=off?"":"Consultando el período de comparación…";
      try{
        const {agrupar,medir}=ranking.settings();
        const data=off?await ctx.api(query("/ventas/comparativo",{...articleFields(from,to),vista:articleView?"articulos":"caja",comparar:"ninguno"})):await requestComparison(agrupar,medir);
        if(!alive())return;
        if(off){currentOnly=data.actual;currentDays=data.diario;}else{comparison=data;q("comparisonDates").textContent=comparisonPeriod(data);}
        const now=data.actual.totales,prior=data.base?.totales;
        if(data.actual.cobertura==="sin_datos")q("status").textContent="Sin datos para estas fechas.";
        q("net").textContent=now?.importe==null?"Sin datos":money(units(now.importe));
        q("comparison").textContent=off?"":comparisonText(data,now?.importe,prior?.importe,true);
        const fields=articleView?["unidades","articulos","documentos"]:["positivos","negativos","documentos","ticket_medio"];
        q("kpis").querySelectorAll(".ms-kpi-compare").forEach((el,i)=>{
          const key=fields[i],monetary=!articleView&&key!=="documentos";
          el.previousElementSibling.textContent=now?.[key]==null?(key==="ticket_medio"?"Sin tickets":"Sin datos"):monetary?(key==="ticket_medio"?retail:money)(units(now[key])):nfmt.format(now[key]);
          el.textContent=off?"":comparisonText(data,now?.[key],prior?.[key],monetary,key==="ticket_medio");
        });
        if(!articleView){
          const hint=q("ticketRule");if(hint){
            const count=now?.tickets_positivos;
            hint.textContent=count==null?"":nfmt.format(count)+(count===1?" ticket":" tickets")+(data.actual.fuente==="historico"?" de contado":" de venta");
          }
        }
        drawChart();if(!articleView)drawPayments();if(!detailArticles)drawDays();
      }catch(err){if(alive()){if(!off)q("comparison").textContent="Comparación no disponible.";q("comparisonDates").textContent=err.message;}}
    }
    function renderArticles(data){
      const t=data.totales;
      result={days:new Map(data.diario.map(r=>[r.dia,{date:r.dia,net:units(r.importe),documents:Number(r.documentos),units:Number(r.unidades)}]))};
      q("net").textContent=t.documentos?money(units(t.importe)):"Consultando…";q("comparison").textContent="Consultando el período anterior…";
      q("kpis").innerHTML=[["Unidades netas",t.unidades],["Artículos con movimiento",t.articulos],["Documentos con estos artículos",t.documentos]].map(
        ([label,v],i)=>'<div class="mesa-kpi"><dt>'+e(label)+'</dt><dd><span data-kpi-now>'+nfmt.format(v)+'</span><small class="ms-kpi-compare" '+(i===0?'data-ms="unitChange"':'')+'></small></dd></div>').join("");
      q("body").hidden=false;drawChart();return renderDetail();
    }
    async function load(){
      const task=++revision,alive=()=>active() && task===revision;
      from=q("from").value;to=q("to").value;page=0;articleOffset=0;result=null;comparison=null;currentOnly=null;currentDays=null;comparisonCache=new Map();q("comparisonDates").textContent="";q("comparison").textContent="";
      q("listTitle").closest(".ms-list").style.removeProperty("min-height");
      itemPages=new Map();articlePageVersion++;
      if(articleView?["positive","negative"].includes(dailyOrder.key):dailyOrder.key==="units")dailyOrder={key:"date",dir:"desc"};
      const filtered=!!exact||Object.keys(bookFilters.values()).length>0;
      syncArea();
      q("basis").value=articleView?"articulos":"caja";q("basisLabel").hidden=filtered;q("clearScope").hidden=!filtered;
      renderDetailControls();
      q("trendTitle").textContent=articleView?"Ventas de artículos":"Ventas netas";
      q("unit").textContent=isArchive()?"Importe de origen":"MXN";
      const unitOption=q("metric").querySelector('[value="units"]');
      unitOption.hidden=unitOption.disabled=!articleView;
      if(!articleView && q("metric").value==="units")q("metric").value="net";
      q("tenderDetail").hidden=articleView;
      q("body").hidden=true;q("retry").hidden=true;q("status").textContent="Consultando ventas…";q("period").textContent="";
      try{
        if(!from || !to || from>to || q("from").min && from<q("from").min || to>q("to").max)throw Error("Revise las fechas del período.");
        const archive=isArchive(),start=from,end=to,n=countDays(start,end);
        if(!archive && !articleView && n>366)throw Error("Consulte hasta 366 días de la caja del piloto a la vez.");
        remember();ranking.load();loadSeries();
        if(articleView){
          const data=await fetchItemPage(0);
          if(!alive())return;
          q("period").textContent=(preset==="cerrados"?"Días cerrados · ":"")+date(start)+" — "+date(end);
          q("status").textContent=(!Number(data.totales.articulos)?"Sin ventas para estos filtros. ":"")+(archive && end===publication.fin?"La última jornada del archivo puede ser parcial.":!archive && end===localDay.format(new Date())?"La jornada de hoy sigue abierta.":"");
          await Promise.all([renderArticles(data),comparePeriods(alive)]);
          return;
        }
        const resource=archive?"/historia/ventas":"/informes/ventas";
        const [sales,pay]=await Promise.all([pages(ctx,archive,resource,start,end,alive),archive?pages(ctx,true,"/historia/pagos",start,end,alive):[]]);
        if(!alive())return;
        result=assemble(archive,sales,pay);
        q("period").textContent=(preset==="cerrados"?"Días cerrados · ":"")+date(start)+" — "+date(end);
        q("status").textContent=(!result.days.size?"Sin movimientos registrados en estas fechas. ":"")+(archive && end===publication.fin?"La última jornada del archivo puede ser parcial.":"");
        q("net").textContent=result.days.size?money(result.net):"Consultando…";
        q("kpis").innerHTML=[[archive?"Ventas en positivo":"Ventas cobradas",money(result.positive)], [archive?"Importes en negativo":"Devoluciones",money(result.negative)],["Documentos",nfmt.format(result.documents)],["Promedio por ticket","…"]]
          .map(([label,v],i)=>'<div class="mesa-kpi"><dt>'+label+'</dt><dd><span data-kpi-now>'+e(v)+'</span><small class="ms-kpi-compare"></small></dd>'+(i===3?'<small class="ms-ticket-rule" data-ms="ticketRule"></small>':'')+'</div>').join("");
        q("body").hidden=false;drawChart();drawPayments();
        await Promise.all([renderDetail(),comparePeriods(alive)]);
      }catch(err){if(alive()){q("status").textContent=err.message;q("retry").hidden=false;}}
    }
    function drawChart(){
      const focusedDay=q("chart").contains(document.activeElement)?document.activeElement.dataset.day:null;
      const metric=q("metric").value,net=metric==="net",field={net:"importe",units:"unidades",documents:"documentos"}[metric];
      const cast=value=>value==null?null:net?units(value):Number(value);
      const sameScale=!!comparison&&(!net||comparison.actual.unidad_monetaria===comparison.base.unidad_monetaria);
      const points=[];
      if(comparison||currentDays){
        for(const day of comparison?.diario||currentDays){
          points.push({day:day.dia,priorDay:day.dia_base,value:cast(day.actual?.[field]),before:cast(day.base?.[field])});
        }
      }else for(let day=from;day<=to;day=move(day,1))points.push({day,value:result.days.get(day)?.[metric]??(net?0n:0)});
      if(!points.length){q("chart").textContent="Sin días para graficar.";return;}
      const scale=value=>value==null?null:net?Number(value)/10000:Number(value);
      const vals=points.map(r=>scale(r.value)),priorVals=points.map(r=>sameScale?scale(r.before):null);
      const known=[...vals,...priorVals].filter(v=>v!=null);
      const low=Math.min(0,...known),top=Math.max(0,...known),high=top===low?low+1:top;
      const x=i=>points.length===1?500:i*1000/(points.length-1),y=v=>8+(high-v)/(high-low)*178;
      const last=points.length-1;
      function series(values,cls){
        const segments=[];let run=[];
        for(let i=0;i<=values.length;i++){
          if(values[i]==null){if(run.length)segments.push(run);run=[];}
          else run.push([x(i).toFixed(2),y(values[i]).toFixed(2)]);
        }
        return segments.map(line=>line.length===1?'<circle class="'+cls+' ms-isolated" cx="'+line[0][0]+'" cy="'+line[0][1]+'" r="2.8"/>':'<polyline class="'+cls+'" points="'+line.map(p=>p.join(",")).join(" ")+'"/>').join("");
      }
      const steps=Array.from({length:4},(_,i)=>high-(high-low)*i/3);
      const ticks=net?steps:[...new Set(steps.map(Math.round))];
      const readout=(id,label)=>'<div class="ms-reading-series ms-reading-'+id+'"><span>'+label+'</span><strong'+(id==="current"?' data-ms="point"':'')+'></strong><small></small></div>';
      q("chart").innerHTML='<div class="ms-reading">'+readout("current",comparison?"Período actual":"Día seleccionado")+
        (comparison?readout("base","Período anterior"):"")+'</div><div class="ms-chart-layout"><div class="ms-axis" aria-hidden="true">'+ticks.map(v=>'<span>'+e((net?"$":"")+axisFmt.format(v))+'</span>').join("")+'</div><div class="ms-plot" tabindex="0" role="button" aria-label="Gráfica diaria"><svg viewBox="0 0 1000 200" preserveAspectRatio="none" aria-hidden="true">'+
        ticks.map(v=>'<line x1="0" x2="1000" y1="'+y(v)+'" y2="'+y(v)+'" class="ms-gridline"/>').join("")+
        series(priorVals,"ms-baseline-line")+series(vals,"ms-line")+'</svg><span class="ms-cross" aria-hidden="true"></span><span class="ms-pin" aria-hidden="true"></span><span class="ms-pin ms-pin-base" aria-hidden="true"></span></div><div class="ms-xlabels" aria-hidden="true"><span>'+e(date(from,true))+'</span>'+(points.length>2?'<span>'+e(date(points[Math.floor(last/2)].day,true))+'</span>':'')+(last?'<span>'+e(date(to,true))+'</span>':'')+'</div></div><div class="ms-plot-actions"><button type="button" class="ms-link">Ver detalle del día</button></div>';
      q("chart").querySelectorAll(".ms-axis span").forEach((label,i)=>label.style.top=y(ticks[i])/2+"%");
      const plot=q("chart").querySelector(".ms-plot"),[pin,basePin]=plot.querySelectorAll(".ms-pin"),cross=plot.querySelector(".ms-cross");
      const current=q("chart").querySelector(".ms-reading-current"),previous=q("chart").querySelector(".ms-reading-base");
      let chosen=last;
      function select(i){
        chosen=Math.max(0,Math.min(last,i));const point=points[chosen];
        plot.dataset.day=point.day;
        pin.style.left=basePin.style.left=cross.style.left=x(chosen)/10+"%";
        for(const [marker,value] of [[pin,vals[chosen]],[basePin,priorVals[chosen]]]){
          marker.hidden=value==null;
          if(value!=null)marker.style.top=y(value)/2+"%";
        }
        const fmt=(v,period)=>v==null?"Sin dato":(net?money(v)+" "+(period?currency(period):isArchive()?"de origen":"MXN"):nfmt.format(v)+(metric==="units"?(Math.abs(v)===1?" unidad neta":" unidades netas"):(v===1?" documento":" documentos")));
        const now=fmt(point.value,comparison?.actual);
        current.querySelector("strong").textContent=now;
        current.querySelector("small").textContent=date(point.day);
        let detail=date(point.day)+" · "+now;
        if(previous){
          const priorDate=point.priorDay?date(point.priorDay):"Sin día equivalente";
          const before=point.priorDay?fmt(point.before,comparison.base):"Sin dato";
          previous.querySelector("strong").textContent=before;
          previous.querySelector("small").textContent=priorDate+(sameScale?"":" · Moneda sin confirmar");
          detail+=" · Período anterior "+priorDate+" · "+before;
        }
        plot.setAttribute("aria-label",detail+". Flechas para cambiar de día, Intro para ver el detalle.");
      }
      function pointer(ev){const bounds=plot.getBoundingClientRect();return Math.round((ev.clientX-bounds.left)*last/bounds.width);}
      plot.onpointermove=ev=>{if(ev.pointerType==="mouse")select(pointer(ev));};plot.onclick=ev=>select(pointer(ev));
      q("chart").querySelector(".ms-plot-actions button").onclick=()=>openDay(points[chosen].day);
      plot.onkeydown=ev=>{
        if(["ArrowRight","ArrowLeft","Home","End"].includes(ev.key)){
          ev.preventDefault();select(ev.key==="Home"?0:ev.key==="End"?last:chosen+(ev.key==="ArrowRight"?1:-1));
        }else if(ev.key==="Enter"||ev.key===" "){ev.preventDefault();openDay(points[chosen].day);}
      };
      const restored=focusedDay?points.findIndex(point=>point.day===focusedDay):-1;
      select(restored>=0?restored:last);
      if(focusedDay)plot.focus({preventScroll:true});
    }
    function drawPayments(){
      let entries=[...result.payments].map(([label,amount])=>({label,amount})),paymentNote="";
      if(currentOnly){
        entries=(currentOnly.pagos||[]).map(r=>({label:r.forma,amount:units(r.importe)}));
        paymentNote=currentOnly.pagos?(currentOnly.fuente==="historico"?"Cobros vinculados, por fecha del documento.":""):"Sin datos de cobro para estas fechas.";
      }
      if(comparison){
        const same=comparison.actual.fuente===comparison.base.fuente,group=new Map();
        const append=(period,side)=>{for(const r of period.pagos||[]){
          const key=JSON.stringify([same?"":period.fuente,r.forma,r.vinculo||""]),row=group.get(key)||{label:human(r.forma),source:periodName(period)};
          row[side]=r.importe;group.set(key,row);
        }};
        append(comparison.actual,"now");append(comparison.base,"prior");
        entries=[...group.values()].map(r=>({...r,label:r.label+(same?"":" · "+r.source),amount:r.now==null?null:units(r.now)}));
        if([comparison.actual,comparison.base].some(p=>p.fuente==="historico"))paymentNote="Cobros vinculados, por fecha del documento.";
        if(comparison.actual.pagos==null||comparison.base.pagos==null)paymentNote+=(paymentNote?" ":"")+"Faltan datos de cobro en un período.";
      }
      entries.sort((a,b)=>Number((b.amount==null?0n:b.amount<0n?-b.amount:b.amount)-(a.amount==null?0n:a.amount<0n?-a.amount:a.amount)));
      const max=Math.max(1,...entries.map(r=>Math.abs(Number(r.amount??0n))));
      const bars=entries.map((r,i)=>{
        const current=r.amount==null?(comparison?.actual.pagos&&comparison.actual.cobertura==="completa"&&comparison.actual.fuente===comparison.base.fuente?0n:null):r.amount;
        const prior=r.prior??(comparison?.base.pagos&&comparison.base.cobertura==="completa"&&comparison.actual.fuente===comparison.base.fuente?"0":null);
        const note=comparison?comparisonText(comparison,r.now??(current===0n?"0":null),prior,true):"";
        return '<div class="ms-method" data-tone="'+i%5+'"><div><span>'+e(comparison?r.label:human(r.label))+'</span><strong>'+e(current==null?"Sin dato":money(current))+'</strong></div><progress aria-hidden="true" max="100" value="'+Math.abs(Number(current??0n))*100/max+'"></progress>'+(note?'<small>'+e(note)+'</small>':'')+'</div>';
      });
      q("payments").innerHTML=(paymentNote?'<p>'+e(paymentNote)+'</p>':'')+(bars.length?bars.slice(0,5).join("")+(bars.length>5?'<details><summary>Otros medios ('+(bars.length-5)+')</summary>'+bars.slice(5).join("")+'</details>':''):'<p>Sin cobros en el período.</p>');
    }
    function drawDays(){
      const paired=new Map((comparison?.diario||[]).map(x=>[x.dia,x]));
      const days=MesaOrden.ordered([...result.days.values()],dailyOrder,(d,k)=>k==="prior"?paired.get(d.date)?.base?.importe==null?null:units(paired.get(d.date).base.importe):d[k]),size=10;
      const slice=days.slice(page*size,(page+1)*size);
      q("daysCount").textContent=nfmt.format(days.length)+" "+(days.length===1?"día con actividad":"días con actividad");
      const labels=articleView?["Fecha","Documentos","Unidades netas","Importe neto"]:["Fecha","Documentos","Positivos","Negativos","Neto"];
      if(comparison)labels.push("Comparación del neto");
      showDetailRows(slice.length?table(labels,slice.map(d=>{
        const cells=[button(date(d.date),"data-ms-day",d.date),nfmt.format(d.documents),...(articleView?[nfmt.format(d.units)]:[money(d.positive),money(d.negative)]),'<strong>'+money(d.net)+'</strong>'];
        if(comparison){const p=paired.get(d.date);cells.push(e(comparisonText(comparison,p?.actual?.importe,p?.base?.importe,true)));}
        return cells;
      })):'<p>Sin documentos ni cobros para estas fechas.</p>');
      const keys=["date","documents",...(articleView?["units"]:["positive","negative"]),"net",...(comparison?["prior"]:[])];
      MesaOrden.headers(q("rows").querySelector("table"),keys.map(key=>({key,first:"desc"})),dailyOrder,(key,dir)=>{dailyOrder={key,dir};page=0;drawDays();});
      q("rows").querySelectorAll("[data-ms-day]").forEach(b=>b.onclick=()=>openDay(b.dataset.msDay));
      const nav=q("paging");nav.replaceChildren();
      if(days.length>size){
        nav.innerHTML='<button type="button" data-prev>Anterior</button><span>Página '+(page+1)+' de '+Math.ceil(days.length/size)+'</span><button type="button" data-next>Siguiente</button>';
        const prev=nav.querySelector("[data-prev]"),next=nav.querySelector("[data-next]");
        prev.disabled=page===0;next.disabled=(page+1)*size>=days.length;
        prev.onclick=()=>{page--;drawDays();};next.onclick=()=>{page++;drawDays();};
      }
    }
    const dialog=q("detail"),detail=q("detailBody");
    function setDetail(day,title){
      q("detailTag").textContent=(isArchive()?"Historial de la tienda":"Caja del piloto")+" · "+date(day);
      box.querySelector("#ms-detail-title").textContent=title;
      if(!dialog.open)dialog.showModal();
    }
    function openDay(day,mode="ventas",group=0,offset=0){
      const current=result?.days.get(day),version=++drillRevision,alive=()=>active() && version===drillRevision && dialog.open;
      if(articleView){
        setDetail(day,"Artículos vendidos");detail.textContent="Consultando el día…";
        ctx.api(articleQuery(day,day,offset)).then(data=>{
          if(!alive())return;
          detail.innerHTML=data.filas.length?'<div class="ms-table">'+articleTable(data.filas)+'</div>':"<p>Sin ventas para estos filtros.</p>";
          linkArticleRows(detail,data.filas,day,day);
          detailPaging(detail,offset,!!data.siguiente,i=>openDay(day,mode,group,i));
        }).catch(err=>{if(alive())detailError(detail,err,()=>openDay(day,mode,group,offset));});return;
      }
      setDetail(day,"Movimientos del día");
      if(!current){detail.innerHTML='<p>Sin movimientos registrados.</p>';return;}
      if(!isArchive()){
        const docs=[...current.folios.values()];
        detail.innerHTML='<div class="ms-table">'+table(["Documento","Operación","Neto"],docs.slice(offset,offset+50).map(d=>[button(d.id,"data-native-doc",d.id),d.kind==="devolucion"?"Devolución":"Venta",money(d.net)]))+'</div>';
        detail.querySelectorAll("[data-native-doc]").forEach(b=>b.onclick=()=>openNative(day,current.folios.get(b.dataset.nativeDoc),offset));
        detailPaging(detail,offset,offset+50<docs.length,i=>openDay(day,"ventas",0,i));
        return;
      }
      if(!current.groups.length)mode="pagos";
      if(!current.payments.length)mode="ventas";
      const sales=mode==="ventas",groups=sales?current.groups:current.payments,chosen=groups[group];
      detail.innerHTML='<div class="ms-ranges" role="group" aria-label="Registros del día">'+
        '<button data-doc-mode="ventas" aria-pressed="'+sales+'" '+(!current.groups.length?'disabled':'')+'>Documentos</button><button data-doc-mode="pagos" aria-pressed="'+!sales+'" '+(!current.payments.length?'disabled':'')+'>Cobros</button></div>'+
        (groups.length>1?'<label class="ms-group">'+(sales?'Tipo de documento':'Medio y vínculo')+'<select>'+groups.map((g,i)=>'<option value="'+i+'" '+(i===group?'selected':'')+'>'+e(sales?human(g.tipo):human(g.forma)+" · "+g.vinculo)+'</option>').join("")+'</select></label>':'')+'<div data-ms-drill role="status">Consultando registros…</div>';
      detail.querySelectorAll("[data-doc-mode]").forEach(b=>b.onclick=()=>openDay(day,b.dataset.docMode));
      const select=detail.querySelector("select");if(select)select.onchange=()=>openDay(day,mode,Number(select.value));
      const pane=detail.querySelector("[data-ms-drill]");
      if(!chosen){pane.textContent="Sin movimientos.";return;}
      if(!publication.fuentes){pane.textContent=String(sales?chosen.documentos+" documentos":chosen.partidas+" partidas")+" · "+money(units(chosen.neto));return;}
      const fields=sales?{dia:day,tipo:chosen.tipo,offset}:{dia:day,forma:chosen.forma,vinculo:chosen.vinculo,offset};
      ctx.api(query("/historia/fuentes/"+mode,fields)).then(data=>{
        if(!alive())return;
        pane.innerHTML='<div class="ms-table">'+table(sales?["Folio","Albarán","Importe"]:["Asiento","Documento","Importe"],data.filas.map(row=>sales?
          [button(row.folio||"Sin folio","data-doc",row.albaran),e(row.albaran),money(units(row.importe))]:
          [e(row.asiento),row.albaran?button(row.folio||row.albaran,"data-doc",row.albaran):"Sin documento",money(units(row.importe))]))+'</div>';
        const back=()=>openDay(day,mode,group,offset);
        pane.querySelectorAll("[data-doc]").forEach(b=>b.onclick=()=>openArchiveDoc(day,b.dataset.doc,back));
        detailPaging(pane,offset,data.siguiente,i=>openDay(day,mode,group,i));
      }).catch(err=>{if(alive())detailError(pane,err,()=>openDay(day,mode,group,offset));});
    }
    function detailPaging(pane,offset,more,go){
      if(!offset&&!more)return;
      const nav=document.createElement("nav");nav.className="ms-paging";nav.setAttribute("aria-label","Páginas del documento");
      nav.innerHTML='<button type="button" '+(!offset?'disabled':'')+'>Anterior</button><span>Página '+(offset/50+1)+'</span><button type="button" '+(!more?'disabled':'')+'>Siguiente</button>';
      const [prev,next]=nav.querySelectorAll("button");prev.onclick=()=>go(offset-50);next.onclick=()=>go(offset+50);pane.append(nav);
    }
    function detailError(pane,err,retry){
      pane.replaceChildren();const p=document.createElement("p");p.textContent=err.message;
      const b=document.createElement("button");b.textContent="Reintentar";b.onclick=retry;pane.append(p,b);
    }
    async function openArchiveDoc(day,id,back,section="partidas",offset=0){
      const stamp=++drillRevision;
      setDetail(day,"Documento de origen");detail.innerHTML='<button class="ms-link" data-back>Volver al detalle</button><div data-source-body role="status">Consultando documento…</div>';
      detail.querySelector("[data-back]").onclick=back;
      const pane=detail.querySelector("[data-source-body]");
      try{
        const data=await ctx.api(query("/historia/fuentes/documento",{albaran:id,seccion:section,offset}));
        if(stamp!==drillRevision||!active()||!dialog.open)return;
        box.querySelector("#ms-detail-title").textContent="Folio "+(data.resumen.folio||"sin registrar");
        const showCost=section==="partidas" && data.filas.some(r=>Object.hasOwn(r,"costo_medio_origen"));
        const lineHeaders=showCost?["Artículo","Unidades","Costo medio unitario","Importe"]:["Artículo","Unidades","Importe"];
        const originalCost=r=>r.costo_medio_origen==null?"Sin registro":units(r.costo_medio_origen)===0n?"$0.00 · Por verificar":money(units(r.costo_medio_origen));
        pane.innerHTML='<p class="ms-doc-meta">'+e(human(data.resumen.tipo))+' · Albarán '+e(id)+' · '+money(units(data.resumen.importe))+' de origen</p><div class="ms-ranges"><button data-tab="partidas" aria-pressed="'+(section==="partidas")+'">Partidas</button><button data-tab="cobros" aria-pressed="'+(section==="cobros")+'">Cobros</button></div><div class="ms-table">'+
          (data.filas.length?table(section==="partidas"?lineHeaders:["Asiento","Medio","Importe"],data.filas.map(r=>section==="partidas"?
            [r.articulo?button(r.titulo||r.articulo,"data-book",r.articulo):"Partida sin artículo de origen",e(r.cantidad),...(showCost?[originalCost(r)]:[]),money(units(r.importe))]:
            [e(r.asiento),e(human(r.forma)),money(units(r.importe))])):'<p>Sin registros en esta sección.</p>')+'</div>';
        pane.querySelectorAll("[data-tab]").forEach(b=>b.onclick=()=>openArchiveDoc(day,id,back,b.dataset.tab));
        wireBooks(pane,day,()=>openArchiveDoc(day,id,back,section,offset));detailPaging(pane,offset,data.siguiente,i=>openArchiveDoc(day,id,back,section,i));
      }catch(err){if(stamp===drillRevision&&active()&&dialog.open)detailError(pane,err,()=>openArchiveDoc(day,id,back,section,offset));}
    }
    function wireBooks(pane,day,back){
      pane.querySelectorAll("[data-book]").forEach(b=>b.onclick=()=>openBook(day,b.dataset.book,back));
    }
    async function openBook(day,id,back,offset=0){
      const stamp=++drillRevision;
      setDetail(day,"Inventario actual");detail.innerHTML='<button class="ms-link" data-back>Volver al documento</button><div data-source-body role="status">Consultando artículo…</div>';
      detail.querySelector("[data-back]").onclick=back;
      const pane=detail.querySelector("[data-source-body]");
      try{
        const row=await ctx.api(query("/informes/fuentes/articulo",{id,offset}));
        if(stamp!==drillRevision || !active() || !dialog.open)return;
        if(ctx.member.role==="gerencia"){dialog.close();ctx.go("inventario",{q:row.code||row.isbn||row.title});return;}
        box.querySelector("#ms-detail-title").textContent=row.title;
        pane.innerHTML='<p class="ms-doc-meta">Código '+e(row.code)+' · '+e(row.quantity)+' ejemplares en tienda</p><h3>Movimientos del artículo</h3><div class="ms-table">'+(row.movimientos.length?
          table(["Fecha","Movimiento","Variación"],row.movimientos.map(m=>[e(date(localDay.format(new Date(m.at)))),e(human(m.source_kind.replaceAll("_"," "))),e(m.delta)])):'<p>Sin movimientos registrados.</p>')+'</div>';
        detailPaging(pane,offset,!!row.siguiente,i=>openBook(day,id,back,i));
      }catch(err){if(stamp===drillRevision&&active()&&dialog.open)detailError(pane,err,()=>openBook(day,id,back,offset));}
    }
    async function openNative(day,d,offset=0,back=()=>openDay(day,"ventas",0,offset)){
      const stamp=++drillRevision,refund=d.kind==="devolucion";
      setDetail(day,refund?"Devolución":"Ticket de venta");
      detail.innerHTML='<button class="ms-link" data-back>Volver al detalle</button><div data-source-body role="status">Consultando documento…</div>';
      detail.querySelector("[data-back]").onclick=back;
      const pane=detail.querySelector("[data-source-body]");
      try{
        const row=await ctx.api(refund?query("/informes/fuentes/devolucion",{id:d.id}):"/ventas/"+encodeURIComponent(d.id));
        if(stamp!==drillRevision || !active() || !dialog.open)return;
        const lines=refund?[row]:row.lines;
        pane.innerHTML='<p class="ms-doc-meta">Folio '+e(d.id)+' · '+ctx.money(refund?-row.amount:row.total)+' MXN</p><div class="ms-table">'+table(["Artículo","Unidades","Precio unitario"],lines.map(l=>[button(l.title,"data-book",l.book),e(l.quantity),e(ctx.money(l.price))]))+'</div><h3>'+(refund?'Medios de reembolso':'Medios de pago')+'</h3><div class="ms-table">'+table(["Medio","Importe"],row.payments.map(p=>[e(nativeMethod({...p,medio:p.method})+(p.referencia_terminal?" · Ref. terminal: "+p.referencia_terminal:"")),e(ctx.money(refund?-p.amount:p.amount))]))+'</div>';
        if(!refund){
          for(const [label,amount] of AnaquelTicketBarcode.cashDetails(row,ctx.money)){
            const fact=document.createElement("p");fact.textContent=label+" · "+amount;pane.append(fact);
          }
        }
        wireBooks(pane,day,()=>openNative(day,d,offset,back));
      }catch(err){if(stamp===drillRevision&&active()&&dialog.open)detailError(pane,err,()=>openNative(day,d,offset,back));}
    }
    async function init(){
      q("retry").hidden=true;q("source").disabled=true;
      for(const b of box.querySelectorAll("[data-range]"))b.disabled=true;
      try{
        if(ctx.member.historia_migrada)publication=await ctx.api("/historia");
        if(!active())return;
        const requested=saved.get("fuente");
        source=requested==="piloto"?"piloto":publication?"archivo":"piloto";
        q("source").value=source;
        q("metric").value=({documentos:"documents",unidades:"units"})[saved.get("grafica")]||"net";
        q("source").querySelector('[value="archivo"]').disabled=!publication;
        q("source").disabled=false;for(const b of box.querySelectorAll("[data-range]"))b.disabled=false;
        chooseSource();
        if(!saved.has("desde")&&!saved.has("hasta")&&!saved.has("periodo")){
          if(isArchive()&&publication.inicio===publication.fin)applyPreset("day",false);
          else if(!isArchive()){
            const a=q("from").value,b=q("to").value;
            try{
              const coverage=(await ctx.api(query("/ventas/comparativo",{fuente:"actual",vista:"caja",comparar:"anual",desde:a,hasta:b}))).actual;
              if(!active()||isArchive()||preset!=="cerrados")return;
              if(!coverage.desde_cubierto || coverage.desde_cubierto===b && coverage.dias_parciales.includes(b))applyPreset("day",false);
              else if(coverage.desde_cubierto>a)q("from").value=coverage.dias_parciales.includes(coverage.desde_cubierto)?move(coverage.desde_cubierto,1):coverage.desde_cubierto;
            }catch{if(!active())return;}
          }
        }
        if(requested===source || !requested){
          const range=saved.get("periodo"),a=saved.get("desde"),b=saved.get("hasta");
          if(["day","month","cerrados","7","30","90"].includes(range))applyPreset(range,false);
          if(inRange(a,b)){
            applyPreset(["day","month","cerrados","7","30","90"].includes(range)?range:"custom",false);
            q("from").value=a;q("to").value=b;
          }
        }
        await load();
      }catch(err){
        if(active()){q("source").disabled=false;q("status").textContent=err.message;q("retry").hidden=false;}
      }
    }
    box.querySelectorAll("[data-range]").forEach(b=>b.onclick=()=>{storeSelection=true;applyPreset(b.dataset.range);if(preset!=="custom")load();});
    q("compare").onchange=()=>{storeSelection=true;load();};
    q("filters").onsubmit=ev=>{ev.preventDefault();storeSelection=true;load();};q("source").onchange=()=>{
      storeSelection=true;
      if(q("source").value==="archivo" && !publication){init();return;}
      for(const b of box.querySelectorAll("[data-range]"))b.disabled=false;
      chooseSource();load();
    };
    q("export").onclick=async()=>{
      const stamp=revision,b=q("export");b.disabled=true;
      try{await ctx.csv(articleQuery(from,to,0)+"&format=csv","anaquel-ventas-articulos-"+from+"-"+to+".csv");}
      catch(err){if(active() && stamp===revision)q("status").textContent=err.message;}
      finally{b.disabled=false;}
    };
    function chooseDetail(button,byArticle){
      if(byArticle===detailArticles)return;
      // A short alternate result must still leave room below the active control.
      // Keep only its visible card area; a long previous table can release the rest.
      const card=button.closest(".ms-list"),bounds=card.getBoundingClientRect();
      card.style.minHeight=Math.max(0,Math.ceil(Math.min(bounds.height,innerHeight-bounds.top)))+"px";
      return MesaOrden.keepPosition(button,()=>{
        detailChosen=true;detailArticles=byArticle;storeSelection=true;remember();return renderDetail(articleOffset);
      });
    }
    q("overview").onclick=ev=>chooseDetail(ev.currentTarget,false);
    q("byBook").onclick=ev=>chooseDetail(ev.currentTarget,true);
    q("basis").onchange=()=>{articleView=q("basis").value==="articulos";storeSelection=true;load();};
    q("clearScope").onclick=()=>{exact="";articleView=false;storeSelection=true;bookFilters.reset(false);load();};
    q("metric").onchange=()=>{storeSelection=true;if(result){drawChart();remember();}};
    q("retry").onclick=()=>q("source").value==="archivo" && !publication?init():load();
    q("toCash").onclick=()=>ctx.work("caja");
    q("close").onclick=()=>dialog.close();dialog.onclose=()=>{drillRevision++;detail.replaceChildren();};
    await init();
  }
  return {render};
})();
