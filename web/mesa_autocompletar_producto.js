"use strict";

window.MesaAutocompletarProducto=(()=>{
  let sequence=0;
  function mount(input,{buscar,elegir,activo=()=>true}){
    const parent=input.closest("label")||input;
    const popup=document.createElement("div"),list=document.createElement("div"),notice=document.createElement("p");
    popup.className="mac-product";popup.hidden=true;
    if(typeof popup.showPopover==="function")popup.setAttribute("popover","manual");
    list.id="mac-product-"+(++sequence);list.setAttribute("role","listbox");list.setAttribute("aria-label","Sugerencias de productos");
    notice.className="mac-notice";notice.setAttribute("role","status");
    popup.append(notice,list);parent.after(popup);
    const attributes=["role","autocomplete","aria-autocomplete","aria-expanded","aria-controls","aria-activedescendant"];
    const original=attributes.map(key=>input.getAttribute(key));
    input.setAttribute("role","combobox");input.setAttribute("autocomplete","off");input.setAttribute("aria-autocomplete","list");
    input.setAttribute("aria-controls",list.id);input.setAttribute("aria-expanded","false");
    let timer,controller,revision=0,highlight=-1,rows=[],disposed=false;
    const detached=new MutationObserver(()=>{if(!input.isConnected || !popup.isConnected)close();});
    function position(){
      const r=input.getBoundingClientRect(),view=window.visualViewport;
      const top=view?.offsetTop||0,left=view?.offsetLeft||0,width=view?.width||innerWidth,height=view?.height||innerHeight;
      const below=top+height-r.bottom-8,above=r.top-top-8,up=below<140 && above>below;
      const available=Math.max(0,up?above:below);
      const w=Math.min(Math.max(r.width,260),width-16);
      popup.style.width=w+"px";popup.style.left=Math.max(left+8,Math.min(r.left,left+width-w-8))+"px";
      popup.style.maxHeight=Math.min(300,available)+"px";
      popup.style.top=(up?r.top-popup.offsetHeight-3:r.bottom+3)+"px";
    }
    function track(enabled){
      if(enabled)detached.observe(document.documentElement,{childList:true,subtree:true});else detached.disconnect();
      const method=enabled?"addEventListener":"removeEventListener";
      window[method]("scroll",position,true);window[method]("resize",position);
      window.visualViewport?.[method]("resize",position);window.visualViewport?.[method]("scroll",position);
    }
    function close(){
      revision++;clearTimeout(timer);controller?.abort();controller=null;
      if(!popup.hidden){track(false);popup.hidePopover?.();popup.hidden=true;}
      rows=[];highlight=-1;list.replaceChildren();notice.textContent="";
      input.setAttribute("aria-expanded","false");input.removeAttribute("aria-activedescendant");
    }
    function show(message){
      popup.hidden=false;
      if(popup.showPopover && !popup.matches(":popover-open"))popup.showPopover();
      input.setAttribute("aria-expanded","true");notice.textContent=message;position();track(true);
    }
    function pick(i){
      const chosen=rows[i];if(!chosen || !activo() || input.disabled)return;
      close();elegir(chosen);
    }
    function offer(result,message){
      close();
      rows=result.slice(0,8);
      rows.forEach((book,i)=>{
        const option=document.createElement("div"),title=document.createElement("strong"),meta=document.createElement("small");
        option.id=list.id+"-"+i;option.setAttribute("role","option");option.setAttribute("aria-selected","false");
        title.textContent=book.title||"Sin título";
        meta.textContent=[book.author,book.editorial,book.code&&"Código "+book.code,book.isbn&&"ISBN "+book.isbn].filter(Boolean).join(" · ");
        option.append(title,meta);option.onmousedown=event=>event.preventDefault();option.onclick=()=>pick(i);list.append(option);
      });
      show(message||(rows.length?rows.length+(rows.length===1?" coincidencia":" coincidencias"):"Sin coincidencias."));
    }
    function search(){
      close();
      const text=input.value.trim();
      if(text.length<2 || !activo() || input.disabled)return;
      const version=revision;
      const current=()=>!disposed && version===revision && input.isConnected && !input.disabled && document.activeElement===input && activo() && input.value.trim()===text;
      timer=setTimeout(async()=>{
        if(!current())return;
        controller=new AbortController();
        try{
          const result=await buscar(text,controller.signal);
          if(!current())return;
          offer(result);
        }catch(error){
          if(current() && error.name!=="AbortError")show("No se pudieron consultar las sugerencias.");
        }
      },150);
    }
    function keydown(event){
      if(event.isComposing || event.keyCode===229)return;
      if(event.key==="Tab"){close();return;}
      if(event.key==="Enter" && highlight<0){close();return;}
      if(event.key==="Escape" && popup.hidden){close();return;}
      if(event.key==="Escape"){event.preventDefault();event.stopImmediatePropagation();close();return;}
      if(!rows.length)return;
      if(event.key==="Enter"){event.preventDefault();event.stopImmediatePropagation();pick(highlight);return;}
      if(event.key!=="ArrowDown" && event.key!=="ArrowUp")return;
      event.preventDefault();event.stopImmediatePropagation();
      const step=event.key==="ArrowDown"?1:-1;
      highlight=highlight<0?(step===1?0:rows.length-1):(highlight+step+rows.length)%rows.length;
      [...list.children].forEach((option,i)=>option.setAttribute("aria-selected",String(i===highlight)));
      const chosen=list.children[highlight];input.setAttribute("aria-activedescendant",chosen.id);
      chosen.scrollIntoView({block:"nearest",inline:"nearest"});
    }
    const onInput=event=>{if(event.isComposing)close();else search();};
    input.addEventListener("input",onInput);input.addEventListener("focus",search);input.addEventListener("blur",close);
    input.addEventListener("keydown",keydown,true);
    return {close,offer,destroy(){
      close();disposed=true;input.removeEventListener("input",onInput);input.removeEventListener("focus",search);
      input.removeEventListener("blur",close);input.removeEventListener("keydown",keydown,true);popup.remove();
      attributes.forEach((key,i)=>original[i]==null?input.removeAttribute(key):input.setAttribute(key,original[i]));
    }};
  }
  function exact(input,clear,status,{api,activo,initial="",changed}){
    let value=initial;
    let scan;
    function cancelScan(){
      scan?.abort();scan=null;status.textContent="";
    }
    input.addEventListener("input",cancelScan);
    input.addEventListener("blur",cancelScan);
    input.addEventListener("keydown",e=>{if(e.key==="Escape")cancelScan();},true);
    function selected(name){
      input.parentElement.hidden=true;clear.hidden=false;
      clear.textContent=name+" ×";clear.setAttribute("aria-label","Quitar producto "+name);
    }
    function reset(){
      cancelScan();value="";input.value="";input.parentElement.hidden=false;clear.hidden=true;combo.close();
    }
    function choose(book){
      cancelScan();combo.close();
      value=String(book.id);selected([book.title,book.code].filter(Boolean).join(" · "));
      changed(value);clear.focus();
    }
    const combo=mount(input,{
      activo,buscar:(q,signal)=>api("/catalogo/sugerencias?"+new URLSearchParams({q}),{signal}),
      elegir:choose
    });
    input.addEventListener("keydown",async e=>{
      if(e.key!=="Enter" || e.isComposing || e.keyCode===229)return;
      e.preventDefault();cancelScan();
      const text=input.value.trim();
      if(!text)return;
      scan=new AbortController();
      const signal=scan.signal;
      const current=()=>activo() && !signal.aborted && !value && document.activeElement===input && input.value.trim()===text;
      try{
        const rows=await api("/catalogo?"+new URLSearchParams({q:text,preferir_codigo:"1"}),{signal});
        if(!current())return;
        const exact=rows.filter(book=>book.scan_match);
        if(exact.length===1)choose(exact[0]);
        else if(exact.length>1)combo.offer(exact,"Código compartido. Elija la edición o busque por título.");
        else if(text.length>=2)input.dispatchEvent(new Event("input"));
        else status.textContent="Sin coincidencia exacta.";
      }catch(error){if(current())status.textContent=error.message||"No se pudo consultar el código.";}
    });
    if(value){
      const requested=value;
      selected("Artículo "+requested);
      api("/catalogo/producto?"+new URLSearchParams({id:requested})).then(book=>{
        if(activo() && requested===value)selected([book.title,book.code].filter(Boolean).join(" · "));
      }).catch(()=>{});
    }else clear.hidden=true;
    clear.onclick=()=>{reset();changed(value);input.focus();};
    return {reset,get value(){return value;}};
  }
  return {mount,exact};
})();
