# Self-contained daily invoice against the public SAT kit and Solución Factible test PAC.
require_relative "ensayo_solicitud"
require_relative "ensayo_perdida"
require_relative "preparar_firma_ensayo"

class GlobalRehearsal < InvoiceHandoffRehearsal
  def prepare_sales(db)
    store=Store.new(db,{"operator"=>"Caja de ensayo","location"=>BRANCH,"role"=>"gerencia"})
    items=[["ENS-GLOB-LIB","Libro sintético",5000,"exento","55101500"],
           ["ENS-GLOB-PAP","Papel sintético",13920,"16","14111500"]]
    ids=items.map do |code,title,price,_,_|
      store.write("catalogo/alta","alta-"+code,{"code"=>code,"title"=>title,"price"=>price,"author"=>"Ensayo"}).fetch("id")
    end
    store.write("inventario/documentos","entrada-global-01",{"kind"=>"recepcion","reference"=>"ENS-GLOBAL","reason"=>"Ensayo",
      "lines"=>ids.map{|id|{"book"=>id,"quantity"=>5}}})
    items.zip(ids).each do |(code,_,_,vat,product),id|
      request(@office,"articulos/clasificacion",body:{"articulo"=>id,"estado"=>"aprobada","revision"=>0,"referencia"=>code,
        "clasificacion"=>{"clave_prod_serv"=>product,"clave_unidad"=>"H87","iva"=>vat}},key:"revision-"+code)
    end
    shift=store.write("turnos/abrir","abrir-global-01",{"opening"=>0}).fetch("turno")
    start=Time.iso8601(shift.fetch("opened"))
    store.write("catalogo/descuentos","descuento-global-01",{"book"=>ids.last,"price"=>11600,"reason"=>"Ensayo",
      "starts"=>(start-60).utc.iso8601,"ends"=>(start+86400).utc.iso8601})
    store.write("ventas","primera-global-01",{"shift"=>shift.fetch("id"),"items"=>[
      {"book"=>ids.first,"price"=>5000,"quantity"=>1},{"book"=>ids.last,"price"=>11600,"quantity"=>1}],
      "payments"=>{"efectivo"=>1600,"tarjeta"=>15000},"tarjeta_tipo"=>"debito"})
    store.write("ventas","segunda-global-01",{"shift"=>shift.fetch("id"),"items"=>[{"book"=>ids.first,"price"=>5000,"quantity"=>2}],
      "payments"=>{"efectivo"=>10000}})
    store.write("turnos/cerrar","cerrar-global-01",{"shift"=>shift.fetch("id"),"counted"=>11600,"terminal_total"=>15000})
    day=start.getlocal.strftime("%F")
    candidates=request(@office,"global/diario?dia="+day+"&grupo=candidatos").fetch("filas")
    raise "La revisión diaria debe conciliar dos tickets" unless candidates.size==2 && candidates.sum{|r|r.fetch("total_centavos")}==26600
    body={"dia"=>day,"tickets"=>candidates.map{|r|r.fetch("venta")},"forma_pago"=>"28","referencia"=>"Dos tickets sintéticos de ensayo"}
    route="global/ensayos/preparar"
    request(@cash,route,body:body,key:"sin-acceso-global-01",denied:true)
    result=request(@office,route,body:body,key:"ensayo-global-01")
    raise "La reanudación creó otro lote" unless request(@office,route,body:body,key:"ensayo-global-01")==result
    request(@office,route,body:body,key:"ensayo-global-duplicado",denied:true)
    request(@cash,"solicitudes",body:{"venta"=>body["tickets"].first,"receptor"=>RECIPIENT},key:"solicitud-duplicada",denied:true)
  end

  def verify_original(batch,bytes)
    doc=Nokogiri::XML(bytes){|c|c.strict.nonet}
    root=doc.root
    ns=Fiscal::SandboxSigner::CFDI
    raise "Total, descuento o forma de pago distintos" unless %w[SubTotal Descuento Total FormaPago].map{|key|root[key]}==%w[270.00 20.00 266.00 28]
    concepts=root.xpath("./c:Conceptos/c:Concepto",ns)
    raise "Membresía distinta" unless concepts.map{|n|n["NoIdentificacion"]}.sort==batch.fetch("tickets").map{|t|t.fetch("venta")}.sort
    raise "IVA distinto" unless root.at_xpath("./c:Impuestos",ns)["TotalImpuestosTrasladados"]=="16.00"
    xslt=File.join(@reference,"xslt",Fiscal::SandboxSigner::ROOT_XSLT)
    raise "Sello distinto" unless @fixture.cert.public_key.verify(OpenSSL::Digest::SHA256.new,Base64.strict_decode64(root["Sello"]),@fixture.cadena(xslt,bytes))
  end

  def run_global(mode,kit)
    bundle=File.join(File.dirname(@path),"firma")
    ENV.update("ANAQUEL_FACTURA_ENSAYO"=>"1","SF_TEST_ISSUER"=>SatPublicFixture::ISSUER,"SF_TEST_RECIPIENT"=>SatPublicFixture::RECIPIENT,
      "ANAQUEL_FIRMA_ENSAYO_DIR"=>bundle,"TZ"=>"America/Mexico_City")
    raise "Ya hay un expediente en esta carpeta" if mode=="preparar" && File.exist?(@path)
    raise "Falta el expediente preparado" unless mode=="preparar" || File.file?(@path)
    db=Database.new(@path)
    if mode=="preparar"
      Dir.mkdir(bundle,0700)
      Fiscal::SandboxSigner.prepare(bundle,kit,File.join(@reference,"xslt"))
      db.setup
    end
    with_web do
      prepare_sales(db) if mode=="preparar"
      rows=db.rows("SELECT id,day FROM fiscal_test_globals")
      raise "Se requiere un solo lote de ensayo" unless rows.one?
      id,day=rows.first.values_at("id","day")
      route="global/ensayos/"+id
      batch=request(@office,route)
      raise "Expediente distinto" unless batch.fetch("referencia")=="Dos tickets sintéticos de ensayo" && batch.fetch("total_centavos")==26600 &&
        batch.fetch("cantidad_tickets")==2 && batch.fetch("sucursal")==BRANCH
      original=request(@office,route+"/original",raw:true)
      verify_original(batch,original)
      request(@cash,route+"/original",denied:true)
      if %w[perder recuperar].include?(mode)
        creds=SatPublicFixture.public_login(File.join(@reference,"timbrado-doc.html"))
        soap=(mode=="perder" ? DropStampResponse : Fiscal::TestSoap).new(*creds)
        worker=Fiscal::GlobalWorker.new(db,Fiscal::TestPac.new(soap))
        if mode=="perder"
          raise "Ya hubo un intento. Use recuperar." unless batch["estado"]=="preparado"
          begin
            worker.stamp(id)
            raise "La respuesta llegó al trabajador."
          rescue DropStampResponse::InjectedTimeout
            raise "Se guardó un timbre antes de recuperar." unless worker.record(id).values_at("state","uuid","stamped_b64")==["timbrado_por_verificar",nil,nil]
          end
        else
          raise "Se requiere un envío previo de resultado incierto." unless %w[timbrado_por_verificar timbrado_pendiente].include?(batch["estado"])
          worker.stamp(id,recover_only:true)
        end
      end
      batch=request(@office,route)
      digest=nil
      if %w[recuperar verificar].include?(mode)
        bytes=request(@office,route+"/xml",raw:true)
        verify_original(batch,bytes)
        stamp=Nokogiri::XML(bytes).at_xpath("//t:TimbreFiscalDigital",{"t"=>Fiscal::Worker::TFD})
        raise "UUID distinto" unless batch["estado"]=="timbrado" && stamp["UUID"].upcase==batch["uuid"]
        digest=Digest::SHA256.hexdigest(bytes)
      end
      included=request(@office,"global/diario?dia="+day+"&grupo=globales").fetch("filas")
      raise "Vínculo distinto al restaurar" unless included.size==2 && included.all?{|r|r.fetch("global_id")==id}
      sends=db.one("SELECT COUNT(*) AS n FROM fiscal_test_global_events WHERE global_id=? AND operation='timbrar' AND result='envio'",id).fetch("n")
      raise "Cantidad de envíos incorrecta" unless sends==(mode=="preparar" ? 0 : 1)
      puts JSON.generate(estado:batch["estado"],lote:id,uuid:batch["uuid"],tickets:2,centavos:26600,envios:sends,
        sha256_original:Digest::SHA256.hexdigest(original),sha256_timbrado:digest)
    end
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  mode,dir,ref,kit=ARGV
  abort "Uso: ensayo_global.rb preparar|perder|recuperar|verificar CARPETA_PRIVADA RECURSOS_PAC ZIP_PÚBLICO_SAT" unless ARGV.size==4 && %w[preparar perder recuperar verificar].include?(mode)
  File.umask(0077)
  stat=File.lstat(dir)
  abort "Se requiere una carpeta privada." unless stat.directory? && stat.uid==Process.uid && (stat.mode&0077).zero?
  File.open(File.join(dir,"global.lock"),File::RDWR|File::CREAT,0600) do |lock|
    abort "Ensayo en curso." unless lock.flock(File::LOCK_EX|File::LOCK_NB)
    GlobalRehearsal.new(File.join(dir,"global.sqlite"),ref,kit).run_global(mode,kit)
  end
end
