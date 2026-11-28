import "/caja.js";

const field=id=>document.getElementById(id);
const form=field("auth"),keyField=field("token");
const navigation=MesaNav.mount();
let entering=false,activeScope=null;
const scanDraft="anaquel/caja/lectura";

function showReturnLink(member){
  const link=field("backToMesa"),path=sessionStorage.getItem("anaquel/origen-tarea");
  link.hidden=true;
  if(!path || !path.startsWith("/app/"))return;
  const target=new URL(path,location.origin),section=target.pathname==="/app/compras"?"pedidos-proveedor":target.pathname.slice(5);
  if(target.origin!==location.origin || section==="inicio" || !MesaNav.permits(member,section))return;
  link.href=target.pathname+target.search;
  link.textContent="Volver a "+MesaNav.groups[section][0];
  link.hidden=false;
}


async function openRegister(login){
  if(!login || !["caja","gerencia"].includes(login.role))throw Error("Para abrir el punto de venta use una clave de caja o gerencia.");
  if(!/^[a-f0-9]{64}$/.test(login.espacio) || !login.clave)throw Error("No se pudo identificar el puesto. Vuelva a entrar.");
  // Temporary credentials rotate. The server derives this stable scope from the individual account.
  await window.cashWorkspace.enter(login.clave,login.espacio);
  activeScope=login.espacio;
  const saved=sessionStorage.getItem(scanDraft);
  sessionStorage.removeItem(scanDraft);
  if(saved){
    try{
      const draft=JSON.parse(saved);
      if(draft.scope===activeScope && draft.shift && draft.shift===window.cashWorkspace.shiftId() && typeof draft.text==="string"){
        field("q").value=draft.text;
      }
    }catch{}
  }
  const member=window.cashWorkspace.member();
  navigation.show(member,"caja");
  showReturnLink(member);
}
document.addEventListener("click",event=>{
  const link=event.target.closest("a[href]");
  if(!link || link.target || link.id==="cash-link" || link.origin!==location.origin || !link.pathname.startsWith("/app/"))return;
  if(event.button!==0 || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey)return;
  const shift=window.cashWorkspace.shiftId(),text=field("q").value;
  if(activeScope && shift && text)sessionStorage.setItem(scanDraft,JSON.stringify({scope:activeScope,shift,text}));
});
field("cash-link").onclick=event=>{
  if(event.button!==0 || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey)return;
  event.preventDefault();navigation.close(false);window.cashWorkspace.focus();
};
function lock(value){entering=value;keyField.disabled=value;form.querySelector("button").disabled=value;}

window.mesaRegister={
  async authenticate(key){
    if(entering)return;
    lock(true);
    try{await openRegister(await MesaSesion.enter(key));}
    finally{lock(false);if(!field("login").hidden)keyField.focus();}
  },
  async signOut(){
    await MesaSesion.exit();navigation.hide();activeScope=null;
    sessionStorage.removeItem(scanDraft);
    sessionStorage.removeItem("anaquel/origen-tarea");
    location.replace("/app/inicio");
  }
};

const browse=field("posBookFilters"),resultPanel=field("posBookMatches"),list=field("posBookList");
const price=new Intl.NumberFormat("es-MX",{style:"currency",currency:"MXN"});
let browseRevision=0,browseOffset=0,adding=false;
const browseActive=()=>window.cashWorkspace.active() && !field("checkout").hidden;
const filters=MesaFiltrosLibros.mount(browse,{api:window.cashWorkspace.readBooks,active:browseActive,change:()=>showBooks(0)});
async function showBooks(offset){
  const task=++browseRevision,selection=filters.values();
  browseOffset=offset;list.replaceChildren();field("posBookPaging").hidden=true;
  resultPanel.hidden=!Object.keys(selection).length;
  if(resultPanel.hidden || !browseActive())return;
  field("posBookCount").textContent="Consultando títulos…";
  try{
    const rows=await window.cashWorkspace.readBooks("/catalogo?"+new URLSearchParams({...selection,offset}));
    if(task!==browseRevision || !browseActive())return;
    const shown=rows.slice(0,6);
    field("posBookCount").textContent=shown.length?"Títulos "+(offset+1)+"–"+(offset+shown.length):"Sin coincidencias.";
    for(const book of shown){
      const line=document.createElement("div"),text=document.createElement("div"),name=document.createElement("strong"),info=document.createElement("small"),button=document.createElement("button");
      name.textContent=book.title;
      const stock=book.quantity<0?"Déficit de "+Math.abs(book.quantity):book.quantity===0?"Agotado":book.quantity===1?"Último ejemplar":book.quantity+" disponibles";
      info.textContent=[book.author,book.editorial,book.code,book.precio_abierto?"Precio abierto":book.price==null?"Precio por verificar":price.format(book.price/100),stock].filter(Boolean).join(" · ");
      text.append(name,info);button.type="button";button.className="secondary";button.textContent="Añadir";button.disabled=book.quantity<=0 || (!book.precio_abierto && book.price==null);
      button.setAttribute("aria-label","Añadir "+book.title);
      button.onclick=async()=>{
        if(adding || !browseActive())return;
        adding=true;button.disabled=true;
        try{
          if(await window.cashWorkspace.addFromCatalog(book)){
            ++browseRevision;filters.reset(false);resultPanel.hidden=true;browse.querySelector("details").open=false;
            field("q").focus();
          }else{field("posBookCount").textContent=field("scanState").textContent;button.disabled=false;}
        }catch(err){field("posBookCount").textContent=err.message;button.disabled=false;}
        finally{adding=false;}
      };
      line.append(text,button);list.append(line);
    }
    field("posBookPaging").hidden=!offset && rows.length<=6;field("posBookPrev").disabled=!offset;field("posBookNext").disabled=rows.length<=6;
  }catch(err){if(task===browseRevision && browseActive())field("posBookCount").textContent=err.message;}
}
field("posBookPrev").onclick=()=>showBooks(Math.max(0,browseOffset-6));
field("posBookNext").onclick=()=>showBooks(browseOffset+6);

function setupRefund(){
  const menu=field("refundMenu"),folio=field("refundFolio"),form=field("refund"),status=field("refundLookupStatus");
  const book=field("refundBook"),quantity=field("refundQty"),card=field("refundCard"),reason=field("refundReason");
  const money=cents=>price.format(cents/100);
  let ticket=null,revision=0;
  function reset(){
    ++revision;ticket=null;form.hidden=true;status.textContent="";reason.value="";field("refundSlipReference").value="";
  }
  function selectTicket(id){
    reset();folio.value=id;
    if(menu.open && id)lookup();
  }
  function split(){
    const line=ticket?.partidas.find(row=>row.articulo===book.value);
    const units=quantity.valueAsNumber;
    if(!line || !Number.isInteger(units) || units<1 || units>line.disponibles)throw Error("Revise las unidades disponibles para devolver.");
    const total=units*line.precio;
    const cashLeft=ticket.pagos.find(p=>p.medio==="efectivo")?.disponible||0;
    const cardLeft=ticket.pagos.find(p=>p.medio==="tarjeta")?.disponible||0;
    return {line,units,total,min:Math.max(0,total-cashLeft),max:Math.min(cardLeft,total)};
  }
  function amounts(){
    const {line,units,total,min,max}=split();
    const bank=window.cashWorkspace.parseAmount(card.value);
    if(bank<min || bank>max)throw Error("El reembolso en tarjeta debe estar entre "+money(min)+" y "+money(max)+".");
    const payments={};
    if(bank)payments.tarjeta=bank;
    if(total-bank)payments.efectivo=total-bank;
    if(total===0)payments[ticket.pagos[0].medio]=0;
    return {line,units,total,bank,payments};
  }
  function preview(suggest){
    const button=field("submitRefund"),output=field("refundPreview");
    if(suggest)field("refundSlipReference").value="";
    try{
      if(suggest){
        const bounds=split();
        card.value=(bounds.min/100).toFixed(2);card.readOnly=bounds.min===bounds.max;
      }
      const {line,total,bank}=amounts();
      cardTypes.slipFields(bank,field("refundSlipReference").value);
      output.textContent="Reembolso "+money(total)+" · Efectivo "+money(total-bank)+" · Tarjeta "+money(bank);
      const detail=window.AnaquelTicketBarcode.discountDetail(line.precio_lista,line.precio,money);
      if(detail)output.textContent+=" · "+detail+" · Cobrado "+money(line.precio)+" por unidad";
      button.disabled=false;
    }catch(err){output.textContent=err.message;button.disabled=true;}
    window.cashWorkspace.refreshRefundSlip();
  }
  function selectLine(){
    quantity.max=ticket.partidas.find(row=>row.articulo===book.value).disponibles;
    quantity.value="1";preview(true);
  }
  async function lookup(){
    const input=folio.value.trim();
    reset();if(!input)return;
    const version=revision;
    status.textContent="Consultando el ticket…";
    try{
      const id=window.AnaquelTicketBarcode.lookup(input);
      const data=await window.cashWorkspace.refundInfo(id);
      if(version!==revision)return;
      folio.value=id;ticket=data;
      const lines=ticket.partidas.filter(row=>row.disponibles>0);
      if(!lines.length){status.textContent="Todas las unidades de este ticket ya se devolvieron.";return;}
      book.replaceChildren(...lines.map(row=>new Option(row.titulo+" · "+row.codigo+" · "+row.disponibles+" de "+row.vendidas+" por devolver",row.articulo)));
      const type=ticket.pagos.find(p=>p.medio==="tarjeta")?.tarjeta_tipo;
      field("refundCardLabel").textContent="Reembolso en "+cardTypes.label(type).toLowerCase()+" (MXN)";
      field("refundBalances").textContent="Saldo por medio de pago · "+ticket.pagos.map(p=>(p.medio==="efectivo"?"Efectivo":cardTypes.label(p.tarjeta_tipo))+" "+money(p.disponible)).join(" · ");
      status.textContent="";form.hidden=false;selectLine();
    }catch(err){if(version===revision)status.textContent=err.message;}
  }
  folio.oninput=reset;
  field("refundLookup").onsubmit=e=>{e.preventDefault();lookup();};
  menu.ontoggle=()=>{
    if(!menu.open || field("refundOrigin").value==="archivo")return;
    folio.focus();folio.select();
    if(folio.value.trim())lookup();
  };
  field("refundSlipReference").oninput=()=>preview(false);
  book.onchange=selectLine;quantity.oninput=()=>preview(true);card.oninput=()=>preview(false);
  return {reset:()=>selectTicket(""),selectTicket,async submit(){
    if(!ticket || form.hidden || ticket.venta!==folio.value.trim())throw Error("Consulte el folio de la venta.");
    const {line,units,payments}=amounts();
    try{await window.cashWorkspace.refund(ticket.venta,line.articulo,units,payments,reason.value,field("refundSlipReference").value);}
    catch(err){
      if(err.status===400 || err.status===409){
        const previousReason=reason.value;
        await lookup();
        if(!form.hidden){
          reason.value=previousReason;
          status.textContent=err.message+" Revise los saldos actualizados.";
          quantity.focus();
        }
      }
      throw err;
    }
  }};
}
window.mesaRefund=setupRefund();

async function resume(){
  lock(true);
  try{
    const code=new URLSearchParams(location.hash.slice(1)).get("entrada");
    if(code)history.replaceState(null,"",location.pathname+location.search);
    const login=await MesaSesion.resume(code);
    if(login)await openRegister(login);
  }catch(err){field("status").textContent=err.message;}
  finally{lock(false);if(!field("login").hidden)keyField.focus();}
}
window.addEventListener("pageshow",event=>{if(event.persisted)location.reload();});
resume();
