"use strict";

window.MesaRevisionApertura=(()=>{
  const path="consignaciones/importadas/revision";
  function mount(ctx,host,subject,{elem,action,active,states,reviewStates}){
    const date=value=>{
      const instant=new Date(value);
      return value && Number.isFinite(instant.getTime())?instant.toLocaleString("es-MX",{timeZone:"America/Mexico_City"}):"Sin fecha";
    };
    const heading=elem("h2","Revisión del artículo",host),status=elem("p","Consultando el artículo…",host);
    status.id="opening-review-status";status.setAttribute("role","status");
    const record=elem("div",null,host),editor=elem("div",null,host),trail=elem("section",null,host);
    let current,draft,busy=false,version=0;
    function read(older){
      const query=new URLSearchParams({articulo:subject.articulo});
      const cut=subject.corte_id||current?.corte_id;
      if(cut)query.set("corte_id",cut);
      if(older!=null)query.set("antes_de",older);
      return ctx.api("/"+path+"?"+query);
    }
    function historyRows(rows,list){
      for(const r of rows){
        const li=elem("li",null,list);
        elem("strong",reviewStates[r.estado_revision]||"Revisión",li);
        elem("span",r.operador+" · "+date(r.fecha)+" · Revisión "+r.revision,li,"prop-review-meta");
        elem("p","Referencia · "+r.referencia,li);elem("p",r.nota,li,"prop-review-note");
        if(r.unidades_contadas!=null)elem("p","Unidades contadas · "+ctx.num(r.unidades_contadas),li);
      }
    }
    function history(){
      trail.replaceChildren();elem("h3","Historial de revisión",trail);trail.id="opening-review-history";
      if(!current.historial.length){elem("p","Aún no hay revisiones registradas.",trail);return;}
      const latest=elem("ol",null,trail,"prop-review-history");historyRows(current.historial.slice(0,1),latest);
      if(current.historial.length===1 && current.siguiente==null)return;
      const archive=elem("details",null,trail);elem("summary","Ver revisiones anteriores",archive);
      const list=elem("ol",null,archive,"prop-review-history");historyRows(current.historial.slice(1),list);
      let before=current.siguiente;
      if(before==null)return;
      const stamp=version;
      const more=action(archive,"Cargar más revisiones",async()=>{
        more.disabled=true;
        try{
          const data=await read(before);if(!active()||stamp!==version)return;
          historyRows(data.historial,list);before=data.siguiente;
          if(before==null)more.remove();else more.disabled=false;
        }catch(ex){if(active() && stamp===version){status.textContent=ex.message;more.disabled=false;}}
      });
    }
    function renderRecord(){
      heading.textContent=current.titulo||"Artículo "+subject.articulo;
      record.replaceChildren();
      const code=[current.codigo,"Artículo "+current.articulo].filter(Boolean).join(" · ");
      elem("p",code,record,"prop-review-meta");
      const facts=elem("dl",null,record,"prop-opening-summary");
      for(const [label,value] of [["Estado al corte",states[current.estado]],["Pendientes en consignación",current.pendientes],["Saldo de apertura",current.disponible],["Sin cobertura",current.sin_cobertura],["Seguimiento",reviewStates[current.estado_revision]||"No requiere cotejo"]]){
        const pair=elem("div",null,facts);
        elem("dt",label,pair);elem("dd",value==null?"Sin registro":typeof value==="number"?ctx.num(value):value,pair);
      }
      history();
    }
    function form(){
      editor.replaceChildren();editor.id="opening-review-editor";
      const pending=ctx.pendingWrite();
      if(pending?.path===path && pending.body.articulo===subject.articulo && pending.body.corte_id===current.corte_id){
        elem("p","Hay una revisión pendiente de confirmación para este artículo.",editor);
        action(editor,"Recuperar revisión",()=>submit(true)).id="opening-review-recover";return;
      }
      if(current.estado_revision==null)return;
      if(pending){
        elem("p","Recupera primero la operación pendiente de esta cuenta.",editor);return;
      }
      elem("h3","Registrar revisión",editor);
      elem("p","Marca «Cotejado» al documentar la diferencia. Los saldos de apertura y las existencias actuales se conservan.",editor,"prop-review-meta");
      const form=elem("form",null,editor,"prop-review-form");
      const group=elem("fieldset",null,form);group.disabled=busy;
      const next=elem("select",null,elem("label","Seguimiento",group));next.id="opening-review-state";
      for(const k of ["en_revision","cotejado"])elem("option",reviewStates[k],next).value=k;
      next.value=draft?.estado_revision||(current.estado_revision==="cotejado"?"cotejado":"en_revision");
      const ref=elem("input",null,elem("label","Referencia del documento o conteo",group));
      ref.id="opening-review-reference";ref.required=true;ref.maxLength=120;ref.value=draft?.referencia||"";
      const units=elem("input",null,elem("label","Unidades contadas (opcional)",group));units.id="opening-review-units";
      units.type="text";units.inputMode="numeric";units.pattern="[0-9]{1,9}";units.maxLength=9;units.value=draft?.unidades_contadas??"";
      const note=elem("textarea",null,elem("label","Hallazgo",group));
      note.id="opening-review-note";note.rows=2;note.required=true;note.maxLength=1000;note.value=draft?.nota||"";
      const save=elem("button","Guardar revisión",form,"mesa-button primary");save.id="opening-review-save";save.type="submit";save.disabled=busy;
      form.onsubmit=ev=>{
        ev.preventDefault();
        if(busy || !form.reportValidity())return;
        if(!ref.value.trim() || !note.value.trim()){status.textContent="Escribe la referencia y el hallazgo.";(ref.value.trim()?note:ref).focus();return;}
        draft={estado_revision:next.value,referencia:ref.value.trim(),nota:note.value.trim()};
        if(units.value!=="")draft.unidades_contadas=Number(units.value);
        group.disabled=save.disabled=true;submit(false);
      };
    }
    async function load(message=""){
      const stamp=++version;
      try{
        const result=await read();if(!active()||stamp!==version)return;
        if(result.articulo!==subject.articulo || !result.corte_id || subject.corte_id && result.corte_id!==subject.corte_id)
          throw Error("La revisión no corresponde al artículo y corte seleccionados.");
        current=result;renderRecord();form();status.textContent=message;
      }catch(ex){
        if(!active()||stamp!==version)return;
        record.replaceChildren();trail.replaceChildren();editor.replaceChildren();status.textContent=ex.message;
        action(editor,"Volver a consultar la revisión",()=>load(message));
      }
    }
    async function submit(recover){
      if(busy)return;
      busy=true;status.textContent=recover?"Recuperando la revisión…":"Guardando la revisión…";
      if(recover)editor.querySelector("button").disabled=true;
      const pending=recover?ctx.pendingWrite():null;
      try{
        if(recover){
          if(pending?.path!==path || pending.body.articulo!==subject.articulo || pending.body.corte_id!==current.corte_id)
            throw Error("La operación pendiente cambió. Vuelve a consultar el artículo.");
          draft=pending.body;
          await ctx.write();
        }else{
          await ctx.write(path,{articulo:subject.articulo,corte_id:current.corte_id,revision:current.revision,...draft});
        }
        draft=null;busy=false;if(active())await load("Revisión guardada.");
      }catch(ex){
        busy=false;if(!active())return;
        if(ex.status===409){
          if(draft){draft={...draft};for(const key of ["articulo","corte_id","revision"])delete draft[key];}
          await load("No se guardó el hallazgo. "+ex.message+" Comprueba el historial antes de volver a guardar.");
        }else{status.textContent=ex.message;form();}
      }
    }
    if(subject.estado_revision==null){
      current={...subject,historial:[],siguiente:null};renderRecord();trail.hidden=true;
      status.textContent="El saldo de apertura cubre las unidades pendientes de este artículo.";return;
    }
    load();
  }
  return {mount};
})();
