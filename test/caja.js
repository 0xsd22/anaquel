// Run with JavaScriptCore from the project root. DOM and network are test doubles.
const elements=new Map(), storage=new Map(), events={}, calls=[], lookups=[];
let focused="", drop=true, failTurn=false, concurrent=false, seq=0;
class Element {
  constructor(id=""){this.id=id;this.value="";this.hidden=false;this.handlers={};this.children=[];this.attrs={};}
  setAttribute(k,v){this.attrs[k]=v;}
  addEventListener(type,cb){this.handlers[type]=cb;}
  append(...children){this.children.push(...children);}
  replaceChildren(){this.children=[];}
  get firstElementChild(){return this.children[0];}
  focus(){focused=this.id;}
  select(){}
  async fire(type){await this.handlers[type]({preventDefault(){}});}
}
const document={
  documentElement:{dataset:{modoCaja:"ensayo"}},
  getElementById(id){if(!elements.has(id))elements.set(id,new Element(id));return elements.get(id);},
  createElement(){return new Element();},createTextNode(s){return s;},
  addEventListener(type,cb){events[type]=cb;}
};
const localStorage={get length(){return storage.size;},key:i=>Array.from(storage.keys())[i],getItem:k=>storage.get(k)||null,setItem:(k,v)=>storage.set(k,v),removeItem:k=>storage.delete(k)};
const tabStorage=new Map();
const sessionStorage={getItem:k=>tabStorage.get(k)||null,setItem:(k,v)=>tabStorage.set(k,v),removeItem:k=>tabStorage.delete(k)};
// The synthetic responses settle under test control. Browser deadlines are
// exercised against the streaming HTTP endpoint in corte_red_navegador.rb.
const AbortSignal={timeout:()=>({aborted:false})};
const navigator={};
const window={addEventListener(type,cb){events[type]=cb;}};
const crypto={subtle:{digest:async()=>new Uint8Array(32)},randomUUID:()=>"fictional-key-"+ ++seq};
class TextEncoder{encode(s){return s;}}
const unit={id:"item",isbn:"9780000000002",code:"L01",title:"Prueba",author:"Autora",quantity:2,price:15000};
let shiftOpen=true,dropClose=false,changeBeforeClose=false,serverCash=20000,serverCard=-4000;
let serverClose=null,readsLastClose=0;
const closingCalls=[],prints=[];
const cashWrites=[],cashReads=[];
let cashEntryReadError=true;
const cashRecord={id:"Caja-0007",tipo:"salida",importe_centavos:-5500,motivo:"Retiro de ensayo",
  fecha:"2026-11-27T16:00:00Z",turno:"shift",operador:"Gerencia",cajero:"Caja ficticia",ubicacion:"Sala de ensayo"};
const refundWrites=[],refundReads=[],saleReads=[];
let failedRefundRead=true,failedSaleRead=false;
const refundRecord={id:"e6431939-d238-4626-acbc-71af23d5356b",sale:"ticket",at:"2026-11-27T16:00:00Z",
  title:"Libro de ensayo",code:"L01",quantity:1,price:15000,amount:15000,reason:"Motivo interno de prueba",cashier:"Operadora interna",
  payments:[{method:"efectivo",amount:5000},{method:"tarjeta",amount:10000,tarjeta_tipo:"credito",referencia_terminal:"DEV-01"}]};
window.print=()=>prints.push(document.getElementById("workspace").attrs["data-print"]);
const mockShift={id:"shift",cashier:"Prueba",location:"Ensayo"};
const ticket={id:"ticket",at:"2026-11-27",cashier:"caja",location:"sala",lines:[{book:"item",title:"Prueba",price:15000,quantity:2}],total:30000,payments:[{method:"efectivo",amount:20000},{method:"tarjeta",amount:10000,tarjeta_tipo:"credito",referencia_terminal:"000000000042"}]};
async function fetch(url,o){
  if(url.endsWith("/sesion"))return response({role:"caja",operator:"Caja ficticia",location:"Ensayo"});
  if(url.endsWith("/devoluciones")){
    refundWrites.push({key:o.headers["Idempotency-Key"],body:o.body});
    if(refundWrites.length===1)throw Error("Acuse interrumpido");
    return response({id:refundRecord.id,reembolso:refundRecord.amount,tarjeta_tipo:"credito",referencia_terminal:"DEV-01"});
  }
  if(url.endsWith("/comprobante")){
    refundReads.push(url);
    if(failedRefundRead)throw Error("Consulta interrumpida");
    if(!url.endsWith("/"+refundRecord.id+"/comprobante"))return {ok:false,status:409,json:async()=>({codigo:"DEVOLUCION_NO_DISPONIBLE",error:"Reembolso ausente."})};
    return response(refundRecord);
  }
  if(url.includes("/ventas/")){
    saleReads.push(url);
    if(failedSaleRead)throw Error("Consulta interrumpida");
    if(url.endsWith("/ticket"))return response(ticket);
    if(url.endsWith("/denegada"))return {ok:false,status:403,json:async()=>({error:"Acceso denegado."})};
    return {ok:false,status:409,json:async()=>({codigo:"TICKET_NO_DISPONIBLE",error:"No hay un ticket registrado."})};
  }
  if(url.endsWith("/turnos/efectivo")){
    cashWrites.push({key:o.headers["Idempotency-Key"],body:o.body});
    if(cashWrites.length===1)throw Error("Respuesta perdida");
    return response({id:cashRecord.id,arqueo:{}});
  }
  if(url.includes("/turnos/efectivo/")){
    cashReads.push(url);
    if(cashEntryReadError)throw Error("Consulta interrumpida");
    if(url.endsWith("/"+cashRecord.id))return response(cashRecord);
    return {ok:false,status:403,json:async()=>({error:"Sin acceso."})};
  }
  if(url.endsWith("/turnos/ultimo-cierre")){
    readsLastClose++;
    return response(o.headers.Authorization==="Bearer ensayo" && serverClose?serverClose:{turno:null});
  }
  if(url.endsWith("/turno")){
    if(failTurn)throw Error("Conexión perdida");
    return response({turno:shiftOpen?mockShift:null,esperado:serverCash,pagos:{tarjeta:12000+serverCard},devoluciones:{tarjeta:12000}});
  }
  if(url.endsWith("/turnos/cerrar")){
    closingCalls.push({key:o.headers["Idempotency-Key"],body:o.body});
    if(dropClose){dropClose=false;throw Error("Conexión perdida");}
    const b=JSON.parse(o.body);
    if(changeBeforeClose){changeBeforeClose=false;serverCash-=500;serverCard+=3000;}
    if(("expected_cash" in b && b.expected_cash!==serverCash) || ("expected_card" in b && b.expected_card!==serverCard)){
      return {ok:false,status:409,json:async()=>({turno_modificado:true,error:"El turno cambió. Vuelva a confirmar."})};
    }
    shiftOpen=false;
    const terminal=b.terminal_total==null?null:{esperado:serverCard,reportado:b.terminal_total,diferencia:b.terminal_total-serverCard,referencia:b.terminal_referencia||null};
    serverClose={turno:{...mockShift,opening:10000,counted:b.counted,opened:"2026-11-27T15:01:00Z",closed:"2026-11-28T02:15:02Z"},
      pagos:{efectivo:15000,tarjeta:12000+serverCard},devoluciones:{efectivo:3000,tarjeta:12000},movimientos_efectivo:serverCash-22000,
      esperado:serverCash,diferencia:b.counted-serverCash,terminal,...(b.desglose_efectivo?{desglose_efectivo:b.desglose_efectivo}:{})};
    return response(serverClose);
  }
  if(url.includes("/catalogo?")){
    assert(url.includes("preferir_codigo=1"),"La lectura prioriza el código exacto");
    if(url.includes("q=AUSENTE"))return response([]);
    if(concurrent)return new Promise(resolve=>lookups.push(rows=>resolve(response(rows))));
    return response([unit]);
  }
  if(url.endsWith("/ventas")){
    calls.push({key:o.headers["Idempotency-Key"],body:o.body});
    if(drop){drop=false;throw Error("Conexión perdida");}
    const sale=JSON.parse(o.body),received=sale.efectivo_recibido;
    return response(received==null?ticket:{...ticket,efectivo_recibido:received,cambio:received-sale.payments.efectivo});
  }
  throw Error("Ruta imprevista");
}
function response(d){return {ok:true,json:async()=>d};}
load("web/mesa_nav.js");
load("web/etiquetas.js");
const ticketCode=window.AnaquelTicketBarcode;
for(const [id,encoded] of [
  ["00000000-0000-0000-0000-000000000000","0".repeat(40)],
  ["00000000-0000-0000-0000-000000000001","0".repeat(39)+"1"],
  ["ffffffff-ffff-ffff-ffff-ffffffffffff","0340282366920938463463374607431768211455"]
]){
  if(ticketCode.encode(id)!==encoded || ticketCode.decode(encoded)!==id || ticketCode.lookup(encoded)!==id)throw Error("Codificación de folio incorrecta");
}
if(ticketCode.decode("0340282366920938463463374607431768211456")!==null || ticketCode.encode("folio-antiguo")!==null ||
  ticketCode.lookup(" folio-antiguo ")!=="folio-antiguo")throw Error("Límites del folio de venta incorrectos");

for(const main of ["Anaquel","Sucursal principal","Anaquel · Sucursal de ejemplo","Anaquel · Ensayo"]){
  if(window.MesaNav.stockZone(main)!==null || window.MesaNav.transferZone(main)!=="Inventario principal")throw Error("Inventario principal o zona incorrectos");
}
if(window.MesaNav.receiptContext("Anaquel · Ensayo",true)!=="Entorno de ensayo" || window.MesaNav.receiptContext("Anaquel · Sucursal de ejemplo")!==null ||
  window.MesaNav.transferZone("Bodega")!=="Bodega" || window.MesaNav.receiptContext("Bodega",true)!=="Zona de inventario: Bodega")throw Error("Origen del comprobante incorrecto");
const field=id=>document.getElementById(id);
function assert(v,m){if(!v)throw Error(m);}
function scan(q){field("q").value=q;return field("search").fire("submit");}
field("card").value="0";
load("web/arqueo.js");
load("web/tarjetas.js");
load("web/caja.js");
assert(cardTypes.slip(" #000000000001 ")==="#000000000001" && cardTypes.slip("ÁÉ-7:63/1")==="ÁÉ-7:63/1","Formatos de folio admitidos");
for(const bad of ["12:3456/7890#123","a".repeat(65),"...","@cliente"]){
  let rejected=false;try{cardTypes.slip(bad);}catch{rejected=true;}
  assert(rejected,"Se rechaza un folio inválido");
}
assert(!("referencia_terminal" in cardTypes.slipFields(0,"VTA-1")) && !("referencia_terminal" in cardTypes.slipFields(100,"   ")),"Se omite el folio sin tarjeta o vacío");
async function test(){
  field("token").value="ensayo";
  await field("auth").fire("submit");
  assert(field("charge").disabled,"Sin ejemplares no se puede cobrar");
  concurrent=true;
  const first=scan("L01"),second=scan("L01");
  assert(field("q").value==="","Lector listo durante búsqueda");
  lookups[1]([unit]);await second;
  assert(field("charge").disabled,"Cobro espera a todos los escaneos");
  lookups[0]([unit]);await first;
  concurrent=false;
  assert(field("itemCount").textContent==="2 ejemplares" && !field("charge").disabled,"Dos escaneos rápidos se contabilizan");
  let unlock;
  navigator.locks={request:(_name,work)=>new Promise(resolve=>{unlock=()=>resolve(work());})};
  const notAdmitted=scan("AUSENTE");
  assert(field("charge").disabled && field("shiftButton").disabled,"Se bloquea desde el Enter, antes de adquirir el cerrojo");
  assert([...storage.values()].some(v=>v.includes("AUSENTE")),"La lectura pendiente de admisión ya está guardada");
  await field("payment").fire("submit");await field("count").fire("submit");
  assert(!calls.length && !closingCalls.length && field("status").textContent.includes("lecturas"),"Un envío directo tampoco omite la lectura");
  delete navigator.locks;
  await window.cashWorkspace.enter("ensayo");
  await unlock();await notAdmitted;
  assert(field("scanState").textContent.includes("Sin coincidencias para AUSENTE") && field("itemCount").textContent==="2 ejemplares","Reabrir la caja recupera incluso la lectura anterior al cerrojo");
  await field("matches").children.find(b=>Object.hasOwn(b.attrs,"data-scan-discard")).onclick();
  assert(!field("charge").disabled && ![...storage.values()].some(v=>v.includes("AUSENTE")),"Descartar retira sólo la lectura ausente al reabrir");
  const controls=()=>field("cart").children[0].children[0].children[2].children;
  let startPayment;
  navigator.locks={request:(_key,_options,work)=>new Promise((resolve,reject)=>{startPayment=()=>work(true).then(resolve,reject);})};
  const stalePayment=field("payment").fire("submit");
  controls()[0].onclick();
  delete navigator.locks;
  await startPayment();await stalePayment;
  assert(!calls.length && field("status").textContent.includes("cambió"),"El cuerpo armado antes de adquirir el cerrojo no puede cobrar un carrito ya modificado");
  controls()[2].onclick();
  assert(controls()[2].disabled,"El botón de añadir respeta el último ejemplar disponible");
  controls()[0].onclick();assert(field("itemCount").textContent==="1 ejemplar","Restar una unidad en la línea");
  controls()[2].onclick();assert(field("itemCount").textContent==="2 ejemplares","Añadir una unidad en la línea");
  await scan("L01");
  assert(field("scanState").textContent.includes("2 disponibles") && field("itemCount").textContent==="2 ejemplares","Límite de stock");
  assert(field("charge").disabled && field("shiftButton").disabled,"Un escaneo con stock insuficiente sigue pendiente");
  await field("matches").children.find(b=>Object.hasOwn(b.attrs,"data-scan-discard")).onclick();
  assert(!field("charge").disabled,"Se puede cobrar tras descartar explícitamente la lectura");
  await field("modeCard").fire("change");
  field("tendered").value="99";assert(amounts().received===null,"un importe oculto no se registra con tarjeta");field("tendered").value="";
  assert(field("cashField").hidden && field("cardField").hidden && field("change").textContent.includes("tarjeta"),"Tarjeta por el total");
  field("saleSlipReference").value="VTA-ANTERIOR";await field("saleSlipReference").fire("input");
  await field("modeCash").fire("change");
  assert(field("saleSlipField").hidden && field("saleSlipReference").value==="" && ![...storage.values()].some(v=>v.includes("VTA-ANTERIOR")),"Pasar a efectivo borra el folio anterior del carrito");
  assert(amounts().received===null && !field("change").textContent.includes("Cambio"),"el importe vacío no presupone entrega exacta");
  await field("modeSplit").fire("change");
  assert(!field("cardField").hidden && !field("cashField").hidden && field("charge").disabled,"Mixto exige importe");
  field("cardType").value="credito";await field("cardType").fire("change");
  field("card").value="100";await field("card").fire("input");
  field("tendered").value="150";await field("tendered").fire("input");
  assert(field("charge").disabled && field("change").textContent.includes("Faltan"),"Efectivo insuficiente");
  field("tendered").value="250";await field("tendered").fire("input");
  events.keydown({key:"F4",preventDefault(){}});
  assert(focused==="charge","F4 enfoca cobro");
  assert(!field("saleSlipField").hidden,"Folio visible con importe positivo en tarjeta");
  const pan="1234-5678-9012-3456";
  field("saleSlipReference").value=pan;await field("saleSlipReference").fire("input");
  assert(field("charge").disabled && ![...storage.values()].some(v=>v.includes(pan)),"La entrada inválida no se guarda ni habilita el cobro");
  field("saleSlipReference").value=" 000000000042 ";await field("saleSlipReference").fire("input");
  assert(!field("charge").disabled,"RRN de doce dígitos válido incluso con ceros iniciales");
  await field("payment").fire("submit");
  assert(field("recoveryText").textContent.includes("Voucher de cobro 000000000042"),"La recuperación identifica el voucher");
  assert(!field("retry").hidden && field("checkout").hidden && field("drawerMenu").hidden && focused==="retry","Operación pendiente bloquea movimientos de caja");
  failTurn=true;
  await field("retry").fire("click");
  assert(calls.length===2 && calls[0].key===calls[1].key && calls[0].body===calls[1].body,"Reintento idéntico");
  const payload=JSON.parse(calls[0].body);
  assert(payload.items[0].quantity===2 && payload.payments.efectivo===20000 && payload.payments.tarjeta===10000,"Cobro dividido correcto");
  assert(payload.efectivo_recibido===25000 && ["Efectivo $200.00","Efectivo recibido $250.00","Cambio $50.00"].every(label=>field("paper").textContent.includes(label)),"el ticket recuperado distingue el efectivo cobrado, el entregado y el cambio");
  assert(!window.AnaquelTicketBarcode.saleText(ticket,mxn).includes("Cambio") && !window.AnaquelTicketBarcode.saleText({...ticket,efectivo_recibido:null,cambio:null},mxn).includes("Efectivo recibido"),"sin importes inventados en tickets anteriores");
  assert(window.AnaquelTicketBarcode.saleText({...ticket,efectivo_recibido:20000,cambio:0},mxn).includes("Cambio $0.00"),"se imprime el cambio cero expresamente registrado");
  assert(payload.referencia_terminal==="000000000042" && field("paper").textContent.includes("Voucher de cobro 000000000042") && field("saleSlipReference").value==="","Voucher conservado al reintentar y limpio para el siguiente cobro");
  assert(payload.tarjeta_tipo==="credito" && field("paper").textContent.includes("Tarjeta de crédito") && field("cardType").value==="", "Crédito conservado en reintento, visible en ticket y limpio al terminar");
  assert(field("ticket").attrs["data-preview"]==="false","El ticket deja libre el espacio para la siguiente venta");
  await field("togglePaper").fire("click");
  assert(field("ticket").attrs["data-preview"]==="true","El cajero puede consultar el ticket completo");
  assert(field("paper").textContent.startsWith("Anaquel\nFolio "),"El ticket lleva el nombre de la librería");
  assert(!field("ticket").hidden && field("retry").hidden && !field("sync").hidden && field("checkout").hidden && focused==="sync","Venta confirmada y turno pendiente de actualizar");
  assert(field("status").textContent.includes("Cambio"),"El cambio se conserva después de recuperar");
  failTurn=false;await field("sync").fire("click");
  assert(!field("checkout").hidden && field("charge").disabled && field("itemCount").textContent==="0 ejemplares" && focused==="q","Lista para siguiente venta sin repetir cobro");
  assert(calls.length===2,"Actualizar turno no repite la venta");
  assert(field("terminalNet").textContent.includes("-$40.00") && field("terminalBasis").textContent.includes("$120.00"),"El neto de tarjetas incluye los reembolsos");
  field("cash").value="202";await field("cash").fire("input");
  assert(field("cashVariance").textContent.includes("+$2.00"),"Vista previa de diferencia de efectivo");
  field("terminalCompare").checked=true;await field("terminalCompare").fire("change");
  assert(field("shiftButton").disabled && focused==="terminalTotal" && !field("terminalEntry").hidden,"El cotejo no trata el campo vacío como cero");
  field("terminalTotal").value="-42,50";await field("terminalTotal").fire("input");
  assert(field("terminalVariance").textContent.includes("-$2.50") && !field("shiftButton").disabled,"Diferencia negativa con corte negativo");
  for(const ref of ["0000 0000 0000","/Lote"]){
    field("terminalReference").value=ref;await field("terminalReference").fire("input");
    await field("count").fire("submit");
    assert(field("shiftButton").disabled && closingCalls.length===0,"Referencia inválida no se envía ni se guarda");
  }
  field("terminalReference").value=" Lote-47 ";await field("terminalReference").fire("input");
  field("count").handlers.keydown({key:"Enter",target:field("terminalTotal"),preventDefault(){}});
  assert(focused==="terminalReference" && !closingCalls.length,"Intro en el monto permite revisar antes de cerrar");
  field("count").handlers.keydown({key:"Enter",target:field("terminalReference"),preventDefault(){}});
  assert(focused==="shiftButton" && !closingCalls.length,"Confirmación explícita por teclado");
  dropClose=true;await field("count").fire("submit");
  assert(field("recoveryText").textContent.includes("-$42.50") && !field("retry").hidden,"El cierre pendiente muestra el monto original");
  await field("retry").fire("click");
  assert(closingCalls.length===2 && closingCalls[1].key===closingCalls[0].key && closingCalls[1].body===closingCalls[0].body,"Recuperación con clave y conteos originales");
  const close=JSON.parse(closingCalls[1].body);
  assert(close.counted===20200 && close.terminal_total===-4250 && close.terminal_referencia==="Lote-47","Cierre envía pesos convertidos en centavos y folio");
  assert(field("status").textContent.includes("-$2.50") && field("terminalSection").hidden && !field("terminalCompare").checked && field("terminalReference").value==="","Cierre confirma diferencias y limpia el lote");
  const slip=field("closingPaper").textContent,salesText=field("paper").textContent;
  assert(!field("closingSlip").hidden && prints.length===0,"El comprobante queda disponible sin imprimir automáticamente");
  for(const txt of ["Folio de turno: shift","Cajero: Prueba","Zona de inventario: Ensayo","Apertura:","Cierre:","Fondo inicial $100.00","Cobros en efectivo $150.00","Reembolsos en efectivo $30.00","Otras entradas y salidas -$20.00","Efectivo esperado $200.00","Efectivo contado $202.00","Diferencia de efectivo +$2.00","Cobros con tarjeta $80.00","Reembolsos en tarjeta $120.00","Tarjeta neta registrada -$40.00","Total de la terminal -$42.50","Referencia de lote: Lote-47","Diferencia de terminal -$2.50"])assert(slip.includes(txt),"Falta "+txt);
  await field("viewClosingSlip").fire("click");
  assert(field("closingSlip").attrs["data-preview"]==="true" && field("paper").textContent===salesText,"Comprobante visible sin cambiar el ticket");
  await field("printClosingSlip").fire("click");await field("print").fire("click");
  assert(prints.join(",")==="close,sale","Impresión del cierre y del ticket por separado");
  shiftOpen=true;mockShift.id="shift-next";await window.cashWorkspace.refresh();
  assert(field("closingPaper").textContent===slip && field("closingSlipMeta").textContent.includes("Folio shift"),"El cierre conserva su folio con el turno siguiente abierto");
  field("cash").value="200";field("terminalCompare").checked=true;await field("terminalCompare").fire("change");
  field("terminalTotal").value="0";await field("terminalTotal").fire("input");
  assert(!field("shiftButton").disabled && field("terminalVariance").textContent.includes("+$40.00"),"Cero informado es distinto de no comparar");
  await field("count").fire("submit");
  const zero=JSON.parse(closingCalls[2].body);
  assert(field("closingPaper").textContent.includes("Total de la terminal $0.00"),"El comprobante conserva total terminal cero");
  assert(zero.terminal_total===0 && !("terminal_referencia" in zero),"Cero explícito sin referencia");
  shiftOpen=true;await window.cashWorkspace.refresh();field("cash").value="200";
  await field("count").fire("submit");
  const cashClose=JSON.parse(closingCalls[3].body);
  assert(field("closingPaper").textContent.includes("Sin cotejo de terminal") && !field("closingPaper").textContent.includes("Referencia de lote"),"El comprobante distingue una terminal sin cotejo");
  assert(!("terminal_total" in cashClose) && !("terminal_referencia" in cashClose) && cashClose.expected_cash===serverCash && !("expected_card" in cashClose),"El cierre sólo con efectivo verifica el saldo revisado");
  shiftOpen=true;await window.cashWorkspace.refresh();
  field("cash").value="200";field("terminalCompare").checked=true;await field("terminalCompare").fire("change");
  field("terminalTotal").value="-38";field("terminalReference").value="Turno-18";await field("terminalReference").fire("input");
  changeBeforeClose=true;failTurn=true;await field("count").fire("submit");
  assert(shiftOpen && closingCalls.length===5 && field("retry").hidden && !field("sync").hidden,"El conflicto retira el envío obsoleto y sólo permite actualizar");
  const stale=JSON.parse(closingCalls[4].body);
  assert(stale.expected_cash===20000 && stale.expected_card===-4000,"El envío compara con ambos valores revisados");
  failTurn=false;await field("sync").fire("click");
  assert(shiftOpen && closingCalls.length===5 && field("shiftMenu").open && !field("closeReviewNotice").hidden && focused==="cash","Actualizar exige revisar el turno sin cerrarlo automáticamente");
  assert(field("cash").value==="200.00" && field("terminalTotal").value==="-38.00" && field("terminalReference").value==="Turno-18","Se restablecen ambos conteos y la referencia originales");
  assert(field("cashVariance").textContent.includes("+$5.00") && field("terminalVariance").textContent.includes("-$28.00"),"Ambas diferencias se calculan con el turno actualizado");
  await field("count").fire("submit");
  const approved=JSON.parse(closingCalls[5].body);
  assert(!shiftOpen && closingCalls[5].key!==closingCalls[4].key && approved.expected_cash===19500 && approved.expected_card===-1000 && approved.terminal_total===-3800,"La nueva confirmación usa cifras actuales y su propia clave");
  assert(field("closeReviewNotice").hidden && ![...storage.keys()].some(key=>key.endsWith("/revisar-cierre")),"La confirmación elimina el conteo para revisión");
  const accountPaper=field("closingPaper").textContent,lookupsBefore=readsLastClose;
  await window.cashWorkspace.enter("ensayo","sesion-nueva");
  await field("lastClosingSlip").fire("click");
  assert(readsLastClose>=lookupsBefore+2 && field("closingPaper").textContent===accountPaper && field("viewClosingSlip").attrs["aria-expanded"]==="true","Reingreso y consulta manual recuperan el comprobante confirmado del servidor");
  await window.cashWorkspace.enter("otra-caja","otra-caja");
  await field("lastClosingSlip").fire("click");
  assert(field("closingSlip").hidden && !field("closingPaper").textContent && field("closingLookupStatus").textContent.includes("Todavía no"),"Otra cuenta sin cierres no conserva los datos de la anterior");
  shiftOpen=true;await window.cashWorkspace.refresh();
  const mode=field("denominationMode"),empty=field("denominationZero"),piece=n=>denominationInputs.get(n);
  const toggle=async enabled=>{mode.checked=enabled;await mode.fire("change");};
  field("cash").value="193";await toggle(true);
  assert(field("cash").disabled && !field("cash").value && field("shiftButton").disabled,"El total escrito no se hereda en el desglose vacío");
  const start=closingCalls.length;
  await field("count").fire("submit");assert(closingCalls.length===start,"Desglose sin revisar bloqueado incluso al enviar el formulario");
  for(const bad of ["1.5","-1","1e3","999999999"]){
    piece(100000).value=bad;await piece(100000).fire("input");assert(field("shiftButton").disabled,"Cantidad inválida o fuera de límite");
  }
  piece(100000).value="";piece(2000).value="2";await piece(2000).fire("input");
  assert(empty.disabled && field("denominationTotal").textContent.includes("$40.00"),"Billete y moneda de veinte se suman una sola vez");
  await toggle(false);assert(!field("cash").value && !piece(2000).value,"Cambiar de modalidad descarta las cifras anteriores");
  await toggle(true);empty.checked=true;await empty.fire("change");await field("count").fire("submit");
  const countedZero=JSON.parse(closingCalls[start].body);
  assert(countedZero.counted===0 && JSON.stringify(countedZero.desglose_efectivo)==="{}" && !("terminal_total" in countedZero) && field("closingPaper").textContent.includes("Sin efectivo"),"Cero explícito distinto del cierre manual");
  shiftOpen=true;await window.cashWorkspace.refresh();await toggle(true);
  piece(5).value="3";piece(20000).value="1";await piece(5).fire("input");
  changeBeforeClose=true;await field("count").fire("submit");
  assert(shiftOpen && mode.checked && !field("terminalCompare").checked && piece(5).value==="3" && piece(20000).value==="1","El recuento de efectivo conserva piezas sin activar la terminal");
  dropClose=true;await field("count").fire("submit");await field("retry").fire("click");
  const attempts=closingCalls.slice(-2),pieces=JSON.parse(attempts[1].body);
  assert(attempts[0].key===attempts[1].key && attempts[0].body===attempts[1].body && pieces.counted===20015 && pieces.desglose_efectivo["5"]===3 && pieces.desglose_efectivo["20000"]===1,"El reintento conserva el desglose en centavos y el total");
  assert(field("closingPaper").textContent.includes("$0.05 × 3 = $0.15"),"Comprobante con denominación, piezas y subtotal");
  shiftOpen=true;await window.cashWorkspace.refresh();
  field("direction").value="salida";field("drawerReason").value=cashRecord.motivo;field("drawerAmount").value="55";
  await field("drawer").fire("submit");
  assert(!cashReads.length && field("cashEntrySlip").hidden && field("recoveryText").textContent.includes("Salida de efectivo por $55.00 pendiente"),"respuesta incierta sin comprobante");
  await field("retry").fire("click");
  assert(cashWrites.length===2 && cashWrites[0].key===cashWrites[1].key && cashWrites[0].body===cashWrites[1].body && cashReads.length===1,"recupera el mismo movimiento y obtiene su comprobante por folio");
  assert(field("cashEntryFolio").value===cashRecord.id && field("printCashEntry").disabled && !field("readCashEntry").hidden && field("retry").hidden,"el fallo de lectura no reabre la operación");
  cashEntryReadError=false;await field("readCashEntry").fire("click");
  const paper=field("cashEntryPaper").textContent;
  assert(!field("printCashEntry").disabled && ["Comprobante de salida de efectivo","-$55.00","Cajero: Caja ficticia","Registró: Gerencia","Folio Caja-0007","Turno shift",cashRecord.motivo].every(s=>paper.includes(s)),"documento recuperado con datos confirmados");
  assert(window.AnaquelTicketBarcode.cashEntryText({...cashRecord,tipo:"entrada",importe_centavos:5500},mxn).includes("+$55.00"),"entrada con signo positivo");
  field("cashEntryFolio").value=cashRecord.id;await field("cashEntryLookup").fire("submit");
  assert(!field("printCashEntry").disabled && cashReads.at(-1).endsWith("/Caja-0007"),"folio anterior conservado al buscar");
  field("cashEntryFolio").value="AJENO";await field("cashEntryLookup").fire("submit");
  assert(field("printCashEntry").disabled && !field("cashEntryPaper").textContent && cashWrites.length===2 && field("cashEntryMeta").textContent.includes("Sin acceso."),"consultar otro folio no deja imprimible el movimiento anterior");
  let lost=false;
  try{await window.cashWorkspace.refund(ticket.id,"item",1,{efectivo:5000,tarjeta:10000},refundRecord.reason,"DEV-01");}catch{lost=true;}
  assert(lost && !refundReads.length && field("cashEntrySlip").hidden && field("recoveryText").textContent.includes("Devolución pendiente"),"acuse perdido sin comprobante prematuro");
  await field("retry").fire("click");
  assert(refundWrites.length===2 && JSON.stringify(refundWrites[0])===JSON.stringify(refundWrites[1]) && refundReads.length===1 && field("retry").hidden && !field("readCashEntry").hidden && field("printCashEntry").disabled,"un reembolso recuperado, con consulta independiente");
  failedRefundRead=false;await field("readCashEntry").fire("click");
  const content=field("cashEntryPaper").textContent;
  assert(["Comprobante de devolución",refundRecord.id,"Ticket de origen ticket","Libro de ensayo","Código: L01","1 × $150.00","Total devuelto (MXN) $150.00","Efectivo $50.00","Tarjeta de crédito $100.00","Voucher de devolución DEV-01"].every(s=>content.includes(s)) &&
    [refundRecord.reason,refundRecord.cashier,"000000000042","Turno"].every(s=>!content.includes(s)),"sólo datos del comprobante del cliente y voucher de devolución");
  shiftOpen=false;await window.cashWorkspace.refresh();
  field("findTicket").open=true;field("folio").value=ticketCode.encode(refundRecord.id);await field("folio").fire("input");
  failedSaleRead=true;await field("receiptSearch").fire("submit");
  assert(refundReads.length===2 && field("cashEntrySlip").hidden,"un error de red al consultar venta no se interpreta como devolución");
  failedSaleRead=false;await field("receiptSearch").fire("submit");
  assert(refundReads.length===3 && field("folio").value===refundRecord.id && field("cashEntryPaper").textContent===content && !field("printCashEntry").disabled && refundWrites.length===2,"folio de devolución escaneado tras cerrar el turno: mismo comprobante sin escritura");
  field("findTicket").open=true;field("folio").value="ticket";await field("folio").fire("input");await field("receiptSearch").fire("submit");
  assert(refundReads.length===3 && saleReads.at(-1).endsWith("/ticket") && !field("ticket").hidden,"la búsqueda de ticket ordinario hace sólo su consulta de venta");
  field("findTicket").open=true;field("folio").value="inexistente";await field("receiptSearch").fire("submit");
  assert(field("status").textContent==="No se encontró una venta ni una devolución con ese folio." && field("cashEntrySlip").hidden && field("printCashEntry").disabled && field("readCashEntry").hidden,"dos folios ausentes producen un solo mensaje sin sugerir un reembolso");
  failedRefundRead=true;await field("receiptSearch").fire("submit");
  assert(field("status").textContent.includes("conexión") && field("cashEntrySlip").hidden && field("findTicket").open,"una lectura de devolución interrumpida conserva la búsqueda y muestra el error real");
  field("folio").value="denegada";const readsBefore=refundReads.length;await field("receiptSearch").fire("submit");
  assert(field("status").textContent==="Acceso denegado." && refundReads.length===readsBefore,"exclusivamente el código de venta ausente habilita la consulta de devolución");
  print("Venta, recuperación, arqueo y comprobantes de ticket, cierre, efectivo y devolución verificados.");
}
test().catch(e=>{print(e.message,e.stack);quit(1);});
