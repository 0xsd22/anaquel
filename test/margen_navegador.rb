require "csv"
require_relative "mesa_operaciones_navegador"

class MarginBrowser < MesaOperationCheck
  FIRST="2026-01-12"
  LAST="2026-01-13"
  UNCOSTED="2026-01-14"

  def initialize(tmp,output)
    super
    @accounting=SecureRandom.hex(24)
    @actors[Digest::SHA256.hexdigest(@accounting)]={operator:"Contabilidad de ensayo",role:"contabilidad",location:"Sala de ensayo"}
  end

  def fixture(db)
    shift=SecureRandom.uuid
    stamp=->(day){day+"T18:00:00.000000Z"}
    db.rows("INSERT INTO shifts(id,cashier,location,opening,opened) VALUES(?,'Caja de ensayo','Sala de ensayo',0,?)",shift,stamp.call(FIRST))
    items=[["A","Atlas de ensayo",10_000,6000],["B","Diario de ensayo",4000,0],["C","Cuaderno de ensayo",100,nil]]
    items.each do |id,title,price,cost|
      db.rows("INSERT INTO books(id,code,title,author,price,cost) VALUES(?,?,?,'',?,?)",id,id,title,price,cost)
    end
    sell=lambda do |day,(id,title,price,cost),quantity|
      sale=SecureRandom.uuid
      db.rows("INSERT INTO sales VALUES(?,?,?,?)",sale,shift,stamp.call(day),price*quantity)
      db.rows("INSERT INTO sale_lines VALUES(?,?,?,?,?,?,?)",sale,id,title,id,price,cost,quantity)
      db.rows("INSERT INTO payments VALUES(?,'efectivo',?)",sale,price*quantity)
      sale
    end
    sale=sell.call(FIRST,items[0],2)
    sell.call(FIRST,items[1],1)
    51.times{sell.call(FIRST,items[2],1)}
    @refund=SecureRandom.uuid
    db.rows("INSERT INTO refunds VALUES(?,?,?,'A',1,10000,?,'Devolución de ensayo')",@refund,shift,sale,stamp.call(LAST))
    db.rows("INSERT INTO refund_payments VALUES(?,'efectivo',10000)",@refund)
    @lot=SecureRandom.uuid
    db.rows("INSERT INTO consignment_lots VALUES(?,'Sala de ensayo','Proveedor de ensayo','REM-A','A',4500,?,2,1,1,0)",@lot,stamp.call(FIRST))
    [[sale,"venta",FIRST,2,nil],[@refund,"devolucion_cliente",LAST,1,@refund]].each do |doc,kind,day,qty,refund|
      db.rows("INSERT INTO consignment_events VALUES(?,?,?,?,?,'Caja de ensayo',?,?,?,?)",SecureRandom.uuid,@lot,kind,doc,doc,stamp.call(day),qty,sale,refund)
    end
    sell.call(UNCOSTED,items[2],1)
  end

  def amounts(expected)
    @web.until_js("utilidad, porcentaje y ventas cubiertas",<<~JS,expected)
      const list=[...document.querySelectorAll('.mo-margin-summary .mo-metric strong')].map(el=>el.textContent);
      return JSON.stringify(list)===JSON.stringify(arguments[0]);
    JS
  end

  def date_range(day)
    @web.js(<<~JS,day)
      const form=document.querySelector('.mo-filter');for(const input of form.querySelectorAll('input[type=date]'))input.value=arguments[0];
      form.requestSubmit();
    JS
  end

  def export
    @web.js(<<~JS)
      const create=URL.createObjectURL,click=HTMLAnchorElement.prototype.click;
      let file;window.marginDownload=null;
      URL.createObjectURL=function(blob){file=blob;return create.call(URL,blob);};
      HTMLAnchorElement.prototype.click=function(){if(!this.download)return click.call(this);
        file.text().then(text=>window.marginDownload=text);URL.createObjectURL=create;HTMLAnchorElement.prototype.click=click;};
    JS
    click_text(".mo-margin","Descargar CSV de la selección")
    CSV.parse(@web.until_js("CSV del período","return window.marginDownload").sub(/\A\uFEFF/,""),headers:true)
  end

  def exercise
    db=Database.new(@dbfile)
    fixture(db)
    @web.go(@origin+"/app/informes?tipo=margen&desde="+FIRST+"&hasta="+LAST)
    @web.until_js("acceso de contabilidad","return !document.querySelector('#signin').hidden")
    @web.type("#key",@accounting+ENTER)
    amounts(["$95.00","67.86%","$140.00"])
    sees("Costo registrado en 3 de 54 renglones de costo.",".mo-margin-coverage")
    lot=@web.js("return document.querySelector('.mo-margin tbody a[href*=consignaciones]')?.getAttribute('href')")
    assert(lot=="/app/consignaciones?lote="+@lot,"origen del costo con el lote exacto")
    agreed=export
    assert(agreed.select{|r|r["lote"]==@lot}.map{|r|r.values_at("origen_costo","costo_unitario","unidades")}.sort==
      [["consignacion","4500","-1"],["consignacion","4500","2"]],"lote y costo pactado en el CSV completo")
    @web.js("const basis=document.querySelector('[data-margin-basis]');basis.value='capturado';basis.dispatchEvent(new Event('change'))")
    @web.until_js("base compartible","return new URL(location.href).searchParams.get('base')==='capturado'")
    all=["$80.00","57.14%","$140.00"]
    amounts(all)
    sees("Margen bruto de la caja de Anaquel",".mo-margin-summary h2")
    sees("Costo registrado en 3 de 54 partidas.",".mo-margin-coverage")
    sees("$51.00 MXN en ventas netas",".mo-margin-coverage")
    sees("1 partida tiene costo registrado en $0.00",".mo-margin-warning")
    sees("1–50 de 54",".mo-margin .mo-pages")
    @web.click("[data-margin-filter=sin_costo]")
    sees("1–50 de 51",".mo-margin .mo-pages")
    amounts(all)
    click_text(".mo-margin .mo-pages","Siguiente")
    sees("51–51 de 51",".mo-margin .mo-pages")
    sees("Sin costo registrado",".mo-margin tbody")
    csv=export
    assert(csv.size==51 && csv.all?{|r|r["titulo"]=="Cuaderno de ensayo" && r["costo_unitario"].nil? && r["margen_centavos"].nil?},"CSV completo con costos faltantes, incluso desde segunda página")
    @web.viewport(390,844)
    @web.click("[data-margin-filter=con_costo]")
    sees("1–3 de 3",".mo-margin .mo-pages")
    @web.click(".mo-margin .mo-sort-toggle")
    @web.click(".mo-margin [data-sort=costo_unitario]")
    @web.until_js("orden y consulta móvil replicables","const url=new URL(location.href);return url.searchParams.get('ordenar')==='costo_unitario' && url.searchParams.get('cobertura')==='con_costo' && !!document.querySelector('.mo-margin [aria-sort] [data-sort=costo_unitario]') && document.documentElement.scrollWidth<=innerWidth")
    csv=export
    assert(csv.size==3 && csv.any?{|r|r["costo_unitario"]=="0" && r["margen_centavos"]=="4000"} && csv.any?{|r|r["unidades"]=="-1" && r["margen_centavos"]=="-4000"},"costo cero y devolución comparten criterio de costo registrado")
    date_range(LAST)
    amounts(["-$40.00","Sin calcular","-$100.00"])
    sees("Las ventas netas con costo deben ser positivas",".mo-margin-summary")
    assert(@web.js("return !document.querySelector('.mo-margin-warning')"),"sin aviso de costo cero fuera de sus fechas")
    click_text(".mo-margin tbody","Ver detalle")
    sees(@refund,".mo-detail");sees("Devolución",".mo-detail h3")
    date_range(UNCOSTED)
    amounts(["Sin calcular","Sin calcular","$0.00"])
    sees("Costo registrado en 0 de 1 partida.",".mo-margin-coverage")
    @web.click("[data-margin-filter=sin_costo]")
    sees("Cuaderno de ensayo",".mo-margin tbody")
    date_range("2026-01-15")
    sees("Sin ventas ni devoluciones en estas fechas.",".mo-margin-coverage")
    empty=export
    assert(empty.empty? && empty.headers==csv.headers,"CSV sin movimientos conserva todas las columnas en el orden del CSV poblado")
    puts "Margen bruto verificado en contabilidad, con importes y devoluciones en MXN, costos cero y faltantes, filtros, orden móvil, CSV completo y documento de origen."
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-margen-"){|tmp|MarginBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
