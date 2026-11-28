"use strict";

const staffDocuments = (() => {
  const tabs = {
    compras: {name:"Compras", roles:["almacen","gerencia","contabilidad"]},
    apartados: {name:"Apartados", roles:["caja","gerencia","almacen"]},
    precios: {name:"Precios", roles:["gerencia"]}
  };
  const canStock = () => ["gerencia","almacen"].includes(actor.role);
  const canCash = () => ["gerencia","caja"].includes(actor.role);
  const stamp = value => new Date(value).toLocaleString("es-MX");
  const title = book => book.title+" · "+book.code;

  function node(tag, text, parent) {
    const element = document.createElement(tag);
    if (text !== undefined) element.textContent = text;
    if (parent) parent.append(element);
    return element;
  }
  function listen(element, event, action) {
    element.addEventListener(event, async e => {
      e.preventDefault();
      el("message").textContent = "";
      try { await action(); }
      catch (err) { el("message").textContent = err.message; }
    });
  }
  function button(parent, label, action) {
    const b = node("button",label,parent);
    b.type = "button";
    b.className = "quiet";
    listen(b,"click",action);
    return b;
  }
  function form(parent, label, action) {
    const f = node("form",undefined,parent);
    f.className = "tool-form";
    f.setAttribute("aria-label",label);
    listen(f,"submit",action);
    return f;
  }
  function input(parent, label, options={}) {
    const wrapper = node("label",label,parent);
    wrapper.className = "doc-field";
    const i = node("input",undefined,wrapper);
    Object.assign(i,{required:true,autoComplete:"off",maxLength:240},options);
    return i;
  }
  function units(parent,label,max=9999,min=1,value=1) {
    return input(parent,label,{type:"number",min,max,step:1,value});
  }
  function submit(parent,label) {
    const b = node("button",label,parent);
    b.type = "submit";
    b.dataset.documentWrite = "true";
    b.disabled = busy || !!localStorage.getItem(slot);
    return b;
  }
  function screen(label) {
    const area = node("div");
    el("documentView").replaceChildren(area);
    if (label) node("h3",label,area);
    return area;
  }
  function paged(parent,path,label,select) {
    const filters={"compras/borradores":"Folio u operador","compras/pedidos":"Folio o proveedor",apartados:"Folio o referencia de cliente"};
    const filterForm=form(parent,"Filtrar documentos",()=>draw(0,field.value.trim()));
    const field=input(filterForm,filters[path],{required:false});
    node("button","Buscar",filterForm).type="submit";
    const container = node("div",undefined,parent);
    container.className = "doc-list";
    let generation = 0;
    async function draw(start,term) {
      const current = ++generation;
      container.textContent = "Consultando…";
      const rows = await request(path+"?offset="+start+"&q="+encodeURIComponent(term));
      if (generation !== current || !container.isConnected) return;
      container.replaceChildren();
      if (!rows.length) node("p","Sin registros en esta página.",container);
      for (const row of rows) button(container,label(row),()=>select(row));
      const controls = node("div",undefined,container);
      controls.className = "doc-actions";
      if(start>0) button(controls,"Página anterior",()=>draw(start-50,term));
      if(rows.length===50) button(controls,"Página siguiente",()=>draw(start+50,term));
    }
    return draw(0,"");
  }
  function picker(parent,onPick) {
    const search = form(parent,"Buscar libro",async()=>{
      const query = term.value.trim();
      const revision = ++searchNumber;
      matches.replaceChildren();
      if (!query) return;
      const books = await request("catalogo?q="+encodeURIComponent(query));
      if (revision!==searchNumber || !search.isConnected) return;
      if (!books.length) node("p","Sin coincidencias.",matches);
      const exact = books.filter(b=>b.scan_match || b.code===query || b.isbn===query || b.scan_isbn===query);
      if (exact.length===1) { pick(exact[0]); return; }
      for(const b of books) button(matches,title(b)+" · "+money(b.price)+" · "+b.quantity+" disponibles",()=>pick(b));
    });
    let searchNumber = 0;
    const term=input(search,"ISBN, código, título o autor");
    const find=node("button","Buscar libro",search);
    find.type="submit";
    const matches=node("div",undefined,parent);
    matches.className="doc-list";
    function pick(book){
      matches.replaceChildren();term.value="";
      onPick(book);
    }
    window.MesaAutocompletarProducto?.mount(term,{
      buscar:(q,signal)=>request("catalogo/sugerencias?"+new URLSearchParams({q}),{signal}),
      activo:()=>!!actor && search.isConnected && !search.closest("[hidden]"),
      elegir:async item=>{
        const version=++searchNumber;
        try{
          const book=await request("catalogo/producto?"+new URLSearchParams({id:item.id}));
          if(version===searchNumber && search.isConnected && !search.closest("[hidden]"))pick(book);
        }catch(err){if(version===searchNumber && search.isConnected)el("message").textContent=err.message;}
      }
    });
    term.addEventListener("input",()=>{searchNumber++;matches.replaceChildren();});
  }
  function lineEditor(parent,stockLimit) {
    const lines = new Map();
    picker(parent,b=>{
      if (stockLimit && b.quantity<1) throw Error("Sin unidades disponibles para apartar.");
      const row=lines.get(b.id);
      if (row) {
        const next=Number(row.input.value)+1;
        if(next>Number(row.input.max)) throw Error("Se alcanzó el máximo disponible.");
        row.input.value=next;
        return;
      }
      const group = node("div",undefined,rows);
      group.className="doc-row";
      const i=units(group,title(b),stockLimit?Math.min(b.quantity,9999):9999);
      button(group,"Quitar "+b.code,()=>{lines.delete(b.id);group.remove();});
      lines.set(b.id,{input:i});
    });
    const rows=node("div",undefined,parent);
    return ()=>{
      if (!lines.size) throw Error("Agregue al menos un libro.");
      return Array.from(lines,([book,row])=>{
        if(!row.input.reportValidity()) throw Error("Revise las unidades del libro.");
        return {book,quantity:Number(row.input.value)};
      });
    };
  }
  function detailLines(parent,lines,format) {
    const list=node("ul",undefined,parent);
    for(const l of lines) node("li",title(l)+" · "+format(l),list);
  }
  function newDraft(area) {
    const lines=lineEditor(area,false);
    const f=form(area,"Crear borrador",()=>write("compras/borradores",{lines:lines()},"Borrador guardado"));
    submit(f,"Guardar borrador");
  }
  function drafts(area) {
    return paged(area,"compras/borradores",
      d=>(d.order_id?"Aprobado":"Pendiente")+" · "+stamp(d.at)+" · "+d.operator+" · "+(d.items[0]?.title||"")+" · "+d.items.length+" partidas",
      d=>showDraft(d));
  }
  function showDraft(d,view=screen("Revisar borrador")){
    node("p","Folio "+d.id+" · "+d.operator,view);
    if(d.origen==="reposicion")node("p","Propuesta de reposición basada en demanda y existencias.",view);
    detailLines(view,d.items,l=>l.reposicion?l.reposicion.sugerida+" sugeridos · "+l.quantity+" por pedir · "+l.reposicion.venta_neta_30d+" vendidos en 30 días":l.quantity+" por pedir");
    if(d.order_id){button(view,"Abrir pedido",()=>showOrder(d.order_id));return;}
    const f=form(view,"Aprobar borrador",()=>write("compras/pedidos",{draft:d.id,supplier:supplier.value.trim()},"Pedido aprobado"));
    const supplier=input(f,"Proveedor");submit(f,"Aprobar pedido");
  }
  async function openDraft(id){
    if(!canStock() || !/^[a-f0-9-]{36}$/i.test(id))throw Error("Borrador no disponible para este puesto.");
    const view=screen("Revisar borrador");
    const list=await request("compras/borradores?q="+encodeURIComponent(id));
    if(activePanel!=="compras" || !view.isConnected)return;
    const d=list.find(x=>x.id===id);
    if(!d)throw Error("Borrador no disponible.");
    showDraft(d,view);
  }
  async function showOrder(id) {
    const area=screen("Detalle del pedido");
    const order=await request("compras/pedidos/"+encodeURIComponent(id));
    node("p",order.supplier+" · "+order.state+" · Folio "+order.id,area);
    detailLines(area,order.lines,l=>l.ordered+" pedidos · "+l.received+" recibidos · "+l.pending+" pendientes");
    for(const doc of order.receipts) node("p","Recepción "+doc.reference+" · "+doc.document,area);
    if (!canStock() || order.state!=="abierto") return;
    const fields=[];
    const f=form(area,"Recibir pedido",()=>{
      const lines=fields.map(([book,i])=>({book,quantity:Number(i.value)})).filter(l=>l.quantity>0);
      if(!lines.length) throw Error("Indique las unidades recibidas.");
      return write("compras/recepciones",{purchase_order:id,reference:ref.value.trim(),lines},"Recepción registrada");
    });
    const ref=input(f,"Referencia de recepción");
    for(const l of order.lines.filter(l=>l.pending>0)) fields.push([l.book,units(f,"Recibidos ahora · "+title(l),l.pending,0,0)]);
    submit(f,"Registrar recepción");
  }
  function orders(area) {
    return paged(area,"compras/pedidos",o=>o.supplier+" · "+o.state+" · "+stamp(o.at)+" · "+o.id.slice(0,8),o=>showOrder(o.id));
  }

  function newHold(area) {
    const lines=lineEditor(area,true);
    const f=form(area,"Crear apartado",()=>write("apartados",{customer_ref:customer.value.trim(),expires_at:new Date(expiry.value).toISOString(),lines:lines()},"Apartado registrado"));
    const customer=input(f,"Referencia de cliente");
    const expiry=input(f,"Vence el (hora local)",{type:"datetime-local"});
    submit(f,"Reservar ejemplares");
  }
  async function showHold(id) {
    const area=screen("Detalle del apartado");
    const h=await request("apartados/"+encodeURIComponent(id));
    node("p",h.customer_ref+" · "+h.state+" · Vence "+stamp(h.expires_at),area);
    node("p","Folio "+h.id,area);
    detailLines(area,h.lines,l=>l.quantity+" unidades");
    if(h.sale) {
      node("p","Folio de venta "+h.sale,area);
      if (actor.role==="gerencia" || actor.operator===h.closed_by) button(area,"Ver ticket",async()=>ticket(await request("ventas/"+encodeURIComponent(h.sale))));
    }
    if(!canCash() || h.closed_at)return;
    if(h.state==="vencido"){
      const f=form(area,"Cerrar apartado vencido",()=>write("apartados/liberar",{hold:id},"Apartado vencido cerrado"));
      node("p","La reserva ya venció. Cierre el registro para terminar el seguimiento.",f);
      submit(f,"Confirmar cierre de vencimiento");return;
    }
    if(h.state!=="activo")return;
    const turno=(await request("turno")).turno;
    if(turno) holdPayment(area,h,turno);
    else {
      const p=node("p","Para cobrar, abra su turno en ",area);
      const a=node("a","Caja",p);
      a.href="/caja";
      button(area,"Actualizar turno",()=>showHold(id));
    }
    const details=node("details",undefined,area);
    node("summary","Liberar ejemplares",details);
    const release=form(details,"Liberar apartado",()=>write("apartados/liberar",{hold:id},"Apartado liberado"));
    node("p","Al liberar este apartado, los ejemplares vuelven a estar disponibles para la venta.",release);
    submit(release,"Confirmar liberación");
  }
  function holdPayment(area,h,shift) {
    if(h.lines.some(line=>line.precio_abierto)){
      const link=node("a","Ingresar precios y cobrar el apartado",area);link.href="/app/apartados?"+new URLSearchParams({apartado:h.id});return;
    }
    if(h.lines.some(line=>line.price==null)){node("p","Gerencia debe verificar el precio antes de cobrar este apartado.",area);return;}
    const items=h.lines.map(({book,quantity,price})=>({book,quantity,price}));
    const total=items.reduce((sum,l)=>sum+l.quantity*l.price,0);
    const f=form(area,"Cobrar apartado",()=>{
      const payments=amounts();
      const cash=payments.efectivo||0;
      const tender=cash>0 && received.value.trim()?cents(received.value):null;
      if(tender!=null && tender<cash) throw Error("El efectivo recibido es insuficiente.");
      const body={hold:h.id,shift:shift.id,items,payments,...cardTypes.slipFields(payments.tarjeta,ref.value)};
      if(tender!=null)body.efectivo_recibido=tender;
      if(payments.tarjeta>0 && cardType.value)body.tarjeta_tipo=cardType.value;
      return write("apartados/entregar",body,"Apartado entregado · Ticket");
    });
    detailLines(f,h.lines,l=>l.quantity+" × "+money(l.price)+" = "+money(l.quantity*l.price));
    node("strong","Total por cobrar "+money(total),f);
    const label=node("label","Medio de pago",f);
    label.className="doc-field";
    const mode=node("select",undefined,label);
    for(const [v,t] of [["efectivo","Efectivo"],["tarjeta","Tarjeta"],["mixto","Mixto"]]) option(mode,v,t);
    const card=input(f,"Importe en tarjeta (MXN)",{inputMode:"decimal"});
    const typeLabel=node("label","Tipo de tarjeta (opcional)",f);typeLabel.className="doc-field";
    const cardType=node("select",undefined,typeLabel);cardTypes.setup(cardType);
    const ref=input(f,"Folio del voucher de cobro (opcional)",{required:false,maxLength:64,autocomplete:"off",spellcheck:false});
    const received=input(f,"Efectivo recibido (opcional, MXN)",{inputMode:"decimal",required:false});
    const breakdown=node("output",undefined,f);
    function amounts() {
      if(mode.value==="tarjeta") return {tarjeta:total};
      if(mode.value==="efectivo") return {efectivo:total};
      const part=cents(card.value);
      if(part<=0 || part>=total) throw Error("La parte en tarjeta debe ser menor al total y mayor a cero.");
      return {tarjeta:part,efectivo:total-part};
    }
    function update(){
      card.disabled=mode.value!=="mixto";
      typeLabel.hidden=cardType.disabled=mode.value==="efectivo";
      let hasCard=false;try{hasCard=amounts().tarjeta>0;}catch{}
      ref.parentElement.hidden=ref.disabled=!hasCard;
      if(!hasCard)ref.value="";
      received.disabled=mode.value==="tarjeta";
      card.parentElement.hidden=card.disabled;
      received.parentElement.hidden=received.disabled;
      try {
        const p=amounts(),cash=p.efectivo||0;
        cardTypes.slipFields(p.tarjeta,ref.value);
        const tender=cash>0 && received.value.trim()?cents(received.value):null;
        breakdown.textContent="Tarjeta "+money(p.tarjeta||0)+" · Efectivo "+money(cash)+(tender==null?"":tender<cash?" · Faltan "+money(cash-tender):" · Cambio "+money(tender-cash));
      } catch(err) {breakdown.textContent=err.message;}
    }
    mode.onchange=cardType.onchange=card.oninput=()=>{ref.value="";update();};
    received.oninput=ref.oninput=update;update();
    submit(f,"Cobrar y entregar");
  }
  function ticket(sale) {
    const area=screen("Ticket del apartado");
    const paper=node("div",undefined,area);
    paper.id="documentTicket";
    node("strong","Anaquel · Ticket de venta",paper);
    if(AnaquelTicketBarcode.practiceLabel)node("p",AnaquelTicketBarcode.practiceLabel,paper);
    node("p","Folio "+sale.id,paper);
    node("p",[stamp(sale.at),MesaNav.receiptContext(sale.location),sale.cashier].filter(Boolean).join(" · "),paper);
    detailLines(paper,sale.lines,l=>l.quantity+" × "+money(l.price)+" = "+money(l.quantity*l.price));
    for(const p of sale.payments){
      node("p",cardTypes.payment(p)+" "+money(p.amount),paper);
      if(p.method==="tarjeta"&&p.referencia_terminal)node("p","Voucher de cobro "+p.referencia_terminal,paper);
    }
    for(const [label,amount] of AnaquelTicketBarcode.cashDetails(sale,money))node("p",label+" "+amount,paper);
    node("strong","Total "+money(sale.total),paper);
    AnaquelTicketBarcode.append(paper,sale.id);
    button(area,"Imprimir copia",()=>window.print());
  }
  function holds(area) {
    return paged(area,"apartados",h=>h.customer_ref+" · "+h.state+" · Vence "+stamp(h.expires_at),h=>showHold(h.id));
  }

  function pricing(area,promotion,book=null) {
    const detail=node("div");
    function draw(b){
      detail.replaceChildren();
      node("h4",title(b),detail);
      const previous=b.list_price??b.price;
      node("p","Precio de lista "+money(previous)+" · Precio vigente "+money(b.price),detail);
      const f=form(detail,promotion?"Programar descuento":"Cambiar precio",()=>{
        const body={book:b.id,price:cents(price.value),reason:reason.value.trim()};
        if(promotion) {
          body.starts=new Date(starts.value).toISOString();body.ends=new Date(ends.value).toISOString();
          if(body.starts>=body.ends || body.price>=previous) throw Error("Revise el período y el precio promocional.");
        } else body.previous=previous;
        return write(promotion?"catalogo/descuentos":"catalogo/precios",body,promotion?"Descuento programado":"Precio actualizado");
      });
      const price=input(f,promotion?"Precio promocional (MXN)":"Nuevo precio de lista (MXN)",{inputMode:"decimal"});
      const starts=promotion&&input(f,"Desde (hora local)",{type:"datetime-local"});
      const ends=promotion&&input(f,"Hasta (hora local)",{type:"datetime-local"});
      const reason=input(f,"Motivo");
      submit(f,promotion?"Programar descuento":"Guardar precio");
      price.focus();
    }
    if(!book)picker(area,draw);
    area.append(detail);
    if(book)draw(book);
  }
  const tasks={
    compras:()=>canStock()?[["Nuevo borrador",newDraft],["Revisar borradores",drafts],["Buscar pedido",orders]]:[["Buscar pedido",orders]],
    apartados:()=>canCash()?[["Nuevo apartado",newHold],["Buscar apartado",holds]]:[["Buscar apartado",holds]],
    precios:()=>[["Precio de lista",a=>pricing(a,false)],["Descuento por período",a=>pricing(a,true)]]
  };
  const intros={
    compras:"Apruebe propuestas y dé seguimiento a las entregas de proveedores.",
    apartados:"Organice las entregas y resuelva las reservas próximas a vencer.",
    precios:"Revise los precios de lista y los descuentos vigentes de cada artículo."
  };
  function openQueue(id,state="todos"){
    const commands=tasks[id]();
    const first=commands[0];
    function task(command){return command[1](screen(command[0]));}
    return window.documentPanels.panel(id,screen(""),{
      primaryLabel:first[0],primary:()=>task(first),openRow:async row=>{
        const key={borrador:"borrador",pedido:"pedido",apartado:"apartado",libro:"articulo"}[row.clase];
        const params=new URLSearchParams({[key]:row.id});
        storeNavigation.go("/gestion#"+id+"?"+params);
      }
    },state);
  }
  function open(id,showDefault) {
    el("documentTitle").textContent=tabs[id].name;
    el("documentIntro").textContent=intros[id];
    const nav=el("documentModes");nav.replaceChildren();
    const params=new URLSearchParams(location.hash.split("?")[1]||"");
    button(nav,"Seguimiento",()=>location.hash.includes("?")?storeNavigation.go("/gestion#"+id):openQueue(id));
    for(const [index,command] of tasks[id]().entries()){
      const b=button(nav,command[0],()=>command[1](screen(command[0])));
      if(!index)b.classList.add("erp-primary");
    }
    if(!showDefault)return;
    let run;
    const documentId=(key)=>{
      const value=params.get(key);
      if(!/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value))throw Error("Folio de documento inválido.");
      return value;
    };
    const action=params.get("accion");
    if(action==="nuevo" && id==="compras" && canStock())run=newDraft(screen("Nuevo borrador"));
    else if(action==="nuevo" && id==="apartados" && canCash())run=newHold(screen("Nuevo apartado"));
    else if(id==="precios" && action==="descuento" && !params.has("articulo"))run=pricing(screen("Descuento por período"),true);
    else if(id==="compras" && params.has("borrador"))run=Promise.resolve().then(()=>openDraft(documentId("borrador")));
    else if(id==="compras" && params.has("pedido"))run=Promise.resolve().then(()=>showOrder(documentId("pedido")));
    else if(id==="apartados" && params.has("apartado"))run=Promise.resolve().then(()=>showHold(documentId("apartado")));
    else if(id==="precios" && params.has("articulo")){
      const key=params.get("articulo");
      run=(async()=>{
        if(!/^[a-zA-Z0-9._-]{1,120}$/.test(key))throw Error("Referencia de artículo inválida.");
        const view=screen(action==="descuento"?"Descuento por período":"Precio de lista");
        const book=await request("panel/precios/articulo?id="+encodeURIComponent(key));
        if(activePanel==="precios" && view.isConnected)pricing(view,action==="descuento",book);
      })();
    }else run=openQueue(id);
    Promise.resolve(run).catch(err=>{if(activePanel===id)el("message").textContent=err.message;});
  }
  function confirmed(path,r) {
    // A replay after a browser restart also receives the committed ticket and folio.
    if(path==="apartados/entregar") {
      activate("apartados",false);
      ticket(r);
      return;
    }
    const section=path.startsWith("compras/")?"compras":path.startsWith("apartados")?"apartados":["catalogo/precios","catalogo/descuentos"].includes(path)?"precios":null;
    if(!section) return;
    activate(section,false);
    const area=screen("Operación registrada");
    node("p","Folio "+(r.documento||r.document||r.id),area);
    if(r.price!==undefined) node("p","Precio "+money(r.price)+(r.starts?" · "+stamp(r.starts)+" a "+stamp(r.ends):""),area);
    if(section==="apartados") button(area,"Abrir apartado",()=>showHold(r.id));
    if(r.pedido || path==="compras/pedidos") button(area,"Abrir pedido",()=>showOrder(r.pedido?r.pedido.id:r.id));
  }
  return {tabs,open,openDraft,openQueue,confirmed};
})();
