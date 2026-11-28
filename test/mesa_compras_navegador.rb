require_relative "mesa_operaciones_navegador"

class MesaReceivingCheck < MesaOperationCheck
  def initialize(tmp,output)
    super
    @staff={}
    %w[almacen contabilidad].each do |role|
      key=SecureRandom.hex(24);@staff[role]=key
      @actors[Digest::SHA256.hexdigest(key)]={operator:"Puesto "+role,role:role,location:"Sala de ensayo"}
    end
  end
  def login(role)
    @web.go(@origin+"/app/pedidos-proveedor")
    @web.until_js("sesión independiente","return !document.querySelector('#signin').hidden")
    @web.type("#key",@staff.fetch(role)+ENTER)
    sees("Proveedor ficticio")
  end
  def exercise
    db=Database.new(@dbfile)
    manager=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    write=->(p,h){manager.write(p,SecureRandom.uuid,h)}
    books=%w[ENS-A ENS-B].map{|code|write.call("catalogo/alta",{"code"=>code,"title"=>"Artículo "+code,"author"=>"Ensayo","price"=>1000}).fetch("id")}
    draft=write.call("compras/borradores",{"lines"=>books.zip([3,2]).map{|book,qty|{"book"=>book,"quantity"=>qty}}})
    order=write.call("compras/pedidos",{"draft"=>draft["id"],"supplier"=>"Proveedor ficticio"}).fetch("id")
    login("almacen");@web.click('.sp-table a[href*="'+order+'"]');click_text(".sp-stage","Recibir manualmente");sees(order,".mo-dialog")
    a=".mo-order-form input[aria-label$='ENS-A']"
    @web.type(a,"4");@web.type("#mo-receipt-reference","REM-PARCIAL")
    assert(@web.js("return document.querySelector('.mo-order-form button[type=submit]').disabled"),"exceso bloqueado antes del envío")
    @web.type(a,"2")
    @web.js(<<~'JS')
      const real=window.fetch.bind(window);
      window.fetch=async function(path,...args){
        const r=await real(path,...args);
        if(String(path).endsWith('/compras/recepciones') && r.ok){window.fetch=real;throw new TypeError('Respuesta interrumpida');}
        return r;
      };
    JS
    click_text(".mo-order-form","Registrar recepción");sees("Recupere la operación pendiente",".mo-dialog")
    click_text(".mo-dialog","Cerrar");@web.click("#recover")
    @web.until_js("reintento recuperado","return document.querySelector('#pending-command').hidden && !!document.querySelector('.sp-stage')")
    @web.go(@origin+"/app/pedidos-proveedor?id="+order);click_text(".sp-stage","Recibir manualmente");sees("REM-PARCIAL",".mo-dialog");sees("Recepción parcial",".mo-dialog")
    assert(@web.js("return document.querySelector(arguments[0]).max==='1'",a),"límite restante tras el reintento")
    assert(db.one("SELECT count(*) AS n FROM receipts").fetch("n")==1,"sólo una remisión al recuperar")
    click_text(".mo-order-form","Completar cantidades pendientes");@web.type("#mo-receipt-reference","REM-FINAL")
    click_text(".mo-order-form","Registrar recepción");sees("REM-FINAL",".mo-dialog")
    assert(@web.js("return location.pathname==='/app/pedidos-proveedor' && !document.querySelector('.mo-order-form input')"),"pedido terminado dentro de Pedidos y entregas")
    assert(db.rows("SELECT s.quantity FROM stock s JOIN books b ON b.id=s.book ORDER BY b.code").map{|r|r["quantity"]}==[3,2],"existencias por título")
    assert(db.one("SELECT state FROM purchase_orders WHERE id=?",order).fetch("state")=="recibido","pedido recibido una vez")
    click_text(".mo-dialog","Cerrar")
    draft2=write.call("compras/borradores",{"lines"=>[{"book"=>books.first,"quantity"=>1}]})
    open_order=write.call("compras/pedidos",{"draft"=>draft2["id"],"supplier"=>"Proveedor ficticio abierto"}).fetch("id")
    @web.click("#account");@web.click("#signout");@web.until_js("salida de almacén","return document.querySelector('#signin')?.hidden===false")
    login("contabilidad")
    @web.go(@origin+"/app/pedidos-proveedor?estado=pedido")
    @web.until_js("contabilidad puede abrir el único pedido pendiente",<<~'JS',open_order)
      const rows=[...document.querySelectorAll('.sp-table tbody tr')],row=rows[0],link=row?.querySelector('a');
      if(rows.length!==1 || !row.textContent.includes('Proveedor ficticio abierto') || !link || new URL(link.href).searchParams.get('id')!==arguments[0])return false;
      link.click();return true;
    JS
    @web.until_js("detalle de contabilidad abierto","return new URL(location.href).searchParams.get('id')===arguments[0] && document.querySelector('.sp-stage h2')?.textContent==='Proveedor ficticio abierto' && !!document.querySelector('.sp-facts')",open_order)
    assert(@web.js("return !document.querySelector('.mo-order-form') && ![...document.querySelectorAll('.sp-stage a,.sp-stage button')].some(n=>n.textContent.includes('Recibir'))"),"contabilidad consulta un pedido abierto sin controles de recepción")
    puts "Recepción parcial y completa en Pedidos y entregas, recuperación sin duplicados, existencias por título y consulta de contabilidad verificadas."
  ensure
    db&.close
  end
end
if __FILE__==$PROGRAM_NAME
  File.umask(0077);Dir.mktmpdir("anaquel-mesa-recepcion-"){|tmp|MesaReceivingCheck.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
