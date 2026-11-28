require_relative "mesa_producto_navegador"

class ProductCostBrowser < ProductPageBrowser
  PANE=".mp-cost-review"
  def initialize(tmp,output)
    super
    @accounting,@warehouse=[SecureRandom.hex(24),SecureRandom.hex(24)]
    [[@accounting,"Contabilidad ficticia","contabilidad"],[@warehouse,"Almacén ficticio","almacen"]].each do |key,operator,role|
      @actors[Digest::SHA256.hexdigest(key)]={operator:operator,role:role,location:"Sala de ensayo"}
    end
  end

  def exercise
    db=Database.new(@dbfile)
    manager=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    write=->(path,body){manager.write(path,SecureRandom.uuid,body)}
    book=write.call("catalogo/alta",{"code"=>"REV-COS-001","title"=>"Cuaderno del río","price"=>2850,"cost"=>1250}).fetch("id")
    write.call("inventario/documentos",{"kind"=>"recepcion","reference"=>"REC-FIC","reason"=>"Ensayo","lines"=>[{"book"=>book,"quantity"=>4}]})
    current=->(){manager.catalog_cost_review({"articulo"=>book})}
    @web.viewport(390,844);visit(book);login(@accounting)
    @web.until_js("revisión junto al valor","return !!document.querySelector('[data-product=valuation] .mp-cost-review summary')")
    @web.click(PANE+" summary")
    @web.until_js("costo conocido","return document.querySelector('[data-cost-current]')?.textContent.includes('$12.50') && document.querySelector('.mp-values')?.textContent.includes('$50.00')")
    @web.type(PANE+" [name=importe]","0")
    assert(@web.js("return document.querySelector('.mp-cost-fields button').disabled"),"cambiar el costo exige referencia")
    @web.type(PANE+" [name=referencia]","REM-CERO"+ENTER)
    @web.until_js("vista previa de importe cero","return document.querySelector('[data-cost-preview]')?.innerText.includes('$50.00 → $0.00') && document.activeElement.hasAttribute('data-cost-confirm')")
    assert(current.call["revision"]==0,"la vista previa no cambia el costo")
    write.call("catalogo/costo",{"articulo"=>book,"revision"=>0,"anterior"=>1250,"costo"=>1000,"referencia"=>"REM-PAR"})
    @web.type("[data-cost-confirm]",ENTER,clear:false)
    @web.until_js("desfase conserva la propuesta","return document.querySelector('[data-cost-notice]')?.textContent.includes('cambió') && document.querySelector('[data-cost-current]').textContent.includes('$10.00') && document.querySelector('[data-cost-preview]').hidden && document.querySelector('.mp-cost-fields [name=importe]').value==='0' && document.querySelector('.mp-cost-fields [name=referencia]').value==='REM-CERO'")
    assert(current.call["revision"]==1,"no se repite automáticamente un cambio vencido")
    @web.click(".mp-cost-fields button")
    assert(@web.js("return document.querySelector('[data-cost-preview]').innerText.includes('$40.00 → $0.00') && document.documentElement.scrollWidth<=innerWidth"),"comparación actualizada y visible en móvil")
    @web.js(<<~'JS')
      const real=window.fetch.bind(window);
      window.fetch=async (...args)=>{
        if(new URL(args[0],location).pathname==='/api/v1/catalogo/producto'){window.fetch=real;throw new TypeError('Actualización de existencias interrumpida');}
        return real(...args);
      };
    JS
    @web.click("[data-cost-confirm]")
    @web.until_js("cero guardado con historia","return document.querySelector('[data-cost-current]').textContent.includes('$0.00') && document.querySelector('[data-cost-history]').innerText.includes('REM-CERO')")
    @web.until_js("costo confirmado aunque la consulta falle","const p=document.querySelector('[data-cost-notice]');return p.textContent.includes('Costo actualizado.') && p.textContent.includes('consulta anterior') && !document.querySelector('[data-cost-reload]').hidden")
    assert(current.call["revision"]==2,"un cambio registrado aun con consulta fallida")
    @web.click("[data-cost-reload]")
    @web.until_js("actualizar las cifras sólo consulta","return document.querySelector('[data-cost-reload]').hidden && document.querySelector('.mp-values').textContent.includes('$0.00')")
    assert(current.call["revision"]==2,"actualizar las existencias no repite la escritura")
    @web.type(PANE+" [name=importe]","2.25");@web.type(PANE+" [name=referencia]","REM-NUEVA"+ENTER)
    @web.until_js("revisión con cuatro unidades","return document.querySelector('[data-cost-preview]').innerText.includes('$0.00 → $9.00')")
    turno=write.call("turnos/abrir",{"opening"=>0}).fetch("turno").fetch("id")
    write.call("ventas",{"shift"=>turno,"items"=>[{"book"=>book,"price"=>2850,"quantity"=>1}],"payments"=>{"efectivo"=>2850}})
    @web.click("[data-cost-confirm]")
    @web.until_js("vigente después de una venta concurrente",<<~'JS')
      const stock=[...document.querySelectorAll('[data-product=stock] dd')].map(x=>x.textContent);
      return document.querySelector('[data-cost-preview]').hidden && stock.join(',')==='3,0,3' &&
        document.querySelector('.mp-values').textContent.includes('$6.75') &&
        document.querySelector('.mp-values').textContent.includes('$85.50');
    JS
    @web.viewport(1280,900)
    @web.click(PANE+" [name=sinCosto]");@web.type(PANE+" [name=referencia]","REV-SIN"+ENTER)
    assert(@web.js("return document.querySelector('[data-cost-preview]').textContent.includes('$2.25 → Sin costo registrado')"),"retirar el dato requiere confirmación explícita")
    @web.click("[data-cost-edit]")
    assert(current.call["costo"]==225,"volver a editar conserva el valor anterior")
    @web.click(".mp-cost-fields button")
    @web.js(<<~'JS')
      const real=window.fetch.bind(window);
      window.fetch=async (...args)=>{
        const response=await real(...args);
        if(new URL(args[0],location).pathname==='/api/v1/catalogo/costo' && args[1]?.method==='POST' && response.ok){window.fetch=real;throw new TypeError('Respuesta perdida durante la prueba');}
        return response;
      };
    JS
    @web.click("[data-cost-confirm]")
    @web.until_js("operación pendiente recuperable","return !document.querySelector('#pending-command').hidden && document.querySelector('.mp-cost-fields button').disabled")
    @web.click("#recover")
    @web.until_js("recuperación sin duplicado","return document.querySelector('#pending-command').hidden && document.querySelector('.mp-cost-review') && !document.querySelector('.mp-cost-review').open")
    @web.click(PANE+" summary")
    @web.until_js("vigente sin costo e historial correcto","return document.querySelector('[data-cost-current]')?.textContent.includes('Sin costo registrado') && document.querySelectorAll('[data-cost-history] li').length===4 && document.querySelector('.mp-values').textContent.includes('Sin costo registrado')")
    assert(current.call["revision"]==4 && current.call["costo"].nil?,"un solo cambio a sin costo aun con respuesta perdida")
    assert(db.one("SELECT quantity FROM stock WHERE book=?",book)["quantity"]==3,"sólo la venta concurrente movió el saldo físico")
    logout;visit(book);login(@manager)
    @web.until_js("editor disponible en gerencia","return !!document.querySelector('.mp-cost-review')")
    [@warehouse,@cash].each do |key|
      logout;visit(book);login(key)
      @web.until_js("ficha restringida","return !!document.querySelector('.mp-values')")
      assert(@web.js("return !document.querySelector('.mp-cost-review') && !document.querySelector('[data-cost-confirm]')"),"sin editor de costo para el rol")
    end
    puts "Revisión de costo comprobada a 390/1280 px: permiso por rol, referencia, valor anterior/nuevo, cero, retiro, conflicto y recuperación idempotente."
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-costo-"){|tmp| ProductCostBrowser.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
