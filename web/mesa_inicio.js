"use strict";

window.MesaInicio=(()=>{
  const numbers=new Intl.NumberFormat("es-MX");
  const localDate=new Intl.DateTimeFormat("sv-SE",{timeZone:"America/Mexico_City"});
  const dateLabel=new Intl.DateTimeFormat("es-MX",{day:"numeric",month:"short",year:"numeric",timeZone:"UTC"});
  const shortDate=new Intl.DateTimeFormat("es-MX",{day:"numeric",month:"short",timeZone:"UTC"});
  const asDate=day=>new Date(day+"T12:00:00Z");
  const move=(day,n)=>new Date(asDate(day).getTime()+n*86400000).toISOString().slice(0,10);
  const display=day=>dateLabel.format(asDate(day));
  const query=(path,fields)=>path+"?"+new URLSearchParams(fields);
  function originalAmount(value){
    const match=String(value).match(/^(-?)([0-9]+)(?:\.([0-9]{1,4}))?$/);
    if(!match)throw Error("Importe de origen inválido.");
    return (match[1]?-1n:1n)*(BigInt(match[2])*10000n+BigInt((match[3]||"").padEnd(4,"0")));
  }
  function pesos(units){
    const abs=units<0n?-units:units;
    return (units<0n?"−":"")+"$"+numbers.format(abs/10000n)+"."+String(abs%10000n).padStart(4,"0").replace(/0+$/,"").padEnd(2,"0");
  }
  function el(tag,text,classes){
    const n=document.createElement(tag);if(text!=null)n.textContent=text;if(classes)n.className=classes;return n;
  }
  function destination(section,params={}){const query=new URLSearchParams(params).toString();return "/app/"+section+(query?"?"+query:"");}
  function stat(container,label,value,href){
    const a=el("a",null,"home-stat");a.href=href;a.append(el("span",label),el("strong",value));container.append(a);return a;
  }
  function chart(host,values,unit,openDay){
    const amounts=values.map(x=>Number(x.value));
    const max=Math.max(0,...amounts),min=Math.min(0,...amounts),range=max-min||1,baseline=(-min/range)*100;
    const figure=el("figure",null,"home-trend"),legend=el("figcaption","Venta neta diaria");
    const graph=el("div",null,"home-week");graph.style.setProperty("--home-zero",baseline+"%");
    for(const {day,value} of values){
      const one=el("a",null,"home-day");one.href=openDay(day);one.setAttribute("aria-label",display(day)+" · "+pesos(value)+" "+unit+". Ver ventas de la fecha.");
      one.title=display(day)+" · "+pesos(value)+" "+unit;
      const track=el("span",null,"home-day-track"),bar=el("i");
      bar.style.bottom=(baseline+Math.min(0,Number(value))/range*100)+"%";
      bar.style.height=(Math.abs(Number(value))/range*100)+"%";
      if(value<0n)bar.className="negative";
      if(value===0n)bar.className="zero";
      track.setAttribute("aria-hidden","true");track.append(bar);one.append(track,el("small",shortDate.format(asDate(day))));graph.append(one);
    }
    figure.append(legend,graph);host.append(figure);
  }
  async function sales(host,ctx){
    const archived=!!ctx.member.historia_migrada;
    const hist=archived?await ctx.api("/historia"):null;
    if(!ctx.active())return;
    const end=archived?hist.fin:localDate.format(new Date());
    const week=move(end,-6),start=archived && week<hist.inicio?hist.inicio:week;
    const dates={desde:start,hasta:end},source=archived?"archivo":"piloto";
    const ledger=async()=>{
      const sums=new Map();
      for(let offset=0;;offset+=50){
        if(!ctx.active())return null;
        const data=await ctx.api(query(archived?"/historia/ventas":"/informes/ventas",{...dates,offset}));
        const rows=archived?data.filas:data;
        if(!Array.isArray(rows) || rows.length>50 || (archived && data.siguiente && rows.length!==50))throw Error("El resumen de ventas está incompleto.");
        for(const row of rows){
          const day=archived?row.dia:localDate.format(new Date(row.at));
          sums.set(day,(sums.get(day)||0n)+(archived?originalAmount(row.neto):BigInt(row.centavos)*100n));
        }
        if(archived?!data.siguiente:rows.length<50)return sums;
      }
    };
    const [days,articles]=await Promise.allSettled([ledger(),ctx.api(query("/informes/ventas/articulos/resumen",{...dates,fuente:archived?"historico":"actual"}))]);
    if(!ctx.active())return;
    if(days.status==="rejected")throw days.reason;
    const movements=days.value;
    const url=destination("ventas",{...dates,fuente:source,periodo:"7"});
    const unit=archived?"Importe de origen":"MXN";
    const context=el("p",null,"home-context");context.textContent=(archived?"Archivo histórico":"Operación actual")+" · "+display(start)+" – "+display(end)+" · "+unit;
    const stats=el("div",null,"home-stats");
    const total=[...movements.values()].reduce((a,b)=>a+b,0n);
    stat(stats,"Ventas netas",pesos(total),url).classList.add("home-primary-stat");
    const byBook=destination("ventas",{...dates,fuente:source,periodo:"7",vista:"libros"});
    stat(stats,"Unidades netas vendidas",articles.status==="fulfilled"?numbers.format(articles.value.totales.unidades):"Sin datos",byBook);
    const more=el("a","Ver ventas","home-more");more.href=url;
    host.replaceChildren(el("h2","Ventas"),context,stats);
    const series=[];
    for(let day=start;day<=end;day=move(day,1))series.push({day,value:movements.get(day)||0n});
    chart(host,series,unit,day=>destination("ventas",{fuente:source,desde:day,hasta:day,periodo:"day"}));
    if(!movements.size)host.append(el("p","Sin movimientos de venta en estas fechas.","home-context"));
    if(archived)host.append(el("p","El último día del archivo puede ser parcial.","home-context"));
    host.append(more);
  }
  async function inventory(host,ctx){
    const summary=await ctx.api("/inventario/resumen");
    if(!ctx.active())return;
    const stock=destination("inventario",{saldo:"positivo"});
    const held=destination("inventario",{saldo:"apartado",ordenar:"apartado",direccion:"desc"});
    const available=destination("inventario",{saldo:"positivo",ordenar:"disponible",direccion:"desc"});
    const stats=el("div",null,"home-stats home-inventory-stats");
    const primary=stat(stats,"Unidades en tienda",numbers.format(summary.unidades_en_existencia),stock);
    primary.classList.add("home-primary-stat");
    primary.dataset.homeMeasure="fisicas";
    primary.append(el("small","En "+numbers.format(summary.positivos)+(summary.positivos===1?" artículo":" artículos")));
    stat(stats,"Unidades apartadas",numbers.format(summary.unidades_apartadas),held).dataset.homeMeasure="apartadas";
    stat(stats,"Disponibles para venta",numbers.format(summary.unidades_vendibles),available).dataset.homeMeasure="disponibles";
    const chart=el("section",null,"home-dist");chart.setAttribute("aria-label","Artículos por saldo físico");
    chart.append(el("h3","Artículos por saldo físico"),el("p",numbers.format(summary.articulos)+" artículos registrados","home-context"));
    for(const [label,key,filter] of [["Con existencias","positivos","positivo"],["En cero","cero","cero"],["Saldo negativo","negativos","negativo"]]){
      const a=el("a",null,"home-balance "+filter);a.href=destination("inventario",{saldo:filter});
      const bar=el("span",null,"home-bar"),fill=el("i");
      fill.style.width=(summary.articulos?100*summary[key]/summary.articulos:0)+"%";
      bar.append(fill);bar.setAttribute("aria-hidden","true");
      a.append(el("span",label),bar,el("b",numbers.format(summary[key])));chart.append(a);
    }
    const more=el("a","Ver inventario","home-more");more.href=destination("inventario");
    host.replaceChildren(el("h2","Inventario"));
    host.append(stats);
    if(summary.negativos){
      const audit=el("div",null,"home-net-balances");
      audit.append(el("p","Totales con saldos negativos"));
      for(const [label,value,column] of [["Físicas",summary.unidades_fisicas_netas,"fisico"],["Disponibles",summary.unidades_disponibles_netas,"disponible"]]){
        const a=el("a");a.href=destination("inventario",{ordenar:column,direccion:"asc"});
        a.append(el("span",label+" "),el("b",numbers.format(value)));audit.append(a);
      }
      host.append(audit);
    }
    host.append(chart,more);
  }
  function mount(host,ctx){
    const loads=[];
    if(["contabilidad","gerencia"].includes(ctx.member.role))loads.push(["Ventas",sales]);
    if(["almacen","gerencia"].includes(ctx.member.role))loads.push(["Inventario",inventory]);
    host.hidden=!loads.length;
    for(const [label,load] of loads){
      const card=el("section",null,"mesa-card home-insight");card.dataset.homeInsight=label;host.append(card);
      async function refresh(){
        card.replaceChildren(el("h2",label),el("p","Cargando datos…","home-context"));card.setAttribute("aria-busy","true");
        try{await load(card,ctx);}
        catch(err){
          if(!ctx.active())return;
          const msg=el("p",err.message,"home-context"),button=el("button","Reintentar","mesa-button");msg.setAttribute("role","alert");
          button.type="button";button.onclick=refresh;card.replaceChildren(el("h2",label),msg,button);
        }finally{if(ctx.active())card.removeAttribute("aria-busy");}
      }
      refresh();
    }
  }
  return {mount};
})();
