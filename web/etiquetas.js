"use strict";

const stockLabels=(()=>{
  // Code 128 symbol run widths, in modules (ISO/IEC 15417).
  const patterns=(
    "212222 222122 222221 121223 121322 131222 122213 122312 132212 221213 "+
    "221312 231212 112232 122132 122231 113222 123122 123221 223211 221132 "+
    "221231 213212 223112 312131 311222 321122 321221 312212 322112 322211 "+
    "212123 212321 232121 111323 131123 131321 112313 132113 132311 211313 "+
    "231113 231311 112133 112331 132131 113123 113321 133121 313121 211331 "+
    "231131 213113 213311 213131 311123 311321 331121 312113 312311 332111 "+
    "314111 221411 431111 111224 111422 121124 121421 141122 141221 112214 "+
    "112412 122114 122411 142112 142211 241211 221114 413111 241112 134111 "+
    "111242 121142 121241 114212 124112 124211 411212 421112 421211 212141 "+
    "214121 412121 111143 111341 131141 114113 114311 411113 411311 113141 "+
    "114131 311141 411131 211412 211214 211232 2331112").split(" ");
  const digitBits="0001101 0011001 0010011 0111101 0100011 0110001 0101111 0111011 0110111 0001011".split(" ");
  const parity="LLLLLL LLGLGG LLGGLG LLGGGL LGLLGG LGGLLG LGGGLL LGLGLG LGLGGL LGGLGL".split(" ");
  const dot=25.4/300;
  const invert=bits=>bits.replace(/[01]/g,b=>b==="1"?"0":"1");

  function symbol(book){
    if(book.scan_isbn){
      const isbn=book.scan_isbn;
      let left="",right="";
      for(let i=1;i<=6;i++){
        const bits=digitBits[isbn[i]];
        left+=parity[isbn[0]][i-1]==="L"?bits:invert(bits).split("").reverse().join("");
      }
      for(const d of isbn.slice(7))right+=invert(digitBits[d]);
      return {format:"EAN-13",text:isbn,bits:"101"+left+"01010"+right+"101",before:11,after:7,module:4*dot};
    }
    const value=book.code;
    if(!/^[\x20-\x7e]+$/.test(value))return {text:value,reason:"Código interno en texto · caracteres fuera de Code 128 B"};
    const bits=code128Bits(104,Array.from(value,ch=>ch.charCodeAt(0)-32));
    const modules=bits.length+20;
    const dots=Math.min(4,Math.floor(56/(modules*dot)));
    if(dots<3)return {text:value,reason:"Código interno en texto · longitud superior al ancho del rollo"};
    return {format:"Code 128 B",text:value,bits,before:10,after:10,module:dots*dot};
  }
  function code128Bits(start,values){
    const checksum=values.reduce((sum,n,i)=>sum+n*(i+1),start)%103;
    return [start,...values,checksum,106].map(n=>Array.from(patterns[n],(w,i)=>(i%2===0?"1":"0").repeat(Number(w))).join("")).join("");
  }

  const uuid=/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
  function ticketDigits(id){
    if(typeof id!=="string" || !uuid.test(id))return null;
    return BigInt("0x"+id.replaceAll("-","")).toString().padStart(40,"0");
  }
  function ticketId(scan){
    if(typeof scan!=="string")return null;
    const digits=scan.startsWith("]C0")?scan.slice(3):scan;
    if(!/^\d{40}$/.test(digits))return null;
    const n=BigInt(digits);
    if(n>=(1n<<128n))return null;
    const hex=n.toString(16).padStart(32,"0");
    return [hex.slice(0,8),hex.slice(8,12),hex.slice(12,16),hex.slice(16,20),hex.slice(20)].join("-");
  }
  function lookupTicket(value){
    const raw=value.trim();
    if(/^\d{40}$/.test(raw) || raw.startsWith("]C0")){
      const id=ticketId(raw);
      if(!id)throw Error("Código de barras inválido. Escanee de nuevo o escriba el folio.");
      return id;
    }
    return uuid.test(raw)?raw.toLowerCase():raw;
  }
  function appendTicket(parent,id,label="ticket"){
    const digits=ticketDigits(id);if(!digits)return;
    const spec={format:"Code 128 C",text:digits,bits:code128Bits(105,digits.match(/../g).map(Number)),before:10,after:10,module:2*25.4/203};
    const svg=graphic(parent.ownerDocument,spec);
    svg.setAttribute("data-ticket-barcode",digits);
    svg.setAttribute("aria-label","Código de barras del "+label+" "+id);
    parent.append(svg);
  }
  function cashDetails(ticket,formatPrice){
    if(!Number.isSafeInteger(ticket.efectivo_recibido)||!Number.isSafeInteger(ticket.cambio))return [];
    return [["Efectivo recibido",formatPrice(ticket.efectivo_recibido)],["Cambio",formatPrice(ticket.cambio)]];
  }
  function discountDetail(list,price,money){
    return Number.isSafeInteger(list) && list>price
      ? "Lista "+money(list)+" · Descuento "+money(list-price)+" por unidad" : "";
  }
  const practice=document.documentElement.dataset.modoCaja!=="operacion";
  const practiceLabel=practice?"CAJA DE PRÁCTICA":"";
  function paperHeading(){return practiceLabel?["Anaquel",practiceLabel]:["Anaquel"];}
  function saleText(ticket,formatPrice){
    return [...paperHeading(),"Folio "+ticket.id,ticket.at,...[window.MesaNav.receiptContext(ticket.location)].filter(Boolean),ticket.cashier,"",
      ...ticket.lines.flatMap(l=>{
        const detail=discountDetail(l.list_price,l.price,formatPrice);
        const unit=l.precio_abierto||detail?" · "+formatPrice(l.price)+" por unidad":"";
        const line=l.quantity+" × "+l.title+unit+"  "+formatPrice(l.quantity*l.price);
        return detail?[line,detail]:[line];
      }),
      "Total "+formatPrice(ticket.total),...ticket.payments.flatMap(p=>[cardTypes.payment(p)+" "+formatPrice(p.amount),
        ...(p.method==="tarjeta"&&p.referencia_terminal?["Voucher de cobro "+p.referencia_terminal]:[])]),
      ...cashDetails(ticket,formatPrice).map(([label,amount])=>label+" "+amount)].join("\n");
  }
  function printReceipt(attribute,content,barcode,label){
    document.querySelector("body > [data-report-sale-paper], body > [data-register-slip-paper]")?.remove();
    const paper=document.createElement("section");paper.setAttribute(attribute,"");
    if(attribute!=="data-report-sale-paper")paper.setAttribute("data-register-slip-paper","");
    const text=document.createElement("pre");text.textContent=content;paper.append(text);
    if(barcode)appendTicket(paper,barcode,label);
    document.body.append(paper);
    const cleanup=()=>{paper.remove();window.removeEventListener("afterprint",cleanup);};
    window.addEventListener("afterprint",cleanup);
    try{window.print();}catch(err){cleanup();throw err;}
  }
  function printSale(ticket,formatPrice,register=false){printReceipt(register?"data-register-slip-paper":"data-report-sale-paper",saleText(ticket,formatPrice),ticket.id);}
  const localTime=new Intl.DateTimeFormat("es-MX",{dateStyle:"short",timeStyle:"medium",timeZone:"America/Mexico_City"});
  function cashEntryText(entry,money){
    const n=entry.importe_centavos;
    if(!Number.isSafeInteger(n) || n===0 || entry.tipo!==(n>0?"entrada":"salida"))throw Error("El movimiento no tiene un importe válido.");
    return [...paperHeading(),"Comprobante de "+entry.tipo+" de efectivo","Folio "+entry.id,"Turno "+entry.turno,
      "Fecha: "+localTime.format(new Date(entry.fecha))+" (Ciudad de México)","Cajero: "+entry.cajero,
      ...(entry.operador!==entry.cajero?["Registró: "+entry.operador]:[]),
      "Importe (MXN) "+(n>0?"+":"")+money(n),"Motivo: "+entry.motivo].join("\n");
  }
  function printCashEntry(entry,money){printReceipt("data-report-cash-paper",cashEntryText(entry,money),entry.id,"comprobante de efectivo");}
  function refundText(r,money){
    if(!Number.isSafeInteger(r.amount) || r.amount<0 || !Number.isSafeInteger(r.price) ||
      !Number.isSafeInteger(r.quantity) || r.quantity<1 || r.price*r.quantity!==r.amount ||
      !Array.isArray(r.payments) || !r.payments.length || r.payments.some(p=>!["tarjeta","efectivo"].includes(p.method) || !Number.isSafeInteger(p.amount) || p.amount<0) ||
      r.payments.reduce((sum,p)=>sum+p.amount,0)!==r.amount)throw Error("Revisa los importes del comprobante de devolución.");
    return [...paperHeading(),"Comprobante de devolución","Folio de devolución "+r.id,"Ticket de origen "+r.sale,
      "Fecha: "+localTime.format(new Date(r.at))+" (Ciudad de México)","",r.title,"Código: "+r.code,r.quantity+" × "+money(r.price),
      ...[discountDetail(r.list_price,r.price,money)].filter(Boolean),
      "Total devuelto (MXN) "+money(r.amount),...r.payments.flatMap(p=>[cardTypes.payment(p)+" "+money(p.amount),
        ...(p.method==="tarjeta" && p.amount>0 && p.referencia_terminal?["Voucher de devolución "+p.referencia_terminal]:[])])].join("\n");
  }
  function printRefund(r,money){printReceipt("data-report-refund-paper",refundText(r,money),r.id,"comprobante de devolución");}
  window.AnaquelTicketBarcode={encode:ticketDigits,decode:ticketId,lookup:lookupTicket,append:appendTicket,saleText,printSale,discountDetail,cashDetails,cashEntryText,printCashEntry,refundText,printRefund,practice,practiceLabel,paperHeading};
  function graphic(doc,s){
    const ns="http://www.w3.org/2000/svg",svg=doc.createElementNS(ns,"svg");
    const width=s.before+s.bits.length+s.after;
    const barHeight=s.format==="EAN-13"?70:50;
    const height=barHeight+(s.format==="EAN-13"?5:0);
    svg.setAttribute("viewBox","0 0 "+width+" "+height);
    svg.setAttribute("width",(width*s.module)+"mm");svg.setAttribute("height",(height*s.module)+"mm");
    svg.setAttribute("aria-label",s.format+" "+s.text);svg.setAttribute("role","img");
    for(const run of s.bits.matchAll(/1+/g)){
      const r=doc.createElementNS(ns,"rect");
      const guard=s.format==="EAN-13" && (run.index<3 || (run.index>=45 && run.index<=49) || run.index>=92);
      r.setAttribute("x",s.before+run.index);r.setAttribute("width",run[0].length);
      r.setAttribute("height",guard?height:barHeight);r.setAttribute("fill","#000");svg.append(r);
    }
    return svg;
  }
  function text(doc,parent,tag,value){
    const e=doc.createElement(tag);e.textContent=value;parent.append(e);return e;
  }
  function makeLabel(doc,book,formatPrice){
    const label=doc.createElement("article"),s=symbol(book);
    label.className="stock-label";
    const title=text(doc,label,"h2",book.title);title.title=book.title;
    const amount=text(doc,label,"strong",book.price==null?"Precio sin registrar":formatPrice(book.price)+" MXN");
    if(s.format)label.append(graphic(doc,s));else text(doc,label,"small",s.reason);
    text(doc,label,"p",s.text).className="readable";
    return {label,amount};
  }
  function reserveBatch(){
    const popup=window.open("about:blank","_blank");
    if(popup){
      popup.opener=null;popup.document.documentElement.lang="es-MX";popup.document.title="Etiquetas · Anaquel";
      popup.document.body.textContent="Preparando etiquetas de la recepción…";
    }
    return popup;
  }
  async function batch(documentId,api,formatPrice,options={}){
    const popup=Object.hasOwn(options,"popup")?options.popup:reserveBatch();
    if(!popup || popup.closed)throw Error("Permita las ventanas de impresión y pulse Reimprimir etiquetas.");
    const doc=popup.document,css=doc.createElement("link");
    css.rel="stylesheet";css.href=new URL("/etiqueta.css",location.origin).href;
    const ready=new Promise((yes,no)=>{css.onload=yes;css.onerror=()=>no(Error("No se pudo cargar el formato de etiquetas."));});
    doc.head.append(css);
    const get=()=>api("/inventario/etiquetas?"+new URLSearchParams({documento:documentId}));
    try{
      let [data]=await Promise.all([get(),ready]);
      if(popup.closed)return;
      if(!data.total)throw Error("La recepción no tiene unidades para etiquetar.");
      const size=200;
      let first=0,last=0,busy=false,signature="";
      doc.body.replaceChildren();
      const controls=doc.createElement("section");controls.className="controls";doc.body.append(controls);
      text(doc,controls,"h1","Etiquetas de recepción");
      text(doc,controls,"p",data.referencia+" · "+data.total+" etiquetas · Brother QL-810W · 62 × 54 mm");
      const range=text(doc,controls,"p",""),actions=doc.createElement("div");actions.className="batch-controls";controls.append(actions);
      const print=text(doc,actions,"button","Imprimir"),prev=text(doc,actions,"button","Anterior"),next=text(doc,actions,"button","Siguiente");
      const status=text(doc,controls,"p","");status.setAttribute("role","status");
      const pages=doc.createElement("main");doc.body.append(pages);
      const fingerprint=rows=>JSON.stringify(rows.map(b=>[b.id,b.code,b.scan_isbn,b.price,b.title,b.cantidad]));
      function render(){
        last=Math.min(data.total,first+size);let index=0,plain=0;
        const fragment=doc.createDocumentFragment();
        for(const book of data.articulos){
          const count=Math.max(0,Math.min(last,index+book.cantidad)-Math.max(first,index));index+=book.cantidad;
          if(!count)continue;
          const {label}=makeLabel(doc,book,formatPrice);
          if(!label.querySelector("svg"))plain+=count;
          for(let i=0;i<count;i++)fragment.append(i?label.cloneNode(true):label);
        }
        pages.replaceChildren(fragment);
        signature=fingerprint(data.articulos);
        range.textContent="Etiquetas "+(first+1)+"–"+last+" de "+data.total+".";
        next.hidden=prev.hidden=data.total<=size;prev.disabled=first===0;next.disabled=last===data.total;
        status.textContent=plain?plain+" etiquetas tienen un código que sólo cabe en texto. Revise el lote antes de imprimir.":"";
        return plain;
      }
      const plain=render();
      async function send(refresh){
        if(busy || popup.closed)return;
        busy=true;actions.inert=true;
        try{
          if(refresh){
            const latest=await get();
            if(popup.closed)return;
            if(fingerprint(latest.articulos)!==signature){
              data=latest;render();status.textContent+=" Los datos de la etiqueta cambiaron. Revise el lote y vuelva a pulsar Imprimir.";return;
            }
          }
          await doc.fonts.ready;
          if(!popup.closed)popup.print();
        }catch(err){status.textContent=err.message;}
        finally{busy=false;actions.inert=false;}
      }
      print.onclick=()=>send(true);
      prev.onclick=()=>{first=Math.max(0,first-size);render();};
      next.onclick=()=>{first=last;render();};
      if(options.autoPrint && !plain)await send(false);
    }catch(err){if(!popup.closed)doc.body.textContent=err.message;throw err;}
  }
  async function preview(book,load,formatPrice=money){
    const popup=window.open("about:blank","_blank");
    if(!popup)throw Error("Permita las ventanas emergentes del navegador y vuelva a imprimir la etiqueta.");
    popup.opener=null;
    const doc=popup.document;
    doc.documentElement.lang="es-MX";doc.title="Etiqueta · Anaquel";
    const css=doc.createElement("link");css.rel="stylesheet";css.href=new URL("/etiqueta.css",location.origin).href;
    const loaded=new Promise((ok,fail)=>{css.onload=ok;css.onerror=()=>fail(Error("No se pudo cargar el formato de etiqueta."));});
    doc.head.append(css);
    doc.body.textContent="Preparando etiqueta…";
    try{
      const [current]=await Promise.all([load(book),loaded]);
      if(popup.closed)return;
      doc.body.replaceChildren();
      const tools=doc.createElement("section");tools.className="controls";doc.body.append(tools);
      text(doc,tools,"h1","Etiqueta de inventario");
      text(doc,tools,"p","Brother QL-810W · Rollo continuo de 62 mm. Seleccione 62 × 54 mm, escala 100 % y desactive encabezados y pies.");
      const print=text(doc,tools,"button","Imprimir etiqueta");print.type="button";
      const {label,amount}=makeLabel(doc,current,formatPrice);label.id="label";doc.body.append(label);
      await doc.fonts.ready;
      const status=text(doc,tools,"p","");
      status.setAttribute("role","status");
      let shownPrice=current.price;
      print.onclick=async()=>{
        print.disabled=true;
        try{
          const latest=await load(book);
          if(latest.price!==shownPrice){
            shownPrice=latest.price;
            amount.textContent=formatPrice(shownPrice)+" MXN";
            status.textContent="Cambió el precio. Revise el importe actualizado y vuelva a pulsar Imprimir etiqueta.";
          }else{
            status.textContent="";
            popup.print();
          }
        }catch(err){status.textContent=err.message;}
        finally{print.disabled=false;print.focus();}
      };
      print.focus();
    }catch(err){
      if(!popup.closed)doc.body.textContent=err.message;
      throw err;
    }
  }
  return {symbol,preview,reserveBatch,batch};
})();
