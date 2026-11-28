"use strict";

window.MesaSeriesVentas=(()=>{
  const colors=["#214c3e","#293956","#aa7441","#547881","#805b72","#78844f","#945647","#687585"];
  const areaColor={libreria:0,papeleria:1,restaurante:2,sin_clasificar:7};
  const number=new Intl.NumberFormat("es-MX"),compact=new Intl.NumberFormat("es-MX",{notation:"compact",maximumFractionDigits:1});
  const day=new Intl.DateTimeFormat("es-MX",{day:"numeric",month:"short",timeZone:"UTC"});
  const yearDay=new Intl.DateTimeFormat("es-MX",{day:"numeric",month:"short",year:"numeric",timeZone:"UTC"});
  const month=new Intl.DateTimeFormat("es-MX",{month:"short",year:"numeric",timeZone:"UTC"});
  const missing="Sin datos";
  function element(parent,tag,text,className){
    const el=document.createElement(tag);if(text!=null)el.textContent=text;if(className)el.className=className;
    parent.append(el);return el;
  }
  function svg(parent,tag,attributes){
    const el=document.createElementNS("http://www.w3.org/2000/svg",tag);
    for(const [key,value] of Object.entries(attributes))el.setAttribute(key,value);
    parent.append(el);return el;
  }
  function button(parent,label,action){
    const el=element(parent,"button",label);el.type="button";el.onclick=action;return el;
  }
  function format(value,metric){
    if(value==null)return missing;
    const [whole,tail=""]=String(value).split(".");
    if(metric!=="importe")return number.format(BigInt(whole));
    const fraction=tail.replace(/0+$/,"").padEnd(2,"0");
    return (whole.startsWith("-")?"−$":"$")+number.format(BigInt(whole.replace(/^-/,"")))+"."+fraction;
  }
  function date(iso){return new Date(iso+"T12:00:00Z");}
  function timeLabel(period,interval){
    if(interval==="año")return period.desde.slice(0,4);
    if(interval==="mes")return month.format(date(period.desde));
    return day.format(date(period.desde));
  }
  function fullPeriod(period){
    const from=yearDay.format(date(period.desde));
    return period.desde===period.hasta?from:from+" – "+yearDay.format(date(period.hasta));
  }
  function marker(parent,i,x,y,color,r){
    const style={fill:color,stroke:"white","stroke-width":0.7};
    switch(i%4){
      case 0:return svg(parent,"circle",{...style,cx:x,cy:y,r});
      case 1:return svg(parent,"rect",{...style,x:x-r,y:y-r,width:2*r,height:2*r});
      case 2:return svg(parent,"path",{...style,d:`M ${x} ${y-r-1} l ${r+1} ${r+1} l ${-r-1} ${r+1} l ${-r-1} ${-r-1} Z`});
      default:return svg(parent,"path",{...style,d:`M ${x} ${y-r-1} l ${r+1} ${2*r+1} h ${-2*r-2} Z`});
    }
  }
  function mount(host,{api,active,onChange}){
    let revision=0,controller,observer;
    function clear(){
      revision++;controller?.abort();observer?.disconnect();host.replaceChildren();host.removeAttribute("aria-busy");
    }
    function draw(data){
      const periods=data.periodos,groups=data.series,metric=data.metrica,stacked=data.aditivo;
      if(!groups.length || !periods.length){
        const covered=periods.some(p=>p.cobertura!=="sin_datos");
        element(host,"p",covered?"Sin ventas en las fechas con datos.":"Sin datos para este período.","mvs-note");return;
      }
      const names=groups.map(s=>{
        const area=data.dimension==="subcategoria" && window.MesaFiltrosLibros?.areas[s.filtro?.area];
        if(data.dimension==="categoria")return MesaFiltrosLibros.categoryLabel(s.etiqueta);
        return area?area+" · "+s.etiqueta:s.etiqueta;
      });
      const palette=groups.map((s,i)=>colors[(data.dimension==="area"?areaColor[s.valor]??i:i)%colors.length]);
      const values=groups.map(s=>s.valores.map(v=>v==null?null:Number(v)));
      const count=periods.length,last=count-1;
      let lo=0,hi=0;
      for(let j=0;j<count;j++){
        let positive=0,negative=0;
        for(const row of values){
          const v=row[j];if(v==null)continue;
          if(stacked){if(v<0)negative+=v;else positive+=v;}
          else {lo=Math.min(lo,v);hi=Math.max(hi,v);}
        }
        lo=Math.min(lo,negative);hi=Math.max(hi,positive);
      }
      if(lo===hi)hi=1;
      const rough=(hi-lo)/4,base=10**Math.floor(Math.log10(rough));
      const unit=metric==="unidades"?Math.max(1,base):base;
      const step=unit*([1,2,5,10].find(v=>v>=rough/unit)||10);
      lo=Math.floor(lo/step)*step;hi=Math.ceil(hi/step)*step;
      const frame=element(host,"div",null,"mvs-frame");
      const chart=element(frame,"div",null,"mvs-chart");
      const axis=element(chart,"div",null,"mvs-axis");axis.setAttribute("aria-hidden","true");
      const plot=element(chart,"div",null,"mvs-plot");
      const panel=element(frame,"div",null,"mvs-panel");
      const selected=element(panel,"div",null,"mvs-reading");
      const previous=button(selected,"‹",()=>select(index-1)),stamp=element(selected,"strong"),next=button(selected,"›",()=>select(index+1));
      previous.setAttribute("aria-label","Período anterior");next.setAttribute("aria-label","Período siguiente");
      const legend=element(panel,"ul",null,"mvs-legend"),outputs=[];
      groups.forEach((s,i)=>{
        const item=element(legend,"li"),canFilter=onChange && s.filtro && Object.keys(s.filtro).length;
        const label=canFilter?button(item,"",()=>onChange(s.filtro)):element(item,"span");
        label.className="mvs-key";
        if(canFilter)label.setAttribute("title","Filtrar ventas por "+names[i]);
        const swatch=svg(label,"svg",{width:14,height:14,viewBox:"0 0 14 14","aria-hidden":"true"});
        if(stacked)svg(swatch,"rect",{x:1,y:2,width:12,height:10,rx:2,fill:palette[i]});
        else marker(swatch,i,7,7,palette[i],5);
        element(label,"span",names[i]);outputs.push(element(label,"strong"));
        if(canFilter){
          const arrow=element(label,"span","›","mvs-arrow");
          arrow.setAttribute("aria-hidden","true");
        }
      });
      const notes=[metric==="importe"?(data.unidad_monetaria==="MXN"?"MXN":"Importes del archivo"):"Unidades netas"];
      if(data.grupos>groups.length)notes.push(groups.some(s=>s.valor==null)?number.format(data.grupos)+" grupos en total":groups.length+" de "+number.format(data.grupos)+" grupos");
      if(!stacked)notes.push("Un artículo puede aparecer en varios grupos");
      if(periods.some(p=>p.cobertura==="sin_datos"))notes.push("El gris indica fechas sin datos");
      element(host,"p",notes.join(" · "),"mvs-note");
      const chartName=metric==="importe"?"Importe neto":"Unidades netas";
      plot.setAttribute("role","slider");plot.setAttribute("aria-label",chartName+" por período");
      plot.setAttribute("aria-valuemin","1");plot.setAttribute("aria-valuemax",String(count));plot.tabIndex=0;
      const drawing=svg(plot,"svg",{"aria-hidden":"true",focusable:"false"});
      const ticks=element(chart,"div",null,"mvs-xaxis");ticks.setAttribute("aria-hidden","true");
      for(const j of new Set(count<4?[0,last]:[0,Math.floor(last/2),last]))element(ticks,"span",timeLabel(periods[j],data.intervalo));
      let index=last;
      let cursor,guide,markers;
      const y=value=>4+(hi-value)/(hi-lo)*92;
      for(let i=0;i<=Math.round((hi-lo)/step);i++){
        const value=hi-i*step,label=element(axis,"span",(metric==="importe"?"$":"")+compact.format(value));
        label.style.top=y(value)+"%";
      }
      function select(j){
        index=Math.max(0,Math.min(last,j));
        if(cursor)cursor.setAttribute("x",(index/count)*plot.clientWidth);
        if(guide){
          const center=(index+.5)/count*plot.clientWidth;
          guide.setAttribute("x1",center);guide.setAttribute("x2",center);
        }
        markers?.(index);
        previous.disabled=index===0;next.disabled=index===last;
        const period=periods[index],coverage={sin_datos:"Sin datos",parcial:"Cobertura parcial"}[period.cobertura];
        const caption=fullPeriod(period)+(coverage?" · "+coverage:"");stamp.textContent=caption;
        plot.setAttribute("aria-valuenow",String(index+1));
        plot.setAttribute("aria-valuetext",caption+" · "+groups.map((s,i)=>names[i]+" "+format(s.valores[index],metric)).join(", "));
        groups.forEach((s,i)=>{
          const amount=format(s.valores[index],metric),value=outputs[i];
          value.textContent=amount;
          if(value.parentElement.tagName==="BUTTON")value.parentElement.setAttribute("aria-label","Filtrar ventas por "+names[i]+" · "+amount);
        });
      }
      function paint(){
        const width=plot.clientWidth,height=plot.clientHeight;if(!width || !height)return;
        drawing.setAttribute("viewBox","0 0 "+width+" "+height);drawing.replaceChildren();
        const cell=width/count,x=j=>(j+0.5)*cell,py=v=>y(v)*height/100;
        periods.forEach((period,j)=>{
          if(period.cobertura==="sin_datos")svg(drawing,"rect",{x:j*cell,y:0,width:cell,height,fill:"#d9dfe3"});
        });
        cursor=svg(drawing,"rect",{y:0,width:cell,height,fill:"#214c3e","fill-opacity":.09,rx:3});
        for(let i=0;i<=Math.round((hi-lo)/step);i++){
          const value=hi-i*step;
          svg(drawing,"line",{x1:0,x2:width,y1:py(value),y2:py(value),stroke:Math.abs(value)<step/100?"#68797b":"#d9dfe3"});
        }
        guide=svg(drawing,"line",{y1:0,y2:height,stroke:"#52715f","stroke-dasharray":"3 4","stroke-width":.9});
        if(stacked){
          const positive=Array(count).fill(0),negative=Array(count).fill(0),bar=Math.min(46,cell*.78);
          values.forEach((row,i)=>row.forEach((v,j)=>{
            if(v==null || !v)return;
            const acc=v>0?positive:negative,start=acc[j];acc[j]+=v;
            svg(drawing,"rect",{x:x(j)-bar/2,y:py(Math.max(start,acc[j])),width:bar,height:Math.abs(py(start)-py(acc[j])),fill:palette[i]});
          }));
        }else{
          values.forEach((row,i)=>{
            const pointX=j=>count===1 && groups.length>1?width*(i+1)/(groups.length+1):x(j);
            let path="",connected=false;
            row.forEach((v,j)=>{
              if(v==null){connected=false;return;}
              path+=(connected?" L ":" M ")+pointX(j)+" "+py(v);connected=true;
            });
            if(path)svg(drawing,"path",{d:path,fill:"none",stroke:palette[i],"stroke-width":2,"stroke-dasharray":i>=4?"5 3":"none"});
            row.forEach((v,j)=>{if(v!=null && row[j-1]==null && row[j+1]==null)marker(drawing,i,pointX(j),py(v),palette[i],3);});
          });
          const highlights=svg(drawing,"g",{});
          markers=j=>{
            highlights.replaceChildren();
            values.forEach((row,i)=>{
              if(row[j]==null)return;
              const pos=count===1 && groups.length>1?width*(i+1)/(groups.length+1):x(j);
              marker(highlights,i,pos,py(row[j]),palette[i],4);
            });
          };
        }
        select(index);
      }
      plot.onkeydown=event=>{
        const target={ArrowLeft:index-1,ArrowRight:index+1,ArrowDown:index-1,ArrowUp:index+1,Home:0,End:last}[event.key];
        if(target!=null){event.preventDefault();select(target);}
      };
      const point=event=>select(Math.floor((event.clientX-plot.getBoundingClientRect().left)/plot.clientWidth*count));
      plot.onclick=point;plot.onpointermove=event=>{if(event.pointerType==="mouse")point(event);};
      select(index);paint();observer=new ResizeObserver(paint);observer.observe(plot);
    }
    async function load(scope,dimension,metrica){
      clear();
      if(!scope?.desde || !scope.hasta)return;
      const run=revision;
      controller=new AbortController();host.setAttribute("aria-busy","true");
      const status=element(host,"p","Consultando ventas…","mvs-note");status.setAttribute("role","status");
      try{
        const params=new URLSearchParams({...scope,dimension,metrica});
        const data=await api("/informes/ventas/articulos/series?"+params,{signal:controller.signal});
        if(run!==revision || !active())return;
        host.replaceChildren();draw(data);
      }catch(error){
        if(run!==revision || !active())return;
        host.replaceChildren();element(host,"p",error.message||"No se pudo consultar la gráfica.","mvs-note");
        button(host,"Reintentar",()=>load(scope,dimension,metrica));
      }finally{if(run===revision)host.removeAttribute("aria-busy");}
    }
    return {load,clear};
  }
  return {mount};
})();
