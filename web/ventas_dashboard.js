"use strict";

window.salesDashboard=(()=>{
  const el=id=>document.getElementById(id);
  const number=new Intl.NumberFormat("es-MX");
  const dates=new Intl.DateTimeFormat("es-MX",{day:"numeric",month:"short",year:"numeric",timeZone:"UTC"});
  const shortDate=new Intl.DateTimeFormat("es-MX",{day:"numeric",month:"short",timeZone:"UTC"});
  const today=()=>new Intl.DateTimeFormat("sv-SE",{timeZone:"America/Mexico_City"}).format(new Date());
  const date=(day,short=false)=>(short?shortDate:dates).format(new Date(day+"T12:00:00Z"));
  const days=(from,to)=>Math.round((Date.parse(to)-Date.parse(from))/86400000)+1;
  const move=(s,n)=>archivePeriod.addDays(s,n);
  let info=null,view=null,revision=0,source=null,preset="30",page=0,selected=null;
  const active=()=>actor && authorizedTabs.includes("salesDashboard") && !el("salesDashboard").hidden && location.hash==="#ventas";
  function node(tag,text){const e=document.createElement(tag);if(text!==undefined)e.textContent=text;return e;}
  let drawnWidth=0;
  function money(n){
    const negative=n<0n,v=negative?-n:n;
    const fraction=String(v%10000n).padStart(4,"0").replace(/0+$/,"").padEnd(2,"0");
    return (negative?"−":"")+"$"+number.format(v/10000n)+"."+fraction;
  }
  function tenderLabel(raw){
    const parts=raw.split("·"),name=(parts.length>1?parts.slice(1).join("·"):raw).trim().toLocaleLowerCase("es-MX");
    const accents={credito:"crédito",debito:"débito",deposito:"depósito",electronica:"electrónica",spei:"SPEI",mxn:"MXN"};
    return name.replace(/\b(credito|debito|deposito|electronica|spei|mxn)\b/g,word=>accents[word]).replace(/american express/g,"American Express").replace(/^./,letter=>letter.toLocaleUpperCase("es-MX"));
  }
  function add(map,key,n){map.set(key,(map.get(key)||0n)+n);}
  function dayRow(map,day){
    if(!map.has(day))map.set(day,{day,net:0n,plus:0n,minus:0n,count:0,sales:new Map(),pay:new Map(),docs:new Set()});
    return map.get(day);
  }
  function assemble(sales,payments,archive){
    const result={rows:new Map(),pay:new Map(),net:0n,plus:0n,minus:0n,count:0};
    for(const r of sales){
      const day=dayRow(result.rows,archive?r.dia:r.localDay);
      if(archive){
        const net=archivePeriod.units(r.neto);
        day.net+=net;day.plus+=archivePeriod.units(r.positivos);day.minus+=archivePeriod.units(r.negativos);
        day.count+=Number(r.documentos);add(day.sales,r.tipo,net);
      }else{
        const n=BigInt(r.centavos)*100n;
        day.net+=n;if(n>0n)day.plus+=n;else day.minus+=n;
        day.docs.add(r.documento);day.count=day.docs.size;add(day.sales,r.tipo==="devolucion"?"Devoluciones":"Ventas",n);
        const label=r.medio==="tarjeta"?cardTypes.label(r.tarjeta_tipo):"Efectivo";
        add(day.pay,label,n);add(result.pay,label,n);
      }
    }
    for(const r of payments){
      const n=archivePeriod.units(r.neto),label=r.forma||"Sin forma registrada";
      add(dayRow(result.rows,r.dia).pay,label,n);add(result.pay,label,n);
    }
    for(const row of result.rows.values()){result.net+=row.net;result.plus+=row.plus;result.minus+=row.minus;result.count+=row.count;}
    return result;
  }
  async function pilotRows(from,to,alive){
    const all=[],calendar=new Intl.DateTimeFormat("sv-SE",{timeZone:"America/Mexico_City"});
    for(let end=to;end>=from;){
      const start=[from,move(end,-364)].sort().pop();
      for(let offset=0;;offset+=50){
        if(!alive())throw Error("La consulta cambió.");
        const data=await request("informes/ventas?"+new URLSearchParams({desde:start,hasta:end,offset:String(offset)}));
        if(!alive())throw Error("La consulta cambió.");
        for(const r of data)all.push({...r,localDay:calendar.format(new Date(r.at))});
        if(data.length<50)break;
      }
      end=move(start,-1);
    }
    return all;
  }
  async function read(from,to,alive,compare=false){
    if(source==="piloto")return assemble(await pilotRows(from,to,alive),[],false);
    const [sales,pay]=await Promise.all([archivePeriod.pages("ventas",from,to,alive),compare?[]:archivePeriod.pages("pagos",from,to,alive)]);
    return assemble(sales,pay,true);
  }
  function metric(title,value,note){
    const item=node("div");item.append(node("dt",title),node("dd",value),node("small",note));return item;
  }
  function kpis(result,prior,from,to){
    let comparison=source==="archivo"?"Sin período anterior completo en el archivo.":"Sin registros en el período anterior.";
    if(prior){
      const delta=result.net-prior.net;
      comparison=(delta>0n?"+":"")+money(delta)+" vs. "+date(move(from,-days(from,to)),true)+"–"+date(move(from,-1),true);
    }
    el("salesMetrics").replaceChildren(metric("Ventas netas",money(result.net),comparison),
      metric(source==="archivo"?"Ventas en positivo":"Ventas cobradas",money(result.plus),"Total antes de descontar los importes negativos."),
      metric(source==="archivo"?"Importes en negativo":"Devoluciones",money(result.minus),"Importe que reduce las ventas netas."),
      metric("Documentos",number.format(result.count),source==="archivo"?"Documentos comerciales del archivo.":"Ventas y devoluciones de Anaquel."));
  }
  function svg(name,attrs,text){
    const item=document.createElementNS("http://www.w3.org/2000/svg",name);
    for(const [k,v] of Object.entries(attrs))item.setAttribute(k,v);
    if(text!==undefined)item.textContent=text;return item;
  }
  function graph(){
    const {from,to,result}=view,points=[];
    for(let d=from;d<=to;d=move(d,1))points.push({day:d,value:result.rows.get(d)?.net||0n});
    const values=points.map(p=>Number(p.value)/10000),low=Math.min(0,...values),high=Math.max(0,...values);
    const min=low,max=high===low?low+1:high,span=max-min;
    const W=Math.max(250,Math.round(el("salesPlot").getBoundingClientRect().width)),H=W<450?210:250,L=W<450?58:67,R=12,T=16,B=35;
    drawnWidth=W;
    const x=i=>points.length===1?(W+L-R)/2:L+i/(points.length-1)*(W-L-R);
    const y=v=>T+(max-v)/span*(H-T-B);
    const root=svg("svg",{viewBox:"0 0 "+W+" "+H,role:"button",tabindex:0,"aria-label":"Gráfica de ventas netas. Use las flechas para elegir un día e Intro para abrir sus documentos."});
    const compact=new Intl.NumberFormat("es-MX",{notation:"compact",maximumFractionDigits:1});
    for(let i=0;i<4;i++){
      const v=min+span*i/3,py=y(v);
      root.append(svg("line",{x1:L,x2:W-R,y1:py,y2:py,class:"sales-grid"}),svg("text",{x:L-8,y:py+4,"text-anchor":"end"},compact.format(v)));
    }
    root.append(svg("line",{x1:L,x2:W-R,y1:y(0),y2:y(0),class:"sales-zero"}));
    const coords=values.map((v,i)=>x(i)+","+y(v));
    root.append(svg("path",{d:"M"+x(0)+","+y(0)+" L"+coords.join(" L")+" L"+x(points.length-1)+","+y(0)+" Z",fill:"#e3ede5"}));
    root.append(svg("path",{d:"M"+coords.join(" L"),class:"sales-line"}));
    for(const i of new Set([0,Math.floor((points.length-1)/2),points.length-1])){
      root.append(svg("text",{x:x(i),y:H-10,"text-anchor":i===0?"start":i===points.length-1?"end":"middle"},date(points[i].day,true)));
    }
    const marker=svg("circle",{r:4,fill:"var(--green)"});root.append(marker);
    let position=points.length-1;
    const select=i=>{
      position=Math.max(0,Math.min(points.length-1,i));const pt=points[position];
      marker.setAttribute("cx",x(position));marker.setAttribute("cy",y(values[position]));
      el("salesTrendNote").textContent=date(pt.day)+" · "+money(pt.value);
    };
    const nearest=e=>{const bounds=root.getBoundingClientRect();return Math.round((((e.clientX-bounds.left)/bounds.width)*W-L)/(W-L-R)*(points.length-1));};
    root.addEventListener("pointermove",e=>select(nearest(e)));root.addEventListener("click",e=>{select(nearest(e));showDay(points[position].day);});
    root.addEventListener("keydown",e=>{
      if(e.key==="ArrowRight"||e.key==="ArrowLeft"){e.preventDefault();select(position+(e.key==="ArrowRight"?1:-1));root.setAttribute("aria-label",el("salesTrendNote").textContent+" · Intro abre el detalle");}
      if(e.key==="Enter"||e.key===" "){e.preventDefault();showDay(points[position].day);}
    });
    select(position);el("salesPlot").replaceChildren(root);
  }
  function methods(){
    const rows=Array.from(view.result.pay.entries()).sort((a,b)=>Number((b[1]<0n?-b[1]:b[1])-(a[1]<0n?-a[1]:a[1])));
    el("salesPayNote").textContent=source==="archivo"?"Neto por fecha del asiento.":"Neto de ventas y devoluciones.";
    const max=rows.reduce((n,[,v])=>Math.max(n,Math.abs(Number(v))),0);
    el("salesMethods").replaceChildren();
    if(!rows.length){el("salesMethods").append(node("p","Sin cobros registrados en este período."));return;}
    let remainder=null;
    if(rows.length>5){
      remainder=node("details");remainder.append(node("summary","Otros "+(rows.length-5)+" medios"));
    }
    rows.forEach(([name,value],index)=>{
      const row=node("div"),bar=node("progress");
      row.className="sales-method";row.dataset.tone=String(index%5);bar.className="sales-bar";bar.setAttribute("aria-hidden","true");
      bar.max=max||1;bar.value=Math.abs(Number(value));row.append(node("span",tenderLabel(name)),node("strong",money(value)),bar);
      (index<5?el("salesMethods"):remainder).append(row);
    });
    if(remainder)el("salesMethods").append(remainder);
  }
  function table(headings,rows){
    const grid=node("table"),head=grid.createTHead().insertRow(),body=grid.createTBody();
    for(const label of headings){const th=node("th",label);th.scope="col";head.append(th);}
    for(const cells of rows){const row=body.insertRow();for(const value of cells){const cell=row.insertCell();if(value instanceof Node)cell.append(value);else cell.textContent=value;}}
    return grid;
  }
  function daily(){
    const all=Array.from(view.result.rows.values()).sort((a,b)=>b.day.localeCompare(a.day)),start=page*10;
    const rows=all.slice(start,start+10).map(r=>{
      const button=node("button",date(r.day));button.type="button";button.className="source-link";
      button.setAttribute("aria-label","Ver movimientos del "+date(r.day));button.onclick=()=>showDay(r.day);
      return [button,number.format(r.count),money(r.plus),money(r.minus),money(r.net)];
    });
    el("salesDays").replaceChildren(rows.length?table(["Fecha","Documentos","Positivos","Negativos","Neto"],rows):node("p","Sin movimientos registrados en estas fechas."));
    el("salesDailyCount").textContent=number.format(all.length)+(all.length===1?" día con actividad":" días con actividad");
    el("salesPaging").hidden=all.length<=10;el("salesPrev").disabled=!page;el("salesNext").disabled=start+10>=all.length;
    el("salesPage").textContent="Página "+(page+1)+" de "+Math.max(1,Math.ceil(all.length/10));
  }
  function showDay(day){
    selected=day;
    const r=view.result.rows.get(day);el("salesDayTitle").textContent=date(day);
    el("salesDayScope").textContent=(source==="archivo"?"Archivo migrado":"Operaciones del piloto")+" · "+money(r?.net||0n)+" MXN netos";
    const content=el("salesDayContent");content.replaceChildren();
    for(const [heading,entries,first] of [["Ventas por tipo",r?.sales,"Tipo de documento"],["Cobros por medio",r?.pay,"Medio de pago"]]){
      content.append(node("h3",heading));
      if(entries?.size){const wrap=node("div");wrap.className="table-scroll";wrap.append(table([first,"Neto"],Array.from(entries,([key,val])=>[entries===r.pay?tenderLabel(key):key,money(val)])));content.append(wrap);}
      else content.append(node("p","Sin movimientos."));
    }
    el("salesDayOpen").disabled=!r?.count && !r?.pay.size;
    el("salesDayOpen").textContent=r?.count?"Abrir documentos del día":"Abrir cobros del día";
    el("salesDayDialog").showModal();
  }
  function setRange(choice){
    preset=choice;el("salesCustom").hidden=choice!=="custom";
    for(const b of document.querySelectorAll("#salesDates [data-days]"))b.setAttribute("aria-pressed",String(b.dataset.days===choice));
    if(choice==="custom"){el("salesFrom").focus();return;}
    const end=source==="archivo"?info.fin:today(),start=move(end,1-Number(choice));
    el("salesTo").value=end;el("salesFrom").value=source==="archivo" && start<info.inicio?info.inicio:start;
  }
  function selectSource(){
    source=el("salesSource").value;
    el("salesScope").textContent=source==="archivo"?"Historial de la tienda · Archivo migrado hasta el "+date(info.fin):"Ventas y devoluciones registradas en el piloto.";
    for(const id of ["salesFrom","salesTo"]){el(id).min=source==="archivo"?info.inicio:"";el(id).max=source==="archivo"?info.fin:today();}
    setRange(preset==="custom"?"30":preset);
  }
  async function load(){
    const task=++revision,alive=()=>task===revision && active();
    const from=el("salesFrom").value,to=el("salesTo").value;
    el("salesData").hidden=true;el("salesRetry").hidden=true;el("salesStatus").textContent="Consultando ventas…";
    el("salesRange").textContent="";
    try{
      if(!from || !to || from>to || source==="archivo" && (from<info.inicio || to>info.fin) || source==="piloto" && to>today())throw Error("Revise las fechas del período.");
      const n=days(from,to),priorFrom=move(from,-n);
      if(source==="piloto" && n>366)throw Error("Para las operaciones del piloto, consulte hasta 366 días a la vez.");
      const result=await read(from,to,alive);
      if(!alive())return;
      view={from,to,result};page=0;el("salesRange").textContent=date(from)+" – "+date(to)+" · MXN";
      el("salesCoverage").textContent=source==="archivo" && to===info.fin?"El "+date(to)+" es la última fecha con registros y puede ser una jornada parcial.":"";
      el("salesData").hidden=false;
      kpis(result,null,from,to);graph();methods();daily();
      el("salesStatus").textContent=result.rows.size?"":"Sin actividad en el período seleccionado.";
      if(source==="piloto" || priorFrom>=info.inicio){
        try{const prior=await read(priorFrom,move(from,-1),alive,true);if(alive())kpis(result,prior,from,to);}
        catch(e){if(alive())el("salesMetrics").querySelector("small").textContent="No se pudo consultar el período anterior.";}
      }
    }catch(e){if(alive()){el("salesStatus").textContent=e.message;el("salesRetry").hidden=false;}}
  }
  async function open(){
    if(!active())return;
    if(source){await load();return;}
    const task=++revision;
    try{
      if(actor.historia_migrada)info=await request("historia");
      if(task!==revision || !active())return;
      el("salesSource").querySelector('[value=archivo]').disabled=!info;
      el("salesSource").value=info?"archivo":"piloto";selectSource();await load();
    }catch(e){if(task===revision && active()){el("salesStatus").textContent=e.message;el("salesRetry").hidden=false;}}
  }
  function clear(){
    ++revision;view=null;source=null;info=null;preset="30";selected=null;page=0;
    if(el("salesDayDialog").open)el("salesDayDialog").close();
    for(const id of ["salesScope","salesRange","salesCoverage","salesMetrics","salesPlot","salesMethods","salesDays","salesStatus","salesDayTitle","salesDayContent","salesDayScope"])el(id).replaceChildren();
    el("salesRetry").hidden=true;el("salesData").hidden=true;
  }
  if(el("salesDashboard")){
    if(window.ResizeObserver)new ResizeObserver(()=>{
      if(view && active() && !el("salesData").hidden && Math.abs(el("salesPlot").getBoundingClientRect().width-drawnWidth)>1)graph();
    }).observe(el("salesPlot"));
    for(const b of document.querySelectorAll("#salesDates [data-days]"))b.onclick=()=>{setRange(b.dataset.days);if(b.dataset.days!=="custom")load();};
    el("salesSource").onchange=()=>{selectSource();load();};
    el("salesDates").onsubmit=e=>{e.preventDefault();load();};
    el("salesRetry").onclick=()=>source?load():open();
    el("salesPrev").onclick=()=>{page--;daily();};el("salesNext").onclick=()=>{page++;daily();};
    el("salesDayClose").onclick=()=>el("salesDayDialog").close();
    el("salesDayOpen").onclick=()=>{
      el("salesDayDialog").close();
      if(source==="archivo"){window.historicalReports.day(selected,view.result.rows.get(selected)?.count?"ventas":"pagos");return;}
      el("reportName").value="ventas";el("startDate").value=selected;el("endDate").value=selected;storeNavigation.go("/gestion#informes");
    };
  }
  return {open,clear};
})();
