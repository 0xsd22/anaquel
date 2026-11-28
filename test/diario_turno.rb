require "minitest/autorun"
require "tmpdir"
require_relative "../app"

class ShiftJournalTest < Minitest::Test
  Request=Struct.new(:request_method,:path,:query,:headers){def [](key);headers[key];end}
  Response=Struct.new(:status,:body,:headers){def []=(key,v);headers[key]=v;end}
  FIELDS=%w[at folio tipo efectivo tarjeta tarjeta_tipo importe motivo].freeze
  def setup
    @dir=Dir.mktmpdir("anaquel-diario-")
    @path=File.join(@dir,"journal.sqlite")
    @db=Database.new(@path);@db.setup
    @actors={}
    %w[caja gerencia contabilidad almacen].each{|role|account(role,role,"Sala")}
    account("otra","contabilidad","Otra sucursal")
    @cash=Store.new(@db,@actors.fetch(Digest::SHA256.hexdigest("caja")))
    @manager=Store.new(@db,@actors.fetch(Digest::SHA256.hexdigest("gerencia")))
    @shift=write(@cash,"turnos/abrir",{"opening"=>10_000}).dig("turno","id")
    @app=App.new(@path,@actors)
  end

  def teardown
    @db&.close;FileUtils.remove_entry(@dir)
  end
  def account(token,role,location)
    @actors[Digest::SHA256.hexdigest(token)]={"operator"=>token,"role"=>role,"location"=>location}
  end
  def write(store,action,body)
    store.write(action,SecureRandom.uuid,body)
  end
  def request(params={},token:"gerencia",status:200,path:"informes/fuentes/turno")
    q={"id"=>@shift}.merge(params)
    response=Response.new(200,nil,{})
    req=Request.new("GET","/api/v1/"+path,q,{"authorization"=>"Bearer "+token})
    @app.call(req,response)
    assert_equal status,response.status
    if status==200 && q["format"]=="csv"
      assert_equal "text/csv; charset=utf-8",response.headers.fetch("Content-Type")
      return CSV.parse(response.body,headers:true) if response.body.is_a?(String)
      assert_includes response.headers.fetch("Content-Disposition"),"attachment;"
      begin
        return CSV.parse(response.body.read.force_encoding("UTF-8"),headers:true)
      ensure
        response.body.close
      end
    end
    JSON.parse(response.body)
  end

  def test_slips_follow_only_their_own_card_entry_and_export_with_consent
    @book=write(@manager,"catalogo/alta",{"code"=>"REF01","title"=>"Libro de prueba","price"=>1000}).fetch("id")
    write(@manager,"inventario/documentos",{"kind"=>"recepcion","reason"=>"Ensayo","reference"=>"REF01","lines"=>[{"book"=>@book,"quantity"=>4}]})
    split={"efectivo"=>200,"tarjeta"=>800}
    receipt=write(@cash,"ventas",{"shift"=>@shift,"items"=>[{"book"=>@book,"quantity"=>3,"price"=>1000}],
      "payments"=>{"efectivo"=>600,"tarjeta"=>2400},"referencia_terminal"=>"000001234567","tarjeta_tipo"=>"debito"})
    returned={"shift"=>@shift,"sale"=>receipt.fetch("id"),"book"=>@book,"quantity"=>1,"reason"=>"Ensayo","payments"=>split}
    refund=write(@cash,"devoluciones",returned.merge("referencia_terminal"=>"-RE/001")).fetch("id")
    unreferenced=write(@cash,"devoluciones",returned).fetch("id")
    receipt_lines=request({},path:"ventas/"+receipt.fetch("id")).fetch("payments")
    refund_lines=request({"id"=>refund},path:"informes/fuentes/devolucion").fetch("payments")
    assert_equal [nil,"000001234567"],receipt_lines.map{|p|p["referencia_terminal"]}
    assert_equal [nil,"-RE/001"],refund_lines.map{|p|p["referencia_terminal"]}
    assert_nil request({"id"=>unreferenced},path:"informes/fuentes/devolucion")["payments"].last["referencia_terminal"]
    cols=%w[tipo medio centavos referencia_terminal]
    actual=request({},path:"informes/ventas",token:"contabilidad")
    assert_equal [
      ["venta","efectivo",600,nil],["venta","tarjeta",2400,"000001234567"],
      ["devolucion","efectivo",-200,nil],["devolucion","tarjeta",-800,"-RE/001"],
      ["devolucion","efectivo",-200,nil],["devolucion","tarjeta",-800,nil]
    ],actual.map{|r|r.values_at(*cols)}
    assert_equal [],request({},path:"informes/ventas",token:"otra")
    assert_equal ["-RE/001",nil],request({"pago"=>"mixto","ordenar"=>"referencia_terminal","direccion"=>"asc"}).fetch("movimientos").values_at(0,2).map{|r|r["referencia_terminal"]}
    request({"id"=>refund},path:"informes/fuentes/devolucion",token:"otra",status:409)
    request({},path:"informes/ventas",token:"almacen",status:403)
    %w[pagina completo].each do |scope|
      params={"format"=>"csv"}
      params["alcance"]="completo" if scope=="completo"
      refute_includes request(params,path:"informes/ventas").headers,"referencia_terminal"
      sheet=request(params.merge("incluir_terminal"=>"1"),path:"informes/ventas")
      assert_equal ["000001234567","'-RE/001"],sheet.map{|r|r["referencia_terminal"]}.compact
    end
    journal=request({"format"=>"csv","incluir_terminal"=>"1"})
    assert_equal FIELDS+["referencia_terminal"],journal.headers
    assert_equal ["000001234567","'-RE/001"],journal.map{|r|r["referencia_terminal"]}.compact
    same=write(@cash,"devoluciones",returned.merge("referencia_terminal"=>"000001234567")).fetch("id")
    query={"referencia_terminal"=>"000001234567"}
    hits=request(query,path:"informes/ventas")
    assert_equal [receipt.fetch("id"),same],hits.map{|row|row.fetch("documento")}
    assert_equal %w[tarjeta tarjeta],hits.map{|row|row.fetch("medio")}
    assert_equal [0,1600,1600,2],request(query,path:"informes/ventas/resumen").values_at("efectivo","tarjeta","neto","partidas")
    assert_empty request(query,path:"informes/ventas",token:"otra")
    assert_empty request({"referencia_terminal"=>"1234567"},path:"informes/ventas")
    assert_empty request({"referencia_terminal"=>"-re/001"},path:"informes/ventas")
    assert_empty request(query.merge("desde"=>"2000-01-01","hasta"=>"2000-01-01"),path:"informes/ventas")
    request({"referencia_terminal"=>"4000 0000 0000 0002"},path:"informes/ventas",status:409)
    sheet=request(query.merge("format"=>"csv","alcance"=>"completo","incluir_terminal"=>"1"),path:"informes/ventas")
    assert_equal hits.map{|r|r["documento"]},sheet.map{|r|r["documento"]}
    assert_equal ["000001234567","000001234567"],sheet.map{|r|r["referencia_terminal"]}
    empty=request({"format"=>"csv","alcance"=>"completo","incluir_terminal"=>"1","referencia_terminal"=>"SIN-FOLIO"},path:"informes/ventas")
    assert_empty empty
    assert_includes empty.headers,"referencia_terminal"
  end
  def sale(units,payments,card=nil)
    body={"shift"=>@shift,"items"=>[{"book"=>@book,"quantity"=>units,"price"=>1000}],"payments"=>payments}
    body["tarjeta_tipo"]=card if card
    write(@cash,"ventas",body).fetch("id")
  end

  def test_document_totals_partial_refund_of_a_prior_shift_and_tender_filters
    @book=write(@manager,"catalogo/alta",{"code"=>"DIARIO","title"=>"Libro de ensayo","price"=>1000}).fetch("id")
    write(@manager,"inventario/documentos",{"kind"=>"recepcion","reason"=>"Ensayo","reference"=>"D","lines"=>[{"book"=>@book,"quantity"=>20}]})
    earlier=@shift
    original=sale(3,{"efectivo"=>1200,"tarjeta"=>1800},"credito")
    write(@cash,"turnos/cerrar",{"shift"=>earlier,"counted"=>11_200})
    @shift=write(@cash,"turnos/abrir",{"opening"=>10_000}).dig("turno","id")
    refund=write(@cash,"devoluciones",{"shift"=>@shift,"sale"=>original,"book"=>@book,"quantity"=>1,"payments"=>{"efectivo"=>400,"tarjeta"=>600},"reason"=>"Devolución de una unidad"}).fetch("id")
    mixed=sale(1,{"efectivo"=>250,"tarjeta"=>750},"debito")
    cash=sale(1,{"efectivo"=>1000});card=sale(1,{"tarjeta"=>1000})
    incoming=write(@cash,"turnos/efectivo",{"shift"=>@shift,"direction"=>"entrada","amount"=>500,"reason"=>"Fondo adicional"}).fetch("id")
    outgoing=write(@cash,"turnos/efectivo",{"shift"=>@shift,"direction"=>"salida","amount"=>350,"reason"=>"Retiro parcial"}).fetch("id")
    write(@cash,"turnos/cerrar",{"shift"=>@shift,"counted"=>11_000})
    amounts={refund=>["devolucion",-400,-600,"credito",-1000],mixed=>["venta",250,750,"debito",1000],cash=>["venta",1000,0,nil,1000],
      card=>["venta",0,1000,nil,1000],incoming=>["movimiento_efectivo",500,0,nil,500],outgoing=>["movimiento_efectivo",-350,0,nil,-350]}
    {"todos"=>amounts.keys,"mixto"=>[refund,mixed],"efectivo"=>[cash],"tarjeta"=>[card],"caja"=>[incoming,outgoing],
      "entrada"=>[incoming],"retiro"=>[outgoing],"cobros_efectivo"=>[mixed,cash],"reembolsos_efectivo"=>[refund]}.each do |filter,ids|
      page=request({"pago"=>filter,"ordenar"=>"importe","direccion"=>"asc"},token:"contabilidad")
      rows=page.fetch("movimientos")
      assert_equal ids.sort,rows.map{|r|r.fetch("folio")}.sort
      csv=request({"pago"=>filter,"ordenar"=>"importe","direccion"=>"asc","format"=>"csv"},token:"contabilidad")
      assert_equal rows.map{|r|r.fetch("folio")},csv.map{|r|r.fetch("folio")}
      assert_equal rows.sort_by{|r|r.values_at("importe","folio","tipo")},rows
      rows.each{|r|assert_equal amounts.fetch(r["folio"]),r.values_at("tipo","efectivo","tarjeta","tarjeta_tipo","importe")}
      assert_equal({"apuntes"=>ids.size,"efectivo"=>ids.sum{|id|amounts.fetch(id)[1]},"tarjeta"=>ids.sum{|id|amounts.fetch(id)[2]}},page["seleccion"])
      assert_equal [11_000,0],page.values_at("esperado","diferencia")
      assert_nil page["siguiente"]
    end
    assert_equal [original],request({"id"=>earlier}).fetch("movimientos").map{|r|r["folio"]}
    empty=request({"id"=>earlier,"pago"=>"caja"})
    assert_equal [],empty.fetch("movimientos")
    assert_equal({"apuntes"=>0,"efectivo"=>0,"tarjeta"=>0},empty.fetch("seleccion"))
    assert_equal FIELDS,request({"id"=>earlier,"pago"=>"caja","format"=>"csv"}).headers
  end

  def test_every_csv_row_ties_signed_values_and_textual_formula_prefixes
    time="2026-01-01T12:00:00.000000Z";reasons=["=1+1","+12","@SUM(1)","-7","  =1","Texto, con coma"]
    entries=503.times.map do |i|
      [format("MOV-%04d",i),i.even? ? -175 : 85,reasons[i%reasons.size]]
    end
    @db.transaction do
      entries.reverse_each{|id,amount,reason|@db.rows("INSERT INTO cash_entries VALUES(?,?,?,?,?,?)",id,@shift,time,"caja",reason,amount)}
    end
    params={"pago"=>"caja","ordenar"=>"at","direccion"=>"desc"}
    total={"apuntes"=>entries.size,"efectivo"=>entries.sum{|r|r[1]},"tarjeta"=>0}
    (0..550).step(50) do |start|
      page=request(params.merge("offset"=>start.to_s))
      slice=entries.slice(start,50)||[]
      assert_equal slice.map(&:first),page.fetch("movimientos").map{|r|r.fetch("folio")}
      assert_equal total,page.fetch("seleccion")
      assert_equal start+50,page.fetch("siguiente") if start+50<entries.size
      assert_nil page["siguiente"] if start+50>=entries.size
    end
    sheet=request(params.merge("format"=>"csv"))
    assert_equal FIELDS,sheet.headers
    expected=entries.map do |id,amount,reason|
      protected_reason=reason.lstrip.start_with?("=","+","@","-") ? "'"+reason : reason
      [time,id,"movimiento_efectivo",amount.to_s,"0",nil,amount.to_s,protected_reason]
    end
    assert_equal expected,sheet.map(&:fields)
    assert_equal entries.size,sheet["folio"].uniq.size
    assert_equal total["efectivo"],sheet["efectivo"].sum{|n|Integer(n)}
    mixed=request({"pago"=>"mixto","format"=>"csv"})
    assert_equal 0,mixed.length;assert_equal FIELDS,mixed.headers
  end

  def test_roles_branch_invalid_params_and_hidden_unknown_shift
    %w[almacen caja].each do |role|
      [nil,"csv"].each{|format|request({"format"=>format},token:role,status:403)}
    end
    [nil,"csv"].each do |format|
      unavailable=request({"format"=>format},token:"otra",status:409)
      assert_equal unavailable,request({"format"=>format,"id"=>"inexistente"},token:"otra",status:409)
    end
    [{"pago"=>"credito"},{"ordenar"=>"desconocido"},{"direccion"=>"later"},{"format"=>"csv","offset"=>"50"},{"offset"=>"-1"}].each{|params|request(params,status:409)}
  end
end
