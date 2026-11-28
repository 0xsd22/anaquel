"use strict";
window.MesaRanking=(()=>{
  const groups={area:"Área de negocio",subcategoria:"Subcategoría",editorial:"Editorial",distribuidor:"Distribuidor",categoria:"Categoría",autor:"Autor",titulo:"Artículo"};
  const number=new Intl.NumberFormat("es-MX");
  function mount(host,{api,params,active,read,onChange,onPick,amount,comparison,compareValue}){
    host.innerHTML='<header><h2>Ventas por grupo</h2></header><div class="mr-controls"><label>Agrupar por<select data-rank="dim"></select></label><label>Medir en<select data-rank="metric"><option value="importe">Importe neto</option><option value="unidades">Unidades netas</option></select></label></div><div data-rank="list" class="mr-list"></div><p data-rank="note"></p><nav aria-label="Páginas de ventas por grupo" data-rank="nav"></nav>';
    const q=k=>host.querySelector('[data-rank="'+k+'"]'),dim=q("dim"),metric=q("metric"),list=q("list"),note=q("note"),nav=q("nav");
    function configureArea(area,preferred){
      const choices=area==="libreria"
        ? {categoria:"Género / categoría",editorial:"Editorial",distribuidor:"Distribuidor",autor:"Autor",titulo:"Título",subcategoria:"Subcategoría"}
        : area?{subcategoria:"Subcategoría",titulo:"Producto",categoria:"Categoría",distribuidor:"Distribuidor",editorial:"Editorial",autor:"Autor"}:groups;
      dim.replaceChildren(...Object.entries(choices).map(([key,label])=>new Option(label,key)));
      if(Object.hasOwn(choices,preferred))dim.value=preferred;
      host.querySelector("h2").textContent=area?"Ranking del período":"Ventas por grupo";
    }
    configureArea("",params.get("agrupar"));
    metric.value=params.get("medir")==="unidades"?"unidades":"importe";
    const size=6;let version=0,offset=0;
    function button(parent,label,handler){
      const b=document.createElement("button");b.type="button";b.textContent=label;b.onclick=handler;parent.append(b);return b;
    }
    const settings=()=>({agrupar:dim.value,medir:metric.value});
    async function load(page=0){
      const stamp=++version,scope=read();offset=page;
      list.replaceChildren();nav.replaceChildren();note.textContent="Consultando ventas…";
      if(!scope.desde || !scope.hasta)return;
      try{
        let report=null,unavailable=false;
        try{report=await comparison?.(dim.value,metric.value,offset,size);}catch{unavailable=true;}
        if(!active()||stamp!==version)return;
        const data=report?{filas:report.grupos.map(r=>({...r,...r.actual})),grupos:report.grupos_total,
          unidad_monetaria:report.actual.unidad_monetaria,aditivo:report.aditivo,siguiente:report.siguiente}:
          await api("/informes/ventas/articulos/ranking?"+new URLSearchParams({...scope,dimension:dim.value,metrica:metric.value,offset,limit:size}));
        if(!active() || stamp!==version)return;
        const rows=data.filas,key=metric.value,vals=rows.map(r=>Number(r[key]??0));
        const lo=Math.min(0,...vals),hi=Math.max(0,...vals),span=hi-lo||1,zero=-lo/span*100;
        rows.forEach((r,i)=>{
          const b=button(list,"",()=>{
            if(dim.value==="titulo"){onPick(r,true);return;}
            dim.value=dim.value==="area" && r.valor!=="sin_clasificar"?"subcategoria":"titulo";
            onPick(r,false);
          });
          const head=document.createElement("span"),label=document.createElement("span"),v=document.createElement("strong"),bar=document.createElement("span"),mark=document.createElement("i");
          b.className="mr-row";
          const groupName=dim.value==="categoria"?MesaFiltrosLibros.categoryLabel(r.etiqueta):r.etiqueta;
          label.textContent=r.area_etiqueta && dim.value==="subcategoria"?r.area_etiqueta+" · "+groupName:groupName;
          v.textContent=r[key]==null?"Sin dato":key==="importe"?amount(r.importe):number.format(r.unidades);head.append(label,v);
          bar.className="mr-track";bar.setAttribute("aria-hidden","true");mark.className=vals[i]<0?"mr-minus":"mr-plus";
          mark.style.left=(vals[i]<0?zero+vals[i]/span*100:zero)+"%";mark.style.width=Math.abs(vals[i])/span*100+"%";
          bar.append(mark);b.append(head,bar);
          const delta=report?compareValue(report,r.actual?.[key],r.base?.[key],key==="importe"):"";
          if(delta){const small=document.createElement("small");small.className="mr-compare";small.textContent=delta;b.append(small);}
          b.setAttribute("aria-label",label.textContent+" · "+v.textContent+(delta?" · "+delta:"")+(dim.value==="titulo"?" · Ver documentos":" · Filtrar ventas"));
        });
        const message=unavailable?["Comparación no disponible."]:[];
        if(!rows.length)message.push("Sin ventas para esta selección.");
        if(rows.length && key==="importe")message.push(data.unidad_monetaria==="MXN"?"MXN":"Importes del archivo.");
        if(rows.length && !data.aditivo)message.push(((({editorial:"Un artículo con varias editoriales",distribuidor:"Un artículo con varios distribuidores",categoria:"Un artículo con varias categorías"})[dim.value])||"Un artículo con más de un valor")+" aparece en cada grupo.");
        note.textContent=message.join(" ");
        if(offset || data.siguiente){
          button(nav,"Anterior",()=>load(offset-size)).disabled=offset===0;
          const label=document.createElement("span");label.textContent=(offset+1)+"–"+(offset+rows.length)+" de "+number.format(data.grupos);nav.append(label);
          button(nav,"Siguiente",()=>load(offset+size)).disabled=!data.siguiente;
        }
      }catch(err){
        if(!active()||stamp!==version)return;
        note.textContent=err.message;button(nav,"Reintentar",()=>load(page));
      }
    }
    dim.onchange=metric.onchange=()=>{onChange();load();};
    return {load,settings,configureArea};
  }
  return {mount};
})();
