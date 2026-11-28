"use strict";

window.MesaConteo=(()=>{
  const path="inventario/documentos";
  const maxUnits=999999999;
  function fresh(){
    return {stage:"edit",key:crypto.randomUUID(),reference:"",reason:"",lines:[],reads:[]};
  }
  function counted(value){
    return /^\d{1,9}$/.test(String(value))?Number(value):null;
  }
  const hasRevision=line=>Number.isSafeInteger(line.revision_movimientos) && line.revision_movimientos>=0;
  function render(ctx){
    const root=document.createElement("section");
    root.className="mesa-inv mc-count";
    ctx.root.replaceChildren(root);
    if(!["almacen","gerencia"].includes(ctx.member.role) || !ctx.accountScope){
      root.textContent="Se requiere acceso de almacén para registrar un conteo.";return;
    }
    const storageKey="anaquel/conteo/v1/"+[ctx.accountScope,ctx.member.location].map(encodeURIComponent).join("/");
    const alive=()=>ctx.active() && root.isConnected;
    const esc=ctx.esc, num=ctx.num, get=id=>root.querySelector("#"+id);
    const signed=v=>(v>0?"+":"")+num(v);
    let draft,stored,locked=false,reading=false,posting=false,combo=null,message="";
    try{
      stored=localStorage.getItem(storageKey);
      draft=stored?JSON.parse(stored):fresh();
      if(!draft.key || !["edit","review","sent","posted"].includes(draft.stage) || !Array.isArray(draft.lines) || !Array.isArray(draft.reads))throw Error();
    }catch(_){root.textContent="No se pudo abrir el conteo guardado en este navegador.";return;}

    function block(text){
      locked=true; combo?.destroy();combo=null;
      root.innerHTML='<h1>Conteo físico</h1><p role="alert"></p><a class="mesa-button" href="/app/inventario?vista=conteo">Volver a abrir el conteo</a>';
      root.querySelector("p").textContent=text;
    }
    function save(){
      if(locked)return false;
      try{
        if(localStorage.getItem(storageKey)!==stored){block("El conteo cambió en otra pestaña.");return false;}
        const next=JSON.stringify(draft);
        localStorage.setItem(storageKey,next);stored=next;return true;
      }catch(_){block("No se pudo guardar el conteo. Revisa el espacio disponible en este navegador.");return false;}
    }
    function receivedStorage(ev){
      if(ev.key===storageKey && ev.newValue!==stored)block("El conteo cambió en otra pestaña.");
    }
    function focusScanner(ev){
      if(ev.key==="F2" && draft.stage==="edit" && !locked && !document.querySelector("dialog[open]")){
        ev.preventDefault();get("count-scan")?.focus();
      }
    }
    window.addEventListener("storage",receivedStorage);document.addEventListener("keydown",focusScanner);
    new MutationObserver(function(_,observer){
      if(root.isConnected)return;
      window.removeEventListener("storage",receivedStorage);document.removeEventListener("keydown",focusScanner);
      combo?.destroy();observer.disconnect();
    }).observe(ctx.root,{childList:true});
    const header='<a class="mi-link mc-back" href="/app/inventario">← Inventario</a><header class="mi-heading"><div><h1>Conteo físico</h1></div></header>';
    const button=(id,label,primary=false)=>'<button type="button" id="'+id+'" class="mesa-button'+(primary?' primary':'')+'">'+label+'</button>';
    function tell(text){message=text;if(get("count-status"))get("count-status").textContent=text;}
    function valid(){
      return draft.lines.length>0 && !draft.reads.length && draft.reference.trim() && draft.reason.trim() && draft.lines.every(l=>hasRevision(l) && counted(l.actual)!==null);
    }
    function update(){
      const sum=draft.lines.reduce((a,l)=>a+(draft.stage==="edit" && !hasRevision(l)?0:counted(l.actual)??0),0);
      get("count-total").textContent=num(draft.lines.length)+" productos · "+num(sum)+" unidades contadas";
      const review=get("count-review");
      if(review)review.disabled=!valid() || Boolean(get("count-scan")?.value.trim());
    }
    function lineTable(edit){
      if(!draft.lines.length)return '<p>Escanea un ejemplar o busca el producto para empezar.</p>';
      const rows=draft.lines.map((l,i)=>{
        const missing=edit && !hasRevision(l);
        const units=missing?null:counted(l.actual);
        let alert="";
        if(missing){
          alert=counted(l.actual)===null?"Vuelve a contar este producto.":"Se habían contado "+num(counted(l.actual))+" unidades. Vuelve a contar este producto.";
        }else if(l.before!=null){
          alert=l.before===l.expected?"Hubo movimientos y el saldo volvió a "+num(l.expected)+".":"El saldo cambió de "+num(l.before)+" a "+num(l.expected)+".";
          alert+=" Vuelve a contar este producto.";
        }
        return '<tr data-count-book="'+esc(l.id)+'"><th scope="row"><a href="/app/producto?'+new URLSearchParams({id:l.id})+'">'+esc(l.title)+'</a><small>'+esc(l.code)+'</small>'+
          (alert?'<small class="mc-alert">'+esc(alert)+'</small>':'')+'</th>'+
          '<td data-label="En sistema">'+(missing?'—':esc(num(l.expected)))+'</td><td data-label="Contadas">'+
          (missing?'<button type="button" class="mi-link" data-recount aria-label="Volver a contar '+esc(l.title)+'">Volver a contar</button>':edit?'<input data-quantity aria-label="Unidades contadas de '+esc(l.title)+'" type="number" inputmode="numeric" step="1" min="0" max="'+maxUnits+'" value="'+esc(l.actual)+'">':esc(num(units)))+'</td>'+
          '<td data-label="Diferencia" data-delta>'+(units===null?"—":esc(signed(units-l.expected)))+'</td>'+
          (edit?'<td><button type="button" class="mi-link" data-remove="'+i+'" aria-label="Quitar '+esc(l.title)+'">Quitar</button></td>':'')+'</tr>';
      });
      return '<table class="mc-table"><thead><tr><th scope="col">Producto</th><th scope="col">En sistema</th><th scope="col">Contadas</th><th scope="col">Diferencia</th>'+(edit?'<th scope="col"><span class="mc-sr">Acciones</span></th>':'')+'</tr></thead><tbody>'+rows.join("")+'</tbody></table>';
    }
    function drawLines(edit){
      const editing=document.activeElement?.matches("[data-quantity]")?document.activeElement.closest("tr").dataset.countBook:null;
      const host=get("count-lines");host.innerHTML=lineTable(edit);
      if(edit){
        host.querySelectorAll("tbody tr").forEach((tr,i)=>{
          const l=draft.lines[i],input=tr.querySelector("[data-quantity]");
          const recount=tr.querySelector("[data-recount]");
          if(recount)recount.onclick=async()=>{
            recount.disabled=true;
            try{
              const book=await getBaseline(l.id);
              if(!alive() || locked || draft.stage!=="edit" || !draft.lines.includes(l) || hasRevision(l))return;
              setBaseline(l,book);l.actual="";delete l.before;
              if(save()){
                drawLines(true);
                host.querySelector('[data-count-book="'+CSS.escape(l.id)+'"] [data-quantity]')?.focus();
              }
            }catch(error){if(alive() && !locked){tell(error.message);recount.disabled=false;}}
          };
          if(editing===l.id)input?.focus({preventScroll:true});
          if(input)input.oninput=()=>{
            l.actual=input.value;
            if(counted(l.actual)!==null){delete l.before;tr.querySelector(".mc-alert")?.remove();}
            if(!save())return;
            const units=counted(l.actual);
            tr.querySelector("[data-delta]").textContent=units===null?"—":signed(units-l.expected);update();
          };
          tr.querySelector("[data-remove]").onclick=()=>{
            draft.lines.splice(i,1);if(!save())return;drawLines(true);get("count-scan").focus();
          };
        });
      }
      update();
    }
    function drawReads(){
      const host=get("count-reads");
      const waiting=draft.reads.filter(r=>!r.problem).length;
      host.innerHTML=(waiting?'<p role="status">Lecturas pendientes · '+num(waiting)+'</p>':'');
      for(const r of draft.reads.filter(x=>x.problem)){
        const section=document.createElement("section");section.className="mc-issue";
        section.innerHTML='<strong>'+esc(r.label)+'</strong><p>'+esc(r.problem)+'</p>';
        (r.choices||[]).forEach(b=>{
          const pick=document.createElement("button");pick.type="button";pick.className="mesa-button";pick.textContent=b.title+" · "+b.code;
          pick.onclick=()=>{r.id=b.id;delete r.problem;delete r.choices;if(save()){drawReads();processReads();}};section.append(pick);
        });
        for(const [label,operation] of [["Anterior","prev"],["Siguiente","next"],["Reintentar","retry"],["Quitar lectura","remove"]]){
          if(operation==="prev" && !r.offset || operation==="next" && !r.more)continue;
          const b=document.createElement("button");b.type="button";b.className="mi-link";b.textContent=label;
          b.onclick=()=>{
            if(operation==="remove")draft.reads.splice(draft.reads.indexOf(r),1);
            else {delete r.problem;delete r.choices;r.offset=operation==="next"?(r.offset||0)+50:operation==="prev"?Math.max(0,r.offset-50):0;}
            if(save()){drawReads();update();processReads();}
          };section.append(b);
        }
        host.append(section);
      }
    }
    function getBaseline(id){
      return ctx.api("/catalogo/producto?"+new URLSearchParams({id,conteo:"1"}));
    }
    function setBaseline(line,book){
      if(book.id!==line.id || !Number.isSafeInteger(book.physical_quantity) || !hasRevision(book))throw Error("No se pudieron comprobar las existencias. Reintenta la consulta.");
      line.expected=book.physical_quantity;line.revision_movimientos=book.revision_movimientos;
    }
    function applyRead(r,book){
      let line=draft.lines.find(l=>l.id===book.id);
      if(!line){
        if(draft.lines.length>=500)throw Error("Este conteo ya contiene 500 productos.");
        line={id:book.id,title:book.title,code:book.code,actual:"0"};
        setBaseline(line,book);draft.lines.push(line);
      }else if(!hasRevision(line)){
        setBaseline(line,book);line.actual="0";
      }
      const n=counted(line.actual)??0;
      if(n>=maxUnits)throw Error("La cantidad supera el límite por producto.");
      line.actual=String(n+1);delete line.before;
      draft.reads.splice(draft.reads.indexOf(r),1);
      tell(book.title+" · "+num(n+1)+" contadas.");
    }
    async function processReads(){
      if(reading || locked || draft.stage!=="edit")return;
      reading=true;
      try{
        let r;
        while(alive() && !locked && (r=draft.reads.find(x=>!x.problem))){
          try{
            if(r.id){
              const book=await getBaseline(r.id);
              if(!alive() || locked)return;applyRead(r,book);
            }else{
              const result=await ctx.api("/inventario/escanear?"+new URLSearchParams({codigo:r.label,offset:r.offset||0,conteo:"1"}));
              if(!alive() || locked)return;
              if(result.total===1 && result.candidatos.length===1)applyRead(r,result.candidatos[0]);
              else{
                r.choices=result.candidatos.map(b=>({id:b.id,title:b.title,code:b.code}));r.more=result.siguiente;
                r.problem=result.total?"Elige el producto de esta lectura.":"Código sin coincidencias. Quita esta lectura y busca por título o autor.";
              }
            }
          }catch(error){if(!alive() || locked)return;r.problem=error.message || "No se pudo consultar esta lectura.";}
          if(!save())return;drawLines(true);drawReads();
        }
      }finally{reading=false;}
    }
    function enqueue(label,id){
      if(draft.stage!=="edit" || locked || !label.trim())return;
      draft.reads.push({label:label.trim(),id});
      if(!save())return;
      get("count-scan").value="";combo?.close();get("count-scan").focus();drawReads();update();processReads();
    }
    function body(){
      return {kind:"conteo",reference:draft.reference.trim(),reason:draft.reason.trim(),lines:draft.lines.map(l=>({book:l.id,expected:l.expected,revision_movimientos:l.revision_movimientos,quantity:counted(l.actual)}))};
    }
    async function send(){
      if(posting || locked || !alive())return;
      let pending;
      try{pending=ctx.pendingWrite();}catch(_){tell("No se pudo leer la operación pendiente.");return;}
      if(pending && !(draft.stage==="sent" && pending.path===path && pending.operationKey===draft.key && JSON.stringify(pending.body)===JSON.stringify(draft.body))){
        tell("Recupera primero la otra operación pendiente de esta cuenta.");return;
      }
      if(draft.stage==="review"){
        if(!valid())return;
        draft.body=body();draft.stage="sent";if(!save())return;
      }
      if(draft.stage!=="sent")return;
      posting=true;message="Confirmando el conteo…";draw();
      try{
        const receipt=pending?await ctx.write():await ctx.write(path,draft.body,draft.key);
        if(!alive() || locked)return;
        draft.receipt=receipt;draft.stage="posted";delete draft.body;message="";
      }catch(error){
        if(!alive() || locked)return;
        if([400,403,409].includes(error.status)){
          draft.stage="edit";draft.key=crypto.randomUUID();delete draft.body;
          for(const change of error.countChanges||[]){
            const l=draft.lines.find(x=>x.id===change.book);
            if(!l)continue;
            l.before=l.expected;l.expected=change.current;l.revision_movimientos=change.revision_movimientos;l.actual="";
          }
          message=error.countChanges?.length?"Hubo movimientos de inventario. Vuelve a contar los productos señalados.":error.message;
        }else message=error.message || "Recupera el resultado del conteo.";
      }finally{posting=false;}
      if(save())draw();
    }
    function draw(){
      combo?.destroy();combo=null;
      const edit=draft.stage==="edit",review=draft.stage==="review",posted=draft.stage==="posted";
      root.innerHTML=header+(edit?'<form id="count-find" class="mc-scan"><label>Escanear o buscar producto<input id="count-scan" type="search" maxlength="240" autocomplete="off" placeholder="Código, ISBN, título o autor"></label><button class="mesa-button" type="submit">Añadir una unidad</button></form><div id="count-reads"></div>':'')+
        '<section class="mesa-card mc-card"'+(posted?' id="count-posted"':'')+'><h2>'+(edit?"Productos contados":review?"Revisar conteo":posted?"Conteo registrado":"Confirmación pendiente")+'</h2>'+
        (posted?'<p>Referencia <strong>'+esc(draft.reference)+'</strong> · Folio <span>'+esc(draft.receipt.id)+'</span></p>':'')+
        '<p id="count-total"></p><div id="count-lines"></div></section>'+
        (edit?'<div class="mc-meta"><label>Referencia del conteo<input id="count-reference" maxlength="240" required placeholder="Estante, sección o folio"></label><label>Motivo<input id="count-reason" maxlength="240" required></label></div>':
          !posted?'<p>Referencia · <strong>'+esc(draft.reference)+'</strong><br>Motivo · '+esc(draft.reason)+'</p>':'')+
        '<p id="count-status" role="status"></p><div class="mi-actions">'+(edit?button("count-review","Revisar conteo",true):
          review?button("count-confirm","Confirmar conteo",true)+button("count-edit","Seguir contando"):posted?button("count-new","Nuevo conteo"):
          button("count-recover","Recuperar resultado",true))+'</div>'+
        (review?'<p>Al confirmar se actualizarán sólo los productos incluidos.</p>':'');
      get("count-status").textContent=message;
      drawLines(edit);
      if(edit){
        drawReads();
        const scan=get("count-scan");
        combo=MesaAutocompletarProducto.mount(scan,{buscar:(q,signal)=>ctx.api("/catalogo/sugerencias?"+new URLSearchParams({q}),{signal}),
          activo:()=>alive() && draft.stage==="edit" && !locked,elegir:b=>enqueue(b.title,b.id)});
        scan.addEventListener("input",update);
        get("count-find").onsubmit=ev=>{ev.preventDefault();enqueue(scan.value);};
        for(const [id,field] of [["count-reference","reference"],["count-reason","reason"]]){
          const input=get(id);input.value=draft[field];input.oninput=()=>{draft[field]=input.value;if(save())update();};
        }
        get("count-review").onclick=()=>{if(!valid())return;draft.stage="review";message="";if(save()){draw();get("count-confirm").focus();}};
        scan.focus();processReads();
      }else if(review){
        get("count-confirm").onclick=send;
        get("count-edit").onclick=()=>{draft.stage="edit";message="";if(save())draw();};
      }else if(posted){
        get("count-new").onclick=()=>{draft=fresh();message="";if(save())draw();};
      }else{
        get("count-recover").hidden=posting;get("count-recover").onclick=send;
      }
    }
    if(draft.stage==="review" && draft.lines.some(l=>!hasRevision(l))){
      draft.stage="edit";
      if(!save())return;
    }
    draw();
  }
  return {render};
})();
