"use strict";
window.MesaValesArchivo=(()=>{
  const registers={todos:"Todos",actual:"Actual",historico:"Histórico"};
  const expiry={todos:"Todos",anterior:"Antes del corte",mismo_dia:"El día del corte",posterior:"Después del corte",sin_fecha:"Sin fecha"};
  const documentTypes={VA:"Vale de canjeo",VD:"Vale de descuento"};
  const sortKeys=["emision","registro","vencimiento","importe"];
  const bindings={sin_referencia:"Sin referencia",otra_sucursal:"Referencia fuera del archivo local",documento_no_localizado:"Documento no localizado"};
  const day=value=>{
    const m=/^(\d{4})-(\d{2})-(\d{2})/.exec(value||"");
    return m?m[3]+"/"+m[2]+"/"+m[1]:"Sin fecha";
  };
  function render(ctx,base){
    base.classList.add("mo-vouchers");
    const e=ctx.esc,live=()=>ctx.active()&&base.isConnected;
    base.innerHTML='<a href="/app/informes">← Informes</a><header class="mo-head"><h1>Vales del archivo</h1></header>';
    if(!["gerencia","contabilidad"].includes(ctx.member.role)){
      base.insertAdjacentHTML("beforeend",'<p role="alert">Este informe requiere acceso de contabilidad o gerencia.</p>');return;
    }
    const args={};for(const key of ["albaran","numdoc","documento","registro","vencimiento","caso_devolucion"])if(ctx.params.get(key))args[key]=ctx.params.get(key);
    const caseId=args.caso_devolucion,scope=caseId?{caso_devolucion:caseId}:{};
    const report=(values)=>"/app/informes?"+new URLSearchParams(values);
    if(caseId)base.insertAdjacentHTML("beforeend",'<a data-voucher-case href="'+e(report({tipo:"devoluciones_archivo",caso:caseId}))+'">Volver a la solicitud de devolución</a><p data-reviewed-ticket></p>');
    const offset=Number(ctx.params.get("offset"))||0;
    const order=ctx.params.get("orden"),direction=ctx.params.get("direccion");
    const sort={key:sortKeys.includes(order)?order:"emision",dir:["asc","desc"].includes(direction)?direction:"desc"};
    args.orden=sort.key;args.direccion=sort.dir;
    const filter=entries=>Object.entries(entries).map(([k,v])=>'<option value="'+k+'">'+v+'</option>').join("");
    base.insertAdjacentHTML("beforeend",'<form class="mo-filter"><label class="mo-field">Albarán de emisión<input name="albaran" inputmode="numeric" pattern="[0-9]+" autocomplete="off"></label>'+
      '<label class="mo-field">Folio impreso del vale<input name="numdoc" inputmode="numeric" pattern="[0-9]+" autocomplete="off"></label>'+
      (caseId?'':'<label class="mo-field">Albarán relacionado<input name="documento" inputmode="numeric" maxlength="10" pattern="[0-9]+" autocomplete="off" placeholder="Emisión, origen o aplicación"></label>')+
      '<label class="mo-field">Registro de origen<select name="registro">'+filter(registers)+'</select></label><label class="mo-field">Vencimiento<select name="vencimiento">'+filter(expiry)+'</select></label>'+
      '<button class="mo-primary">Buscar</button><a href="'+e(report({tipo:"vales_archivo",...scope}))+'">Limpiar filtros</a></form><section class="mesa-card" data-voucher-results aria-live="polite"></section>');
    const form=base.querySelector("form"),results=base.querySelector("[data-voucher-results]");
    for(const k of ["albaran","numdoc","registro","vencimiento","documento"])if(form.elements[k])form.elements[k].value=args[k]||(["registro","vencimiento"].includes(k)?"todos":"");
    form.onsubmit=ev=>{
      ev.preventDefault();const selected={tipo:"vales_archivo",...scope,orden:sort.key,direccion:sort.dir};
      for(const [key,value] of new FormData(form)){if(value.trim() && value!=="todos")selected[key]=value.trim();}
      ctx.go("informes",selected);
    };
    const url=(options={})=>"/app/informes?"+new URLSearchParams({tipo:"vales_archivo",...args,...options});
    const value=v=>v==null||v===""?"Sin registrar":String(v);
    let dialog,generation=0;
    function sourceLink(id,caption){
      return '<button class="mo-link" type="button" data-voucher-source="'+e(id)+'">'+e(caption)+'</button>';
    }
    function linked(r,suffix,label){
      const state=r["vinculo_"+suffix],id=r["albaran_"+suffix];
      if(state!=="misma_sucursal" || id==null)return '<div><dt>'+label+'</dt><dd>'+e((state==="documento_no_localizado" && id!=null?"Albarán "+id+" · ":"")+(bindings[state]||"Sin documento comprobado"))+'</dd></div>';
      const ref="Albarán "+id,folio=r["numdoc_"+suffix],type=r["tipo_documento_"+suffix],date=r["fecha_documento_"+suffix],sum=r["importe_firmado_"+suffix];
      return '<div><dt>'+label+'</dt><dd>'+(r["detalle_"+suffix]===true?sourceLink(id,ref):e(ref))+
        '<small>'+[type,folio==null?null:"Folio "+folio,date?day(date):null,sum==null?null:"Total del documento "+sum].filter(Boolean).map(e).join(" · ")+'</small></dd></div>';
    }
    async function openSource(id,offset=0){
      if(!dialog){
        dialog=document.createElement("dialog");dialog.className="mo-dialog mo-voucher-document";dialog.setAttribute("aria-labelledby","voucher-doc-title");base.append(dialog);
        dialog.innerHTML='<header><h2 id="voucher-doc-title"></h2><button class="mo-btn" type="button">Cerrar</button></header><div data-source-body></div>';
        dialog.querySelector("button").onclick=()=>dialog.close();
        dialog.addEventListener("close",()=>{generation++;});
      }
      if(!dialog.open)dialog.showModal();
      dialog.querySelector("h2").textContent="Documento de origen · Albarán "+id;
      const body=dialog.querySelector("[data-source-body]"),run=++generation,active=()=>live()&&dialog.open&&run===generation;
      body.textContent="Consultando partidas…";
      try{
        const d=await ctx.api("/historia/fuentes/documento?"+new URLSearchParams({albaran:id,seccion:"partidas",offset}));if(!active())return;
        const h=d.resumen||{};
        body.innerHTML='<p>'+[h.tipo,h.folio==null?null:"Folio "+h.folio,h.dia?day(h.dia):null,h.importe==null?null:"Total del documento "+h.importe].filter(Boolean).map(e).join(" · ")+'</p>'+
          (d.filas.length?'<ul>'+d.filas.map(l=>'<li><strong>'+e(l.titulo||"Partida sin título de origen")+'</strong><small>'+e("Línea "+value(l.linea)+" · Unidades "+value(l.cantidad)+" · Importe "+value(l.importe))+'</small></li>').join("")+'</ul>':'<p>Sin partidas publicadas.</p>');
        for(const [caption,next] of [["Anterior",offset>0?Math.max(0,offset-50):null],["Siguiente",d.siguiente?offset+50:null]]){
          if(next==null)continue;const b=document.createElement("button");b.type="button";b.className="mo-btn";b.textContent=caption;b.onclick=()=>openSource(id,next);body.append(b);
        }
      }catch(err){if(active()){body.textContent=err.message;const b=document.createElement("button");b.type="button";b.className="mo-btn";b.textContent="Volver a consultar";b.onclick=()=>openSource(id,offset);body.append(b);}}
    }
    async function load(){
      results.textContent="Consultando vales…";
      try{
        const d=await ctx.api("/historico/vales?"+new URLSearchParams({...args,offset}));if(!live())return;
        const ticket=d.ticket_revisado,documentId=ticket?.albaran??args.documento?.replace(/^0+(?=\d)/,"");
        if(caseId && ticket)base.querySelector("[data-reviewed-ticket]").textContent="Ticket "+ticket.folio+" · "+day(ticket.dia)+" · Albarán "+ticket.albaran;
        if(!d.publicado){results.textContent="El archivo de vales aún no está publicado."+(caseId?" La revisión del ticket sigue disponible en su solicitud.":"");return;}
        if(caseId && !ticket)throw Error("No se pudo verificar el ticket de esta solicitud.");
        results.innerHTML='<header class="mo-head"><h2>'+e(ctx.num(d.total))+(d.total===1?" vale":" vales")+'</h2>'+
          (d.total?'<button class="mo-btn" type="button" data-voucher-csv>Descargar CSV</button>':'')+'</header><p class="mo-note">'+
          (d.corte?'Corte del archivo · '+e(day(d.corte))+'. ':'')+'El importe emitido conserva el signo de origen. El saldo canjeable requiere verificación.</p><p role="status" data-export-state></p>';
        const exportButton=results.querySelector("[data-voucher-csv]");
        if(exportButton)exportButton.onclick=async()=>{
          exportButton.disabled=true;const msg=results.querySelector("[data-export-state]");
          try{await ctx.csv("/historico/vales.csv?"+new URLSearchParams(args),"anaquel-vales-archivo.csv",live);if(live())msg.textContent="CSV listo para guardar.";}
          catch(err){if(live())msg.textContent=err.message;}finally{if(live())exportButton.disabled=false;}
        };
        if(d.filas.length){
          const titles=["Emisión","Registro","Vencimiento","Importe emitido","Documentos relacionados"];
          const cell=(i,html)=>'<td data-label="'+titles[i]+'">'+html+'</td>';
          results.insertAdjacentHTML("beforeend",'<div class="mo-gridtable"><table class="mesa-table" aria-label="Vales del archivo"><thead><tr>'+titles.map(t=>'<th scope="col">'+t+'</th>').join("")+'</tr></thead><tbody>'+
            d.filas.map(r=>{
              const issue="Albarán "+r.albaran_emision;
              const roles=documentId==null?[]:[["emision","Emisión"],["origen","Origen"],["aplicacion","Aplicación"]]
                .filter(([k])=>String(r["albaran_"+k])===String(documentId) && (k==="emision"||r["vinculo_"+k]==="misma_sucursal")).map(([,label])=>label);
              const relation=roles.length?'<b data-voucher-relation>'+roles.join(" · ")+'</b>':"";
              return '<tr>'+cell(0,(r.detalle_emision===true?sourceLink(r.albaran_emision,issue):e(issue))+'<small>'+e("Folio "+value(r.numdoc_emision)+(r.fecha_documento_emision?" · "+day(r.fecha_documento_emision):""))+'</small>')+
                cell(1,e(registers[r.registro]||value(r.registro))+'<small>'+e([documentTypes[r.tipo_documento]||null,r.tipo_documento&&"Documento "+r.tipo_documento,r.tipo_vale&&"Tipo de origen "+r.tipo_vale].filter(Boolean).join(" · "))+'</small>')+
                cell(2,e(day(r.fecha_vencimiento))+(r.fecha_vencimiento?'<small>'+e(expiry[r.vencimiento_al_corte]||"")+'</small>':""))+
                cell(3,e(value(r.importe_firmado_emision)))+cell(4,relation+'<details><summary>Ver referencias</summary><dl>'+linked(r,"origen","Origen")+linked(r,"aplicacion","Aplicación")+
                (r.pago_menciona_vale==null?'':'<div><dt>Un pago menciona este vale</dt><dd>'+(r.pago_menciona_vale?'Sí':'No')+'</dd></div>')+
                (r.fecha_aplicacion?'<div><dt>Fecha de aplicación</dt><dd>'+e(day(r.fecha_aplicacion))+'</dd></div>':'')+
                (r.fecha_alta?'<div><dt>Alta del vale</dt><dd>'+e(day(r.fecha_alta))+'</dd></div>':'')+
                '</dl></details>')+'</tr>';
            }).join("")+'</tbody></table></div>');
          const table=results.querySelector("table");
          MesaOrden.headers(table,[...sortKeys,null],sort,(key,dir)=>ctx.go("informes",{tipo:"vales_archivo",...args,orden:key,direccion:dir},{keepPosition:true}));
          MesaOperaciones.fitTable(table.parentElement,table);
          results.querySelectorAll("[data-voucher-source]").forEach(b=>b.onclick=()=>openSource(b.dataset.voucherSource));
        }else results.insertAdjacentHTML("beforeend","<p>"+(caseId?"Sin vales vinculados al ticket con estos filtros. La solicitud se revisa por separado.":"Sin vales para esta búsqueda.")+"</p>");
        if(offset>0||d.siguiente!=null)results.insertAdjacentHTML("beforeend",'<nav class="mo-pages" aria-label="Páginas de vales">'+
          (offset>0?'<a href="'+e(url({offset:Math.max(0,offset-50)}))+'">Anterior</a>':'')+
          (d.filas.length?'<span>'+e((offset+1)+"–"+(offset+d.filas.length))+'</span>':'')+
          (d.siguiente!=null?'<a href="'+e(url({offset:d.siguiente}))+'">Siguiente</a>':'')+'</nav>');
      }catch(err){
        if(!live())return;results.innerHTML='<p role="alert">'+e(err.message)+'</p><button class="mo-btn" type="button">Volver a consultar</button>';results.querySelector("button").onclick=load;
      }
    }
    return load();
  }
  return {render};
})();
