"use strict";
window.MesaComprobanteDevolucion=(()=>{
  const when=new Intl.DateTimeFormat("es-MX",{dateStyle:"long",timeStyle:"short",timeZone:"America/Mexico_City"});
  const compare=new Intl.Collator("es-MX",{numeric:true,sensitivity:"base"}).compare;
  function sortedParts(lines){
    const source=p=>p.referencia_origen||p.documento_origen||"";
    const line=p=>p.linea_origen>0?p.linea_origen:!source(p)&&p.linea_archivo>0?p.linea_archivo:Number.MAX_SAFE_INTEGER;
    return [...lines].sort((a,b)=>
      Number(!source(a))-Number(!source(b)) || compare(source(a),source(b)) ||
      line(a)-line(b) || compare(a.titulo||"",b.titulo||"") || compare(a.codigo||"",b.codigo||"") ||
      compare(a.articulo||"",b.articulo||"") || compare(a.documento_origen||"",b.documento_origen||"") ||
      compare(a.lote||"",b.lote||""));
  }
  function element(tag,text,cls){
    const item=document.createElement(tag);
    if(text!=null)item.textContent=text;
    if(cls)item.className=cls;
    return item;
  }
  function control(label,cls){
    const button=element("button",label,cls);button.type="button";return button;
  }
  function documentView(doc,id){
    if(doc.documento!==id || !Array.isArray(doc.partidas) || !doc.partidas.length ||
      !doc.partidas.every(p=>Number.isSafeInteger(p.cantidad)&&p.cantidad>0) ||
      doc.partidas.reduce((sum,p)=>sum+p.cantidad,0)!==doc.unidades){
      throw Error("No se pudo verificar el total de unidades del comprobante.");
    }
    const paper=element("article",null,"dispatch-document");
    paper.append(element("p","Anaquel","dispatch-brand"),element("h2","Devolución al proveedor"));
    const facts=element("dl");
    for(const [label,value] of [["Proveedor",doc.proveedor||"Sin proveedor registrado"],["Fecha de registro",when.format(new Date(doc.fecha))],["Folio",doc.documento]]){
      const item=element("div");item.append(element("dt",label),element("dd",value));facts.append(item);
    }
    paper.append(facts);
    const table=element("table"),thead=table.createTHead(),ref=element("th","Referencia de devolución · "+(doc.referencia||doc.documento),"dispatch-table-ref");
    ref.colSpan=3;thead.insertRow().append(ref);
    const head=thead.insertRow(),body=table.createTBody();
    const receipts=new Map();
    for(const p of doc.partidas){
      if(!p.referencia_origen||!p.documento_origen)continue;
      if(!receipts.has(p.referencia_origen))receipts.set(p.referencia_origen,new Set());
      receipts.get(p.referencia_origen).add(p.documento_origen);
    }
    for(const caption of ["Producto","Remisión de origen","Unidades"]){
      const h=element("th",caption);h.scope="col";head.append(h);
    }
    for(const p of sortedParts(doc.partidas)){
      const row=body.insertRow(),product=row.insertCell(),source=row.insertCell();
      product.append(element("strong",p.titulo||p.codigo||p.isbn||"Producto"));
      if(p.codigo)product.append(element("small","Código "+p.codigo));
      if(p.isbn&&p.isbn!==p.codigo)product.append(element("small","ISBN "+p.isbn));
      if(!p.codigo&&!p.isbn&&p.articulo)product.append(element("small","Artículo "+p.articulo));
      if(p.linea_archivo>0)product.append(element("small","Renglón "+p.linea_archivo+" del archivo de devolución"));
      source.append(element("span",p.referencia_origen||p.documento_origen||"Sin remisión vinculada"));
      if(receipts.get(p.referencia_origen)?.size>1 && p.documento_origen)source.append(element("small","Folio de recepción "+p.documento_origen));
      if(p.linea_origen>0)source.append(element("small","Renglón "+p.linea_origen));
      if(p.modalidad==="consignacion"||p.modalidad==="en_firme")source.append(element("small",p.modalidad==="consignacion"?"Consignación":"En firme"));
      if(p.lote)source.append(element("small","Lote "+p.lote));
      row.insertCell().textContent=String(p.cantidad);
    }
    const end=element("section",null,"dispatch-signoff");
    const total=element("p","Total de unidades · "+doc.unidades);
    total.append(element("small","Referencia · "+(doc.referencia||doc.documento)));end.append(total);
    if(doc.partidas.some(p=>p.datos_articulo==="catalogo_actual"))end.append(element("small","La identificación de productos sin ficha guardada en la devolución procede del catálogo actual."));
    const signatures=element("div");
    for(const label of ["Entregó","Recibió"])signatures.append(element("span",label+" · Nombre y firma"));
    end.append(signatures);
    // Keep the acknowledgement with the last product on a multipage dispatch.
    const tail=table.createTBody();tail.className="dispatch-last-lines";
    tail.append(body.lastElementChild);
    const acknowledgement=tail.insertRow().insertCell();acknowledgement.colSpan=3;
    acknowledgement.className="dispatch-ack";acknowledgement.append(end);
    paper.append(table);
    return paper;
  }
  function mount(host,ctx,id){
    if(!id||!["gerencia","almacen","contabilidad"].includes(ctx.member.role))return;
    const trigger=control("Imprimir comprobante de devolución","mesa-button");
    trigger.dataset.supplierDispatch=id;host.append(trigger);
    trigger.onclick=()=>{
      const dialog=element("dialog",null,"supplier-dispatch-preview"),heading=element("h2","Comprobante de devolución");
      dialog.setAttribute("aria-label",heading.textContent);
      const actions=element("div",null,"dispatch-actions"),close=control("Cerrar","mesa-button"),print=control("Imprimir","mesa-button primary");
      close.dataset.dispatchClose="";print.dataset.dispatchPrint="";print.disabled=true;
      const notice=element("p");notice.setAttribute("role","status");
      const content=element("div");
      actions.append(print,close);dialog.append(heading,actions,notice,content);
      document.body.append(dialog);
      let paper,request;
      function active(){return ctx.active()&&trigger.isConnected&&dialog.open;}
      function clean(){
        watcher.disconnect();request?.abort();paper?.remove();dialog.remove();
        if(ctx.active()&&trigger.isConnected)trigger.focus({preventScroll:true});
      }
      const watcher=new MutationObserver(()=>{if(!active())dialog.close();});
      watcher.observe(ctx.root,{childList:true,subtree:true});
      close.onclick=()=>dialog.close();
      dialog.addEventListener("close",clean,{once:true});
      dialog.showModal();close.focus();
      async function load(){
        request=new AbortController();
        content.replaceChildren();notice.textContent="Consultando devolución…";print.disabled=true;
        try{
          const doc=await ctx.api("/proveedores/devoluciones/"+encodeURIComponent(id)+"/comprobante",{signal:request.signal});
          if(!active())return;
          const view=documentView(doc,id);content.append(view);
          paper=view.cloneNode(true);paper.dataset.dispatchPaper="";document.body.append(paper);
          notice.textContent="";print.disabled=false;print.focus({preventScroll:true});
        }catch(err){
          if(!active())return;
          notice.textContent=err.message||"No se pudo consultar la devolución.";
          const retry=control("Volver a consultar","mesa-button");retry.onclick=load;content.append(retry);
        }
      }
      print.onclick=()=>{if(active()&&paper)window.print();};
      load();
    };
  }
  return {mount};
})();
