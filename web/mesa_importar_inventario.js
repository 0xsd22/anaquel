"use strict";

window.MesaImportarInventario=(()=>{
  const kinds={recepcion:"Recepción",devolucion_proveedor:"Devolución a proveedor"};
  const modeNames={en_firme:"En firme",consignacion:"Consignación",mixta:"Mixta"};
  const lineMode=(row,mode)=>mode==="mixta"?row.mode:mode;
  const maximum=5*1024*1024,step=15;
  const number=new Intl.NumberFormat("es-MX");
  const quantity=value=>/^\d{1,4}$/.test(String(value)) && Number(value)>0 ? Number(value):null;
  const cents=value=>/^\d{1,7}(?:[.,]\d{1,2})?$/.test(value) ? Number(value.replace(",","." ).split(".")[0])*100+Number((value.replace(",",".").split(".")[1]||"").padEnd(2,"0")) : null;
  const text=v=>v==null?"":String(v);
  const inputPrice=v=>v==null?"":(Number(v)/100).toFixed(2);
  function printedISBN(code){
    const isbn=text(code).replace(/[ -]/g,"").toUpperCase();
    if(/^\d{9}[\dX]$/.test(isbn)){
      const checksum=Array.from(isbn,(c,i)=>(c==="X"?10:Number(c))*(10-i)).reduce((a,b)=>a+b,0);
      return checksum%11===0?isbn:null;
    }
    if(!/^(?:978\d|979[1-9])\d{9}$/.test(isbn))return null;
    const checksum=Array.from(isbn,(c,i)=>Number(c)*(i%2===0?1:3)).reduce((a,b)=>a+b,0);
    return checksum%10===0?isbn:null;
  }
  function suggestedProduct(row){
    const src=row.source,product={author:src.autor||"",isbn:row.code.trim()===text(src.codigo).trim()?printedISBN(src.codigo):null};
    for(const [key,label] of [["editoriales",src.editorial],["distribuidores",src.distribuidor],["materias",src.materia]]){
      if(label)product[key]=[label];
    }
    if(src.tipo_precio==="pvp" && src.moneda==="MXN" && Number.isSafeInteger(src.precio_unitario))product.price=cents(row.price.trim());
    return product;
  }
  function sourceFields(r){
    return r.documento_origen||{codigo:r.codigo,titulo:r.titulo,cantidad:r.cantidad_origen??null,precio_unitario:null};
  }
  function reviewRow(raw){
    const source=sourceFields(raw),fields=raw.documento_revisado||source,candidates=[...(raw.candidatos||[])];
    const needsReview=!!raw.ocr || raw.estado==="invalida" || !quantity(source.cantidad) || !!raw.advertencias?.length;
    return {id:raw.linea,raw,source,candidates,needsReview,reviewed:!!raw.verificada,
      book:candidates.find(b=>b.id===raw.book)||null,alta:raw.alta||null,qty:text(raw.cantidad),
      code:text(fields.codigo),title:text(fields.titulo),price:inputPrice(fields.precio_unitario),
      mode:raw.modalidad||"",due:inputPrice(raw.importe_proveedor_unitario),omit:!!raw.omitir || raw.estado==="omitida",reason:raw.motivo||"",quantityNote:raw.nota_cantidad||""};
  }
  function quantities(row){
    const raw=row.source.cantidad,printed=Number.isSafeInteger(raw)&&raw>=0?raw:null;
    const received=row.omit?0:quantity(row.qty);
    const delta=printed==null||received==null?null:received-printed;
    const state=row.omit?"omitida":received==null?"pendiente":printed==null?"sin_cantidad":delta<0?"menos":delta>0?"mas":"igual";
    return {printed,received,state,delta};
  }
  const noteStates=["menos","mas","sin_cantidad"];
  function comparisonLabel(q){
    if(q.state==="menos"||q.state==="mas")return number.format(Math.abs(q.delta))+(Math.abs(q.delta)===1?" unidad":" unidades")+(q.state==="menos"?" de menos":" de más");
    return {pendiente:"Por indicar",igual:"Coincide",sin_cantidad:"Sin cantidad en el archivo",omitida:"Omitida"}[q.state];
  }
  function edits(r){
    const patch={};
    for(const [key,value] of [["titulo",r.title.trim()],["codigo",r.code.trim()]]){
      if(value!==text(r.source[key]))patch[key]=value||null;
    }
    const price=r.price.trim()?cents(r.price.trim()):null;
    if(price!==(r.source.precio_unitario??null))patch.precio_unitario=price;
    return patch;
  }
  const codeChanged=r=>r.code.trim()!==text(r.source.codigo);
  const needsAck=r=>r.needsReview || codeChanged(r) && !!r.book;
  function invalidDraftField(row,mode){
    if(row.omit)return null;
    if(row.price.trim()&&cents(row.price.trim())==null)return "[data-price]";
    if(row.qty.trim()&&!quantity(row.qty))return "[data-qty]";
    if(lineMode(row,mode)==="consignacion"&&row.due.trim()&&cents(row.due.trim())==null)return "[data-due]";
    return null;
  }
  function decision(r,mode,receipt){
    const patch=edits(r);
    return {linea:r.id,...(r.omit?{omitir:true,motivo:r.reason.trim()}:
      {...(r.alta?{alta:r.alta}:r.book?{book:r.book.id}:{}),cantidad:quantity(r.qty),...(receipt&&noteStates.includes(quantities(r).state)&&r.quantityNote.trim()?{nota_cantidad:r.quantityNote.trim()}:{}),...(receipt&&mode==="mixta"?{modalidad:r.mode||null}:{}),...(receipt&&lineMode(r,mode)==="consignacion"?{importe_proveedor_unitario:r.due.trim()?cents(r.due.trim()):null}:{}),...(r.reviewed?{verificada:true}:{})}),
      ...(Object.keys(patch).length?{correccion:patch}:{})};
  }
  function fileContents(file){
    return new Promise((resolve,reject)=>{
      const reader=new FileReader();reader.onerror=()=>reject(Error("No se pudo leer el archivo."));
      reader.onload=()=>resolve(String(reader.result).split(",")[1]);reader.readAsDataURL(file);
    });
  }
  function original(ctx,host,record){
    if(!record || typeof record.original_disponible!=="boolean")return;
    const area=document.createElement("section");area.className="imp-attachment";host.append(area);
    const active=()=>area.isConnected && ctx.active();
    const node=(tag,text,parent=area)=>{const el=document.createElement(tag);el.textContent=text;parent.append(el);return el;};
    function controls(restored=false){
      area.replaceChildren();
      node("strong",record.nombre||"Documento del proveedor");
      const note=node("p",restored?"Original recuperado y verificado.":"");note.setAttribute("role","status");
      if(record.original_disponible){
        const download=node("button","Descargar archivo original");download.type="button";download.className="mesa-button";download.dataset.original="download";
        download.onclick=async()=>{
          download.disabled=true;note.textContent="Preparando descarga…";
          try{
            await ctx.csv("/inventario/importaciones/"+encodeURIComponent(record.id)+"/original",record.nombre,active);
            if(active())note.textContent="Archivo listo para guardar.";
          }catch(err){if(active())note.textContent=err.message;}
          finally{if(active())download.disabled=false;}
        };
        return;
      }
      note.textContent="Este registro conserva la revisión. El archivo original aún no está adjunto.";
      if(!["almacen","gerencia"].includes(ctx.member?.role)){
        node("small","Almacén o gerencia puede recuperar el archivo desde este documento.");return;
      }
      const details=node("details","");node("summary","Volver a adjuntar el original",details);
      const form=node("form","",details);
      const suffix=/\.(xlsx|xls|pdf)$/i.exec(record.nombre)?.[0].toLowerCase();
      const label=node("label","Selecciona una copia idéntica al archivo recibido.",form);
      const file=node("input","",label);file.type="file";file.accept=suffix||".xlsx,.xls,.pdf";file.required=true;file.dataset.original="file";
      const save=node("button","Verificar y adjuntar",form);save.type="submit";save.className="mesa-button";save.dataset.original="attach";
      form.onsubmit=async e=>{
        e.preventDefault();if(save.disabled)return;const source=file.files[0];
        if(!source || !source.size || source.size>maximum || (suffix && !source.name.toLowerCase().endsWith(suffix))){
          note.textContent="Elige una copia del mismo formato de hasta 5 MiB.";return;
        }
        save.disabled=file.disabled=true;note.textContent="Verificando la copia del original…";
        try{
          const body={nombre:source.name,contenido:await fileContents(source)};
          if(!active())return;
          const saved=await ctx.restoreImport(record.id,body);
          if(!active())return;
          if(saved.id!==record.id || saved.original_disponible!==true)throw Error("No se pudo verificar el original en esta solicitud.");
          record.original_disponible=true;controls(true);area.querySelector("button").focus();
        }catch(err){if(active()){note.textContent=err.message;save.disabled=file.disabled=false;}}
      };
    }
    controls();
  }
  function assessment(rows,returning,mode){
    const groups=new Map(),errors=new Map();
    let omitted=0;
    for(const row of rows){
      if(row.omit){omitted++;if(!row.reason.trim())errors.set(row.id,"Indica por qué se omite.");continue;}
      if(row.price.trim() && cents(row.price.trim())==null){errors.set(row.id,"Escribe el precio unitario con hasta dos decimales.");continue;}
      const agreement=lineMode(row,mode);
      if(mode==="mixta" && !agreement)errors.set(row.id,"Elige en firme o consignación para este renglón.");
      if(agreement==="consignacion" && cents(row.due.trim())==null)errors.set(row.id,"Indica el importe acordado por unidad para el proveedor en MXN.");
      const qty=quantity(row.qty);
      if(!qty){errors.set(row.id,"Indica una cantidad de 1 a 9,999.");continue;}
      if(!row.book && !row.alta){errors.set(row.id,"Selecciona el producto correcto.");continue;}
      if(needsAck(row) && !row.reviewed)errors.set(row.id,"Verifica este renglón contra el archivo original.");
      const key=row.alta?"nuevo/"+row.alta.code:"id/"+row.book.id;
      const g=groups.get(key)||{qty:0,book:row.book||row.alta,alta:row.alta,rows:[]};
      g.qty+=qty;g.rows.push(row.id);groups.set(key,g);
      if(g.alta && (Object.keys(g.alta).length!==Object.keys(row.alta).length ||
        Object.keys(g.alta).some(key=>JSON.stringify(g.alta[key])!==JSON.stringify(row.alta[key]))))g.conflict=true;
    }
    let total=0;
    for(const g of groups.values()){
      total+=g.qty;
      let message="";
      if(g.qty>9999)message="El total de este producto supera 9,999 unidades.";
      else if(g.conflict)message="El código nuevo aparece con fichas distintas.";
      else if(returning && (g.book.unidades_devolvibles??g.book.quantity)!=null && g.qty>(g.book.unidades_devolvibles??g.book.quantity))message="El total a devolver supera las "+number.format(Math.max(0,g.book.unidades_devolvibles??g.book.quantity))+" unidades disponibles para devolución.";
      if(message)for(const id of g.rows)errors.set(id,message);
    }
    return {errors,groups,omitted,total};
  }

  async function render(ctx){
    const {esc:e}=ctx;
    const page=document.createElement("section");page.className="imp";ctx.root.replaceChildren(page);
    const live=()=>page.isConnected && ctx.active();
    const at=name=>page.querySelector('[data-imp="'+name+'"]');
    if(!["gerencia","almacen"].includes(ctx.member.role)){page.textContent="Esta función requiere acceso de inventario.";return;}
    page.innerHTML='<a class="imp-back" href="/app/inventario">← Inventario</a><header><h1>Documentos de proveedor</h1></header><div data-imp="body"></div>';
    const body=at("body");
    let doc=null,rows=[],supplier="",reference="",mode="",auto=false,view="todas",offset=0,version=0,saving=false;
    let matchesVersion=0,editor=null,lineSearch="";
    let orderId=ctx.params.get("pedido")||"",order=null,orderLines=new Map(),orderRequest=0,orderBalance=()=>{},orderNotice="";
    const locationFor=(id,purchase="")=>{const q=new URLSearchParams({vista:"importar"});if(purchase)q.set("pedido",purchase);if(id)q.set("id",id);return "/app/inventario?"+q;};
    function setUrl(id){history.replaceState(history.state,"",locationFor(id,orderId));}
    function button(caption,action,cls="mesa-button"){return '<button type="button" class="'+cls+'" data-imp="'+action+'">'+caption+'</button>';}
    function error(host,msg){host.textContent=msg;host.setAttribute("role","alert");}
    function checkedRows(){
      const result=assessment(rows,doc.tipo==="devolucion_proveedor",mode);
      if(ctx.member.role!=="gerencia"){
        for(const row of rows)if(row.alta && !row.omit)result.errors.set(row.id,"Gerencia debe confirmar esta alta. Puedes elegir un producto existente u omitir el renglón.");
      }
      if(!order)return result;
      for(const group of result.groups.values()){
        const line=orderLines.get(group.book.id);
        const text=!line?"Este producto no está en el pedido. Elige una partida del pedido u omite el renglón.":group.qty>line.pending?"La recepción suma "+number.format(group.qty)+" unidades. El pedido tiene "+number.format(line.pending)+" pendientes.":"";
        if(text)for(const n of group.rows)result.errors.set(n,text);
      }
      return result;
    }
    const foldPo=value=>String(value||"").normalize("NFD").replace(/[\u0300-\u036f]/g,"").trim().toLocaleLowerCase("es-MX");
    function orderSelection(target){
      let lookup=0;
      const connected=()=>live() && target.isConnected;
      const dom=(host,tag,text)=>{const x=document.createElement(tag);if(text!=null)x.textContent=text;host.append(x);return x;};
      const act=(host,label,fn)=>{const b=dom(host,"button",label);b.type="button";b.className="mesa-button";b.onclick=fn;return b;};
      const setOrder=async id=>{
        orderId=id;order=null;orderLines=new Map();const request=++orderRequest;
        setUrl(doc?.id);target.replaceChildren();
        if(!id){if(doc)review();else upload();return;}
        dom(target,"p","Consultando el pedido…").setAttribute("role","status");
        try{
          const info=await ctx.api("/compras/pedidos/"+encodeURIComponent(id));
          if(request!==orderRequest||!live()||id!==orderId)return;
          order=info;orderLines=new Map(info.lines.map(l=>[l.book,l]));
          if(doc){if(!supplier.trim())supplier=info.supplier;review();}else if(connected())paint();
        }catch(ex){
          if(request!==orderRequest||!connected())return;
          target.replaceChildren();dom(target,"p",ex.message).setAttribute("role","alert");
          act(target,"Volver a consultar el pedido",()=>setOrder(id));act(target,"Recibir sin pedido",()=>setOrder(""));
        }
      };
      function paint(){
        target.replaceChildren();target.className="imp-order";if(orderNotice)dom(target,"p",orderNotice).className="imp-issue";
        if(orderId&&!order){setOrder(orderId);return;}
        if(order){
          dom(target,"h3","Pedido de compra vinculado");const info=dom(target,"p",order.supplier+" · ");
          const a=dom(info,"a",order.id);a.href="/app/pedidos-proveedor?"+new URLSearchParams({id:order.id});
          dom(target,"p",order.state==="abierto"?number.format(order.lines.reduce((n,r)=>n+Number(r.pending),0))+" unidades pendientes de recibir.":"Este pedido ya no admite recepciones.");
          if(doc){
            const matching=dom(target,"div");
            function supplierNotice(){
              matching.replaceChildren();
              if(foldPo(supplier)===foldPo(order.supplier))return;
              dom(matching,"p","El proveedor de la revisión difiere del pedido. Comprueba el original antes de cambiarlo.");
              act(matching,"Usar proveedor del pedido",()=>{supplier=order.supplier;review();});
            }
            at("supplier").addEventListener("input",()=>{supplier=at("supplier").value;supplierNotice();});
            supplierNotice();
          }
          const details=dom(target,"details");dom(details,"summary","Comparar partidas con el pedido");
          const balance=dom(details,"div");balance.className="imp-order-balance";
          function balances(){
            if(!details.open)return;const quantities=new Map();
            for(const r of rows)if(!r.omit&&r.book?.id)quantities.set(r.book.id,(quantities.get(r.book.id)||0)+(quantity(r.qty)||0));
            balance.replaceChildren();const t=dom(balance,"table");t.className="imp-order-table";const h=t.createTHead().insertRow(),names=["Producto","Pedidas","Recibidas antes","Pendientes","En esta revisión"];
            for(const name of names)dom(h,"th",name).scope="col";
            const tb=t.createTBody();
            for(const line of order.lines){
              const tr=tb.insertRow();[line.title+" · "+line.code,line.ordered,line.received,line.pending,quantities.get(line.book)||0].forEach((v,i)=>{const c=tr.insertCell();c.dataset.label=names[i];c.textContent=i?number.format(v):v;});
            }
          }
          details.ontoggle=balances;orderBalance=balances;
          act(target,"Recibir sin pedido",()=>setOrder(""));
          return;
        }
        dom(target,"p","Recepción sin pedido de compra vinculado.");
        const details=dom(target,"details");dom(details,"summary","Vincular un pedido de compra");
        const form=dom(details,"form");form.className="imp-order-find";
        const input=dom(dom(form,"label","Proveedor o folio del pedido"),"input");input.type="search";input.maxLength=240;
        const submit=dom(form,"button","Buscar pedidos abiertos");submit.className="mesa-button";submit.type="submit";
        const state=dom(details,"p");state.setAttribute("role","status");const list=dom(details,"div");
        async function search(offset=0){
          const seq=++lookup;list.replaceChildren();state.textContent="Buscando pedidos abiertos…";
          try{
            const docs=await ctx.api("/compras/pedidos?"+new URLSearchParams({estado:"abierto",q:input.value.trim(),offset}));
            if(seq!==lookup||!connected()||!details.isConnected)return;
            const available=docs.filter(r=>r.state==="abierto");state.textContent=available.length?"Elige el pedido que ampara esta entrega.":"Sin pedidos abiertos en esta página.";
            for(const r of available)act(list,r.supplier+" · "+r.id,()=>{editor=null;setOrder(r.id);}).dataset.purchaseChoice=r.id;
            if(offset>0)act(list,"Anterior",()=>search(Math.max(0,offset-50)));
            if(docs.length===50)act(list,"Siguiente",()=>search(offset+50));
          }catch(ex){if(seq===lookup&&connected())state.textContent=ex.message;}
        }
        form.onsubmit=ev=>{ev.preventDefault();search();};
        details.ontoggle=()=>{if(details.open&&!list.childElementCount&&!state.textContent)search();};
      }
      orderBalance=()=>{};paint();
    }
    function printLater(docId,trigger,status){
      trigger.onclick=async()=>{
        trigger.disabled=true;status.textContent="Preparando las etiquetas del documento…";
        try{await stockLabels.batch(docId,ctx.api,ctx.money,{autoPrint:true});if(live())status.textContent="Etiquetas listas para imprimir.";}
        catch(err){if(live())error(status,err.message);}
        finally{if(live())trigger.disabled=false;}
      };
    }
    function printedTotals(lines){
      const originals=(lines||[]).map(sourceFields),keys=["importe_bruto","descuento","importe_linea"];
      if(!originals.some(r=>keys.some(key=>r[key]!=null)))return "";
      const currencies=new Set(originals.map(r=>r.moneda)),currency=originals[0].moneda;
      if(currencies.size!==1 || !currency || !originals.every(r=>keys.every(key=>Number.isSafeInteger(r[key])))){
        return '<p class="imp-caption">Los importes impresos por partida se pueden consultar en el original. Para sumarlos se requieren importes completos en una misma moneda.</p>';
      }
      const sum=key=>originals.reduce((total,r)=>total+BigInt(r[key]),0n);
      const format=amount=>{const absolute=amount<0n?-amount:amount;return (amount<0n?"−":"")+number.format(absolute/100n)+"."+String(absolute%100n).padStart(2,"0");};
      const units=originals.every(r=>Number.isSafeInteger(r.cantidad))?originals.reduce((total,r)=>total+r.cantidad,0):null;
      return '<section class="imp-paper-totals" aria-label="Importes impresos"><h3>Importes impresos de mercancía · '+e(currency)+'</h3><p class="imp-caption">'+number.format(originals.length)+' partidas del archivo'+(units==null?'':' · '+number.format(units)+' unidades impresas')+'</p><dl class="imp-facts">'+
        ["Importe bruto","Descuento","Importe neto"].map((name,i)=>'<div><dt>'+name+'</dt><dd>'+format(sum(keys[i]))+'</dd></div>').join("")+'</dl></section>';
    }
    function quantityReview(lines){
      if(!lines.length)return "";
      const differences=lines.map(row=>({row,q:quantities(row)})).filter(({q})=>q.state!=="igual");
      if(!differences.length)return '<p data-imp="quantity-review">Las cantidades recibidas coinciden con las del archivo.</p>';
      const count=state=>differences.filter(({q})=>q.state===state);
      const totals=["menos","mas"].map(state=>{const all=count(state),n=all.reduce((sum,x)=>sum+Math.abs(x.q.delta),0);return n?number.format(n)+(n===1?" unidad":" unidades")+(state==="menos"?" de menos":" de más"):"";});
      for(const [state,description] of [["omitida","omitido"],["sin_cantidad","sin cantidad en el archivo"]]){
        const n=count(state).length;if(n)totals.push(number.format(n)+(n===1?" renglón ":" renglones ")+description+(state==="omitida"&&n!==1?"s":""));
      }
      const fmt=n=>n==null?"—":number.format(n);
      return '<section data-imp="quantity-review" class="imp-quantity-differences"><h3>Cotejo con la remisión</h3><p>'+totals.filter(Boolean).join(" · ")+'</p>'+
        '<details'+(differences.length<=5?' open':'')+'><summary>Ver '+number.format(differences.length)+(differences.length===1?' renglón':' renglones')+'</summary><ul>'+
        differences.map(({row,q})=>'<li data-quantity-state="'+q.state+'"><strong>'+e([row.id,row.source.titulo||row.title,row.source.codigo].filter(value=>value!=null&&value!=="").join(" · "))+'</strong><span>Archivo: '+fmt(q.printed)+' · Recibidas: '+fmt(q.received)+' · '+e(comparisonLabel(q))+'</span>'+
          (row.omit&&row.reason?'<small>'+e(row.reason)+'</small>':row.quantityNote?'<small>'+e(row.quantityNote)+'</small>':'')+'</li>').join("")+'</ul></details></section>';
    }
    function productName(id,label){
      return id?'<a href="/app/producto?id='+encodeURIComponent(id)+'">'+e(label)+'</a>':e(label);
    }
    function mixedLines(lines,saved){
      const included=lines.filter(r=>!r.omit),units=mode=>included.filter(r=>r.mode===mode).reduce((n,r)=>n+Number(r.qty||0),0);
      return '<section class="imp-mixed-summary" data-imp="mixed-lines"><h3>Unidades por modalidad</h3><p>'+number.format(units("en_firme"))+' en firme · '+number.format(units("consignacion"))+' en consignación</p><ul class="imp-receipt">'+included.map(r=>{
        const product=r.book||r.alta||saved?.articulos?.find(b=>b.id===r.raw.book);
        const lot=r.raw.lote_consignacion;
        return '<li><span>'+productName(saved && r.raw.book,product?.title||r.title||r.raw.book||"Producto")+'<small>Renglón '+e(r.id)+' · '+e(modeNames[r.mode]||"Sin indicar")+
          (r.mode==="consignacion"?' · '+e(ctx.money(cents(r.due.trim())))+' MXN por unidad':'')+
          (lot?' · <a href="/app/consignaciones?'+new URLSearchParams({lote:lot})+'">Lote '+e(lot)+'</a>':'')+'</small></span><strong>'+number.format(Number(r.qty))+'</strong></li>';
      }).join("")+'</ul></section>';
    }
    function posted(saved){
      doc=saved;orderId=saved.purchase_order||"";setUrl(saved.id);
      const items=saved.articulos||[],returns=saved.tipo==="devolucion_proveedor";
      const total=items.length?items.reduce((n,r)=>n+Number(r.cantidad),0):(saved.filas||[]).reduce((n,r)=>n+(r.estado==="omitida"?0:Number(r.cantidad||0)),0);
      body.innerHTML='<section class="mesa-card imp-posted"><h2 data-imp="posted">'+(returns?"Devolución registrada":"Recepción registrada")+'</h2><p><strong>'+e(saved.proveedor||"Proveedor sin registrar")+'</strong> · '+e(saved.referencia||"Sin referencia")+'</p><dl class="imp-facts">'+
        [["Folio de inventario",saved.documento],...(saved.modalidad?[["Modalidad",modeNames[saved.modalidad]||saved.modalidad]]:[]),["Archivo",saved.nombre],[returns?"Unidades devueltas":"Unidades recibidas",number.format(total)]].map(([k,v])=>'<div><dt>'+k+'</dt><dd>'+e(v)+'</dd></div>').join("")+'</dl>'+
        (saved.modalidad==="mixta"?mixedLines(saved.filas.map(reviewRow),saved):items.length?'<ul class="imp-receipt">'+items.map(item=>'<li><span>'+productName(item.id,item.title||item.code||item.id)+'<small>'+e(item.code||"")+'</small></span><strong>'+e(number.format(item.cantidad))+'</strong></li>').join("")+'</ul>':'')+
        (!returns?quantityReview((saved.filas||[]).map(reviewRow)):"")+printedTotals(saved.filas)+((saved.filas||[]).length?'<details class="imp-original"><summary>Ver partidas guardadas y omitidas</summary>'+documentedRows(saved.filas)+'</details>':'')+
        '<div class="imp-actions">'+(!returns?button("Imprimir etiquetas ("+number.format(total)+")","reprint","mesa-button primary"):"")+button("Volver a documentos","restart")+'</div><p data-imp="print-status" role="status"></p></section>';
      if(!returns){
        const order=document.createElement("a");order.className="mesa-button";order.textContent=saved.purchase_order?"Ver pedido y cantidades recibidas":"Abrir pedido de proveedor";
        order.href="/app/pedidos-proveedor?"+new URLSearchParams({id:saved.purchase_order||saved.id});at("restart").before(order);
        const sendBack=document.createElement("a");sendBack.className="mesa-button";sendBack.textContent="Devolver de esta remisión";
        sendBack.dataset.returnPostedReceipt=saved.documento;
        sendBack.href="/app/pedidos-proveedor?"+new URLSearchParams({id:saved.purchase_order||saved.id,recepcion:saved.documento,devolver:"1"});
        at("restart").before(sendBack);
      }
      if(returns)MesaComprobanteDevolucion.mount(at("restart").parentElement,ctx,saved.documento);
      original(ctx,at("posted").parentElement,saved);
      at("restart").onclick=newUpload;
      if(!returns)printLater(saved.documento,at("reprint"),at("print-status"));
      at("posted").tabIndex=-1;at("posted").focus({preventScroll:true});
    }
    function start(saved){
      if(saved.estado==="registrado"){
        const requested=orderId;
        posted(saved);
        if(requested && requested!==saved.purchase_order)at("posted").insertAdjacentHTML("afterend",'<p class="imp-issue">Este archivo ya tiene una recepción registrada '+(saved.purchase_order?"en otro pedido.":"sin pedido de compra.")+'</p>');
        return;
      }
      if(saved.purchase_order && orderId && saved.purchase_order!==orderId)orderNotice="Este archivo ya tenía guardado otro pedido. Revisa el folio vinculado antes de continuar.";
      if(doc?.id!==saved.id)lineSearch="";
      doc=saved;supplier=saved.proveedor||"";reference=saved.referencia||"";mode=saved.modalidad||"";auto=saved.tipo==="recepcion";view="todas";offset=0;editor=null;
      const picked=saved.tipo==="recepcion"?(saved.purchase_order||orderId):"";
      if(order?.id!==picked){order=null;orderLines=new Map();}
      orderId=picked;
      if(!supplier.trim()&&order)supplier=order.supplier;
      rows=(saved.filas||[]).map(reviewRow);
      setUrl(doc.id);review();
    }
    async function open(id){
      const stamp=++version;
      body.innerHTML='<p role="status">Consultando el documento…</p>';
      try{const data=await ctx.api("/inventario/importaciones/"+encodeURIComponent(id));if(live() && version===stamp)start(data);}
      catch(err){if(live()&&version===stamp){body.innerHTML='<p role="alert">'+e(err.message)+'</p>'+button("Volver a documentos","restart");at("restart").onclick=newUpload;}}
    }
    async function listHistory(host,start){
      const run=++version;host.textContent="Consultando documentos…";
      try{
        const data=await ctx.api("/inventario/importaciones?offset="+start);
        if(!live()||version!==run||!host.isConnected)return;
        host.innerHTML=(data.filas?.length?'<ul class="imp-history">'+data.filas.map(r=>'<li><div><strong>'+e(r.nombre)+'</strong><small>'+e([kinds[r.tipo],r.proveedor,r.referencia].filter(Boolean).join(" · "))+'</small></div><a href="'+e(locationFor(r.id))+'">'+(r.estado==="registrado"?"Ver comprobante":"Revisar borrador")+'</a></li>').join("")+'</ul>':'<p>Sin documentos en esta página.</p>')+
          (start||data.siguiente?'<nav class="imp-actions" aria-label="Páginas de documentos">'+(start?button("Anterior","previous"):"")+(data.siguiente?button("Siguiente","next"):"")+'</nav>':'');
        if(at("previous"))at("previous").onclick=()=>listHistory(host,Math.max(0,start-50));
        if(at("next"))at("next").onclick=()=>listHistory(host,start+50);
      }catch(err){if(live() && version===run){host.innerHTML='<p role="alert">'+e(err.message)+'</p>'+button("Reintentar","history-retry");at("history-retry").onclick=()=>listHistory(host,start);}}
    }
    function newUpload(){
      ++orderRequest;orderId="";order=null;orderLines=new Map();orderBalance=()=>{};rows=[];orderNotice="";upload();
    }
    function upload(){
      ++version;doc=null;setUrl(null);
      body.innerHTML='<section class="mesa-card"><h2>Importar archivo</h2><div data-imp="upload-order"></div><form data-imp="upload" class="imp-form"><label>Movimiento<select name="kind"><option value="recepcion">Recepción de mercancía</option><option value="devolucion_proveedor">Devolución a proveedor</option></select></label>'+
        '<label>Documento del proveedor<input type="file" name="file" required accept=".xlsx,.xls,.pdf" aria-describedby="imp-file-help"></label><p id="imp-file-help" class="imp-caption">Excel (.xlsx o .xls) y PDF, hasta 5 MB. Incluye código o título y cantidad por renglón.</p>'+
        '<div class="imp-actions"><button type="submit" class="mesa-button primary">Revisar archivo</button><a href="/plantilla-inventario.xlsx" download>Descargar plantilla Excel</a></div><p data-imp="upload-status" role="status"></p></form></section>'+
        '<section class="mesa-card"><h2>Documentos registrados</h2><div data-imp="history"></div></section>';
      const form=at("upload");listHistory(at("history"),0);
      if(orderId){form.elements.kind.value="recepcion";form.elements.kind.disabled=true;orderSelection(at("upload-order"));}
      form.onsubmit=async ev=>{
        ev.preventDefault();const btn=form.querySelector("button"),file=form.elements.file.files[0],kind=form.elements.kind.value,status=at("upload-status");
        if(!file||btn.disabled)return;
        if(!file.size || file.size>maximum || !/\.(xlsx?|pdf)$/i.test(file.name)){error(status,"Selecciona un PDF o Excel (.xlsx o .xls) de hasta 5 MB.");return;}
        btn.disabled=true;form.elements.file.disabled=true;form.elements.kind.disabled=true;status.textContent="Leyendo el archivo y buscando productos…";
        try{
          const data=await ctx.previewImport({nombre:file.name,contenido:await fileContents(file),tipo:kind});
          if(live() && form.isConnected)start(data);
        }catch(err){if(live() && form.isConnected)error(status,err.message);}
        finally{if(live() && form.isConnected){btn.disabled=false;form.elements.file.disabled=false;form.elements.kind.disabled=!!orderId;}}
      };
    }
    function rowStatus(row,check){
      if(check.errors.has(row.id))return check.errors.get(row.id);
      if(row.omit)return "Se omitirá con motivo.";
      if(row.alta)return "Producto nuevo al confirmar.";
      return row.raw.duplicada?"Coincidencia repetida en el archivo.":"Producto identificado.";
    }
    function referencePrice(source){
      const labels={pvp:"PVP impreso",costo:"Costo impreso",precio:"Precio impreso",unitario:"",precio_unitario:""};
      return [labels[source.tipo_precio]??source.tipo_precio,source.moneda||"Moneda sin indicar"].filter(Boolean).join(" · ");
    }
    function originalLine(row){
      const r=row.raw,src=row.source;
      const amounts=[["Precio unitario","precio_unitario"],["Importe bruto","importe_bruto"],["Descuento","descuento"],["Importe neto","importe_linea"]];
      const facts=[["Título",src.titulo],["Código",src.codigo],["Cantidad",src.cantidad],
        ...[["Autor",src.autor],["Editorial",src.editorial],["Distribuidor",src.distribuidor],["Materia",src.materia]].filter(([,v])=>v),
        ...amounts.filter(([,k])=>src[k]!=null).map(([k,key])=>[k,inputPrice(src[key])+" "+(src.moneda||"(moneda sin indicar)")])];
      return '<details class="imp-original"><summary>Ver original</summary><p>'+e(r.origen||"Renglón "+row.id)+'</p><dl>'+
        facts.map(([k,v])=>'<div><dt>'+k+'</dt><dd>'+e(v??"Sin dato")+'</dd></div>').join("")+
        '</dl>'+(r.texto?'<p>'+e(r.texto)+'</p>':'')+(r.advertencias||[]).map(w=>'<p class="imp-issue">'+e(w)+'</p>').join("")+'</details>';
    }
    function candidates(row){
      return '<option value="">'+(row.candidates.length?"Elegir coincidencia":"Elegir producto")+'</option>'+row.candidates.map(b=>'<option value="'+e(b.id)+'"'+(row.book?.id===b.id?' selected':'')+'>'+e((b.title||"Sin título")+" · "+(b.code||b.isbn||b.id))+'</option>').join("");
    }
    function bindingMarkup(row){
      const pick=row.alta?'<strong>'+e(row.alta.title+" · "+row.alta.code)+'</strong>':'<select data-candidate aria-label="Producto del catálogo del renglón '+e(row.id)+'">'+candidates(row)+'</select>';
      const poLine=row.book&&orderLines.get(row.book.id);
      const balance=poLine?'<small class="imp-ordered-qty">'+number.format(poLine.ordered)+' pedidas · '+number.format(poLine.received)+' recibidas antes · '+number.format(poLine.pending)+' pendientes</small>':"";
      return pick+balance+'<div class="imp-row-actions"><button type="button" class="imp-link" data-edit="buscar">'+(order?"Buscar en el pedido":"Buscar producto")+'</button>'+
        (ctx.member.role==="gerencia" && doc.tipo==="recepcion" && !orderId && !row.book?'<button type="button" class="imp-link" data-edit="alta">'+(row.alta?"Editar alta":"Crear producto")+'</button>':'')+'</div>';
    }
    function rowMarkup(row,check){
      const n=e(row.id),field=(label,attr)=>'<input aria-label="'+label+' del renglón '+n+'" '+attr+'>';
      const cell=(label,html)=>'<td data-label="'+label+'">'+html+'</td>';
      const status='<span data-row-status class="'+(check.errors.has(row.id)?"imp-issue":"imp-caption")+'">'+e(rowStatus(row,check))+'</span>';
      const isReceipt=doc.tipo==="recepcion",q=quantities(row);
      const quantityInfo=isReceipt?'<div class="imp-quantity-observation"><span data-quantity-status data-estado="'+q.state+'">'+e(comparisonLabel(q))+'</span>'+
        (row.omit?' <small data-quantity-original>Archivo: '+e(q.printed??"—")+' · A inventario: 0</small>':'<label'+(noteStates.includes(q.state)?'':' hidden')+'>Nota de cantidad (opcional)<input data-quantity-note maxlength="240" value="'+e(row.quantityNote)+'"></label>')+'</div>':"";
      const agreed='<label class="imp-agreed">A proveedor · MXN'+field("Importe acordado por unidad para el proveedor",'data-due inputmode="decimal" placeholder="0.00" value="'+e(row.due)+'"')+'</label>';
      const modeControl=mode==="mixta"?'<label class="imp-agreed">Modalidad<select data-line-mode aria-label="Modalidad del renglón '+n+'"><option value="">Elige modalidad</option>'+
        ["en_firme","consignacion"].map(key=>'<option value="'+key+'"'+(row.mode===key?' selected':'')+'>'+modeNames[key]+'</option>').join("")+'</select></label>'+(row.mode==="consignacion"?agreed:''):'';
      const lines=row.omit?'<td colspan="5" class="imp-omitted"><label>Motivo de omisión<input data-reason maxlength="240" value="'+e(row.reason)+'" placeholder="Por ejemplo, subtotal del proveedor"></label></td>':
        cell("Título del documento",field("Título",'data-title maxlength="240" value="'+e(row.title)+'"'))+
        cell("Código",field("Código",'data-code maxlength="240" value="'+e(row.code)+'"'))+
        cell("Precio unitario",field("Precio unitario",'data-price inputmode="decimal" placeholder="Sin dato" value="'+e(row.price)+'"')+'<small>'+e(referencePrice(row.source))+'</small>'+(mode==="consignacion"?agreed:""))+
        cell(isReceipt?"A inventario":"Cant.",field(isReceipt?"Cantidad a inventario":"Cantidad",'type="number" inputmode="numeric" min="1" max="9999" step="1" data-qty value="'+e(row.qty)+'"')+(isReceipt?'<small data-quantity-original>Archivo: '+e(q.printed??"—")+'</small>':''))+cell("Producto del catálogo",'<div data-binding>'+bindingMarkup(row)+'</div>'+modeControl);
      return '<tbody class="imp-row" data-line="'+n+'"><tr><th scope="row" class="imp-line-number">'+n+'</th>'+lines+'</tr>'+
        '<tr class="imp-line-notes"><td colspan="6"><div class="imp-row-tools">'+originalLine(row)+
        '<label class="imp-check"><input type="checkbox" data-omit '+(row.omit?"checked":"")+'> Omitir</label>'+status+'</div>'+quantityInfo+
        '<label class="imp-check" data-ack '+(needsAck(row)&&!row.omit?'':'hidden')+'><input type="checkbox" data-reviewed '+(row.reviewed?"checked":"")+'> Verifiqué el producto y los datos del renglón contra el documento</label><div data-editor></div></td></tr></tbody>';
    }
    function editorForm(host,row,type){
      const prev=++matchesVersion;editor={row,type};host.replaceChildren();
      for(const key of ["find-line","clear-find","view"])at(key).disabled=true;
      const cancel=()=>{editor=null;matchesVersion++;drawRows(row.id);};
      let pickRevision=0;
      function selectExisting(book){
        row.book=book;row.alta=null;row.reviewed=false;
        if(!row.candidates.some(c=>c.id===book.id))row.candidates.push(book);
        cancel();
      }
      async function findProducts(q,signal,suggestions){
        if(order){
          const term=foldPo(q),found=order.lines.filter(l=>[l.title,l.code,l.book].some(v=>foldPo(v).includes(term)));
          if(found.length)return found.slice(0,suggestions?8:50).map(l=>({id:l.book,title:l.title,code:l.code}));
        }
        const result=await ctx.api((suggestions?"/catalogo/sugerencias?":"/catalogo?")+new URLSearchParams({q}),{signal});
        return order?result.filter(b=>orderLines.has(b.id)):result;
      }
      function mountExisting(input){
        input.addEventListener("input",()=>{pickRevision++;});
        const current=()=>live() && host.isConnected && prev===matchesVersion;
        window.MesaAutocompletarProducto?.mount(input,{
          activo:current,
          buscar:(q,signal)=>findProducts(q,signal,true),
          elegir:async item=>{
            const revision=++pickRevision;
            try{
              const book=await ctx.api("/catalogo/producto?"+new URLSearchParams({id:item.id}));
              if(current() && revision===pickRevision)selectExisting(book);
            }catch(err){if(current() && revision===pickRevision)error(host.querySelector("[role=status]"),err.message);}
          }
        });
      }
      if(type==="alta"){
        const data=row.alta||suggestedProduct(row);
        const input=(label,key,val="",required=false)=>'<label>'+label+'<input name="'+key+'" value="'+e(val)+'" maxlength="'+(key==="isbn"?32:240)+'" '+(required?"required":"")+'></label>';
        host.innerHTML='<form class="imp-editor"><h4>Producto nuevo</h4><div class="imp-entry-grid">'+input("Código interno","code",data.code??row.code,true)+input("Nombre del producto","title",data.title??row.title,true)+input("ISBN (opcional)","isbn",data.isbn||"")+input("Autor (opcional)","author",data.author||"")+
          '<label>Precio de venta al público (MXN)<input name="price" inputmode="decimal" required placeholder="0.00" value="'+(data.price!=null?(data.price/100).toFixed(2):"")+'"></label></div>'+
          '<details data-alta-clasificacion><summary>Clasificación del catálogo (opcional)'+(!row.alta && (data.editoriales||data.materias||data.distribuidores)?' · Datos del archivo':'')+'</summary><div class="imp-entry-grid"></div></details>'+
          '<p class="imp-caption">El producto nuevo se crea al confirmar la recepción.</p><div class="imp-actions"><button class="mesa-button" type="submit">Usar producto nuevo</button>'+button("Cancelar","cancel-edit")+'</div><p role="status"></p></form>';
        const f=host.querySelector("form");
        const readClassification=MesaOperaciones.bibliographyFields(f.querySelector("[data-alta-clasificacion] .imp-entry-grid"),data,
          (path,params)=>ctx.api("/"+path+"?"+new URLSearchParams(params)));
        for(const field of ["code","title","isbn"])mountExisting(f.elements[field]);
        f.elements.code.focus();
        f.onsubmit=ev=>{ev.preventDefault();const price=cents(f.elements.price.value.trim()),code=f.elements.code.value.trim(),title=f.elements.title.value.trim();
          if(!code||!title||price===null){error(f.querySelector("[role=status]"),"Indica código, nombre y precio de venta con hasta dos decimales.");return;}
          row.book=null;row.alta={...data,code,title,price,author:f.elements.author.value.trim(),isbn:f.elements.isbn.value.trim()||null,...readClassification()};cancel();};
      }else{
        host.innerHTML='<form class="imp-editor"><label>Buscar por nombre, código o ISBN<input type="search" name="search" required maxlength="240" autocomplete="off"></label><div class="imp-actions"><button class="mesa-button" type="submit">Buscar</button>'+button("Cancelar","cancel-edit")+'</div></form><div class="imp-matches" role="status"></div>';
        const form=host.querySelector("form"),matches=host.querySelector(".imp-matches");mountExisting(form.elements.search);form.elements.search.focus();
        let request=0;
        form.onsubmit=async ev=>{
          ev.preventDefault();const term=form.elements.search.value.trim(),current=++request;if(!term)return;
          matches.textContent="Buscando en el catálogo…";
          try{
            const found=await findProducts(term,undefined,false);
            if(!live()||!host.isConnected||prev!==matchesVersion||request!==current)return;
            matches.innerHTML=found.length?(found.length>12?'<p>Se muestran 12 coincidencias. Precisa el código o el título para buscar otra.</p>':'')+
              found.slice(0,12).map((b,i)=>'<button type="button" class="imp-choice" data-pick="'+i+'"><strong>'+e(b.title)+'</strong><small>'+e([b.code,b.isbn,b.author,b.quantity==null?null:number.format(b.quantity)+" disponibles"].filter(Boolean).join(" · "))+'</small></button>').join(""):'Sin coincidencias.';
            matches.querySelectorAll("[data-pick]").forEach(b=>b.onclick=()=>{selectExisting(found[Number(b.dataset.pick)]);});
          }catch(err){if(live()&&host.isConnected&&prev===matchesVersion&&request===current)error(matches,err.message);}
        };
      }
      host.querySelector('[data-imp="cancel-edit"]').onclick=cancel;
    }
    function progress(){
      const check=checkedRows();orderBalance();
      at("progress").textContent=number.format(rows.length)+" renglones · "+number.format(check.errors.size)+" por revisar · "+number.format(check.omitted)+" omitidos · "+number.format(check.total)+" unidades";
      return check;
    }
    function drawRows(focus){
      const check=progress(),term=foldPo(lineSearch);
      const words=term.split(/\s+/),isbn=term.replace(/[\s-]/g,"");
      const isBookCode=/^(?:\d{9}[\dx]|\d{13})$/.test(isbn);
      const shown=rows.filter(row=>{
        if((view==="pendientes"&&!check.errors.has(row.id)) || (view==="omitidas"&&!row.omit))return false;
        if(!term)return true;
        const product=row.book||row.alta;
        const codes=[row.code,row.source.codigo,product?.code,product?.isbn,product?.scan_isbn].map(foldPo);
        if(isBookCode && codes.some(code=>code.replace(/[\s-]/g,"")===isbn))return true;
        const fields=codes.concat([row.title,row.source.titulo,product?.title].map(foldPo)).join(" ");
        return words.every(word=>fields.includes(word));
      });
      for(const key of ["find-line","clear-find","view"])at(key).disabled=false;
      at("clear-find").hidden=!lineSearch;
      at("find-count").textContent=term?(shown.length===1?"1 coincidencia":number.format(shown.length)+" coincidencias"):"";
      offset=Math.min(offset,Math.max(0,Math.floor((shown.length-1)/step)*step));const batch=shown.slice(offset,offset+step);
      const host=at("rows");
      host.innerHTML=batch.length?'<table class="imp-sheet" aria-label="Revisión de partidas del proveedor"><colgroup><col class="imp-no"><col class="imp-title"><col class="imp-code"><col class="imp-price"><col class="imp-qty"><col class="imp-product"></colgroup><thead><tr>'+
        ["Renglón","Título del documento","Código","Precio unitario",doc.tipo==="recepcion"?"A inventario":"Cant.","Producto del catálogo"].map(name=>'<th scope="col">'+name+'</th>').join("")+'</tr></thead>'+batch.map(r=>rowMarkup(r,check)).join("")+'</table>':'<p>Sin renglones en esta vista.</p>';
      for(const [i,el] of [...host.querySelectorAll("[data-line]")].entries()){
        const row=batch[i],update=()=>{
          const check=progress();for(const node of host.querySelectorAll("[data-line]")){
            const r=rows.find(item=>String(item.id)===node.dataset.line),status=node.querySelector("[data-row-status]");
            status.textContent=rowStatus(r,check);status.className=check.errors.has(r.id)?"imp-issue":"imp-caption";
          }
        };
        const verified=el.querySelector("[data-reviewed]");if(verified)verified.onchange=()=>{row.reviewed=verified.checked;update();};
        el.querySelector("[data-omit]").onchange=ev=>{row.omit=ev.target.checked;editor=null;drawRows();};
        if(row.omit)el.querySelector("[data-reason]").oninput=ev=>{row.reason=ev.target.value;update();};
        else{
          function wireBinding(){
            const select=el.querySelector("[data-candidate]");if(select)select.onchange=()=>{row.book=row.candidates.find(c=>c.id===select.value)||null;row.alta=null;row.reviewed=false;editor=null;drawRows(row.id);};
            el.querySelectorAll("[data-edit]").forEach(b=>b.onclick=()=>{
              for(const editor of host.querySelectorAll("[data-editor]"))editor.replaceChildren();
              editorForm(el.querySelector("[data-editor]"),row,b.dataset.edit);
            });
          }
          const resetAck=()=>{row.reviewed=false;verified.checked=false;el.querySelector("[data-ack]").hidden=!needsAck(row);};
          const note=el.querySelector("[data-quantity-note]");
          if(note)note.oninput=()=>{row.quantityNote=note.value;};
          el.querySelector("[data-qty]").oninput=ev=>{
            row.qty=ev.target.value;resetAck();update();
            if(note){
              const q=quantities(row),label=el.querySelector("[data-quantity-status]");
              label.dataset.estado=q.state;label.textContent=comparisonLabel(q);
              note.parentElement.hidden=!noteStates.includes(q.state);
            }
          };
          el.querySelector("[data-title]").oninput=ev=>{row.title=ev.target.value;resetAck();update();};
          el.querySelector("[data-price]").oninput=ev=>{row.price=ev.target.value;resetAck();update();};
          const modeSelect=el.querySelector("[data-line-mode]");
          if(modeSelect)modeSelect.onchange=()=>{
            row.mode=modeSelect.value;if(row.mode!=="consignacion")row.due="";
            editor=null;drawRows();
            const next=at("rows").querySelector('[data-line="'+row.id+'"] [data-line-mode]') || at("rows").querySelector("[data-line-mode]") || at("view");
            next.focus({preventScroll:true});
          };
          const due=el.querySelector("[data-due]");if(due)due.oninput=ev=>{row.due=ev.target.value;update();};
          const code=el.querySelector("[data-code]");
          code.oninput=()=>{
            row.code=code.value;row.book=null;row.alta=null;row.candidates=[];resetAck();
            if(editor?.row===row){editor=null;++matchesVersion;el.querySelector("[data-editor]").replaceChildren();}
            el.querySelector("[data-binding]").innerHTML=bindingMarkup(row);wireBinding();update();
          };
          code.onchange=async()=>{
            const typed=row.code.trim();
            if(typed)try{
              const result=await ctx.api("/inventario/escanear?"+new URLSearchParams({codigo:typed}));
              if(live() && row.code.trim()===typed && !row.book && !row.alta){row.candidates=result.candidatos||[];const select=el.querySelector("[data-candidate]");if(select)select.innerHTML=candidates(row);}
            }catch(err){if(live()&&el.isConnected&&row.code.trim()===typed)el.querySelector("[data-row-status]").textContent=err.message;}
          };
          wireBinding();
        }
        if(focus===row.id)el.querySelector("select,[data-edit],[data-omit]")?.focus({preventScroll:true});
      }
      const nav=at("paging");nav.innerHTML=shown.length>step?button("Anterior","prev")+'<span>'+number.format(offset+1)+'–'+number.format(offset+batch.length)+' de '+number.format(shown.length)+'</span>'+button("Siguiente","next"):'';
      if(nav.childElementCount){at("prev").disabled=!offset;at("next").disabled=offset+step>=shown.length;at("prev").onclick=()=>{offset-=step;drawRows();};at("next").onclick=()=>{offset+=step;drawRows();};}
    }
    function reloadDraft(host){
      const b=document.createElement("button");b.type="button";b.className="mesa-button";b.textContent="Abrir la revisión guardada";
      b.onclick=()=>open(doc.id);host.append(" ",b);
    }
    function documentedRows(list){
      const names=["Renglón","Título del documento","Código","Precio unitario","Cantidad","Producto del catálogo"];
      return '<table class="imp-sheet imp-documented" aria-label="Partidas guardadas"><thead><tr>'+names.map(name=>'<th scope="col">'+name+'</th>').join("")+'</tr></thead>'+list.map(r=>{
        const src=sourceFields(r),fields=r.documento_revisado||src;
        const selected=r.candidatos?.find(b=>b.id===r.book)||r.alta||doc?.articulos?.find(b=>b.id===r.book);
        const values=[fields.titulo||"Sin título",fields.codigo||"Sin código",fields.precio_unitario==null?"Sin dato":inputPrice(fields.precio_unitario)+" · "+referencePrice(fields),r.cantidad??"—",r.omitir||r.estado==="omitida"?"Omitido · "+(r.motivo||""):(selected?.title||selected?.code||r.book||"Sin artículo")];
        const agreement=(r.modalidad?'<small>'+e(modeNames[r.modalidad]||r.modalidad)+'</small>':"")+(r.importe_proveedor_unitario==null?"":'<small>Importe acordado por unidad · '+e(ctx.money(r.importe_proveedor_unitario))+' MXN</small>');
        const lot=r.lote_consignacion?'<small><a href="/app/consignaciones?lote='+encodeURIComponent(r.lote_consignacion)+'">Ver lote de consignación '+e(r.lote_consignacion)+'</a></small>':"";
        return '<tbody class="imp-row"><tr><th scope="row" class="imp-line-number">'+e(r.linea)+'</th>'+values.map((v,i)=>'<td data-label="'+names[i+1]+'">'+(i===4?productName(r.omitir||r.estado==="omitida"?null:r.book,v)+agreement+lot:e(v))+'</td>').join("")+'</tr></tbody>';
      }).join("")+'</table>';
    }
    function checkReceiptReference(){
      const supplierInput=at("supplier"),referenceInput=at("reference"),advance=at("advance");
      const host=document.createElement("div");
      host.dataset.imp="existing-reference";host.hidden=true;host.setAttribute("aria-live","polite");
      supplierInput.closest(".imp-entry-grid").after(host);
      let request=0,timer;
      function schedule(delay){
        clearTimeout(timer);
        const current=++request;
        host.replaceChildren();host.hidden=true;advance.disabled=false;
        const params=new URLSearchParams({proveedor:supplierInput.value.trim(),referencia:referenceInput.value.trim()});
        if(!params.get("proveedor") || !params.get("referencia"))return;
        const active=()=>live() && host.isConnected && current===request;
        timer=setTimeout(async()=>{
          if(!active())return;
          try{
            const result=await ctx.api("/inventario/recepciones/referencia?"+params);
            if(active() && result.recepcion_existente && MesaRecepcionDuplicada.mostrar(host,result.recepcion_existente)){
              host.hidden=false;advance.disabled=true;
            }
          }catch(err){
            if(!active())return;
            advance.disabled=err.status===409;
            host.textContent=err.status===409?err.message:"No se pudo comprobar la referencia. Se verificará al confirmar.";
            host.hidden=false;
          }
        },delay);
      }
      for(const input of [supplierInput,referenceInput])input.addEventListener("input",()=>schedule(300));
      schedule(0);
    }
    function review(){
      const returns=doc.tipo==="devolucion_proveedor";++version;
      body.innerHTML='<section class="mesa-card"><div class="imp-heading"><div><h2>Revisar '+(returns?"devolución":"recepción")+'</h2><p class="imp-caption">'+e(doc.nombre)+'</p></div>'+button("Volver a documentos","restart")+'</div>'+
        (doc.advertencias||[]).map(msg=>'<p class="imp-issue">'+e(msg)+'</p>').join("")+
        '<div class="imp-entry-grid"><label>Proveedor<input data-imp="supplier" required maxlength="240" value="'+e(supplier)+'"></label><label>'+e(doc.cabecera_origen?.tipo_referencia||"Folio o referencia del proveedor")+'<input data-imp="reference" required maxlength="240" value="'+e(reference)+'"></label></div></section>'+
        '<section class="mesa-card"><h2>Partidas del documento</h2><div class="imp-line-filters"><label>Buscar en el documento<input type="search" data-imp="find-line" placeholder="Escanea un código o escribe un título" maxlength="240" autocomplete="off"></label><label>Mostrar<select data-imp="view"><option value="todas">Todos</option><option value="pendientes">Por revisar</option><option value="omitidas">Omitidos</option></select></label>'+button("Limpiar búsqueda","clear-find","imp-link")+'</div><p class="imp-caption" data-imp="find-count" role="status"></p><p class="imp-caption" data-imp="progress" role="status"></p><div data-imp="rows"></div><nav class="imp-actions" data-imp="paging" aria-label="Páginas de renglones"></nav></section>'+
        '<section class="mesa-card imp-bottom">'+(!returns?'<label class="imp-check"><input type="checkbox" data-imp="auto"> Imprimir una etiqueta por unidad recibida al confirmar</label>':'')+
        '<div class="imp-actions">'+button("Guardar borrador","save-draft")+button("Revisar movimiento","advance","mesa-button primary")+'</div>'+'<p data-imp="review-status" role="status"></p></section>';
      at("restart").closest("section").insertAdjacentHTML("beforeend",printedTotals(doc.filas));
      if(!returns){
        const head=at("supplier").closest(".imp-entry-grid");
        head.insertAdjacentHTML("beforeend",'<label>Modalidad de recepción<select data-imp="mode"><option value="">Selecciona la modalidad</option><option value="en_firme">En firme · compra propia</option><option value="consignacion">Consignación · mercancía del proveedor</option><option value="mixta">Mixta · elegir por renglón</option></select></label>');
        at("mode").value=mode;at("mode").onchange=ev=>{mode=ev.target.value;editor=null;drawRows();};
      }
      if(!returns){
        const panel=document.createElement("div");panel.dataset.imp="purchase";at("supplier").closest("section").append(panel);orderSelection(panel);
      }
      original(ctx,at("restart").closest("section"),doc);
      at("restart").onclick=newUpload;at("supplier").oninput=ev=>supplier=ev.target.value;at("reference").oninput=ev=>reference=ev.target.value;
      if(!returns)checkReceiptReference();
      const findLine=at("find-line");
      findLine.value=lineSearch;
      findLine.oninput=()=>{lineSearch=findLine.value;offset=0;drawRows();};
      findLine.onkeydown=ev=>{if(ev.key==="Enter"){ev.preventDefault();findLine.select();}};
      at("clear-find").onclick=()=>{findLine.value="";findLine.oninput();findLine.focus({preventScroll:true});};
      at("view").value=view;at("view").onchange=ev=>{editor=null;view=ev.target.value;offset=0;drawRows();};
      if(at("auto")){at("auto").checked=auto;at("auto").onchange=ev=>auto=ev.target.checked;}
      at("save-draft").onclick=async()=>{
        const status=at("review-status");
        if(saving)return;
        if(body.querySelector(".imp-editor")){error(status,"Termina de elegir o crear el producto del renglón abierto.");return;}
        if(ctx.member.role!=="gerencia" && rows.some(r=>r.alta && !r.omit)){
          error(status,"El borrador contiene un producto nuevo de gerencia. Elige un producto existente u omite su renglón para guardar.");return;
        }
        const invalid=rows.find(row=>invalidDraftField(row,mode));
        if(invalid){
          lineSearch=findLine.value="";
          view=at("view").value="todas";
          offset=Math.floor(rows.indexOf(invalid)/step)*step;
          drawRows();
          error(status,"Revisa el importe o la cantidad del renglón "+invalid.id+". Puedes dejar el campo vacío para completarlo después.");
          at("rows").querySelector('[data-line="'+invalid.id+'"] '+invalidDraftField(invalid,mode))?.focus();
          return;
        }
        saving=true;body.inert=true;status.textContent="Guardando borrador…";
        const selectedAuto=auto;
        try{
          const saved=await ctx.write("inventario/importaciones/guardar-revision",{id:doc.id,revision:doc.revision??0,proveedor:supplier.trim(),referencia:reference.trim(),...(!returns?{modalidad:mode||null,purchase_order:orderId||null}:{}),filas:rows.map(r=>decision(r,mode,doc.tipo==="recepcion"))});
          if(!live())return;start(saved);
          if(at("auto")){auto=selectedAuto;at("auto").checked=auto;}
          if(at("review-status"))at("review-status").textContent="Borrador guardado. Puedes volver a abrirlo desde Documentos de proveedor.";
        }catch(err){
          if(live()){error(status,err.message);if(err.status===409 || /revisión cambió/i.test(err.message))reloadDraft(status);}
        }finally{saving=false;body.inert=false;if(live())at("save-draft")?.focus({preventScroll:true});}
      };
      at("advance").onclick=()=>{
        const check=checkedRows(),status=at("review-status");
        if(orderId&&(!order||order.state!=="abierto")){error(status,"El pedido no está disponible para esta recepción. Revisa su estado o recibe sin pedido.");return;}
        if(order && foldPo(supplier)!==foldPo(order.supplier)){error(status,"Comprueba el proveedor de la revisión y el del pedido vinculado.");at("supplier").focus();return;}
        if(!returns&&!mode){error(status,"Elige la modalidad de recepción.");at("mode").focus();return;}
        if(!supplier.trim()||!reference.trim()){error(status,"Completa el proveedor y su referencia.");at(!supplier.trim()?"supplier":"reference").focus();return;}
        if(editor && body.querySelector(".imp-editor")){error(status,"Termina de elegir o crear el producto del renglón abierto.");return;}
        if(check.errors.size){view="pendientes";offset=0;lineSearch=findLine.value="";at("view").value=view;drawRows();error(status,"Revisa los renglones marcados antes de continuar.");at("rows").querySelector("input,select")?.focus();return;}
        if(!check.total){error(status,"Incluye al menos un producto con cantidad.");return;}
        confirmation(check);
      };
      drawRows();
    }
    function confirmation(check){
      const returning=doc.tipo==="devolucion_proveedor",isNew=[...check.groups.values()].filter(g=>g.alta).length;
      const repeat=[...check.groups.values()].some(g=>g.rows.length>1);
      body.innerHTML='<section class="mesa-card"><h2 data-imp="confirm-title">Confirmar '+(returning?"devolución":"recepción")+'</h2><p>'+e(supplier.trim())+' · '+e(reference.trim())+'</p><p class="imp-caption">'+e(doc.nombre)+'</p><p><strong>'+number.format(check.total)+' unidades '+(returning?"saldrán del":"entrarán al")+' inventario</strong> · '+number.format(check.groups.size)+' productos'+(returning||mode==="mixta"?'':mode==="consignacion"?' en consignación':' en firme')+' · '+number.format(check.omitted)+' renglones omitidos</p>'+
        (order?'<p>Pedido de compra <strong>'+e(order.id)+'</strong> · '+e(order.supplier)+'</p>':'')+
        (isNew?'<p>'+number.format(isNew)+' productos nuevos se crearán en el catálogo.</p>':'')+
        (mode==="mixta"?mixedLines(rows):'<ul class="imp-receipt">'+[...check.groups.values()].map(g=>'<li><span>'+e(g.book.title)+'<small>'+e(g.book.code||g.book.isbn||"")+(g.alta?" · Nuevo · "+e(ctx.money(g.alta.price))+" MXN":"")+'</small></span><strong>'+number.format(g.qty)+'</strong></li>').join("")+'</ul>')+
        (!returning?quantityReview(rows):"")+(mode==="consignacion"?'<details class="imp-original"><summary>Importes acordados con el proveedor</summary><ul>'+rows.filter(r=>!r.omit).map(r=>'<li>Renglón '+e(r.id)+' · '+e(r.book?.title||r.alta?.title)+' · '+e(ctx.money(cents(r.due.trim())))+' MXN por unidad</li>').join("")+'</ul></details>':'')+
        (repeat&&mode!=="mixta"?'<p class="imp-caption">Las cantidades del mismo producto están sumadas.</p>':'')+
        (auto&&!returning?'<p>Al registrar se abrirán '+number.format(check.total)+' etiquetas para imprimir.</p>':'')+
        '<div class="imp-actions">'+button("Confirmar "+(returning?"devolución":"recepción"),"confirm","mesa-button primary")+button("Editar revisión","edit")+'</div><p data-imp="confirm-status" role="status"></p></section>';
      at("confirm-title").tabIndex=-1;at("confirm-title").focus();
      at("edit").onclick=()=>{editor=null;review();};
      at("confirm").onclick=async()=>{
        if(saving)return;saving=true;const status=at("confirm-status"),confirm=at("confirm"),edit=at("edit"),wantsPrint=auto&&!returning;
        confirm.disabled=edit.disabled=true;status.textContent="Registrando el movimiento…";
        let popup=null;
        if(wantsPrint){try{popup=stockLabels.reserveBatch();}catch(_){/* El documento puede imprimirse desde el comprobante. */}}
        const payload={id:doc.id,...(doc.revision!=null?{revision:doc.revision}:{}),proveedor:supplier.trim(),referencia:reference.trim(),...(!returning?{modalidad:mode||null,purchase_order:orderId||null}:{}),filas:rows.map(r=>decision(r,mode,doc.tipo==="recepcion"))};
        let result;
        try{result=await ctx.write("inventario/importaciones/confirmar",payload);}
        catch(err){
          popup?.close();
          if(live()&&status.isConnected){
            error(status,err.message);edit.disabled=false;
            if(err.codigo==="REFERENCIA_RECEPCION_DUPLICADA")MesaRecepcionDuplicada.mostrar(status,err.recepcionExistente);
            else{
              if(err.status===409 || /revisión cambió/i.test(err.message))reloadDraft(status);
              confirm.disabled=false;
            }
          }
          return;
        }
        finally{saving=false;}
        if(!live()){popup?.close();return;}
        posted(result);
        if(wantsPrint){
          const out=at("print-status");
          if(!popup){error(out,"La recepción quedó registrada. Usa Imprimir etiquetas para abrir la impresión.");return;}
          try{await stockLabels.batch(result.documento,ctx.api,ctx.money,{popup,autoPrint:true});if(live()&&out.isConnected)out.textContent="Etiquetas listas para imprimir.";}
          catch(err){if(live()&&out.isConnected)error(out,"La recepción quedó registrada. "+err.message);}
        }
      };
    }
    const id=ctx.params.get("id");if(id)await open(id);else upload();
  }
  return {render,original};
})();
