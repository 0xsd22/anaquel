"use strict";

window.MesaCotejoTerminal = (() => {
  const maxBytes = 2 * 1024 * 1024;
  const fields = ["folio", "tipo", "importe"];
  const maxRows = 10000;
  const severity = ["duplicado", "sin_folio", "importe", "solo_terminal", "solo_anaquel", "coincide"];

  function validReference(value) {
    return typeof value === "string" && value.length >= 1 && value.length <= 64 &&
      /^[\p{L}0-9 ./#:_-]+$/u.test(value) && /[\p{L}0-9]/u.test(value) &&
      value === value.trim() && !/[0-9]{13}/.test(value.replace(/[ ./#:_-]/g, ""));
  }

  function splitLine(line, delimiter, number) {
    // Each voucher is one physical line; double quotes follow the CSV escaping rule.
    const result = [];
    let index = 0;
    for (;;) {
      let value = "";
      if (line[index] === '"') {
        index++;
        for (;;) {
          const quote = line.indexOf('"', index);
          if (quote < 0) throw new Error("Comillas sin cerrar en la línea " + number + ".");
          value += line.slice(index, quote);
          index = quote + 1;
          if (line[index] !== '"') break;
          value += '"';
          index++;
        }
      } else {
        const start = index;
        while (index < line.length && line[index] !== delimiter && line[index] !== '"') index++;
        value = line.slice(start, index);
      }
      result.push(value);
      if (index === line.length) return result;
      if (line[index] !== delimiter || result.length >= fields.length) {
        throw new Error("Revisa las tres columnas de la línea " + number + ".");
      }
      index++;
    }
  }

  function leer(text) {
    if (typeof text !== "string" || text.length > maxBytes || new TextEncoder().encode(text).length > maxBytes) {
      throw new Error("El archivo supera 2 MiB.");
    }
    const lines = text.replace(/^\uFEFF/, "").split(/\r\n|\n|\r/);
    const header = lines[0];
    const delimiter = [",", ";", "\t"].find(c => header.includes(c));
    if (!delimiter) throw new Error("Incluye el encabezado folio,tipo,importe.");
    const names = splitLine(header, delimiter, 1).map(v => v.trim().toLowerCase());
    if (names.length !== fields.length || !fields.every(name => names.includes(name))) {
      throw new Error("El encabezado debe contener sólo folio, tipo e importe.");
    }
    const [referenceIndex, typeIndex, amountIndex] = fields.map(name => names.indexOf(name));
    const rows = [];
    for (let i = 1; i < lines.length; i++) {
      if (!lines[i].trim()) continue;
      if (rows.length === maxRows) throw new Error("El máximo por lote es de 10 000 operaciones.");
      const n = i + 1;
      const cells = splitLine(lines[i], delimiter, n);
      if (cells.length !== fields.length) throw new Error("Se requieren tres columnas en la línea " + n + ".");
      const folio = cells[referenceIndex];
      const tipo = cells[typeIndex].trim().toLowerCase();
      const amount = cells[amountIndex].trim();
      if (!validReference(folio)) throw new Error("Revisa el folio de la línea " + n + ". Usa la referencia del voucher, sin números de tarjeta.");
      if (tipo !== "cobro" && tipo !== "devolucion") throw new Error("Indica cobro o devolucion en la línea " + n + ".");
      const parts = /^(\d{1,7})(?:\.(\d{1,2}))?$/.exec(amount);
      if (!parts) throw new Error("Revisa el importe en pesos de la línea " + n + ". Usa punto decimal y hasta dos decimales.");
      const centavos = Number(parts[1]) * 100 + Number((parts[2] || "").padEnd(2, "0"));
      if (centavos <= 0) throw new Error("El importe debe ser positivo en la línea " + n + ".");
      rows.push({folio, tipo, centavos, linea:n});
    }
    return rows;
  }

  function comparar(terminalRows, journalRows, summary) {
    const totals = () => ({cobros:0, devoluciones:0, neto:0});
    const terminal = totals(), anaquel = totals();
    const vouchers = new Map(), missing = [], documents = new Set();
    function record(side, folio, tipo, amount, document, line) {
      const sum = side === "terminal" ? terminal : anaquel;
      sum[tipo === "cobro" ? "cobros" : "devoluciones"] += Math.abs(amount);
      sum.neto += amount;
      const key = tipo + "|" + folio;
      let row = folio ? vouchers.get(key) : null;
      if (!row) {
        row = {folio, tipo, terminal:null, anaquel:null, documentos:[], partidas_terminal:[], partidas_anaquel:[], operaciones_terminal:0, operaciones_anaquel:0};
        if (folio) vouchers.set(key, row);
        else missing.push(row);
      }
      row[side] = (row[side] || 0) + amount;
      row["operaciones_" + side]++;
      if (side === "terminal") {
        row.partidas_terminal.push({linea:line, centavos:amount});
      } else {
        row.documentos.push(document);
        row.partidas_anaquel.push({folio:document, centavos:amount});
      }
    }
    for (const [index, r] of terminalRows.entries()) {
      if (!validReference(r.folio) || !["cobro","devolucion"].includes(r.tipo) || !Number.isSafeInteger(r.centavos) || r.centavos <= 0) {
        throw new Error("Operación de terminal inválida.");
      }
      record("terminal", r.folio, r.tipo, r.tipo === "cobro" ? r.centavos : -r.centavos, null, r.linea ?? index + 2);
    }
    for (const r of journalRows) {
      if (r.tarjeta === 0) continue;
      if (!Number.isSafeInteger(r.tarjeta) || !r.folio || documents.has(r.folio) ||
          !(r.tipo === "venta" && r.tarjeta > 0 || r.tipo === "devolucion" && r.tarjeta < 0)) {
        throw new Error("No se pudo verificar el diario completo del turno.");
      }
      documents.add(r.folio);
      const folio = r.referencia_terminal || null;
      if (folio && !validReference(folio)) throw new Error("El diario contiene una referencia de terminal inválida.");
      record("anaquel", folio, r.tipo === "venta" ? "cobro" : "devolucion", r.tarjeta, r.folio);
    }
    const filas = [...vouchers.values(), ...missing];
    for (const r of filas) {
      if (!r.folio) r.estado = "sin_folio";
      else if (r.operaciones_terminal > 1 || r.operaciones_anaquel > 1) r.estado = "duplicado";
      else if (r.anaquel === null) r.estado = "solo_terminal";
      else if (r.terminal === null) r.estado = "solo_anaquel";
      else r.estado = r.anaquel === r.terminal ? "coincide" : "importe";
    }
    filas.sort((a,b) => severity.indexOf(a.estado) - severity.indexOf(b.estado) ||
      String(a.folio || "").localeCompare(String(b.folio || ""), "es") || a.tipo.localeCompare(b.tipo));
    const coincidencias = filas.filter(r => r.estado === "coincide").length;
    const report = {terminal, anaquel, diferencia:terminal.neto-anaquel.neto, coincidencias, incidencias:filas.length-coincidencias, filas};
    if (summary) report.control = controlar(report, summary);
    return report;
  }

  function controlar(report, summary) {
    const {turno, pagos, devoluciones, terminal:lote} = summary;
    const fail = () => { throw new Error("El diario y los importes del cierre no concuerdan. Vuelve a consultar el arqueo."); };
    const cents = n => { if (!Number.isSafeInteger(n)) fail(); return n; };
    if (!turno?.closed || !pagos || !devoluciones) fail();
    const esperado = cents(summary.esperado), contado = cents(turno.counted);
    if (esperado !== cents(turno.opening) + cents(pagos.efectivo ?? 0) - cents(devoluciones.efectivo ?? 0) + cents(summary.movimientos_efectivo) ||
        contado - esperado !== cents(summary.diferencia) || report.anaquel.cobros !== cents(pagos.tarjeta ?? 0) ||
        report.anaquel.devoluciones !== cents(devoluciones.tarjeta ?? 0)) fail();
    const csv = report.terminal.neto, anaquel = report.anaquel.neto;
    const reportado = lote == null ? null : cents(lote.reportado);
    if (lote && (anaquel !== cents(lote.esperado) || reportado - anaquel !== cents(lote.diferencia))) fail();
    const caja = {esperado, contado, diferencia:cents(contado-esperado)};
    const tarjeta = {csv, anaquel, reportado, referencia_lote:lote?.referencia ?? null,
      csv_menos_anaquel:cents(csv-anaquel), csv_menos_reportado:lote ? cents(csv-reportado) : null,
      reportado_menos_anaquel:lote ? cents(reportado-anaquel) : null};
    const casos = Object.fromEntries(severity.map(key => [key, 0]));
    for (const row of report.filas) casos[row.estado]++;
    const diferencias = report.incidencias > 0 || caja.diferencia !== 0 || csv !== anaquel ||
      (reportado !== null && reportado !== anaquel);
    return {estado:diferencias ? "con_diferencias" : reportado === null ? "sin_corte" : "cuadrado", caja, tarjeta, casos};
  }

  function csvCompleto(report, summary) {
    const {estado, tarjeta, caja} = report.control;
    const header = ["turno","estado_cotejo","estado_caso","tipo","folio_terminal","fuente","linea_csv","documento_anaquel","importe_centavos",
      "caja_esperado_centavos","caja_contado_centavos","caja_diferencia_centavos","tarjeta_csv_centavos","tarjeta_anaquel_centavos",
      "tarjeta_reportado_centavos","csv_menos_anaquel_centavos","csv_menos_reportado_centavos","reportado_menos_anaquel_centavos",
      "referencia_lote","coincidencias","incidencias"];
    const shift = [summary.turno.id, estado];
    const totals = [caja.esperado, caja.contado, caja.diferencia, tarjeta.csv, tarjeta.anaquel, tarjeta.reportado,
      tarjeta.csv_menos_anaquel, tarjeta.csv_menos_reportado, tarjeta.reportado_menos_anaquel,
      tarjeta.referencia_lote, report.coincidencias, report.incidencias];
    function cell(value) {
      if (value == null) return "";
      if (typeof value === "number") return String(value);
      const safe = /^\s*[=+@-]/u.test(value) ? "'" + value : String(value);
      return '"' + safe.replace(/"/g, '""') + '"';
    }
    const lines = [header.join(",")];
    function add(detail) { lines.push([...shift, ...detail, ...totals].map(cell).join(",")); }
    for (const row of report.filas) {
      const group = [row.estado, row.tipo, row.folio];
      for (const part of row.partidas_terminal) add([...group, "terminal", part.linea, null, part.centavos]);
      for (const part of row.partidas_anaquel) add([...group, "anaquel", null, part.folio, part.centavos]);
    }
    if (!report.filas.length) add([null, null, null, "resumen", null, null, null]);
    return "\uFEFF" + lines.join("\r\n") + "\r\n";
  }

  function descargarCSV(report, summary) {
    const url = URL.createObjectURL(new Blob([csvCompleto(report, summary)], {type:"text/csv;charset=utf-8"}));
    const a = document.createElement("a");
    a.href = url;
    a.download = "anaquel-cotejo-terminal-" + String(summary.turno.id).replace(/[^A-Za-z0-9_-]/g, "_") + ".csv";
    document.body.append(a);
    try { a.click(); } finally { a.remove(); setTimeout(() => URL.revokeObjectURL(url), 1000); }
  }

  return {leer, comparar, csvCompleto, descargarCSV};
})();
