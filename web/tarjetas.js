"use strict";

const cardTypes=(()=>{
  const types=[["","Sin especificar"],["debito","Débito"],["credito","Crédito"]];
  function label(type){
    return type==="debito"?"Tarjeta de débito":type==="credito"?"Tarjeta de crédito":"Tarjeta";
  }
  function setup(select){
    for(const [i,[value,text]] of types.entries()){
      const option=document.createElement("option");
      option.value=value;option.textContent=text+" ("+i+")";select.append(option);
    }
    select.value="";
    select.addEventListener("keydown",event=>{
      if(!["0","1","2"].includes(event.key) || event.altKey || event.ctrlKey || event.metaKey)return;
      event.preventDefault();
      select.value=types[Number(event.key)][0];
      select.dispatchEvent(new Event("change",{bubbles:true}));
    });
  }
  function payment(p){return p.method==="tarjeta"?label(p.tarjeta_tipo):"Efectivo";}
  function slip(value){
    const ref=(value||"").trim();
    if(ref && (!/^[\p{L}0-9 ._/#:-]{1,64}$/u.test(ref) || !/[\p{L}0-9]/u.test(ref) || /[0-9]{13}/.test(ref.replace(/[ ._/#:-]/g,""))))
      throw Error("Use el folio del voucher, de hasta 64 caracteres. Omita números de tarjeta o cuenta.");
    return ref;
  }
  function slipFields(amount,value){
    const ref=amount>0?slip(value):"";
    return ref?{referencia_terminal:ref}:{};
  }
  function pendingMessage(stored){
    const message="Hay una operación pendiente de confirmar.";
    if(!stored)return message;
    try{
      const job=JSON.parse(stored);
      if(job?.path!=="apartados/entregar" || !(job.body?.payments?.tarjeta>0))return message;
      const ref=slip(job.body.referencia_terminal);
      return ref?message+" Voucher de cobro "+ref+".":message;
    }catch{return message;}
  }
  function breakdown(detail){
    if(!detail)return [];
    return types.map(([type,text])=>{
      const key=type||"sin_tipo",paid=detail.pagos?.[key]||0,refunded=detail.devoluciones?.[key]||0;
      return {text,paid,refunded,net:paid-refunded};
    }).filter(r=>r.paid || r.refunded);
  }
  return {label,setup,payment,breakdown,slip,slipFields,pendingMessage};
})();
