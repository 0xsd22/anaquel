"use strict";

window.MesaProducto=(()=>{
  const local=new Intl.DateTimeFormat("sv-SE",{timeZone:"America/Mexico_City"});
  const short=new Intl.DateTimeFormat("es-MX",{day:"numeric",month:"short",timeZone:"UTC"});
  const long=new Intl.DateTimeFormat("es-MX",{day:"numeric",month:"short",year:"numeric",timeZone:"UTC"});
  const digits=new Intl.NumberFormat("es-MX");
  const utc=d=>new Date(d+"T12:00:00Z");
  const move=(d,n)=>new Date(utc(d).getTime()+86400000*n).toISOString().slice(0,10);
  const date=(d,brief=false)=>(brief?short:long).format(utc(d));
  const valid=d=>/^\d{4}-\d\d-\d\d$/.test(d||"") && Number.isFinite(utc(d).getTime()) && utc(d).toISOString().slice(0,10)===d;
  const read=(path,options)=>path+"?"+new URLSearchParams(options);
  const missing=value=>value==null || String(value).trim()===""?"Sin registrar":String(value);
  const decimal=value=>{
    const m=String(value).match(/^(-?)(\d+)(?:\.(\d{1,4}))?$/);
    if(!m)throw Error("Importe sin una precisión válida.");
    return (m[1]?-1n:1n)*(BigInt(m[2])*10000n+BigInt((m[3]||"").padEnd(4,"0")));
  };
  const amount=n=>(n<0n?"−":"")+"$"+digits.format((n<0n?-n:n)/10000n)+"."+String((n<0n?-n:n)%10000n).padStart(4,"0").replace(/0+$/,"").padEnd(2,"0");
  function series(rows,from,to){
    const span=Math.round((utc(to)-utc(from))/86400000)+1;
    const step=span<=14?1:span<=98?7:0,years=span>7300?10:span>730?1:0,groups=[];
    for(let start=from;start<=to;){
      const current=utc(start);
      const next=step?move(start,step):new Date(Date.UTC(current.getUTCFullYear()+years,years?0:current.getUTCMonth()+1,1,12)).toISOString().slice(0,10);
      const last=move(next,-1);groups.push({start,end:last>to?to:last,units:0,revenue:0n});start=next;
    }
    let index=0;
    for(const row of [...rows].sort((a,b)=>a.dia.localeCompare(b.dia))){
      if(row.dia<from || row.dia>to)continue;
      while(groups[index].end<row.dia)index++;
      groups[index].units+=Number(row.unidades);groups[index].revenue+=decimal(row.importe);
    }
    return {groups,interval:step===1?"día":step===7?"semana":years===10?"decenio":years===1?"año":"mes"};
  }

  function warehouseHistory(ctx,page,id,registered){
    const e=ctx.esc;
    const panel=document.createElement("details");
    panel.className="mesa-card mp-warehouse";
    panel.innerHTML='<summary>Movimientos de almacén <span>Archivo histórico</span></summary>'+
      '<form class="mp-controls"><label>Desde<input type="date" name="desde"></label><label>Hasta<input type="date" name="hasta"></label>'+
      '<button class="mesa-button" type="submit">Aplicar fechas</button><button class="mp-link" type="button" data-clear>Quitar fechas</button></form>'+
      '<p class="mp-caption" data-cutoff></p><p role="status" data-status></p><div data-history></div>';
    page.append(panel);
    const form=panel.querySelector("form"),host=panel.querySelector("[data-history]"),status=panel.querySelector("[data-status]");
    const fields=form.elements;
    if(!registered){
      form.hidden=true;status.textContent="El artículo no tiene ficha de existencias en el inventario.";return;
    }
    let opened=false,version=0,order={key:"fecha",dir:"desc"},range={};
    const names=["Fecha y hora","Tipo de movimiento","Unidades de stock","Saldo registrado","Variación","Documento de origen"];
    const keys=["fecha","tipo_mov","cantidad","saldo","variacion","documento"];
    const present=v=>v!=null && v!=="";
    const units=(v,signed=false)=>!present(v)?"Sin dato":(signed && v>0?"+":"")+digits.format(v);
    function localStamp(raw){
      if(!present(raw))return "Sin fecha";
      const value=String(raw),day=value.slice(0,10);
      if(!valid(day))return value;
      const time=value.slice(10).match(/^[T ](\d\d:\d\d(?::\d\d(?:\.\d+)?)?)/);
      const zone=value.match(/(Z|[+-]\d\d:\d\d)$/);
      return date(day)+(time?" · "+time[1].replace(/\.0+$/,""):"")+(zone?(zone[1]==="Z"?" UTC":" UTC"+zone[1]):"");
    }
    function row(r){
      const details=[["Movimiento de origen",r.codigo],["Operación",r.operacion],["Afecta stock (código)",r.afecta_stock],
        ["Cantidad total de origen",units(r.cantidad_total)],["Reservado registrado",units(r.reservado)],
        ["Fecha del documento",localStamp(r.fecha_documento)],["Código de operador",r.operador]];
      const fact=([label,v])=>'<div><dt>'+label+'</dt><dd>'+e(present(v)?String(v):"Sin dato")+'</dd></div>';
      const stamp='<details class="mp-movement"><summary aria-label="'+e("Ver datos del movimiento "+(r.codigo??"")+" del "+localStamp(r.fecha))+'">'+e(localStamp(r.fecha))+'</summary><dl>'+details.map(fact).join("")+'</dl></details>';
      const document=[present(r.documento)?"Ref. "+r.documento:"Sin referencia",present(r.tipo_doc)?"Tipo "+r.tipo_doc:null].filter(Boolean).join(" · ");
      const receipt=r.entrega_proveedor_historica;
      const source=receipt?'<a href="/app/pedidos-proveedor?'+e(new URLSearchParams({origen:"historico",id:receipt}).toString())+'">'+e("Ver entrega "+receipt)+'</a>':e(document);
      const cells=[stamp,e(present(r.tipo_mov)?String(r.tipo_mov):"Sin tipo"),e(units(r.cantidad)),e(units(r.saldo)),
        e(present(r.variacion)?units(r.variacion,true):"Sin saldo anterior"),source];
      return '<tr role="row">'+cells.map((cell,i)=>'<td role="cell" data-label="'+names[i]+'">'+cell+'</td>').join("")+'</tr>';
    }
    async function load(offset,focus){
      const sequence=++version;
      const current=()=>ctx.active() && panel.isConnected && sequence===version;
      host.replaceChildren();host.setAttribute("aria-busy","true");status.textContent="Consultando movimientos…";
      try{
        const result=await ctx.api(read("/inventario/historial-articulo",{id,...range,offset,...MesaOrden.params(order)}));
        if(!current())return;
        panel.querySelector("[data-cutoff]").textContent=result.corte?"Corte del archivo · "+localStamp(result.corte):"";
        if(!result.publicado){status.textContent="Sin historial de almacén publicado.";return;}
        if(!result.registros.length){status.textContent=Object.keys(range).length?"Sin movimientos en las fechas consultadas.":"Sin movimientos de almacén archivados para este artículo.";return;}
        status.textContent="Movimientos "+digits.format(offset+1)+"–"+digits.format(offset+result.registros.length)+" de "+digits.format(result.total)+".";
        host.innerHTML='<div class="mp-scroll"><table role="table" aria-label="Movimientos de almacén archivados" class="mesa-table mesa-compact-table mesa-dense-table"><thead role="rowgroup"><tr role="row">'+
          names.map(n=>'<th role="columnheader" scope="col">'+n+'</th>').join("")+'</tr></thead><tbody role="rowgroup">'+result.registros.map(row).join("")+'</tbody></table></div>';
        MesaOrden.headers(host.querySelector("table"),keys,order,(key,dir)=>{order={key,dir};return load(0,'[data-sort="'+key+'"]');});
        if(offset>0 || result.siguiente!=null){
          const nav=document.createElement("nav");nav.setAttribute("aria-label","Páginas de movimientos de almacén");
          for(const [name,label,next] of [["prev","Anterior",offset?Math.max(0,offset-50):null],["next","Siguiente",result.siguiente]]){
            const button=document.createElement("button");button.type="button";button.className="mesa-button";button.dataset.page=name;
            button.textContent=label;button.disabled=next==null;button.onclick=()=>load(next,"[data-page]:enabled");nav.append(button);
          }host.append(nav);
        }
        if(focus && panel.open && document.activeElement===document.body)host.querySelector(focus)?.focus({preventScroll:true});
      }catch(err){
        if(!current())return;
        status.textContent="No se pudo consultar el historial de almacén.";
        host.innerHTML='<p role="alert">'+e(err.message)+'</p><button type="button" class="mesa-button">Reintentar</button>';
        host.querySelector("button").onclick=()=>load(offset,focus);
      }finally{if(current())host.removeAttribute("aria-busy");}
    }
    panel.ontoggle=()=>{if(panel.open && !opened){opened=true;load(0);}};
    const validate=()=>fields.hasta.setCustomValidity(fields.desde.value && fields.hasta.value && fields.desde.value>fields.hasta.value?"La fecha final debe ser igual o posterior a la inicial.":"");
    form.oninput=validate;
    form.onsubmit=event=>{
      event.preventDefault();validate();if(!form.reportValidity())return;
      range={};
      for(const k of ["desde","hasta"])if(fields[k].value)range[k]=fields[k].value;
      load(0);
    };
    form.querySelector("[data-clear]").onclick=()=>{form.reset();validate();range={};load(0);};
  }

  function stockAge(ctx,page,book,openDocument){
    const panel=document.createElement("details");
    panel.className="mesa-card mp-age";panel.dataset.product="age";
    panel.innerHTML='<summary>Antigüedad de las existencias</summary>'+
      '<p class="mp-caption">La antigüedad se calcula desde la recepción, contando primero la salida de las unidades más antiguas.</p>'+
      '<p role="status" data-age-state></p><div data-age-content></div>';
    page.append(panel);
    const state=panel.querySelector("[data-age-state]"),content=panel.querySelector("[data-age-content]");
    const bands=[["hasta_30","Hasta 30 días"],["dias_31_a_90","31–90 días"],["mas_de_90","Más de 90 días"],["edad_desconocida","Edad desconocida"]];
    const kinds={entrega_historica:"Apertura · entrega histórica",recepcion:"Recepción",consignacion_recepcion:"Recepción en consignación",sin_fecha:"Sin fecha acreditada"};
    let sequence=0,loaded=false,sort=null;
    function add(host,tag,text){const el=document.createElement(tag);el.textContent=text;host.append(el);return el;}
    function button(host,label,action){const el=add(host,"button",label);el.className="mesa-button";el.type="button";el.onclick=action;return el;}
    async function load(offset,focusPage=false){
      const version=++sequence,current=()=>ctx.active()&&panel.isConnected&&sequence===version;
      const restoreFocus=focusPage&&panel.contains(document.activeElement);
      loaded=true;content.replaceChildren();
      if(book.existencia_registrada===false){state.textContent="Sin saldo registrado en el inventario.";return;}
      state.textContent="Consultando la antigüedad…";content.setAttribute("aria-busy","true");
      try{
        const data=await ctx.api(read("/informes/antiguedad/articulo",{id:book.id,offset,...MesaOrden.params(sort)}));
        if(!current())return;
        if(data.unidades<=0){
          state.textContent=data.deficit_pendiente>0?"Saldo físico "+digits.format(data.unidades)+" · Déficit de "+digits.format(data.deficit_pendiente)+" unidades. No hay unidades que fechar.":"Saldo físico cero. No quedan unidades de recepciones anteriores.";
          return;
        }
        state.textContent=digits.format(data.unidades)+(data.unidades===1?" unidad en existencia.":" unidades en existencia.");
        const dl=add(content,"dl","");dl.className="mp-age-bands";
        for(const [key,label] of bands){
          const pair=add(dl,"div","");add(pair,"dt",label);add(pair,"dd",digits.format(data.tramos[key]));
        }
        const table=add(content,"table","");table.className="mesa-table mp-age-table";table.setAttribute("aria-label","Unidades restantes por recepción");
        const names=["Fecha de recepción","Unidades restantes","Origen"],head=table.createTHead().insertRow(),tbody=table.createTBody();
        for(const name of names)add(head,"th",name).scope="col";
        MesaOrden.headers(table,["fecha_recepcion","unidades","origen"],sort,(key,dir)=>{sort={key,dir};return load(0);});
        for(const r of data.filas){
          const row=tbody.insertRow(),cells=names.map(name=>{const cell=row.insertCell();cell.dataset.label=name;return cell;});
          cells[0].textContent=valid(r.fecha_recepcion)?date(r.fecha_recepcion):"Edad desconocida";
          cells[1].textContent=digits.format(r.unidades);cells[2].textContent=kinds[r.origen]||"Origen sin identificar";
          if(r.entrega_historica){
            const a=add(cells[2],"a","Ver entrega "+r.entrega_historica);a.href="/app/pedidos-proveedor?"+new URLSearchParams({origen:"historico",id:r.entrega_historica});
          }else if(r.movimiento_documentado){
            const doc=button(cells[2],"Ver documento",()=>openDocument(r.movimiento_documentado));doc.className="mp-link";
          }
          if(r.movimiento_historico!=null)add(cells[2],"small","Movimiento de almacén "+r.movimiento_historico);
        }
        if(offset>0||data.siguiente!=null){
          const nav=add(content,"nav","");nav.setAttribute("aria-label","Páginas de recepciones");
          const prev=button(nav,"Anterior",()=>load(Math.max(0,offset-50),true));prev.disabled=!offset;
          add(nav,"span",digits.format(offset+1)+"–"+digits.format(offset+data.filas.length));
          const next=button(nav,"Siguiente",()=>load(data.siguiente,true));next.disabled=data.siguiente==null;
          if(restoreFocus)(next.disabled?prev:next).focus({preventScroll:true});
        }
      }catch(error){
        if(!current())return;
        state.textContent=error.message;button(content,"Reintentar",()=>load(offset));
      }finally{if(current())content.removeAttribute("aria-busy");}
    }
    panel.ontoggle=()=>{if(panel.open&&!loaded)load(0);};
    return updated=>{book=updated;++sequence;loaded=false;if(panel.open)load(0);};
  }

  function modalityLabel(info){
    return ({consignacion:"Consignación",firme:"En firme",mixto:"Mixto",por_revisar:"Por revisar",sin_clasificar:"Sin clasificar"})[info?.clasificacion] || "Sin clasificar";
  }

  function ownershipPanel(ctx,host,book,editable){
    const info=book.propiedad;
    if(!info){host.replaceChildren();return;}
    const e=ctx.esc, physical=Number(book.physical_quantity);
    const historical=({deposito:"Consignación",en_firme:"En firme",mixto:"Consignación y en firme"})[info.historial];
    host.innerHTML='<h2>Modalidad de inventario</h2><p><strong>'+e(modalityLabel(info))+'</strong></p>'+
      '<dl class="mp-stock">'+[["Consignación",info.consignacion],["En firme",info.firme],["Por verificar",info.pendientes]].map(([label,units])=>'<div><dt>'+label+'</dt><dd>'+e(digits.format(units))+'</dd></div>').join("")+'</dl>'+
      (info.referencia_revision?'<p class="mp-caption">Referencia · '+e(info.referencia_revision)+'</p>':historical?'<p class="mp-caption">Modalidad al recibir · '+e(historical)+'</p>':'')+
      (physical<0?'<p>Revise el saldo negativo antes de distribuir las existencias.</p>':'');
    MesaPropiedad.agreedValue(ctx,host,info,book.id);
    if(!editable || physical<=0)return;
    const details=document.createElement("details");details.className="mp-ownership-review";
    details.innerHTML='<summary>Revisar modalidad</summary><form class="mp-controls"><label>Unidades a consignación<input type="number" min="0" step="1" name="consignacion" required></label>'+
      '<label>Unidades en firme<input type="number" min="0" step="1" name="firme" required></label>'+
      '<label>Referencia de la revisión<input name="referencia" maxlength="240" placeholder="Documento o referencia del conteo" required></label>'+
      '<p class="mp-caption">Distribuya las '+e(digits.format(physical))+' unidades físicas registradas.</p>'+
      '<button type="submit" class="mesa-button">Guardar modalidad</button><p role="status"></p></form>';
    host.append(details);
    const form=details.querySelector("form"),status=form.querySelector("[role=status]"),button=form.querySelector("button");
    form.elements.consignacion.value=info.consignacion;form.elements.firme.value=info.firme;
    form.onsubmit=async event=>{
      event.preventDefault();
      const consigned=form.elements.consignacion.valueAsNumber,firm=form.elements.firme.valueAsNumber;
      if(consigned+firm!==physical){status.textContent="La suma debe coincidir con las existencias físicas.";return;}
      button.disabled=true;
      try{
        const saved=await ctx.write("inventario/propiedad/revisar",{articulo:book.id,revision:info.revision,consignacion:consigned,firme:firm,referencia:form.elements.referencia.value.trim()});
        if(host.isConnected){ownershipPanel(ctx,host,{...book,propiedad:saved},editable);const msg=document.createElement("p");msg.setAttribute("role","status");msg.textContent="Modalidad guardada.";host.append(msg);}
      }catch(error){status.textContent=error.message;button.disabled=false;}
    };
  }

  function stockValue(ctx,host,book){
    const values=book.valoracion;
    if(!values){host.hidden=true;return;}
    host.hidden=false;
    host.innerHTML='<h2>Valor del inventario</h2>';
    if(!book.existencia_registrada){
      host.insertAdjacentHTML("beforeend",'<p class="mp-caption">Sin saldo registrado en el inventario.</p>');
      return;
    }
    const physical=Math.max(0,book.physical_quantity),available=Math.max(0,book.quantity);
    const rows=[
      ["Total a precio de lista",values.valor_lista_centavos,physical,"física","Sin precio registrado"],
      ["Disponible a precio de lista",values.valor_disponible_lista_centavos,available,"disponible","Sin precio registrado"]
    ];
    if(Object.hasOwn(values,"valor_costo_centavos"))rows.push(["Total al costo",values.valor_costo_centavos,physical,"física","Sin costo registrado"]);
    const card=([label,cents,units,kind,unknown])=>{
      const count=digits.format(units)+(units===1?" unidad "+kind:" unidades "+kind+"s");
      return '<div><dt>'+label+'</dt><dd>'+ (cents==null?'<span class="mp-unknown">'+unknown+'</span>':ctx.esc(amount(BigInt(cents)*100n)))+
        '</dd><dd class="mp-caption">'+ctx.esc(count)+'</dd></div>';
    };
    host.insertAdjacentHTML("beforeend",'<p class="mp-caption">Importes en MXN</p><dl class="mp-values">'+rows.map(card).join("")+'</dl>');
  }

  function costSettings(ctx,host,getProduct,showProduct){
    const panel=document.createElement("details"),id=getProduct().id,e=ctx.esc;
    panel.className="mp-cost-review";panel.innerHTML='<summary>Revisar costo unitario</summary><div></div>';
    host.append(panel);
    const body=panel.lastElementChild;
    body.innerHTML='<p data-cost-current></p><form class="mp-cost-fields"><label>Nuevo costo unitario (MXN)<input name="importe" type="text" inputmode="decimal" autocomplete="off" placeholder="0.00"></label>'+
      '<label class="mp-cost-clear"><input type="checkbox" name="sinCosto"> Marcar como sin costo registrado</label>'+
      '<label class="mp-cost-reference">Referencia del cambio<input name="referencia" maxlength="240" placeholder="Documento o folio de respaldo" required></label>'+
      '<button class="mesa-button" type="submit">Revisar cambio</button></form><div data-cost-preview hidden></div>'+
      '<p data-cost-notice role="status"></p><button class="mesa-button" type="button" data-cost-reload hidden>Volver a consultar</button>'+
      '<section data-cost-history hidden><h3>Historial de costos</h3><ol></ol><button class="mesa-button" data-cost-more hidden>Ver revisiones anteriores</button></section>';
    const find=s=>body.querySelector(s),form=find("form"),input=form.elements.importe,clear=form.elements.sinCosto,ref=form.elements.referencia,
      preview=find("[data-cost-preview]"),notice=find("[data-cost-notice]"),reload=find("[data-cost-reload]"),more=find("[data-cost-more]");
    let data=null,older=null,busy=false,ready=false,needsRefresh=false,inventoryStale=false,lastNotice="";
    const active=()=>ctx.active()&&host.isConnected;
    const money=n=>n==null?"Sin costo registrado":ctx.money(n);
    function parse(){
      if(clear.checked)return null;
      const parts=/^(\d{1,7})(?:[.,](\d{1,2}))?$/.exec(input.value.trim());
      return parts?Number(parts[1])*100+Number((parts[2]||"").padEnd(2,"0")):NaN;
    }
    function editable(){return data?.editable===true && !(ctx.member.agente && ctx.member.alcance==="lectura");}
    function controls(){
      form.hidden=!editable();form.inert=busy||!preview.hidden;
      input.disabled=clear.checked;
      form.querySelector("button").disabled=busy||needsRefresh||inventoryStale||!ref.value.trim()||Number.isNaN(parse())||parse()===data?.costo||!!ctx.pendingWrite?.();
      more.hidden=older==null;more.disabled=busy;reload.hidden=!needsRefresh&&!inventoryStale;reload.disabled=busy;
      reload.textContent=inventoryStale&&!needsRefresh?"Actualizar existencias y valor":"Volver a consultar";
    }
    function history(events,append){
      const list=find("ol");if(!append)list.replaceChildren();
      for(const row of events||[]){
        const li=document.createElement("li"),change=document.createElement("strong"),who=document.createElement("span");
        change.textContent=money(row.anterior)+" → "+money(row.costo);
        const when=new Date(row.fecha).toLocaleString("es-MX",{dateStyle:"medium",timeStyle:"short",timeZone:"America/Mexico_City"});
        who.textContent=[row.referencia,row.operador,when].filter(Boolean).join(" · ");
        li.append(change,who);list.append(li);
      }
      find("[data-cost-history]").hidden=!list.childElementCount;
    }
    function apply(result){
      data=result;older=result.siguiente;needsRefresh=false;ready=true;
      find("[data-cost-current]").textContent="Costo unitario actual · "+money(data.costo);
      history(result.historial,false);
      if(!editable())notice.textContent="Costo de consulta.";
    }
    async function refreshInventory(message){
      lastNotice=message;
      try{
        const updated=await ctx.api(read("/catalogo/producto",{id}));
        if(!active())return;
        showProduct(updated);inventoryStale=false;notice.textContent=message;
      }catch{
        if(active()){
          inventoryStale=true;
          notice.textContent=[message,"No se pudieron actualizar las existencias y su valor. Se muestra la consulta anterior."].filter(Boolean).join(" ");
        }
      }
    }
    async function load(message=""){
      if(busy)return;busy=true;controls();notice.textContent="Consultando costo…";
      try{
        const result=await ctx.api(read("/catalogo/costo",{articulo:id}));if(!active())return;
        apply(result);await refreshInventory(editable()?message:"Costo de consulta.");if(!active())return;
        if(ctx.pendingWrite?.())notice.textContent="Hay una operación pendiente. Recupérela antes de registrar otro cambio.";
      }catch(err){if(active()){needsRefresh=true;notice.textContent=err.message;}}
      finally{busy=false;if(active())controls();}
    }
    more.onclick=async()=>{
      if(busy||older==null)return;busy=true;controls();
      try{
        const result=await ctx.api(read("/catalogo/costo",{articulo:id,antes_de:older}));if(!active())return;
        older=result.siguiente;history(result.historial,true);
      }catch(err){if(active())notice.textContent=err.message;}
      finally{busy=false;if(active())controls();}
    };
    reload.onclick=async()=>{
      if(needsRefresh)return load("Revise el costo vigente antes de confirmar.");
      if(busy||!inventoryStale)return;
      busy=true;controls();try{await refreshInventory(lastNotice);}finally{busy=false;if(active())controls();}
    };
    panel.ontoggle=()=>{if(panel.open&&!ready&&!busy)load();};
    form.oninput=controls;
    form.onsubmit=event=>{
      event.preventDefault();
      if(!editable()||needsRefresh||inventoryStale||busy||form.querySelector("button").disabled)return;
      const cost=parse(),reference=ref.value.trim(),request={articulo:id,revision:data.revision,anterior:data.costo,costo:cost,referencia:reference};
      const units=BigInt(Math.max(0,getProduct().physical_quantity)),value=n=>!units?"$0.00":n==null?"Sin costo registrado":amount(units*BigInt(n)*100n);
      preview.innerHTML='<h3>Confirmar cambio de costo</h3><dl><div><dt>Costo unitario</dt><dd>'+e(money(data.costo))+' → '+e(money(cost))+'</dd></div>'+
        '<div><dt>Valor al costo · '+e(digits.format(units))+' '+(units===1n?'unidad':'unidades')+'</dt><dd>'+e(value(data.costo))+' → '+e(value(cost))+'</dd></div>'+
        '<div><dt>Referencia</dt><dd>'+e(reference)+'</dd></div></dl><button type="button" data-cost-confirm class="mesa-button primary">Confirmar costo</button> <button type="button" data-cost-edit class="mesa-button">Volver a editar</button>';
      preview.hidden=false;controls();const confirm=find("[data-cost-confirm]"),edit=find("[data-cost-edit]");
      confirm.focus();edit.onclick=()=>{preview.hidden=true;controls();(clear.checked?ref:input).focus();};
      confirm.onclick=async()=>{
        if(busy||needsRefresh)return;busy=true;confirm.disabled=edit.disabled=true;
        let stale=false;
        try{
          const saved=await ctx.write("catalogo/costo",request);if(!active())return;
          clear.checked=false;input.value="";ref.value="";apply(saved);notice.textContent="Costo actualizado.";
          await refreshInventory("Costo actualizado.");
        }catch(err){
          if(!active())return;
          stale=err.costChanged===true;
          if(stale)needsRefresh=true;
          const pending=ctx.pendingWrite?.();
          notice.textContent=pending?.path==="catalogo/costo" && pending.body?.articulo===id?
            "La respuesta quedó pendiente. Use «Recuperar operación» para consultar el resultado del mismo cambio.":err.message;
        }finally{
          busy=false;if(active()){preview.hidden=true;controls();}
        }
        if(!active())return;
        if(stale)await load("El costo cambió. Se conservaron sus datos. Revise el nuevo importe antes de confirmar.");
        if(active()&&!busy)(clear.checked?ref:input).focus();
      };
    };
    controls();
  }

  function openPriceSettings(ctx,page,book){
    const panel=document.createElement("details");panel.className="mp-open-price";
    panel.innerHTML='<summary>Precio abierto en caja</summary><div></div>';
    page.querySelector('[data-product="facts"]').closest("section").append(panel);
    const body=panel.querySelector("div"),e=ctx.esc;
    let loaded=false,attempt=0;
    async function load(reason="",notice=""){
      const mine=++attempt;body.textContent="Consultando configuración…";
      const current=()=>ctx.active() && panel.isConnected && mine===attempt;
      try{
        const config=await ctx.api(read("/catalogo/precio-abierto",{articulo:book.id}));if(!current())return;
        loaded=true;
        body.innerHTML='<p></p><form class="mp-controls"><label>Modalidad de cobro<select name="activo"><option value="0">Precio de catálogo</option><option value="1">Precio abierto por unidad</option></select></label>'+
          '<label>Motivo del cambio<input name="motivo" required maxlength="240"></label><button class="mesa-button">Guardar modalidad de cobro</button></form><p role="status"></p><ol></ol>';
        body.firstChild.textContent=config.promocion_vigente?"La promoción vigente fija el precio en caja.":config.activo?"Caja solicita el precio por unidad al vender.":"Caja aplica el precio vigente del catálogo.";
        const form=body.querySelector("form"),select=form.elements.activo,why=form.elements.motivo,save=form.querySelector("button"),status=body.querySelector("[role=status]");
        select.value=config.activo?"1":"0";why.value=reason;status.textContent=notice;
        const update=()=>{save.disabled=(select.value==="1")===config.activo || !why.value.trim();};
        select.onchange=why.oninput=update;update();
        const history=body.querySelector("ol");
        for(const event of config.historial||[]){
          const row=document.createElement("li");row.textContent=new Date(event.fecha).toLocaleDateString("es-MX",{timeZone:"America/Mexico_City"})+" · "+(event.activo?"Precio abierto":"Precio de catálogo")+" · "+event.motivo+" · "+event.operador;history.append(row);
        }
        form.onsubmit=async ev=>{
          ev.preventDefault();if(save.disabled)return;
          save.disabled=select.disabled=why.disabled=true;
          try{
            await ctx.write("catalogo/precio-abierto",{articulo:book.id,revision:config.revision,activo:select.value==="1",motivo:why.value.trim()});
            if(current()){
              const updated=await ctx.api(read("/catalogo/producto",{id:book.id}));
              if(current()){
                page.querySelector(".mp-price strong").textContent=updated.precio_abierto?"Precio abierto":updated.price==null?"Por verificar":ctx.money(updated.price);
                await load("","Modalidad guardada.");
              }
            }
          }catch(ex){
            if(!current())return;
            if(ex.status===409){await load(why.value,ex.message+" Revise la modalidad antes de volver a guardar.");}
            else{status.textContent=ex.message;select.disabled=why.disabled=false;update();}
          }
        };
      }catch(ex){
        if(!current())return;
        loaded=false;body.innerHTML='<p role="alert">'+e(ex.message)+'</p><button type="button" class="mesa-button">Volver a consultar</button>';
        body.querySelector("button").onclick=()=>load(reason,notice);
      }
    }
    panel.ontoggle=()=>{if(panel.open && !loaded)load();};
  }
  async function render(ctx){
    const {esc:e}=ctx,id=ctx.params.get("id");
    const page=document.createElement("article");page.className="mp-page";ctx.root.replaceChildren(page);
    const live=()=>page.isConnected && ctx.active();
    const part=name=>page.querySelector('[data-product="'+name+'"]');
    const canSales=["gerencia","contabilidad"].includes(ctx.member.role);
    const canStock=["gerencia","almacen"].includes(ctx.member.role);
    if(!id){page.innerHTML="<h1>Ficha de artículo</h1><p role='alert'>Falta el identificador del artículo.</p>";return;}
    page.innerHTML='<h1>Ficha de artículo</h1><p role="status">Consultando el artículo…</p>';
    let book;
    try{book=await ctx.api(read("/catalogo/producto",{id}));}catch(err){
      if(live()){page.innerHTML='<h1>Ficha de artículo</h1><p role="alert">'+e(err.message)+'</p><button type="button" class="mesa-button">Reintentar</button>';page.querySelector("button").onclick=()=>render(ctx);}return;
    }
    if(!live())return;
    const facts=(list)=>list.map(([label,value])=>'<div><dt>'+e(label)+'</dt><dd>'+e(missing(value))+'</dd></div>').join("");
    const registered=book.existencia_registrada!==false;
    const qty=registered?book.physical_quantity:null,free=registered?book.quantity:null;
    const area=window.MesaFiltrosLibros?.areas[book.area] || "Sin clasificar";
    function balances(physical,available){
      const held=physical!=null && available!=null?physical-available:null;
      const label=registered && MesaNav.permits(ctx.member,"apartados")
        ? '<a data-product="holds" href="/app/apartados?'+e(new URLSearchParams({articulo:book.id,estado:"vigentes"}).toString())+'" aria-label="Ver apartados vigentes de este producto">Apartadas</a>'
        : "Apartadas";
      return facts([["Físicas",physical]])+'<div><dt>'+label+'</dt><dd>'+e(missing(held))+'</dd></div>'+facts([["Disponibles",available]]);
    }
    page.innerHTML='<header class="mp-head"><div><h1>'+e(book.title||"Artículo sin título")+'</h1>'+
      (book.author?'<p class="mp-author">'+e(book.author)+'</p>':'')+'</div><div class="mp-price"><span>Precio actual · MXN</span><strong>'+e(book.precio_abierto?"Precio abierto":book.price==null?"Por verificar":ctx.money(book.price))+'</strong></div></header>'+
      '<div class="mp-grid"><section class="mesa-card"><h2>Existencias actuales</h2>'+
      '<dl class="mp-stock" data-product="stock">'+balances(qty,free)+'</dl>'+
      (!registered?'<p class="mp-caption" data-product="unregistered">Sin saldo registrado en el inventario.</p>':'')+'</section>'+
      '<section class="mesa-card"><h2>Datos del artículo</h2><dl class="mp-facts" data-product="facts">'+facts([["Código",book.code],["ISBN",book.isbn],["Autor",book.author],
        ["Editorial",book.editorial],["Distribuidor",book.distribuidor],["Categoría",book.categoria],["Área de negocio",area],["Subcategoría",book.subcategoria]])+'</dl></section></div>';
    if(canStock || canSales){
      const orders=document.createElement("a");
      orders.className="mp-link";orders.dataset.product="supplier-orders";
      orders.href="/app/pedidos-proveedor?"+new URLSearchParams({articulo:book.id});
      orders.textContent="Pedidos y entregas de este artículo";
      part("stock").parentElement.append(orders);
    }
    if(registered && ctx.member.role==="gerencia")openPriceSettings(ctx,page,book);
    const value=document.createElement("section"),figures=document.createElement("div");value.className="mesa-card";value.dataset.product="valuation";value.append(figures);page.append(value);
    function displayValue(product){
      book=product;value.hidden=!book.valoracion;stockValue(ctx,figures,book);
      if(canSales && book.existencia_registrada && !value.querySelector(".mp-cost-review"))costSettings(ctx,value,()=>book,updated=>{
        part("stock").innerHTML=balances(updated.physical_quantity,updated.quantity);
        if(book.physical_quantity!==updated.physical_quantity || book.quantity!==updated.quantity){
          ownershipPanel(ctx,owner,updated,canStock);
          refreshProductAge?.(updated);
        }
        displayValue(updated);
      });
    }
    let refreshProductAge;
    displayValue(book);
    const owner=document.createElement("section");owner.className="mesa-card mp-ownership";page.append(owner);ownershipPanel(ctx,owner,book,canStock);
    if(canStock || canSales){
      refreshProductAge=stockAge(ctx,page,book,movement=>openDocument(movement));
      const openDocument=MesaMovimientosProducto.mount(ctx,page,book,updated=>{
        part("stock").innerHTML=balances(updated.physical_quantity,updated.quantity);
        ownershipPanel(ctx,owner,updated,canStock);
        displayValue(updated);
        refreshProductAge(updated);
        if(updated.existencia_registrada)part("unregistered")?.remove();
      });
      warehouseHistory(ctx,page,id,registered);
    }
    if(!canSales)return;
    const section=document.createElement("section");section.className="mesa-card mp-sales";section.dataset.product="sales";page.append(section);
    section.innerHTML='<h2>Ventas del artículo</h2><form class="mp-controls"><label>Origen<select data-product="source"><option value="actual">Operación actual</option></select></label>'+
      '<label>Período<select data-product="period"><option value="7">7 días</option><option value="30" selected>30 días</option><option value="90">90 días</option><option value="365">12 meses</option><option value="custom">Fechas personalizadas</option></select></label>'+
      '<label>Desde<input type="date" required data-product="from"></label><label>Hasta<input type="date" required data-product="to"></label><button class="mesa-button" type="submit">Consultar</button></form>'+
      '<p class="mp-caption" data-product="range"></p><p data-product="status" role="status"></p><div data-product="result"></div>';
    const origin=part("source"),period=part("period"),from=part("from"),to=part("to"),form=section.querySelector("form");
    let publication=null,ticket=0,docsTicket=0,values=null,current=null,metric="units",selectedGroup=null,metadataError="";
    const source=()=>origin.value;
    const archive=()=>source()==="historico";
    const summary=()=>archive() && publication.resumen_comercial;
    const last=()=>archive()?publication.fin:local.format(new Date());
    const first=()=>archive()?publication.inicio:"1900-01-01";
    function preset(){
      const end=last();from.min=to.min=first();from.max=to.max=end;
      const start=move(end,1-Number(period.value==="custom"?30:period.value));from.value=start<first()?first():start;to.value=end;
    }
    function showChart(){
      const graph=part("chart"),groups=values.groups;
      const format=value=>metric==="units"?digits.format(value):amount(value);
      const high=Math.max(0,...groups.map(g=>Number(g[metric]))),low=Math.min(0,...groups.map(g=>Number(g[metric]))),width=high-low||1;
      const baseline=100*Math.abs(low)/width;
      graph.innerHTML='<div class="mp-chart-top"><h3>'+e(metric==="units"?"Unidades netas":"Importe neto")+' por '+values.interval+'</h3><div class="mp-switch" aria-label="Medida de la gráfica"><button type="button" data-metric="units" aria-pressed="'+(metric==="units")+'">Unidades</button><button type="button" data-metric="revenue" aria-pressed="'+(metric==="revenue")+'">Importe</button></div></div>'+
        '<div class="mp-chart-frame"><p class="mp-reading" aria-live="polite"><strong></strong><span></span></p><div class="mp-plot" role="group" aria-label="'+(summary()?"Ver ventas por período":"Ver documentos por período")+'"></div><div class="mp-axis"><span>'+e(date(current.desde,true))+'</span><span>'+e(date(current.hasta,true))+'</span></div></div>';
      graph.querySelectorAll("[data-metric]").forEach(button=>button.onclick=()=>{metric=button.dataset.metric;showChart();graph.querySelector('[data-metric="'+metric+'"]').focus();});
      const plot=graph.querySelector(".mp-plot");plot.style.setProperty("--zero",baseline+"%");
      const readout=graph.querySelector(".mp-reading");
      for(const g of groups){
        const value=Number(g[metric]),button=document.createElement("button"),bar=document.createElement("i");
        const span=g.start===g.end?date(g.start):date(g.start,true)+" – "+date(g.end);
        button.type="button";button.title=span+" · "+format(g[metric])+(metric==="units"?" unidades":archive()?" de origen":" MXN");
        button.setAttribute("aria-label",button.title+(summary()?". Ver ventas.":". Ver documentos."));button.setAttribute("aria-pressed",String(g===selectedGroup));
        bar.className=value<0?"negative":value===0?"zero":"";bar.style.height=(Math.abs(value)/width*100)+"%";bar.style.bottom=(baseline+Math.min(value,0)/width*100)+"%";
        button.append(bar);plot.append(button);
        const reading=()=>{readout.querySelector("strong").textContent=format(g[metric]);readout.querySelector("span").textContent=span;};
        button.onfocus=reading;button.onmouseenter=reading;
        if(g===(selectedGroup||groups.at(-1)))reading();
        button.onclick=()=>{reading();loadDocuments(g,0);};
      }
    }
    async function loadDocuments(group,offset,order={key:"dia",dir:"desc"}){
      const stamp=++docsTicket,run=ticket,host=part("docs");if(!host || !current)return;
      selectedGroup=group;
      const range=group?{desde:group.start,hasta:group.end}:{desde:current.desde,hasta:current.hasta};
      for(const [i,b] of part("chart").querySelectorAll(".mp-plot button").entries())b.setAttribute("aria-pressed",String(!!group && values.groups[i]===group));
      host.hidden=false;
      if(summary()){
        const rows=values.groups.filter(item=>!group || item===group);
        host.innerHTML='<h3>Ventas del período seleccionado</h3><dl class="mp-totals">'+
          facts([["Unidades netas",digits.format(rows.reduce((sum,item)=>sum+item.units,0))],
            ["Ventas netas",amount(rows.reduce((sum,item)=>sum+item.revenue,0n))]])+'</dl>';
        return;
      }
      const heading=group?"Documentos · "+date(range.desde)+(range.desde!==range.hasta?" – "+date(range.hasta):""):"Documentos del período";
      host.innerHTML='<h3>'+e(heading)+'</h3><p role="status">Consultando documentos…</p>';
      try{
        const res=await ctx.api(read("/informes/ventas/articulos/documentos",{...current,...range,offset,...MesaOrden.params(order)}));
        if(!live() || run!==ticket || stamp!==docsTicket)return;
        host.innerHTML='<h3>'+e(heading)+'</h3>'+(group?'<button class="mp-link" data-all type="button">Ver todo el período</button>':'')+
          (!res.filas.length?'<p>Sin documentos en estas fechas.</p>':'<div class="mp-scroll" tabindex="0" role="region" aria-label="Documentos del artículo"><table class="mesa-table mesa-compact-table mesa-dense-table mp-document-table" role="table"><thead role="rowgroup"><tr role="row"><th role="columnheader" scope="col">Fecha</th><th role="columnheader" scope="col">Folio</th><th role="columnheader" scope="col">Tipo</th><th role="columnheader" scope="col">Unidades</th><th role="columnheader" scope="col">Importe</th></tr></thead><tbody role="rowgroup">'+
          res.filas.map(r=>'<tr role="row">'+[["Fecha",date(r.dia)],["Folio",r.folio||r.documento||"Sin folio"],["Tipo",r.tipo||"Sin tipo"],["Unidades",digits.format(r.unidades)],["Importe",amount(decimal(r.importe))]].map(([label,v])=>'<td role="cell" data-label="'+label+'">'+e(v)+'</td>').join("")+'</tr>').join("")+'</tbody></table></div>');
        const table=host.querySelector("table");if(table)MesaOrden.headers(table,["dia","folio","tipo","unidades","importe"],order,async(key,dir)=>{
          await loadDocuments(group,0,{key,dir});
          if(live() && (document.activeElement===document.body || host.contains(document.activeElement))){
            host.querySelector('button[data-sort="'+key+'"]')?.focus({preventScroll:true});
          }
        });
        if(group)host.querySelector("[data-all]").onclick=()=>loadDocuments(null,0);
        if(offset||res.siguiente){
          const nav=document.createElement("nav");nav.setAttribute("aria-label","Páginas de documentos");
          for(const [text,next,allowed] of [["Anterior",offset-50,offset>0],["Siguiente",offset+50,res.siguiente]]){
            const b=document.createElement("button");b.type="button";b.className="mesa-button";b.textContent=text;b.disabled=!allowed;b.onclick=()=>loadDocuments(group,next,order);nav.append(b);
          }host.append(nav);
        }
      }catch(err){if(live() && run===ticket && stamp===docsTicket){host.innerHTML='<p role="alert">'+e(err.message)+'</p><button type="button" class="mesa-button">Reintentar</button>';host.querySelector("button").onclick=()=>loadDocuments(group,offset,order);}}
    }
    async function load(){
      if(!form.reportValidity())return;
      if(from.value>to.value){part("status").textContent="La fecha inicial debe ser anterior o igual a la final.";return;}
      const stamp=++ticket;docsTicket++;selectedGroup=null;current={fuente:source(),articulo:id,desde:from.value,hasta:to.value};
      const url=new URL(location.href);
      for(const [k,v] of Object.entries({fuente:source(),desde:from.value,hasta:to.value,periodo:period.value}))url.searchParams.set(k,v);
      history.replaceState(history.state,"",url);
      const host=part("result");host.replaceChildren();part("status").textContent="Consultando ventas…";
      part("range").textContent=(archive()?"Archivo histórico":"Operación actual")+" · "+date(from.value)+" – "+date(to.value)+(archive() && to.value===publication.fin?". La última jornada del archivo puede ser parcial.":"");
      try{
        const data=await ctx.api(read("/informes/ventas/articulos",current));
        if(!live() || ticket!==stamp)return;
        values=series(data.diario,current.desde,current.hasta);
        const totals=data.totales;
        part("status").textContent=metadataError;
        host.innerHTML='<dl class="mp-totals">'+facts([["Unidades netas",digits.format(totals.unidades)],["Importe neto",amount(decimal(totals.importe))],["Documentos",digits.format(totals.documentos)]])+'</dl>';
        if(!totals.documentos){host.insertAdjacentHTML("beforeend","<p>Sin ventas ni devoluciones en este período.</p>");return;}
        host.insertAdjacentHTML("beforeend",'<div data-product="chart"></div><button class="mesa-button" data-product="show-docs" type="button">'+(summary()?"Ver ventas del período":"Ver documentos del período")+'</button><section class="mp-docs" data-product="docs" hidden></section>');
        showChart();part("show-docs").onclick=()=>loadDocuments(null,0);
      }catch(err){if(live() && ticket===stamp){part("status").textContent=err.message;host.innerHTML='<button type="button" class="mesa-button">Reintentar</button>';host.querySelector("button").onclick=load;}}
    }
    origin.disabled=true;
    if(ctx.member.historia_migrada){
      try{publication=await ctx.api("/historia");}
      catch(err){metadataError="No se pudo consultar el archivo histórico.";}
      if(!live())return;
    }
    if(publication){origin.add(new Option("Archivo histórico","historico"));origin.value=ctx.params.get("fuente")==="actual"?"actual":"historico";}
    origin.disabled=!publication;
    if(["7","30","90","365","custom"].includes(ctx.params.get("periodo")))period.value=ctx.params.get("periodo");
    preset();
    if((!ctx.params.has("fuente") || ctx.params.get("fuente")===source()) && valid(ctx.params.get("desde")) && valid(ctx.params.get("hasta")) &&
      ctx.params.get("desde")>=first() && ctx.params.get("hasta")<=last() && ctx.params.get("desde")<=ctx.params.get("hasta")){
      from.value=ctx.params.get("desde");to.value=ctx.params.get("hasta");if(!ctx.params.has("periodo"))period.value="custom";
    }
    origin.onchange=()=>{if(period.value==="custom")period.value="30";preset();load();};
    period.onchange=()=>{if(period.value==="custom"){from.focus();return;}preset();load();};
    from.oninput=to.oninput=()=>{period.value="custom";};
    form.onsubmit=event=>{event.preventDefault();load();};
    await load();
  }
  return {render,modalityLabel};
})();
