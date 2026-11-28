"use strict";

window.MesaPedidosProveedor=(()=>{
  const agreementName=mode=>({mixta:"Mixta",consignacion:"Consignación",en_firme:"En firme"})[mode]||"";
  const rateFormat=new Intl.NumberFormat("es-MX",{style:"currency",currency:"MXN"});
  function sourceAgreement(r){
    const price=r.importe_proveedor_unitario;
    return [agreementName(r.modalidad),price==null?"":rateFormat.format(price/100)+" MXN por unidad",r.lote?"Lote "+r.lote:""].filter(Boolean).join(" · ");
  }
  const route="pedidos-proveedor",basePath="/proveedores/pedidos",writePath="proveedores/pedidos/devolver";
  const states={borrador:"Borrador",pedido:"Por recibir",parcial:"Recepción parcial",recibido:"Recibido",cancelado:"Cancelado"};
  const columns=[["Proveedor","proveedor"],["Folio o referencia","referencia"],["Estado","estado"],["Fecha","fecha"],["Recibidas","unidades_recibidas"],["Devueltas","unidades_devueltas"]];
  const dates=new Intl.DateTimeFormat("es-MX",{dateStyle:"medium",timeStyle:"short",timeZone:"America/Mexico_City"});
  function date(value){
    if(!value)return "Sin fecha";
    if(/^\d{4}-\d{2}-\d{2}$/.test(value))return value.split("-").reverse().join("/");
    const d=new Date(value);return Number.isNaN(+d)?value:dates.format(d);
  }
  function node(parent,tag,text,cls=""){
    const el=document.createElement(tag);if(text!=null)el.textContent=text;if(cls)el.className=cls;parent.append(el);return el;
  }
  function button(host,label,run,primary=false){
    const el=node(host,"button",label,"mesa-button"+(primary?" primary":""));el.type="button";el.onclick=run;return el;
  }
  function field(host,name,attrs={}){
    const label=node(host,"label",name),input=node(label,"input");Object.assign(input,attrs);return input;
  }
  function table(host,names,sort,change){
    const el=node(host,"table",null,"sp-table"),head=el.createTHead().insertRow(),body=el.createTBody();
    for(const [name] of names)node(head,"th",name).scope="col";
    if(change)MesaOrden.headers(el,names.map(pair=>pair[1]),sort,change);
    return ()=>{const row=body.insertRow();return names.map(([label])=>{const cell=row.insertCell();cell.dataset.label=label;return cell;});};
  }
  function render(ctx){
    const role=ctx.member.role,write=["gerencia","almacen"].includes(role);
    if(!write&&role!=="contabilidad"){ctx.root.textContent="Esta cuenta no tiene acceso a los pedidos de proveedor.";return;}
    const page=document.createElement("section");page.className="sp-workspace";ctx.root.replaceChildren(page);
    const live=()=>ctx.active()&&page.isConnected;
    const params=new URLSearchParams(ctx.params),id=params.get("id"),criteria=Object.fromEntries(params);delete criteria.id;delete criteria.recepcion;delete criteria.devolver;
    for(const k of ["pagina_partidas","orden_partidas","direccion_partidas","cotejo_partidas","modalidad_detalle","cotejo_archivo","cotejo_estado","cotejo_offset"])delete criteria[k];
    let productId=params.get("articulo")||"";
    const archive=params.get("origen")==="historico";
    const drafts=!archive && !id && (params.get("vista")==="borradores" || params.has("borrador"));
    const operations=MesaOperaciones.orderActions(ctx,page);
    function link(host,text,slug,query={}){
      const a=node(host,"a",text);const qs=new URLSearchParams(query).toString();a.href="/app/"+slug+(qs?"?"+qs:"");
      return a;
    }
    const header=node(page,"header",null,"mesa-hero");const heading=node(header,"div");
    node(heading,"h1",id?(archive?"Entrega histórica de proveedor":params.has("recepcion")?"Remisión de proveedor":"Pedido de proveedor"):"Pedidos y entregas");
    if(id)link(heading,params.has("recepcion")?"Ver pedido completo":archive?"Volver a entregas del archivo":"Volver a pedidos y entregas",route,params.has("recepcion")?{...criteria,id}:criteria);
    else{
      if(!archive && write){
        const nav=node(header,"div",null,"sp-links");
        button(nav,"Nuevo borrador",operations.create,true);
        link(nav,"Recibir PDF o Excel","inventario",{vista:"importar"});
      }
      const sources=node(page,"nav",null,"sp-sources");sources.setAttribute("aria-label","Listas de pedidos y entregas");
      const tabs=[["Operación actual","actual"],...(write?[["Borradores de pedido","borradores"]]:[]),["Entregas del archivo","historico"]];
      for(const [label,source] of tabs){
        const a=link(sources,label,route,viewParams(source,params.get("q")));
        a.dataset.orderSource=source;if(source===(archive?"historico":drafts?"borradores":"actual"))a.setAttribute("aria-current","page");
      }
    }
    function viewParams(source,term){
      const query=source==="historico"?{origen:source}:source==="borradores"?{vista:source}:{};
      if(term)query.q=term;
      if(productId && source!=="borradores")query.articulo=productId;
      return query;
    }
    function productFilter(host,changed){
      const group=node(host,"div",null,"sp-product-filter");
      const input=field(group,"Producto exacto",{type:"search",maxLength:240,placeholder:"Título, ISBN o código"});
      input.dataset.orderProduct="";
      const clear=button(group,"");clear.dataset.clearOrderProduct="";
      const status=feedback(group,"");
      const picker=MesaAutocompletarProducto.exact(input,clear,status,{api:ctx.api,activo:live,initial:productId,
        changed:value=>{productId=value;changed();}});
      return ()=>{picker.reset();productId="";};
    }
    function carrySearch(value){
      for(const a of page.querySelectorAll("[data-order-source]")){
        const qs=new URLSearchParams(viewParams(a.dataset.orderSource,value)).toString();
        a.href="/app/"+route+(qs?"?"+qs:"");
      }
    }
    const stage=node(page,"div",null,"sp-stage");
    function feedback(parent,text){const p=node(parent,"p",text);p.setAttribute("role","status");return p;}
    function error(host,err,retry){host.replaceChildren();feedback(host,err.message||"No se pudo consultar el pedido.");button(host,"Reintentar",retry);}
    let version=0;
    if(archive){historical();return;}
    if(drafts){
      if(!write){feedback(stage,"Los borradores requieren una cuenta de almacén o gerencia.");return;}
      draftList();
      if(params.has("borrador"))operations.review(params.get("borrador"));
      else if(params.get("accion")==="nuevo")operations.create();
      return;
    }
    if(id)detail();else list();
    function historical(){
      const scope=node(stage,"section",null,"mesa-card sp-archive");
      const sourceMark=node(scope,"p","Archivo histórico · Sólo consulta","sp-archive-mark");
      const filters=new URLSearchParams(criteria);filters.set("origen","historico");
      const originalDate=value=>{
        if(!value)return "Sin fecha";
        const m=/^(\d{4})-(\d\d)-(\d\d)(?:[T ]([\d:.]+))?/.exec(value);
        return m?[m[3],m[2],m[1]].join("/")+(m[4]?" · "+m[4].replace(/\.0+$/,""):""):String(value);
      };
      const decimal=value=>{
        if(value==null||value==="")return "Sin dato";
        const m=/^(-?)(\d+)(\.\d+)?$/.exec(String(value));
        return m?m[1]+ctx.num(BigInt(m[2]))+(m[3]||""):String(value);
      };
      const stock=value=>value==null||value===""?"Sin código":({"D":"Depósito · D","F":"En firme · F"}[value]||String(value));
      const listColumns=[["Proveedor","proveedor"],["Referencia del proveedor","referencia"],["Albarán","albaran"],["Fecha del documento","fecha"],["Partidas del albarán","partidas"],["Recibidas en el albarán","unidades_recibidas"]];
      const lineColumns=[["Línea","linea"],["Descripción original","descripcion"],["Artículo","articulo"],["En albarán","documentadas"],["Recibidas","recibidas"],["Precio de origen","precio"],["PVP de origen","pvp"]];
      const names=id?lineColumns:listColumns;
      const sortKey=id?"orden_partidas":"ordenar",dirKey=id?"direccion_partidas":"direccion",offsetKey=id?"pagina_partidas":"offset";
      const paramsScope=id?params:filters;
      let sort=names.some(v=>v[1]===paramsScope.get(sortKey))?paramsScope.get(sortKey):(id?"linea":"fecha");
      let dir=["asc","desc"].includes(paramsScope.get(dirKey))?paramsScope.get(dirKey):(id?"asc":"desc");
      let offset=Number(paramsScope.get(offsetKey))||0;
      if(!Number.isSafeInteger(offset)||offset<0)offset=0;
      const facts=(host,pairs)=>{
        const dl=node(host,"dl",null,"sp-facts");
        for(const [key,value] of pairs){const pair=node(dl,"div");node(pair,"dt",key);node(pair,"dd",value==null||value===""?"Sin dato":value);}
      };
      const retained=["q","desde","hasta","proveedor","tipo_stock"];
      let inputs={},resetProduct;
      function productChanged(){
        if(productId)filters.set("articulo",productId);else filters.delete("articulo");
        offset=0;load();
      }
      if(!id){
        const form=node(scope,"form",null,"sp-archive-form"),main=node(form,"div",null,"sp-toolbar");
        inputs.q=field(main,"Buscar entregas",{type:"search",maxLength:240,placeholder:"Proveedor, referencia, albarán, título o ISBN",value:filters.get("q")||""});
        inputs.q.dataset.archiveSearch="";
        resetProduct=productFilter(main,productChanged);
        node(main,"button","Buscar","mesa-button primary").type="submit";
        const more=node(form,"details");node(more,"summary","Fechas y códigos del archivo");
        const options=node(more,"div",null,"sp-toolbar");
        for(const [key,name,type] of [["desde","Desde","date"],["hasta","Hasta","date"],["proveedor","Código exacto de proveedor","text"],["tipo_stock","Código de stock de la cabecera","text"]]){
          inputs[key]=field(options,name,{type,maxLength:120,value:filters.get(key)||""});inputs[key].dataset.archiveFilter=key;
        }
        more.open=Object.entries(inputs).some(([k,el])=>k!=="q"&&el.value!=="");
        form.onsubmit=ev=>{ev.preventDefault();
          if(inputs.desde.value&&inputs.hasta.value&&inputs.desde.value>inputs.hasta.value){message.textContent="La fecha final debe ser igual o posterior a la inicial.";inputs.hasta.focus();return;}
          for(const key of retained){const v=inputs[key].value.trim();if(v)filters.set(key,v);else filters.delete(key);}
          offset=0;load();
        };
        button(options,"Limpiar filtros",()=>{resetProduct();filters.delete("articulo");for(const key of retained){inputs[key].value="";filters.delete(key);}comparison.value="todos";filters.delete("cotejo");mode.value="todas";filters.delete("modalidad_partida");offset=0;load();inputs.q.focus();});
      }
      const selections=node(scope,"div",null,"sp-archive-selections");
      if(id && productId)productFilter(selections,productChanged);
      const mode=node(node(selections,"label","Modalidad de la partida"),"select");mode.dataset.archiveModality="";
      const modes=[["todas","Todas las modalidades"],["consignacion","Consignación"],["en_firme","En firme"],["sin_confirmar","Sin confirmar"]];
      for(const [value,label] of modes)node(mode,"option",label).value=value;
      mode.value=(id&&params.get("modalidad_detalle"))||filters.get("modalidad_partida")||"todas";
      if(!mode.value)mode.value="todas";
      mode.onchange=()=>{
        if(!id){if(mode.value==="todas")filters.delete("modalidad_partida");else filters.set("modalidad_partida",mode.value);}
        offset=0;load();
      };
      const comparison=node(node(selections,"label",id?"Cantidades por partida":"Cantidades de la remisión"),"select");
      comparison.dataset.archiveVariance="";
      for(const [value,label] of [["todos",id?"Todas las partidas":"Todas las entregas"],["diferencias","Con diferencias"],
        ["menos","Recibidas de menos"],["mas","Recibidas de más"],["sin_cantidad","Sin cantidad para comparar"]]){
        node(comparison,"option",label).value=value;
      }
      comparison.value=(id && params.get("cotejo_partidas"))||filters.get("cotejo")||"todos";
      if(!comparison.value)comparison.value="todos";
      comparison.onchange=()=>{
        if(!id){if(comparison.value==="todos")filters.delete("cotejo");else filters.set("cotejo",comparison.value);}
        offset=0;load();
      };
      const message=feedback(scope,"Consultando el archivo…"),body=node(scope,"div",null,"sp-archive-result");
      function changes(){
        const next=new URLSearchParams(filters);
        if(id){
          next.set("id",id);
          if(mode.value!==(filters.get("modalidad_partida")||"todas"))next.set("modalidad_detalle",mode.value);
          if(comparison.value!==(filters.get("cotejo")||"todos"))next.set("cotejo_partidas",comparison.value);
        }
        if(sort===(id?"linea":"fecha")&&dir===(id?"asc":"desc")){next.delete(sortKey);next.delete(dirKey);}
        else{next.set(sortKey,sort);next.set(dirKey,dir);}
        if(offset)next.set(offsetKey,String(offset));else next.delete(offsetKey);
        return next;
      }
      function nameLink(host,r){
        const p=changes();p.set("id",String(r.id));return link(host,r.referencia||"Ver albarán "+r.id,route,Object.fromEntries(p));
      }
      function lines(data){
        const doc=data.documento;node(body,"h2",doc.proveedor_nombre||"Proveedor "+(doc.proveedor||"sin código"));
        facts(body,[["Albarán de origen",doc.id],["Referencia del proveedor",doc.referencia],["Proveedor · código",doc.proveedor],
          ["Fecha del documento",originalDate(doc.fecha)],["Partidas del albarán completo",ctx.num(doc.partidas_total)],["Unidades en el albarán completo",doc.unidades_documentadas==null?null:ctx.num(doc.unidades_documentadas)],["Recibidas en el albarán completo",doc.unidades_recibidas==null?null:ctx.num(doc.unidades_recibidas)]]);
        const lots=doc.consignacion_apertura;
        if(lots?.lotes>0){
          const nav=node(body,"nav",null,"sp-links");
          link(nav,"Ver lotes en consignación ("+ctx.num(lots.lotes)+")","consignaciones",{vista:"apertura",entrega:String(doc.id)});
          node(nav,"span",ctx.num(lots.pendientes)+" unidades pendientes al corte");
        }
        const meta=node(body,"details",null,"sp-archive-meta");node(meta,"summary","Importes y datos originales del albarán");
        const ccy=[doc.divisa_nombre,doc.divisa].filter(v=>v!=null&&v!=="").join(" · ");
        facts(meta,[["Moneda registrada",ccy],["Importe del documento",decimal(doc.importe)],["Gastos registrados",decimal(doc.gastos)],
          ["Descuento del documento",doc.descuento==null?null:decimal(doc.descuento)+" %"],["Fecha de alta",originalDate(doc.fecha_alta)],
          ["Tipo",doc.tipo],["Tipo de documento",doc.tipo_doc],["Código de stock de la cabecera",stock(doc.tipo_stock)],["Tipo de precio",doc.tipo_precio]]);
        const filtered=productId||mode.value!=="todas"||comparison.value!=="todos";
        node(body,"h3",filtered?"Partidas que coinciden · "+ctx.num(data.total)+" de "+ctx.num(doc.partidas_total):"Partidas de la entrega");
        if(!data.partidas.length)return;
        const add=table(body,lineColumns,{key:sort,dir},reorder);
        for(const r of data.partidas){
          const [line,title,item,onDoc,got,price,pvp]=add();line.textContent=r.linea;
          title.textContent=r.descripcion||"Sin descripción en el archivo";
          const terms=r.tipo_stock==="D"?"Consignación · D":r.tipo_stock==="F"?"En firme · F":"Modalidad sin confirmar"+(r.tipo_stock?.trim()?" · "+r.tipo_stock:" · sin código");
          const lineMode=node(title,"small",terms,"sp-line-mode");lineMode.dataset.lineMode=r.tipo_stock||"";
          item.textContent=r.articulo??"Sin artículo";
          if(r.articulo!=null && (r.titulo_catalogo||r.codigo||r.isbn)){
            const name=r.titulo_catalogo||"Abrir ficha actual";node(item,"small","Catálogo actual");
            link(item,name,"producto",{id:r.articulo});if(r.codigo)node(item,"small","Código "+r.codigo);if(r.isbn)node(item,"small","ISBN "+r.isbn);
          }else node(item,"small","Sin ficha de catálogo asociada");
          onDoc.textContent=r.documentadas==null?"Sin dato":ctx.num(r.documentadas);
          got.textContent=r.recibidas==null?"Sin dato":ctx.num(r.recibidas);
          if(r.documentadas!=null && r.recibidas!=null && r.documentadas!==r.recibidas){
            const delta=r.recibidas-r.documentadas;node(got,"small",ctx.num(Math.abs(delta))+(delta<0?" de menos":" de más"));
          }
          price.textContent=decimal(r.precio);pvp.textContent=decimal(r.pvp);
          const detail=node(title,"details");node(detail,"summary","Más datos de línea "+r.linea);
          facts(detail,[["Precio ext. de origen",decimal(r.precio_ext)],["Descuento de línea",r.descuento==null?null:decimal(r.descuento)+" %"],
            ["IVA de línea",r.iva==null?null:decimal(r.iva)+" %"],["Tipo de stock",stock(r.tipo_stock)],["Tipo de precio",r.tipo_precio]]);
        }
      }
      function reorder(k,d){sort=k;dir=d;offset=0;return load(true);}
      async function load(keepTable=false){
        const run=++version;
        if(!keepTable)body.replaceChildren();
        scope.setAttribute("aria-busy","true");message.textContent="Consultando el archivo…";
        const next=changes(),url=new URL(location.href);url.search=next;history.replaceState(history.state,"",url);
        if(!id)carrySearch(filters.get("q"));
        const apiParams=new URLSearchParams({offset,ordenar:sort,direccion:dir});
        if(comparison.value!=="todos")apiParams.set("cotejo",comparison.value);
        if(mode.value!=="todas")apiParams.set("modalidad_partida",mode.value);
        if(id)apiParams.set("incluir_lotes","1");
        if(productId)apiParams.set("articulo",productId);
        if(!id){apiParams.set("origen","historico");for(const k of retained){if(filters.get(k))apiParams.set(k,filters.get(k));}}
        try{
          const path=basePath+(id?"/historico/"+encodeURIComponent(id):"");
          const data=await ctx.api(path+"?"+apiParams);if(!live()||run!==version)return;
          body.replaceChildren();
          if(!data.publicado){message.textContent="Aún no hay entregas históricas publicadas.";return;}
          if(data.corte){sourceMark.textContent="Archivo histórico · Sólo consulta · Corte "+date(data.corte);}
          if(id&&!data.documento){message.textContent="El albarán solicitado no está disponible.";return;}
          const rows=id?data.partidas:data.filas,total=Number(data.total);
          message.textContent=total?(id?"Partidas ":"Entregas ")+ctx.num(offset+1)+"–"+ctx.num(offset+rows.length)+" de "+ctx.num(total):
            id?"Sin partidas para esta selección.":"Sin entregas para esta búsqueda.";
          if(id)lines(data);
          else if(rows.length){
            const add=table(body,listColumns,{key:sort,dir},reorder);
            for(const r of rows){
              const [provider,ref,code,day,count,received]=add();provider.textContent=r.proveedor_nombre||"Proveedor sin nombre";if(r.proveedor!=null)node(provider,"small","Código "+r.proveedor);
              nameLink(ref,r);code.textContent=r.id;day.textContent=originalDate(r.fecha);count.textContent=ctx.num(r.partidas_total);received.textContent=r.unidades_recibidas==null?"Sin dato":ctx.num(r.unidades_recibidas);
              if(productId||mode.value!=="todas"||comparison.value!=="todos")node(count,"small",ctx.num(r.partidas_coincidentes)+(r.partidas_coincidentes===1?" coincide":" coinciden"));
              else{
                if(r.partidas_con_diferencia)node(count,"small",ctx.num(r.partidas_con_diferencia)+" con diferencia");
                if(r.partidas_sin_cantidad)node(count,"small",ctx.num(r.partidas_sin_cantidad)+" sin cantidad");
              }
            }
          }
          if(offset||data.siguiente!=null){
            const nav=node(body,"nav",null,"sp-pager");nav.setAttribute("aria-label",id?"Páginas de partidas":"Páginas de entregas");
            button(nav,"Anterior",()=>{offset=Math.max(0,offset-50);load();}).disabled=!offset;
            button(nav,"Siguiente",()=>{offset=data.siguiente;load();}).disabled=data.siguiente==null;
          }
        }catch(ex){if(live()&&version===run){message.textContent="";error(body,ex,load);}}
        finally{if(live()&&version===run)scope.removeAttribute("aria-busy");}
      }
      load();
    }
    function draftList(){
      const pane=node(stage,"section",null,"mesa-card mo-board");node(pane,"h2","Borradores de pedido");
      const form=node(pane,"form",null,"sp-toolbar"),search=field(form,"Folio u operador",{type:"search",maxLength:120,value:params.get("q")||""});
      const days=node(node(form,"label","Fecha de registro"),"select");
      for(const [value,label] of [["todos","Todo el historial"],["7","Últimos 7 días"],["30","Últimos 30 días"],["90","Últimos 90 días"]])node(days,"option",label).value=value;
      days.value=["7","30","90"].includes(params.get("dias"))?params.get("dias"):"todos";
      node(form,"button","Buscar","mesa-button").type="submit";
      const status=feedback(pane,""),results=node(pane,"div");
      const names=[["Operador","titulo"],["Folio","id"],["Por pedir","unidades"],["Fecha de registro","fecha"],["Acción",null]];
      let term=search.value,offset=Number(params.get("offset"))||0;
      if(!Number.isSafeInteger(offset)||offset<0)offset=0;
      let sort=names.some(([,key])=>key && key===params.get("ordenar"))?params.get("ordenar"):"fecha";
      let dir=params.get("direccion")==="asc"?"asc":"desc";
      const selection=()=>({...viewParams("borradores",term),...(days.value==="todos"?{}:{dias:days.value}),...(offset?{offset}:{}),
        ...(sort==="fecha"&&dir==="desc"?{}:{ordenar:sort,direccion:dir})});
      async function load(keepPosition=false){
        const stamp=++version,filters=selection();
        if(!keepPosition)results.replaceChildren();
        status.textContent="Consultando borradores…";
        try{
          const data=await ctx.api("/panel/compras?"+new URLSearchParams({estado:"borrador",q:term,dias:days.value,offset,ordenar:sort,direccion:dir}));
          if(!live() || stamp!==version)return;
          results.replaceChildren();
          const count=data.estados.find(s=>s.estado==="borrador")?.registros||0;
          status.textContent=data.filas.length?"Borradores "+ctx.num(offset+1)+"–"+ctx.num(offset+data.filas.length)+" de "+ctx.num(count):"Sin borradores para esta selección.";
          if(data.filas.length){
            const shell=node(results,"div",null,"mo-gridtable"),insert=table(shell,names,{key:sort,dir},(key,direction)=>{sort=key;dir=direction;offset=0;return apply(true);});
            const grid=shell.querySelector("table");grid.classList.remove("sp-table");MesaOperaciones.fitTable(shell,grid);
            for(const row of data.filas){
              const [owner,folio,units,created,action]=insert();owner.textContent=row.titulo;folio.textContent=row.id;units.textContent=ctx.num(row.unidades);created.textContent=date(row.fecha);
              button(action,"Revisar borrador",()=>ctx.go(route,{...filters,borrador:row.id}));
            }
          }
          if(offset||data.siguiente){
            const nav=node(results,"nav",null,"sp-pager");nav.setAttribute("aria-label","Páginas de borradores");
            button(nav,"Anterior",()=>{offset=Math.max(0,offset-15);apply();}).disabled=!offset;
            button(nav,"Siguiente",()=>{offset+=15;apply();}).disabled=!data.siguiente;
          }
        }catch(err){if(live()&&stamp===version){status.textContent="";error(results,err,()=>load());}}
      }
      function apply(keepPosition=false){
        const url=new URL(location.href);url.search=new URLSearchParams(selection());history.replaceState(history.state,"",url);carrySearch(term);
        return load(keepPosition);
      }
      form.onsubmit=e=>{e.preventDefault();term=search.value.trim();offset=0;apply();};
      days.onchange=()=>{term=search.value.trim();offset=0;apply();};
      return load();
    }
    function list(){
      stage.replaceChildren();
      const card=node(stage,"section",null,"mesa-card"),form=node(card,"form",null,"sp-toolbar");
      const q=field(form,"Proveedor, folio o producto",{type:"search",maxLength:120,value:params.get("q")||"",placeholder:"Nombre, referencia, título o código"});
      productFilter(form,()=>{offset=0;load();});
      const choose=node(node(form,"label","Estado"),"select");node(choose,"option","Todos los estados").value="";
      for(const [key,title] of Object.entries(states))node(choose,"option",title).value=key;
      choose.value=Object.hasOwn(states,params.get("estado"))?params.get("estado"):"";
      node(form,"button","Buscar","mesa-button").type="submit";
      const message=feedback(card,"Consultando pedidos…"),body=node(card,"div");
      let query=q.value.trim(),offset=Number(params.get("offset"))||0,version=0;
      if(!Number.isSafeInteger(offset)||offset<0)offset=0;
      let key=columns.some(pair=>pair[1]===params.get("ordenar"))?params.get("ordenar"):"fecha",dir=params.get("direccion")==="asc"?"asc":"desc";
      const selection=()=>({...(query?{q:query}:{}),...(productId?{articulo:productId}:{}),...(choose.value?{estado:choose.value}:{}),...(key==="fecha"&&dir==="desc"?{}:{ordenar:key,direccion:dir}),...(offset?{offset}:{})});
      form.onsubmit=ev=>{ev.preventDefault();query=q.value.trim();offset=0;load();};
      choose.onchange=()=>{query=q.value.trim();offset=0;load();};
      async function load(keepTable=false){
        const run=++version;
        if(!keepTable)body.replaceChildren();
        message.textContent="Consultando pedidos…";
        const filters=selection(),url=new URL(location.href);url.search=new URLSearchParams(filters);history.replaceState(history.state,"",url);carrySearch(query);
        try{
          const result=await ctx.api(basePath+"?"+new URLSearchParams({...filters,ordenar:key,direccion:dir}));
          if(!live()||version!==run)return;
          body.replaceChildren();
          const rows=result.filas;message.textContent=rows.length?"Pedidos "+ctx.num(offset+1)+"–"+ctx.num(offset+rows.length):"Sin pedidos para esta selección.";
          if(rows.length){
            const add=table(body,columns,{key,dir},(selected,direction)=>{key=selected;dir=direction;offset=0;return load(true);});
            for(const r of rows){
              const [supplier,ref,state,day,received,returned]=add();supplier.textContent=r.proveedor||"Proveedor por completar";
              link(ref,r.referencia||r.nombre_archivo||"Abrir pedido",route,{...filters,id:r.id});
              node(ref,"small",r.origen==="compra"?"Pedido de compra":"Documento de proveedor");
              state.textContent=states[r.estado]||r.estado;day.textContent=date(r.fecha);
              received.textContent=ctx.num(r.unidades_recibidas);returned.textContent=ctx.num(r.unidades_devueltas);
            }
          }
          if(offset||result.siguiente!=null){
            const nav=node(body,"nav",null,"sp-pager");nav.setAttribute("aria-label","Páginas de pedidos");
            button(nav,"Anterior",()=>{offset=Math.max(0,offset-50);load();}).disabled=!offset;
            button(nav,"Siguiente",()=>{offset=result.siguiente;load();}).disabled=result.siguiente==null;
          }
        }catch(ex){if(live()&&version===run){message.textContent="";error(body,ex,load);}}
      }
      load();
    }
    function issuedReview(host,evidence){
      const panel=node(host,"details",null,"sp-reorder-review");node(panel,"summary","Ver revisión de reposición");
      node(panel,"p",[evidence.operador,evidence.fecha&&date(evidence.fecha)].filter(Boolean).join(" · "));
      const manual=evidence.revision_borrador.origen==="manual";
      if(manual)node(panel,"p","El borrador se comparó con la reposición al emitir el pedido.");
      const fields=["Artículo","En el borrador",...(manual?[]:["Sugerencia guardada"]),"Sugerencia al emitir","Unidades pedidas","Decisión"];
      const add=table(panel,fields.map(label=>[label])),selected=new Map(evidence.partidas.map(r=>[r.book,r]));
      const fmt=v=>v==null?"Sin sugerencia":ctx.num(v);
      for(const line of evidence.revision_borrador.partidas){
        const cells=add(),decision=selected.get(line.book),count=decision?.quantity;
        cells[0].parentElement.dataset.issuedBook=line.book;
        node(cells[0],"strong",line.title);node(cells[0],"small",line.code);
        cells[1].textContent=ctx.num(line.quantity);if(!manual)cells[2].textContent=fmt(line.guardada?.sugerida);
        cells.at(-3).textContent=fmt(line.actual?.sugerida);cells.at(-2).textContent=count==null?"Sin registro":ctx.num(count);
        const label=count==null?"Sin registro":count===0?"Omitido":decision.conservar_exceso?"Exceso confirmado":count!==line.quantity?"Cantidad reducida":"Cantidad del borrador";
        cells.at(-1).textContent=label;
        const why=manual?MesaRevisionPedido.currentBasis(line,fmt):MesaRevisionPedido.changes(line,fmt);if(why)node(cells.at(-1),"small",why);
      }
      MesaOrden.local(panel.querySelector("table"),fields);
    }
    function returnProof(host,result){
      const proof=node(host,"section",null,"mesa-card sp-proof"),heading=node(proof,"h2","Devolución registrada");
      feedback(proof,"Folio de inventario "+result.documento+" · "+ctx.num(result.unidades)+" unidades devueltas.");
      MesaComprobanteDevolucion.mount(proof,ctx,result.documento);heading.tabIndex=-1;heading.focus();
    }
    function otherPendingLink(pending,selected){
      if(!pending || (pending.recepcion_origen||null)===selected)return;
      const hint=node(stage,"div",null,"mesa-card");
      link(hint,"Recuperar la devolución pendiente",route,pending.recepcion_origen?{...criteria,id,recepcion:pending.recepcion_origen,devolver:1}:{...criteria,id});
    }
    function filterDocumentItems(itemsTable){
      if(!productId || !itemsTable.tBodies[0].rows.length)return;
      const label=document.createElement("label");
      const only=node(label,"input");only.type="checkbox";only.checked=true;
      label.append(" Mostrar solo el artículo seleccionado");itemsTable.before(label);
      const empty=document.createElement("p");empty.textContent="Este artículo no figura en el documento.";itemsTable.after(empty);
      function apply(){
        let shown=0;
        for(const row of itemsTable.tBodies[0].rows){
          row.hidden=only.checked && row.dataset.item!==productId;
          if(!row.hidden)shown++;
        }
        empty.hidden=shown>0;
      }
      only.onchange=apply;apply();
    }
    async function receiptDetail(requestedReceipt,run,pendingReturn,confirmed){
      const selected=node(stage,"section",null,"mesa-card");selected.dataset.orderReceipt=requestedReceipt;
      node(selected,"h2","Remisión consultada");const waiting=feedback(selected,"Consultando la remisión…");
      const path=basePath+"/"+encodeURIComponent(id)+"/recepciones/"+encodeURIComponent(requestedReceipt);
      const articles=new Map();let offset=0,receipt;
      do{
        const result=await ctx.api(path+"?offset="+offset);
        if(!live()||run!==version)return;
        if(!receipt)receipt=result;
        if(result.documento!==requestedReceipt||result.id!==id||result.total_articulos!==receipt.total_articulos||
          (result.siguiente!=null&&result.siguiente!==offset+result.filas.length)||
          (result.siguiente!=null&&!result.filas.length))throw Error("Cambió la remisión. Vuelve a consultarla.");
        for(const row of result.filas){
          if(articles.has(row.articulo)||!row.recepciones.length||row.recepciones.some(r=>r.documento!==requestedReceipt))throw Error("No se pudieron verificar las partidas de la remisión.");
          articles.set(row.articulo,row);
        }
        offset=result.siguiente;
      }while(offset!=null);
      if(articles.size!==receipt.total_articulos)throw Error("Cambió la remisión. Vuelve a consultarla.");
      waiting.remove();
      const receiptRef=receipt.referencia||requestedReceipt;
      node(selected,"p",receipt.proveedor+" · "+receiptRef+" · Folio de recepción "+requestedReceipt);
      node(selected,"p",ctx.num(receipt.unidades_recibidas)+" recibidas · "+ctx.num(receipt.unidades_devueltas)+" devueltas · "+ctx.num(receipt.unidades_devolvibles)+" devolvibles");
      if(confirmed){
        params.delete("devolver");
        const url=new URL(location.href);url.searchParams.delete("devolver");history.replaceState(history.state,"",url);
        returnProof(selected,confirmed);
      }
      if(write){
        if(receipt.unidades_devolvibles>0||pendingReturn?.recepcion_origen===requestedReceipt||hasReturnDraft(requestedReceipt)){
          returns({...receipt,partidas:[...articles.values()]},selected,requestedReceipt,receiptRef);
        }else feedback(selected,"Esta remisión ya no tiene unidades devolvibles.");
      }
      const productColumns=["Producto","Recibidas","Devueltas","Devolvibles"];
      const add=table(selected,productColumns.map(label=>[label]));
      const products=selected.lastElementChild;products.dataset.receiptItems="";
      for(const item of articles.values()){
        const [product,received,returned,available]=add(),name=item.titulo||item.codigo||item.articulo;
        product.parentElement.dataset.item=item.articulo;
        product.dataset.sortValue=name;link(product,name,"producto",{id:item.articulo});
        if(item.recepciones.length>1)for(const row of item.recepciones){
          node(product,"small","Renglón "+ctx.num(row.linea)+" · "+ctx.num(row.recibidas)+" recibidas"+(sourceAgreement(row)?" · "+sourceAgreement(row):""));
        }
        received.textContent=ctx.num(item.recibidas);returned.textContent=ctx.num(item.devueltas);available.textContent=ctx.num(item.devolvibles);
      }
      MesaOrden.local(products,productColumns);filterDocumentItems(products);
      otherPendingLink(pendingReturn,requestedReceipt);
      if(receipt.unidades_devueltas>0){
        const panel=node(selected,"section");panel.dataset.receiptReturns="";
        node(panel,"h3","Devoluciones de esta remisión");const body=node(panel,"div");
        let request=0,order={key:"fecha",dir:"desc"};
        async function dispatches(offset){
          const current=++request;body.replaceChildren();feedback(body,"Consultando devoluciones…");
          try{
            const result=await ctx.api(path+"/devoluciones?"+new URLSearchParams({offset,ordenar:order.key,direccion:order.dir}));
            if(!live()||run!==version||current!==request)return;
            if(result.documento!==requestedReceipt)throw Error("La consulta corresponde a otra remisión.");
            body.replaceChildren();
            const add=table(body,[["Referencia de devolución","referencia"],["Fecha","fecha"],["Unidades de esta remisión","unidades"],["Comprobante completo"]],order,
              (key,dir)=>{order={key,dir};return dispatches(0);});
            for(const row of result.filas){
              const [ref,at,units,print]=add();ref.textContent=row.referencia||row.id;at.textContent=date(row.fecha);units.textContent=ctx.num(row.unidades);
              MesaComprobanteDevolucion.mount(print,ctx,row.id);
            }
            if(!result.filas.length)feedback(body,"Sin devoluciones documentadas para esta remisión.");
            if(offset>0||result.siguiente!=null){
              const pager=node(body,"div",null,"sp-pager");
              button(pager,"Anterior",()=>dispatches(Math.max(0,offset-50))).disabled=offset===0;
              node(pager,"span",ctx.num(offset+1)+"–"+ctx.num(offset+result.filas.length));
              button(pager,"Siguiente",()=>dispatches(result.siguiente)).disabled=result.siguiente==null;
            }
          }catch(ex){if(live()&&run===version&&current===request)error(body,ex,()=>dispatches(offset));}
        }
        dispatches(0);
      }
    }
    async function detail(confirmed){
      const run=++version,requestedReceipt=params.get("recepcion"),pending=ctx.pendingWrite();
      const pendingReturn=pending?.path===writePath&&pending.body.id===id?pending.body:null;
      stage.replaceChildren();
      try{
        if(params.has("recepcion")||params.has("devolver")){
          if(!requestedReceipt)throw Error("Elige una remisión en el pedido.");
          await receiptDetail(requestedReceipt,run,pendingReturn,confirmed);return;
        }
        feedback(stage,"Consultando el pedido…");
        const d=await ctx.api(basePath+"/"+encodeURIComponent(id));
        if(!live()||run!==version)return;stage.replaceChildren();
        const facts=node(stage,"section",null,"mesa-card");node(facts,"h2",d.proveedor||"Proveedor por completar");
        const dl=node(facts,"dl",null,"sp-facts");for(const [key,val] of [[d.origen==="compra"?"Folio de pedido":"Referencia del proveedor",d.referencia||"Sin referencia"],["Estado",states[d.estado]||d.estado],["Origen",d.origen==="compra"?"Pedido de compra":"Documento de proveedor"],["Fecha",date(d.fecha)],["Recibidas",ctx.num(d.unidades_recibidas)],["Devueltas",ctx.num(d.unidades_devueltas)],...(d.modalidad?[["Modalidad",agreementName(d.modalidad)||d.modalidad]]:[])]){
          const pair=node(dl,"div");node(pair,"dt",key);node(pair,"dd",val);
        }
        const items=d.partidas||[];
        const receipts=new Map();
        for(const item of items)for(const row of item.recepciones||[]){
          if(!receipts.has(row.documento))receipts.set(row.documento,{reference:row.referencia,units:0});
          receipts.get(row.documento).units+=row.recibidas;
        }
        if(receipts.size){
          const list=node(stage,"section",null,"mesa-card");node(list,"h2","Remisiones recibidas");
          const add=table(list,[["Remisión"],["Unidades recibidas"]]);
          for(const [receipt,{reference,units}] of receipts){
            const [source,count]=add();
            const a=link(source,reference||receipt,route,{...criteria,id,recepcion:receipt});a.dataset.receiptLink=receipt;
            count.textContent=ctx.num(units);
          }
          MesaOrden.local(list.querySelector("table"),["Remisión","Unidades recibidas"]);
        }
        otherPendingLink(pendingReturn,null);
        if(d.origen==="compra" && d.revision_reposicion)issuedReview(facts,d.revision_reposicion);
        if(write && d.origen==="compra"){
          const actions=node(facts,"div",null,"sp-links"),open=["pedido","parcial"].includes(d.estado);
          if(open || d.unidades_recibidas>0)button(actions,open?"Recibir manualmente":"Ver recepciones y etiquetas",()=>operations.receive(d.id,()=>detail()));
          if(open)link(actions,"Recibir desde PDF o Excel","inventario",{vista:"importar",pedido:d.id}).className="mesa-button";
        }
        let dismissComparison=null;
        function comparison(host,fileId,reference){
          const labels={diferencias:"Diferencias",todos:"Todos los renglones",menos:"Unidades de menos",mas:"Unidades de más",omitida:"Renglón omitido",sin_cantidad:"Sin cantidad en el archivo",igual:"Cantidades iguales"};
          let serial=0,filter="diferencias",offset=0;
          const trigger=button(host,"Comparar con remisión",()=>panel.hidden?open(true):close(true));
          trigger.dataset.receiptComparison=fileId;trigger.setAttribute("aria-expanded","false");
          const panel=node(host,"section",null,"sp-comparison");panel.hidden=true;panel.id="cotejo-remision-"+fileId;panel.dataset.fragmentComparison=fileId;
          trigger.setAttribute("aria-controls",panel.id);
          function remember(opened){
            const url=new URL(location.href);
            for(const key of ["cotejo_archivo","cotejo_estado","cotejo_offset"])url.searchParams.delete(key);
            if(opened){
              url.searchParams.set("cotejo_archivo",fileId);
              if(filter!=="diferencias")url.searchParams.set("cotejo_estado",filter);
              if(offset)url.searchParams.set("cotejo_offset",String(offset));
            }
            history.replaceState(history.state,"",url);
          }
          function close(focus){
            serial++;panel.hidden=true;panel.replaceChildren();trigger.setAttribute("aria-expanded","false");
            dismissComparison=null;if(focus){remember(false);trigger.focus();}
          }
          function open(focus){
            if(dismissComparison)dismissComparison(false);
            dismissComparison=close;panel.hidden=false;trigger.setAttribute("aria-expanded","true");
            panel.replaceChildren();
            const heading=node(panel,"h3","Cotejo con la remisión"+(reference?" "+reference:""));heading.tabIndex=-1;
            const summary=node(panel,"p",null,"sp-comparison-summary");
            const select=node(node(panel,"label","Mostrar renglones "),"select");select.dataset.comparisonFilter="";
            for(const [key,label] of Object.entries(labels))node(select,"option",label).value=key;
            select.value=filter;
            const results=node(panel,"div");results.tabIndex=-1;
            const status=feedback(panel,"");button(panel,"Cerrar cotejo",()=>close(true));
            select.onchange=()=>{filter=select.value;offset=0;remember(true);load(false);};
            async function load(focusResults){
              const request=++serial;results.replaceChildren();status.textContent="Consultando la remisión…";results.setAttribute("aria-busy","true");
              try{
                const path=basePath+"/"+encodeURIComponent(fileId)+"/cotejo?"+new URLSearchParams({estado:filter,offset});
                const data=await ctx.api(path);
                if(!live()||!panel.isConnected||serial!==request)return;
                const totals=data.resumen;
                const units=(n,one,many)=>ctx.num(n)+" "+(n===1?one:many);
                summary.textContent=units(totals.renglones,"renglón","renglones")+" en la remisión · "+units(totals.unidades_menos,"unidad de menos","unidades de menos")+" · "+units(totals.unidades_mas,"unidad de más","unidades de más")+" · "+units(totals.omitidas,"renglón omitido","renglones omitidos")+" · "+units(totals.sin_cantidad,"renglón sin cantidad en el archivo","renglones sin cantidad en el archivo");
                status.textContent=data.filas.length?"Resultados "+ctx.num(offset+1)+"–"+ctx.num(offset+data.filas.length):"Sin renglones para este filtro.";
                if(data.filas.length){
                  const draw=table(results,[["Renglón"],["Producto de la remisión"],["En archivo"],["Recibidas"],["Resultado"]]);
                  for(const line of data.filas){
                    const [n,product,source,amount,result]=draw();n.textContent=ctx.num(line.linea);
                    const label=line.titulo||line.codigo||"Sin identificar";
                    if(line.articulo && line.estado!=="omitida")link(product,label,"producto",{id:line.articulo});
                    else product.textContent=label;
                    if(line.titulo&&line.codigo)node(product,"small",line.codigo);
                    source.textContent=line.documentadas==null?"—":ctx.num(line.documentadas);amount.textContent=line.recibidas==null?"—":ctx.num(line.recibidas);
                    const delta=(line.estado==="menos"||line.estado==="mas")?Math.abs(line.recibidas-line.documentadas):null;
                    result.textContent=delta==null?labels[line.estado]||line.estado:units(delta,"unidad","unidades")+(line.estado==="menos"?" de menos":" de más");
                    if(line.motivo)node(result,"small",line.motivo);
                  }
                }
                if(offset||data.siguiente!=null){
                  const nav=node(results,"nav",null,"sp-pager");nav.setAttribute("aria-label","Páginas del cotejo con la remisión");
                  const move=n=>{offset=n;remember(true);load(true);};
                  const prev=button(nav,"Anterior",()=>move(Math.max(0,offset-50))),next=button(nav,"Siguiente",()=>move(data.siguiente));
                  prev.dataset.comparisonPrev="";next.dataset.comparisonNext="";prev.disabled=!offset;next.disabled=data.siguiente==null;
                }
                if(focusResults)results.focus();
              }catch(ex){
                if(!live()||!panel.isConnected||serial!==request)return;
                status.textContent=ex.message||"No se pudo consultar la remisión.";button(results,"Reintentar",()=>load(true));
              }finally{if(live()&&serial===request)results.removeAttribute("aria-busy");}
            }
            if(focus){remember(true);heading.focus();}
            load(false);
          }
          if(params.get("cotejo_archivo")===fileId){
            const desired=params.get("cotejo_estado");if(Object.hasOwn(labels,desired))filter=desired;
            const pageNumber=Number(params.get("cotejo_offset"));offset=Number.isSafeInteger(pageNumber)&&pageNumber>0?pageNumber:0;
            open(false);
          }
        }
        if(d.archivo){
          const actions=node(facts,"div",null,"sp-links");
          if(write)link(actions,d.estado==="borrador"?"Continuar revisión del documento":"Ver recepción y precios","inventario",{vista:"importar",id:d.archivo});
          MesaImportarInventario.original(ctx,facts,{id:d.archivo,nombre:d.nombre_archivo,original_disponible:d.original_disponible});
          if(d.origen==="importacion"&&d.estado==="recibido")comparison(facts,d.archivo,d.referencia);
        }
        if(d.origen==="compra"&&d.archivos?.length){
          const files=node(stage,"section",null,"mesa-card sp-order-files");node(files,"h2","Archivos de las recepciones");
          for(const file of d.archivos){
            const entry=node(files,"article");
            node(entry,"h3",file.referencia?"Remisión "+file.referencia:"Recepción "+file.documento);
            if(file.modalidad)node(entry,"small",agreementName(file.modalidad)||file.modalidad);
            MesaImportarInventario.original(ctx,entry,file);
            if(write)link(entry,"Ver recepción y precios","inventario",{vista:"importar",pedido:d.id,id:file.id});
            comparison(entry,file.id,file.referencia);
          }
        }
        if(confirmed)returnProof(stage,confirmed);
        const lineCard=node(stage,"section",null,"mesa-card");node(lineCard,"h2","Partidas del pedido");
        const headers=[["Producto"],["Código o ISBN"],[d.origen==="importacion"?"En documento":"Pedidas"],["Recibidas"],["Devueltas"],["Devolvibles"]];
        const add=table(lineCard,headers);
        const lineTable=lineCard.querySelector("table");lineTable.dataset.orderItems="";
        for(const r of items){
          const [title,code,requested,received,returned,can]=add();
          title.parentElement.dataset.item=r.articulo||"";
          title.dataset.sortValue=r.titulo||r.codigo||"";code.dataset.sortValue=r.codigo||r.isbn||"";
          if(r.articulo)link(title,r.titulo||r.codigo||"Producto", "producto",{id:r.articulo});else title.textContent=r.titulo||"Producto por identificar";
          if(r.omitida)node(title,"small","Partida omitida en la revisión");
          else if(r.coincidencia_sugerida)node(title,"small","Coincidencia por código · por revisar");
          if(r.modalidad==="mixta")node(title,"small","Con partidas de distintas modalidades");
          code.textContent=r.codigo||r.isbn||"Sin código";if(r.isbn&&r.isbn!==r.codigo)node(code,"small",r.isbn);
          const ordered=d.origen==="importacion"?r.documentadas:r.solicitadas;
          requested.textContent=ordered==null?"—":ctx.num(ordered);
          [received,returned,can].forEach((c,i)=>c.textContent=ctx.num([r.recibidas,r.devueltas,r.devolvibles][i]));
          if(r.recepciones?.length){
            const sources=node(title,"details");node(sources,"summary","Recepciones ("+r.recepciones.length+")");
            sources.open=!!productId && r.articulo===productId;
            for(const source of r.recepciones){
              const summary=node(sources,"small"),terms=sourceAgreement(source);
              const a=link(summary,source.referencia||source.documento,route,{...criteria,id,recepcion:source.documento});
              a.dataset.lineReceipt=source.documento;
              summary.append((source.linea?" · línea "+source.linea:"")+(terms?" · "+terms:"")+" · "+ctx.num(source.recibidas)+" recibidas · "+ctx.num(source.devueltas)+" devueltas");
            }
            if(r.devueltas_lote_sin_partida>0)node(sources,"small",ctx.num(r.devueltas_lote_sin_partida)+" devueltas desde el lote, sin partida individual.");
          }
        }
        MesaOrden.local(lineTable,headers.map(([label])=>label));
        if(!items.length)node(lineCard,"p","Sin partidas en este pedido.");
        else filterDocumentItems(lineTable);
        if(write&&(d.estado==="parcial"||d.estado==="recibido")&&(items.some(x=>x.devolvibles>0)||pendingReturn||hasReturnDraft(null)))returns(d,stage);
        const records=node(stage,"section",null,"mesa-card");node(records,"h2","Devoluciones de este pedido");
        if(!d.devoluciones?.length)node(records,"p","Sin devoluciones registradas.");
        else{
          const insert=table(records,[["Referencia"],["Fecha"],["Unidades"],["Procedencia"]]);
          const evidence=node(records,"section");evidence.hidden=true;evidence.id="sp-return-sources";
          let selected=null,request=0;
          async function show(row,trigger,offset=0){
            const read=++request;
            selected?.setAttribute("aria-expanded","false");selected=trigger;trigger.setAttribute("aria-expanded","true");
            evidence.hidden=false;evidence.replaceChildren();
            const heading=node(evidence,"h3","Recepciones de la devolución");heading.tabIndex=-1;heading.focus();
            node(evidence,"p",row.referencia+" · "+ctx.num(row.unidades)+" unidades");
            node(evidence,"small","Folio "+row.id);
            const body=node(evidence,"div");feedback(body,"Consultando recepciones…");
            const close=button(evidence,"Cerrar detalle",()=>{
              request++;evidence.hidden=true;trigger.setAttribute("aria-expanded","false");selected=null;trigger.focus();
            });
            try{
              const data=await ctx.api(basePath+"/"+encodeURIComponent(id)+"/devoluciones/"+encodeURIComponent(row.id)+"?offset="+offset);
              if(!live()||read!==request||!body.isConnected)return;
              body.replaceChildren();
              const addLine=table(body,[["Producto"],["Remisión"],["Unidades devueltas"]]);
              for(const line of data.filas){
                const [product,receipt,count]=addLine();
                link(product,line.titulo||line.codigo||line.articulo,"producto",{id:line.articulo});
                if(line.codigo)node(product,"small",line.codigo);
                receipt.textContent=line.referencia||line.documento_origen;
                if(line.linea>0)node(receipt,"small","Renglón "+ctx.num(line.linea));
                if(sourceAgreement(line))node(receipt,"small",sourceAgreement(line));
                count.textContent=ctx.num(line.cantidad);
              }
              if(offset||data.siguiente!=null){
                const pager=node(body,"div",null,"sp-pager");
                button(pager,"Anterior",()=>show(row,trigger,Math.max(0,offset-50))).disabled=!offset;
                node(pager,"span",ctx.num(offset+1)+"–"+ctx.num(offset+data.filas.length));
                button(pager,"Siguiente",()=>show(row,trigger,data.siguiente)).disabled=data.siguiente==null;
              }
            }catch(ex){if(live()&&read===request&&close.isConnected)error(body,ex,()=>show(row,trigger,offset));}
          }
          for(const row of d.devoluciones){
            const [ref,timestamp,units,source]=insert();ref.textContent=row.referencia;timestamp.textContent=date(row.fecha);units.textContent=ctx.num(row.unidades);
            if(row.origen==="lote"&&row.lote)link(source,"Lote de consignación","consignaciones",{lote:row.lote});
            else if(row.origen==="pedido"){
              const trigger=button(source,"Ver recepciones",()=>show(row,trigger));
              trigger.dataset.returnSources=row.id;trigger.setAttribute("aria-controls",evidence.id);trigger.setAttribute("aria-expanded","false");
            }else source.textContent=row.id;
            if(row.id!==confirmed?.documento)MesaComprobanteDevolucion.mount(source,ctx,row.id);
          }
        }
      }catch(ex){if(live()&&version===run)error(stage,ex,()=>detail(confirmed));}
    }
    function returnDraftKey(receipt){
      return "anaquel/pedido-proveedor/"+encodeURIComponent(ctx.accountScope)+"/"+encodeURIComponent(id)+(receipt?"/"+encodeURIComponent(receipt):"");
    }
    function hasReturnDraft(receipt){
      try{
        const draft=JSON.parse(sessionStorage.getItem(returnDraftKey(receipt))||"{}");
        return !!(Object.keys(draft.cart||{}).length||draft.issues?.length||draft.reason||draft.reference);
      }catch{return true;}
    }
    function returns(order,parent,locked=null,receiptRef=""){
      const area=node(parent,"section",null,locked?"sp-returns":"mesa-card sp-returns"),toggle=node(area,"details"),summary=node(toggle,"summary",locked?"Devolver de esta remisión":"Preparar devolución al proveedor");
      if(locked){summary.dataset.returnThisReceipt="";toggle.open=params.get("devolver")==="1";}
      const host=node(toggle,"div",null,"sp-return-body"),items=new Map();
      for(const row of order.partidas){
        if(!row.articulo)continue;
        const sources=locked?(row.recepciones||[]).filter(r=>r.documento===locked):row.recepciones;
        if(!locked || sources.length)items.set(String(row.articulo),{...row,recepciones:sources});
      }
      const bucket=returnDraftKey(locked);
      const alive=()=>live()&&host.isConnected;
      let cart=[],reference="",reason="",issues=[],submitted=false,busy=false,inFlight=0,chain=Promise.resolve(),hasPending=false,pendingKey=null,saveFailed=false;
      function restorePending(job){
        hasPending=true;pendingKey=job.operationKey;reference=job.body.referencia;reason=job.body.motivo;
        cart=job.body.partidas.map(r=>({book:String(r.articulo),qty:String(r.cantidad),document:r.documento_origen||"",sourceLine:r.linea_origen??null}));
        issues=[];
      }
      const pending=ctx.pendingWrite();
      const samePending=job=>job?.path===writePath&&job.body.id===id&&(job.body.recepcion_origen||null)===locked;
      if(samePending(pending))restorePending(pending);
      else{
        try{
          const saved=JSON.parse(sessionStorage.getItem(bucket)||"{}");
          submitted=saved.submitted===true;
          cart=Array.isArray(saved.cart)?saved.cart:Object.entries(saved.cart||{}).map(([book,v])=>({book,qty:v.qty,document:v.document||""}));
          reference=saved.reference||"";reason=saved.reason||"";issues=Array.isArray(saved.issues)?saved.issues:[];
        }catch{feedback(host,"No se pudo abrir el borrador de esta devolución. Vuelve a abrir el pedido para reintentar.");toggle.open=true;return;}
      }
      if(submitted&&!hasPending&&order.devoluciones?.some(r=>r.referencia===reference.trim())){
        cart=[];issues=[];reference="";reason="";submitted=false;sessionStorage.removeItem(bucket);
      }
      function store(){
        try{sessionStorage.setItem(bucket,JSON.stringify({cart,reference,reason,issues,submitted}));saveFailed=false;}
        catch{saveFailed=true;}
        return !saveFailed;
      }
      const related=book=>cart.filter(line=>line.book===book);
      const receiptCache=new Map();
      function receipts(row){
        if(!row)return [];
        if(receiptCache.has(row))return receiptCache.get(row);
        const documents=new Map(),result=[];
        for(const r of row.recepciones||[]){
          if(!documents.has(r.documento))documents.set(r.documento,[]);
          documents.get(r.documento).push(r);
        }
        for(const parts of documents.values()){
          const split=new Set(parts.map(r=>JSON.stringify([r.modalidad,r.lote]))).size>1;
          for(const group of split?parts.map(r=>[r]):[parts]){
            const first=group[0],sourceLine=split?Number(first.linea):null;
            const remaining=group.reduce((n,r)=>n+Math.max(0,Number(r.devolvibles??(r.recibidas-r.devueltas))),0);
            result.push({documento:first.documento,sourceLine,key:sourceKey(first.documento,sourceLine),modalidad:first.modalidad,
              label:[first.referencia||first.documento,split?"Renglón "+sourceLine:"",sourceAgreement(first)].filter(Boolean).join(" · "),
              available:Math.max(0,Math.min(row.devolvibles,remaining,first.saldo_modalidad??Infinity))});
          }
        }
        receiptCache.set(row,result);return result;
      }
      const selectable=row=>row.devolvibles>0&&(!locked||receipts(row).some(r=>r.available>0));
      function sourceKey(doc,line){return doc && line!=null?doc+":"+line:doc;}
      const cartKey=line=>sourceKey(line.document,line.sourceLine);
      function needsSource(options){
        return options.some(s=>s.sourceLine!=null) || new Set(options.map(s=>s.modalidad||"en_firme")).size>1;
      }
      function available(line){
        const row=items.get(line.book);
        const other=related(line.book).reduce((n,r)=>n+(r===line?0:Math.max(0,Number(r.qty)||0)),0);
        const receipt=line.document?receipts(row).find(d=>d.key===cartKey(line)):null;
        return Math.max(0,Math.min(9999,(row?.devolvibles||0)-other,line.document?(receipt?.available||0):Infinity));
      }
      // Source rows may share a lot or the same available firm stock across receipts.
      function fitsPools(row,group){
        if(group.length===1&&!group[0].document)return true;
        const needed=new Map(group.map(line=>[cartKey(line),Number(line.qty)])),pools=new Map();
        for(const r of row.recepciones||[]){
          const exact=sourceKey(r.documento,r.linea);
          const key=needed.has(exact)?exact:r.documento,pending=needed.get(key);
          if(!pending)continue;
          const pool=r.lote||null,balance=pools.get(pool)??r.saldo_modalidad??Infinity;
          const used=Math.min(pending,Math.max(0,r.devolvibles??(r.recibidas-r.devueltas)),balance);
          pools.set(pool,balance-used);needed.set(key,pending-used);
        }
        return [...needed.values()].every(n=>n===0);
      }
      function cartProblem(){
        if(!cart.length)return "Añade al menos una partida.";
        if(cart.length>500)return "Incluye hasta 500 partidas por devolución.";
        const books=new Set(cart.map(r=>r.book));
        for(const book of books){
          const row=items.get(book),group=related(book),docs=group.map(cartKey);
          if(locked&&group.some(line=>line.document!==locked || !receipts(row).some(s=>s.key===cartKey(line))))return "Elige una partida de esta remisión.";
          if(needsSource(receipts(row))&&group.some(l=>!l.document))return "Elige la recepción y modalidad de "+(row?.titulo||book)+".";
          if(group.length>1&&(docs.includes("")||new Set(docs).size!==docs.length))return "Elige una recepción distinta para cada partida de "+(row?.titulo||book)+".";
          if(!row||group.some(line=>!/^[1-9]\d{0,3}$/.test(line.qty)||Number(line.qty)>available(line)))return "Revisa las cantidades de "+(row?.titulo||book)+".";
          if(!fitsPools(row,group))return "Las recepciones elegidas comparten existencias. Reduce las unidades de "+(row.titulo||book)+".";
        }
        return "";
      }
      function problem(){
        if(saveFailed)return "No se pudo guardar el borrador en esta pestaña.";
        if(inFlight)return "Espera a que terminen las lecturas.";
        if(issues.length)return "Resuelve o descarta los códigos pendientes.";
        return cartProblem()||(!reference.trim()||!reason.trim()?"Completa la referencia y el motivo.":"");
      }
      function add(key){
        const book=String(key),row=items.get(book);
        if(!row||!selectable(row))return false;
        const group=related(book),line=group.find(r=>r.scanTarget)||group[0];
        if(!line){
          const options=locked?receipts(row).filter(r=>r.available>0):[],only=options.length===1?options[0]:null;
          cart.push({book,qty:"1",document:only?.documento||"",sourceLine:only?.sourceLine??null});return true;
        }
        if(group.length>1&&!line.document)return false;
        const qty=Number(line.qty)+1;
        if(!Number.isInteger(qty)||qty<1||qty>available(line))return false;
        if(!fitsPools(row,group.map(r=>r===line?{...r,qty:String(qty)}:r)))return false;
        line.qty=String(qty);return true;
      }
      function edit(){
        host.replaceChildren();
        if(locked)node(host,"p","Remisión de origen: "+receiptRef);
        const form=node(host,"form",null,"sp-toolbar");
        const scan=field(form,locked?"Escanear o buscar un producto de esta remisión":"Escanear o buscar un producto del pedido",{type:"search",maxLength:240,placeholder:"Título, ISBN o código",autocomplete:"off"});scan.dataset.orderScan="";scan.dataset.orderSearch="";
        node(form,"button","Añadir lectura","mesa-button").type="submit";
        const pick=node(host,"div",null,"sp-toolbar"),choose=node(node(pick,"label",locked?"Añadir desde esta remisión":"Añadir desde las partidas del pedido"),"select");
        node(choose,"option","Elige un producto").value="";
        for(const [key,r] of items)if(selectable(r))node(choose,"option",(r.titulo||r.codigo)+" · "+(r.codigo||r.isbn||key)).value=key;
        choose.dataset.orderPick="";
        const liveStatus=feedback(host,""),fix=node(host,"div",null,"sp-issues"),lines=node(host,"div",null,"sp-return-lines"),info=node(host,"div",null,"sp-toolbar");
        const ref=field(info,"Referencia de devolución",{value:reference,maxLength:240,placeholder:"Folio del proveedor"});ref.dataset.orderReference="";
        const why=field(info,"Motivo",{value:reason,maxLength:240,placeholder:"Motivo de la devolución"});why.dataset.orderReason="";
        const review=button(host,"Revisar devolución",()=>{
          if(scan.value.trim()){form.requestSubmit();return;}
          const invalid=problem();if(invalid){liveStatus.textContent=invalid;return;}confirmView();
        },true);review.dataset.orderReview="";
        const warning=feedback(lines.parentNode,"");warning.className="sp-warning";review.before(warning);
        const retrySave=button(host,"Reintentar guardado",()=>{store();controls();});
        let refreshAmounts=()=>{};
        function controls(){
          const invalid=cartProblem();
          review.disabled=saveFailed||inFlight>0||!!issues.length||!!invalid;
          review.setAttribute("aria-busy",String(inFlight>0));
          warning.textContent=saveFailed?"No se pudo guardar el borrador en esta pestaña.":cart.length?invalid:"";
          retrySave.hidden=!saveFailed;
          for(const ctl of fix.querySelectorAll("button"))ctl.disabled=inFlight>0;
          // Until a failed scan is resolved, keep its original destination in the draft.
          const holdSources=inFlight>0||issues.some(issue=>issue.retryable);
          for(const ctl of lines.querySelectorAll("select,input,button"))ctl.disabled=holdSources;
          choose.disabled=inFlight>0;refreshAmounts();
        }
        function draw(){
          lines.replaceChildren();fix.replaceChildren();
          const attention=issues.filter(issue=>!issue.pending);
          if(attention.length){
            node(fix,"h3","Lecturas por resolver");
            for(const issue of attention){
              const box=node(fix,"div",null,"sp-issue");node(box,"p",issue.code+" · "+issue.message);
              if(issue.choices?.length){
                for(const key of issue.choices){
                  const row=items.get(key);if(!row)continue;
                  button(box,(row.titulo||row.codigo)+" · "+(row.codigo||key),()=>{
                    if(!add(key)){liveStatus.textContent="La cantidad supera el saldo devolvible.";return;}
                    issues=issues.filter(x=>x!==issue);store();draw();
                  });
                }
              }
              if(issue.retryable)button(box,"Reintentar lectura",()=>{
                issue.pending=true;
                if(store())schedule(issue);
                else delete issue.pending;
                draw();
              });
              button(box,"Descartar lectura",()=>{issues=issues.filter(x=>x!==issue);store();draw();scan.focus();});
            }
          }
          const amounts=[];
          if(cart.length){
            const insert=table(lines,[["Producto"],["Recepción de origen"],["Devolvibles"],["A devolver"]]);
            for(const line of cart){
              const key=line.book,r=items.get(key),name=r?.titulo||key,group=related(key);
              const [title,receipt,limit,qty]=insert();title.parentElement.dataset.orderBook=key;title.textContent=name;
              if(r?.codigo)node(title,"small",r.codigo);
              if(group.length>1&&line===group[0])node(title,"small","Devolvibles en todo el pedido: "+ctx.num(r?.devolvibles||0));
              const documents=receipts(r),source=documents.find(d=>d.key===cartKey(line)),explicit=needsSource(documents);
              const sourceLabel=source?.label||line.document||"";
              const options=documents.filter(d=>d.available>0||d.key===cartKey(line));
              if(locked&&options.length===1&&source){receipt.textContent=source.label;}
              else if(explicit||options.length>1||line.document||group.length>1){
                const sel=node(receipt,"select");sel.dataset.returnReceipt="";
                sel.setAttribute("aria-label","Recepción de origen para "+name);
                node(sel,"option",locked?"Elige el renglón de la remisión":explicit?"Elige la recepción y modalidad":group.length===1?"Primeras recepciones disponibles":"Elige una recepción").value="";
                const otherDocs=new Set(group.filter(v=>v!==line).map(cartKey));
                for(const d of options.filter(d=>!otherDocs.has(d.key)))node(sel,"option",d.label+" · "+ctx.num(d.available)+" unidades").value=d.key;
                if(line.document&&!source)node(sel,"option",cartKey(line)+" · revisar origen").value=cartKey(line);
                sel.value=cartKey(line);sel.onchange=()=>{const choice=documents.find(d=>d.key===sel.value);line.document=choice?.documento||"";line.sourceLine=choice?.sourceLine??null;store();draw();focusReceipt(line);};
                if(group.length===1&&!line.document&&options.length>1)node(receipt,"small",locked?"Elige el renglón para estas unidades.":"Para repartir las unidades, elige primero una recepción.");
                if(line===group[group.length-1]&&group.every(v=>v.document)&&options.some(d=>d.available>0&&!group.some(v=>cartKey(v)===d.key))){
                  const split=button(receipt,locked?"Añadir otro renglón":"Añadir otra recepción",()=>{
                    const extra={book:key,document:"",qty:""};
                    cart.splice(cart.indexOf(line)+1,0,extra);store();draw();focusReceipt(extra);
                  });split.dataset.addReceipt="";
                }
              }else receipt.textContent=options[0]?.label||"Primeras recepciones disponibles";
              if(group.length>1){
                const label=node(receipt,"label",null,"sp-scan-target"),radio=node(label,"input");
                radio.type="radio";radio.name="lectura-"+key;radio.dataset.scanTarget="";
                radio.checked=(group.find(r=>r.scanTarget)||group[0])===line;
                label.append("Sumar lecturas aquí");
                radio.setAttribute("aria-label","Sumar lecturas de "+name+" a "+(sourceLabel||"esta partida"));
                radio.onchange=()=>{for(const sibling of group)sibling.scanTarget=sibling===line;store();};
              }
              const amount=node(qty,"input",null,"sp-return-qty");Object.assign(amount,{type:"number",min:"1",step:"1",value:line.qty,inputMode:"numeric"});
              amount.setAttribute("aria-label","Cantidad a devolver de "+name+(sourceLabel?" en "+sourceLabel:""));
              amount.oninput=()=>{line.qty=amount.value;store();controls();};
              amounts.push({line,amount,limit});
              button(qty,"Quitar",()=>{cart.splice(cart.indexOf(line),1);store();draw();scan.focus();});
            }
          }
          function focusReceipt(line){
            const row=lines.querySelectorAll("tbody tr")[cart.indexOf(line)];row?.querySelector("[data-return-receipt]")?.focus();
          }
          refreshAmounts=()=>{for(const {line,amount,limit} of amounts){
            const maximum=available(line);amount.max=String(maximum);limit.textContent=ctx.num(maximum);
          }};
          controls();
        }
        ref.oninput=()=>{reference=ref.value;store();controls();};why.oninput=()=>{reason=why.value;store();controls();};
        choose.onchange=()=>{if(!choose.value)return;const r=items.get(choose.value);liveStatus.textContent=add(choose.value)?"Añadido · "+r.titulo:"La cantidad supera el saldo devolvible.";choose.value="";store();draw();};
        const normalize=s=>String(s??"").normalize("NFD").replace(/[\u0300-\u036f]/g,"").toLocaleLowerCase("es-MX");
        window.MesaAutocompletarProducto?.mount(scan,{
          activo:()=>alive()&&scan.isConnected,
          buscar:q=>{
            const words=normalize(q).trim().split(/\s+/);
            return [...items].filter(([key,r])=>selectable(r)&&words.every(w=>normalize([r.titulo,r.codigo,r.isbn,key].join(" ")).includes(w)))
              .slice(0,8).map(([key,r])=>({id:key,title:r.titulo,code:r.codigo,isbn:r.isbn}));
          },
          elegir:book=>{
            if(enqueue({code:book.code||book.id,book:String(book.id)}))scan.value="";
            scan.focus();
          }
        });
        async function lookup(code,signal){
          const matches=new Set();
          let offset=0,more;
          do{
            const data=await ctx.api("/inventario/escanear?"+new URLSearchParams({codigo:code,offset}),{signal});
            if(!alive())return [];
            for(const b of data.candidatos)if(items.has(String(b.id))&&(!locked||selectable(items.get(String(b.id)))))matches.add(String(b.id));
            more=data.siguiente&&data.candidatos.length;offset+=data.candidatos.length;
          }while(more);
          return [...matches];
        }
        async function processReading(issue){
          if(!alive())return;
          const controller=new AbortController(),timer=setTimeout(()=>controller.abort(),15000);
          try{
            const found=issue.book?[issue.book]:await lookup(issue.code,controller.signal);
            if(!alive())return;
            delete issue.retryable;
            if(found.length===1 && add(found[0])){
              liveStatus.textContent="Añadido · "+items.get(found[0]).titulo;
              issues=issues.filter(other=>other!==issue);
            }else if(found.length>1){
              issue.choices=found;issue.message="Hay varias partidas con este código. Elige el producto.";
            }else if(found.length)issue.message="La lectura supera las unidades devolvibles de esta partida.";
            else issue.message=locked?"Este código no tiene unidades devolvibles en esta remisión.":"Este código no corresponde a una partida del pedido.";
          }catch(ex){
            if(!alive())return;
            issue.message=ex.status?ex.message:"No se pudo consultar el código.";
            issue.retryable=true;
          }finally{
            clearTimeout(timer);inFlight--;
            if(alive()){
              delete issue.pending;
              if(inFlight)liveStatus.textContent=pendingLabel();
              else if(issues.includes(issue))liveStatus.textContent="";
              // Commit the result and remove this pending scan in the same browser write.
              store();draw();
            }
          }
        }
        const pendingLabel=()=>inFlight===1?"Comprobando lectura…":"Comprobando "+ctx.num(inFlight)+" lecturas…";
        function schedule(issue){
          inFlight++;liveStatus.textContent=pendingLabel();controls();
          chain=chain.then(()=>processReading(issue));
        }
        function enqueue(issue){
          issue.pending=true;issues.push(issue);
          if(!store()){
            issues.pop();controls();return false;
          }
          schedule(issue);return true;
        }
        form.onsubmit=ev=>{
          ev.preventDefault();const code=scan.value.trim();
          if(code&&enqueue({code}))scan.value="";
        };
        issues.filter(issue=>issue.pending).forEach(schedule);
        draw();if(toggle.open)scan.focus();
      }
      function confirmView(){
        host.replaceChildren();const box=node(host,"section",null,"sp-review"),heading=node(box,"h3",hasPending?"Recuperar la devolución":"Confirmar devolución");
        heading.tabIndex=-1;heading.focus();
        node(box,"p",order.proveedor+" · "+(locked?"Remisión "+receiptRef:(order.referencia||id)));node(box,"p","Referencia: "+reference.trim()+" · "+reason.trim());
        const list=node(box,"ul");
        for(const line of cart){
          const row=items.get(line.book),source=receipts(row).find(s=>s.key===cartKey(line));
          node(list,"li",(row?.titulo||line.book)+" · "+ctx.num(Number(line.qty))+(Number(line.qty)===1?" unidad":" unidades")+" · "+(line.document?"Recepción "+(source?.label||cartKey(line)):"Primeras recepciones disponibles"));
        }
        const status=feedback(box,hasPending?"Se consultará la operación pendiente de esta cuenta.":"Al confirmar se registrará la salida de estas unidades.");
        const post=button(box,hasPending?"Recuperar devolución":"Confirmar y descontar",async()=>{
          if(busy)return;const other=ctx.pendingWrite();const ours=samePending(other);
          if(other&&!ours){status.textContent="Recupera primero la otra operación pendiente de esta cuenta.";return;}
          if(hasPending&&!ours){await detail();return;}
          if(ours&&(!hasPending||pendingKey!==other.operationKey)){restorePending(other);confirmView();return;}
          busy=true;post.disabled=true;if(back)back.disabled=true;status.textContent="Registrando devolución…";
          try{
            const body={id,...(locked?{recepcion_origen:locked}:{}),referencia:reference.trim(),motivo:reason.trim(),partidas:cart.map(line=>({articulo:line.book,cantidad:Number(line.qty),...(line.document?{documento_origen:line.document}:{}),...(line.sourceLine!=null?{linea_origen:line.sourceLine}:{})}))};
            submitted=true;
            if(!store()&&!ours)throw Error("No se pudo guardar el borrador. Reintenta antes de descontar las unidades.");
            const result=ours?await ctx.write():await ctx.write(writePath,body);
            try{sessionStorage.removeItem(bucket);}catch{/* The server already confirmed this return. */}
            if(alive())detail(result);
          }catch(ex){if(alive()){
            const job=ctx.pendingWrite();
            hasPending=samePending(job);
            if(hasPending){
              restorePending(job);store();confirmView();
              host.querySelector(".sp-review [role=status]").textContent=ex.message;
              return;
            }
            submitted=false;store();
            status.textContent=ex.message;post.disabled=false;post.textContent="Confirmar y descontar";
            if(back)back.disabled=false;
            button(box,"Actualizar saldos",()=>detail());
          }}finally{busy=false;}
        },true);post.dataset.orderConfirm="";
        const back=hasPending?null:button(box,"Editar devolución",edit);
      }
      if(locked)toggle.addEventListener("toggle",()=>{
        if(!alive())return;
        const url=new URL(location.href);
        if(toggle.open)url.searchParams.set("devolver","1");else url.searchParams.delete("devolver");
        history.replaceState(history.state,"",url);
      });
      if(hasPending){toggle.open=true;confirmView();}
      else{edit();toggle.ontoggle=()=>{if(toggle.open&&!cart.length)host.querySelector("[data-order-scan]")?.focus({preventScroll:true});};if(cart.length||issues.length)toggle.open=true;}
    }
  }
  return {render};
})();
