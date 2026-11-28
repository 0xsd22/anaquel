require_relative "mesa_operaciones_navegador"

class MesaLotsCheck < MesaOperationCheck
  def initialize(tmp,output)
    super
    @staff={}
    %w[almacen contabilidad].each do |role|
      key=SecureRandom.hex(24);@staff[role]=key
      @actors[Digest::SHA256.hexdigest(key)]={operator:"Puesto "+role,role:role,location:"Sala de ensayo"}
    end
  end
  def login(role)
    @web.go(@origin+"/app/consignaciones?vista=lotes")
    @web.until_js("inicio de sesión","return !document.querySelector('#signin').hidden")
    @web.type("#key",@staff.fetch(role)+ENTER)
    sees("Lotes de la operación actual",".prop-workspace")
  end
  def lot_form(id,name)
    "dialog[data-lotes] form[data-lot-action='"+id+"'] [name='"+name+"']"
  end
  def exercise
    db=Database.new(@dbfile)
    svc=Store.new(db,{"role"=>"gerencia","operator"=>"Gerencia ficticia","location"=>"Sala de ensayo"})
    write=->(path,h){svc.write(path,SecureRandom.uuid,h)}
    book=write.call("catalogo/alta",{"code"=>"ENS-LOT","title"=>"Lote de ensayo","author"=>"Editorial","price"=>1000}).fetch("id")
    shift=write.call("turnos/abrir",{"opening"=>0}).fetch("turno").fetch("id")
    dialog="dialog[data-lotes]"
    login("almacen")
    click_text(".prop-board","Recibir lote")
    @web.type(dialog+" [name=q]","ENS-LOT"+ENTER)
    click_text(dialog,"Seleccionar")
    @web.type(dialog+" [name=supplier]","Editorial ficticia");@web.type(dialog+" [name=reference]","REM-LOT")
    @web.type(dialog+" [name=quantity]","4");@web.type(dialog+" [name=unit_due]","6.25")
    click_text(dialog,"Registrar recepción");sees("Recepción registrada",dialog);sees("Historial del lote",dialog)
    lot=db.one("SELECT id,received,unit_due FROM consignment_lots WHERE reference='REM-LOT'")
    assert(lot && lot.values_at("received","unit_due")==[4,625],"lote de cuatro ejemplares a $6.25")
    click_text(dialog,"Devolver al proveedor")
    @web.type(lot_form("devolver","quantity"),"1");@web.type(lot_form("devolver","reference"),"DEV-1")
    click_text(dialog,"Devolver ejemplares al proveedor");sees("Devolución registrada",dialog)
    click_text(dialog,"Cerrar")
    sale=write.call("ventas",{"shift"=>shift,"items"=>[{"book"=>book,"quantity"=>2,"price"=>1000}],"payments"=>{"efectivo"=>2000}})
    @web.go(@origin+"/app/consignaciones?vista=lotes")
    click_text(".prop-board","Lote de ensayo");sees("Historial del lote",dialog)
    assert(@web.js("return !Array.from(document.querySelectorAll('dialog[data-lotes] button')).some(b=>b.textContent==='Liquidar ventas')"),"almacén carece de liquidación")
    click_text(dialog,"Cerrar");@web.click("#account");@web.click("#signout")
    @web.until_js("salida de almacén","return document.querySelector('#signin')?.hidden===false")
    login("contabilidad");click_text(".prop-board","Lote de ensayo");sees("Historial del lote",dialog)
    assert(@web.js("return !Array.from(document.querySelectorAll('dialog[data-lotes] button')).some(b=>b.textContent==='Devolver al proveedor') && !Array.from(document.querySelectorAll('.prop-board button')).some(b=>b.textContent==='Recibir lote')"),"contabilidad carece de recepción y devolución")
    click_text(dialog,"Liquidar ventas")
    @web.type(lot_form("liquidar","quantity"),"2");@web.type(lot_form("liquidar","reference"),"LIQ-2")
    click_text(dialog,"Liquidar ventas");sees("Liquidación registrada · $12.50",dialog)
    click_text(dialog,"Cerrar")
    write.call("devoluciones",{"shift"=>shift,"sale"=>sale["id"],"book"=>book,"quantity"=>1,"payments"=>{"efectivo"=>1000},"reason"=>"Devolución de ensayo"})
    @web.go(@origin+"/app/consignaciones?vista=lotes")
    click_text(".prop-board","Lote de ensayo");sees("Crédito a favor",dialog)
    click_text(dialog,"Registrar crédito")
    @web.type(lot_form("liquidar","quantity"),"1");@web.type(lot_form("liquidar","reference"),"NC-1")
    click_text(dialog,"Registrar crédito");sees("Crédito registrado",dialog)
    assert(svc.lot_detail(lot["id"]).values_at("received","on_hand","net_sold","settled","pending_cents")==[4,2,1,1,0],"saldo físico y financiero reconciliado")
    @web.until_js("diario del lote completo","return document.querySelectorAll('dialog[data-lotes] .mo-gridtable tbody tr').length===6")
    @web.click("dialog[data-lotes] [data-sort=quantity]")
    @web.until_js("diario ordenado por ejemplares descendentes","return document.querySelector('dialog[data-lotes] th[aria-sort=descending] button[data-sort=quantity]') && document.querySelector('dialog[data-lotes] tbody tr td:nth-child(3)').textContent==='4'")
    @web.click("dialog[data-lotes] [data-sort=quantity]")
    @web.until_js("crédito al principio en orden ascendente","return document.querySelector('dialog[data-lotes] th[aria-sort=ascending] button[data-sort=quantity]') && document.querySelector('dialog[data-lotes] tbody tr td:nth-child(3)').textContent==='-1'")
    ledger=svc.lot_events(lot["id"],0)
    assert(ledger.map{|e|[e["kind"],e["quantity"]]}.sort==[["recepcion",4],["devolucion_proveedor",1],["venta",2],["liquidacion",2],["devolucion_cliente",1],["liquidacion",-1]].sort,"seis movimientos trazables")
    assert(@web.js("return location.pathname==='/app/consignaciones'"),"operaciones en la nueva mesa")
    puts "Consignación verificada con almacén y contabilidad: 4 recibidos, 1 devuelto al proveedor, 2 vendidos, 1 devolución de cliente, liquidación $12.50 y crédito $6.25."
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  Dir.mktmpdir("anaquel-mesa-lotes-"){|tmp|MesaLotsCheck.new(tmp,tmp).run{|suite,_|suite.exercise}}
end
