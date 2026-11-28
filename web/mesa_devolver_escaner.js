"use strict";

window.MesaDevolverEscaner=(()=>{
  const action="inventario/devoluciones/escanear",size=50;
  const num=new Intl.NumberFormat("es-MX");
  function qty(value){return /^\d{1,4}$/.test(String(value)) && Number(value)>0?Number(value):null;}
  function empty(){return {id:crypto.randomUUID(),sequence:0,supplier:"",reference:"",lines:[],issues:[],stage:"draft"};}
  function returnable(book){return Number(book.unidades_devolvibles??book.quantity??0);}
  function shortBook(b){
    return {id:b.id,title:b.title,code:b.code,isbn:b.isbn,physical_quantity:b.physical_quantity,quantity:b.quantity,unidades_devolvibles:b.unidades_devolvibles};
  }
  function render(ctx){
    const e=ctx.esc,root=document.createElement("section");root.className="sr-workspace";ctx.root.replaceChildren(root);
    if(!["gerencia","almacen"].includes(ctx.member.role)){root.textContent="Se requiere acceso de inventario para devolver mercancía.";return;}
    if(!ctx.accountScope){root.innerHTML='<p role="alert">No se pudo identificar el puesto para recuperar su borrador.</p>';return;}
    const accountKey="anaquel/devolucion-por-escaneo/v1/"+[ctx.accountScope,ctx.member.location].map(encodeURIComponent).join("/");
    const live=()=>root.isConnected && ctx.active(),q=k=>root.querySelector('[data-sr="'+k+'"]');
    let draft,stored,busy=false,conflict=false,queue=Promise.resolve(),status="";
    let tickets=new Map(),activeView="edit",linesSignature="";
    try{
      stored=localStorage.getItem(accountKey);draft=stored?JSON.parse(stored):empty();
      if(!draft.id || !Array.isArray(draft.lines) || !Array.isArray(draft.issues))throw Error();
    }catch(_){root.innerHTML='<p role="alert">No se pudo abrir el borrador guardado para esta cuenta.</p><a href="/app/inventario">Volver a Inventario</a>';return;}
    function external(){
      conflict=true;root.innerHTML='<h1>Devolución por escáner</h1><p role="alert">El borrador cambió en otra pestaña. Carga la versión más reciente para continuar.</p><button type="button" class="mesa-button">Recargar borrador</button>';
      root.querySelector("button").onclick=()=>ctx.go("inventario",{vista:"devolver"});
    }
    function save(){
      if(conflict)return false;
      try{
        if(localStorage.getItem(accountKey)!==stored){external();return false;}
        const next=JSON.stringify(draft);localStorage.setItem(accountKey,next);stored=next;return true;
      }catch(_){conflict=true;root.innerHTML='<p role="alert">No se pudo guardar el borrador en este navegador. Revisa el almacenamiento disponible y vuelve a abrir la devolución.</p><a href="/app/inventario">Volver a Inventario</a>';return false;}
    }
    const storageEvent=ev=>{if(!live()){window.removeEventListener("storage",storageEvent);return;}if(ev.key===accountKey && ev.newValue!==stored)external();};
    window.addEventListener("storage",storageEvent);
    function focusScanner(ev){
      if(ev.key!=="F2" || activeView!=="edit" || !live() || conflict || document.querySelector("dialog[open]"))return;
      ev.preventDefault();q("input").focus();
    }
    document.addEventListener("keydown",focusScanner);
    new MutationObserver(function(_,observer){if(!root.isConnected){window.removeEventListener("storage",storageEvent);document.removeEventListener("keydown",focusScanner);observer.disconnect();}}).observe(ctx.root,{childList:true});
    const heading='<a class="sr-back" href="/app/inventario">← Inventario</a><header><h1>Devolución por escáner</h1></header>';
    function warning(line){
      const value=qty(line.quantity),stock=returnable(line.book);
      if(!value)return "Indica entre 1 y 9,999 unidades.";
      if(value>stock)return "Sólo "+num.format(Math.max(0,stock))+" unidades pueden devolverse.";
      return "";
    }
    function totals(){return draft.lines.reduce((n,l)=>n+(qty(l.quantity)||0),0);}
    function btn(label,key,primary=false){return '<button type="button" class="mesa-button'+(primary?" primary":"")+'" data-sr="'+key+'">'+label+'</button>';}
    function say(message){status=message;if(q("status"))q("status").textContent=message;}
    function suggestReturn(input,select){
      return window.MesaAutocompletarProducto?.mount(input,{
        buscar:(term,signal)=>ctx.api("/catalogo/sugerencias?"+new URLSearchParams({q:term,alcance:"local"}),{signal}),
        activo:()=>live() && input.isConnected && !busy && !conflict,
        elegir:select
      });
    }
    function drawIssues(){
      const host=q("issues");if(!host)return;
      const active=document.activeElement?.closest("[data-scan-fix]"),old=active?.value,seq=active?.closest("[data-ticket]")?.dataset.ticket;
      const attention=draft.issues.filter(item=>tickets.has(item.seq));
      host.hidden=!attention.length;
      host.innerHTML=attention.length?'<h2>Lecturas por revisar</h2>'+attention.map(i=>{
        const t=tickets.get(i.seq),id=e(i.seq);
        return '<section class="sr-issue" data-ticket="'+id+'"><h3>'+e(i.code)+'</h3><p>'+e(t.message)+'</p>'+
          (t.candidates||[]).map((b,j)=>'<button type="button" data-choose="'+j+'" class="sr-choice"><strong>'+e(b.title)+'</strong><small>'+e([b.code,b.isbn,num.format(returnable(b))+" para devolver"].filter(Boolean).join(" · "))+'</small></button>').join("")+
          ((t.offset || t.more)?'<div class="sr-actions">'+(t.offset?'<button type="button" class="mesa-button" data-page="-1">Anterior</button>':'')+(t.more?'<button type="button" class="mesa-button" data-page="1">Siguiente</button>':'')+'</div>':'')+
          '<form data-correct class="sr-correction"><label>Título o código corregido<input maxlength="240" autocomplete="off" data-scan-fix></label><button type="submit" class="mesa-button">Revisar código</button></form>'+
          '<div class="sr-actions"><button type="button" class="sr-link" data-retry>Reintentar lectura</button><button type="button" class="sr-link" data-discard>Descartar esta lectura</button></div></section>';
      }).join(""):"";
      for(const el of host.querySelectorAll("[data-ticket]")){
        const issue=draft.issues.find(i=>i.seq===Number(el.dataset.ticket)),t=tickets.get(issue.seq);
        el.querySelectorAll("[data-choose]").forEach(b=>b.onclick=()=>accept(issue,t.candidates[Number(b.dataset.choose)]));
        el.querySelectorAll("[data-page]").forEach(b=>b.onclick=()=>enqueueLookup(issue,t.offset+Number(b.dataset.page)*size));
        el.querySelector("[data-discard]").onclick=()=>{removeIssue(issue);if(save()){say("Lectura descartada.");update();q("input").focus();}};
        el.querySelector("[data-retry]").onclick=()=>{issue.review=false;if(save())enqueueLookup(issue);};
        const input=el.querySelector("[data-scan-fix]");
        function correct(code,selectedId){
          if(!code){input.focus();return;}
          issue.code=code;issue.review=false;delete issue.elegido;
          if(selectedId)issue.elegido=selectedId;
          if(save())enqueueLookup(issue);
        }
        const suggestions=suggestReturn(input,book=>correct(book.code,book.id));
        el.querySelector("form").onsubmit=ev=>{ev.preventDefault();suggestions?.close();correct(input.value.trim());};
        if(seq===el.dataset.ticket){const input=el.querySelector("[data-scan-fix]");input.value=old;input.focus({preventScroll:true});}
      }
    }
    function drawLines(){
      const host=q("lines");if(!host)return;
      const snapshot=JSON.stringify(draft.lines);
      if(snapshot===linesSignature)return;linesSignature=snapshot;
      const current=document.activeElement?.closest("[data-quantity]"),focusId=current?.closest("[data-book]")?.dataset.book;
      host.innerHTML=draft.lines.length?draft.lines.map(line=>{
        const b=line.book,msg=warning(line);
        return '<article class="sr-line" data-book="'+e(b.id)+'"><div><h3>'+e(b.title)+'</h3><small>'+e([b.code,b.isbn].filter(Boolean).join(" · "))+'</small><p>'+num.format(returnable(b))+' para devolver · '+num.format(b.physical_quantity)+' en tienda</p></div>'+
          '<div><label>Unidades<input type="number" min="1" max="9999" step="1" inputmode="numeric" value="'+e(line.quantity)+'" data-quantity aria-label="Unidades de '+e(b.title)+'"></label><button type="button" class="sr-link" data-remove>Quitar</button></div>'+
          '<p data-line-error class="sr-error">'+e(msg)+'</p></article>';
      }).join(""):'<p>Escanea el primer producto para iniciar la lista.</p>';
      host.querySelectorAll("[data-book]").forEach((el,index)=>{
        const line=draft.lines[index],input=el.querySelector("[data-quantity]");
        input.oninput=()=>{line.quantity=input.value;if(save()){linesSignature=JSON.stringify(draft.lines);el.querySelector("[data-line-error]").textContent=warning(line);updateCount();}};
        el.querySelector("[data-remove]").onclick=()=>{draft.lines.splice(index,1);if(save()){say("Producto retirado de la lista.");update();q("input").focus();}};
        if(focusId===el.dataset.book)input.focus({preventScroll:true});
      });
    }
    function updateCount(){
      q("count").textContent=num.format(draft.lines.length)+" productos · "+num.format(totals())+" unidades";
      const working=draft.issues.filter(i=>!tickets.has(i.seq)).length;
      q("review").disabled=working>0;
      q("pending").textContent=working?"Consultando "+num.format(working)+(working===1?" lectura…":" lecturas…"):"";
    }
    function update(){
      if(!live()||conflict||activeView!=="edit")return;
      drawLines();drawIssues();updateCount();
    }
    function removeIssue(issue){draft.issues=draft.issues.filter(i=>i.seq!==issue.seq);tickets.delete(issue.seq);}
    function accept(issue,book){
      if(conflict||!live()||!draft.issues.includes(issue))return;
      const existing=draft.lines.find(line=>line.book.id===book.id),value=existing?qty(existing.quantity):0;
      const next=(value||0)+1,max=returnable(book);
      if((existing && !value) || next>max || next>9999 || (!existing && draft.lines.length>=500)){
        if(existing)existing.book=shortBook(book);
        const msg=existing && !value?"Corrige la cantidad de este producto antes de sumar otra unidad.":(!existing && draft.lines.length>=500?"La lista tiene el máximo de 500 productos.":"Lectura sin añadir. Hay "+num.format(Math.max(0,max))+" para devolver y "+num.format(value||0)+" en la lista.");
        issue.review=true;tickets.set(issue.seq,{message:msg,candidates:[]});if(save()){say(msg);update();}return;
      }
      if(existing){existing.quantity=String(next);existing.book=shortBook(book);existing.first=Math.min(existing.first,issue.seq);}
      else draft.lines.push({first:issue.seq,book:shortBook(book),quantity:"1"});
      draft.lines.sort((a,b)=>a.first-b.first);removeIssue(issue);
      if(save()){say(book.title+" · "+num.format(next)+" en la lista.");update();}
    }
    function enqueueLookup(issue,offset=0){
      if(conflict || !live())return;tickets.delete(issue.seq);update();
      queue=queue.then(async()=>{
        if(!live() || conflict || !draft.issues.includes(issue))return;
        try{
          const r=await ctx.api("/inventario/escanear?"+new URLSearchParams({codigo:issue.code,offset}));
          if(!live()||conflict||!draft.issues.includes(issue))return;
          const picked=issue.elegido && r.candidatos.find(candidate=>candidate.id===issue.elegido);
          if(picked && !issue.review){accept(issue,picked);return;}
          const single=r.candidatos.length===1 && !r.siguiente && !offset && Number(r.total??1)===1;
          if(single && !issue.review && !issue.elegido){accept(issue,r.candidatos[0]);return;}
          issue.review=true;
          tickets.set(issue.seq,{message:single?"Confirma el producto de esta lectura pendiente.":r.candidatos.length?"El código corresponde a más de un producto. Elige la edición.":"Código sin coincidencias. Revísalo o descarta esta lectura.",
            candidates:r.candidatos,more:r.siguiente,offset});if(save())update();
        }catch(err){if(live()&&!conflict){issue.review=true;tickets.set(issue.seq,{message:err.message,candidates:[]});if(save())update();}}
      });
    }
    function edit(){
      activeView="edit";linesSignature="";root.innerHTML=heading+'<div class="sr-grid"><section class="mesa-card"><h2>Escanear productos</h2><form data-sr="scan" class="sr-scan"><label>Título, autor, código o ISBN<input data-sr="input" type="text" inputmode="text" autocomplete="off" maxlength="240" aria-keyshortcuts="F2" aria-describedby="sr-scan-tip"></label><button class="mesa-button" type="submit">Añadir lectura</button></form><small id="sr-scan-tip">Cada lectura suma una unidad. F2 vuelve al escáner.</small><p role="status" data-sr="status"></p><p data-sr="pending" role="status"></p></section>'+
        '<section class="mesa-card"><h2>Documento del proveedor</h2><div class="sr-fields"><label>Proveedor<input data-sr="supplier" maxlength="240"></label><label>Referencia del proveedor (opcional)<input data-sr="reference" maxlength="240"></label></div></section></div>'+
        '<section class="mesa-card sr-issues" data-sr="issues" hidden></section><section class="mesa-card"><h2>Lista de devolución</h2><p data-sr="count"></p><div data-sr="lines"></div>'+btn("Revisar devolución","review",true)+'<p data-sr="validation" role="alert"></p></section>';
      q("supplier").value=draft.supplier;q("reference").value=draft.reference;
      for(const key of ["supplier","reference"])q(key).oninput=()=>{draft[key]=q(key).value;save();};
      const input=q("input");
      function enqueueCode(code,selectedId){
        if(!code || busy || conflict || !live())return;
        input.value="";input.focus();
        const issue={seq:++draft.sequence,code};
        if(selectedId)issue.elegido=selectedId;
        draft.issues.push(issue);
        if(save())enqueueLookup(issue);
      }
      const suggestions=suggestReturn(input,book=>enqueueCode(book.code,book.id));
      q("scan").onsubmit=ev=>{ev.preventDefault();suggestions?.close();enqueueCode(input.value.trim());};
      q("review").onclick=()=>{
        if(q("input").value.trim()){
          q("scan").requestSubmit();
          say("Revisa la última lectura antes de continuar.");
          return;
        }
        const invalid=draft.lines.find(warning);let message="";
        if(draft.issues.length)message="Resuelve o descarta todas las lecturas pendientes.";
        else if(!draft.lines.length)message="Añade al menos un producto.";
        else if(invalid)message=warning(invalid);
        else if(!draft.supplier.trim())message="Indica el proveedor de esta devolución."
        if(message){q("validation").textContent=message;
          if(draft.issues.length){q("issues").scrollIntoView({block:"nearest"});q("issues").querySelector("input,button")?.focus();}
          else if(invalid){const row=[...q("lines").children].find(x=>x.dataset.book===invalid.book.id);row?.querySelector("input")?.focus();}
          else q(draft.lines.length?"supplier":"input").focus();
          return;
        }
        review(false);
      };
      q("status").textContent=status;update();q("input").focus();
    }
    function linesSummary(items,confirmed=false){
      return '<ul class="sr-summary">'+items.map(item=>{
        const title=e(item.title||item.code||item.id);
        const product=confirmed?'<a href="/app/producto?'+e(new URLSearchParams({id:item.id}).toString())+'">'+title+'</a>':title;
        let balance="";
        if(confirmed && Number.isInteger(item.existencia_al_confirmar)){
          balance='<small>En tienda al confirmar: '+num.format(item.existencia_al_confirmar)+'</small>';
        }else if(!confirmed && Number.isInteger(item.physical_quantity)){
          balance='<small>En tienda: '+num.format(item.physical_quantity)+' · Quedarían '+num.format(item.physical_quantity-item.cantidad)+'</small>';
        }
        return '<li><span>'+product+'<small>'+e(item.code||"")+'</small>'+balance+'</span><strong>'+num.format(item.cantidad)+(confirmed?' dev.':'')+'</strong></li>';
      }).join("")+'</ul>';
    }
    function posted(){
      activeView="posted";const doc=draft.result;
      root.innerHTML=heading+'<section class="mesa-card"><h2 data-sr="posted" tabindex="-1">Devolución registrada</h2><p><strong>'+e(doc.proveedor)+'</strong> · '+e(doc.referencia)+'</p><p>Folio de inventario <strong>'+e(doc.id)+'</strong></p><p>'+num.format(doc.unidades)+' unidades devueltas</p>'+linesSummary(doc.articulos||[],true)+btn("Nueva devolución","new")+'</section>';
      MesaComprobanteDevolucion.mount(q("posted").parentElement,ctx,doc.id);
      q("new").onclick=()=>{draft=empty();tickets.clear();status="";if(save())edit();};q("posted").focus({preventScroll:true});
    }
    function review(recovery){
      activeView="review";const items=draft.lines.map(l=>({...l.book,cantidad:Number(l.quantity)}));
      root.innerHTML=heading+'<section class="mesa-card"><h2 data-sr="title" tabindex="-1">'+(recovery?"Recuperar devolución":"Confirmar devolución")+'</h2><p><strong>'+e(draft.supplier.trim())+'</strong> · '+e(draft.reference.trim()||"Se asignará un folio al confirmar")+'</p><p>'+
        (recovery?"Consulta el resultado de esta misma devolución.":"Se descontarán "+num.format(totals())+" unidades del inventario en un solo documento.")+'</p>'+linesSummary(items)+'<div class="sr-actions">'+btn(recovery?"Recuperar devolución":"Confirmar y descontar","post",true)+(recovery?"":btn("Editar lista","edit"))+'</div><p role="status" data-sr="post-status"></p></section>';
      q("title").focus();if(q("edit"))q("edit").onclick=edit;
      q("post").onclick=async()=>{
        if(busy||conflict)return;
        const pending=ctx.pendingWrite?.();
        if(pending && (pending.path!==action || pending.body?.borrador!==draft.id)){q("post-status").textContent="Recupera primero la otra operación pendiente de esta cuenta.";return;}
        busy=true;draft.stage="sent";if(!save()){busy=false;return;}
        const btn=q("post");btn.disabled=true;if(q("edit"))q("edit").disabled=true;q("post-status").textContent="Consultando y registrando la devolución…";
        const payload={borrador:draft.id,proveedor:draft.supplier.trim(),referencia:draft.reference.trim(),lines:draft.lines.map(l=>({book:l.book.id,quantity:Number(l.quantity)}))};
        try{
          const doc=pending?await ctx.write():await ctx.write(action,payload);
          if(!doc?.id)throw Error("No se pudo comprobar el folio. Recupera la misma devolución.");
          draft.result=doc;draft.stage="posted";
          if(save() && live())posted();
        }catch(err){
          if(!live()||conflict)return;
          const rejected=!!err.status && [400,403,409].includes(err.status);
          if(rejected){draft.stage="draft";if(!save())return;edit();say(err.message);}
          else{review(true);q("post-status").textContent=err.message;}
        }finally{busy=false;}
      };
    }
    if(!stored && !save())return;
    if(draft.stage==="posted" && draft.result)posted();
    else if(draft.stage==="sent")review(true);
    else{edit();for(const item of draft.issues)enqueueLookup(item);}
  }
  return {render};
})();
