require "minitest/autorun"
require "tmpdir"
require "csv"
require "stringio"
require "fileutils"
require_relative "../store"

class GlobalBatchPreparationTest < Minitest::Test
  ACTION=FiscalGlobalBatches::PREPARE
  RECEIVER={"rfc"=>"URE180429TM6","nombre"=>"RECEPTOR DE ENSAYO","cp"=>"86991","regimen"=>"601","uso"=>"G01"}.freeze

  # The signer and transport are verified independently. This double records
  # their inputs while exercising native row locking, schema and API replay.
  class RecordingStore < Store
    attr_reader :frozen_tickets
    attr_accessor :fail_enqueue
    private
    def global_signing_configured?
      ENV["ANAQUEL_FACTURA_ENSAYO"]=="1"
    end

    def global_signed_bytes(id,day,form,tickets)
      @frozen_tickets=tickets
      JSON.generate([id,day.iso8601,form,tickets])
    end

    def enqueue_global_batch(_id)
      raise Invalid,"Cola de ensayo no disponible." if fail_enqueue
    end
  end

  def setup
    @old=ENV["ANAQUEL_FACTURA_ENSAYO"]
    ENV["ANAQUEL_FACTURA_ENSAYO"]="1"
    @tmp=Dir.mktmpdir("anaquel-global-preparar-","/tmp")
    @target=File.join(@tmp,"ensayo.sqlite")
    if ENV["ANAQUEL_GENERACION_PROBAR_PG"]=="1"
      require_relative "../bin/ensayo_postgres"
      @cluster=PostgresRehearsal.new(@tmp)
      @cluster.pg("initdb","-D",File.join(@tmp,"cluster"),"--auth-local=trust","--auth-host=reject","--locale=C","--encoding=UTF8")
      File.open(File.join(@tmp,"cluster","postgresql.conf"),"a"){|f|f.puts "listen_addresses=''","unix_socket_directories='#{@tmp}/socket'","unix_socket_permissions=0700","port=55439"}
      @cluster.pg("pg_ctl","-D",File.join(@tmp,"cluster"),"-l",File.join(@tmp,"postgres.log"),"-w","start")
      @cluster.pg("createdb","prueba_global")
      @target=@cluster.uri_for("prueba_global")
    end
    @db=Database.new(@target)
    @db.setup
    @manager=actor("gerencia")
    @account=actor("contabilidad")
    @book=write(@manager,"catalogo/alta",{"code"=>"PRUEBA","title"=>"Artículo de ensayo","price"=>100}).fetch("id")
    write(@manager,"inventario/documentos",{"kind"=>"recepcion","reference"=>"A1","reason"=>"Ensayo","lines"=>[{"book"=>@book,"quantity"=>50}]})
    @shift=write(@manager,"turnos/abrir",{"opening"=>0}).fetch("turno").fetch("id")
    @day=Time.now.strftime("%F")
  end

  def teardown
    @db&.close
    if @cluster && File.exist?(File.join(@tmp,"cluster","postmaster.pid"))
      @cluster.pg("pg_ctl","-D",File.join(@tmp,"cluster"),"-m","fast","-w","stop")
    end
    FileUtils.remove_entry(@tmp)
    @old ? ENV["ANAQUEL_FACTURA_ENSAYO"]=@old : ENV.delete("ANAQUEL_FACTURA_ENSAYO")
  end

  def actor(role,location="Sala",db=@db)
    RecordingStore.new(db,{"operator"=>"Persona","role"=>role,"location"=>location})
  end

  def write(actor,action,body,key=SecureRandom.uuid)
    actor.write(action,key,body)
  end

  def sell(qty=1,cash:qty*100,card:0,subtype:nil)
    body={"shift"=>@shift,"items"=>[{"book"=>@book,"quantity"=>qty,"price"=>100}],"payments"=>{"efectivo"=>cash}}
    body["payments"]["tarjeta"]=card if card>0
    body["tarjeta_tipo"]=subtype if subtype
    write(@manager,"ventas",body).fetch("id")
  end

  def close_shift
    write(@manager,"turnos/cerrar",{"shift"=>@shift,"counted"=>@manager.summary.fetch("esperado")})
  end

  def classify(revision=0,state="aprobada")
    body={"articulo"=>@book,"revision"=>revision,"estado"=>state,"referencia"=>"Ensayo"}
    body["clasificacion"]={"clave_prod_serv"=>"55101500","clave_unidad"=>"H87","iva"=>"16"} if state=="aprobada"
    write(@account,FiscalProductReviews::ACTION,body)
  end

  def prepare_body(*ids)
    {"dia"=>@day,"tickets"=>ids,"forma_pago"=>"01","referencia"=>"Cotejo de tickets"}
  end

  def test_batch_is_atomic_locked_idempotent_and_preserves_cancelled_or_refunded_members
    a=sell(2,cash:100,card:100,subtype:"debito")
    b=sell
    close_shift
    classify
    body=prepare_body(b,a)
    key=SecureRandom.uuid
    @account.fail_enqueue=true
    assert_raises(Invalid){write(@account,ACTION,body,key)}
    %w[fiscal_test_globals fiscal_test_global_sales].each{|table|assert_equal 0,@db.one("SELECT COUNT(*) AS n FROM "+table).fetch("n")}
    assert_nil @db.one("SELECT request_key FROM requests WHERE request_key=?",key)
    @account.fail_enqueue=false
    result=write(@account,ACTION,body,key)
    id=result.fetch("id")
    assert_equal ["Sala",2,300,"preparado",true,false],result.values_at("sucursal","cantidad_tickets","total_centavos","estado","original_disponible","timbrado_disponible")
    assert_equal result,write(@account,ACTION,body,key)
    assert_raises(Invalid){write(@account,ACTION,body)}
    assert_raises(Invalid){write(@account,ACTION,body.merge("referencia"=>"Otra"),key)}
    assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM audit_events WHERE action=?",ACTION).fetch("n")
    assert_equal 2,@db.one("SELECT COUNT(*) AS n FROM fiscal_test_global_sales").fetch("n")
    assert_equal [100,200],@account.frozen_tickets.map{|row|row[:lines].first.fetch(:lista_centavos)}.sort
    stored=@db.one("SELECT xml_sha,original_b64 FROM fiscal_test_globals WHERE id=?",id)
    assert_equal stored["xml_sha"],Digest::SHA256.hexdigest(Base64.strict_decode64(stored["original_b64"]))
    detail=@account.global_invoice_detail(id)
    assert_equal [a,b].sort,detail.fetch("tickets").map{|row|row.fetch("venta")}
    assert_equal [200,100,100],detail.fetch("tickets").find{|row|row["venta"]==a}.values_at("total_centavos","efectivo_centavos","debito_centavos")
    assert_equal [result],@account.global_invoice_batches({"dia"=>@day}).fetch("filas")
    refute_includes result.to_s,stored.fetch("original_b64")
    assert_equal [id],@account.daily_global_review({"dia"=>@day,"grupo"=>"globales"}).fetch("filas").map{|r|r.fetch("global_id")}.uniq
    assert_raises(Invalid){write(@manager,"facturacion/solicitudes",{"venta"=>a,"receptor"=>RECEIVER})}
    assert_raises(Forbidden){actor("caja").global_invoice_detail(id)}
    assert_raises(Invalid){actor("gerencia","Otra").global_invoice_detail(id)}
    assert_raises(Invalid){write(actor("gerencia","Otra"),ACTION,body,key)}
    assert_raises(Forbidden){write(actor("almacen"),ACTION,body,key)}
    shift=write(@manager,"turnos/abrir",{"opening"=>300}).fetch("turno").fetch("id")
    ref=write(@manager,"devoluciones",{"shift"=>shift,"sale"=>a,"book"=>@book,"quantity"=>1,"payments"=>{"efectivo"=>100},"reason"=>"Ensayo"})
    row=@account.daily_global_review({"dia"=>@day,"grupo"=>"devoluciones"}).fetch("filas").first
    assert_equal [ref.fetch("id"),a,id],row.values_at("folio","venta","global_id")
    assert_equal 300,@account.global_invoice_detail(id).fetch("total_centavos")
    csv=StringIO.new
    @account.daily_global_review({"dia"=>@day,"grupo"=>"globales"},0,csv:CSV.new(csv))
    assert_equal [id,id],CSV.parse(csv.string,headers:true).map{|record|record["global_id"]}
  end

  def test_only_closed_verified_local_positives_and_supported_dominant_tender
    a=sell(3,cash:100,card:200,subtype:"credito")
    b=sell
    body=prepare_body(a,b)
    assert_raises(Invalid){write(@account,ACTION,body)}
    close_shift
    assert_raises(Invalid){write(@account,ACTION,body)}
    body=body.merge("forma_pago"=>"04")
    assert_raises(FiscalProductUnmapped){write(@account,ACTION,body)}
    classify
    classify(1,"retirada")
    assert_raises(FiscalProductUnmapped){write(@account,ACTION,body)}
    classify(2)
    assert_raises(Invalid){write(@account,ACTION,body.merge("dia"=>(Date.iso8601(@day)-1).iso8601))}
    assert_raises(Invalid){write(@account,ACTION,body.merge("tickets"=>[a,a]))}
    assert_raises(Invalid){write(@account,ACTION,body.merge("tickets"=>[a,SecureRandom.uuid]))}
    assert_raises(Invalid){write(@account,ACTION,body.merge("referencia"=>" "))}
    assert_empty @account.global_invoice_batches({"dia"=>@day}).fetch("filas")
    assert_equal 400,write(@account,ACTION,body).fetch("total_centavos")
    ENV["ANAQUEL_FACTURA_ENSAYO"]="0"
    assert_equal false,@account.global_invoice_batches({"dia"=>@day}).fetch("generacion_habilitada")
    assert_raises(Forbidden){write(@account,ACTION,body)}
  end

  # Optional, offline. The path is a prepared directory for the publicly
  # designated SAT test certificate, enforced by the real signer and worker.
  if ENV["ANAQUEL_PROBAR_FIRMA_GLOBAL"]=="1"
    def test_offline_public_kit_actual_signature_download_and_queued_work
      real=Store.new(@db,{"role"=>"contabilidad","operator"=>"Persona","location"=>"Sala"})
      classify
      write(@manager,"catalogo/precios",{"book"=>@book,"previous"=>100,"price"=>13920,"reason"=>"Ensayo"})
      stamp=Time.now.utc
      write(@manager,"catalogo/descuentos",{"book"=>@book,"price"=>11600,"starts"=>(stamp-60).iso8601,
        "ends"=>(stamp+3600).iso8601,"reason"=>"Ensayo"})
      tickets=[1,2].map do |qty|
        write(@manager,"ventas",{"shift"=>@shift,"items"=>[{"book"=>@book,"quantity"=>qty,"price"=>11600}],
          "payments"=>{"tarjeta"=>11600*qty},"tarjeta_tipo"=>"debito"}).fetch("id")
      end
      close_shift
      key=SecureRandom.uuid
      body=prepare_body(*tickets).merge("forma_pago"=>"28")
      invoice=write(real,ACTION,body,key)
      assert_equal ["preparado",34800,2],invoice.values_at("estado","total_centavos","cantidad_tickets")
      id=invoice.fetch("id")
      bytes=real.global_invoice_xml(id)
      original=Nokogiri::XML(bytes){|cfg|cfg.strict.nonet}
      ns=Fiscal::SandboxSigner::CFDI
      assert_equal %w[360.00 60.00 348.00 28],%w[SubTotal Descuento Total FormaPago].map{|field|original.root[field]}
      assert_equal "48.00",original.at_xpath("/c:Comprobante/c:Impuestos",ns)["TotalImpuestosTrasladados"]
      assert_equal tickets.sort,original.xpath("//c:Concepto",ns).map{|item|item["NoIdentificacion"]}.sort
      assert_equal 1,@db.one("SELECT COUNT(*) AS n FROM fiscal_test_global_jobs WHERE global_id=?",id).fetch("n")
      assert_equal invoice,write(real,ACTION,body,key)
      assert_equal bytes,real.global_invoice_xml(id)
      assert_raises(Invalid){real.global_invoice_xml(id,stamped:true)}
      assert_raises(Forbidden){actor("caja").global_invoice_xml(id)}
      assert_raises(Invalid){actor("gerencia","Otra").global_invoice_xml(id)}
    end
  end

  def race(operations)
    start,signal=IO.pipe
    children=operations.map do |action,body|
      reader,writer=IO.pipe
      pid=fork do
        signal.close;reader.close
        conn=Database.new(@target)
        start.read(1)
        begin
          write(actor("gerencia","Sala",conn),action,body)
          status="ok"
        rescue Invalid
          status="rechazado"
        end
        writer.write(status)
        writer.close
        conn.close
        exit! 0
      end
      writer.close
      [pid,reader]
    end
    start.close
    signal.write("x"*children.size)
    signal.close
    children.map do |pid,reader|
      result=reader.read
      reader.close
      Process.waitpid(pid)
      raise "Falló el proceso del ensayo" unless $?.success?
      result
    end
  end

  def test_concurrent_native_individual_vs_global_and_overlapping_batches
    a,b,c,d=4.times.map{sell}
    close_shift
    classify
    results=race([["facturacion/solicitudes",{"venta"=>a,"receptor"=>RECEIVER}],[ACTION,prepare_body(a)]])
    assert_equal %w[ok rechazado],results.sort
    count=@db.one("SELECT (SELECT COUNT(*) FROM invoice_requests WHERE sale=?)+(SELECT COUNT(*) FROM fiscal_test_global_sales WHERE sale=?) AS n",a,a)
    assert_equal 1,count.fetch("n")
    results=race([[ACTION,prepare_body(c,b)],[ACTION,prepare_body(d,c)]])
    assert_equal %w[ok rechazado],results.sort
    assert_equal 2,@db.one("SELECT COUNT(*) AS n FROM fiscal_test_global_sales WHERE sale IN (?,?,?)",b,c,d).fetch("n")
  end
end
