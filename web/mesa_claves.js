"use strict";
window.MesaClaves={
  mount({list,post}){
    const el=id=>document.getElementById(id);
    const dialog=el("agent-keys-dialog"),status=el("agent-keys-status"),rows=el("agent-key-list");
    const form=el("agent-key-form"),name=el("agent-key-name"),mode=el("agent-key-mode");
    const output=el("agent-key-value"),newKey=el("agent-key-new"),reload=el("agent-key-reload");
    const date=new Intl.DateTimeFormat("es-MX",{dateStyle:"medium",timeZone:"America/Mexico_City"});
    const permissions={lectura:"Solo lectura",lectura_escritura:"Lectura y escritura"};
    let revision=0,requestKey=null;
    const current=rev=>dialog.open && rev===revision;
    function show(view){
      el("agent-key-list-view").hidden=view!=="list";
      el("agent-key-reveal").hidden=view!=="reveal";
      form.hidden=view!=="form";
      if(view!=="reveal")output.value="";
    }
    function reset(){
      ++revision;requestKey=null;output.value="";form.reset();status.textContent="";
      rows.replaceChildren();el("agent-keys-scope").textContent="";show("list");
    }
    function clear(){if(dialog.open)dialog.close();reset();}
    dialog.addEventListener("close",()=>{if(!dialog.open)reset();});
    window.addEventListener("pagehide",clear);
    function button(parent,text){
      const b=document.createElement("button");b.type="button";b.className="mesa-button";b.textContent=text;parent.append(b);return b;
    }
    function displayKey(record){
      const row=document.createElement("li"),info=document.createElement("div");
      const title=document.createElement("strong"),meta=document.createElement("small");
      title.textContent=record.nombre;
      meta.textContent=[permissions[record.alcance],(record.revocada?"Revocada el ":"Creada el ")+date.format(new Date(record.revocada||record.creada))].join(" · ");
      info.append(title,meta);row.append(info);rows.append(row);
      if(record.revocada)return;
      const revoke=button(row,"Revocar");revoke.setAttribute("aria-label","Revocar "+record.nombre);
      revoke.onclick=()=>{
        const siblings=[newKey,...rows.querySelectorAll("button")].filter(b=>b!==revoke);
        siblings.forEach(b=>b.disabled=true);revoke.hidden=true;
        const box=document.createElement("div"),message=document.createElement("p"),actions=document.createElement("div");
        box.className="ak-confirm";actions.className="ak-actions";
        message.textContent="¿Revocar «"+record.nombre+"»? La integración perderá acceso.";
        box.append(message,actions);row.append(box);
        const cancel=button(actions,"Cancelar"),confirm=button(actions,"Revocar clave"),key=crypto.randomUUID();
        cancel.onclick=()=>{box.remove();siblings.forEach(b=>b.disabled=false);revoke.hidden=false;revoke.focus();};cancel.focus();
        confirm.onclick=async()=>{
          const rev=revision;
          for(const b of [confirm,cancel])b.disabled=true;
          try{
            await post("/cuenta/claves/"+encodeURIComponent(record.id)+"/revocar",{},key);
            if(current(rev))await refresh("Clave revocada.");
          }catch(error){
            if(current(rev)){status.textContent=error instanceof TypeError?"Se perdió la conexión. Vuelva a confirmar la revocación.":error.message;confirm.disabled=cancel.disabled=false;}
          }
        };
      };
    }
    async function refresh(note=""){
      const rev=++revision;requestKey=null;show("list");rows.replaceChildren();
      newKey.disabled=true;reload.hidden=true;status.textContent="Consultando claves…";
      try{
        const data=await list();
        if(!current(rev))return;
        data.claves.forEach(displayKey);
        status.textContent=note || (data.claves.length?"":"Aún no tiene claves de API.");
      }catch(error){
        if(!current(rev))return;
        status.textContent=[note,error.message].filter(Boolean).join(" ");reload.hidden=false;
      }finally{if(current(rev))newKey.disabled=false;}
    }
    newKey.onclick=()=>{
      ++revision;requestKey=null;form.reset();name.setCustomValidity("");show("form");status.textContent="";
      for(const field of form.elements)field.disabled=false;
      name.focus();
    };
    name.oninput=()=>name.setCustomValidity("");
    form.onsubmit=async event=>{
      event.preventDefault();
      const label=name.value.trim();
      if(!label){name.setCustomValidity("Escriba el nombre de la integración.");name.reportValidity();return;}
      const body={nombre:label,alcance:mode.value};
      const rev=revision;
      if(!requestKey)requestKey=crypto.randomUUID();
      for(const field of form.elements)field.disabled=true;
      status.textContent="Generando clave…";
      try{
        const result=await post("/cuenta/claves",body,requestKey);
        if(!current(rev))return;
        if(!result.clave){
          await refresh("La clave ya se creó. Si no la guardó, revóquela y cree otra.");return;
        }
        show("reveal");output.value=result.clave;status.textContent="";
        el("agent-key-copy").focus();
      }catch(error){
        if(!current(rev))return;
        const uncertain=!error.status || error.status>=500;
        status.textContent=uncertain?"No se pudo confirmar la creación. Reintente con los mismos datos o vuelva a la lista para revisar.":error.message;
        for(const field of form.elements)field.disabled=uncertain && (field===name || field===mode);
        if(!uncertain)requestKey=null;
      }
    };
    el("agent-key-copy").onclick=async()=>{
      const rev=revision;
      try{await navigator.clipboard.writeText(output.value);if(current(rev))status.textContent="Clave copiada.";}
      catch{if(current(rev)){output.focus();output.select();status.textContent="Copie la clave seleccionada.";}}
    };
    el("agent-key-done").onclick=el("agent-key-cancel").onclick=()=>{refresh().then(()=>{if(dialog.open && !el("agent-key-list-view").hidden)newKey.focus();});};
    reload.onclick=()=>refresh();
    return {clear,open(member){
      reset();el("agent-keys-scope").textContent="Cada clave usa los permisos de tu cuenta en Anaquel.";
      dialog.showModal();refresh();
    }};
  }
};
