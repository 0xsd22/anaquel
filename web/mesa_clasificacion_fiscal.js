"use strict";

window.MesaClasificacionFiscal=(()=>{
  const path="facturacion/articulos/clasificacion";
  const states={sin_revisar:"Sin revisar",aprobada:"Aprobada",retirada:"Retirada"};
  const taxes={"16":"16 %","0":"0 %",exento:"Exento",no_objeto:"No objeto de IVA"};
  function render(ctx,base,{add,button,facts,date}){
    const id=ctx.params.get("articulo"),back=ctx.params.get("volver_solicitud"),query=ctx.params.get("q")||"";
    const offset=Math.max(0,parseInt(ctx.params.get("offset"),10)||0);
    const parameters=params=>({vista:"clasificacion",...(back?{volver_solicitud:back}:{}),...params});
    function link(host,text,params){
      const a=add(host,"a",text,"invoice-link");
      a.href="/app/facturacion?"+new URLSearchParams(params);return a;
    }
    const card=add(base,"section",null,"mesa-card invoice-tax");
    add(card,"h2","Clasificación fiscal de productos");
    const links=add(card,"nav",null,"invoice-actions");links.setAttribute("aria-label","Navegación de clasificación fiscal");
    const globalDay=ctx.params.get("volver_dia_global");
    if(/^\d{4}-\d{2}-\d{2}$/.test(globalDay||""))link(links,"Volver a la selección de tickets",{vista:"global-diaria",dia:globalDay});
    if(back)link(links,"Volver a la solicitud", {solicitud:back}).id="tax-back-invoice";
    if(id)link(links,"Buscar otro producto",parameters(query?{q:query}:{}));
    const status=add(card,"p","","invoice-message");status.id="tax-status";status.setAttribute("role","status");
    const box=add(card,"div");
    function itemLink(host,title,article){return link(host,title,parameters({...(query?{q:query}:{}),articulo:article}));}
    const page=(host,next,size)=>{
      if(offset>0)link(host,"Anterior",parameters({q:query,offset:Math.max(0,offset-size)}));
      if(next!=null)link(host,"Siguiente",parameters({q:query,offset:next}));
    };
    async function search(){
      const form=add(box,"form",null,"invoice-filters tax-search"),label=add(form,"label","Buscar producto");
      const input=add(label,"input");input.id="tax-query";input.type="search";input.value=query;input.placeholder="Título, código, ISBN o autor";input.maxLength=240;
      add(form,"button","Buscar","mesa-button").type="submit";
      form.onsubmit=e=>{e.preventDefault();ctx.go("facturacion",parameters(input.value.trim()?{q:input.value.trim()}:{}));};
      MesaAutocompletarProducto.mount(input,{activo:ctx.active,buscar:(q,signal)=>ctx.api("/catalogo/sugerencias?"+new URLSearchParams({q,alcance:"local"}),{signal}),
        elegir:book=>ctx.go("facturacion",parameters({articulo:book.id,q:input.value.trim()}))});
      const result=add(box,"section");status.textContent=query?"Buscando productos…":"";
      try{
        if(!query){
          const data=await ctx.api("/facturacion/articulos/pendientes?offset="+offset);
          if(!ctx.active())return;
          if(data.aviso_evidencia)status.textContent=data.aviso_evidencia;
          if(!data.evidencia_publicada || !data.pendientes)return;
          add(result,"h3","Productos con antecedentes pendientes de revisión ("+ctx.num(data.pendientes)+")");
          const list=add(result,"ul",null,"tax-results");
          for(const r of data.filas){
            const li=add(list,"li");
            itemLink(li,r.titulo||r.codigo||r.articulo,r.articulo);
            add(li,"small",[r.codigo,ctx.num(r.conceptos)+(r.conceptos===1?" partida histórica":" partidas históricas")].filter(Boolean).join(" · "));
          }
          page(add(result,"nav",null,"invoice-actions"),data.siguiente,20);return;
        }
        const rows=await ctx.api("/catalogo?"+new URLSearchParams({q:query,offset,alcance:"local"}));
        if(!ctx.active())return;
        status.textContent=rows.length?"":"No se encontraron productos.";
        const list=add(result,"ul",null,"tax-results");
        for(const r of rows){
          const li=add(list,"li");itemLink(li,r.title,r.id);
          add(li,"small",[r.code,r.isbn,r.author].filter(Boolean).join(" · "));
        }
        page(add(result,"nav",null,"invoice-actions"),rows.length===50?offset+50:null,50);
      }catch(error){if(ctx.active()){status.textContent=error.message;button(result,"Volver a consultar",()=>ctx.go("facturacion",Object.fromEntries(ctx.params)));}}
    }
    if(!id)return search();

    let current,draft,busy=false;
    const read=before=>ctx.api("/"+path+"?"+new URLSearchParams({articulo:id,...(before==null?{}:{antes_de:before})}));
    function values(map){
      return [["Clave de producto o servicio",map.clave_prod_serv],["Clave de unidad",map.clave_unidad],...(map.unidad?[["Unidad",map.unidad]]:[]),["IVA",taxes[map.iva]||"Sin determinar"]];
    }
    function paint(){
      box.replaceChildren();
      const heading=add(box,"h3",current.titulo);heading.id="tax-product";
      add(box,"p",current.codigo,"invoice-meta");
      const summary=add(box,"section",null,"tax-current");
      add(summary,"strong","Clasificación · "+states[current.estado]).id="tax-state";
      if(current.clasificacion)facts(summary,values(current.clasificacion));
      if(current.estado==="retirada")add(summary,"p","La generación de facturas de prueba para este producto requiere una nueva aprobación.");
      const source=add(box,"details",null,"tax-source");add(source,"summary","Antecedentes del archivo");
      if(!current.evidencia.length)add(source,"p",current.aviso_evidencia||(current.evidencia_publicada?"El archivo no contiene antecedentes para este producto.":"Anaquel aún no cuenta con antecedentes fiscales publicados."));
      const pending=ctx.pendingWrite();
      const fields={};
      for(const candidate of current.evidencia){
        const group=add(source,"div",null,"tax-candidate");facts(group,values(candidate));
        add(group,"p",ctx.num(candidate.conceptos)+(candidate.conceptos===1?" partida · ":" partidas · ")+ctx.num(candidate.documentos)+(candidate.documentos===1?" documento":" documentos")+([candidate.desde,candidate.hasta].filter(Boolean).length?" · "+[candidate.desde,candidate.hasta].filter(Boolean).join(" – "):""),"invoice-meta");
        if(!pending && Object.hasOwn(taxes,candidate.iva))button(group,"Usar estas claves en la revisión",()=>{
          fields.clave_prod_serv.value=candidate.clave_prod_serv;fields.clave_unidad.value=candidate.clave_unidad;
          fields.iva.value=candidate.iva;fields.unidad.value="";fields.referencia.focus();
          status.textContent="Claves copiadas del archivo. Revisa los datos y registra la referencia para aprobarlas.";
        });
      }
      if(pending?.path===path && pending.body.articulo===id){
        add(box,"p","La última revisión está pendiente de confirmación.");
        button(box,"Recuperar revisión",()=>save(null,true)).id="tax-recover";
      }else if(pending){add(box,"p","Recupera primero la operación pendiente de esta cuenta.");}
      else{
        add(box,"h3",current.estado==="aprobada"?"Actualizar clasificación":"Aprobar clasificación");
        const form=add(box,"form",null,"tax-editor");form.id="tax-form";form.autocomplete="off";
        const map=draft?.clasificacion||current.clasificacion||{};
        function input(key,name,props={}){
          const control=add(add(form,"label",name),"input");
          Object.assign(control,{id:"tax-"+key,required:true,value:map[key]||""},props);fields[key]=control;
        }
        input("clave_prod_serv","Clave SAT de producto o servicio",{inputMode:"numeric",pattern:"[0-9]{8}",maxLength:8,placeholder:"8 dígitos"});
        input("clave_unidad","Clave SAT de unidad",{pattern:"[0-9A-Za-z]{2,3}",maxLength:3,placeholder:"2 o 3 caracteres"});
        const vat=add(add(form,"label","Tratamiento de IVA"),"select");vat.id="tax-iva";vat.required=true;fields.iva=vat;
        add(vat,"option","Selecciona una opción").value="";
        for(const key of ["16","0","exento","no_objeto"])add(vat,"option",taxes[key]).value=key;
        vat.value=map.iva||"";
        input("unidad","Nombre de la unidad (opcional)",{required:false,maxLength:20});
        input("referencia","Referencia de la revisión",{value:draft?.estado==="aprobada"?draft.referencia:"",maxLength:120,pattern:".*\\S.*"});
        const submit=add(form,"button",current.estado==="aprobada"?"Guardar cambio":"Aprobar clasificación","mesa-button primary");submit.id="tax-save";
        form.onsubmit=e=>{
          e.preventDefault();if(busy || !form.reportValidity())return;
          const map={clave_prod_serv:fields.clave_prod_serv.value.trim(),clave_unidad:fields.clave_unidad.value.trim().toUpperCase(),iva:vat.value};
          if(fields.unidad.value.trim())map.unidad=fields.unidad.value.trim();
          save({estado:"aprobada",referencia:fields.referencia.value.trim(),clasificacion:map});
        };
        if(current.estado!=="retirada"){
          const retire=add(box,"details",null,"tax-retire");add(retire,"summary","Retirar clasificación");retire.open=draft?.estado==="retirada";
          add(retire,"p","Al retirar las claves se detiene la generación de facturas de prueba para este artículo hasta que se apruebe otra clasificación.");
          const form=add(retire,"form",null,"invoice-filters");const reason=add(add(form,"label","Referencia del retiro"),"input");
          Object.assign(reason,{id:"tax-retire-reference",required:true,maxLength:120,pattern:".*\\S.*",value:draft?.estado==="retirada"?draft.referencia:""});
          add(form,"button","Confirmar retiro","mesa-button").id="tax-retire-confirm";
          form.onsubmit=e=>{e.preventDefault();if(!busy && form.reportValidity())save({estado:"retirada",referencia:reason.value.trim()});};
        }
      }
      const trail=add(box,"section");trail.id="tax-history";add(trail,"h3","Historial de revisiones");
      if(!current.historial.length){add(trail,"p","Aún no hay revisiones registradas.");return;}
      const list=add(trail,"ol",null,"tax-results");
      function append(entries){
        for(const row of entries){
          const li=add(list,"li");add(li,"strong",states[row.estado]+" · Revisión "+row.revision);
          add(li,"small",row.operador+" · "+date(row.fecha));add(li,"p",row.referencia);
          if(row.clasificacion)add(li,"small",values(row.clasificacion).map(([k,v])=>k+" "+v).join(" · "));
        }
      }
      append(current.historial);let cursor=current.siguiente;
      if(cursor!=null){
        const more=button(trail,"Ver revisiones anteriores",async()=>{
          more.disabled=true;
          try{const page=await read(cursor);if(!ctx.active()||!more.isConnected)return;append(page.historial);cursor=page.siguiente;if(cursor==null)more.remove();}
          catch(err){if(ctx.active())status.textContent=err.message;}finally{more.disabled=false;}
        });
      }
    }
    async function load(message=""){
      try{
        const row=await read();if(!ctx.active())return;
        if(row.articulo!==id)throw Error("La respuesta corresponde a otro producto.");
        current=row;paint();status.textContent=message;
      }catch(error){if(ctx.active()){box.replaceChildren();status.textContent=error.message;button(box,"Volver a consultar",()=>load(message));}}
    }
    async function save(input,recover=false){
      if(busy)return;
      busy=true;const previous=current.revision;
      if(!recover)draft=input;
      for(const control of box.querySelectorAll("button,input,select"))control.disabled=true;
      status.textContent="Guardando la revisión…";
      try{
        if(recover){
          const pending=ctx.pendingWrite();if(pending?.path!==path || pending.body.articulo!==id)throw Error("La operación pendiente cambió. Vuelve a consultar.");
          draft=pending.body;await ctx.write();
        }else await ctx.write(path,{articulo:id,revision:previous,...input});
        draft=null;if(ctx.active())await load("Revisión guardada.");
      }catch(error){
        if(!ctx.active())return;
        if(error.status===409)await load(error.message+" Revisa el historial antes de volver a guardar.");
        else{paint();status.textContent=error.message;}
      }finally{busy=false;}
    }
    status.textContent="Consultando la clasificación…";return load();
  }
  return {render};
})();
