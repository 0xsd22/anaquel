"use strict";
const el = id => document.getElementById(id);
const practiceCheckout=window.AnaquelTicketBarcode.practice;
const practiceBadge=el("cashPractice");
if(practiceBadge)practiceBadge.hidden=!practiceCheckout;
if(!practiceCheckout && el("submitRefund"))el("submitRefund").textContent="Registrar devolución";
const currency = new Intl.NumberFormat("es-MX", {style:"currency", currency:"MXN"});
const mxn = amount => amount==null ? "Precio por verificar" : currency.format(amount / 100);
let token = "", slot = "", shift = null, lastReceipt = null, cashMember=null;
let cart = new Map(), paymentMode = "efectivo", sending = false, syncNeeded = false;
const priceRequests=[];
let firstStockAction=null;
const stockChecks=new WeakMap();
let expectedCash=0,expectedCard=0,reviewedShift=null;
let closeLookupRevision=0,lastClosedId=null,closingExpanded=false;
const arrivals=new Map();
let lastReadingTime=0;
let readings=[], displayedHead=null, displayedState="", receiptExpanded=false;
cardTypes.setup(el("cardType"));

function availability(units) {
  if (units < 0) return "Déficit de "+Math.abs(units)+" · sin unidades para venta";
  if (units === 0) return "Agotado";
  if (units === 1) return "Último ejemplar";
  return units+" disponibles";
}

function cents(text) {

  const value = text.trim();
  if (!/^\d{1,7}(\.\d{1,2})?$/.test(value)) throw Error("Use pesos y hasta dos decimales.");
  const [whole, fraction=""] = value.split(".");
  return Number(whole) * 100 + Number(fraction.padEnd(2,"0"));
}

function signedMoney(amount) {
  return (amount>0?"+":"")+mxn(amount);
}

const denominationValues=[100000,50000,20000,10000,5000,2000,1000,500,200,100,50,20,10,5];
const denominationInputs=new Map();
for(const value of denominationValues){
  const label=document.createElement("label"),input=document.createElement("input");
  label.textContent=value>=100?"$"+(value/100):mxn(value);
  input.type="text";input.inputMode="numeric";input.pattern="[0-9]{1,9}";input.maxLength=9;
  input.autocomplete="off";input.id="denom-"+value;
  input.setAttribute("aria-label","Piezas de "+mxn(value));
  input.addEventListener("input",previewClose);
  label.append(input);el("denominationFields").append(label);denominationInputs.set(value,input);
}
function restoreDenominations(breakdown){
  const enabled=breakdown!=null;
  el("denominationMode").checked=enabled;
  el("denominationZero").checked=enabled && !Object.keys(breakdown).length;
  for(const [value,input] of denominationInputs)input.value=enabled && breakdown[value]!=null?String(breakdown[value]):"";
}
function cashFromPieces(){
  const breakdown={};let total=0;
  for(const [value,input] of denominationInputs){
    const qty=input.value.trim();
    if(!qty)continue;
    if(!/^\d{1,9}$/.test(qty))throw Error("Indique un número entero de piezas por denominación.");
    if(!Number(qty))continue;
    breakdown[value]=Number(qty);total+=value*Number(qty);
  }
  if(total>999999999)throw Error("El efectivo contado supera $9,999,999.99.");
  if(!total && !el("denominationZero").checked)throw Error("Anote las piezas o confirme que no hay efectivo.");
  return {counted:total,desglose_efectivo:breakdown,expected_cash:expectedCash};
}

function validBatchReference(ref) {
  return !ref || (/^[\p{L}0-9][\p{L}0-9 ._/-]{0,39}$/u.test(ref) && !/\d{12}/.test(ref.replace(/[ ._/-]/g,"")));
}

function terminalFields() {
  if(!el("terminalCompare").checked)return {};
  const text=el("terminalTotal").value.trim().replace(",",".");
  if(!/^-?\d{1,7}(?:\.\d{1,2})?$/.test(text))throw Error("Indique el neto de la terminal en pesos, con hasta dos decimales.");
  const value=text.startsWith("-")?-cents(text.slice(1)):cents(text);
  const ref=el("terminalReference").value.trim();
  if(!validBatchReference(ref))throw Error("Use una referencia de lote de hasta 40 caracteres. Omita números de tarjeta o cuenta.");
  const fields={terminal_total:value,expected_cash:expectedCash,expected_card:expectedCard};
  if(ref)fields.terminal_referencia=ref;
  return fields;
}

function showVariance(id,label,value) {
  const output=el(id);
  output.textContent=label+" "+signedMoney(value);
  output.setAttribute("data-difference",String(value!==0));
}

function showCashBasis(info,changedShift){
  const panel=el("cashBasis"),list=el("cashBasisRows");
  panel.hidden=!info.turno;
  if(changedShift)panel.open=false;
  list.replaceChildren();
  if(!info.turno)return;
  for(const [key,label,value] of shiftCash.basis(info)){
    const term=document.createElement("dt"),amount=document.createElement("dd");
    term.textContent=label;
    amount.setAttribute("data-cash-component",key);
    amount.setAttribute("data-value",String(value));
    amount.textContent=(key==="total" || key==="opening"?mxn:signedMoney)(value || 0);
    list.append(term,amount);
  }
}

function previewClose() {
  const active=!!shift,compare=active && el("terminalCompare").checked;
  el("terminalSection").hidden=!active;
  el("terminalEntry").hidden=!compare;
  el("terminalTotal").required=compare;
  el("terminalTotal").disabled=el("terminalReference").disabled=!compare;
  const pieces=active && el("denominationMode").checked;
  el("denominationChoice").hidden=!active;el("denominationEntry").hidden=!pieces;
  el("cash").required=!pieces;el("cash").disabled=el("cash").hidden=el("cashLabel").hidden=pieces;
  el("denominationZero").disabled=!pieces || Array.from(denominationInputs.values()).some(input=>input.value!=="" && !/^0+$/.test(input.value));
  for(const input of denominationInputs.values())input.disabled=!pieces || el("denominationZero").checked;
  el("cashVariance").hidden=!active;
  el("cashVariance").textContent="";
  el("shiftButton").disabled=active && (readings.length>0 || arrivals.size>0);
  if(pieces){
    try{
      const value=cashFromPieces().counted;
      el("denominationTotal").textContent="Efectivo contado "+mxn(value);
      showVariance("cashVariance","Diferencia de efectivo",value-expectedCash);
    }catch(error){el("denominationTotal").textContent=error.message;el("shiftButton").disabled=true;}
  }else if(active && el("cash").value.trim()){
    try{showVariance("cashVariance","Diferencia de efectivo",cents(el("cash").value)-expectedCash);}
    catch{el("cashVariance").textContent="Use pesos y hasta dos decimales.";}
  }
  el("terminalVariance").textContent="";
  if(compare){
    try{showVariance("terminalVariance","Diferencia de terminal",terminalFields().terminal_total-expectedCard);}
    catch(err){el("terminalVariance").textContent=err.message;el("shiftButton").disabled=true;}
  }
}

async function api(path, options={}) {
  const deadline=AbortSignal.timeout(12000);
  const signal=options.signal?AbortSignal.any([options.signal,deadline]):deadline;
  let response,data;
  try {
    response = await fetch("/api/v1/"+path, {
      ...options, signal, headers:{Authorization:"Bearer "+token,"Content-Type":"application/json",...options.headers}
    });
    data = await response.json();
  } catch (err) {
    if(options.signal?.aborted)throw err;
    if(deadline.aborted)throw Error("La caja tardó en responder. Compruebe la conexión y reintente.");
    throw Error(response?"La caja no recibió una respuesta completa.":"Se perdió la conexión con la caja.");
  }
  if (!response.ok) {
    const err = Error(data.error || "El servidor rechazó la operación.");
    err.status = response.status;
    err.code=data.codigo;
    if(response.status===409 && data.existencias_insuficientes===true && typeof data.articulo==="string" &&
      Number.isSafeInteger(data.solicitadas) && Number.isSafeInteger(data.disponibles) && data.disponibles>=0 &&
      data.solicitadas>data.disponibles)err.stockConflict=data;
    err.shiftChanged=response.status===409 && data.turno_modificado===true;
    throw err;
  }
  return data;
}

function on(id, event, action) {
  el(id).addEventListener(event, async e => {
    e.preventDefault();
    try {
      el("status").textContent = "";el("status").setAttribute("data-level","");
      await action(e);
    } catch (err) {
      el("status").textContent = err.message;
    }
  });
}

function pending() {
  const raw = localStorage.getItem(slot+"/pendiente");
  return raw ? JSON.parse(raw) : null;
}

function total() {
  return Array.from(cart.values()).reduce((sum,line) => sum + line.quantity * line.book.price, 0);
}

function amounts() {
  const amount = total();
  const card = paymentMode === "tarjeta" ? amount : paymentMode === "mixto" ? cents(el("card").value) : 0;
  if (card > amount) throw Error("El importe de tarjeta supera el total.");
  if (paymentMode === "mixto" && amount > 0 && (card === 0 || card === amount)) {
    throw Error("Indique cuánto se paga con tarjeta. El resto se cobrará en efectivo.");
  }
  const cash = amount - card;
  const received = cash>0 && el("tendered").value.trim() ? cents(el("tendered").value) : null;
  return {card,cash,received,change:received==null?0:received-cash};
}

function slipVisible(field,input,visible) {
  el(field).hidden=el(input).disabled=!visible;
  if(!visible)el(input).value="";
}
function refundSlipVisible(){
  let positive=false;
  try{positive=cents(el("refundCard").value)>0;}catch{}
  slipVisible("refundSlipField","refundSlipReference",positive);
}
function updatePayment() {
  el("cardField").hidden = paymentMode !== "mixto";
  el("cardTypeField").hidden = paymentMode === "efectivo";
  el("cashField").hidden = paymentMode === "tarjeta";
  let ready = false,hasCard=false;
  try {
    const {card,cash,received,change} = amounts();
    hasCard=card>0;
    if(hasCard)cardTypes.slip(el("saleSlipReference").value);
    ready = change >= 0;
    if (!cart.size) el("change").textContent = "";
    else if (paymentMode === "tarjeta") el("change").textContent = "A "+cardTypes.label(el("cardType").value).toLowerCase()+(practiceCheckout?" de prueba ":" ")+mxn(card);
    else el("change").textContent = "En efectivo "+mxn(cash) + (received==null?"":ready ? " · Cambio "+mxn(change) : " · Faltan "+mxn(-change));
  } catch (err) {
    el("change").textContent = err.message;
  }
  slipVisible("saleSlipField","saleSlipReference",hasCard);
  el("charge").disabled = !cart.size || !!firstStockAction || !ready || readings.length>0 || arrivals.size>0 || priceRequests.length>0 || sending || syncNeeded;
}

function paymentDraft(){
  let ref="";
  try{ref=cardTypes.slip(el("saleSlipReference").value);}catch{}
  return {mode:paymentMode,type:el("cardType").value,card:el("card").value,received:el("tendered").value,...(ref?{referencia_terminal:ref}:{})};
}
function restorePayment(draft){
  const modes={efectivo:"modeCash",tarjeta:"modeCard",mixto:"modeSplit"};
  paymentMode=draft && Object.hasOwn(modes,draft.mode)?draft.mode:"efectivo";
  el(modes[paymentMode]).checked=true;
  el("cardType").value=["debito","credito"].includes(draft?.type)?draft.type:"";
  el("saleSlipReference").value=paymentMode==="efectivo"?"":(draft?.referencia_terminal||"");
  el("card").value=draft?.card??"0";el("tendered").value=draft?.received??"";
}
function paymentChanged(){
  updatePayment();
  if(!shift || !cart.size || sending || pending())return;
  const saved=JSON.parse(localStorage.getItem(slot+"/carrito")||"null");
  if(saved?.shift!==shift.id || JSON.stringify(saved.lines)!==JSON.stringify(Array.from(cart.values())))return;
  saved.payment=paymentDraft();localStorage.setItem(slot+"/carrito",JSON.stringify(saved));
}

function noteStockConflict(cmd,conflict){
  if(cmd.path!=="ventas" || shift?.id!==cmd.body.shift || pending()?.key!==cmd.key)return false;
  const sent=cmd.body.items.find(item=>item.book===conflict.articulo);
  const line=cart.get(conflict.articulo);
  const saved=JSON.parse(localStorage.getItem(slot+"/carrito")||"null");
  if(!line || sent?.quantity!==conflict.solicitadas || line.quantity!==sent.quantity || line.book.price!==sent.price ||
    saved?.shift!==cmd.body.shift || JSON.stringify(saved.lines)!==JSON.stringify(Array.from(cart.values())))return false;
  line.book={...line.book,quantity:conflict.disponibles};
  line.stockConflict=conflict.disponibles;
  drawCart();
  return true;
}

function reduceCartLine(bookId,quantity){
  if(sending || syncNeeded || pending())return;
  const line=cart.get(bookId);
  if(!line || quantity>=line.quantity || quantity<0)return;
  const correcting=line.stockConflict!=null;
  if(quantity===0)cart.delete(bookId);
  else{
    line.quantity=quantity;
    if(quantity<=line.stockConflict)delete line.stockConflict;
  }
  el("saleSlipReference").value="";
  drawCart();
  if(correcting){
    el("status").textContent=cart.size?"Carrito actualizado. Revise el total antes de cobrar.":"Carrito vacío.";
    if(firstStockAction){firstStockAction.focus();return;}
    if(cart.size && paymentMode==="mixto" && el("charge").disabled){el("card").focus();return;}
  }
  el("q").focus();
}

async function recheckStock(bookId,button){
  const line=cart.get(bookId),scope=slot,shiftId=shift?.id;
  if(!shiftId || !line || line.stockConflict==null || sending || syncNeeded || pending())return;
  const requested=line.quantity;
  stockChecks.set(line,button);
  button.disabled=true;button.textContent="Comprobando…";
  try{
    const current=await readBooks("/catalogo/producto?"+new URLSearchParams({id:bookId}));
    if(scope!==slot || shift?.id!==shiftId || sending || syncNeeded || pending() ||
      stockChecks.get(line)!==button || cart.get(bookId)!==line || line.quantity!==requested || line.stockConflict==null)return;
    if(current?.id!==bookId || !Number.isSafeInteger(current.quantity))throw Error("No se pudo comprobar la disponibilidad del artículo.");
    const saved=JSON.parse(localStorage.getItem(slot+"/carrito")||"null");
    if(saved?.shift!==shiftId || JSON.stringify(saved.lines)!==JSON.stringify(Array.from(cart.values())))return;
    const available=Math.max(0,current.quantity);
    line.book={...line.book,quantity:available};
    if(available>=requested)delete line.stockConflict;
    else line.stockConflict=available;
    drawCart();
    el("status").textContent=available>=requested?"Cantidad disponible. Revise el pago antes de cobrar.":
      "La cantidad disponible aún es menor que la solicitada.";
    focusRegister();
  }catch(err){
    if(scope===slot && shift?.id===shiftId && cart.get(bookId)===line && stockChecks.get(line)===button)
      el("status").textContent=err.message;
  }finally{
    button.disabled=false;button.textContent="Volver a comprobar";
  }
}

function drawCart(persist=true) {
  const list = el("cart");
  list.replaceChildren();
  let units = 0;
  firstStockAction=null;
  for (const {book,quantity,stockConflict} of cart.values()) {
    units += quantity;
    const li = document.createElement("li"), detail = document.createElement("div");
    const title = document.createElement("strong"), meta = document.createElement("small");
    title.textContent = book.title;
    const original=book.discount && Number.isSafeInteger(book.list_price) && book.list_price>book.price && !book.precio_abierto
      ? " · Precio de lista "+mxn(book.list_price) : "";
    meta.textContent = quantity+" × "+mxn(book.price)+original+(book.precio_abierto?" · Precio abierto":"")+" · "+availability(book.quantity)+" al consultar · "+book.code;
    detail.append(title,meta);
    const amount=document.createElement("strong"),controls=document.createElement("div");
    const remove=document.createElement("button"),increase=document.createElement("button"),count=document.createElement("span");
    amount.className="line-amount";amount.textContent=mxn(quantity*book.price);
    controls.className="pos-unit-controls";
    remove.type="button";remove.className="pos-unit remove";remove.textContent="−";remove.title="Quitar uno";
    remove.setAttribute("aria-label","Quitar un ejemplar de "+book.title);
    count.textContent=String(quantity);count.setAttribute("aria-label",quantity+" ejemplares");
    increase.type="button";increase.className="pos-unit";increase.textContent="+";increase.title="Añadir uno";
    increase.setAttribute("aria-label","Añadir un ejemplar de "+book.title);
    increase.disabled=quantity>=book.quantity || stockConflict!=null;
    if(book.precio_abierto)increase.setAttribute("aria-label","Añadir una unidad de "+book.title+" a "+mxn(book.price));
    increase.onclick=()=>appendUnit(book);
    remove.onclick=()=>reduceCartLine(book.id,quantity-1);
    controls.append(remove,count,increase);
    if(stockConflict!=null){
      li.setAttribute("data-stock-conflict",book.id);
      const warning=document.createElement("p"),actions=document.createElement("div");
      warning.id="stock-warning-"+book.id;warning.className="pos-stock-warning";
      warning.textContent=quantity+" en el carrito · "+stockConflict+(stockConflict===1?" disponible":" disponibles")+" en la última consulta.";
      actions.className="pos-stock-actions";
      const correction=(text,value,attr)=>{
        const button=document.createElement("button");
        button.type="button";button.className="secondary";button.textContent=text;
        button.setAttribute(attr,"");button.setAttribute("aria-label",text+" · "+book.title);
        button.setAttribute("aria-describedby",warning.id);
        button.onclick=()=>reduceCartLine(book.id,value);
        actions.append(button);
        if(!firstStockAction)firstStockAction=button;
      };
      if(stockConflict>0)correction("Dejar "+stockConflict+" en la venta",stockConflict,"data-stock-adjust");
      correction("Quitar de la venta",0,"data-stock-remove");
      const refreshButton=document.createElement("button");
      refreshButton.type="button";refreshButton.className="secondary";refreshButton.textContent="Volver a comprobar";
      refreshButton.setAttribute("data-stock-refresh","");refreshButton.setAttribute("aria-label","Volver a comprobar existencias de "+book.title);
      refreshButton.setAttribute("aria-describedby",warning.id);
      refreshButton.onclick=()=>recheckStock(book.id,refreshButton);
      actions.append(refreshButton);
      detail.append(warning,actions);
    }else detail.append(controls);
    li.append(detail,amount);
    list.append(li);
  }
  el("itemCount").textContent = units+" "+(units === 1 ? "ejemplar" : "ejemplares");
  el("total").textContent = mxn(total());
  const chargeText=el("chargeText");if(chargeText)chargeText.textContent=(units?"Cobrar "+mxn(total()):"Registrar pago")+(practiceCheckout?" de prueba":"");
  if (persist) saveCart();
  updatePayment();
}

function renderState() {
  const cmd = pending();
  const locked = sending || !!cmd || syncNeeded;
  el("checkout").hidden = !shift || locked;
  el("count").hidden = locked;
  el("shiftMenu").hidden = locked;
  el("drawerMenu").hidden = !shift || locked;
  el("refundMenu").hidden = !shift || (!window.mesaRefund && !lastReceipt) || locked;
  el("recovery").hidden = !locked;
  el("retry").hidden = !cmd || sending;
  el("pendingReceipts").hidden=sending || !["ventas","devoluciones"].includes(cmd?.path);
  el("sync").hidden = !syncNeeded || !!cmd || sending;
  let recoveryMessage="La operación sigue pendiente de confirmación. Recupérela para conocer el resultado.";
  if(cmd?.path==="turnos/efectivo"){
    recoveryMessage=(cmd.body.direction==="entrada"?"Entrada":"Salida")+" de efectivo por "+mxn(cmd.body.amount)+" pendiente de confirmación. Recupere el movimiento para conocer su folio.";
  }
  if(cmd?.path==="devoluciones")recoveryMessage="Devolución pendiente de confirmación. Recupera la operación para obtener el comprobante.";
  if(cmd?.path==="ventas" && cmd.body.tarjeta_tipo){
    recoveryMessage=cardTypes.label(cmd.body.tarjeta_tipo)+" "+mxn(cmd.body.payments.tarjeta)+" · "+recoveryMessage;
  }
  if(cmd?.body?.referencia_terminal && ["ventas","devoluciones"].includes(cmd.path)){
    const label=cmd.path==="ventas"?"Voucher de cobro":"Voucher de devolución";
    recoveryMessage=label+" "+cmd.body.referencia_terminal+" · "+recoveryMessage;
  }
  if(cmd?.path==="devoluciones/historicas/solicitudes")recoveryMessage="Solicitud de ticket anterior pendiente de confirmación. Reintente para recuperar su folio.";
  if(cmd?.path==="turnos/cerrar"){
    const terminal=cmd.body.terminal_total==null?"":" · Terminal reportada "+mxn(cmd.body.terminal_total);
    recoveryMessage="Cierre pendiente · Efectivo contado "+mxn(cmd.body.counted)+(cmd.body.desglose_efectivo?" por denominación":"")+terminal+". Recupere el cierre para conocer el resultado.";
  }
  el("recoveryText").textContent = sending ? "Registrando la operación…" :
    cmd ? recoveryMessage :
    syncNeeded ? "Actualice el turno para continuar." : "";
}

function restoreCloseReview() {
  const saved=JSON.parse(localStorage.getItem(slot+"/revisar-cierre")||"null");
  const matches=!!saved && saved.shift===shift?.id;
  el("closeReviewNotice").hidden=!matches;
  if(!matches){
    reviewedShift=null;
    if(saved)localStorage.removeItem(slot+"/revisar-cierre");
    return false;
  }
  if(reviewedShift!==shift.id){
    el("cash").value=(saved.counted/100).toFixed(2);
    restoreDenominations(saved.desglose_efectivo);
    el("terminalCompare").checked=saved.terminal_total!=null;
    el("terminalTotal").value=saved.terminal_total==null?"":(saved.terminal_total/100).toFixed(2);
    el("terminalReference").value=saved.terminal_referencia||"";
    reviewedShift=shift.id;
  }
  return true;
}

// Keep the unsubmitted count in this tab, independently of a submitted close awaiting its receipt.
function saveCountDraft() {
  if(!shift)return;
  const pieces=el("denominationMode").checked;
  const compare=el("terminalCompare").checked;
  const key=slot+"/conteo",review=localStorage.getItem(slot+"/revisar-cierre");
  const cash=el("cash").value.trim();
  if(!pieces && !compare && !cash && !review){sessionStorage.removeItem(key);return;}
  const quantities={};
  if(pieces)for(const [value,input] of denominationInputs){
    if(input.value)quantities[value]=/^\d{1,9}$/.test(input.value)?input.value:"?";
  }
  const terminal=el("terminalTotal").value.trim(),ref=el("terminalReference").value.trim();
  sessionStorage.setItem(key,JSON.stringify({
    shift:shift.id,expectedCash,expectedCard,review,
    cash:/^\d{0,7}(?:\.\d{0,2})?$/.test(cash)?cash:"?",
    quantities:pieces?quantities:null,zero:pieces && el("denominationZero").checked,
    terminal:compare?(/^-?\d{0,7}(?:[.,]\d{0,2})?$/.test(terminal)?terminal:"?"):null,
    reference:compare && validBatchReference(ref)?ref:(compare?"?":"")
  }));
}

function restoreCountDraft() {
  const key=slot+"/conteo",raw=sessionStorage.getItem(key);
  if(!raw)return false;
  let draft;
  try{draft=JSON.parse(raw);}catch{}
  if(!shift || draft?.shift!==shift.id || draft.review!==localStorage.getItem(slot+"/revisar-cierre")){
    sessionStorage.removeItem(key);return false;
  }
  restoreDenominations(draft.quantities);
  el("denominationZero").checked=draft.zero;
  el("cash").value=draft.cash;
  el("terminalCompare").checked=draft.terminal!=null;
  el("terminalTotal").value=draft.terminal??"";
  el("terminalReference").value=draft.reference;
  if(draft.expectedCash!==expectedCash || (draft.terminal!=null && draft.expectedCard!==expectedCard)){
    el("closeReviewNotice").hidden=false;
  }
  return true;
}

async function refresh() {
  const info = await api("turno");
  const changedShift=shift?.id!==info.turno?.id;
  if(changedShift){
    resetReadings();
    cart.clear();
    window.mesaRefund?.reset();
    window.MesaDevolucionesHistoricas?.resetCash();
    restoreDenominations(null);
    el("cash").value="";
    el("terminalCompare").checked=false;el("terminalTotal").value="";el("terminalReference").value="";
  }
  shift = info.turno;
  expectedCash=info.esperado??0;
  showCashBasis(info,changedShift);
  const cardPaid=info.pagos?.tarjeta??0,cardRefunded=info.devoluciones?.tarjeta??0;
  expectedCard=cardPaid-cardRefunded;
  el("terminalNet").textContent="Neto registrado en caja "+mxn(expectedCard);
  el("terminalBasis").textContent="Cobros "+mxn(cardPaid)+" · Devoluciones "+mxn(cardRefunded);
  const needsReview=restoreCloseReview();
  const resumed=(changedShift || !shift) && restoreCountDraft();
  previewClose();
  syncNeeded = false;
  el("shiftMenu").open = !shift || needsReview || resumed;
  el("posShift")?.setAttribute("data-open",String(!!shift));
  const summary=el("shiftCards"),cards=cardTypes.breakdown(info.tarjeta_detalle);
  summary.replaceChildren();summary.hidden=!shift || !cards.length;
  if(!summary.hidden){
    const title=document.createElement("strong");title.textContent="Tarjetas del turno";summary.append(title);
    for(const row of cards){
      const line=document.createElement("p");
      line.textContent=row.text+" · Cobrado "+mxn(row.paid)+" · Devuelto "+mxn(row.refunded)+" · Neto "+mxn(row.net);
      summary.append(line);
    }
  }
  el("turn").textContent = shift ? "Turno abierto · Efectivo esperado "+mxn(info.esperado) : "Turno cerrado";
  el("cashLabel").textContent = shift ? "Efectivo contado en MXN" : "Fondo inicial en MXN";
  el("shiftButton").textContent = shift ? "Cerrar y conciliar" : "Abrir turno";
  renderState();
  updatePayment();
  if (!el("workspace").hidden){
    focusRegister();
    if(shift && (readings.length || stagedKeys().length))void changeReadings(drainReadings);
  }
}

function focusRegister() {
  if (pending()) el("retry").focus();
  else if (syncNeeded) el("sync").focus();
  else if (shift && firstStockAction) firstStockAction.focus();
  else if (shift && el("shiftMenu").open && reviewedShift!==shift.id && sessionStorage.getItem(slot+"/conteo")){
    if(el("denominationMode").checked){
      const next=Array.from(denominationInputs.values()).find(input=>!input.disabled && !input.value);
      (next || el("denominationMode")).focus();
    }else el("cash").focus();
  }
  else if (shift && reviewedShift!==shift.id) el("q").focus();
  else if(shift && el("denominationMode").checked)el("shiftButton").focus();
  else el("cash").focus();
}

const closeDate=new Intl.DateTimeFormat("es-MX",{dateStyle:"short",timeStyle:"medium",timeZone:"America/Mexico_City"});
function closingDate(value){
  const d=new Date(value);
  return Number.isNaN(d.getTime())?String(value):closeDate.format(d);
}

let registerSlip=null,slipRead=0;
function clearRegisterSlip(){
  ++slipRead;registerSlip=null;
  el("cashEntrySlip").hidden=true;el("cashEntryDetails").hidden=true;el("cashEntryDetails").open=false;
  el("printCashEntry").disabled=true;el("readCashEntry").hidden=true;
  el("cashEntryPaper").textContent="";el("cashEntryMeta").textContent="";
}
function displayRegisterSlip(kind,id,result,show){
  if(result.id!==id)throw Error("El folio recibido no coincide.");
  const isRefund=kind==="devolucion",printer=window.AnaquelTicketBarcode;
  const text=isRefund?printer.refundText(result,mxn):printer.cashEntryText(result,mxn);
  clearRegisterSlip();registerSlip={id,kind,record:result};
  el("cashEntrySlip").setAttribute("data-kind",kind);el("cashEntrySlip").hidden=false;
  el("cashEntryPaper").textContent=text;
  el("cashEntryTitle").textContent=isRefund?"Comprobante de devolución":"Comprobante de "+result.tipo+" de efectivo";
  el("cashEntryMeta").textContent=(isRefund?mxn(result.amount):signedMoney(result.importe_centavos))+" MXN · Folio "+id;
  el("printCashEntry").disabled=false;el("cashEntryDetails").hidden=false;el("cashEntryDetails").open=show;
  if(show){el(isRefund?"findTicket":"findCashEntry").open=false;el("printCashEntry").focus();}
}
async function lookupRegisterSlip(id,kind,show=false){
  clearRegisterSlip();
  const version=slipRead,account=slot,isRefund=kind==="devolucion";
  registerSlip={id,kind,record:null};
  el("cashEntrySlip").setAttribute("data-kind",kind);el("cashEntrySlip").hidden=false;
  el("cashEntryTitle").textContent=isRefund?"Comprobante de devolución":"Comprobante de efectivo";
  el("cashEntryMeta").textContent="Consultando el folio "+id+"…";
  try{
    const key=encodeURIComponent(id);
    const result=await api(isRefund?"devoluciones/"+key+"/comprobante":"turnos/efectivo/"+key);
    if(account===slot && version===slipRead)displayRegisterSlip(kind,id,result,show);
  }catch(err){
    if(account!==slot || version!==slipRead)return;
    el("cashEntryMeta").textContent="Comprobante "+id+". "+err.message;
    el("readCashEntry").hidden=false;
  }
}

function previewClosingSlip(expand){
  closingExpanded=expand;
  el("closingSlip").setAttribute("data-preview",String(expand));
  el("viewClosingSlip").setAttribute("aria-expanded",String(expand));
  el("viewClosingSlip").textContent=expand?"Ocultar comprobante":"Ver comprobante";
  if(expand)el("workspace").setAttribute("data-print","close");
}

function showClosingSlip(result,expand=false){
  const record=result?.turno;
  lastClosedId=record?.closed?record.id:null;
  el("closingSlip").hidden=!lastClosedId;
  previewClosingSlip(!!lastClosedId && expand);
  const meta=el("closingSlipMeta"),paper=el("closingPaper");
  if(!lastClosedId){meta.textContent="";paper.textContent="";return;}
  const charges=result.pagos||{},refunds=result.devoluciones||{},batch=result.terminal;
  const closed=closingDate(record.closed);
  meta.textContent=closed+" · "+record.cashier+" · Folio "+record.id;
  paper.textContent=[
    ...window.AnaquelTicketBarcode.paperHeading(),"Folio de turno: "+record.id,"Cajero: "+record.cashier,
    ...[window.MesaNav.receiptContext(record.location,true)].filter(Boolean),
    "Hora de Ciudad de México","Apertura: "+closingDate(record.opened),"Cierre: "+closed,
    "","Efectivo (MXN)","Fondo inicial "+mxn(record.opening),"Cobros en efectivo "+mxn(charges.efectivo||0),
    "Reembolsos en efectivo "+mxn(refunds.efectivo||0),...shiftCash.drawer(result).map(([,label,value])=>label+" "+signedMoney(value || 0)),
    "Efectivo esperado "+mxn(result.esperado),"Efectivo contado "+mxn(record.counted),"Diferencia de efectivo "+signedMoney(result.diferencia),
    ...(result.desglose_efectivo==null?[]:["Desglose de efectivo",...(Object.keys(result.desglose_efectivo).length?
      denominationValues.filter(value=>result.desglose_efectivo[value]>0).map(value=>mxn(value)+" × "+result.desglose_efectivo[value]+" = "+mxn(value*result.desglose_efectivo[value])):["Sin efectivo"])]),
    "","Tarjeta (MXN)","Cobros con tarjeta "+mxn(charges.tarjeta||0),"Reembolsos en tarjeta "+mxn(refunds.tarjeta||0),
    "Tarjeta neta registrada "+mxn((charges.tarjeta||0)-(refunds.tarjeta||0)),
    ...(batch?["Total de la terminal "+mxn(batch.reportado),...(batch.referencia?["Referencia de lote: "+batch.referencia]:[]),"Diferencia de terminal "+signedMoney(batch.diferencia)]:["Sin cotejo de terminal"])
  ].join("\n");
}

async function lookupClosingSlip(expand=false){
  const rev=++closeLookupRevision,scope=slot;
  const status=el("closingLookupStatus"),button=el("lastClosingSlip");
  button.disabled=true;status.textContent="Consultando el último cierre…";
  try{
    const result=await api("turnos/ultimo-cierre");
    if(rev!==closeLookupRevision || scope!==slot)return;
    showClosingSlip(result,expand);
    status.textContent=lastClosedId?"":"Todavía no hay un cierre de esta cuenta.";
    if(expand && lastClosedId)el("viewClosingSlip").focus();
  }catch(err){
    if(rev===closeLookupRevision && scope===slot)status.textContent="No se pudo consultar el último cierre. "+err.message;
  }finally{
    if(rev===closeLookupRevision && scope===slot)button.disabled=false;
  }
}

function previewReceipt(expand){
  receiptExpanded=expand;
  if(expand)el("workspace").setAttribute("data-print","sale");
  el("ticket").setAttribute("data-preview",String(expand));
  const toggle=el("togglePaper");
  if(toggle){toggle.textContent=expand?"Ocultar ticket":"Ver ticket";toggle.setAttribute("aria-expanded",String(expand));}
}
el("togglePaper")?.addEventListener("click",()=>previewReceipt(!receiptExpanded));
function receipt(r) {
  lastReceipt = r;
  el("workspace").setAttribute("data-print","sale");
  const info=el("receiptMeta");if(info)info.textContent=mxn(r.total)+" · Folio "+r.id;
  previewReceipt(false);
  el("refundCard").value="0";refundSlipVisible();
  const card=r.payments.find(p=>p.method==="tarjeta");
  el("refundCardLabel").textContent="Reembolso en "+cardTypes.label(card?.tarjeta_tipo).toLowerCase()+" (MXN)";
  const options = el("refundBook");
  options.replaceChildren();
  for (const line of r.lines) {
    const opt = document.createElement("option");
    opt.value = line.book;
    opt.textContent = line.title+" · "+mxn(line.price);
    options.append(opt);
  }
  window.mesaRefund?.selectTicket(r.id);
  window.MesaFacturacion?.ticket(r,api);
  el("ticket").hidden = false;
  const paper=el("paper");
  paper.textContent=window.AnaquelTicketBarcode.saleText(r,mxn);
  window.AnaquelTicketBarcode.append(paper,r.id);
  renderState();
}

function applyResult(cmd,result) {
  el("status").setAttribute("data-level","success");
  if (cmd.path === "ventas") {
    localStorage.setItem(slot+"/ticket",result.id);
    localStorage.setItem(slot+"/ultimo-comprobante-cliente",result.id);el("folio").value=result.id;
    receipt(result);
    cart.clear();
    paymentMode = "efectivo";
    el("modeCash").checked = true;
    el("card").value = "0";
    el("cardType").value = "";el("saleSlipReference").value="";
    el("tendered").value = "";
    el("scanState").textContent = "";
    el("matches").replaceChildren();
    drawCart();
    const returned = result.cambio ?? cmd.change;
    const change = returned > 0 ? " · Cambio "+mxn(returned) : "";
    el("status").textContent = "Venta registrada por "+mxn(result.total)+change+".";
  } else if (cmd.path === "turnos/cerrar") {
    sessionStorage.removeItem(slot+"/conteo");
    localStorage.removeItem(slot+"/revisar-cierre");reviewedShift=null;
    const comparison=result.terminal;
    ++closeLookupRevision;el("lastClosingSlip").disabled=false;el("closingLookupStatus").textContent="";
    if(result.turno?.closed){showClosingSlip(result);el("workspace").setAttribute("data-print","close");}
    else void lookupClosingSlip();
    el("status").textContent = "Turno cerrado. Diferencia "+signedMoney(result.diferencia)+" en efectivo. "+
      (comparison?"Diferencia de terminal "+signedMoney(comparison.diferencia)+" (reportado "+mxn(comparison.reportado)+", registrado "+mxn(comparison.esperado)+").":"Sin cotejo de terminal.");
  } else if (cmd.path === "devoluciones/historicas/solicitudes") {
    sessionStorage.setItem(slot+"/devolucion-anterior/"+cmd.body.turno,result.id);
    window.MesaDevolucionesHistoricas?.registered(result);
    el("status").textContent="Solicitud de revisión registrada. Folio "+result.id;
  } else if (cmd.path === "devoluciones") {
    localStorage.setItem(slot+"/ultimo-comprobante-cliente",result.id);el("folio").value=result.id;
    void lookupRegisterSlip(result.id,"devolucion");
    el("status").textContent = "Devolución registrada por "+mxn(result.reembolso)+(result.tarjeta_tipo?" · "+cardTypes.label(result.tarjeta_tipo):"")+(result.referencia_terminal?" · Voucher de devolución "+result.referencia_terminal:"")+". Folio "+result.id;
    el("refundMenu").open = false;
    window.mesaRefund?.selectTicket(cmd.body.sale);
    el("refundReason").value = "";el("refundSlipReference").value="";
  } else if (cmd.path === "turnos/efectivo") {
    el("status").textContent = "Movimiento de caja registrado. Folio "+result.id;
    localStorage.setItem(slot+"/ultimo-efectivo",result.id);
    el("cashEntryFolio").value=result.id;
    void lookupRegisterSlip(result.id,"efectivo");
    el("drawerMenu").open = false;
    el("drawerReason").value = "";
    el("drawerAmount").value = "";
  }
}

async function transmit() {
  const cmd = pending();
  if (sending || !cmd) return;
  sending = true;
  renderState();
  let failure;
  try {
    const result = await api(cmd.path,{
      method:"POST", body:JSON.stringify(cmd.body), headers:{"Idempotency-Key":cmd.key}
    });
    applyResult(cmd,result);
    if (pending()?.key === cmd.key) localStorage.removeItem(slot+"/pendiente");
    if(cmd.path==="turnos/cerrar" || cmd.path==="turnos/abrir")el("cash").value="";
  } catch (err) {
    failure = err;
    if(err.stockConflict && noteStockConflict(cmd,err.stockConflict)){
      failure=Error("No se registró la venta. Ajuste la cantidad de "+cart.get(err.stockConflict.articulo).book.title+".");
    }
    if(err.shiftChanged && cmd.path==="turnos/cerrar" && cmd.body.expected_cash!=null && pending()?.key===cmd.key){
      sessionStorage.removeItem(slot+"/conteo");
      const {shift,counted,terminal_total,terminal_referencia,desglose_efectivo}=cmd.body;
      localStorage.setItem(slot+"/revisar-cierre",JSON.stringify({shift,counted,terminal_total,terminal_referencia,desglose_efectivo}));
      reviewedShift=null;
    }
    if ([400,403,409].includes(err.status) && pending()?.key === cmd.key) localStorage.removeItem(slot+"/pendiente");
  } finally {
    sending = false;
    if (!pending()) {
      try { await refresh(); }
      catch { syncNeeded = true; }
    }
    renderState();
    const confirmation=cmd.path==="devoluciones/historicas/solicitudes" && !failure && !pending() && !syncNeeded && el("archiveRefundPanel")?.querySelector("h3");
    if(confirmation)confirmation.focus();else focusRegister();
  }
  if (failure) throw failure;
}

async function withRegisterLock(action) {
  if (!navigator.locks) return action();
  return navigator.locks.request(slot+"/envio",{ifAvailable:true},lock => {
    if (!lock) throw Error("Hay otra operación en curso en esta caja.");
    return action();
  });
}

function saleItems(){
  return Array.from(cart.values(),({book,quantity})=>({
    book:book.id,price:book.price,quantity,
    ...(book.precio_abierto?{precio_abierto_revision:book.precio_abierto_revision}:{})
  }));
}

async function submit(path,body,extra={}) {
  await withRegisterLock(async () => {
    if (sending || pending() || syncNeeded) throw Error("Recupere la operación o actualice el turno antes de continuar.");
    if (path==="ventas" || path==="turnos/cerrar"){
      const saved=JSON.parse(localStorage.getItem(slot+"/carrito")||"null");
      if(readings.length || arrivals.size || stagedKeys().length || (saved?.shift===shift?.id && saved.lecturas?.length))throw Error("Resuelva las lecturas pendientes antes de continuar.");
    }
    if (path === "ventas") {
      const stored = JSON.parse(localStorage.getItem(slot+"/carrito") || "null");
      if (!stored || stored.shift!==shift?.id || body.shift!==shift?.id ||
          JSON.stringify(body.items)!==JSON.stringify(saleItems()) ||
          JSON.stringify(stored.lines)!==JSON.stringify(Array.from(cart.values()))) {
        throw Error("La venta cambió en otra pestaña. Vuelva a entrar en caja.");
      }
    }
    localStorage.setItem(slot+"/pendiente",JSON.stringify({path,body,key:crypto.randomUUID(),createdAt:new Date().toISOString(),...extra}));
    if(path==="turnos/efectivo" || path==="devoluciones")clearRegisterSlip();
    await transmit();
  });
}

async function enterCash(key,stableScope) {
  ++closeLookupRevision;showClosingSlip(null);
  clearRegisterSlip();el("cashEntryFolio").value="";
  resetReadings();shift=null;cart.clear();restorePayment(null);
  token = key;
  const member=await api("sesion");
  if(!["caja","gerencia"].includes(member.role))throw Error("Para entrar a Caja, use una clave de caja o gerencia.");
  cashMember=member;
  el("refundOrigin").hidden=el("refundOriginLabel").hidden=!member.devoluciones_archivo;
  el("cashIdentity").textContent=member.operator;
  const hash = await crypto.subtle.digest("SHA-256",new TextEncoder().encode(token));
  slot = "anaquel/"+(stableScope || Array.from(new Uint8Array(hash)).map(x=>x.toString(16).padStart(2,"0")).join(""));
  el("cashEntryFolio").value=localStorage.getItem(slot+"/ultimo-efectivo")||"";
  el("folio").value=localStorage.getItem(slot+"/ultimo-comprobante-cliente")||"";
  await refresh();
  el("workspace").hidden = false;
  el("login").hidden = true;
  el("token").value = "";
  const saved = JSON.parse(localStorage.getItem(slot+"/carrito") || "null");
  if (shift && saved && saved.shift === shift.id){
    cart=new Map(saved.lines.map(l=>[l.book.id,l]));
    restorePayment(saved.payment);restoreReadings(saved.lecturas);
  }
  drawCart(!saved || saved.shift!==shift?.id);
  if(shift && stagedKeys().length)await changeReadings(drainReadings);
  void lookupClosingSlip();
  const last = localStorage.getItem(slot+"/ticket");
  if(last)receipt(await api("ventas/"+last));
  if(typeof storeNavigation!=="undefined")storeNavigation.updateAccount?.();
  focusRegister();
}
on("auth","submit",()=>{
  const key=el("token").value.trim();
  return window.mesaRegister?window.mesaRegister.authenticate(key):enterCash(key);
});
async function readBooks(path,options={}){
  if(!/^\/catalogo(?:\/(?:filtros|sugerencias|producto))?\?/.test(path) || !shift || el("workspace").hidden)throw Error("Abra un turno para consultar el catálogo.");
  return api(path.slice(1),options);
}
async function addFromCatalog(book){
  if(!shift || sending || syncNeeded || pending())throw Error("Actualice la caja antes de añadir el artículo.");
  const reading=enqueueReading(book.code||book.title,book.id);
  return reading.completed;
}
window.cashWorkspace={parseAmount:cents,refreshRefundSlip:refundSlipVisible,refundInfo:id=>api("devoluciones/disponibilidad?"+new URLSearchParams({venta:id})),
  historicalTickets:(params,detail=false)=>api("devoluciones/historicas/"+(detail?"ticket":"tickets")+"?"+new URLSearchParams(params)),
  lastHistoricalCase:()=>shift && sessionStorage.getItem(slot+"/devolucion-anterior/"+shift.id),
  historicalCase:id=>api("devoluciones/historicas/solicitudes/"+encodeURIComponent(id)),
  requestHistoricalCase:body=>{if(!shift || body.turno!==shift.id)throw Error("El turno cambió. Consulte el ticket de nuevo.");return submit("devoluciones/historicas/solicitudes",body);},
  refund:(id,line,qty,payments,reason,ref)=>submit("devoluciones",{sale:id,book:line,shift:shift.id,quantity:qty,payments,reason,...cardTypes.slipFields(payments.tarjeta,ref)}),
  enter:enterCash,focus:focusRegister,shiftId:()=>shift?.id,readBooks,addFromCatalog,member:()=>!el("workspace").hidden?cashMember:null,active:()=>!el("workspace").hidden,sameScope:scope=>slot==="anaquel/"+scope,refresh,openHolds:()=>window.mesaRegister?location.assign("/app/apartados"):enterManagement(token,slot.split("/").pop())};

el("denominationMode").addEventListener("change",()=>{
  const enabled=el("denominationMode").checked;
  restoreDenominations(null);el("denominationMode").checked=enabled;el("cash").value="";
  previewClose();(enabled?denominationInputs.get(denominationValues[0]):el("cash")).focus();
});
el("denominationZero").addEventListener("change",previewClose);
for(const id of ["cash","terminalTotal","terminalReference"])el(id).addEventListener("input",previewClose);
el("terminalCompare").addEventListener("change",()=>{
  previewClose();
  if(el("terminalCompare").checked)el("terminalTotal").focus();
});
el("count").addEventListener("input",e=>{if(e.target.type!=="checkbox")saveCountDraft();});
el("count").addEventListener("change",saveCountDraft);
el("count").addEventListener("keydown",e=>{
  if(e.key!=="Enter" || !shift)return;
  if(["denominationMode","denominationZero","terminalCompare"].includes(e.target.id)){
    e.preventDefault();e.target.click();return;
  }
  const index=denominationValues.findIndex(value=>denominationInputs.get(value)===e.target);
  if(index>=0){
    e.preventDefault();const next=denominationInputs.get(denominationValues[index+1]);
    (next || (el("terminalCompare").checked?el("terminalTotal"):el("shiftButton"))).focus();return;
  }
  if(!el("terminalCompare").checked)return;
  const next={cash:"terminalTotal",terminalTotal:"terminalReference",terminalReference:"shiftButton"}[e.target.id];
  if(next){e.preventDefault();el(next).focus();}
});
on("count","submit",async () => {
  if(firstStockAction){firstStockAction.focus();throw Error("Ajuste las existencias marcadas antes de cobrar.");}
  if(priceRequests.length)throw Error("Confirme el precio abierto antes de cobrar.");
  if (readings.length || arrivals.size) throw Error("Resuelva las lecturas pendientes antes de continuar.");
  if (shift && cart.size) throw Error("Termine o vacíe la venta antes de cerrar el turno.");
  if(!shift)return submit("turnos/abrir",{opening:cents(el("cash").value)});
  const cash=el("denominationMode").checked?cashFromPieces():{counted:cents(el("cash").value),expected_cash:expectedCash};
  await submit("turnos/cerrar",{shift:shift.id,...cash,...terminalFields()});
});

function pricePrompt(){
  const job=priceRequests[0];
  if(!job)return;
  const dlg=el("openPriceDialog"),input=el("openPriceAmount");
  el("openPriceProduct").textContent=job.book.title+" · "+job.book.code;
  const current=cart.get(job.book.id);
  el("openPriceHint").textContent=current?"Precio de esta partida: "+mxn(current.book.price)+" por unidad.":"";
  el("openPriceError").textContent="";input.value="";dlg.showModal();input.focus();
}
function closePrice(){
  priceRequests.shift();el("openPriceDialog").close();el("q").focus();
}
function cancelPrice(){
  const job=priceRequests[0];
  if(job)return changeReadings(()=>{
    if(job!==priceRequests[0])return;
    closePrice();discardReading(job.reading);
  });
}
el("openPriceCancel").addEventListener("click",cancelPrice);
el("openPriceDialog").addEventListener("cancel",e=>{e.preventDefault();cancelPrice();});
on("openPriceForm","submit",async()=>{
  const job=priceRequests[0];if(!job)return;
  await changeReadings(()=>{
    if(job!==priceRequests[0] || job.reading!==readings[0])return;
    try{
      const amount=cents(el("openPriceAmount").value.replace(",","."));
      if(amount<=0)throw Error("Ingrese un precio mayor a cero.");
      const before=cart.get(job.book.id);
      if(before && (!before.book.precio_abierto || before.book.precio_abierto_revision!==job.book.precio_abierto_revision)){
        throw Error("Cambió la modalidad de precio. Quite la partida anterior y vuelva a escanear.");
      }
      if(before && before.book.price!==amount)throw Error("Este artículo ya está a "+mxn(before.book.price)+" por unidad. Use ese precio o registre otra venta.");
      if(!appendUnit({...job.book,price:amount},false,job.reading)){
        job.reading.state="blocked";job.reading.message=el("scanState").textContent;
      }
      closePrice();drainReadings();
    }catch(err){el("openPriceError").textContent=err.message;el("openPriceAmount").focus();el("openPriceAmount").select();}
  });
});
function saveCart(){
  if(!slot || !shift)return;
  const lecturas=readings.map(({id,query,product})=>product?{id,query,product}:{id,query});
  localStorage.setItem(slot+"/carrito",JSON.stringify({shift:shift.id,lines:Array.from(cart.values()),payment:paymentDraft(),lecturas}));
}
function readingRecord(query,product,id=crypto.randomUUID()){
  const job={id,query,product,state:"loading"};
  job.completed=new Promise(resolve=>{job.resolve=resolve;});
  return job;
}
function takeReading(job,accepted){
  if(readings[0]!==job)return;
  readings.shift();job.resolve(accepted);
}
function resetReadings(){
  for(const job of arrivals.values())job.resolve(false);
  arrivals.clear();
  for(const job of readings)job.resolve(false);
  readings=[];displayedHead=null;displayedState="";
  if(priceRequests.length){priceRequests.length=0;el("openPriceDialog").close();}
  el("scanState").textContent="";el("matches").replaceChildren();el("scanQueue").replaceChildren();el("scanQueue").hidden=true;
}
function restoreReadings(saved=[]){
  const previous=new Map(readings.map(job=>[job.id,job])),fresh=[];
  readings=saved.map(({query,product,id})=>{
    const known=previous.get(id);
    if(known && known.product===product){previous.delete(id);return known;}
    const job=arrivals.get(id)||readingRecord(query,product,id);
    arrivals.delete(id);fresh.push(job);return job;
  });
  for(const job of previous.values())job.resolve(false);
  for(const [id,job] of arrivals){
    if(!localStorage.getItem(intakePrefix()+id)){
      // Another tab already retired this reading; its cart snapshot is authoritative.
      arrivals.delete(id);job.resolve(false);
    }
  }
  if(priceRequests.length && priceRequests[0].reading!==readings[0]){
    priceRequests.length=0;el("openPriceDialog").close();
  }
  renderReadings();
  for(const job of fresh)job.lookup=lookupReading(job);
}
function intakePrefix(){return slot+"/lectura/"+shift.id+"/";}
function stagedKeys(){
  if(!shift)return [];
  const prefix=intakePrefix(),keys=[];
  for(let i=0;i<localStorage.length;i++){
    const key=localStorage.key(i);
    if(key?.startsWith(prefix))keys.push(key);
  }
  return keys;
}
function admitReadings(){
  const keys=stagedKeys();
  if(!keys.length)return;
  const waiting=keys.map(key=>({key,...JSON.parse(localStorage.getItem(key))})).sort((a,b)=>a.order-b.order || a.id.localeCompare(b.id));
  const fresh=[];
  for(const {id,query,product} of waiting){
    if(readings.some(job=>job.id===id))continue;
    const job=arrivals.get(id)||readingRecord(query,product,id);
    readings.push(job);fresh.push(job);
  }
  // The inbox survives a reload while waiting for the lock. Retire its entries
  // only after their IDs are in the cart, before applying any of their results.
  if(fresh.length)saveCart();
  for(const {key,id} of waiting){localStorage.removeItem(key);arrivals.delete(id);}
  for(const job of fresh)job.lookup=lookupReading(job);
}
// Serialize changes to the saved basket when two tabs read the same register.
// Adding one accepted unit and retiring its reading share a single storage write.
function changeReadings(change){
  const scope=slot,shiftId=shift?.id;
  const run=()=>{
    if(!shiftId || slot!==scope || shift?.id!==shiftId || pending() || sending || syncNeeded)return;
    const saved=JSON.parse(localStorage.getItem(slot+"/carrito")||"null");
    if(saved?.shift===shiftId){
      if(JSON.stringify(saved.lines)!==JSON.stringify(Array.from(cart.values()))){
        cart=new Map(saved.lines.map(l=>[l.book.id,l]));restorePayment(saved.payment);drawCart(false);
      }
      restoreReadings(saved.lecturas);
    }
    admitReadings();
    return change();
  };
  return navigator.locks?navigator.locks.request(scope+"/envio",run):run();
}
function enqueueReading(query,product){
  const job=readingRecord(query,product);
  const now=typeof performance==="undefined"?Date.now():performance.timeOrigin+performance.now();
  // Two scans in the same clock tick retain the order of their Enter events.
  const order=Math.max(now,lastReadingTime+.001);lastReadingTime=order;
  localStorage.setItem(intakePrefix()+job.id,JSON.stringify({id:job.id,query,product,order}));
  arrivals.set(job.id,job);updatePayment();previewClose();
  const admitted=changeReadings(drainReadings);
  return {completed:job.completed,lookup:Promise.resolve(admitted).then(()=>job.lookup)};
}
async function lookupReading(job){
  job.state="loading";job.message="";job.choices=null;job.book=null;
  renderReadings();
  try{
    if(job.product){
      const book=await api("catalogo/producto?id="+encodeURIComponent(job.product));
      if(book?.id!==job.product)throw Error("El producto seleccionado ya no está disponible.");
      job.book=book;
    }else{
      const rows=await api("catalogo?q="+encodeURIComponent(job.query)+"&preferir_codigo=1");
      if(!Array.isArray(rows))throw Error("El catálogo devolvió una respuesta incompleta.");
      const exact=rows.filter(b=>b.scan_match || [b.code,b.isbn,b.scan_isbn].includes(job.query));
      if(exact.length===1)job.book=exact[0];
      else job.choices=exact.length?exact:rows;
    }
    job.state=job.book?"ready":job.choices.length?"ambiguous":"unknown";
  }catch(error){job.state="failed";job.message=error.message;}
  if(readings.includes(job))await changeReadings(drainReadings);
}
function discardReading(job){
  if(readings[0]!==job)return;
  takeReading(job,false);saveCart();el("scanState").textContent="Lectura descartada: "+job.query+".";
  el("q").focus();drainReadings();
}
function drainReadings(){
  while(readings[0]?.state==="ready"){
    const job=readings[0],book=job.book;
    if(book.precio_abierto && cart.get(book.id)?.stockConflict==null && (cart.get(book.id)?.quantity||0)<book.quantity){
      job.state="price";break;
    }
    if(!appendUnit(book,false,job)){job.state="blocked";job.message=el("scanState").textContent;break;}
  }
  renderReadings();
  const head=readings[0];
  if(head?.state==="price" && !priceRequests.length && !el("q").value)openReadingPrice(head);
}
function openReadingPrice(job){
  if(readings[0]!==job || priceRequests.length)return;
  priceRequests.push({book:job.book,reading:job});pricePrompt();
}
function renderReadings(){
  const head=readings[0],queue=el("scanQueue"),matches=el("matches");
  queue.hidden=!head;queue.replaceChildren();
  for(const [i,job] of readings.entries()){
    const item=document.createElement("li"),state=i?"waiting":job.state;
    item.setAttribute("data-scan-reading",job.query);item.setAttribute("data-scan-state",state==="ready"?"loading":state);
    item.textContent=job.query+(i?" · En espera":"");queue.append(item);
  }
  updatePayment();previewClose();
  if(displayedHead===head && displayedState===head?.state)return;
  displayedHead=head;displayedState=head?.state;matches.replaceChildren();
  if(!head)return;
  const q=head.query;
  const description={loading:"Buscando "+q+"…",ready:"Buscando "+q+"…",ambiguous:"Elija el producto para «"+q+"».",
    unknown:"Sin coincidencias para "+q+".",failed:"No se pudo consultar «"+q+"». "+head.message,blocked:head.message,price:"Indique el precio por unidad."};
  el("scanState").textContent=description[head.state];
  const button=(attr,value,text,action)=>{
    const control=document.createElement("button");control.type="button";control.setAttribute(attr,value);
    control.textContent=text;control.onclick=()=>changeReadings(()=>{if(readings[0]===head)return action();});matches.append(control);return control;
  };
  if(head.state==="price")button("data-scan-price","","Indicar precio",()=>openReadingPrice(head));
  if(head.state==="ambiguous"){
    for(const book of head.choices){
      const pick=button("data-scan-pick",book.id,book.title,()=>{
        head.product=book.id;head.book=book;head.state="ready";saveCart();el("q").focus();drainReadings();
      });
      const info=document.createElement("small");
      info.textContent=[book.author,book.code,book.precio_abierto?"Precio abierto":mxn(book.price),availability(book.quantity)].filter(Boolean).join(" · ");pick.append(info);
    }
  }
  if(["ambiguous","unknown","failed","blocked"].includes(head.state)){
    button("data-scan-retry","","Volver a buscar",()=>{el("q").focus();head.lookup=lookupReading(head);});
    button("data-scan-discard","","Descartar esta lectura",()=>discardReading(head));
  }
}

function appendUnit(book,returnFocus=true,reading=null) {
  if(reading && readings[0]!==reading)return false;
  if (!shift || sending || syncNeeded || pending()) return;
  const line = cart.get(book.id) || {book,quantity:0};
  if(line.stockConflict!=null){el("scanState").textContent="Revise la cantidad de "+book.title+" en el carrito.";if(returnFocus)firstStockAction?.focus();return;}
  if (line.quantity >= book.quantity) {
    el("scanState").textContent = book.title+" · "+availability(book.quantity)+" · "+line.quantity+" en la venta.";
    return;
  }
  if(book.price==null){el("scanState").textContent=book.title+" · precio por verificar con gerencia.";return;}
  if(line.quantity && !!line.book.precio_abierto!==!!book.precio_abierto){el("scanState").textContent="Cambió la modalidad de precio. Quite la partida y vuelva a escanear.";return;}
  line.book = book;
  line.quantity++;
  cart.set(book.id,line);
  if(reading)takeReading(reading,true);
  el("saleSlipReference").value="";drawCart();
  el("scanState").textContent = "Agregado: "+book.title+" · "+line.quantity+" en la venta.";
  if (returnFocus && !priceRequests.length) el("q").focus();
  return true;
}

const scanSuggestions=window.MesaAutocompletarProducto?.mount(el("q"),{
  buscar:(q,signal)=>readBooks("/catalogo/sugerencias?"+new URLSearchParams({q,alcance:"local"}),{signal}),
  activo:()=>!!shift && !el("workspace").hidden && !sending && !syncNeeded && !pending(),
  elegir:async book=>{
    el("q").value="";
    try{await addFromCatalog(book);}catch(err){el("scanState").textContent=err.message;}
  }
});
on("search","submit",async () => {
  scanSuggestions?.close();
  const query=el("q").value.trim();
  if(!query || !shift || sending || syncNeeded || pending())return;
  el("q").value="";el("q").focus();
  await enqueueReading(query).lookup;
});

on("payment","submit",async () => {
  if(firstStockAction){firstStockAction.focus();throw Error("Ajuste las existencias marcadas antes de cobrar.");}
  if(priceRequests.length)throw Error("Confirme el precio abierto antes de cobrar.");
  if (readings.length || arrivals.size) throw Error("Resuelva las lecturas pendientes antes de continuar.");
  if (!cart.size) throw Error("Agregue un libro.");
  const {card,cash,received,change} = amounts();
  if (change < 0) throw Error("Faltan "+mxn(-change)+" en efectivo.");
  const payments = {};
  if (card || paymentMode === "tarjeta") payments.tarjeta = card;
  if (cash || paymentMode === "efectivo") payments.efectivo = cash;
  const body={shift:shift.id,items:saleItems(),payments};
  if(received!=null)body.efectivo_recibido=received;
  Object.assign(body,cardTypes.slipFields(card,el("saleSlipReference").value));
  if(card>0 && el("cardType").value)body.tarjeta_tipo=el("cardType").value;
  await submit("ventas",body,{change});
});

on("retry","click",() => withRegisterLock(transmit));
on("sync","click",refresh);
on("print","click",()=>{if(lastReceipt){el("workspace").setAttribute("data-print","sale");window.print();}});
on("printClosingSlip","click",()=>{if(lastClosedId){el("workspace").setAttribute("data-print","close");window.print();}});
on("viewClosingSlip","click",()=>previewClosingSlip(!closingExpanded));
on("lastClosingSlip","click",()=>lookupClosingSlip(true));
on("printCashEntry","click",()=>{
  if(!registerSlip?.record)return;
  const printer=window.AnaquelTicketBarcode;
  if(registerSlip.kind==="devolucion")printer.printRefund(registerSlip.record,mxn);
  else printer.printCashEntry(registerSlip.record,mxn);
});
on("readCashEntry","click",()=>{if(registerSlip)return lookupRegisterSlip(registerSlip.id,registerSlip.kind,true);});
el("findCashEntry").addEventListener("toggle",()=>{
  if(el("findCashEntry").open){el("cashEntryFolio").focus();el("cashEntryFolio").select();}
});
el("cashEntryFolio").addEventListener("input",clearRegisterSlip);
on("cashEntryLookup","submit",async()=>{
  const folio=el("cashEntryFolio").value.trim();
  if(!folio)return;
  await lookupRegisterSlip(window.AnaquelTicketBarcode.lookup(folio),"efectivo",true);
});
on("drawer","submit",async () => {
  await submit("turnos/efectivo",{shift:shift.id,direction:el("direction").value,amount:cents(el("drawerAmount").value),reason:el("drawerReason").value});
});
on("refund","submit",async () => {
  if(window.mesaRefund)return window.mesaRefund.submit();
  const line = lastReceipt.lines.find(l=>l.book === el("refundBook").value);
  const qty = Number(el("refundQty").value);
  if (!line || !Number.isInteger(qty) || qty<1 || qty>line.quantity) throw Error("Revise la cantidad a devolver.");
  const amount = line.price*qty, card = cents(el("refundCard").value);
  if (card>amount) throw Error("El reembolso en tarjeta supera el importe.");
  const payments = {};
  if (card) payments.tarjeta = card;
  if (amount>card || !card) payments.efectivo = amount-card;
  await window.cashWorkspace.refund(lastReceipt.id,line.book,qty,payments,el("refundReason").value,el("refundSlipReference").value);
});
let receiptSearchGeneration=0;
el("findTicket").addEventListener("toggle",()=>{
  if(el("findTicket").open){el("folio").focus();el("folio").select();}
  else ++receiptSearchGeneration;
});
el("folio").addEventListener("input",()=>{++receiptSearchGeneration;if(registerSlip?.kind==="devolucion")clearRegisterSlip();});
on("receiptSearch","submit",async () => {
  const id=window.AnaquelTicketBarcode.lookup(el("folio").value),version=++receiptSearchGeneration;
  if(registerSlip?.kind==="devolucion")clearRegisterSlip();
  const account=slot,key=token,previousSlip=slipRead;
  const current=()=>account===slot && key===token && version===receiptSearchGeneration && previousSlip===slipRead && el("findTicket").open;
  let found;
  try{found=await api("ventas/"+encodeURIComponent(id));}
  catch(err){
    if(!current())return;
    if(err.status!==409 || err.code!=="TICKET_NO_DISPONIBLE")throw err;
    try{found=await api("devoluciones/"+encodeURIComponent(id)+"/comprobante");}
    catch(refundError){
      if(!current())return;
      if(refundError.status===409 && refundError.code==="DEVOLUCION_NO_DISPONIBLE")throw Error("No se encontró una venta ni una devolución con ese folio.");
      throw refundError;
    }
    if(current()){
      el("folio").value=id;displayRegisterSlip("devolucion",id,found,true);
    }
    return;
  }
  if(!current())return;
  el("folio").value=id;
  receipt(found);
  previewReceipt(true);
  el("findTicket").open = false;
  el("print").focus();
});
function openReceipts(command){
  const account=slot;
  window.MesaComprobantesCaja.open({api,mxn,command,active:()=>slot===account && !el("workspace").hidden && !el("cashPage").hidden});
}
el("myReceipts").onclick=()=>openReceipts(null);
el("pendingReceipts").onclick=()=>openReceipts(pending());
on("logout","click",()=>{
  if(window.mesaRegister)return window.mesaRegister.signOut();
  return typeof storeNavigation!=="undefined" && storeNavigation.signOut?storeNavigation.signOut():location.reload();
});
el("refundCard").addEventListener("input",()=>{el("refundSlipReference").value="";refundSlipVisible();});
for(const [id,event] of [["cardType","change"],["card","input"]])el(id).addEventListener(event,()=>{el("saleSlipReference").value="";paymentChanged();});
for(const id of ["saleSlipReference","tendered"])el(id).addEventListener("input",paymentChanged);
for (const [id,mode] of [["modeCash","efectivo"],["modeCard","tarjeta"],["modeSplit","mixto"]]) {
  el(id).addEventListener("change",() => {el("saleSlipReference").value="";paymentMode=mode;if(mode==="efectivo")el("cardType").value="";paymentChanged();});
}
document.addEventListener("keydown",e => {
  if (!shift || priceRequests.length || sending || pending() || syncNeeded || el("workspace").hidden || el("cashPage").hidden || el("nav-drawer")?.open || el("invoice-form-dialog")?.open) return;
  if (el("myReceiptDialog")?.open)return;
  if (e.key === "F2") {e.preventDefault(); el("q").focus(); el("q").select();}
  if (e.key === "F4" && !el("charge").disabled) {e.preventDefault(); el("charge").focus();}
});
window.addEventListener("storage",async e => {
  if (!slot || el("workspace").hidden || !e.key?.startsWith(slot+"/")) return;
  if (e.key === slot+"/carrito" && e.newValue) {
    const saved=JSON.parse(localStorage.getItem(e.key)||"null");
    if (shift && saved?.shift === shift.id) {
      cart = new Map(saved.lines.map(l=>[l.book.id,l]));
      restorePayment(saved.payment);restoreReadings(saved.lecturas);drawCart(false);
    }
  }
  if (e.key === slot+"/pendiente") {
    renderState();
    if (!pending() && !sending) {
      try { await refresh(); }
      catch { syncNeeded = true; renderState(); }
    }
  }
});
drawCart();
