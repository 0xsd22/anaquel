"use strict";
window.MesaReposicion={
  async render(ctx){
    const {root,esc:e,num}=ctx,selected=new Map();
    const previous=new URLSearchParams(ctx.params);previous.delete("vista");previous.delete("offset_reposicion");
    const facets=["area","distribuidor","categoria","subcategoria","titulo","autor","editorial"];
    const basketKey=ctx.accountScope ? ctx.accountScope+"/reposicion/"+ctx.member.location : null;
    if(basketKey){
      try{
        const saved=JSON.parse(sessionStorage.getItem(basketKey)||"[]");
        for(const row of saved.slice(0,200)){
          if(typeof row?.book?.id==="string" && typeof row.book.title==="string" && Number.isInteger(row.book.suggested)){
            selected.set(row.book.id,row);
          }
        }
      }catch{}
    }
    root.innerHTML='<header class="mesa-hero"><div><button class="rs-back" type="button">Volver a Inventario</button><h1>Reposición</h1></div></header>'+
      '<section class="mesa-card rs-filters" aria-label="Filtrar sugerencias"><div class="rs-facets"></div>'+
      '<div class="rs-scope"></div><details class="rs-exact"><summary>Elegir un producto exacto</summary><form class="rs-search"><label for="rs-product-query">Buscar en el catálogo</label><input id="rs-product-query" type="search" maxlength="240" placeholder="Título, autor, ISBN o código"><button class="mesa-button">Buscar</button></form><p class="rs-lookup-status" role="status"></p><div class="rs-options"></div></details></section>'+
      '<div class="rs-layout"><section class="mesa-card"><h2>Compra sugerida para 14 días</h2><div class="rs-status" role="status"></div><div class="rs-books"></div><div class="rs-pages"><button class="mesa-button rs-prev">Anterior</button><button class="mesa-button rs-next">Siguiente</button></div></section>'+
      '<aside class="mesa-card rs-draft"><h2>Borrador de compra</h2><p class="rs-count"></p><div class="rs-lines"></div><p class="rs-message" role="status"></p><button class="mesa-button primary rs-save" disabled>Crear borrador para revisión</button></aside></div>';
    const el=s=>root.querySelector(".rs-"+s);
    let page=Number(ctx.params.get("offset_reposicion")||0),rows=[],version=0,saving=false,lookupVersion=0;
    if(!Number.isSafeInteger(page)||page<0||page>2147483647)page=0;
    let exact=ctx.params.get("articulo")||"",exactName="",term=ctx.params.get("q")||"";
    const filters=MesaFiltrosLibros.mount(el("facets"),{api:ctx.api,params:ctx.params,active:ctx.active,
      context:()=>({alcance:"local",...(exact?{articulo:exact}:{})}),change:()=>{resetLookup();load(0);}});
    const advanced=el("facets").querySelector("details");
    advanced.open=true;advanced.querySelector("summary").textContent="Filtrar sugerencias";
    const grid=advanced.querySelector(".bf-inputs");
    for(const field of ["area","subcategoria","distribuidor","categoria","titulo","autor","editorial"]){
      grid.append(advanced.querySelector('[data-book-filter="'+field+'"]').closest(".bf-field"));
    }
    function criteria(){
      const p=filters.values();if(exact)p.articulo=exact;if(term)p.q=term;return p;
    }
    el("back").onclick=()=>{
      const p=new URLSearchParams(previous);
      for(const k of [...facets,"articulo","q"])p.delete(k);
      for(const [k,v] of Object.entries(criteria()))p.set(k,v);
      ctx.go("inventario",p);
    };
    function rememberPage(offset){
      const url=new URL(location.href);
      for(const k of [...facets,"articulo","q","offset_reposicion"])url.searchParams.delete(k);
      const active=criteria();
      for(const k of [...facets,"articulo","q"])if(active[k])url.searchParams.set(k,active[k]);
      if(offset)url.searchParams.set("offset_reposicion",offset);
      history.replaceState(history.state,"",url);
    }
    function keepBasket(){
      if(!basketKey)return;
      if(selected.size)sessionStorage.setItem(basketKey,JSON.stringify([...selected.values()]));
      else sessionStorage.removeItem(basketKey);
    }
    function draftCount(){
      let units=0,valid=true;
      for(const row of selected.values()){
        if(!Number.isInteger(row.qty)||row.qty<1||row.qty>9999)valid=false;
        else units+=row.qty;
      }
      el("count").textContent=selected.size?num(selected.size)+" productos · "+num(units)+" unidades":"Seleccione los productos que quiere pedir.";
      el("save").disabled=saving||!valid||selected.size===0;
    }
    function drawDraft(){
      el("lines").innerHTML=[...selected].map(([id,{book,qty}])=>'<div class="rs-line"><label>'+e(book.title)+'<input type="number" min="1" max="9999" step="1" value="'+e(Number.isInteger(qty)?qty:"")+'" data-qty="'+e(id)+'" aria-label="Unidades de '+e(book.title)+'"></label><button type="button" data-remove="'+e(id)+'" aria-label="Quitar '+e(book.title)+'">Quitar</button></div>').join("");
      el("lines").querySelectorAll("[data-qty]").forEach(input=>input.oninput=()=>{selected.get(input.dataset.qty).qty=input.valueAsNumber;keepBasket();draftCount();});
      el("lines").querySelectorAll("[data-remove]").forEach(button=>button.onclick=()=>{selected.delete(button.dataset.remove);keepBasket();drawDraft();drawRows();});
      draftCount();
    }
    let autocomplete;
    function resetLookup(){
      autocomplete?.close();
      ++lookupVersion;el("options").replaceChildren();el("lookup-status").textContent="";
    }
    function drawScope(){
      el("scope").replaceChildren();
      for(const [label,clear] of [
        [exact && "Producto exacto · "+(exactName||exact),()=>{exact="";exactName="";}],
        [term && "Búsqueda de inventario · "+term,()=>{term="";}]
      ]){
        if(!label)continue;
        const b=document.createElement("button");b.type="button";b.className="bf-chip";b.textContent=label+" ×";b.setAttribute("aria-label","Quitar "+label);
        b.onclick=()=>{clear();resetLookup();drawScope();load(0);};el("scope").append(b);
      }
    }
    const query=root.querySelector("#rs-product-query");query.value=term;
    function lookupBooks(text,signal){
      const scope={...filters.values()};delete scope.titulo;
      return ctx.api("/catalogo/sugerencias?"+new URLSearchParams({...scope,q:text,alcance:"local"}),{signal});
    }
    function chooseBook(b){
      exact=b.id;exactName=b.title+" · "+b.code;term="";resetLookup();drawScope();el("exact").open=false;
      if(filters.values().titulo)filters.apply({titulo:""});else load(0);
      el("scope").querySelector("button")?.focus();
    }
    query.oninput=resetLookup;
    autocomplete=MesaAutocompletarProducto.mount(query,{activo:ctx.active,buscar:lookupBooks,elegir:chooseBook});
    el("search").onsubmit=async event=>{
      event.preventDefault();resetLookup();const task=lookupVersion,text=query.value.trim();
      if(text.length<2){el("lookup-status").textContent="Escriba al menos dos caracteres.";query.focus();return;}
      el("lookup-status").textContent="Buscando productos…";
      try{
        const books=await lookupBooks(text);
        if(!ctx.active()||task!==lookupVersion)return;
        el("lookup-status").textContent=books.length?"Elija el producto por su código.":"No hay coincidencias en el catálogo con estos filtros.";
        for(const b of books){
          const option=document.createElement("button");option.type="button";option.className="mesa-button";
          option.textContent=[b.title,b.author,b.code,b.isbn].filter(Boolean).join(" · ");option.dataset.pick=b.id;
          option.onclick=()=>chooseBook(b);
          el("options").append(option);
        }
      }catch(err){if(ctx.active()&&task===lookupVersion)el("lookup-status").textContent=err.message;}
    };
    function drawRows(){
      el("books").innerHTML=rows.map((b,i)=>{
        const info=b.quantity<0?'<p class="rs-negative">El saldo físico es negativo. La sugerencia cuenta 0 unidades en tienda. Revise el saldo en la ficha del producto.</p>':"";
        const link="/app/producto?"+new URLSearchParams({id:b.id});
        return '<article class="rs-row"><div><h3><a href="'+e(link)+'">'+e(b.title)+'</a></h3><small>Código '+e(b.code)+'</small><p>'+num(b.sold)+' vendidos en 30 días (netos) · '+num(b.quantity)+' en tienda · '+num(b.held)+' apartados · '+num(b.ordered)+' en pedido</p>'+info+'</div><button type="button" class="mesa-button" data-add="'+i+'" aria-pressed="'+selected.has(b.id)+'">'+(selected.has(b.id)?"Quitar":("Añadir "+num(b.suggested)))+'</button></article>';
      }).join("");
      el("books").querySelectorAll("[data-add]").forEach(button=>button.onclick=()=>{
        if(saving)return;
        const b=rows[Number(button.dataset.add)];
        if(selected.has(b.id))selected.delete(b.id);
        else if(selected.size<200)selected.set(b.id,{book:{id:b.id,title:b.title,suggested:b.suggested},qty:b.suggested});
        else{el("message").textContent="El borrador admite hasta 200 productos.";return;}
        keepBasket();drawRows();drawDraft();el("books").querySelector('[data-add="'+button.dataset.add+'"]').focus({preventScroll:true});
      });
    }
    async function load(offset){
      const task=++version,values=criteria();rememberPage(offset);
      el("status").textContent="Consultando la demanda…";el("pages").hidden=true;rows=[];drawRows();
      try{
        const found=await ctx.api("/reposicion?"+new URLSearchParams({...values,offset}));
        if(!ctx.active()||task!==version)return;
        page=offset;rows=found;drawRows();
        if(exact && !exactName && rows[0]?.id===exact){exactName=rows[0].title+" · "+rows[0].code;drawScope();}
        el("status").textContent=rows.length?"Productos "+num(offset+1)+"–"+num(offset+rows.length)+" · Mayor necesidad primero":offset?"Fin de las sugerencias.":Object.keys(values).length?"Sin sugerencias de reposición para esta selección.":"Sin sugerencias de reposición.";
        el("pages").hidden=offset===0&&found.length<50;el("prev").disabled=offset===0;el("next").disabled=found.length<50;
      }catch(error){
        if(!ctx.active()||task!==version)return;
        el("status").textContent=error.message;el("books").innerHTML='<button class="mesa-button">Reintentar</button>';
        el("books").firstElementChild.onclick=()=>load(offset);
      }
    }
    el("prev").onclick=()=>load(Math.max(0,page-50));el("next").onclick=()=>load(page+50);
    el("save").onclick=async()=>{
      if(el("save").disabled)return;
      const lines=[...selected].map(([book,{book:item,qty}])=>({book,quantity:qty,sugerida:item.suggested}));
      saving=true;draftCount();el("message").textContent="Guardando borrador…";
      el("lines").querySelectorAll("button,input").forEach(control=>control.disabled=true);
      try{
        const draft=await ctx.write("compras/borradores",{origen:"reposicion",lines});
        if(basketKey)sessionStorage.removeItem(basketKey);
        if(ctx.active())ctx.go("pedidos-proveedor",{vista:"borradores",borrador:draft.id});
      }catch(error){
        if(!ctx.active())return;
        el("message").textContent=error.message;
        if(Array.isArray(error.suggestions)){
          for(const change of error.suggestions){
            const row=selected.get(change.book);if(!row)continue;
            if(!change.actual){selected.delete(change.book);continue;}
            if(row.qty===row.book.suggested)row.qty=change.actual.suggested;
            row.book={id:change.actual.id,title:change.actual.title,suggested:change.actual.suggested};
          }
          keepBasket();await load(page);
        }
      }finally{saving=false;if(ctx.active())drawDraft();}
    };
    drawScope();drawDraft();
    if(exact){
      const initial=exact;
      ctx.api("/catalogo/producto?"+new URLSearchParams({id:initial})).then(book=>{
        if(ctx.active()&&exact===initial){exactName=book.title+" · "+book.code;drawScope();}
      }).catch(()=>{});
    }
    await load(page);
  }
};
