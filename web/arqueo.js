"use strict";

const shiftCash=(()=>{
  function drawer(info){
    const movements=info.desglose_movimientos_efectivo;
    if(!movements)return [["net","Otras entradas y salidas",info.movimientos_efectivo]];
    return [["entries","Otras entradas",movements.entradas],["withdrawals","Retiros",-movements.salidas]];
  }
  function basis(info){
    return [
      ["opening","Fondo inicial",info.turno.opening],["charges","Cobros en efectivo",info.pagos?.efectivo??0],
      ["refunds","Reembolsos en efectivo",-(info.devoluciones?.efectivo??0)],...drawer(info),
      ["total","Efectivo esperado",info.esperado]
    ];
  }
  const closeMetrics=[
    ["cobros_efectivo","Cobros en efectivo","pagos","efectivo"],
    ["reembolsos_efectivo","Reembolsos en efectivo","devoluciones","efectivo"],
    ["cobros_tarjeta","Cobros con tarjeta","pagos","tarjeta"],
    ["reembolsos_tarjeta","Reembolsos en tarjeta","devoluciones","tarjeta"]
  ];
  function inputCents(value){
    const text=typeof value==="string"?value.trim():"";
    if(!/^(?:[0-9]+(?:[.,][0-9]{1,2})?|[.,][0-9]{1,2})$/.test(text))return null;
    const [whole,fraction=""]=text.split(/[.,]/);
    const cents=Number(whole+fraction.padEnd(2,"0"));
    return Number.isSafeInteger(cents)?cents:null;
  }
  function net(values){
    if(values.includes(null))return null;
    const [cash,cashRefund,card,cardRefund]=values.map(BigInt);
    const amount=Number(cash-cashRefund+card-cardRefund);
    return Number.isSafeInteger(amount)?amount:null;
  }
  function comparisonRow(id,label,anaquel,observado){
    const difference=observado===null?null:anaquel-observado;
    return {id,label,anaquel,observado,diferencia:Number.isSafeInteger(difference)?difference:null};
  }
  function compareClose(info,reference,inputs){
    if(!info?.turno?.closed)throw Error("Elige un turno cerrado para cotejar los importes.");
    const filas=closeMetrics.map(([id,label,group,method])=>{
      const amounts=info[group];
      if(!amounts || typeof amounts!=="object")throw Error("Faltan los importes del turno.");
      const amount=Object.hasOwn(amounts,method)?amounts[method]:0;
      if(!Number.isSafeInteger(amount)||amount<0)throw Error("Revisa los importes registrados del turno.");
      return comparisonRow(id,label,amount,inputCents(inputs[id]));
    });
    const anaquel=net(filas.map(row=>row.anaquel));
    if(anaquel===null)throw Error("El neto del turno supera el intervalo admitido.");
    filas.push(comparisonRow("neto","Venta neta",anaquel,net(filas.map(row=>row.observado))));
    const referencia=typeof reference==="string"?reference.trim():"";
    const complete=referencia.length>0 && referencia.length<=120 && !/[\x00-\x1f\x7f]/.test(referencia) && filas.every(row=>row.diferencia!==null);
    const estado=!complete?"pendiente":filas.every(row=>row.diferencia===0)?"coincide":"con_diferencias";
    return {estado,referencia,turno:info.turno,filas};
  }
  function closeCSV(comparison){
    if(comparison.estado==="pendiente")throw Error("Completa la referencia y los cuatro importes.");
    const quote=value=>{
      let text=String(value);
      if(/^[\s]*[=+@\-＝＋＠－]|^[\t\r\n]/u.test(text))text="'"+text;
      return '"'+text.replace(/"/g,'""')+'"';
    };
    const pesos=cents=>{
      const digits=Math.abs(cents).toString().padStart(3,"0");
      return (cents<0?"-":"")+digits.slice(0,-2)+"."+digits.slice(-2);
    };
    const {turno,referencia}=comparison;
    const rows=["turno,cajero,apertura,cierre,referencia_externa,concepto,anaquel_mxn,otro_corte_mxn,diferencia_mxn"];
    for(const row of comparison.filas){
      const identity=[turno.id,turno.cashier,turno.opened,turno.closed,referencia,row.label].map(quote);
      rows.push(identity.concat([row.anaquel,row.observado,row.diferencia].map(pesos)).join(","));
    }
    return "\ufeff"+rows.join("\r\n")+"\r\n";
  }
  return {drawer,basis,compareClose,closeCSV};
})();
