# Confirms a management handoff in the same cashier tab, using only local fixture staff and inventory.
require_relative "../bin/ensayo_navegador"
require_relative "../store"

class AccountHandoffRehearsal < BrowserRehearsal
  def wait_for(label,script)
    @web.until_js(label,script)
  end
  def gate
    wait_for("acceso a Informes",<<~'JS')
      return location.hash==='#informes' && !document.querySelector('#access').hidden &&
        document.querySelector('#desk').hidden && document.querySelector('#accessTitle').textContent==='Acceso a Informes' &&
        document.querySelector('#managementSubmit').textContent==='Entrar con otra cuenta'
    JS
  end
  def sign_manager
    @web.type("#credential",@manager+ENTER)
    wait_for("gerencia entra directamente a Informes",<<~'JS')
      return document.querySelector('#access').hidden && !document.querySelector('#reports').hidden &&
        !document.querySelector('#desk').hidden && document.querySelector('#identity').textContent==='Gerencia ficticia' && !document.getElementById('branchName') &&
        document.querySelector('#reportName').value==='ventas' && !document.querySelector('#result').textContent.includes('Consultando')
    JS
  end
  def run_handoff
    db=Database.new(@dbfile)
    store=Store.new(db,{"operator"=>"Gerente de datos","role"=>"gerencia","location"=>"Sala de ensayo"})
    book=store.write("catalogo/alta",SecureRandom.uuid,{"code"=>"MAN-01","title"=>"Libro ficticio","author"=>"Autora de ensayo","price"=>1800})
    store.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reference"=>"Handoff","reason"=>"Fixture","lines"=>[{"book"=>book["id"],"quantity"=>2}]})
    @web.go(@origin+"/caja?tarea=1")
    @web.type("#token",@cash+ENTER)
    wait_for("sesión de caja","return !document.querySelector('#workspace').hidden")
    @web.type("#cash","20"+ENTER)
    wait_for("turno abierto","return !document.querySelector('#checkout').hidden")
    @web.type("#q","MAN-01"+ENTER)
    wait_for("carrito de caja","return document.querySelector('#itemCount').textContent==='1 ejemplar'")
    @web.click(".hold-link")
    wait_for("apartados con cuenta de caja","return location.hash==='#apartados' && !document.querySelector('#desk').hidden && document.querySelector('#identity').textContent.includes('Caja ficticia')")
    @web.click(".global-nav [href='/gestion#informes']")
    gate
    @web.type("#credential","mal-ensayo"+ENTER)
    wait_for("rechazo de clave inválida","return document.querySelector('#message').textContent.includes('Acceso requerido')")
    @web.type("#credential",@cash+ENTER)
    wait_for("rechazo del puesto incorrecto","return document.querySelector('#message').textContent.includes('no tiene acceso a Informes')")
    gate
    sign_manager
    # The prior history entry belonged to the cashier. Returning to it must end the management handoff.
    @web.js("history.back()")
    wait_for("volver al puesto anterior sin permisos heredados",<<~'JS')
      return location.hash==='#apartados' && !document.querySelector('#desk').hidden &&
        document.querySelector('#identity').textContent.includes('Caja ficticia') &&
        !document.querySelector('#tabs [data-panel=reports]') && !document.querySelector('#result').textContent
    JS
    @web.js("history.forward()")
    gate
    sign_manager
    @web.click("#gestionLogout")
    gate
    @web.js("history.back()")
    wait_for("volver a apartados","return location.hash==='#apartados' && !document.querySelector('#desk').hidden")
    @web.js("history.forward()")
    gate
    sign_manager
    @web.click(".global-nav [href='/caja']")
    wait_for("caja y carrito originales",<<~'JS')
      return location.pathname==='/caja' && !document.querySelector('#workspace').hidden &&
        document.querySelector('#cashIdentity').textContent.includes('Caja ficticia') &&
        document.querySelector('#turn').textContent.includes('Turno abierto') &&
        document.querySelector('#itemCount').textContent==='1 ejemplar' && document.querySelector('#total').textContent==='$18.00' &&
        document.querySelector('#desk').hidden && !document.querySelector('#result').textContent
    JS
    @web.js("history.back()")
    gate
    @web.js("history.forward()")
    @web.click("#charge")
    wait_for("venta de caja","return !document.querySelector('#ticket').hidden")
    row=db.one("SELECT t.cashier,s.total FROM sales s JOIN shifts t ON t.id=s.shift")
    assert(row=={"cashier"=>"Caja ficticia","total"=>1800},"venta atribuida a caja original")
    assert(db.one("SELECT COUNT(*) AS n FROM shifts WHERE closed IS NULL")["n"]==1,"el relevo conservó el turno")
    secrets=@web.js("return [JSON.stringify(localStorage),JSON.stringify(sessionStorage),location.href,JSON.stringify(history.state)].join(' ')")
    assert(!secrets.include?(@manager) && !secrets.include?(@cash),"credenciales limitadas a memoria")
    puts "Relevo, regreso por historial, salida de gerencia y cobro con el turno original verificados."
  ensure
    db.close if db
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-cambio-cuenta-"){|tmp| AccountHandoffRehearsal.new(tmp,tmp).run{|suite,_|suite.run_handoff}}
end
