require_relative "../bin/ensayo_navegador"
require_relative "../store"

class InventorySourcesBrowser < BrowserRehearsal
  def fixture
    db=Database.new(@dbfile)
    begin
      s=Store.new(db,{"operator"=>"Almacén de ensayo","role"=>"gerencia","location"=>"Sala de ensayo"})
      write=->(route,body){s.write(route,SecureRandom.uuid,body)}
      book=write.call("catalogo/alta",{"code"=>"DOC-FUENTE","title"=>"Libro de ensayo","author"=>"Autor de ensayo","price"=>2300})["id"]
      write.call("ubicaciones",{"name"=>"Destino de ensayo"})
      lines=[{"book"=>book,"quantity"=>2}]
      draft=write.call("compras/borradores",{"lines"=>lines})
      po=write.call("compras/pedidos",{"draft"=>draft["id"],"supplier"=>"Editorial de ensayo"})
      receipt=write.call("compras/recepciones",{"purchase_order"=>po["id"],"reference"=>"Remisión de ensayo","lines"=>lines})
      transfer=write.call("inventario/documentos",{"kind"=>"traslado","reference"=>"Traslado de ensayo","reason"=>"Envío a destino","destination"=>"Destino de ensayo","lines"=>lines})
      count=write.call("inventario/documentos",{"kind"=>"conteo","reference"=>"Estante de ensayo","reason"=>"Recuento de prueba","lines"=>[{"book"=>book,"expected"=>0,"quantity"=>0}]})
      # A previously recorded lot has its original movement and references even after retirement.
      lot,stamp=SecureRandom.uuid,"2025-01-08T12:00:00.000000Z"
      db.transaction do
        db.rows("INSERT INTO consignment_lots VALUES(?,?,?,?,?,?,?,?,?,0,0)",lot,s.location,"Consignador de ensayo","Lote de ensayo",book,800,stamp,2,2)
        db.rows("INSERT INTO consignment_events VALUES(?,?,?,?,?,?,?,?,NULL,NULL)",SecureRandom.uuid,lot,"recepcion",lot,"Lote de ensayo",s.operator,stamp,2)
        db.rows("INSERT INTO movements VALUES(?,?,?,?,?,?,?,?)",SecureRandom.uuid,book,s.location,2,"consignacion_recepcion",lot,s.operator,stamp)
        db.rows("UPDATE stock SET quantity=quantity+2 WHERE book=? AND location=?",book,s.location)
      end
      {receipt:receipt["documento"],transfer:transfer["id"],lot:lot,count:count["id"]}
    ensure
      db.close
    end
  end
  def open_document(id)
    @web.until_js("folio de origen",<<~'JS',id)
      const b=Array.from(document.querySelectorAll('#sourceContent button[data-source="inventario"]')).find(b=>b.textContent===arguments[0]);
      if(!b)return false;b.setAttribute('data-ensayo', 'abrir');return true;
    JS
    @web.click('#sourceContent button[data-ensayo="abrir"]')
  end
  def verify_text(*strings)
    @web.until_js("datos de la fuente",<<~'JS',strings)
      const s=document.querySelector('#sourceContent').innerText;
      return arguments[0].every(t=>s.includes(t));
    JS
  end
  def verify_flow
    ids=fixture
    @web.go(@origin+"/gestion?tarea=1#inventario")
    @web.type("#credential",@manager+ENTER)
    @web.until_js("selección de inventario","return !!document.querySelector('#items button.book-link')")
    @web.click("#items button.book-link")
    @web.click("#stockSource")
    open_document(ids[:count])
    verify_text("Estante de ensayo","Saldo al contar","Ejemplares contados","Diferencia")
    assert(@web.js("return [...document.querySelector('#sourceContent tbody tr').cells].slice(-3).every(cell=>cell.textContent==='0')"),"conteo de cero sin diferencia")
    @web.click("#sourceBack")
    open_document(ids[:transfer])
    verify_text("Traslado de ensayo","Envío a destino","Destino de ensayo","Almacén de ensayo","-2")
    @web.click("#sourceBack")
    open_document(ids[:receipt])
    verify_text("Remisión de ensayo","Editorial de ensayo","Recepción de pedido")
    @web.click('#sourceContent button[data-source="pedido"]')
    verify_text("Partidas del pedido","Recibidas","Remisión de ensayo")
    @web.click("#sourceBack")
    verify_text("Partidas del documento")
    @web.click("#sourceBack")
    open_document(ids[:lot])
    verify_text("Consignador de ensayo","Lote de ensayo")
    assert(@web.js("return !document.querySelector('#sourceContent [data-source=lote]')"),"el comprobante conserva el origen sin abrir un módulo operativo")
  end
end

if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-fuentes-inventario-") do |tmp|
    InventorySourcesBrowser.new(tmp,tmp).run do |suite,version|
      suite.verify_flow
      puts "Traslado, recepción con pedido y lote en consignación verificados en #{version}."
    end
  end
end
