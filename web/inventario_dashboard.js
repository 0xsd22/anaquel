"use strict";

window.inventoryDashboard=(()=>{
  const format=new Intl.NumberFormat("es-MX");
  const region=el("inventoryOverview");
  const figures={invArticles:"articulos",invUnits:"unidades_en_existencia",invHeld:"unidades_apartadas",
    invPositive:"positivos",invZero:"cero",invNegative:"negativos",invSingle:"ultimo_ejemplar"};
  let revision=0,restockRevision=0,restockOffset=0,currentSuggestions=[];
  const chosen=new Map();
  function listLoading(filter){
    el("inventoryPageLabel").textContent="";
    for(const button of region.querySelectorAll("[data-stock-filter]"))
      button.setAttribute("aria-pressed",String(button.dataset.stockFilter===filter));
  }
  function listLoaded(offset,length){
    el("inventoryPageLabel").textContent=length?format.format(offset+1)+"–"+format.format(offset+length):"0 resultados";
  }
  function resetOverview(){
    region.setAttribute("aria-busy","true");
    el("inventoryLocation").textContent="";el("inventoryLocation").hidden=true;
    el("inventoryOverviewStatus").textContent="";
    el("invHeldNote").textContent="Ver apartados vigentes";
    for(const id of Object.keys(figures))el(id).textContent="—";
    for(const bar of region.querySelectorAll("rect"))bar.setAttribute("width","0");
    listLoading("");
  }
  async function refresh(){
    const stamp=++revision;
    region.setAttribute("aria-busy","true");
    try{
      const data=await request("inventario/resumen");
      if(stamp!==revision)return;
      el("inventoryOverviewStatus").textContent="";
      const zone=stockZoneName(data.ubicacion);
      el("inventoryLocation").hidden=!zone;el("inventoryLocation").textContent=zone?"Zona de inventario · "+zone:"";
      for(const [id,key] of Object.entries(figures))el(id).textContent=format.format(data[key]);
      el("invHeldNote").textContent=format.format(data.articulos_apartados)+(data.articulos_apartados===1?" artículo con reserva":" artículos con reserva");
      let start=0;
      for(const [id,value] of [["invPositiveBar",data.positivos],["invZeroBar",data.cero],["invNegativeBar",data.negativos]]){
        const width=data.articulos?value/data.articulos*100:0;
        el(id).setAttribute("x",String(start));el(id).setAttribute("width",String(width));start+=width;
      }
    }catch(err){
      if(stamp!==revision)return;
      resetOverview();
      el("inventoryOverviewStatus").textContent="No se pudo actualizar el resumen. "+err.message;
    }finally{if(stamp===revision)region.setAttribute("aria-busy","false");}
  }
  for(const button of region.querySelectorAll("[data-stock-filter]")){
    button.addEventListener("click",()=>{
      el("lookup").value="";
      el("stockBalance").value=button.dataset.stockFilter;
      el("stockBalance").dispatchEvent(new Event("change"));
      el("lookup").focus({preventScroll:true});
      el("searchStock").scrollIntoView({block:"nearest"});
    });
  }
  function node(tag,text){
    const result=document.createElement(tag);
    if(text!==undefined)result.textContent=text;
    return result;
  }
  function action(text,run){
    const button=node("button",text);button.type="button";button.className="quiet";button.onclick=run;return button;
  }
  function chooseMode(restock){
    el("invViewStock").setAttribute("aria-pressed",String(!restock));
    el("invViewRestock").setAttribute("aria-pressed",String(restock));
    el("invStockWorkspace").hidden=restock;el("invRestockWorkspace").hidden=!restock;
    if(restock){drawDraft();loadSuggestions(0);}
    else{restockRevision++;refresh();}
  }
  function clear(){
    revision++;restockRevision++;resetOverview();
    chosen.clear();currentSuggestions=[];restockOffset=0;
    for(const id of ["invRestockList","invDraftLines","invDraftStatus","invRestockStatus","invDraftCount"])el(id).replaceChildren();
    el("invStockWorkspace").hidden=false;el("invRestockWorkspace").hidden=true;
    el("invViewStock").setAttribute("aria-pressed","true");el("invViewRestock").setAttribute("aria-pressed","false");
  }
  function drawSuggestions(){
    const container=el("invRestockList");container.replaceChildren();
    for(const item of currentSuggestions){
      const row=node("article");row.className="inv-suggestion";
      const info=node("div");info.append(node("h4",item.title));
      info.append(node("p",item.code+" · "+format.format(item.quantity)+" en tienda · "+format.format(item.sold)+" ventas netas en 30 días"));
      info.append(node("p",format.format(item.held)+" apartados · "+format.format(item.ordered)+" en pedidos abiertos"));
      const control=node("div");control.className="inv-suggestion-control";
      control.append(node("strong",format.format(item.suggested)+" sugeridos"));
      const selected=chosen.has(item.id);
      const add=action(selected?"Quitar":"Añadir",()=>{
        if(chosen.has(item.id))chosen.delete(item.id);
        else if(chosen.size<200)chosen.set(item.id,{item,quantity:item.suggested});
        else{el("invDraftStatus").textContent="Puede incluir hasta 200 artículos en el borrador.";return;}
        el("invDraftStatus").textContent="";drawDraft();drawSuggestions();
        el("invRestockList").querySelectorAll("button")[currentSuggestions.indexOf(item)]?.focus({preventScroll:true});
      });
      add.setAttribute("aria-label",(selected?"Quitar ":"Añadir ")+item.title);control.append(add);
      row.append(info,control);container.append(row);
    }
  }
  async function loadSuggestions(offset){
    const stamp=++restockRevision;
    el("invRestockList").replaceChildren();el("invRestockPaging").hidden=true;
    el("invRestockStatus").textContent="Consultando sugerencias…";
    try{
      const rows=await request("reposicion?offset="+offset);
      if(stamp!==restockRevision)return;
      restockOffset=offset;currentSuggestions=rows;
      el("invRestockStatus").textContent=rows.length?"Sugerencias "+format.format(offset+1)+"–"+format.format(offset+rows.length):offset?"No hay más sugerencias.":"No hay artículos que requieran reposición según la demanda registrada.";
      el("invRestockPaging").hidden=!offset && rows.length<50;el("invRestockPrev").disabled=!offset;el("invRestockNext").disabled=rows.length<50;
      drawSuggestions();
    }catch(err){if(stamp===restockRevision)el("invRestockStatus").textContent=err.message;}
  }
  function draftTotal(){
    let units=0,invalid=false;
    for(const {quantity} of chosen.values()){
      if(!Number.isInteger(quantity)||quantity<1||quantity>9999)invalid=true;
      else units+=quantity;
    }
    el("invDraftCount").textContent=chosen.size?format.format(chosen.size)+" artículos · "+format.format(units)+" unidades":"Añada los artículos que desea revisar en Compras.";
    el("invCreateDraft").disabled=!chosen.size||invalid||busy||Boolean(slot && localStorage.getItem(slot));
  }
  function drawDraft(){
    const container=el("invDraftLines");container.replaceChildren();
    for(const [id,entry] of chosen){
      const line=node("div");line.className="inv-draft-line";
      const label=node("label",entry.item.title);const input=node("input");
      input.id="invDraftQty-"+id;label.htmlFor=input.id;
      input.type="number";input.min="1";input.max="9999";input.required=true;input.value=String(entry.quantity);
      input.setAttribute("aria-label","Cantidad solicitada para "+entry.item.title);
      input.oninput=()=>{entry.quantity=input.valueAsNumber;draftTotal();};
      const remove=action("Quitar",()=>{chosen.delete(id);drawDraft();drawSuggestions();el("invDraftTitle").focus();});
      remove.setAttribute("aria-label","Quitar "+entry.item.title+" del borrador");
      line.append(label,input,remove);container.append(line);
    }
    draftTotal();
  }
  async function createDraft(){
    const version=managementVersion;
    if(el("invCreateDraft").disabled)return;
    const lines=Array.from(chosen,([book,{item,quantity}])=>({book,quantity,sugerida:item.suggested}));
    el("invCreateDraft").disabled=true;el("invDraftStatus").textContent="Guardando borrador…";
    try{
      await write("compras/borradores",{origen:"reposicion",lines},"Borrador de reposición guardado");
    }catch(err){
      if(version!==managementVersion)return;
      el("invDraftStatus").textContent=err.message;
      if(Array.isArray(err.reposicionActualizada)){
        const removed=[];
        for(const change of err.reposicionActualizada){
          const entry=chosen.get(change.book);
          if(!entry)continue;
          if(!change.actual){removed.push(entry.item.title);chosen.delete(change.book);continue;}
          if(entry.quantity===entry.item.suggested)entry.quantity=change.actual.suggested;
          entry.item=change.actual;
        }
        if(removed.length)el("invDraftStatus").textContent+=" Ya cubiertos: "+removed.join(", ")+".";
        drawDraft();await loadSuggestions(restockOffset);
      }
    }finally{if(version===managementVersion)draftTotal();}
  }
  function draftConfirmed(result){
    chosen.clear();drawDraft();el("invDraftStatus").textContent="";
    storeNavigation.go("/gestion#compras?borrador="+encodeURIComponent(result.id));
  }
  document.addEventListener("keydown",event=>{
    if(event.key!=="/" || event.altKey || event.ctrlKey || event.metaKey || activePanel!=="stock" ||
       el("stock").getClientRects().length===0 || el("invStockWorkspace").hidden ||
       document.querySelector("dialog[open]") || event.target.closest("input,select,textarea,[contenteditable=true]"))return;
    event.preventDefault();el("lookup").focus();
  });
  el("invViewStock").onclick=()=>chooseMode(false);
  el("invViewRestock").onclick=()=>chooseMode(true);
  el("invRestockPrev").onclick=()=>loadSuggestions(Math.max(0,restockOffset-50));
  el("invRestockNext").onclick=()=>loadSuggestions(restockOffset+50);
  el("invCreateDraft").onclick=createDraft;
  return {refresh,clear,listLoading,listLoaded,draftConfirmed};
})();
