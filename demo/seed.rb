require_relative "store"

module DemoSeed
  LOCATION = "Librería de ejemplo"
  ROLES = {"gerencia"=>"Gerencia", "caja"=>"Caja", "almacen"=>"Almacén", "contabilidad"=>"Contabilidad", "compras_agente"=>"Agente de compras"}.freeze
  def self.actor(role)
    {"operator"=>"Demo · #{ROLES.fetch(role)}", "role"=>role, "location"=>LOCATION}
  end

  def self.populate(path)
    raise "The demo requires a new local database" if File.exist?(path) || path.include?("://")
    File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0600) {}
    db=Database.new(path)
    begin
      db.setup
      Fiscal::Queue.setup_schema(db)
      manager=Store.new(db,actor("gerencia"))
      clock=Time.now.utc-90*86400
      manager.define_singleton_method(:now){clock.iso8601(6)}
      write=->(route,body){manager.write(route,SecureRandom.uuid,body)}
      titles=["El jardín de las horas","Atlas de ciudades imaginarias","La casa de papel azul",
        "Pequeñas constelaciones","El oficio de escuchar","Un verano en la biblioteca",
        "Mapas del silencio","Historias para días de lluvia","El bosque de los números",
        "Cuaderno de viajes inventados","Cocina de otro planeta","La música de las ventanas"]
      books=Array.new(48) do |i|
        price=14900+(i%12)*1500
        title=titles[i%12]+(i<12 ? "" : " · Volumen #{i/12+1}")
        id=write.call("catalogo/alta",{"code"=>format("ANA-%03d",i+1),"title"=>title,
          "author"=>"Autor de ejemplo #{i%12+1}","price"=>price,"cost"=>price/2}).fetch("id")
        db.rows("INSERT INTO book_publishers VALUES(?,?,?)",id,"ED-#{i%4}","Editorial ficticia #{i%4+1}")
        db.rows("INSERT INTO book_categories VALUES(?,?,?)",id,"CAT-#{i%4}",%w[Narrativa Ensayo Infantil Viajes][i%4])
        db.rows("INSERT INTO book_business_source(book,area,subcategory,rule) VALUES(?,?,?,?)",id,"libreria",%w[Narrativa Ensayo Infantil Viajes][i%4],"synthetic-demo")
        write.call("inventario/documentos",{"kind"=>"recepcion","reference"=>"ANA-ENTRADA-#{i}",
          "reason"=>"Inventario ficticio de demostración","lines"=>[{"book"=>id,"quantity"=>60+i}]})
        {"id"=>id,"price"=>price}
      end
      sales=[]
      30.times do |day|
        clock=Time.now.utc-(29-day)*86400
        shift=write.call("turnos/abrir",{"opening"=>50000}).fetch("turno").fetch("id")
        cash=50000
        (4+day%5).times do |i|
          b=books[(day*3+i)%books.length]
          quantity=1+i%2; total=b["price"]*quantity
          medium=i.even? ? "efectivo" : "tarjeta"
          body={"shift"=>shift,"items"=>[{"book"=>b["id"],"quantity"=>quantity,"price"=>b["price"]}],"payments"=>{medium=>total}}
          body["tarjeta_tipo"]="debito" if medium=="tarjeta"
          sale=write.call("ventas",body)
          sales<<sale
          cash+=total if medium=="efectivo"
          if day==29 && i==0
            write.call("devoluciones",{"shift"=>shift,"sale"=>sale.fetch("id"),"book"=>b["id"],"quantity"=>1,
              "reason"=>"Devolución ficticia de demostración","payments"=>{"efectivo"=>b["price"]}})
            cash-=b["price"]
          end
        end
        write.call("turnos/cerrar",{"shift"=>shift,"counted"=>cash})
      end
      clock=Time.now.utc
      # Useful filter and replenishment examples, with auditable stock changes.
      books.last(3).each_with_index do |book,i|
        current=db.one("SELECT quantity FROM stock WHERE book=? AND location=?",book["id"],LOCATION).fetch("quantity")
        write.call("inventario/documentos",{"kind"=>"ajuste","reference"=>"ANA-CONTEO-DEMO-#{i}",
          "reason"=>"Ejemplo ficticio de existencias bajas","lines"=>[{"book"=>book["id"],"delta"=>i-current}]})
      end
      write.call("ubicaciones",{"name"=>"Bodega de ejemplo"})
      books.first(4).each_with_index do |book,i|
        write.call("apartados",{"customer_ref"=>"Cliente ficticio #{i+1}","expires_at"=>(clock+(i+1)*86400).iso8601,
          "lines"=>[{"book"=>book["id"],"quantity"=>1}]})
        write.call("consignaciones/recibir",{"book"=>book["id"],"supplier"=>"Distribuidora ficticia #{i+1}",
          "reference"=>"ANA-CONS-#{i}","unit_due"=>book["price"]/2,"quantity"=>8})
      end
      3.times do |i|
        draft=write.call("compras/borradores",{"lines"=>books.slice(i*4,4).map{|b|{"book"=>b["id"],"quantity"=>10}}})
        next if i==2
        order=write.call("compras/pedidos",{"draft"=>draft.fetch("id"),"supplier"=>"Distribuidora ficticia #{i+1}"})
        if i==0
          write.call("compras/recepciones",{"purchase_order"=>order.fetch("id"),"reference"=>"ANA-RECEPCION-PARCIAL",
            "lines"=>books.first(4).map{|b|{"book"=>b["id"],"quantity"=>3}}})
        end
      end
      write.call("catalogo/descuentos",{"book"=>books.last["id"],"price"=>books.last["price"]-2500,
        "starts"=>(clock-3600).iso8601,"ends"=>(clock+7*86400).iso8601,"reason"=>"Semana de lecturas · promoción ficticia"})
      sales.last(3).each do |sale|
        write.call("facturacion/solicitudes",{"venta"=>sale.fetch("id"),"receptor"=>{
          "rfc"=>"XAXX010101000","nombre"=>"CLIENTE FICTICIO DEMO","cp"=>"06000","regimen"=>"616","uso"=>"S01"}})
      end
      {books:books.length,sales:sales.length,holds:4,consignments:4,purchase_orders:2,invoice_requests:3}
    ensure
      db.close
    end
  end
end
