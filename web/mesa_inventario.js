"use strict";

window.MesaInventario = (() => {
  const estados = [
    ["positivo", "Con existencias", "positivos"],
    ["cero", "En cero", "cero"],
    ["negativo", "Saldo negativo", "negativos"]
  ];

  async function render(ctx) {
    if(ctx.params?.get("vista")==="conteo")return window.MesaConteo.render(ctx);
    if(ctx.params?.get("vista")==="devolver")return window.MesaDevolverEscaner.render(ctx);
    if(ctx.params?.get("vista")==="importar")return window.MesaImportarInventario.render(ctx);
    const {root, api, esc, money, num} = ctx;
    const page = document.createElement("section");
    page.className = "mesa-inv";
    root.replaceChildren(page);
    const alive = () => page.isConnected && ctx.active();
    const find = key => page.querySelector('[data-inv="' + key + '"]');
    const n = value => esc(num(value));
    const missingLabel=(count,field)=>n(count)+(count===1?" producto":" productos")+" en existencia sin "+field;
    let pageOffset = 0, listing = 0, overview = 0, searchTimer;
    let selectionKey = null, selectionRevision = 0, chartMetric = "en_existencia", drillFocus = null;
    let exactProduct=ctx.params?.get("articulo")||"";
    const stockHeaders = ["Producto / autor", "Código", "En tienda", "Apartados", "Disponibles", "Editorial", "Distribuidor", "Modalidad"];
    const sortNames = {titulo:"Título", codigo:"Código", fisico:"En tienda", apartado:"Apartados", disponible:"Disponibles", editorial:"Editorial", distribuidor:"Distribuidor",modalidad:"Modalidad"};
    const sort = {key:null, dir:"asc"};
    if (Object.hasOwn(sortNames,ctx.params?.get("ordenar")) && [null,"asc","desc"].includes(ctx.params?.get("direccion"))) {
      sort.key = ctx.params.get("ordenar"); sort.dir = ctx.params.get("direccion") || "asc";
    }
    let picking = false;
    function pager(back, next, label) {
      return '<nav class="mi-pager" aria-label="' + label + '"><button type="button" data-inv="' + back + '">Anterior</button><button type="button" data-inv="' + next + '">Siguiente</button></nav>';
    }
    page.innerHTML = `
      <header class="mi-heading"><div><h1>Inventario</h1></div>
        <div class="mi-actions"><a class="mesa-button" data-inv="count" href="/app/inventario?vista=conteo">Conteo físico</a><a class="mesa-button" data-inv="scan-return" href="/app/inventario?vista=devolver">Devolver por escaneo</a><a class="mesa-button" data-inv="import" href="/app/inventario?vista=importar">Importar PDF o Excel</a><button type="button" class="mesa-button" data-inv="reorder">Preparar reposición</button><button type="button" class="mesa-button primary" data-inv="operations">Registrar movimiento</button></div></header>
      <section class="mi-overview" data-inv="overview" aria-label="Resumen de existencias" aria-live="polite">Consultando existencias…</section>
      <section class="mesa-card mi-catalog" aria-labelledby="mi-catalog-title">
        <header class="mi-list-head"><h2 id="mi-catalog-title">Explorar títulos</h2><button type="button" class="mi-link" data-inv="purchase">Pedidos y entregas</button></header>
        <div data-inv="pick-note" class="mi-pick-note" hidden><strong>Selecciona el título del movimiento.</strong><button type="button" data-inv="stop-pick" class="mi-link">Cancelar selección</button></div>
        <form data-inv="search" class="mi-controls" role="search">
          <div class="mi-query"><label for="mi-product-input">Buscar producto</label><input id="mi-product-input" data-inv="term" type="search" role="combobox" aria-autocomplete="list" aria-controls="mi-product-options" aria-expanded="false" autocomplete="off" placeholder="Título, autor, ISBN o código">
            <div id="mi-product-options" role="listbox" aria-label="Productos sugeridos" hidden></div></div>
          <label>Buscar en<select data-inv="scope"><option value="local">Con ficha de inventario</option><option value="catalogo">Catálogo completo</option></select></label>
          <label>Existencias<select data-inv="state"><option value="">Todos los saldos</option>
            ${estados.map(([value,label]) => '<option value="' + value + '">' + label + '</option>').join("")}
            <option value="ultimo">Último ejemplar</option><option value="apartado">Con apartados</option></select></label>
          <button type="submit" class="mesa-button">Buscar</button>
        </form>
        <div data-inv="book-filters"></div>
        <section data-inv="selection" class="mi-selection" aria-label="Totales de los títulos que coinciden" aria-live="polite"></section>
        <section data-inv="commercial" class="mi-commercial" aria-label="Unidades por área de negocio" hidden></section>
        <div class="mi-list-status"><span data-inv="status" role="status"></span><div><button type="button" class="mi-link" data-inv="sort-reset" hidden>Restablecer orden</button> <button type="button" class="mi-link" data-inv="clear" hidden>Limpiar filtros</button></div></div>
        <label class="mi-mobile-sort">Orden de títulos<select data-inv="sort-mobile"><option value="">Con existencias primero</option>
          ${Object.entries(sortNames).map(([key,label]) => ["asc","desc"].map(dir => '<option value="' + key + '/' + dir + '">' + label + (dir === "asc" ? ' ↑' : ' ↓') + '</option>').join("")).join("")}
        </select></label><div data-inv="results"></div>${pager("prev", "next", "Páginas de títulos")}
      </section>`;
    function pickBook(value) {
      picking = value;
      find("pick-note").hidden = !value;
      if (value) { exactProduct=""; term.value = ""; scope.value = "catalogo"; status.value = ""; }
      loadList(0);
      term.focus(); term.scrollIntoView({block:"nearest"});
    }
    find("operations").onclick = () => pickBook(true);
    find("stop-pick").onclick = () => pickBook(false);
    find("purchase").onclick = () => ctx.go("pedidos-proveedor");
    find("reorder").onclick = () => ctx.go("inventario", {...Object.fromEntries(new URLSearchParams(location.search)),vista:"reposicion"});
    const term = find("term"), scope = find("scope"), status = find("state");
    const bookFilters=window.MesaFiltrosLibros.mount(find("book-filters"),{
      api,params:ctx.params,active:alive,change:()=>loadList(0),
      context:()=>({saldo:status.value || (scope.value==="local"?"local":"")})
    });
    function rememberFilters(offset){
      if(!alive())return;
      const url=new URL(location.href);
      for(const key of ["q","saldo","alcance","offset","titulo","editorial","distribuidor","autor","categoria","area","subcategoria"])url.searchParams.delete(key);
      url.searchParams.delete("articulo");
      if(exactProduct)url.searchParams.set("articulo",exactProduct);
      const text=term.value.trim();
      if(text)url.searchParams.set("q",text);
      if(status.value)url.searchParams.set("saldo",status.value);
      if(scope.value!=="local" || text)url.searchParams.set("alcance",scope.value);
      if(offset)url.searchParams.set("offset",String(offset));
      for(const [key,value] of Object.entries(bookFilters.values()))url.searchParams.set(key,value);
      url.searchParams.delete("ordenar"); url.searchParams.delete("direccion");
      if (sort.key) { url.searchParams.set("ordenar",sort.key); url.searchParams.set("direccion",sort.dir); }
      if(url.href!==location.href)history.replaceState(history.state,"",url);
    }
    const dataTable = (head, rows, extra = "") => '<div class="mi-scroll" role="region" tabindex="0" aria-label="' + head[0] + ' y detalles"><table class="mesa-table ' + extra + '"><thead><tr>' +
      head.map(label => '<th scope="col">' + label + '</th>').join("") + '</tr></thead><tbody>' + rows.join("") + '</tbody></table></div>';
    const pair = (label, value) => '<div><dt>' + label + '</dt><dd>' + esc(value ?? "Sin registrar") + '</dd></div>';
    function errorMessage(host, error, retry) {
      host.replaceChildren();
      const message = document.createElement("p"), button = document.createElement("button");
      message.className = "mi-error"; message.setAttribute("role", "alert");
      message.textContent = error.message || "No se pudo completar la consulta.";
      button.type = "button"; button.className = "mi-link"; button.textContent = "Reintentar"; button.onclick = retry;
      host.append(message, button);
    }
    function chooseState(value) {
      exactProduct="";term.value = ""; status.value = value; scope.value = "local";
      return loadList(0);
    }
    async function loadOverview() {
      const stamp = ++overview;
      const host = find("overview");
      try {
        const d = await api("/inventario/resumen");
        if (!alive() || overview !== stamp) return;
        const kpis = [
          [d.unidades_en_existencia, "Ejemplares en tienda", null, "positivo"],
          [d.ultimo_ejemplar, "Títulos con un ejemplar", null, "ultimo"],
          [d.unidades_apartadas, "Ejemplares apartados", num(d.articulos_apartados) + (d.articulos_apartados === 1 ? " título con apartado" : " títulos con apartado"), "apartado"]
        ];
        const valuation=(label,value,gaps,field)=>'<div class="mesa-card mesa-kpi mi-kpi mi-value"><span>'+label+'</span><strong>'+esc(money(value))+'</strong><small>MXN'+(gaps?' · '+missingLabel(gaps,field):'')+'</small></div>';
        host.innerHTML = '<h2>Todo el inventario</h2><div class="mesa-kpis mi-values">'+
          valuation("Valor de inventario a costo",d.valor_positivo_centavos,d.productos_sin_costo,"costo")+
          valuation("Valor a precio de lista",d.valor_lista_centavos,d.productos_sin_precio,"precio")+'</div><div class="mesa-kpis mi-kpis">' + kpis.map(([value,label,action,filter]) =>
          '<button type="button" class="mesa-card mesa-kpi mi-kpi" data-filter="' + filter + '"><span>' + label + '</span><strong>' + n(value) + '</strong>' + (action ? '<small>' + esc(action) + '</small>' : '') + '</button>').join("") +
          '</div><section class="mesa-card mi-distribution"><div class="mi-distribution-head"><h2>Distribución por saldo</h2><span>' + n(d.articulos) + ' títulos en inventario</span></div>' +
          '<div class="mi-strip" aria-hidden="true">' + estados.map(([id]) => '<i data-bar="' + id + '"></i>').join("") + '</div><div class="mi-legend">' +
          estados.map(([id,label,key]) => '<button type="button" data-filter="' + id + '"><i class="mi-dot mi-' + id + '" aria-hidden="true"></i>' + label + ' <b>' + n(d[key]) + '</b></button>').join("") + '</div></section>';
        for (const [id,,key] of estados) host.querySelector('[data-bar="' + id + '"]').style.flexGrow = String(d[key]);
        for (const button of host.querySelectorAll("[data-filter]")) button.onclick = () => {
          chooseState(button.dataset.filter);
          status.focus({preventScroll:true}); find("search").scrollIntoView({block:"nearest"});
        };
      } catch (err) { if (alive() && overview === stamp) errorMessage(host, err, loadOverview); }
    }
    function showCommercial(report, filters) {
      const chart = find("commercial"), area = filters.get("area"), sub = filters.get("subcategoria");
      const byArea = report.dimension === "area", areas = window.MesaFiltrosLibros.areas;
      const measures = {en_existencia:"En existencia", deficit:"Déficit físico", unidades_apartadas:"Apartadas"};

      const title = byArea ? "Unidades por área" : "Subcategorías de " + areas[area];
      chart.hidden = false;
      chart.innerHTML = '<div class="mi-commercial-head"><div><h3 tabindex="-1">' + esc(title) + '</h3><p data-chart-note></p></div>' +
        '<label>Unidades<select data-chart-metric>' + Object.entries(measures).map(([k,v]) => '<option value="' + k + '">' + esc(v) + '</option>').join("") + '</select></label></div>' +
        '<div class="mi-chart-rows" data-chart-rows></div><div class="mi-chart-actions"><button type="button" class="mi-link" data-chart-more hidden></button>' +
        '<button type="button" class="mi-link" data-chart-back hidden></button></div>';
      const metric = chart.querySelector("[data-chart-metric]"), host = chart.querySelector("[data-chart-rows]");
      const more = chart.querySelector("[data-chart-more]"), back = chart.querySelector("[data-chart-back]");
      let expanded = false;
      const label = value => byArea ? areas[value] : value === "__sin_dato__" ? "Sin subcategoría" : value;
      function focusList() {
        const target = find("results").querySelector(".mi-book") || find("term");
        target.focus({preventScroll:true}); target.scrollIntoView({block:"nearest"});
      }
      function draw() {
        const rows = [...report.grupos].sort((a,b) => b[chartMetric] - a[chartMetric] || label(a.valor).localeCompare(label(b.valor),"es-MX"));
        const max = rows[0]?.[chartMetric] || 0;
        const visible = expanded ? rows : rows.slice(0,6);
        const note=chart.querySelector("[data-chart-note]");
        note.hidden=chartMetric!=="deficit";
        note.textContent=note.hidden?"":"Unidades que faltan para cubrir los saldos negativos.";
        host.innerHTML = visible.map((r,i) => '<button type="button" class="mi-chart-row" data-chart-group="' + i + '">' +
          '<span class="mi-chart-label">' + esc(label(r.valor)) + '<small>' + n(r.articulos) + (r.articulos===1 ? ' título' : ' títulos') + '</small></span>' +
          '<span class="mi-chart-track" aria-hidden="true"><i></i></span><strong>' + n(r[chartMetric]) + '</strong><span aria-hidden="true">›</span></button>').join("");
        if (!rows.length) host.textContent = "No hay artículos que coincidan con los filtros.";
        for (const button of host.querySelectorAll("[data-chart-group]")) {
          const row = visible[Number(button.dataset.chartGroup)], text = label(row.valor);
          button.querySelector("i").style.width = (max ? 100 * row[chartMetric] / max : 0) + "%";
          button.setAttribute("aria-label",text + ", " + num(row[chartMetric]) + " unidades, " + num(row.articulos) + " títulos. " + (byArea ? "Ver área" : "Ver títulos"));
          button.onclick = () => {
            drillFocus = byArea ? "chart" : "titles";
            const changed = bookFilters.apply(byArea ? {area:row.valor,subcategoria:sub || ""} : {subcategoria:row.valor});
            if (!changed) { drillFocus = null; focusList(); }
          };
        }
        more.hidden = rows.length <= 6;
        more.textContent = expanded ? "Ver menos" : "Ver las " + num(rows.length) + " subcategorías";
        more.setAttribute("aria-expanded",String(expanded));
      }
      metric.value = chartMetric;
      metric.onchange = () => { chartMetric = metric.value; expanded = false; draw(); };
      more.onclick = () => { expanded = !expanded; draw(); };
      if (area) {
        back.hidden = false;
        back.textContent = sub ? "Ver toda el área" : "Ver todas las áreas";
        back.onclick = () => { drillFocus = "chart"; bookFilters.apply(sub ? {subcategoria:""} : {area:""}); };
      }
      draw();
      if (drillFocus === "chart") { drillFocus = null; chart.querySelector("h3").focus({preventScroll:true}); }
    }
    async function loadSelection(query) {
      const params = new URLSearchParams(query); params.delete("offset"); params.delete("orden"); params.delete("ordenar"); params.delete("direccion");
      params.set("desglose","comercial");
      const key = params.toString();
      if (key === selectionKey) return;
      selectionKey = key;
      const stamp = ++selectionRevision, host = find("selection");
      find("commercial").hidden = true;
      host.textContent = "Calculando totales de la selección…"; host.setAttribute("aria-busy","true");
      try {
        const d = await api("/inventario/seleccion?" + params);
        if (!alive() || stamp !== selectionRevision) return;
        const counts = d.disponibilidad;
        showCommercial(d.comercial,params);
        host.innerHTML = '<h3>Totales de la selección</h3><dl>' +
          [["Títulos",d.articulos],["Saldo físico neto",d.unidades_fisicas],["Apartados",d.unidades_apartadas],
           ["Disponibles netos",d.unidades_disponibles]].map(([label,value]) => pair(label,num(value))).join("") + pair("Valor a costo",money(d.valor_positivo_centavos)) + pair("Valor a precio de lista",money(d.valor_lista_centavos)) +
          '</dl><p><strong>Disponibilidad por título</strong> · ' + n(counts.positivos) + ' con saldo positivo · ' +
          n(counts.cero) + ' en cero · ' + n(counts.negativos) + ' con saldo negativo' + [d.productos_sin_precio && missingLabel(d.productos_sin_precio,"precio"),d.productos_sin_costo && missingLabel(d.productos_sin_costo,"costo")].filter(Boolean).map(label=>" · "+label).join("") + "</p>";
      } catch (err) {
        if (alive() && stamp === selectionRevision) {
          selectionKey = null; errorMessage(host, err, () => loadSelection(params));
        }
      } finally { if (alive() && stamp === selectionRevision) host.removeAttribute("aria-busy"); }
    }
    async function applySort(key, dir) {
      sort.key = key; sort.dir = dir || "asc";
      find("sort-mobile").value = key ? key + "/" + sort.dir : "";
      await loadList(0);
    }
    find("sort-mobile").value = sort.key ? sort.key + "/" + sort.dir : "";
    find("sort-reset").onclick = () => applySort(null, "asc");
    find("sort-mobile").onchange = () => {
      const [key,dir] = find("sort-mobile").value.split("/"); MesaOrden.keepPosition(find("sort-mobile"),()=>applySort(key || null, dir));
    };
    async function loadList(offset) {
      clearTimeout(searchTimer);
      const stamp = ++listing, query = new URLSearchParams({q:exactProduct?"":term.value.trim(), ...(exactProduct?{articulo:exactProduct}:{}), orden:"existencias", offset:String(offset),...bookFilters.values()});
      const saldo = status.value || (scope.value === "local" ? "local" : "");
      if (saldo) query.set("saldo", saldo);
      if (sort.key) { query.set("ordenar",sort.key); query.set("direccion",sort.dir); }
      rememberFilters(offset);
      loadSelection(query);
      const host = find("results"), info = find("status");
      info.textContent = "Buscando títulos…"; host.setAttribute("aria-busy", "true");
      find("prev").parentElement.hidden = true;
      find("sort-reset").hidden = !sort.key;
      find("clear").hidden = !term.value && !status.value && scope.value === "local" && !Object.keys(bookFilters.values()).length;
      try {
        const rows = await api("/catalogo?" + query);
        if (!alive() || listing !== stamp) return;
        host.replaceChildren();
        pageOffset = offset;
        info.textContent = rows.length ? "Títulos " + num(offset + 1) + "–" + num(offset + rows.length) : (offset ? "Fin de los resultados." : "No se encontraron títulos.");
        if (!rows.length && !offset && scope.value === "local") {
          host.innerHTML = '<button type="button" class="mi-link" data-inv="widen">Buscar en el catálogo completo</button>';
          find("widen").onclick = () => { scope.value = "catalogo"; status.value = ""; loadList(0); };
        }
        if (rows.length) {
          host.innerHTML = dataTable(stockHeaders, rows.map(b => {
            const path="/app/producto?"+new URLSearchParams(picking?{id:b.id,accion:"movimiento"}:{id:b.id});
            const title='<a class="mi-book" href="'+esc(path)+'">'+esc(b.title)+'</a>';
            return '<tr><th scope="row">'+title+(b.author ? '<small>'+esc(b.author)+'</small>' : '')+'</th><td class="mi-code">'+esc(b.code || '—')+'</td><td>'+n(b.physical_quantity)+'</td><td>'+
              n(b.physical_quantity-b.quantity)+'</td><td><span class="mi-balance '+(b.quantity<0?'mi-deficit':b.quantity>0?'mi-available':'mi-zero')+'">'+n(b.quantity)+'</span></td>'+
              '<td>'+esc(b.editorial||'—')+'</td><td>'+esc(b.distribuidor||'—')+'</td><td>'+esc(window.MesaProducto.modalityLabel(b.propiedad))+'</td></tr>';
          }), "mi-stock-table");
        }
        if (rows.length) {
          const table = host.querySelector("table");
          window.MesaOrden.labelRows(table);
          window.MesaOrden.headers(table, Object.keys(sortNames), sort, (key,dir) => applySort(key,dir));
        }
        if (drillFocus === "titles") {
          drillFocus = null;
          const target = host.querySelector(".mi-book") || info; if (target === info) info.tabIndex = -1;
          target.focus({preventScroll:true}); target.scrollIntoView({block:"nearest"});
        }
        find("prev").disabled = offset === 0; find("next").disabled = rows.length < 50;
        find("prev").parentElement.hidden = !offset && rows.length < 50;
      } catch (err) {
        if (alive() && listing === stamp) { info.textContent = ""; errorMessage(host, err, () => loadList(offset)); }
      } finally {
        if (alive() && listing === stamp) host.removeAttribute("aria-busy");
      }
    }
    find("results").onclick=event=>{
      if(event.target.closest("a,button") || window.getSelection()?.toString())return;
      const product=event.target.closest("tbody tr")?.querySelector("a.mi-book");
      if(product)product.click();
    };
    const suggestions=page.querySelector("#mi-product-options");
    let options=[],highlight=-1,suggestTimer,suggestRevision=0;
    function closeSuggestions(){
      ++suggestRevision;clearTimeout(suggestTimer);highlight=-1;options=[];suggestions.hidden=true;suggestions.replaceChildren();
      term.setAttribute("aria-expanded","false");term.removeAttribute("aria-activedescendant");
    }
    function pickSuggestion(index){
      const chosen=options[index];if(!chosen)return;
      rememberFilters(0);closeSuggestions();ctx.go("producto",picking?{id:chosen.id,accion:"movimiento"}:{id:chosen.id});
    }
    function showSuggestions(){
      closeSuggestions();
      const text=term.value.trim();
      if(text.length<2 || exactProduct)return;
      const version=suggestRevision;
      const params=new URLSearchParams({q:text,...bookFilters.values()});
      const saldo=status.value || (scope.value==="local"?"local":"");if(saldo)params.set("saldo",saldo);
      suggestTimer=setTimeout(async()=>{
        try{
          const found=await api("/catalogo/sugerencias?"+params);
          if(!alive() || version!==suggestRevision || document.activeElement!==term || !found.length)return;
          options=found;
          for(const [index,row] of found.entries()){
            const item=document.createElement("div"),title=document.createElement("strong"),meta=document.createElement("small");
            item.id="mi-option-"+index;item.setAttribute("role","option");item.setAttribute("aria-selected","false");
            title.textContent=row.title;meta.textContent=[row.author,row.editorial,row.code].filter(Boolean).join(" · ");
            item.append(title,meta);item.onmousedown=e=>e.preventDefault();item.onclick=()=>pickSuggestion(index);suggestions.append(item);
          }
          suggestions.hidden=false;term.setAttribute("aria-expanded","true");
        }catch(err){if(version===suggestRevision)closeSuggestions();}
      },140);
    }
    term.onkeydown=event=>{
      if(event.key==="Escape"){closeSuggestions();return;}
      if(!options.length)return;
      if(event.key==="Enter" && highlight>=0){event.preventDefault();pickSuggestion(highlight);return;}
      if(!["ArrowDown","ArrowUp"].includes(event.key))return;
      event.preventDefault();highlight=(highlight<0?(event.key==="ArrowDown"?0:options.length-1):(highlight+(event.key==="ArrowDown"?1:-1)+options.length)%options.length);
      [...suggestions.children].forEach((item,i)=>item.setAttribute("aria-selected",String(i===highlight)));
      const selected=suggestions.children[highlight];term.setAttribute("aria-activedescendant",selected.id);selected.scrollIntoView({block:"nearest"});
    };
    term.onblur=closeSuggestions;term.onfocus=showSuggestions;
    find("search").onsubmit = event => { event.preventDefault();closeSuggestions();loadList(0); };
    term.oninput = () => {
      exactProduct="";showSuggestions();listing++;clearTimeout(searchTimer);
      searchTimer=setTimeout(()=>{if(alive())loadList(0);},300);
    };
    scope.onchange = () => { if (scope.value === "catalogo") status.value = ""; loadList(0); };
    status.onchange = () => { if (status.value) scope.value = "local"; loadList(0); };
    find("clear").onclick = () => { bookFilters.reset(false);exactProduct="";scope.value = "local"; term.value = ""; status.value = ""; term.focus(); loadList(0); };
    find("prev").onclick = () => loadList(Math.max(0, pageOffset - 50)); find("next").onclick = () => loadList(pageOffset + 50);
    const initialQuery = ctx.params?.get("q")?.trim();
    const initialState = ctx.params?.get("saldo");
    if (initialQuery) { term.value = initialQuery; scope.value = "catalogo"; }
    const initialScope=ctx.params?.get("alcance");
    if(["local","catalogo"].includes(initialScope))scope.value=initialScope;
    if (initialState && Array.from(status.options).some(option => option.value === initialState)) {
      status.value = initialState; scope.value = "local";
    }
    const initialOffset=Number(ctx.params?.get("offset")||0);
    const start=Number.isSafeInteger(initialOffset) && initialOffset>=0 && initialOffset<=2147483647 && initialOffset%50===0?initialOffset:0;
    await Promise.all([loadOverview(), loadList(start)]);
  }
  return {render};
})();
