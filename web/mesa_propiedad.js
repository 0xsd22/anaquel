"use strict";

window.MesaPropiedad=(()=>{
  const ownership={consignacion:"Consignación",firme:"En firme",mixto:"Mixto",por_revisar:"Por revisar",sin_clasificar:"Sin clasificar"};
  const states={por_revisar:"Con diferencia o sin saldo",sin_ficha:"Sin saldo registrado",negativo:"Saldo negativo",cero:"Saldo en cero",parcial:"Cobertura parcial",suficiente:"Saldo suficiente",todos:"Todos"};
  const eventColumns=[["Línea","linea"],["Fecha del archivo","fecha"],["Operación","tipo"],["Albarán del movimiento","albaran"],["Unidades","unidades"]];
  function movementCells(cells,row){
    const label=({D:"Entrada",H:"Entrada",R:"Entrada",C:"Cargo",V:"Devolución"})[row.tipo];
    [row.linea,row.fecha?.replace("T"," "),label?label+" · "+row.tipo:row.tipo,row.albaran,row.unidades].forEach((v,i)=>cells[i].textContent=v??"Sin registro");
    const origin=row.devolucion_origen;
    if(!origin || row.tipo!=="V")return;
    const detail=document.createElement("details"),summary=document.createElement("summary"),facts=document.createElement("dl");
    detail.className="prop-return-proof";summary.textContent="Ver devolución de origen";detail.append(summary,facts);
    for(const [name,value] of [["Albarán de devolución",origin.albaran],["Partida",origin.partida],["Proveedor",origin.proveedor],["Artículo",origin.articulo],["Fecha",origin.fecha?.replace("T"," ")],["Unidades",origin.unidades],["Unidades abonadas",origin.abonadas]]){
      if(value==null)continue;
      const term=document.createElement("dt"),v=document.createElement("dd");term.textContent=name;v.textContent=value;facts.append(term,v);
    }
    cells[3].append(detail);
  }
  function agreedValue(ctx,parent,info,article){
    if(!["gerencia","almacen","contabilidad"].includes(ctx.member.role) || !Object.hasOwn(info,"valor_pactado_centavos"))return;
    const section=document.createElement("section");section.className="mesa-kpi prop-agreed";section.dataset.agreedValue="";
    const headline=document.createElement("div"),coverage=document.createElement("div");
    const add=(parent,tag,text)=>{const el=document.createElement(tag);el.textContent=text;parent.append(el);return el;};
    const covered=info.unidades_con_valor_pactado,missing=info.unidades_sin_tarifa,conflict=info.unidades_en_conflicto,excess=info.unidades_lote_excedentes;
    const units=n=>ctx.num(n)+(Number(n)===1?" unidad":" unidades");
    const total=info.consignacion??info.unidades;
    if(article && !total && !excess && !["consignacion","mixto"].includes(info.clasificacion))return;
    add(headline,"h3","Valor pactado en existencia");
    add(headline,"strong",info.valor_pactado_centavos==null?(!total && !excess?"Sin existencias":"Sin importe comprobado"):ctx.money(info.valor_pactado_centavos)+" MXN");
    add(headline,"small","Mercancía consignada aún en inventario.");
    add(coverage,"p",ctx.num(covered)+" de "+units(total)+" con tarifa aplicada.");
    if(covered>0 && info.valor_pactado_centavos===0)add(coverage,"p","Tarifa registrada en cero.");
    if(missing>0)add(coverage,"p",units(missing)+" sin tarifa registrada.");
    if(conflict>0)add(coverage,"p","Excluidas por diferencia de saldos: "+units(conflict)+".");
    if(excess>0)add(coverage,"p","Los lotes superan el saldo atribuido en "+units(excess)+".");
    if(article && (covered>0 || excess>0 || conflict>0)){
      const a=add(coverage,"a","Ver lotes del producto");a.href="/app/consignaciones?"+new URLSearchParams({vista:"lotes",articulo:article});
    }
    section.append(headline,coverage);parent.append(section);
  }
  function render(ctx,section){
    const {root,num,money}=ctx,isConsigned=section==="consignaciones";
    if(!["gerencia","almacen","contabilidad"].includes(ctx.member.role)){root.textContent="Esta cuenta no tiene acceso al inventario por modalidad.";return;}
    const p=new URLSearchParams(ctx.params),view=p.get("vista"),base=document.createElement("section");
    base.className="prop-workspace";root.replaceChildren(base);
    const reviewing=view==="por_revisar",mode=reviewing?"por_revisar":isConsigned?"consignacion":"firme";
    const active=()=>base.isConnected && ctx.active();
    const elem=(tag,text,host=base,cls="")=>{const element=document.createElement(tag);if(cls)element.className=cls;if(text!=null)element.textContent=text;host.append(element);return element;};
    function link(host,title,route,params={}){
      const a=elem("a",title,host);const query=new URLSearchParams(params).toString();a.href="/app/"+route+(query?"?"+query:"");
      a.onclick=ev=>{if(!ev.metaKey&&!ev.ctrlKey&&!ev.shiftKey&&!ev.altKey && ev.button===0){ev.preventDefault();ctx.go(route,params);}};
      return a;
    }
    function action(host,title,run){const btn=elem("button",title,host,"mesa-button");btn.type="button";btn.onclick=run;return btn;}
    function grid(host,headers,order,reorder){
      const wrap=elem("div",null,host,"prop-grid"),table=elem("table",null,wrap),h=table.createTHead().insertRow();
      for(const [label] of headers){const cell=elem("th",label,h);cell.scope="col";cell.dataset.label=label;}
      const body=table.createTBody();
      if(reorder)MesaOrden.headers(table,headers.map(pair=>pair[1]),order,reorder);
      return ()=>{const row=body.insertRow();return headers.map(([label])=>{const cell=row.insertCell();cell.dataset.label=label;return cell;});};
    }
    function pages(host,offset,count,next,run,step=50){
      const nav=elem("nav",null,host,"prop-pages");nav.setAttribute("aria-label","Páginas de resultados");
      elem("span",count?num(offset+1)+"–"+num(offset+count):"0 resultados",nav);
      if(offset||next!=null){action(nav,"Anterior",()=>run(Math.max(0,offset-step))).disabled=!offset;action(nav,"Siguiente",()=>run(next)).disabled=next==null;}
    }
    function err(host,ex,retry){host.replaceChildren();elem("p",ex.message||"No se pudieron consultar los datos.",host);action(host,"Volver a consultar",retry);}
    function route(changes){
      const copy=new URLSearchParams(p);
      for(const [key,val] of Object.entries(changes)){if(val==null||val==="")copy.delete(key);else copy.set(key,val);}
      return Object.fromEntries(copy);
    }
    function header(title){
      const h=elem("header",null,base,"mesa-hero");const intro=elem("div",null,h);elem("h1",title,intro);return h;
    }
    const offsetValue=Number(p.get("offset")||0);
    const initialOffset=Number.isSafeInteger(offsetValue)&&offsetValue>=0?offsetValue:0;
    const canReceive=["almacen","gerencia"].includes(ctx.member.role);
    const missingView="entregas-sin-vinculo",missingTitle="Lotes sin entrega identificada";
    if(isConsigned && view===missingView)return missingDeliveries();
    if(isConsigned && ["apertura","cotejo","lotes"].includes(view)){return secondary();}
    header(reviewing?"Productos por revisar":ownership[mode]);
    const classification=elem("nav",null,base,"prop-switch");classification.setAttribute("aria-label","Selección de modalidad");
    link(classification,"Productos "+(isConsigned?"en consignación":"en firme"),section,route({vista:null,offset:null,lote:null})).setAttribute("aria-current",reviewing?"false":"page");
    link(classification,"Por revisar",section,route({vista:"por_revisar",offset:null,lote:null})).setAttribute("aria-current",reviewing?"page":"false");
    const bar=elem("section",null,base,"mesa-card prop-search");bar.setAttribute("aria-label","Buscar y filtrar productos");
    const form=elem("form",null,bar),label=elem("label","Producto",form);
    const input=elem("input",null,label);input.type="search";input.id="prop-query";input.placeholder="Título, ISBN o código";input.maxLength=240;
    const searchButton=elem("button","Buscar",form,"mesa-button"); searchButton.type="submit";
    const availability=elem("label","Existencias ",form),balance=elem("select",null,availability);
    for(const [value,text] of [["todos","Todos los productos"],["positivo","Con existencias físicas"]]){
      const option=elem("option",text,balance);option.value=value;
    }
    balance.value=p.get("saldo") || (reviewing?"positivo":"todos");balance.onchange=()=>load(0);
    const scope=elem("div",null,bar,"prop-scope"),facets=elem("div",null,bar);
    const kpis=elem("section",null,base,"mesa-kpis prop-kpis");kpis.setAttribute("aria-label","Totales de la selección");
    const board=elem("section",null,base,"mesa-card prop-board");elem("h2","Productos",board);
    const status=elem("p","Consultando existencias…",board,"prop-status");status.setAttribute("role","status");
    const rows=elem("div",null,board);
    let exact=p.get("articulo")||"",term=p.get("q")||"",exactLabel="",version=0;
    const keys=["titulo","codigo","unidades","valor_lista_centavos","valor_costo_centavos",...(mode==="consignacion"?["valor_pactado_centavos"]:[])];
    let sort=keys.includes(p.get("ordenar"))?{key:p.get("ordenar"),dir:p.get("direccion")==="desc"?"desc":"asc"}:
      reviewing?{key:"unidades",dir:"desc"}:{key:"titulo",dir:"asc"};
    input.value=term;
    const filters=MesaFiltrosLibros.mount(facets,{api:ctx.api,params:p,active,context:()=>({alcance:"local"}),change:()=>load(0)});
    function scopeLabel(){
      scope.replaceChildren();if(!exact)return;
      elem("span","Producto seleccionado · "+(exactLabel||"Artículo "+exact),scope);
      action(scope,"Quitar producto",()=>{exact="";exactLabel="";scopeLabel();load(0);input.focus();});
    }
    const combo=MesaAutocompletarProducto.mount(input,{activo:active,
      buscar:(q,signal)=>ctx.api("/catalogo/sugerencias?"+new URLSearchParams({...filters.values(),q,alcance:"local"}),{signal}),
      elegir:book=>{exact=book.id;exactLabel=book.title;term="";input.value="";scopeLabel();load(0);}});
    form.onsubmit=event=>{event.preventDefault();combo.close();exact="";term=input.value.trim();scopeLabel();load(0);};
    function cards(t){
      kpis.replaceChildren();
      const coverage=(n,field)=>Number(n)?num(n)+" unidades sin "+field:null;
      const total=(value,missing)=>value==null||Number(missing)>0&&Number(missing)===Number(t.unidades)?"Sin valor registrado":money(value);
      for(const [label,value,note] of [
        ["Productos",num(t.productos),t.productos_por_revisar?num(t.productos_por_revisar)+" por revisar":null],
        ["Unidades",num(t.unidades)],["Valor a precio de lista",total(t.valor_lista_centavos,t.unidades_sin_precio),coverage(t.unidades_sin_precio,"precio")],
        ["Valor a costo",total(t.valor_costo_centavos,t.unidades_sin_costo),coverage(t.unidades_sin_costo,"costo")]]){
        const card=elem("div",null,kpis,"mesa-kpi");elem("span",label,card);elem("strong",value,card);if(note)elem("small",note,card);
      }
      if(mode==="consignacion")agreedValue(ctx,kpis,t);
    }
    async function load(offset){
      const token=++version;const conditions={...filters.values(),...(balance.value==="positivo"||reviewing?{saldo:balance.value}:{}),...(term?{q:term}:{}),...(exact?{articulo:exact}:{}),...MesaOrden.params(sort)};
      const url=new URL(location.href);const visible={...conditions};if(sort.key==="titulo"&&sort.dir==="asc"){delete visible.ordenar;delete visible.direccion;}url.search=new URLSearchParams({...visible,...(reviewing?{vista:"por_revisar"}:{}),...(p.get("lote")?{lote:p.get("lote")}:{}),...(offset?{offset}:{})});history.replaceState(history.state,"",url);
      for(const a of classification.querySelectorAll("a")){
        const dest=new URL(url);dest.searchParams.delete("offset");dest.searchParams.delete("lote");
        if((a===classification.lastElementChild)!==reviewing){for(const key of ["saldo","ordenar","direccion"])dest.searchParams.delete(key);}
        if(a===classification.lastElementChild)dest.searchParams.set("vista","por_revisar");else dest.searchParams.delete("vista");
        a.href=dest;a.onclick=event=>{if(!event.ctrlKey&&!event.metaKey&&!event.shiftKey&&!event.altKey&&event.button===0){event.preventDefault();ctx.go(section,Object.fromEntries(dest.searchParams));}};
      }
      const dataPath="/inventario/propiedad?"+new URLSearchParams({...conditions,modalidad:mode,offset});
      status.textContent="Consultando existencias…";board.setAttribute("aria-busy","true");
      try{
        const data=await ctx.api(dataPath);if(!active()||token!==version)return;
        rows.replaceChildren();kpis.replaceChildren();cards(data.totales);
        status.textContent=!data.filas.length?"Sin productos con estos filtros.":
          reviewing && canReceive?"Abre un producto para indicar cuántas unidades son en firme y cuántas en consignación.":"";
        if(data.filas.length){
          const agreed=mode==="consignacion" && Object.hasOwn(data.totales,"valor_pactado_centavos");
          const add=grid(rows,[["Producto","titulo"],["Código","codigo"],["Unidades","unidades"],["Valor a precio de lista","valor_lista_centavos"],["Valor a costo","valor_costo_centavos"],...(agreed?[["Valor pactado","valor_pactado_centavos"]]:[])],sort,(key,dir)=>{sort={key,dir};return load(0);});
          for(const r of data.filas){
            const [title,code,qty,retail,cost,agreement]=add();link(title,r.titulo||"Producto sin título","producto",{id:r.id});elem("small",ownership[r.clasificacion]||"Sin clasificar",title);
            if(r.por_revisar && r.clasificacion!=="por_revisar")elem("small","Saldo por revisar",title);
            code.textContent=r.codigo||"Sin código";qty.textContent=r.unidades==null?"Por determinar":num(r.unidades);
            retail.textContent=r.valor_lista_centavos==null?"Sin valoración":money(r.valor_lista_centavos);
            cost.textContent=r.valor_costo_centavos==null?"Sin valoración":money(r.valor_costo_centavos);
            elem("small",r.precio==null?"Sin precio registrado":money(r.precio)+" / unidad",retail);
            elem("small",r.costo==null?"Sin costo registrado":money(r.costo)+" / unidad",cost);
            if(agreement){
              agreement.textContent=r.valor_pactado_centavos==null?"Sin importe comprobado":money(r.valor_pactado_centavos);
              if(r.unidades_con_valor_pactado>0 && r.unidades_con_valor_pactado<r.unidades)elem("small",num(r.unidades_con_valor_pactado)+" de "+num(r.unidades)+" con tarifa",agreement);
            }
            if(exact===r.id){exactLabel=r.titulo;scopeLabel();}
          }
        }
        pages(rows,offset,data.filas.length,data.siguiente,load);
      }catch(ex){if(active()&&token===version){status.textContent="Consulta pendiente.";err(rows,ex,()=>load(offset));}}
      finally{if(active()&&token===version)board.removeAttribute("aria-busy");}
    }
    if(isConsigned){
      const tools=elem("section",null,base,"mesa-card prop-tools");elem("h2","Gestión de lotes",tools);
      if(canReceive)action(tools,"Recibir lote",()=>MesaLotes.crear(ctx,()=>load(0)));
      link(tools,"Consultar, devolver o liquidar lotes","consignaciones",{vista:"lotes"});
      link(tools,"Saldos de apertura","consignaciones",{vista:"apertura"});
      link(tools,missingTitle,section,{vista:missingView});
      link(tools,"Cotejar con inventario de apertura","consignaciones",{vista:"cotejo"});
    }
    scopeLabel();load(initialOffset);
    if(isConsigned && p.get("lote"))MesaLotes.abrir(ctx,p.get("lote"),()=>load(0));
    async function missingDeliveries(){
      const lot=p.get("lote"),endpoint="/consignaciones/importadas/entregas-sin-vinculo";
      const reasons={
        sin_albaran:["Sin número de albarán","Coteje el soporte de la regularización o, si existe, la remisión original del proveedor."],
        sin_cabecera:["Albarán fuera del archivo","Busque el albarán en las remisiones del proveedor. Su número figura en el lote, pero falta la cabecera en el archivo de entregas."],
        sin_proveedor:["Falta el código de proveedor","Verifique el código de proveedor en el lote y en el albarán original. Falta en uno de los registros."],
        proveedor_distinto:["Proveedor distinto","Compare el código del proveedor del lote con el de la remisión original."],
        sin_partida_articulo:["Artículo sin partida","Compruebe el código del artículo en las partidas de la remisión original."],
        sin_partida_deposito:["Sin partida en depósito","Revise si la partida del artículo fue recibida en depósito y coteje la modalidad con la remisión original."]
      };
      const filters={vista:missingView};
      for(const key of ["q","proveedor","articulo","saldo","motivo","ordenar","direccion","offset"])if(p.has(key))filters[key]=p.get(key);
      const title=header(lot?"Lote "+lot:missingTitle);
      if(lot)link(title,"Volver a lotes sin entrega identificada",section,filters);
      else link(title,"Volver a Saldos de apertura",section,p.has("proveedor")?{vista:"apertura",proveedor:p.get("proveedor")}:{vista:"apertura"});
      const surface=elem("section",null,base,"mesa-card prop-board prop-unlinked");
      const params=new URLSearchParams(filters);params.delete("vista");
      let order;
      if(!lot){
        const form=elem("form",null,surface,"prop-secondary-form");
        const query=elem("input",null,elem("label","Buscar lote, artículo o proveedor",form));query.type="search";query.name="q";query.maxLength=120;query.value=p.get("q")||"";
        const reason=elem("select",null,elem("label","Qué falta cotejar",form));reason.name="motivo";
        for(const [id,text] of [["todos","Todos los motivos"],...Object.entries(reasons).map(([k,v])=>[k,v[0]])])elem("option",text,reason).value=id;
        reason.value=p.get("motivo")||"todos";
        const saldo=elem("select",null,elem("label","Saldo del lote",form));saldo.name="saldo";
        for(const [k,v] of [["todos","Todos los saldos"],["pendiente","Con pendientes"],["cerrado","Sin pendientes"]])elem("option",v,saldo).value=k;
        saldo.value=p.get("saldo")||"todos";
        const apply=()=>ctx.go(section,route({q:query.value.trim()||null,motivo:reason.value==="todos"?null:reason.value,saldo:saldo.value==="todos"?null:saldo.value,offset:null}));
        reason.onchange=saldo.onchange=apply;form.onsubmit=e=>{e.preventDefault();apply();};
        elem("button","Buscar",form,"mesa-button").type="submit";
        if(p.has("proveedor")||p.has("articulo")){
          const exact=elem("div",null,surface,"prop-tools");
          if(p.has("proveedor"))elem("span",p.get("proveedor")==="sin_proveedor"?"Sin proveedor registrado":"Proveedor "+p.get("proveedor"),exact);
          if(p.has("articulo"))elem("span","Artículo "+p.get("articulo"),exact);
          link(exact,"Quitar selección",section,route({proveedor:null,articulo:null,offset:null}));
        }
        order={key:p.get("ordenar")||"pendientes",dir:p.get("direccion")||"desc"};
        for(const [k,v] of Object.entries(MesaOrden.params(order)))params.set(k,v);
      }
      const note=elem("p","Consultando el archivo de apertura…",surface);note.setAttribute("role","status");
      try{
        const data=await ctx.api(endpoint+"?"+(lot?new URLSearchParams({lote:lot}):params));
        if(!active())return;
        if(!data.disponible){note.textContent="El cotejo de lotes con entregas no está disponible para este archivo.";return;}
        const date=data.publicacion?.corte;
        note.textContent=date?"Corte del archivo · "+new Date(date).toLocaleString("es-MX",{timeZone:"America/Mexico_City"})+" (Ciudad de México)":"Lotes del archivo de apertura.";
        if(lot){
          const row=data.filas.find(r=>String(r.lote)===lot);
          if(!row){elem("p","Este lote no figura entre los que tienen la entrega por identificar.",surface);return;}
          const check=reasons[row.motivo];
          elem("h2",row.titulo||"Artículo "+row.articulo,surface);
          if(row.referencia_original)elem("p","Referencia original del lote · "+row.referencia_original,surface,"prop-source-reference");
          const facts=elem("dl",null,surface,"prop-opening-summary");
          const pairs=[["Artículo",row.articulo],["Código",row.codigo],["Proveedor",row.proveedor_nombre],["Código de proveedor",row.proveedor],["Albarán anotado en el lote",row.albaran],["Recibidas",row.recibidas],["Cargadas",row.cargadas],["Devueltas",row.devueltas],["Pendientes al corte",row.pendientes]];
          for(const [label,v] of pairs){const g=elem("div",null,facts);elem("dt",label,g);elem("dd",v??"Sin registro",g);}
          const explanation=elem("section",null,surface,"prop-case-reason");
          elem("h3",check?.[0]||"Entrega por identificar",explanation);if(check)elem("p",check[1],explanation);
          elem("p","El archivo no acredita un importe por liquidar para este lote.",explanation);
          if(row.articulo!=null){
            const crossCheck=elem("div",null,surface);
            ctx.api("/consignaciones/importadas/cotejo?"+new URLSearchParams({articulo:row.articulo,estado:"todos"})).then(found=>{
              if(!active() || found.publicacion?.corte_id!==data.publicacion?.corte_id)return;
              const item=found.filas.find(r=>r.articulo===row.articulo);
              if(item)link(crossCheck,item.estado_revision?"Abrir seguimiento del artículo":"Ver cotejo de apertura del artículo",section,{
                vista:"cotejo",articulo:item.articulo,corte_id:item.corte_id,lote_consultado:lot,lista_lotes:new URLSearchParams(filters).toString()
              });
            }).catch(()=>{if(active())elem("p","No se pudo consultar el seguimiento del artículo.",crossCheck);});
          }
          const history=elem("section",null,surface);elem("h3","Movimientos registrados",history);
          await events(history);return;
        }
        const totals=data.totales,summary=elem("dl",null,surface,"prop-opening-summary");
        for(const [label,value] of [["Lotes",totals.lotes],["Artículos",totals.articulos],["Proveedores",totals.proveedores],["Recibidas",totals.recibidas],["Cargadas",totals.cargadas],["Devueltas",totals.devueltas],["Unidades pendientes al corte",totals.pendientes]]){
          const pair=elem("div",null,summary);elem("dt",label,pair);elem("dd",num(value),pair);
        }
        if(!data.filas.length){elem("p","Sin lotes con estos filtros.",surface);return;}
        action(surface,"Descargar selección completa (CSV)",async()=>{
          const csv=new URLSearchParams(params);csv.delete("offset");csv.set("format","csv");
          try{await ctx.csv(endpoint+"?"+csv,"anaquel-lotes-sin-entrega.csv",active);}catch(ex){if(active())note.textContent=ex.message;}
        });
        const cols=[["Artículo","titulo"],["Lote","lote"],["Proveedor","proveedor"],["Albarán anotado","albaran"],["Pendientes","pendientes"],["Qué falta cotejar","motivo"]];
        const add=grid(surface,cols,order,(key,dir)=>ctx.go(section,route({ordenar:key,direccion:dir,offset:null}),{keepPosition:true}));
        for(const r of data.filas){
          const cells=add();link(cells[0],r.titulo||"Artículo "+r.articulo,section,{...filters,lote:r.lote});
          if(r.codigo)elem("small",r.codigo,cells[0]);cells[1].textContent=r.lote;
          cells[2].textContent=r.proveedor_nombre??(r.proveedor==null?"Sin registro":"Proveedor "+r.proveedor);
          if(r.proveedor_nombre && r.proveedor!=null)elem("small",r.proveedor,cells[2]);
          cells[3].textContent=r.albaran??"Sin registro";cells[4].textContent=num(r.pendientes);cells[5].textContent=reasons[r.motivo]?.[0]||"Entrega por identificar";
        }
        pages(surface,initialOffset,data.filas.length,data.siguiente,n=>ctx.go(section,route({offset:n})));
      }catch(ex){if(active())err(surface,ex,()=>ctx.go(section,route({})));}
      async function events(host){
        const offset=Number(p.get("pagina_movimientos")||0),ord={key:p.get("orden_movimientos")||"linea",dir:p.get("direccion_movimientos")||"asc"};
        try{
          const query={lote:lot,saldo:"todos",offset,...MesaOrden.params(ord)};
          const result=await ctx.api("/consignaciones/importadas/movimientos?"+new URLSearchParams(query));if(!active())return;
          if(!result.filas.length){elem("p","Sin movimientos registrados para este lote.",host);return;}
          const add=grid(host,eventColumns,ord,
            (key,dir)=>ctx.go(section,route({orden_movimientos:key,direccion_movimientos:dir,pagina_movimientos:null}),{keepPosition:true}));
          for(const r of result.filas)movementCells(add(),r);
          pages(host,offset,result.filas.length,result.siguiente?offset+50:null,n=>ctx.go(section,route({pagina_movimientos:n})));
        }catch(ex){if(active())err(host,ex,()=>ctx.go(section,route({})));}
      }
    }
    function lotReceiptLines(host,lot,cut,article,supplier,delivery){
      const panel=elem("details",null,host,"prop-lot-receipt");
      panel.dataset.lotReceiptLines="";
      elem("summary","Partidas y precios de la entrega",panel);
      const content=elem("div",null,panel);let requested=false,version=0;
      function fields(cell,title,value){
        const box=elem("div",null,cell);elem("span",title+" · ",box);elem("span",value??"Sin dato",box);
      }
      function percent(value){return value==null?"Sin dato":value+" %";}
      async function load(offset,focus=false){
        const current=++version;content.replaceChildren();
        const status=elem("p","Consultando la remisión…",content);status.setAttribute("role","status");
        try{
          const params=new URLSearchParams({corte_id:cut,offset});
          const data=await ctx.api("/consignaciones/importadas/lotes/"+encodeURIComponent(lot)+"/partidas-entrega?"+params);
          if(!active() || current!==version)return;
          const doc=data.entrega_origen;
          if(!doc || String(data.lote)!==lot || data.corte_id!==cut || (article && String(data.articulo)!==article) ||
            (supplier && String(data.proveedor)!==supplier) || (delivery && String(doc.albaran)!==delivery)){
            status.textContent="La remisión no coincide con el lote y el corte seleccionados.";return;
          }
          const description={unica:"Una partida de la remisión coincide con el artículo del lote.",
            varias_iguales:num(data.total_partidas)+" partidas coinciden con el artículo y tienen las mismas condiciones registradas.",
            varias_distintas:num(data.total_partidas)+" partidas coinciden con el artículo. Hay "+num(data.condiciones_distintas)+" condiciones distintas. El archivo no identifica una partida única para el lote."};
          status.textContent=description[data.coincidencia];status.dataset.lotReceiptMatch=data.coincidencia;
          const full=link(content,"Ver albarán completo "+doc.albaran,"pedidos-proveedor",{origen:"historico",id:doc.albaran});
          full.dataset.lotReceiptLink="";
          const meta=elem("p",null,content,"prop-status");
          const currency=[doc.divisa_nombre,doc.divisa].filter(Boolean).join(" · ");
          meta.textContent=[doc.proveedor_nombre,doc.referencia==null?null:"Referencia "+doc.referencia,
            currency?"Moneda registrada: "+currency:"Moneda sin registrar"].filter(Boolean).join(" · ");
          const add=grid(content,[["Partida"],["Unidades"],["Precio de origen"],["Descuento e IVA"],["PVP de origen"]]);
          for(const r of data.filas){
            const [line,units,price,rates,pvp]=add();line.parentElement.dataset.lotReceiptRow=r.linea;
            elem("strong",String(r.linea),line);if(r.descripcion)elem("small",r.descripcion,line);
            fields(units,"En documento",r.documentadas);fields(units,"Recibidas",r.recibidas);
            elem("strong",r.precio??"Sin dato",price);fields(price,"Tipo",r.tipo_precio);fields(price,"Precio ext.",r.precio_ext);
            fields(rates,"Descuento",percent(r.descuento));fields(rates,"IVA",percent(r.iva));pvp.textContent=r.pvp??"Sin dato";
          }
          if(offset || data.siguiente!=null)pages(content,offset,data.filas.length,data.siguiente,n=>load(n,true));
          if(focus){status.tabIndex=-1;status.focus();}
        }catch(ex){
          if(!active() || current!==version)return;
          if(ex.status===409){status.textContent=ex.message||"No se pudo verificar la remisión de este lote.";return;}
          err(content,ex,()=>load(offset));
        }
      }
      panel.ontoggle=()=>{if(panel.open && !requested){requested=true;load(0);}};
    }
    async function secondary(){
      const native=view==="lotes",comparison=view==="cotejo",article=p.get("articulo"),supplier=p.get("proveedor"),lot=p.get("lote"),delivery=view==="apertura"?p.get("entrega"):null;
      const filterTerms=view==="apertura" && p.get("condiciones");
      const dataset=native?"lotes_nativos":lot?"movimientos":article || delivery || filterTerms || (supplier!=null && !comparison)?"lotes":comparison?"cotejo":"proveedores";
      const desc={lotes_nativos:article?"Lotes registrados del producto":"Lotes de la operación actual",cotejo:"Cotejo con inventario de apertura",proveedores:"Saldos de apertura por proveedor",lotes:"Lotes de apertura",movimientos:"Movimientos del lote "+lot};
      const reviewStates={pendiente:"Pendiente",en_revision:"En revisión",cotejado:"Cotejado",todos:"Todos"};
      const listKeys=["q","estado","revision","proveedor","ordenar","direccion","saldo","offset"];
      const selection=keys=>new URLSearchParams(keys.filter(k=>p.has(k)).map(k=>[k,p.get(k)])).toString();
      const savedList=new URLSearchParams(p.get("seleccion")||"");
      const returnToList={vista:view};
      if(comparison && supplier!=null)returnToList.proveedor=supplier;
      for(const k of listKeys)if(savedList.has(k))returnToList[k]=savedList.get(k);
      const title=header(comparison && dataset==="lotes"?"Cotejo del artículo":desc[dataset]);
      link(title,"Volver a productos en consignación","consignaciones");
      if(comparison && article && /^\d+$/.test(p.get("lote_consultado")||"")){
        const saved=new URLSearchParams(p.get("lista_lotes")||""),back={vista:missingView,lote:p.get("lote_consultado")};
        for(const k of ["q","proveedor","articulo","saldo","motivo","ordenar","direccion","offset"])if(saved.has(k))back[k]=saved.get(k);
        link(title,"Volver al lote "+back.lote,section,back);
      }
      if(dataset==="proveedores" || (!comparison && dataset==="lotes" && supplier!=null)){
        link(title,missingTitle,section,supplier==null?{vista:missingView}:{vista:missingView,proveedor:supplier});
      }
      if(dataset==="proveedores")link(title,"Lotes con condiciones distintas",section,{vista:"apertura",condiciones:"varias_distintas",saldo:"todos"});
      if(filterTerms && !lot && !delivery && supplier==null && !article)link(title,"Volver a proveedores",section,{vista:"apertura"});
      if(delivery)link(title,"Volver al albarán "+delivery,"pedidos-proveedor",{origen:"historico",id:delivery});
      const lotListKeys=["q","saldo","offset","ordenar","direccion","condiciones"];
      if(lot){
        const parentFilters=new URLSearchParams(p.get("seleccion_lotes")||"");
        const restore={lote:null,seleccion_lotes:null};
        for(const key of lotListKeys)restore[key]=parentFilters.get(key);
        link(title,"Volver a los lotes","consignaciones",route(restore));
      }
      if(native && article)link(title,"Volver a la ficha del producto","producto",{id:article});
      else if(article||(!comparison && supplier!=null))link(title,comparison?"Volver al cotejo":"Volver a proveedores","consignaciones",returnToList);
      const reviewHost=comparison && article && !lot?elem("section",null,base,"mesa-card prop-board prop-review"):null;
      const surface=elem("section",null,base,"mesa-card prop-board");
      if(!comparison && dataset==="lotes" && supplier!=null){
        link(surface,"Cotejar este proveedor con el inventario de apertura",section,{vista:"cotejo",proveedor:supplier});
      }
      function supplierLabel(row){
        if(row.proveedor==null || row.proveedor==="sin_proveedor")return "Sin proveedor registrado";
        return row.nombre?row.nombre+" · "+row.proveedor:"Proveedor "+row.proveedor;
      }
      if(comparison && dataset==="lotes"){
        elem("h2",supplier==null?"Lotes de apertura":"Lotes del proveedor seleccionado",surface);
        if(supplier!=null){
          const identity=elem("strong",supplierLabel({proveedor:supplier}),surface);
          ctx.api("/consignaciones/importadas/cotejo/proveedores?"+new URLSearchParams({proveedor:supplier})).then(result=>{
            if(active() && result.filas[0])identity.textContent=supplierLabel(result.filas[0]);
          }).catch(()=>{});
          elem("p","El cotejo y el seguimiento corresponden al artículo completo, con todos sus proveedores.",surface);
          link(surface,"Ver lotes de todos los proveedores",section,route({proveedor:null,q:null,offset:null}));
        }
      }
      if(native && canReceive)action(surface,"Recibir lote",()=>MesaLotes.crear(ctx,()=>ctx.go(section,route({}))));
      const f=elem("form",null,surface,"prop-secondary-form"),search=elem("label","Buscar",f),q=elem("input",null,search);
      q.type="search";q.maxLength=120;q.value=p.get("q")||"";q.placeholder=native?"Título, proveedor o remisión":"Título, código o referencia";
      const params={q:q.value,offset:initialOffset};
      if(dataset==="proveedores"){
        search.firstChild.textContent="Buscar en saldos de apertura";
        q.placeholder="Nombre o código de proveedor, producto o lote";params.incluir_nombre="1";
      }
      if(view==="apertura" && dataset==="lotes"){
        const conditions=elem("select",null,elem("label","Partidas de la entrega",f));
        conditions.id="opening-line-terms";
        for(const [key,label] of [["todas","Todas"],["multiples","Varias partidas"],["varias_distintas","Con condiciones distintas"],["varias_iguales","Con condiciones iguales en varias partidas"]]){
          elem("option",label,conditions).value=key;
        }
        conditions.value=filterTerms||"todas";
        if(conditions.value!=="todas")params.condiciones=conditions.value;
        conditions.onchange=()=>ctx.go(section,route({condiciones:conditions.value,q:q.value.trim(),offset:null}),{keepPosition:true});
      }
      let supplierIdentity;
      if(dataset==="cotejo"){
        search.firstChild.textContent="Producto";
        q.placeholder="Título o código";
        const controls=elem("section",null,surface,"prop-supplier-filter");
        controls.setAttribute("aria-label","Filtro de proveedor");
        if(supplier!=null){
          params.proveedor=supplier;
          const current=elem("div",null,controls,"prop-supplier-current");
          supplierIdentity=elem("strong",supplierLabel({proveedor:supplier}),current);
          const supplierSort=["pendientes_proveedor","lotes_proveedor"].includes(p.get("ordenar"));
          link(current,"Quitar proveedor",section,route({proveedor:null,offset:null,...(supplierSort?{ordenar:null,direccion:null}:{})}));
        }
        const finder=elem("details",null,controls);
        elem("summary",supplier==null?"Filtrar por proveedor":"Cambiar proveedor",finder);
        const lookup=elem("form",null,finder,"prop-secondary-form"),term=elem("input",null,elem("label","Nombre o código del proveedor",lookup));
        term.type="search";term.maxLength=120;term.id="opening-supplier-query";term.autocomplete="off";
        elem("button","Buscar proveedor",lookup,"mesa-button").type="submit";
        const feedback=elem("p","",finder);feedback.setAttribute("role","status");
        const matches=elem("ul",null,finder,"prop-supplier-options"),pager=elem("div",null,finder,"prop-supplier-pages");
        let generation=0,timer;
        async function findSuppliers(offset){
          clearTimeout(timer);
          const mine=++generation;
          matches.replaceChildren();pager.replaceChildren();feedback.textContent="Buscando proveedores…";
          try{
            const result=await ctx.api("/consignaciones/importadas/cotejo/proveedores?"+new URLSearchParams({q:term.value.trim(),offset}));
            if(!active() || generation!==mine || !finder.open)return;
            feedback.textContent=result.filas.length?"Proveedores "+num(offset+1)+"–"+num(offset+result.filas.length):"No se encontraron proveedores con lotes pendientes.";
            for(const row of result.filas){
              const li=elem("li",null,matches),a=link(li,supplierLabel(row),section,route({proveedor:row.proveedor??"sin_proveedor",q:q.value.trim(),offset:null}));
              a.dataset.openingSupplier=row.proveedor??"sin_proveedor";
              elem("small",num(row.pendientes)+" unidades pendientes",li);
            }
            if(offset)action(pager,"Proveedores anteriores",()=>findSuppliers(Math.max(0,offset-20)));
            if(result.siguiente!=null)action(pager,"Más proveedores",()=>findSuppliers(result.siguiente));
          }catch(ex){if(active() && generation===mine)feedback.textContent=ex.message;}
        }
        finder.ontoggle=()=>{if(finder.open){term.focus();findSuppliers(0);}else{++generation;clearTimeout(timer);}};
        lookup.onsubmit=e=>{e.preventDefault();findSuppliers(0);};
        term.oninput=()=>{++generation;clearTimeout(timer);matches.replaceChildren();pager.replaceChildren();feedback.textContent="";timer=setTimeout(()=>findSuppliers(0),200);};
      }
      if(!native){
        if(dataset==="cotejo"){
          const label=elem("label","Estado al corte",f),select=elem("select",null,label);
          for(const [key,value] of Object.entries(states))elem("option",value,select).value=key;
          select.value=p.get("estado")||"por_revisar";params.estado=select.value;
          select.onchange=()=>ctx.go(section,route({estado:select.value,offset:null,q:q.value.trim()}));
          const tracking=elem("select",null,elem("label","Seguimiento",f));tracking.id="opening-review-filter";
          for(const [key,value] of Object.entries(reviewStates))elem("option",value,tracking).value=key;
          tracking.value=Object.hasOwn(reviewStates,p.get("revision"))?p.get("revision"):"todos";params.revision=tracking.value;
          tracking.onchange=()=>ctx.go(section,route({revision:tracking.value,offset:null,q:q.value.trim()}));
        }else{
          params.saldo=p.get("saldo")||(lot||delivery?"todos":"pendiente");
          if(!lot){const select=elem("select",null,elem("label","Saldo",f));
            for(const [key,value] of [["pendiente","Pendiente"],["cerrado","Cerrado"],["todos","Todos"]])elem("option",value,select).value=key;
            select.value=params.saldo;select.onchange=()=>ctx.go(section,route({saldo:select.value,offset:null,q:q.value.trim()}));}
          if(supplier!=null)params.proveedor=supplier;if(article)params.articulo=article;if(lot)params.lote=lot;if(delivery)params.entrega=delivery;
        }
      }
      elem("button","Buscar",f,"mesa-button").type="submit";f.onsubmit=ev=>{ev.preventDefault();ctx.go(section,route({q:q.value.trim(),offset:null}));};
      const columns={
        lotes_nativos:[["Producto","titulo"],["Proveedor y remisión","referencia"],["Estado","estado"],["Unidades en el estado","unidades"],["Saldo por liquidar","importe"]],
        cotejo:[["Producto","titulo"],["Estado al corte","estado"],supplier==null?["Lotes","lotes"]:["Pendientes del proveedor","pendientes_proveedor"],[supplier==null?"Pendientes":"Pendientes del artículo","pendientes"],["Saldo de apertura","disponible"],[supplier==null?"Sin cobertura":"Sin cobertura del artículo","sin_cobertura"],["Seguimiento","estado_revision"]],
        proveedores:[["Nombre","nombre"],["Código","proveedor"],["Lotes","lotes"],["Recibidas","recibidas"],["Cargadas","cargadas"],["Devueltas","devueltas"],["Pendientes","pendientes"]],
        lotes:[["Producto","titulo"],["Lote","lote"],["Recibidas","recibidas"],["Cargadas","cargadas"],["Devueltas","devueltas"],["Pendientes","pendientes"]],
        movimientos:eventColumns
      }[dataset];
      const order={key:p.get("ordenar")||({cotejo:"sin_cobertura",movimientos:"linea",lotes_nativos:"fecha"})[dataset]||"pendientes",dir:p.get("direccion")||(dataset==="movimientos"?"asc":"desc")};
      Object.assign(params,MesaOrden.params(order));
      if(native && article)params.articulo=article;
      if(dataset==="lotes")params.incluir_entrega="1";
      const prefix=native?"/panel/consignaciones":"/consignaciones/importadas/"+dataset;
      const note=elem("p","Consultando registros…",surface);note.setAttribute("role","status");
      if(dataset==="cotejo")action(surface,"Descargar selección completa (CSV)",async()=>{
        const exportParams={...params,format:"csv",incluir_revision:1};delete exportParams.offset;
        try{await ctx.csv(prefix+"?"+new URLSearchParams(exportParams),"anaquel-cotejo-apertura.csv",active);}
        catch(ex){if(active())note.textContent=ex.message;}
      });
      try{
        const data=await ctx.api(prefix+"?"+new URLSearchParams(params));if(!active())return;
        if(reviewHost){
          reviewHost.setAttribute("aria-busy","true");
          const summary=await ctx.api("/consignaciones/importadas/cotejo?"+new URLSearchParams({articulo:article,estado:"todos"}));
          if(!active())return;
          reviewHost.removeAttribute("aria-busy");
          const selected=summary.filas.find(row=>row.articulo===article);
          if(!selected || !selected.corte_id || data.publicacion?.corte_id!==selected.corte_id || p.get("corte_id") && p.get("corte_id")!==selected.corte_id){
            note.textContent="El artículo o el corte ya no está disponible. Vuelve al cotejo para consultar la publicación actual.";reviewHost.hidden=true;return;
          }
          if(!p.get("corte_id")){
            p.set("corte_id",selected.corte_id);
            history.replaceState(history.state,"","/app/consignaciones?"+p);
          }
          MesaRevisionApertura.mount(ctx,reviewHost,selected,{elem,action,active,states,reviewStates});
        }
        if(!native && !data.publicacion){note.textContent="Aún no hay un archivo de apertura publicado.";return;}
        if(data.condiciones_disponibles===false){note.textContent="Las partidas de entrega no están disponibles para este corte.";return;}
        if(comparison && article && p.get("corte_id") && data.publicacion.corte_id && data.publicacion.corte_id!==p.get("corte_id")){
          note.textContent="La publicación cambió. Vuelve al cotejo para consultar los lotes del nuevo corte.";return;
        }
        if(supplierIdentity && data.proveedor_seleccionado)supplierIdentity.textContent=supplierLabel(data.proveedor_seleccionado);
        const items=data.filas;
        if(dataset==="movimientos" && items[0]?.referencia_original)elem("p","Referencia original del lote · "+items[0].referencia_original,surface,"prop-source-reference");
        note.textContent=native?"":data.publicacion.corte?"Corte del archivo · "+new Date(data.publicacion.corte).toLocaleString("es-MX",{timeZone:"America/Mexico_City"})+" (Ciudad de México)":"Fecha de corte sin registrar.";
        if(!native){
          const totals=data.totales,measures=dataset==="movimientos"?[["Entradas",totals.entrada],["Cargos",totals.cargo],["Devoluciones",totals.devolucion]]:
            dataset==="cotejo"?[["Artículos",totals.articulos],...(supplier==null?[]:[["Lotes del proveedor",totals.lotes_proveedor],["Pendientes del proveedor",totals.pendientes_proveedor]]),[supplier==null?"Unidades pendientes":"Pendientes de los artículos",totals.pendientes],[supplier==null?"Sin cobertura conocida":"Sin cobertura de los artículos",totals.sin_cobertura_conocida],["Pendientes sin ficha",totals.pendientes_sin_ficha]]:
            [["Lotes",totals.lotes],["Recibidas",totals.recibidas],["Cargadas",totals.cargadas],["Devueltas",totals.devueltas],["Pendientes",totals.pendientes]];
          const dl=elem("dl",null,surface,"prop-opening-summary");
          for(const [label,value] of measures){const pair=elem("div",null,dl);elem("dt",label,pair);elem("dd",num(value),pair);}
        }
        if(dataset==="movimientos" && data.publicacion.corte_id)lotReceiptLines(surface,lot,data.publicacion.corte_id,article,supplier,delivery);
        if(!items.length){elem("p","Sin registros para la selección.",surface);}
        else{
          const add=grid(surface,columns,order,(key,dir)=>ctx.go(section,route({ordenar:key,direccion:dir,offset:null}),{keepPosition:true}));
          for(const r of items){
            const cells=add();const write=(start,values)=>values.forEach((v,i)=>cells[start+i].textContent=v??"Sin registro");
            if(native){
              action(cells[0],r.titulo,()=>MesaLotes.abrir(ctx,r.id,()=>ctx.go(section,route({}))));
              write(1,[r.referencia,({por_liquidar:"Por liquidar",credito:"Crédito a favor",en_tienda:"En tienda",cerrado:"Sin saldo"})[r.estado],num(r.unidades),money(r.importe)]);
            }else if(dataset==="movimientos"){movementCells(cells,r);}
            else{
              const next=dataset==="proveedores"?{proveedor:r.proveedor??"sin_proveedor",seleccion:selection(listKeys)}:dataset==="cotejo"?{articulo:r.articulo,corte_id:r.corte_id||data.publicacion.corte_id,seleccion:selection(listKeys)}:{lote:r.lote,seleccion_lotes:selection(lotListKeys)};
              const name=dataset==="proveedores"?(r.nombre||supplierLabel(r)):r.titulo||"Artículo "+r.articulo;
              link(cells[0],name,section,route({...next,q:null,offset:null,ordenar:null,direccion:null}));
              if(dataset==="lotes" && r.partidas_candidatas){
                elem("small",num(r.partidas_candidatas)+" partidas · "+num(r.condiciones_distintas)+(r.condiciones_distintas===1?" combinación de condiciones":" combinaciones de condiciones"),cells[0]);
              }
              if(dataset==="lotes" && comparison)elem("small",r.proveedor==null?"Proveedor sin registrar":"Proveedor "+r.proveedor,cells[0]);
              if(dataset==="cotejo"){
                write(1,[states[r.estado],supplier==null?r.lotes:r.pendientes_proveedor,r.pendientes,r.disponible,r.sin_cobertura,reviewStates[r.estado_revision]||"No requiere cotejo"]);
                if(supplier!=null)elem("small",num(r.lotes_proveedor)+(r.lotes_proveedor===1?" lote":" lotes"),cells[2]);
              }
              else {
                if(dataset==="proveedores")write(1,[r.proveedor,r.lotes,r.recibidas,r.cargadas,r.devueltas,r.pendientes]);
                else write(1,[r.lote,r.recibidas,r.cargadas,r.devueltas,r.pendientes]);
                if(r.entrega_origen){
                  const receipt=r.entrega_origen;
                  const label=["Albarán "+receipt.albaran,receipt.proveedor_nombre].filter(Boolean).join(" · ");
                  link(elem("div",null,cells[0]),label,"pedidos-proveedor",{origen:"historico",id:receipt.albaran});
                }
              }
            }
          }
        }
        const step=native?15:50,next=data.siguiente?initialOffset+step:null;
        pages(surface,initialOffset,items.length,next,offset=>ctx.go(section,route({offset})),step);
      }catch(ex){if(active())err(surface,ex,()=>ctx.go(section,route({})));}
    }
  }
  return {render,agreedValue};
})();
