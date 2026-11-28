require "minitest/autorun"
require "csv"
require "stringio"
require "tmpdir"
require_relative "../store"

class DailyGlobalReviewTest < Minitest::Test
  DAY="2024-02-29"
  AT="2024-03-01T02:01:00Z"
  FINISH="2024-03-01T06:00:00Z"
  DATA=["RFC-ENSAYO","NOMBRE SINTETICO RESERVADO","99999","601","G01"].freeze

  def setup
    @db=Database.new(":memory:")
    @db.setup
    @store=actor("contabilidad")
    @book=SecureRandom.uuid
    @db.rows("INSERT INTO books VALUES(?,NULL,'0001','Ejemplo','',100,NULL)",@book)
    @closed=shift("Centro",true)
    @open=shift("Centro",false)
    @other=shift("Otra",true)
  end

  def teardown
    @db.close
  end

  def actor(role,location="Centro")
    Store.new(@db,{"role"=>role,"operator"=>"Persona","location"=>location})
  end

  def shift(location,closed)
    id=SecureRandom.uuid
    @db.rows("INSERT INTO shifts(id,cashier,location,opened,opening,closed) VALUES(?,?,?,'2024-02-01T00:00:00Z',0,?)",id,id,location,(FINISH if closed))
    id
  end

  def sale(shift:@closed,id:SecureRandom.uuid,total:100,price:total,cash:total,card:0,subtype:nil,at:AT)
    @db.rows("INSERT INTO sales VALUES(?,?,?,?)",id,shift,at,total)
    @db.rows("INSERT INTO sale_lines VALUES(?,?,'Ejemplo','0001',?,NULL,1)",id,@book,price)
    @db.rows("INSERT INTO payments VALUES(?,'efectivo',?)",id,cash) unless cash.zero?
    @db.rows("INSERT INTO payments VALUES(?,'tarjeta',?)",id,card) unless card.zero?
    @db.rows("INSERT INTO sale_card_types VALUES(?,'tarjeta',?)",id,subtype) if subtype
    id
  end

  def refund(parent,at:,cash:100,card:0,shift:@closed)
    id=SecureRandom.uuid
    @db.rows("INSERT INTO refunds VALUES(?,?,?,?,1,100,?,'Ensayo')",id,shift,parent,@book,at)
    @db.rows("INSERT INTO refund_payments VALUES(?,'efectivo',?)",id,cash) unless cash.zero?
    @db.rows("INSERT INTO refund_payments VALUES(?,'tarjeta',?)",id,card) unless card.zero?
    id
  end

  def request(sale,location="Centro")
    id=SecureRandom.uuid
    @db.rows("INSERT INTO invoice_requests VALUES(?,?,?,?,'Ensayo',?,?,?,?,?)",id,sale,location,AT,*DATA)
    id
  end

  def review(options={},offset=0)
    @store.daily_global_review({"dia"=>DAY}.merge(options),offset)
  end

  def csv_rows(options={})
    out=StringIO.new
    @store.daily_global_review({"dia"=>DAY}.merge(options),0,csv:CSV.new(out))
    CSV.parse(out.string,headers:true)
  end

  def test_sucursal_date_refunds_and_reconciliation
    before=sale(at:"2024-02-29T05:59:59.999999Z",cash:0,card:100,subtype:"debito")
    first=sale(at:"2024-02-29T06:00:00Z",cash:50,card:50,subtype:"credito")
    future=sale
    pending=sale
    q=request(pending)
    untyped=sale(cash:0,card:100)
    other=sale(shift:@other)
    badlink=refund(other,at:AT)
    day_return=refund(before,at:"2024-03-01T05:59:59.999999Z",cash:0,card:100)
    late_return=refund(future,at:FINISH)
    zero=sale(total:0)
    open=sale(shift:@open)
    mismatch=sale(total:100,price:90,cash:80)
    another=sale(cash:120)
    end_sale=sale(at:FINISH)
    report=review
    rows=report.fetch("filas").to_h{|r|[r.fetch("folio"),r]}
    assert_equal [first,future,pending,untyped,badlink,day_return,zero,open,mismatch,another].sort,rows.keys.sort
    assert_equal ["candidatos",50,50],rows.fetch(first).values_at("grupo","efectivo_centavos","credito_centavos")
    assert_equal ["individuales",q,"solicitud_pendiente"],rows.fetch(pending).values_at("grupo","solicitud","estado_fiscal")
    assert_equal ["revisar",1,["venta_con_devolucion"]],rows.fetch(future).values_at("grupo","devoluciones_relacionadas","motivos")
    assert_equal "devoluciones",rows.dig(badlink,"grupo")
    assert_nil rows.dig(badlink,"venta")
    assert_includes rows.dig(badlink,"motivos"),"vinculo_inconsistente"
    assert_equal [before,-100,-100,"devoluciones"],rows.fetch(day_return).values_at("venta","total_centavos","debito_centavos","grupo")
    assert_equal [0,0,100],rows.fetch(untyped).values_at("credito_centavos","debito_centavos","tarjeta_sin_tipo_centavos")
    assert_includes rows.dig(untyped,"motivos"),"tarjeta_sin_tipo"
    assert_equal ["importe_cero"],rows.dig(zero,"motivos")
    assert_equal ["turno_abierto"],rows.dig(open,"motivos")
    assert_equal %w[partidas_no_cuadran pagos_no_cuadran],rows.dig(mismatch,"motivos")
    assert_equal [700,-200,500,500,0,false,2],report.fetch("conciliacion").values_at("ventas_centavos","devoluciones_centavos",
      "neto_centavos","pagos_centavos","diferencia_centavos","cuadra","documentos_con_diferencia")
    assert_equal 1,report.dig("resumen","individuales","documentos")
    assert_equal 10,report.dig("resumen","todos","documentos")
    assert_equal [end_sale,late_return].sort,review({"dia"=>"2024-03-01"}).fetch("filas").map{|r|r.fetch("folio")}.sort
    assert_empty actor("gerencia","Desconocida").daily_global_review({"dia"=>DAY}).fetch("filas")
    %w[caja almacen compras_agente].each{|role|assert_raises(Forbidden){actor(role).daily_global_review({"dia"=>DAY})}}
    refute_includes report.to_s,DATA[0]
    refute_includes report.to_s,DATA[1]
    assert Time.iso8601(report.fetch("calculado_en")).utc?
  end

  def test_paging_export_filters_and_old_installation
    ids=57.times.map{sale}
    filtered=sale(shift:@open)
    @db.rows("DROP TABLE invoice_request_documents")
    @db.rows("DROP TABLE invoice_requests")
    @db.rows("DROP TABLE sale_card_types")
    query={"orden"=>"folio","direccion"=>"desc","grupo"=>"candidatos"}
    page=review(query)
    tail=review(query,50)
    assert_equal 50,page.fetch("siguiente")
    assert_nil tail.fetch("siguiente")
    assert_equal ids.sort.reverse,(page.fetch("filas")+tail.fetch("filas")).map{|r|r.fetch("folio")}
    assert_equal 58,page.dig("resumen","todos","documentos")
    csv=csv_rows(query)
    assert_equal FiscalGlobalDailyReview::HEADERS,csv.headers
    assert_equal ids.sort.reverse,csv.map{|r|r["folio"]}
    csv_groups=csv_rows({"orden"=>"grupo","direccion"=>"desc"})
    assert_equal filtered,csv_groups[0]["folio"]
    assert_equal ["revisar"]+["candidatos"]*57,csv_groups.map{|r|r["grupo"]}
    assert_raises(Invalid){review({"dia"=>"2024-02-30"})}
    assert_raises(Invalid){review({"dia"=>"2024-2-01"})}
    assert_raises(Invalid){review({"orden"=>"total; DROP TABLE sales"})}
    assert_raises(Invalid){review({"grupo"=>"invalido"})}
    assert_raises(Invalid){review({},-1)}
  end

  def test_duplicate_folios_cross_dates_excess_and_partial_worker
    original=sale
    one=refund(original,at:AT)
    refund(original,at:FINISH)
    overlap=sale
    @db.rows("DELETE FROM refund_payments WHERE refund=?",one)
    @db.rows("UPDATE refunds SET id=? WHERE id=?",overlap,one)
    @db.rows("INSERT INTO refund_payments VALUES(?,'efectivo',100)",overlap)
    separate=sale
    @db.rows("CREATE TABLE fiscal_test_invoices(sale text primary key,state text)")
    @db.rows("INSERT INTO fiscal_test_invoices VALUES(?,'timbrado')",separate)
    result=review
    collided=result.fetch("filas").select{|r|r["folio"]==overlap}
    assert_equal 2,collided.size
    assert collided.all?{|r|r["motivos"].include?("vinculo_inconsistente")}
    assert_includes collided.find{|r|r["tipo"]=="devolucion"}.fetch("motivos"),"partidas_no_cuadran"
    assert_equal ["revisar","por_verificar"],result.fetch("filas").find{|r|r["folio"]==separate}.values_at("grupo","estado_fiscal")
  end

  def test_csv_keeps_snapshot_across_a_concurrent_committed_request
    Dir.mktmpdir do |dir|
      path=File.join(dir,"corte.sqlite")
      reader=Database.new(path)
      writer=Database.new(path)
      begin
        reader.rows("PRAGMA journal_mode=WAL")
        reader.setup
        shift_id=SecureRandom.uuid
        sale_id=SecureRandom.uuid
        reader.rows("INSERT INTO shifts(id,cashier,location,opened,opening,closed) VALUES(?,'Caja','Centro',?,0,?)",shift_id,AT,FINISH)
        reader.rows("INSERT INTO sales VALUES(?,?,?,100)",sale_id,shift_id,AT)
        reader.rows("INSERT INTO books VALUES('p',NULL,'1','Ejemplo','',100,NULL)")
        reader.rows("INSERT INTO sale_lines VALUES(?,'p','Ejemplo','1',100,NULL,1)",sale_id)
        reader.rows("INSERT INTO payments VALUES(?,'efectivo',100)",sale_id)
        query={"dia"=>DAY,"orden"=>"grupo"}
        store=Store.new(reader,{"role"=>"gerencia","operator"=>"Cuenta","location"=>"Centro"})
        account_event=SecureRandom.uuid
        emitted=[]
        sink=Object.new
        sink.define_singleton_method(:<<) do |fields|
          emitted<<fields
          if emitted.size==1
            writer.rows("INSERT INTO invoice_requests VALUES(?,?,'Centro',?,'Cuenta',?,?,?,?,?)",account_event,sale_id,AT,*DATA)
          end
        end
        result=store.daily_global_review(query,0,csv:sink)
        assert_equal 1,result.dig("resumen","candidatos","documentos")
        assert_equal 0,result.dig("resumen","individuales","documentos")
        assert_equal "candidatos",emitted.last.first
        assert_equal account_event,store.daily_global_review(query).dig("filas",0,"solicitud")
      ensure
        writer.close
        reader.close
      end
    end
  end

  def attach(sale,request,state,original:nil,stamped:nil,proof:true)
    id=SecureRandom.uuid.upcase
    original||=%(<c:Comprobante xmlns:c="http://www.sat.gob.mx/cfd/4" Version="4.0" Folio="#{sale}" TipoDeComprobante="I" Moneda="MXN" Total="1.00" Sello="SELLO" Certificado="CERT" NoCertificado="000"><c:Emisor Rfc="EMISOR"/><c:Receptor Rfc="#{DATA[0]}" Nombre="#{DATA[1]}" DomicilioFiscalReceptor="#{DATA[2]}" RegimenFiscalReceptor="#{DATA[3]}" UsoCFDI="#{DATA[4]}"/></c:Comprobante>)
    stamped||=original.sub("</c:Comprobante>",%(<c:Complemento><t:TimbreFiscalDigital xmlns:t="http://www.sat.gob.mx/TimbreFiscalDigital" SelloCFD="SELLO" UUID="#{id}"/></c:Complemento></c:Comprobante>))
    sha=Digest::SHA256.hexdigest(original)
    stored=%w[timbrado cancelado].include?(state)
    @db.rows("INSERT INTO fiscal_test_invoices(sale,xml_sha,original_b64,state,uuid,stamped_b64) VALUES(?,?,?,?,?,?)",
      sale,sha,Base64.strict_encode64(original),state,(id if stored),(Base64.strict_encode64(stamped) if stored))
    @db.rows("INSERT INTO invoice_request_documents VALUES(?,?)",request,sha) if request && proof
    [original,stamped,id]
  end

  def test_worker_proof_and_original_read_verification
    require_relative "../fiscal/worker"
    Fiscal::Worker.setup_schema(@db)
    accepted=sale
    xml,_,uuid=attach(accepted,request(accepted),"timbrado")
    prepared=sale
    attach(prepared,request(prepared),"preparado")
    canceled=sale
    attach(canceled,request(canceled),"cancelado")
    orphan=sale
    attach(orphan,nil,"preparado")
    unattached=sale
    attach(unattached,request(unattached),"timbrado",proof:false)
    uncertain=sale
    attach(uncertain,request(uncertain),"timbrado_por_verificar")
    changed=sale
    attach(changed,request(changed),"preparado",original:xml.sub(accepted,changed).sub('Total="1.00"','Total="0.01"'))
    reused=sale
    attach(reused,request(reused),"preparado",original:xml.sub(accepted,SecureRandom.uuid))
    proof_only=sale
    @db.rows("INSERT INTO invoice_request_documents VALUES(?,?)",request(proof_only),"0"*64)
    other=sale
    request(other,"Otra")
    rows=review.fetch("filas").to_h{|r|[r.fetch("folio"),r]}
    assert_equal ["individuales","individual_timbrado"],rows.fetch(accepted).values_at("grupo","estado_fiscal")
    assert_equal ["individuales","individual_preparado"],rows.fetch(prepared).values_at("grupo","estado_fiscal")
    assert_equal ["revisar","cancelado"],rows.fetch(canceled).values_at("grupo","estado_fiscal")
    [orphan,unattached,uncertain,changed,reused,proof_only,other].each do |id|
      assert_equal ["revisar","por_verificar"],rows.fetch(id).values_at("grupo","estado_fiscal")
    end
    assert_nil rows.dig(other,"solicitud")
    refute_includes rows.to_s,uuid
    original=@db.one("SELECT stamped_b64 FROM fiscal_test_invoices WHERE sale=?",accepted).fetch("stamped_b64")
    @db.rows("UPDATE fiscal_test_invoices SET stamped_b64=? WHERE sale=?",Base64.strict_encode64(Base64.strict_decode64(original).sub(DATA[1],"OTRO")),accepted)
    assert_equal "revisar",review.fetch("filas").find{|r|r["folio"]==accepted}.fetch("grupo")
  end
end
