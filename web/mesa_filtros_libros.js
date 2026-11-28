"use strict";

window.MesaFiltrosLibros=(()=>{
  const areas=Object.freeze({libreria:"Librería",papeleria:"Papelería",restaurante:"Restaurante",sin_clasificar:"Sin clasificar"});
  const names={titulo:"Título",editorial:"Editorial",distribuidor:"Distribuidor",autor:"Autor",categoria:"Categoría",area:"Área de negocio",subcategoria:"Subcategoría"};
  const categoryLabel=value=>String(value).trim()==="-----"?"Sin categoría asignada":value;
  let instances=0;
  const folded=value=>value.normalize("NFD").replace(/[\u0300-\u036f]/g,"").toLocaleLowerCase("es-MX").trim();
  function node(tag,text){
    const el=document.createElement(tag);if(text!=null)el.textContent=text;return el;
  }

  function mount(host,{api,params,change,active=()=>true,context=()=>({})}){
    const id="filtros-libro-"+(++instances),fields={},selected={},labels={};
    const details=node("details"),summary=node("summary","Filtros de artículos"),grid=node("div"),chips=node("div");
    host.classList.add("book-filters");grid.className="bf-inputs";chips.className="bf-chips";
    chips.setAttribute("aria-label","Filtros de libro aplicados");details.append(summary,grid);host.replaceChildren(details,chips);
    const live=()=>active() && host.isConnected;
    const values=()=>({...selected});
    const get=k=>String((params?.get?params.get(k):params?.[k])??"").trim().slice(0,240);
    let titleTimer,titleSuggestions;
    function close(key){
      const f=fields[key];if(!f?.list)return;
      ++f.revision;clearTimeout(f.timer);f.matches=[];f.index=-1;f.list.replaceChildren();f.list.hidden=true;f.msg.hidden=true;
      f.input.removeAttribute("aria-activedescendant");f.input.setAttribute("aria-expanded","false");
    }
    function drawChips(){
      chips.replaceChildren();
      for(const key of Object.keys(names)){
        if(!selected[key])continue;
        const value=labels[key]||selected[key],display=key==="categoria"?categoryLabel(value):value;
        const b=node("button"),label=names[key]+" · "+display,cross=node("span","×");
        b.type="button";b.dataset.removeBookFilter=key;b.className="bf-chip";b.textContent=label+" ";cross.setAttribute("aria-hidden","true");b.append(cross);
        b.setAttribute("aria-label","Quitar "+names[key]+": "+display);
        b.onclick=()=>{set(key,"");(details.open?fields[key].input:summary).focus();};chips.append(b);
      }
      if(Object.keys(selected).length>1){
        const clear=node("button","Quitar filtros de libro");clear.className="bf-clear";clear.type="button";clear.onclick=()=>{reset();summary.focus();};chips.append(clear);
      }
      chips.hidden=!chips.childElementCount;
    }
    function set(key,value,label=value,preserveTyping=false,notify=true){
      close(key);value=String(value||"").trim();label=String(label||value).trim();
      const previous=selected[key]||"",f=fields[key];
      if(value){selected[key]=value;labels[key]=label;}else{delete selected[key];delete labels[key];}
      if(!preserveTyping)f.input.value=key==="area"?value:label;
      if(key==="area" && previous!==value){
        delete selected.subcategoria;delete labels.subcategoria;
        fields.subcategoria.input.value="";fields.subcategoria.input.disabled=value==="sin_clasificar";
      }
      if(previous===value)return false;
      for(const other of Object.keys(fields))if(other!==key)close(other);
      if(notify){drawChips();if(live())change(values());}
      return true;
    }
    function apply(next){
      let changed=false;
      for(const key of Object.keys(names)){
        if(!Object.hasOwn(next,key))continue;
        const value=String(next[key]??"").trim().slice(0,240);
        if(key==="area" && value && !Object.hasOwn(areas,value))continue;
        if(key==="subcategoria" && selected.area==="sin_clasificar")continue;
        const label=key==="area"?areas[value]:value==="__sin_dato__"?"Sin "+names[key].toLocaleLowerCase("es-MX"):value;
        if(set(key,value,label,false,false))changed=true;
      }
      if(changed){drawChips();if(live())change(values());}
      return changed;
    }
    function reset(notify=true){
      clearTimeout(titleTimer);titleSuggestions?.close();
      for(const key of Object.keys(names)){close(key);delete selected[key];delete labels[key];fields[key].input.value="";}
      fields.subcategoria.input.disabled=false;
      drawChips();if(notify && live())change(values());
    }
    function highlight(key,index){
      const f=fields[key];if(!f.matches.length)return;
      f.index=Math.min(f.matches.length-1,Math.max(0,index));
      [...f.list.children].forEach((option,i)=>option.setAttribute("aria-selected",String(i===f.index)));
      const option=f.list.children[f.index];f.input.setAttribute("aria-activedescendant",option.id);option.scrollIntoView({block:"nearest"});
    }
    function suggestionQuery(key,term){
      const applied={...context(),...values()};delete applied[key];
      return "/catalogo/filtros?"+new URLSearchParams({...applied,campo:key,q:term});
    }
    async function suggest(key){
      const f=fields[key],term=f.input.value.trim(),revision=++f.revision;
      f.msg.textContent="Buscando…";f.msg.hidden=false;
      try{
        const res=await api(suggestionQuery(key,term));
        if(!live() || f.revision!==revision || document.activeElement!==f.input)return;
        if(!Array.isArray(res.opciones))throw Error("La lista no está disponible.");
        f.matches=res.opciones.slice(0,30).filter(x=>x.valor!=null && x.etiqueta!=null);
        f.list.replaceChildren();f.index=-1;
        for(const [i,op] of f.matches.entries()){
          const row=node("li",op.etiqueta);row.id=id+"-"+key+"-"+i;row.setAttribute("role","option");row.setAttribute("aria-selected","false");
          row.addEventListener("pointerdown",event=>event.preventDefault());
          row.onclick=()=>{set(key,op.valor,op.etiqueta);f.input.focus();};
          f.list.append(row);
        }
        f.list.hidden=!f.matches.length;f.msg.textContent=res.siguiente?"Hay más resultados. Escribe más letras.":f.matches.length?"":"Sin coincidencias.";f.msg.hidden=!f.msg.textContent;
        f.input.setAttribute("aria-expanded",String(!!f.matches.length));
      }catch(err){if(live() && f.revision===revision){f.msg.textContent=err.message;f.msg.hidden=false;}}
    }
    function queue(key){
      close(key);
      const f=fields[key],typed=f.input.value.trim();
      if(!typed && selected[key])set(key,"");
      f.timer=setTimeout(()=>{if(live())suggest(key);},160);
    }
    for(const [key,name] of Object.entries(names)){
      const wrap=node("div"),label=node("label",key==="titulo"?"Título o ISBN":name),input=node(key==="area"?"select":"input");
      if(key!=="area"){input.type="text";input.autocomplete="off";input.maxLength=240;}
      input.id=id+"-"+key;input.dataset.bookFilter=key;
      label.htmlFor=input.id;wrap.className="bf-field";wrap.append(label,input);grid.append(wrap);
      if(key==="area"){
        for(const [value,text] of Object.entries({"":"Todas las áreas",...areas})){
          const option=node("option",text);option.value=value;input.append(option);
        }
        const initial=get(key);if(Object.hasOwn(areas,initial)){selected.area=initial;labels.area=areas[initial];input.value=initial;}
        fields[key]={input};input.onchange=()=>set("area",input.value,areas[input.value]);continue;
      }
      if(key==="subcategoria" && selected.area==="sin_clasificar")input.disabled=true;
      if(get(key) && !input.disabled){
        selected[key]=get(key);labels[key]=selected[key]==="__sin_dato__"?"Sin "+name.toLocaleLowerCase("es-MX"):selected[key];
        input.value=labels[key];
      }
      fields[key]={input,revision:0,index:-1,matches:[]};
      if(key==="titulo"){
        input.placeholder="Palabras del título, ISBN o código";
        const apply=()=>{clearTimeout(titleTimer);const value=input.value.trim();if(value!==labels[key] && value!==(selected[key]||""))set(key,value,value,true);};
        input.oninput=()=>{clearTimeout(titleTimer);titleTimer=setTimeout(()=>{if(live())apply();},260);};
        titleSuggestions=window.MesaAutocompletarProducto?.mount(input,{
          activo:()=>live() && details.open,
          buscar:(q,signal)=>{
            const scope={...context(),...values(),q};delete scope.titulo;
            return api("/catalogo/sugerencias?"+new URLSearchParams(scope),{signal});
          },
          elegir:book=>{clearTimeout(titleTimer);set(key,book.code,book.title);}
        });
        input.addEventListener("keydown",ev=>{if(!ev.defaultPrevented && ev.key==="Enter"){ev.preventDefault();apply();}});
        continue;
      }
      const f=fields[key],list=node("ul"),msg=node("div");list.id=input.id+"-lista";list.setAttribute("role","listbox");list.setAttribute("aria-label",name);list.className="bf-options";list.hidden=true;
      msg.className="bf-msg";msg.setAttribute("role","status");msg.hidden=true;wrap.append(list,msg);Object.assign(f,{list,msg});
      input.placeholder="Buscar "+name.toLocaleLowerCase("es-MX");
      input.setAttribute("role","combobox");input.setAttribute("aria-controls",list.id);input.setAttribute("aria-autocomplete","list");input.setAttribute("aria-expanded","false");
      input.onfocus=()=>{if(selected[key]){input.select();return;}queue(key);};
      input.oninput=()=>queue(key);
      input.onblur=()=>{close(key);input.value=labels[key]||"";};
      input.onkeydown=ev=>{
        if(ev.key==="Escape"){ev.preventDefault();close(key);input.value=labels[key]||"";return;}
        if(!["ArrowDown","ArrowUp","Enter"].includes(ev.key))return;
        ev.preventDefault();
        if(!f.matches.length){if(input.value.trim())suggest(key);return;}
        if(ev.key==="ArrowDown"){highlight(key,f.index+1);return;}
        if(ev.key==="ArrowUp"){highlight(key,f.index<0?f.matches.length-1:f.index-1);return;}
        const exact=f.matches.find(op=>folded(String(op.etiqueta))===folded(input.value)||folded(String(op.valor))===folded(input.value));
        const op=f.matches[f.index]||exact||(f.matches.length===1?f.matches[0]:null);
        if(op)set(key,op.valor,op.etiqueta);else highlight(key,0);
      };
    }
    details.ontoggle=()=>{if(!details.open){titleSuggestions?.close();Object.keys(fields).forEach(close);}};
    drawChips();
    return {values,reset,apply};
  }
  return {mount,areas,categoryLabel};
})();
