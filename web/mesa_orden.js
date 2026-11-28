"use strict";
window.MesaOrden=(()=>{
  const collator=new Intl.Collator("es-MX",{numeric:true,sensitivity:"base"});
  let releasePending;
  async function keepPosition(control,action){
    releasePending?.();
    const scope=control.closest("dialog") || document.getElementById("workspace-root");
    if(!scope)return action();
    const bounds=control.getBoundingClientRect(),wasFocused=document.activeElement===control;
    const key=control.dataset.sort,selector=key?'button[data-sort="'+CSS.escape(key)+'"]':null;
    const index=selector?[...scope.querySelectorAll(selector)].indexOf(control):-1;
    const mobileOpen=!!control.closest(".mo-sort-open");
    const controller=new AbortController(),priorMin=scope.style.minHeight;
    const release=()=>{
      controller.abort();scope.style.minHeight=priorMin;
      if(releasePending===release)releasePending=null;
    };
    releasePending=release;
    // A loading state can briefly become shorter than the current scroll position.
    scope.style.minHeight=scope.getBoundingClientRect().height+"px";
    for(const event of ["wheel","touchstart","pointerdown","keydown","popstate"]){
      window.addEventListener(event,release,{capture:true,once:true,passive:true,signal:controller.signal});
    }
    try{
      await action();
      if(controller.signal.aborted || !scope.isConnected)return;
      const next=control.isConnected?control:selector?scope.querySelectorAll(selector)[index]:null;
      if(!next)return;
      const mobile=next.closest(".mo-gridtable");
      if(mobileOpen && mobile && !mobile.classList.contains("mo-sort-open"))mobile.querySelector(".mo-sort-toggle")?.click();
      if(!next.getClientRects().length)return;
      if(wasFocused && [control,document.body,next].includes(document.activeElement))next.focus({preventScroll:true});
      const delta=next.getBoundingClientRect().top-bounds.top;
      if(scope.tagName==="DIALOG")scope.scrollTop+=delta;
      else if(Math.abs(delta)>1)window.scrollBy({top:delta,behavior:"instant"});
    }finally{if(!controller.signal.aborted)release();}
  }
  function headers(table,keys,current,onSort){
    if(!table?.tHead)return;
    const cells=[...table.tHead.rows[0].cells];
    cells.forEach((cell,i)=>{
      if(!keys[i])return;
      const spec=typeof keys[i]==="string"?{key:keys[i]}:keys[i],key=spec.key;
      const selected=current?.key===key;
      cell.removeAttribute("aria-sort");
      if(selected)cell.setAttribute("aria-sort",current.dir==="asc"?"ascending":"descending");
      const label=cell.dataset.label||cell.textContent;cell.dataset.label=label;
      let b=cell.querySelector("button.mesa-sort");
      if(!b || b.dataset.sort!==key){
        b=document.createElement("button");b.type="button";b.className="mesa-sort";b.dataset.sort=key;
        b.setAttribute("aria-label","Ordenar por "+label);
        const indicator=document.createElement("span");indicator.setAttribute("aria-hidden","true");
        b.append(document.createTextNode(label+" "),indicator);cell.replaceChildren(b);
      }
      b.lastElementChild.textContent=selected?(current.dir==="asc"?"↑":"↓"):"↕";
      b.onclick=()=>keepPosition(b,()=>onSort(key,selected?(current.dir==="asc"?"desc":"asc"):(spec.first||"asc")));
    });
  }
  function ordered(rows,current,read){
    if(!current?.key)return rows;
    return [...rows].sort((a,b)=>{
      const x=read(a,current.key),y=read(b,current.key);
      if(x==null || y==null)return x==null?(y==null?0:1):-1;
      const val=typeof x==="string"?collator.compare(x,y):x<y?-1:x>y?1:0;
      return current.dir==="asc"?val:-val;
    });
  }
  function labelRows(table){
    const headings=Array.from(table.tHead.rows[0].cells,cell=>cell.dataset.label||cell.textContent);
    for(const body of table.tBodies){
      for(const row of body.rows){
        for(const cell of row.cells)cell.dataset.label=headings[cell.cellIndex];
      }
    }
    return table;
  }
  function local(table,keys){
    const tbody=table.tBodies[0];if(!tbody)return;
    const columns=keys.map((k,i)=>k==null?null:String(i));
    function sort(key,dir){
      const order={key,dir};
      const rows=ordered([...tbody.rows],order,(row,k)=>{
        const cell=row.cells[Number(k)],text=(cell.dataset.sortValue??cell.querySelector("input")?.value??cell.textContent).trim();
        const numeric=text.replace(/[$,\s]/g,"").replace("−","-");
        return numeric && /^[-+]?\d+(?:\.\d+)?$/.test(numeric)?Number(numeric):text;
      });tbody.append(...rows);headers(table,columns,order,sort);
    }
    headers(table,columns,null,sort);
  }
  function params(order){return order?.key?{ordenar:order.key,direccion:order.dir}:{};}
  return {headers,ordered,local,params,labelRows,keepPosition};
})();
