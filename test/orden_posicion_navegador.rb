# Real data and native navigation in a disposable store. No remote fiscal service.
require_relative "../bin/ensayo_navegador"
require_relative "../store"

class SortPositionBrowser < BrowserRehearsal
  def seed(db)
    time="2026-01-01T12:00:00Z"
    db.transaction do
      db.rows("INSERT INTO shifts(id,cashier,location,opened,opening) VALUES('turno','Cajero de ensayo','Sala de ensayo',?,0)", time)
      65.times do |i|
        label=format("%02d",i)
        prefix=i<60 ? "GRUPO" : "OTROS"
        code="#{prefix}-#{label}"
        db.rows("INSERT INTO books(id,code,title,author,price) VALUES(?,?,?,?,100)",code,code,"#{prefix} producto #{label}","Editorial de ensayo")
        db.rows("INSERT INTO stock(book,location,quantity) VALUES(?,'Sala de ensayo',?)",code,65-i)
        db.rows("INSERT INTO sales(id,shift,at,total) VALUES(?,'turno',?,?)","T-"+code,time,100+i)
        db.rows("INSERT INTO invoice_requests(id,sale,location,created_at,created_by,rfc,nombre,cp,regimen,uso) VALUES(?,?,'Sala de ensayo',?,'Ensayo','XAXX010101000','PUBLICO GENERAL','01000','616','S01')",code,"T-"+code,time)
      end
    end
  end

  def filtered_table(path, table)
    @web.emulate("Page.navigate",{url:@origin+path})
    @web.until_js("carga de resultados filtrados", "return document.readyState==='complete' && document.querySelectorAll(arguments[0]+' tbody tr').length===50",table)
  end

  def anchor(control)
    pos=@web.js(<<~'JS',control)
      const e=document.querySelector(arguments[0]);
      e.focus({preventScroll:true});
      window.scrollBy({top:e.getBoundingClientRect().top-105,behavior:'instant'});
      const r=e.getBoundingClientRect();
      return {top:r.top,scroll:scrollY,visible:!!r.width&&r.top>=75&&r.bottom<=innerHeight,focused:document.activeElement===e};
    JS
    assert(pos["scroll"]>100 && pos["visible"] && pos["focused"],"control situado dentro de la página #{control} #{pos}")
    pos.fetch("top")
  end

  def sort(table, control, key, dir, expected, select:false, pointer:false)
    top=anchor(control)
    if select
      @web.js("const e=document.querySelector(arguments[0]);e.value=arguments[1];e.dispatchEvent(new Event('change',{bubbles:true}))",control,"#{key}/#{dir}")
    elsif pointer
      point=@web.js("const r=document.querySelector(arguments[0]).getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}",control)
      %w[mousePressed mouseReleased].each{|type|@web.emulate("Input.dispatchMouseEvent",point.merge(type:type,button:"left",clickCount:1))}
    else
      @web.press("Enter","Enter",13,"\r")
    end
    @web.until_js("orden #{table} #{key} #{dir} aplicado",<<~'JS',table,key,dir)
      const t=document.querySelector(arguments[0]),p=new URL(location.href).searchParams;
      return t?.tBodies[0]?.rows.length===50 && p.get('ordenar')===arguments[1] && p.get('direccion')===arguments[2] &&
        t.querySelector('th[aria-sort="'+(arguments[2]==='asc'?'ascending':'descending')+'"] button[data-sort="'+arguments[1]+'"]') &&
        !document.getElementById('workspace-root').style.minHeight;
    JS
    result=@web.js(<<~'JS',control,table)
      const e=document.querySelector(arguments[0]),t=document.querySelector(arguments[1]);
      const links=Array.from(t.tBodies[0].rows,r=>r.cells[0].querySelector('a').textContent);
      const p=new URL(location.href).searchParams;
      return {top:e.getBoundingClientRect().top,focused:document.activeElement===e,first:links[0],last:links.at(-1),
        filtered:p.get('q')==='GRUPO' && links.every(name=>name.startsWith('GRUPO')),
        fit:document.documentElement.scrollWidth<=innerWidth+1, menu:e.closest('.mo-gridtable')?.querySelector('.mo-sort-toggle')?.getAttribute('aria-expanded')};
    JS
    delta=(result.fetch("top")-top).abs
    assert(delta<=4 && result["focused"],"ancla y foco tras ordenar #{control}: desplazamiento #{delta.round(2)} px, #{result.inspect}")
    assert([result["first"],result["last"]]==expected && result["filtered"] && result["fit"],"orden global y filtro #{expected.inspect}: #{result.inspect}")
    assert(result["menu"]=="true","selector de columnas móvil permanece abierto") if pointer
    @worst=[@worst,delta].max
  end

  def exercise
    @worst=0
    db=Database.new(@dbfile);seed(db)
    @web.viewport(1280,800)
    @web.go(@origin+"/app/facturacion");@web.type("#key",@manager+ENTER)
    @web.until_js("acceso a la lista", "return !!document.querySelector('.invoice-list tbody a')")
    [1280,390].each do |width|
      @web.viewport(width,800)
      mobile=width==390
      filtered_table("/app/facturacion?q=GRUPO&estado=pendientes",".invoice-list")
      @web.click(".mo-sort-toggle") if mobile
      %w[asc desc].each do |dir|
        expected=dir=="asc" ? %w[GRUPO-00 GRUPO-49] : %w[GRUPO-59 GRUPO-10]
        sort(".invoice-list",".invoice-list [data-sort=total]","total",dir,expected,pointer:mobile)
        assert(@web.js("return document.querySelector('#invoice-state').value==='pendientes'"),"estado conservado tras navegar")
      end
      filtered_table("/app/inventario?q=GRUPO&alcance=local",".mi-stock-table")
      control=mobile ? "[data-inv=sort-mobile]" : ".mi-stock-table [data-sort=codigo]"
      %w[asc desc].each do |dir|
        ends=dir=="asc" ? %w[00 49] : %w[59 10]
        sort(".mi-stock-table",control,"codigo",dir,ends.map{|n|"GRUPO producto #{n}"},select:mobile)
      end
    end
    puts "Ocho ordenamientos verificados en Facturación e Inventario a 1280/390 px. Desplazamiento máximo del control #{@worst.round(2)} px; foco, orden global y filtros conservados."
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  Dir.mktmpdir("anaquel-orden-posicion-"){|tmp|SortPositionBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
