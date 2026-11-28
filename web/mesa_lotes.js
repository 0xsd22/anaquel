"use strict";

window.MesaLotes = (() => {
  const stockRole = role => ["almacen", "gerencia"].includes(role);
  const settleRole = role => ["contabilidad", "gerencia"].includes(role);
  const events = {recepcion:"Recepción", devolucion_proveedor:"Devolución al proveedor", venta:"Venta",
    devolucion_cliente:"Devolución del cliente", liquidacion:"Liquidación"};
  const clock = new Intl.DateTimeFormat("es-MX", {dateStyle:"medium", timeStyle:"short", timeZone:"America/Mexico_City"});
  function createElement(tag, text, className) {
    const node = document.createElement(tag);
    if (text != null) node.textContent = text;
    if (className) node.className = className;
    return node;
  }
  function button(label, run, className = "mo-btn") {
    const control = createElement("button", label, className);
    control.type = "button"; control.onclick = run;
    return control;
  }
  function field(form, name, label, attrs = {}) {
    const container = createElement("label", label, "mo-field"), input = createElement("input");
    input.name = name;
    Object.assign(input, attrs);
    container.append(input); form.append(container);
    return input;
  }
  function cents(value) {
    const match = /^(\d{1,7})(?:[.,](\d{1,2}))?$/.exec(value.trim());
    return match ? Number(match[1]) * 100 + Number((match[2] || "").padEnd(2, "0")) : null;
  }
  function workspace(ctx, lotId, onChange) {
    const {member, api, money, num} = ctx;
    const copies = value => num(value) + (value === 1 ? " ejemplar" : " ejemplares");
    if (!stockRole(member.role) && !settleRole(member.role)) return;
    if (!lotId && !stockRole(member.role)) return;
    const dialog = createElement("dialog", null, "mo-dialog mesa-operaciones");
    dialog.dataset.lotes = "";
    dialog.setAttribute("aria-labelledby","ml-heading");
    const header = createElement("header", null, "mo-head"), heading = createElement("h2");
    heading.id = "ml-heading";
    const close = button("Cerrar", () => dialog.close());
    header.append(heading, close);
    const receipt = createElement("p", null, "mo-note"); receipt.hidden = true; receipt.setAttribute("role", "status");
    const content = createElement("div");
    dialog.append(header, receipt, content);
    ctx.root.append(dialog); dialog.showModal();
    let busy = false, dirty = false, version = 0;
    const active = stamp => dialog.open && dialog.isConnected && ctx.active() && stamp === version;
    dialog.oncancel = e => { if (busy) e.preventDefault(); };
    dialog.onclose = () => {
      version++; dialog.remove();
      if (dirty && ctx.active()) onChange?.();
    };
    function notice(message) {
      receipt.hidden = false; receipt.textContent = message;
    }
    function status() {
      const e = createElement("p", null, "mo-note");
      e.setAttribute("role", "status"); return e;
    }
    async function save(path, body, form, info, success) {
      if (busy || !form.reportValidity()) return;
      const stamp = version, controls = form.querySelectorAll("button,input");
      const previous = Array.from(controls, e => e.disabled);
      busy = close.disabled = true; for (const e of controls) e.disabled = true;
      info.textContent = "Guardando…";
      try {
        const result = await ctx.write(path, body);
        if (!active(stamp)) return;
        dirty = true;
        success(result);
      } catch (err) {
        if (active(stamp)) info.textContent = err.message;
      } finally {
        busy = close.disabled = false;
        if (active(stamp)) controls.forEach((e,i) => { e.disabled = previous[i]; });
      }
    }
    function receive() {
      const stamp = ++version;
      heading.textContent = "Recibir lote en consignación";
      const pick = createElement("section"), search = createElement("form", null, "mo-hold-form");
      const q = field(search, "q", "Título, autor, ISBN o código", {type:"search", required:true, autoComplete:"off"});
      const submit = createElement("button", "Buscar título", "mo-btn"); submit.type = "submit";
      search.append(submit);
      const results = createElement("div"), feedback = status();
      pick.append(search, feedback, results);
      const form = createElement("form", null, "mo-hold-form"); form.hidden = true;
      const selected = createElement("h3");
      const change = button("Cambiar título", () => {
        form.hidden = true; pick.hidden = false; q.focus();
      });
      form.append(selected, change);
      const supplier = field(form, "supplier", "Proveedor", {required:true, maxLength:240});
      const ref = field(form, "reference", "Referencia de la remisión", {required:true, maxLength:240});
      const qty = field(form, "quantity", "Ejemplares recibidos", {type:"number", min:"1", max:"9999", step:"1", required:true});
      const due = field(form, "unit_due", "Importe a liquidar por ejemplar vendido (MXN)", {inputMode:"decimal", required:true, placeholder:"0.00"});
      const info = status(), saveButton = createElement("button", "Registrar recepción", "mo-primary"); saveButton.type = "submit";
      form.append(info, saveButton); content.replaceChildren(pick, form);
      let book, request = 0;
      function choose(item) {
        book=item; selected.textContent=item.title+" · "+item.code;
        pick.hidden=true; form.hidden=false; supplier.focus();
      }
      MesaAutocompletarProducto.mount(q,{activo:()=>active(stamp),
        buscar:(term,signal)=>api("/catalogo/sugerencias?"+new URLSearchParams({q:term}),{signal}),elegir:choose});
      async function searchBooks(term, offset) {
        const current = ++request; feedback.textContent = "Buscando títulos…"; results.replaceChildren();
        try {
          const rows = await api("/catalogo?" + new URLSearchParams({q:term, offset:String(offset)}));
          if (!active(stamp) || current !== request) return;
          feedback.textContent = rows.length ? "Resultados " + num(offset + 1) + "–" + num(offset + rows.length) : "Sin títulos en esta página.";
          for (const item of rows) {
            const line = createElement("div", null, "mo-match"), text = createElement("span"), label = createElement("strong", item.title);
            text.append(label, document.createTextNode(" · " + item.code));
            const select = button("Seleccionar", () => choose(item));
            select.setAttribute("aria-label", "Seleccionar " + item.title); line.append(text, select); results.append(line);
          }
          const pages = createElement("nav", null, "mo-pages");
          if (offset) pages.append(button("Anterior", () => searchBooks(term, offset - 50)));
          if (rows.length === 50) pages.append(button("Siguiente", () => searchBooks(term, offset + 50)));
          if (pages.childElementCount) results.append(pages);
        } catch (err) {
          if (active(stamp) && current === request) feedback.textContent = err.message;
        }
      }
      q.oninput = () => { request++; results.replaceChildren(); feedback.textContent = ""; };
      search.onsubmit = e => { e.preventDefault(); if (q.value.trim()) searchBooks(q.value.trim(), 0); };
      form.onsubmit = e => {
        e.preventDefault();
        const unit = cents(due.value);
        if (!book || !supplier.value.trim() || !ref.value.trim() || unit == null) {
          info.textContent = "Revisa el proveedor, la remisión y el importe en pesos con hasta dos decimales."; return;
        }
        save("consignaciones/recibir", {book:book.id, supplier:supplier.value.trim(), reference:ref.value.trim(), quantity:qty.valueAsNumber, unit_due:unit}, form, info,
          lot => { lotId = lot.id; notice("Recepción registrada · " + lot.reference); showLot(lot); });
      };
      q.focus();
    }
    function facts(host, pairs) {
      const list = createElement("dl");
      for (const [label,value] of pairs) list.append(createElement("dt", label), createElement("dd", value));
      host.append(list);
    }
    function actionForm(host, lot, settle, refresh) {
      const credit = settle && lot.pending_units < 0;
      const limit = Math.min(9999, settle ? Math.abs(lot.pending_units) : lot.on_hand);
      const title = settle ? credit ? "Registrar crédito" : "Liquidar ventas" : "Devolver ejemplares al proveedor";
      const form = createElement("form", null, "mo-hold-form");
      form.dataset.lotAction = settle ? "liquidar" : "devolver";
      const qty = field(form, "quantity", "Ejemplares" + (settle ? " por " + (credit ? "acreditar" : "liquidar") : " a devolver"), {type:"number", min:"1", max:String(limit), step:"1", required:true});
      const ref = field(form, "reference", credit ? "Referencia de la nota de crédito" : settle ? "Referencia de la liquidación" : "Referencia de devolución", {required:true, maxLength:240});
      const summary = status(), message = status();
      function preview() {
        const valid = Number.isInteger(qty.valueAsNumber) && qty.valueAsNumber > 0 && qty.valueAsNumber <= limit;
        summary.textContent = valid ? settle ? "Importe " + (credit ? "a favor · " : "a liquidar · ") + money(qty.valueAsNumber * lot.unit_due)
          : "Saldo del lote · " + copies(lot.on_hand - qty.valueAsNumber) : "Máximo " + copies(limit) + ".";
      }
      qty.oninput = preview; preview();
      const submit = createElement("button", title, "mo-primary"); submit.type = "submit";
      const cancel = button("Cancelar", refresh);
      form.append(summary, submit, cancel, message);
      host.replaceChildren(form); qty.focus();
      form.onsubmit = e => {
        e.preventDefault();
        if (!ref.value.trim()) { message.textContent = "Indica la referencia del documento."; return; }
        const quantity = qty.valueAsNumber * (credit ? -1 : 1);
        save("consignaciones/" + (settle ? "liquidar" : "devolver"), {lot:lot.id, quantity, reference:ref.value.trim()}, form, message,
          updated => {
            const what = settle ? (credit ? "Crédito registrado" : "Liquidación registrada") + " · " + money(updated.settlement_cents) : "Devolución registrada";
            notice(what + " · " + ref.value.trim() + " · Folio " + updated.document);
            if(!settle)MesaComprobanteDevolucion.mount(receipt,ctx,updated.document);
            showLot(updated);
          });
      };
    }
    async function showLot(known) {
      const stamp = ++version;
      heading.textContent = "Lote en consignación";
      content.textContent = "Consultando lote…";
      try {
        const path = "/consignaciones/" + encodeURIComponent(lotId);
        const lot = known || await api(path);
        if (!active(stamp)) return;
        const description = createElement("section"); description.append(createElement("h3", lot.title));
        const pending = lot.pending_units < 0 ? "Crédito a favor" : "Pendiente de liquidar";
        facts(description, [["Proveedor",lot.supplier],["Remisión",lot.reference],["Folio de lote",lot.id],...(MesaNav.stockZone(lot.location)?[["Zona de inventario",lot.location]]:[]),
          ["Código",lot.code],["Recepción",clock.format(new Date(lot.received_at))],["Ejemplares recibidos",num(lot.received)],["En tienda",num(lot.on_hand)],
          ["Ventas netas",num(lot.net_sold)],["Unidades liquidadas",num(lot.settled)],["Importe por ejemplar",money(lot.unit_due)],
          [pending,copies(Math.abs(lot.pending_units)) + " · " + money(Math.abs(lot.pending_cents))]]);
        const actions = createElement("div", null, "mo-filter");
        const action = settle => actionForm(actions, lot, settle, () => showLot());
        if (stockRole(member.role) && lot.on_hand > 0) actions.append(button("Devolver al proveedor", () => action(false)));
        if (settleRole(member.role) && lot.pending_units) actions.append(button(lot.pending_units < 0 ? "Registrar crédito" : "Liquidar ventas", () => action(true), "mo-primary"));
        const ledger = createElement("section");
        const rowsHost = createElement("div"); ledger.append(createElement("h3", "Historial del lote"), rowsHost);
        let request = 0, order = {key:"at",dir:"desc"};
        async function readEvents(offset) {
          const current = ++request; rowsHost.textContent = "Consultando movimientos…";
          try {
            const rows = await api(path + "/movimientos?" + new URLSearchParams({offset,...MesaOrden.params(order)}));
            if (!active(stamp) || request !== current) return;
            rowsHost.replaceChildren();
            if (!rows.length) rowsHost.append(createElement("p", offset ? "Fin del historial." : "Sin movimientos registrados."));
            else {
              const table = createElement("table", null, "mesa-table"), th = table.createTHead().insertRow();
              const labels=["Movimiento","Fecha","Ejemplares","Referencia"];
              for (const label of labels) { const cell=createElement("th",label);cell.scope="col";th.append(cell); }
              MesaOrden.headers(table,["kind",{key:"at",first:"desc"},{key:"quantity",first:"desc"},"reference"],order,(key,dir)=>{
                order={key,dir};return readEvents(0);
              });
              const body = table.createTBody();
              for (const item of rows) {
                const row = body.insertRow(), first = row.insertCell();
                first.append(createElement("strong", item.kind === "liquidacion" && item.quantity < 0 ? "Crédito" : events[item.kind] || item.kind),
                  createElement("div", item.operator));
                row.insertCell().textContent=clock.format(new Date(item.at));
                row.insertCell().textContent = num(item.quantity);
                const refCell = row.insertCell(); refCell.textContent = item.reference;
                if (item.source && item.source !== item.reference) {
                  refCell.append(document.createElement("br"), createElement("small", "Folio " + item.source));
                }
                if(item.kind==="devolucion_proveedor")MesaComprobanteDevolucion.mount(refCell,ctx,item.source);
                [...row.cells].forEach((cell,index)=>{cell.dataset.label=labels[index];});
              }
              const scroll = createElement("div", null, "mo-gridtable"); scroll.setAttribute("role", "region"); scroll.setAttribute("aria-label", "Historial del lote");
              scroll.append(table); window.MesaOperaciones.fitTable(scroll,table); rowsHost.append(scroll);
            }
            if (offset || rows.length === 50) {
              const nav = createElement("nav", null, "mo-pages"); nav.setAttribute("aria-label","Páginas del historial");
              if (offset) nav.append(button("Anterior", () => readEvents(offset - 50)));
              if (rows.length === 50) nav.append(button("Siguiente", () => readEvents(offset + 50)));
              rowsHost.append(nav);
            }
          } catch (err) {
            if (active(stamp) && request === current) { rowsHost.textContent = err.message; rowsHost.append(button("Volver a consultar", () => readEvents(offset))); }
          }
        }
        content.replaceChildren(description, actions, ledger); readEvents(0);
      } catch (err) {
        if (active(stamp)) { content.textContent = err.message; content.append(button("Volver a consultar", () => showLot())); }
      }
    }
    if (lotId) showLot(); else receive();
  }
  return {crear:(ctx,onChange) => workspace(ctx, null, onChange), abrir:(ctx,id,onChange) => workspace(ctx, id, onChange)};
})();
