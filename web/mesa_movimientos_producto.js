"use strict";

window.MesaMovimientosProducto = (() => {
  const operaciones = {
    recepcion: "Recepción", venta: "Venta", devolucion_cliente: "Devolución de cliente",
    apertura: "Saldo de apertura", traslado: "Traslado", conteo: "Conteo físico", ajuste: "Ajuste",
    devolucion_proveedor: "Devolución a proveedor", consignacion_recepcion: "Recepción en consignación",
    consignacion_devolucion: "Devolución de consignación"
  };
  const fecha = new Intl.DateTimeFormat("es-MX", {day:"numeric", month:"short", year:"numeric", hour:"2-digit", minute:"2-digit", timeZone:"America/Mexico_City"});
  function cuando(valor) {
    const fechaOrigen = new Date(valor);
    return valor && !isNaN(fechaOrigen) ? fecha.format(fechaOrigen) : "Sin fecha";
  }

  function mount(ctx,page,product,onStock) {
    let book=product,journal=0,historyVersion=0,saving=false;
    const {esc,money,num,api}=ctx,canStock=["almacen","gerencia"].includes(ctx.member.role);
    const panel=document.createElement("section");
    panel.className="mesa-card mp-current";
    panel.innerHTML='<header class="mi-list-head"><h2>Movimientos de inventario</h2></header>'+
      (canStock?'<div class="mi-actions"><button class="mesa-button" type="button" data-inv="book-op">Registrar movimiento</button><button class="mesa-button" type="button" data-inv="label">Preparar etiqueta</button></div><p data-inv="label-status" role="status"></p>':'')+
      '<p data-inv="saved" role="status" hidden></p><div data-inv="journal" aria-live="polite"></div>'+
      '<dialog class="mi-dialog" aria-labelledby="mp-doc-title"><div class="mi-dialog-head"><h2 id="mp-doc-title" data-inv="detail-title"></h2><button data-inv="close" type="button" class="mi-close" aria-label="Cerrar">×</button></div><div data-inv="detail"></div></dialog>';
    page.append(panel);
    const dialog=panel.querySelector("dialog"),alive=()=>ctx.active() && panel.isConnected;
    const find=key=>panel.querySelector('[data-inv="'+key+'"]'),detail=find("detail");
    const n=value=>esc(num(value));
    find("close").onclick=()=>dialog.close();
    dialog.oncancel=event=>{if(saving)event.preventDefault();};
    function pager(back, next, label) {
      return '<nav class="mi-pager" aria-label="' + label + '"><button type="button" data-inv="' + back + '">Anterior</button><button type="button" data-inv="' + next + '">Siguiente</button></nav>';
    }
    const dataTable = (head, rows, extra = "") => '<div class="mi-scroll" role="region" tabindex="0" aria-label="' + head[0] + ' y detalles"><table class="mesa-table ' + extra + '"><thead><tr>' +
      head.map(label => '<th scope="col">' + label + '</th>').join("") + '</tr></thead><tbody>' + rows.join("") + '</tbody></table></div>';
    const pair = (label, value) => '<div><dt>' + label + '</dt><dd>' + esc(value ?? "Sin registrar") + '</dd></div>';
    const signed = value => (value > 0 ? "+" : "") + n(value);
    function errorMessage(host, error, retry) {
      host.replaceChildren();
      const message = document.createElement("p"), button = document.createElement("button");
      message.className = "mi-error"; message.setAttribute("role", "alert");
      message.textContent = error.message || "No se pudo completar la consulta.";
      button.type = "button"; button.className = "mi-link"; button.textContent = "Volver a intentar"; button.onclick = retry;
      host.append(message, button);
    }
    function detailNav(container,next, offset, callback) {
      if (!offset && next == null) return;
      container.insertAdjacentHTML("beforeend", pager("detail-prev","detail-next","Páginas del documento"));
      const prev = container.querySelector('[data-inv="detail-prev"]'), after = container.querySelector('[data-inv="detail-next"]');
      prev.disabled = !offset; after.disabled = next == null;
      prev.onclick = () => callback(Math.max(0, offset - 50)); after.onclick = () => callback(next);
    }
    function detailBack(callback = () => dialog.close(), label = "Volver al artículo") {
      detail.insertAdjacentHTML("afterbegin", '<button type="button" class="mi-link mi-back" data-inv="back">← ' + label + '</button>');
      find("back").onclick = callback;
    }
    async function showRelated(kind, id, back, backLabel) {
      const routes = {
        venta: ["/ventas/" + encodeURIComponent(id), "Ticket de venta"],
        devolucion_cliente: ["/informes/fuentes/devolucion?" + new URLSearchParams({id}), "Devolución de cliente"],
        pedido: ["/compras/pedidos/" + encodeURIComponent(id), "Pedido de compra"],
      };
      const [path, title] = routes[kind], stamp = ++journal;
      find("detail-title").textContent = title; detail.textContent = "Consultando documento…";
      try {
        const d = await api(path);
        if (!alive() || journal !== stamp || !dialog.open) return;
        const facts = [["Folio",d.id],["Zona de inventario",MesaNav.stockZone(d.location)],["Referencia",d.reference],["Proveedor",d.supplier],
          ["Fecha y hora",d.at || d.received_at ? cuando(d.at || d.received_at) : null],["Operador",d.cashier || d.operator],
          ["Artículo",d.title],["Motivo",d.reason],["Ticket original",d.sale],["Total", d.total != null || d.amount != null ? money(d.total ?? d.amount) : null],
          ...(kind==="venta"?AnaquelTicketBarcode.cashDetails(d,money):[]),["Unidades recibidas",d.received],["Unidades en tienda",d.on_hand],["Unidades liquidadas",d.settled]];
        detail.innerHTML = '<dl class="mi-facts">' + facts.filter(([,v]) => v != null).map(([k,v]) => pair(k,v)).join("") + '</dl>';
        if (kind === "pedido") {
          detail.insertAdjacentHTML("beforeend", dataTable(["Título","Solicitadas","Recibidas","Pendientes"], d.lines.map(l =>
            '<tr><th scope="row">' + esc(l.title) + '</th><td>' + n(l.ordered) + '</td><td>' + n(l.received) + '</td><td>' + n(l.pending) + '</td></tr>')));
        } else if (kind === "venta" || kind === "devolucion_cliente") {
          detail.insertAdjacentHTML("beforeend", dataTable(["Título","Unidades","Precio"], (d.lines || [d]).map(l =>
            '<tr><th scope="row">' + esc(l.title) + '</th><td>' + n(l.quantity) + '</td><td>' + esc(l.price == null ? "—" : money(l.price)) + '</td></tr>')));
        }
        detailBack(back, backLabel); find("back").focus({preventScroll:true});
      } catch (err) {
        if (alive() && journal === stamp && dialog.open) {
          errorMessage(detail, err, () => showRelated(kind, id, back, backLabel)); detailBack(back, backLabel);
        }
      }
    }
    async function showSource(key, offset = 0) {
      const stamp = ++journal;
      find("detail-title").textContent = "Documento de inventario"; detail.textContent = "Consultando documento…";
      try {
        const d = await api("/informes/fuentes/inventario?" + new URLSearchParams({id:key, offset:String(offset)}));
        if (!alive() || journal !== stamp || !dialog.open) return;
        find("detail-title").textContent = operaciones[d.kind] || d.kind;
        detail.innerHTML = '<dl class="mi-facts">' + [["Referencia",d.reference],["Folio",d.id],[d.kind==="traslado"?"Origen del traslado":"Zona de inventario",d.kind==="traslado"?MesaNav.transferZone(d.location):MesaNav.stockZone(d.location)],["Fecha y hora",cuando(d.at)],["Operador",d.operator],["Motivo",d.reason],["Proveedor",d.proveedor],["Pedido",d.pedido],["Lote",d.referencia_lote || d.lote]].filter(([,v]) => v != null).map(([k,v]) => pair(k,v)).join("") + '</dl>' +
          dataTable(d.kind === "traslado" ? ["Artículo","Salida","Destino","Entrada"] : d.kind === "conteo" ? ["Artículo","Saldo anterior","Contadas","Diferencia"] : ["Artículo","Variación"], d.movimientos.map(m => {
            const count=d.kind==="conteo" ? "<td>"+(m.expected==null?"—":n(m.expected))+"</td><td>"+(m.counted==null?"—":n(m.counted))+"</td>" : "";
            return '<tr><th scope="row">'+esc(m.title)+'</th>'+count+'<td>'+signed(m.delta)+'</td>'+(d.kind==="traslado"?'<td>'+esc(MesaNav.transferZone(m.destino))+'</td><td>'+signed(m.entrada)+'</td>':"")+'</tr>';
          }));
        MesaImportarInventario.original(ctx,detail,d.importacion_proveedor);
        if(["devolucion_proveedor","consignacion_devolucion"].includes(d.kind))MesaComprobanteDevolucion.mount(detail,ctx,d.id);
        if(d.pedido_proveedor || d.lote){
          const link=document.createElement("a");link.className="mesa-button";
          link.href=d.pedido_proveedor?"/app/pedidos-proveedor?"+new URLSearchParams({id:d.pedido_proveedor}):"/app/consignaciones?"+new URLSearchParams({vista:"lotes",lote:d.lote});
          link.textContent=d.pedido_proveedor?"Abrir pedido de proveedor":"Abrir lote de consignación";detail.append(link);
        }
        for (const [kind,ref,label] of [["pedido",d.pedido,"Ver pedido de compra"]]) {
          if (!ref) continue;
          const button = document.createElement("button");
          button.type = "button"; button.className = "mi-link"; button.textContent = label;
          button.onclick = () => showRelated(kind, ref, () => showSource(key, offset), "Volver al movimiento");
          detail.append(button);
        }
        if(d.kind==="recepcion" && ["almacen","gerencia"].includes(ctx.member.role)){
          const button=document.createElement("button"),message=document.createElement("p");
          button.className="mesa-button";button.dataset.receiptLabels=d.id;button.textContent="Imprimir etiquetas de la recepción";button.type="button";
          message.setAttribute("role","status");
          button.onclick=()=>stockLabels.batch(d.id,api,money,{autoPrint:true}).catch(err=>{message.textContent=err.message;});
          detail.append(button,message);
        }
        detailBack(); detailNav(detail,d.siguiente, offset, page => showSource(key, page));
        find("back").focus({preventScroll:true});
      } catch (err) { if (alive() && journal === stamp && dialog.open) { errorMessage(detail, err, () => showSource(key, offset)); detailBack(); } }
    }
    function accessibleSource(m) {
      return m.movimiento_documentado || ((ctx.member.role === "gerencia" || (ctx.member.role === "contabilidad" && m.source_kind==="devolucion_cliente")) && ["venta", "devolucion_cliente"].includes(m.source_kind));
    }
    if(canStock)find("label").onclick = async () => {
        const labelStatus = find("label-status");
        labelStatus.textContent = "";
        try {
          await stockLabels.preview(book, async selected => {
            if (!alive()) throw Error("Vuelve a abrir la etiqueta desde Inventario.");
            const current = await freshBook(selected);
            if (!alive()) throw Error("Vuelve a abrir la etiqueta desde Inventario.");
            return current;
          }, value => value == null ? "Precio por verificar" : money(value));
        } catch (err) { if (alive()) labelStatus.textContent = err.message; }
      };
    async function showBook(offset=0) {
      const stamp=++historyVersion;
      const history = find("journal");
      try {
        const d = await api("/informes/fuentes/articulo?" + new URLSearchParams({id:book.id, offset:String(offset)}));
        if (!alive() || historyVersion !== stamp) return;
        history.innerHTML = '<p>Saldo de apertura · ' + (d.saldo_apertura == null ? 'Sin registrar' : n(d.saldo_apertura)) + '</p>' +
          (d.movimientos.length ? dataTable(["Movimiento","Unidades","Folio de origen"], d.movimientos.map((m,i) =>
            '<tr><th scope="row">' + esc(operaciones[m.source_kind] || m.source_kind) + '<small>' + esc(cuando(m.at)) + ' · ' + esc(m.operator) + '</small></th><td>' + signed(m.delta) + '</td><td class="mi-code">' +
            (accessibleSource(m) ? '<button type="button" class="mi-link" data-doc="' + i + '">' + esc(m.source_id) + '</button>' : esc(m.source_id)) + '</td></tr>')) : '<p>Sin movimientos registrados.</p>');
        for (const el of history.querySelectorAll("[data-doc]")) el.onclick = () => {
          const move = d.movimientos[Number(el.dataset.doc)];
          if (move.movimiento_documentado) {dialog.showModal();showSource(move.movimiento_documentado);}
          else {dialog.showModal();showRelated(move.source_kind, move.source_id, () => dialog.close(), "Volver al artículo");}
        };
        detailNav(history,d.siguiente, offset, showBook);
      } catch (err) {
        if (!alive() || historyVersion !== stamp) return;
        if (err.message === "Artículo no disponible en esta ubicación") history.textContent = "Este título no tiene existencias ni movimientos registrados en el inventario.";
        else errorMessage(history, err, () => showBook(offset));
      }
    }
    const freshBook=(item=book)=>api("/catalogo/producto?"+new URLSearchParams({id:item.id}));
    function showMovement() {
      find("saved").hidden = true;
      const stamp = ++journal;
      const isCurrent = () => alive() && journal === stamp && dialog.open;
      find("detail-title").textContent = "Registrar movimiento";
      detail.innerHTML = '<p class="mi-move-book"><strong>' + esc(book.title) + '</strong><small>' + esc(book.code) + '</small></p>' +
        '<form data-inv="move-form" class="mi-move"><fieldset><label>Movimiento<select name="kind">' +
        [["recepcion","Recepción de ejemplares"],["conteo","Conteo físico"],["devolucion_proveedor","Devolución a proveedor"],...(ctx.member.role === "gerencia" ? [["ajuste","Ajuste de inventario"]] : [])].map(([v,t]) => '<option value="' + v + '">' + t + '</option>').join("") +
        '</select></label><label data-inv="move-dest" hidden>Zona de destino<select name="destination"></select></label><label><span data-inv="move-label">Unidades recibidas</span><input name="units" type="number" step="1" required></label>' +
        '<div class="mi-preview" aria-live="polite"><span data-inv="move-base"></span><strong data-inv="move-preview"></strong></div>' +
        '<label>Referencia del documento<input name="reference" maxlength="240" required></label><label>Motivo<textarea name="reason" rows="2" maxlength="240" required></textarea></label></fieldset>' +
        '<p data-inv="move-status" role="status"></p><button data-inv="move-refresh" type="button" class="mi-link" hidden>Volver a contar</button>' +
        '<div class="mi-actions"><button class="mesa-button primary" type="submit" data-inv="move-save">Guardar movimiento</button><button class="mesa-button" type="button" data-inv="move-cancel">Volver al artículo</button></div></form>';
      const form = find("move-form"), {kind, units, reference, reason, destination} = form.elements;
      let expected = Number(book.physical_quantity), countRevision = null, countRequest = 0;
      const feedback = find("move-status"), submit = find("move-save"), update = find("move-refresh");
      const rules = {
        recepcion:["Unidades recibidas",1,9999], conteo:["Ejemplares contados",0,999999999],
        traslado:["Unidades a trasladar",1,9999], devolucion_proveedor:["Unidades a devolver",1,9999],
        ajuste:["Variación en unidades (positiva o negativa)",-9999,9999]
      };
      function preview() {
        const current = kind.value;
        const awaitingCount = current === "conteo" && countRevision === null;
        units.disabled = awaitingCount;
        find("move-base").textContent = awaitingCount ? "" : "Saldo en tienda · " + num(expected);
        const qty = units.valueAsNumber, valid = Number.isInteger(qty) && qty >= rules[current][1] && qty <= rules[current][2];
        const next = current === "conteo" ? qty : expected + (["traslado","devolucion_proveedor"].includes(current) ? -qty : qty);
        find("move-preview").textContent = valid ? "Saldo previsto · " + num(next) : "";
        submit.disabled = saving || awaitingCount || (current === "traslado" && !destination.value);
      }
      function updateKind() {
        const [label,min,max] = rules[kind.value];
        find("move-label").textContent = label; units.min = min; units.max = max;
        find("move-dest").hidden = kind.value !== "traslado"; destination.required = kind.value === "traslado";
        preview();
      }
      async function loadDestinations() {
        kind.setAttribute("aria-busy","true");
        try {
          let offset = 0, rows;
          const choices = [];
          do {
            rows = await api("/ubicaciones?offset=" + offset);
            if (!isCurrent()) return;
            choices.push(...rows.filter(r => r.name !== ctx.member.location)); offset += rows.length;
          } while (rows.length === 50);
          if (!choices.length) return;
          kind.add(new Option("Traslado de inventario", "traslado"));
          destination.add(new Option("Seleccione una zona", ""));
          for (const r of choices) destination.add(new Option(MesaNav.transferZone(r.name), r.name));
        } catch (err) {
          if(!isCurrent())return;
          const retry=document.createElement("button");
          retry.type="button";retry.className="mi-link";retry.textContent="Volver a consultar destinos de traslado";
          retry.onclick=()=>{retry.remove();loadDestinations();};
          detail.append(retry);
        }finally{if(isCurrent())kind.setAttribute("aria-busy","false");}
      }
      async function startCount() {
        const request = ++countRequest;
        countRevision = null; units.value = ""; update.hidden = true;
        feedback.textContent = "Consultando saldo…"; preview();
        const active = () => request === countRequest && isCurrent() && kind.value === "conteo";
        try {
          const current = await api("/catalogo/producto?" + new URLSearchParams({id:book.id, conteo:"1"}));
          if (!active()) return;
          if (!Number.isSafeInteger(current.revision_movimientos) || current.revision_movimientos < 0 || !Number.isSafeInteger(current.physical_quantity)) {
            throw Error("No se pudo consultar el saldo para el conteo.");
          }
          book = current; expected = current.physical_quantity; countRevision = current.revision_movimientos;
          feedback.textContent = ""; preview(); units.focus();
        } catch (err) {
          if (active()) { feedback.textContent = err.message; update.hidden = false; }
        }
      }
      kind.onchange = () => {
        ++countRequest; countRevision = null; update.hidden = true; feedback.textContent = ""; units.value = ""; updateKind();
        if (kind.value === "conteo") startCount();
      };
      units.oninput = preview; destination.onchange = preview;
      find("move-cancel").onclick = () => dialog.close();
      update.onclick = startCount;
      form.onsubmit = async event => {
        event.preventDefault();
        if (saving || (kind.value === "conteo" && countRevision === null) || !form.reportValidity()) return;
        const type = kind.value, line = {book:book.id};
        if (type === "ajuste") line.delta = units.valueAsNumber; else line.quantity = units.valueAsNumber;
        if (type === "conteo") { line.expected = expected; line.revision_movimientos = countRevision; }
        const body = {kind:type, reference:reference.value.trim(), reason:reason.value.trim(), lines:[line]};
        if (!body.reason || !body.reference) { feedback.textContent = "Indica la referencia y el motivo."; return; }
        if (type === "traslado") body.destination = destination.value;
        const action = find("move-cancel"), fieldset = form.querySelector("fieldset");
        saving = true; submit.disabled = true; fieldset.disabled = true; action.disabled = true; find("close").disabled = true;
        feedback.textContent = "Guardando movimiento…";
        let saved;
        try {
          saved = await ctx.write("inventario/documentos", body);
        } catch (err) {
          if (isCurrent()) {
            feedback.textContent = err.message;
            if (type === "conteo" && (err.countChanges || /saldo modificado/i.test(err.message))) {
              countRevision = null; units.value = ""; update.hidden = false;
              feedback.textContent = "Hubo movimientos desde que empezaste. Vuelve a contar este artículo.";
            }
          }
        } finally {
          saving = false;
          if (isCurrent()) { find("close").disabled = false; fieldset.disabled = false; action.disabled = false; preview(); }
        }
        if (!saved || !isCurrent()) return;
        const receipt = find("saved");
        receipt.hidden = false; receipt.textContent = "Movimiento guardado · " + saved.referencia + " · Folio " + saved.id + " ";
        if(type==="devolucion_proveedor")MesaComprobanteDevolucion.mount(receipt,ctx,saved.id);
        if(type==="recepcion"){
          const print=document.createElement("button"),message=document.createElement("span");
          print.type="button";print.className="mi-link";print.textContent="Imprimir etiquetas";
          print.onclick=()=>stockLabels.batch(saved.id,api,money,{autoPrint:true}).catch(err=>{message.textContent=err.message;});
          receipt.append(" · ",print,message);
        }
        // The write is already committed. Keep confirmation separate from any failed read-back.
        dialog.close();
        try {
          const updated=await freshBook();
          if(alive()){book=updated;onStock(updated);}
        } catch (err) { if(alive())receipt.append(" · No se pudo actualizar el saldo. Recarga la ficha."); }
        if(alive())showBook(0);
      };
      updateKind(); kind.focus();loadDestinations();
    }
    const openMovement=()=>{dialog.showModal();showMovement();};
    if(canStock)find("book-op").onclick=openMovement;
    showBook();
    if(canStock && ctx.params.get("accion")==="movimiento"){
      const url=new URL(location.href);url.searchParams.delete("accion");history.replaceState(history.state,"",url);
      openMovement();
    }
    return key=>{dialog.showModal();showSource(key);};
  }
  return {mount};
})();
