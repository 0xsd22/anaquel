"use strict";
window.MesaComprobantesCaja=(()=>{
  const clock=new Intl.DateTimeFormat("es-MX",{hour:"2-digit",minute:"2-digit",second:"2-digit",timeZone:"America/Mexico_City"});
  const localDay=new Intl.DateTimeFormat("sv-SE",{year:"numeric",month:"2-digit",day:"2-digit",timeZone:"America/Mexico_City"});
  const columns=[["Hora",{key:"at",first:"desc"}],["Comprobante","tipo"],["Total",{key:"total_centavos",first:"desc"}],["Tarjeta",{key:"tarjeta_centavos",first:"desc"}],["Voucher","referencia_terminal"]];
  const types={venta:"Venta",devolucion:"Devolución"};
  function terminalNote(kind){return kind==="devolucion"?"Compruebe el reembolso en la terminal antes de repetirlo.":"Compruebe el cargo en la terminal antes de volver a cobrar con tarjeta.";}
  function add(parent,tag,text){
    const element=document.createElement(tag);
    if(text!=null)element.textContent=text;
    parent.append(element);return element;
  }
  function button(parent,label,run){
    const b=add(parent,"button",label);b.type="button";b.className="secondary";b.onclick=run;return b;
  }
  function amountCents(value){
    const match=/^(\d{1,8})(?:[.,](\d{1,2}))?$/.exec(value.trim());
    if(!match)throw Error("Indique el importe en pesos, con hasta dos decimales.");
    const amount=Number(match[1])*100+Number((match[2]||"").padEnd(2,"0"));
    if(amount<1 || amount>1999999998)throw Error("Indique un importe entre $0.01 y $19,999,999.98.");
    return amount;
  }
  function scanReceipt(parent,id){
    const details=add(parent,"details");details.dataset.receiptScan="";
    add(details,"summary","Probar lectura del comprobante");
    const form=add(details,"form");
    const label=add(form,"label","Escanee el código del comprobante impreso");
    const input=add(label,"input");
    input.name="lectura";input.autocomplete="off";input.autocapitalize="off";input.spellcheck=false;
    const submit=add(form,"button","Comprobar lectura");submit.type="submit";
    const status=add(form,"p");status.dataset.scanResult="";status.setAttribute("role","status");
    function clear(){
      delete status.dataset.state;status.textContent="";
    }
    details.ontoggle=()=>{
      if(details.open)input.focus();
      else {input.value="";clear();}
    };
    input.oninput=clear;
    form.onsubmit=event=>{
      event.preventDefault();
      const scanned=window.AnaquelTicketBarcode.decode(input.value);
      const state=scanned===null?"invalido":scanned===id?"coincide":"distinto";
      status.dataset.state=state;
      status.textContent={invalido:"Lectura inválida. Vuelva a escanear el código del comprobante.",
        coincide:"El código coincide con este comprobante.",distinto:"El código corresponde a otro comprobante."}[state];
      input.value="";input.focus();
    };
  }
  function open({api,mxn,command,active}){
    if(document.querySelector("#myReceiptDialog[open]"))return;
    const dialog=add(document.body,"dialog");dialog.id="myReceiptDialog";
    dialog.setAttribute("aria-labelledby","ownReceiptsTitle");
    dialog.innerHTML=`<header><h2 id="ownReceiptsTitle">Mis comprobantes</h2><button type="button" data-close class="secondary">Cerrar</button></header>
      <section data-list><form>
        <label>Día<input name="dia" type="date" required></label>
        <label>Tipo<select name="tipo"><option value="todos">Todos</option><option value="venta">Ventas</option><option value="devolucion">Devoluciones</option></select></label>
        <label>Folio del voucher<input name="voucher" maxlength="64" autocomplete="off" spellcheck="false"></label>
        <label>Buscar importe en<select name="campo"><option value="total">Total del comprobante</option><option value="tarjeta">Importe en tarjeta</option></select></label>
        <label>Importe (MXN)<input name="importe" inputmode="decimal" autocomplete="off" placeholder="0.00"></label>
        <button type="submit">Buscar</button></form>
        <p data-status role="status"></p><div data-results></div><nav data-pages aria-label="Páginas de comprobantes"></nav></section>
      <section data-detail hidden></section>`;
    const find=s=>dialog.querySelector(s), form=find("form"),fields=form.elements;
    const list=find("[data-list]"),detail=find("[data-detail]"),status=find("[data-status]"),results=find("[data-results]"),pager=find("[data-pages]");
    const previous=document.activeElement;
    let controller=null,returnTo=null,sort={key:"at",dir:"desc"};
    function request(){
      controller?.abort();controller=new AbortController();return controller;
    }
    function current(read){return dialog.open && active() && controller===read && !read.signal.aborted;}
    dialog.onclose=()=>{controller?.abort();dialog.remove();if(previous?.isConnected && active())previous.focus({preventScroll:true});};
    find("[data-close]").onclick=()=>dialog.close();
    fields.dia.value=localDay.format(command?.createdAt?new Date(command.createdAt):new Date());
    if(command){
      const note=add(list,"p","La operación sigue pendiente en Caja.");note.className="receipt-note";
      form.before(note);
      fields.tipo.value=command.path==="ventas"?"venta":"devolucion";
      fields.voucher.value=command.body.referencia_terminal||"";
      const card=command.body.payments?.tarjeta;
      const sum=Object.values(command.body.payments||{}).reduce((n,x)=>n+x,0);
      if(card>0)fields.campo.value="tarjeta";
      if((card||sum)>0)fields.importe.value=((card||sum)/100).toFixed(2);
    }
    function back(){
      controller?.abort();detail.hidden=true;detail.replaceChildren();list.hidden=false;
      returnTo?.focus({preventScroll:true});
    }
    async function showReceipt(row,from){
      returnTo=from;
      const read=request();
      detail.replaceChildren();list.hidden=true;detail.hidden=false;
      button(detail,"Volver a resultados",back).focus();
      add(detail,"h3",row.tipo==="venta"?"Ticket de venta":"Comprobante de devolución");
      const message=add(detail,"p","Consultando comprobante…");message.setAttribute("role","status");
      try{
        const sale=row.tipo==="venta", id=encodeURIComponent(row.folio);
        const record=await api(sale?"ventas/"+id:"devoluciones/"+id+"/comprobante",{signal:read.signal});
        if(!current(read))return;
        if(record.id!==row.folio)throw Error("El folio del comprobante es distinto al seleccionado.");
        const tickets=window.AnaquelTicketBarcode;
        const text=sale?tickets.saleText(record,mxn):tickets.refundText(record,mxn);
        message.remove();
        const paper=add(detail,"pre",text);tickets.append(paper,row.folio,sale?"ticket":"comprobante de devolución");
        const print=button(add(detail,"div"),"Imprimir copia",()=>sale?tickets.printSale(record,mxn,true):tickets.printRefund(record,mxn));
        print.dataset.printCopy="";
        scanReceipt(detail,record.id);
      }catch(error){
        if(current(read)){message.textContent=error.message;button(detail,"Volver a consultar",()=>showReceipt(row,from));}
      }
    }
    async function load(filters,offset){
      const read=request();
      results.replaceChildren();pager.replaceChildren();status.textContent="Consultando comprobantes…";
      try{
        const params=new URLSearchParams({...filters,...MesaOrden.params(sort),offset});
        const page=await api("caja/comprobantes?"+params,{signal:read.signal});
        if(!current(read))return;
        if(!page.filas.length){
          status.textContent="Sin comprobantes registrados para esta búsqueda."+((command || filters.voucher || filters.campo==="tarjeta")?" "+terminalNote(filters.tipo):"");
        }else{
          status.textContent=(offset+1)+"–"+(offset+page.filas.length)+" de "+page.total;
          const table=add(results,"table");table.setAttribute("aria-label","Comprobantes de caja");
          const head=table.createTHead().insertRow();
          for(const [label] of columns)add(head,"th",label).scope="col";
          MesaOrden.headers(table,columns.map(([,key])=>key),sort,(key,dir)=>{
            sort={key,dir};return load(filters,0);
          });
          const body=table.createTBody();
          for(const row of page.filas){
            const tr=body.insertRow();
            tr.insertCell().textContent=clock.format(new Date(row.at));
            const doc=tr.insertCell(),link=button(doc,types[row.tipo],()=>showReceipt(row,link));
            link.className="receipt-link";link.setAttribute("aria-label","Abrir "+types[row.tipo].toLowerCase()+" "+row.folio);
            add(doc,"small",row.folio.slice(-8));
            tr.insertCell().textContent=mxn(row.total_centavos);
            tr.insertCell().textContent=row.tarjeta_centavos?mxn(row.tarjeta_centavos):"—";
            tr.insertCell().textContent=row.referencia_terminal||"—";
          }
        }
        if(offset>0)button(pager,"Anterior",()=>load(filters,Math.max(0,offset-25)));
        if(offset+page.filas.length<page.total && page.filas.length)button(pager,"Siguiente",()=>load(filters,offset+25));
      }catch(error){
        if(current(read)){
          status.textContent=error.message+((command || filters.voucher)?" "+terminalNote(filters.tipo):"");
          button(results,"Volver a consultar",()=>load(filters,offset));
        }
      }
    }
    function search(){
      try{
        const filters={dia:fields.dia.value,tipo:fields.tipo.value,campo:fields.campo.value};
        const voucher=cardTypes.slip(fields.voucher.value);
        if(voucher)filters.voucher=voucher;
        if(fields.importe.value.trim()){
          filters.importe_centavos=amountCents(fields.importe.value);
        }
        return load(filters,0);
      }catch(error){controller?.abort();results.replaceChildren();pager.replaceChildren();status.textContent=error.message;}
    }
    form.onsubmit=e=>{e.preventDefault();search();};
    dialog.showModal();fields.dia.focus();search();
  }
  return {open};
})();
