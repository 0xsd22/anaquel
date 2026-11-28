require_relative "mesa_operaciones_navegador"

class MesaDistributionCheck < MesaOperationCheck
  def chart
    @web.until_js("distribución completa","return !!document.querySelector('.mo-chart progress')")
  end
  def exercise
    db=Database.new(@dbfile)
    service=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    post=->(p,h){service.write(p,SecureRandom.uuid,h)}
    book=post.call("catalogo/alta",{"code"=>"CH-01","title"=>"Muestra","author"=>"Autora","price"=>1200})["id"]
    post.call("inventario/documentos",{"kind"=>"recepcion","reason"=>"Evidencia de prueba","reference"=>"Entrada simulada","lines"=>[{"book"=>book,"quantity"=>30}]})
    18.times do |index|
      post.call("apartados",{"customer_ref"=>"Reserva "+index.to_s,"expires_at"=>(Time.now+3000).iso8601,"lines"=>[{"book"=>book,"quantity"=>1}]})
    end
    post.call("apartados",{"customer_ref"=>"Apartado seleccionable","expires_at"=>(Time.now+7*86400).iso8601,"lines"=>[{"book"=>book,"quantity"=>1}]})
    shift=post.call("turnos/abrir",{"opening"=>0})["turno"]["id"]
    sale=post.call("ventas",{"shift"=>shift,"items"=>[{"book"=>book,"quantity"=>1,"price"=>1200}],"payments"=>{"efectivo"=>400,"tarjeta"=>800}})
    @web.go(@origin+"/app/apartados");@web.until_js("acceso","return document.querySelector('#signin')?.hidden===false")
    @web.type("#key",@manager+ENTER);chart
    @web.until_js("dieciocho apartados próximos a vencer fuera de una página de quince","return document.querySelector('.mo-chart [data-series=vence_pronto] progress').value===18 && document.querySelector('.mo-chart [data-series=vence_pronto] progress').max===19 && document.querySelectorAll('.mo-board tbody tr').length===15")
    @web.viewport(390,844)
    @web.until_js("barras móviles dentro del ancho","return document.documentElement.scrollWidth<=innerWidth && [...document.querySelectorAll('.mo-chart-bar')].every(e=>e.getBoundingClientRect().right<=innerWidth && e.getBoundingClientRect().width>0)")
    @web.js("document.querySelector('.mo-chart [data-series=activo]').focus()")
    @web.press("Enter","Enter",13,"\r")
    @web.until_js("filtro de teclado y foco conservado","return document.activeElement.dataset.series==='activo' && document.activeElement.getAttribute('aria-pressed')==='true' && document.querySelector('.mo-board tbody')?.innerText.includes('Apartado seleccionable') && document.querySelectorAll('.mo-board tbody tr').length===1")
    @web.click(".mo-chart [data-series=activo]")
    @web.until_js("desactivar filtro","return document.querySelectorAll('.mo-board tbody tr').length===15 && !document.querySelector('.mo-chart [aria-pressed=true]')")
    @web.type(".mo-find input","Apartado seleccionable"+ENTER)
    @web.until_js("totales de búsqueda","return document.querySelector('.mo-chart [data-series=activo] progress')?.max===1 && document.querySelector('.mo-chart [data-series=vence_pronto] progress')?.value===0")
    @web.type(".mo-find input","Sin coincidencia"+ENTER);sees("Sin registros con estos filtros",".mo-chart")
    assert(@web.js("return !document.querySelector('.mo-chart progress')"),"sin barras ficticias")
    {"catalogo"=>"sin_isbn","precios"=>"lista"}.each do |section,state|
      visit(section);chart
      @web.click(".mo-chart [data-series='"+state+"']")
      @web.until_js("estado seleccionado en "+section,"return document.querySelector('.mo-chart [aria-pressed=true]')?.dataset.series===arguments[0]",state)
    end
    visit("informes?tipo=ventas");sees("Cobro neto por medio de pago")
    @web.until_js("netos del período","return document.querySelector('[data-series=efectivo] progress').value===400 && document.querySelector('[data-series=tarjeta] progress').value===800 && document.querySelector('[data-series=tarjeta] progress').max===1200")
    future=Time.now+86400
    service.define_singleton_method(:now){future.utc.iso8601(6)}
    post.call("devoluciones",{"shift"=>shift,"sale"=>sale.fetch("id"),"book"=>book,"quantity"=>1,"payments"=>{"efectivo"=>400,"tarjeta"=>800},"reason"=>"Ensayo de cobros netos"})
    @web.js(<<~'JS',future.getlocal("-06:00").strftime("%F"))
      const form=document.querySelector('.mesa-operaciones>.mo-filter'),dates=form.querySelectorAll('input');
      dates[0].value=dates[1].value=arguments[0];form.requestSubmit();
    JS
    @web.until_js("reembolsos netos representados a la izquierda sin porcentajes",<<~'JS')
      return document.querySelectorAll('.mo-chart .mo-negative').length===2 &&
        document.querySelector('[data-series=efectivo] .mo-negative progress')?.value===400 &&
        document.querySelector('[data-series=tarjeta] .mo-negative progress')?.max===800 &&
        document.querySelector('[data-series=efectivo] strong').textContent==='-$4.00' &&
        !document.querySelector('.mo-chart-value small');
    JS
    @web.js(<<~'JS')
      const form=document.querySelector('.mesa-operaciones>.mo-filter');
      const dates=form.querySelectorAll('input');dates[0].value=dates[1].value='2020-02-01';form.requestSubmit();
    JS
    @web.until_js("período sin medios","return document.querySelector('.mo-board')?.innerText.includes('Sin registros para esta consulta') && !document.querySelector('.mo-chart')")
    puts "Gráficos operativos, 19 documentos en dos páginas, filtros por teclado y ratón, 390 px y composición neta de cobros verificados."
  ensure
    db&.close
  end
end
if __FILE__==$PROGRAM_NAME
  File.umask(0077);Dir.mktmpdir("anaquel-mesa-distribucion-"){|d|MesaDistributionCheck.new(d,d).run{|suite,_|suite.exercise}}
end
