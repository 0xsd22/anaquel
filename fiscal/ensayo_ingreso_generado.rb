# Isolated signed invoice from a native, discounted MXN ticket. Only the test PAC can be used.
require_relative "ensayo_solicitud"
require_relative "preparar_firma_ensayo"
require "bigdecimal"

class GeneratedIncomeRehearsal < InvoiceHandoffRehearsal
  def setup_case(db)
    office=Store.new(db,{"operator"=>"ensayo-generador","location"=>BRANCH,"role"=>"gerencia"})
    books={}
    [{"code"=>"ENS-GEN-LIBRO","title"=>"Libro de ensayo","price"=>12000},
     {"code"=>"ENS-GEN-PAPEL","title"=>"Papel de ensayo","price"=>6960}].each do |item|
      book=office.write("catalogo/alta","alta-"+item.fetch("code"),item.slice("code","title","price").merge("author"=>"Ensayo")).fetch("id")
      books[item.fetch("code")]=book
    end
    book,paper=books.values_at("ENS-GEN-LIBRO","ENS-GEN-PAPEL")
    office.write("inventario/documentos","entrada-generada-01",{"kind"=>"recepcion","reference"=>"ENS-GEN","reason"=>"Ensayo fiscal",
      "lines"=>[{"book"=>book,"quantity"=>2},{"book"=>paper,"quantity"=>2}]})
    shift=office.write("turnos/abrir","abrir-generada-01",{"opening"=>0}).fetch("turno")
    opened=Time.iso8601(shift.fetch("opened"))
    office.write("catalogo/descuentos","promocion-generada-01",{"book"=>paper,"price"=>5800,"reason"=>"Promoción de ensayo",
      "starts"=>(opened-60).utc.iso8601,"ends"=>(opened+86400).utc.iso8601})
    office.write("ventas","venta-generada-01",{"shift"=>shift.fetch("id"),"items"=>[{"book"=>book,"price"=>12000,"quantity"=>2},{"book"=>paper,"price"=>5800,"quantity"=>2}],
      "payments"=>{"efectivo"=>5600,"tarjeta"=>30000},"referencia_terminal"=>"000356-ENS"})
  end

  def check_document(db,sale,bytes)
    xml=Nokogiri::XML(bytes){|c|c.strict.nonet}
    c={"c"=>Fiscal::Worker::CFDI}
    root=xml.root
    expected=%w[360 20 356].map{|n|BigDecimal(n)}
    raise "Total o descuento distinto del ticket" unless %w[SubTotal Descuento Total].map{|k|BigDecimal(root[k])}==expected &&
      root["Folio"]==sale.delete("-").upcase && root["FormaPago"]=="28" && root["MetodoPago"]=="PUE"
    concepts=root.xpath("./c:Conceptos/c:Concepto",c)
    rows=concepts.to_h{|node|[node["Descripcion"],node]}
    paper=rows.fetch("Papel de ensayo"); book=rows.fetch("Libro de ensayo")
    raise "Partidas distintas" unless concepts.size==2 && [paper,book].all?{|n|BigDecimal(n["Cantidad"])==2} &&
      [paper["ClaveProdServ"],book["ClaveProdServ"],paper["ClaveUnidad"],book["ClaveUnidad"]]==%w[14111500 55101500 H87 H87] &&
      BigDecimal(paper["Importe"])==120 && BigDecimal(paper["Descuento"])==20 && BigDecimal(book["Importe"])==240
    tax=root.at_xpath("./c:Impuestos",c)
    raise "Traslados distintos" unless BigDecimal(tax["TotalImpuestosTrasladados"])==16 && tax.xpath("./c:Traslados/c:Traslado",c).size==2 &&
      BigDecimal(tax.at_xpath("./c:Traslados/c:Traslado[@TipoFactor='Exento']",c)["Base"])==240 &&
      BigDecimal(tax.at_xpath("./c:Traslados/c:Traslado[@TasaOCuota='0.160000']",c)["Base"])==100
    styles=File.join(@reference,"xslt",Fiscal::SandboxSigner::ROOT_XSLT)
    sig=Base64.strict_decode64(root["Sello"])
    raise "Sello del ingreso inválido" unless @fixture.cert.public_key.verify(OpenSSL::Digest::SHA256.new,sig,@fixture.cadena(styles,bytes))
    raise "Pago duplicado o venta distinta" unless db.one("SELECT COUNT(*) AS n FROM sales").fetch("n")==1 &&
      db.one("SELECT COUNT(*) AS n FROM payments WHERE sale=?",sale).fetch("n")==2
  end

  def exercise(mode,kit)
    require_relative "impresion_solicitud" if %w[timbrar verificar].include?(mode)
    @cash=identity("ensayo-generador","caja",BRANCH)
    bundle=File.join(File.dirname(@path),"firma")
    ENV.update("ANAQUEL_FACTURA_ENSAYO"=>"1","SF_TEST_ISSUER"=>SatPublicFixture::ISSUER,"SF_TEST_RECIPIENT"=>SatPublicFixture::RECIPIENT,
      "ANAQUEL_FIRMA_ENSAYO_DIR"=>bundle,"TZ"=>"America/Mexico_City")
    raise "Falta la preparación local" unless mode=="preparar" || File.file?(@path)
    db=Database.new(@path)
    if mode=="preparar"
      Dir.mkdir(bundle,0700) unless File.exist?(bundle)
      Fiscal::SandboxSigner.prepare(bundle,kit,File.join(@reference,"xslt")) if Dir.empty?(bundle)
      db.setup
      id=setup_case(db).fetch("id")
    else
      id=db.one("SELECT id FROM sales").fetch("id")
    end
    with_web do
      if mode=="preparar"
        books=db.rows("SELECT id,code FROM books ORDER BY code")
        books.each do |item|
          code=item.fetch("code")
          product,vat={"ENS-GEN-LIBRO"=>["55101500","exento"],"ENS-GEN-PAPEL"=>["14111500","16"]}.fetch(code)
          review={"articulo"=>item.fetch("id"),"estado"=>"aprobada","revision"=>0,"referencia"=>"Caso sintético "+code,
            "clasificacion"=>{"clave_prod_serv"=>product,"clave_unidad"=>"H87","iva"=>vat}}
          saved=request(@office,"articulos/clasificacion",body:review,key:"revisar-"+code)
          raise "Revisión fiscal distinta" unless saved["revision"]==1 && saved["clasificacion"]==review.fetch("clasificacion")
        end
        req=request(@cash,"solicitudes",body:{"venta"=>id,"receptor"=>RECIPIENT},key:"formulario-generado-01")
        folio=req.fetch("folio")
        detail=request(@office,"solicitudes/"+folio)
        voucher=detail.fetch("comprobacion_tarjeta")
        raise "Voucher inicial distinto" unless voucher.values_at("tarjeta_tipo","referencia_terminal")==[nil,"000356-ENS"]
        confirmation={"folio"=>folio,"tarjeta_tipo"=>"debito","referencia_terminal"=>"000356-ENS"}
        request(@cash,"solicitudes/comprobar-tarjeta",body:confirmation,key:"voucher-caja-ensayo",denied:true)
        2.times{request(@office,"solicitudes/comprobar-tarjeta",body:confirmation,key:"voucher-factura-ensayo")}
        detail=request(@office,"solicitudes/"+folio)
        proof=detail.fetch("comprobacion_tarjeta")
        raise "Falta la comprobación contable" unless proof.values_at("tarjeta_tipo","referencia_terminal","actor")==["debito","000356-ENS","Contabilidad ficticia"] && proof["at"]
        raise "Se modificó el tipo de tarjeta del ticket" if db.one("SELECT 1 FROM sale_card_types WHERE sale=?",id)
        body={"folio"=>folio,"revision"=>detail.fetch("revision")}
        request(@cash,"solicitudes/generar",body:body,key:"generar-caja-sin-acceso",denied:true)
        request(@other,"solicitudes/generar",body:body,key:"generar-otra-sucursal",denied:true)
        request(@office,"solicitudes/generar",body:body,key:"generar-ingreso-01")
        request(@office,"solicitudes/generar",body:body,key:"generar-ingreso-01")
        request(@office,"solicitudes/generar",body:body,key:"generar-ingreso-02")
      end
      record=db.one("SELECT * FROM fiscal_test_invoices WHERE sale=?",id)
      original=Base64.strict_decode64(record.fetch("original_b64"))
      check_document(db,id,original)
      if mode=="preparar"
        puts JSON.generate(venta:id,estado:record.fetch("state"),centavos:35600,sha256_original:Digest::SHA256.hexdigest(original))
        next
      end
      if mode=="timbrar"
        raise "Este expediente ya tiene un intento de timbrado" unless record.fetch("state")=="preparado" &&
          db.one("SELECT count(*) AS n FROM fiscal_test_events WHERE sale=? AND operation='timbrar'",id).fetch("n")==0
        soap=Fiscal::TestSoap.new(*SatPublicFixture.public_login(File.join(@reference,"timbrado-doc.html")))
        worker=Fiscal::Worker.new(db,Fiscal::TestPac.new(soap),SatPublicFixture::ISSUER,SatPublicFixture::RECIPIENT)
        Fiscal::Queue.new(db,worker).process_one
      end
      req=request(@cash,"tickets/"+id).fetch("solicitud")
      route="solicitudes/"+req.fetch("folio")
      bytes=request(@office,route+"/xml",raw:true)
      check_document(db,id,bytes)
      proof=db.one("SELECT * FROM fiscal_test_invoices WHERE sale=?",id)
      sends=db.one("SELECT count(*) AS n FROM fiscal_test_events WHERE sale=? AND operation='timbrar' AND result='envio'",id).fetch("n")
      stamp=Nokogiri::XML(bytes).at_xpath("//t:TimbreFiscalDigital",{"t"=>Fiscal::Worker::TFD})
      raise "UUID o XML distintos" unless sends==1 && req["estado"]=="timbrado" && proof["uuid"]==req["uuid"] && stamp["UUID"].upcase==proof["uuid"] &&
        proof["xml_sha"]==Digest::SHA256.hexdigest(original) && proof["original_b64"]==record["original_b64"] && Base64.strict_decode64(proof["stamped_b64"])==bytes
      request(@other,route+"/xml",denied:true)
      http=Net::HTTP.new("127.0.0.1",@port,nil)
      printed=http.get("/api/v1/facturacion/"+route+"/impresion",{"Authorization"=>"Bearer "+@office})
      raise "Representación impresa distinta" unless printed.code=="200" && [proof["uuid"],"Libro de ensayo","Papel de ensayo","356.00"].all?{|txt|printed.body.include?(txt)}
      puts JSON.generate(uuid:proof["uuid"],centavos:35600,descuento_antes_iva_centavos:2000,iva_centavos:1600,forma:"28",conceptos:2,
        envios:sends,sello_verificado:true,impresion_verificada:true,sha256_timbrado:Digest::SHA256.hexdigest(bytes))
    end
  ensure
    db&.close
  end
end

if __FILE__==$PROGRAM_NAME
  mode,dir,ref,kit=ARGV
  abort "Uso: ensayo_ingreso_generado.rb preparar|timbrar|verificar CARPETA_PRIVADA RECURSOS_PAC ZIP_PÚBLICO_SAT" unless ARGV.size==4 && %w[preparar timbrar verificar].include?(mode)
  File.umask(0077)
  stat=File.lstat(dir)
  abort "Se requiere una carpeta privada" unless stat.directory? && stat.uid==Process.uid && (stat.mode&0077).zero?
  File.open(File.join(dir,"generar.lock"),File::RDWR|File::CREAT,0600) do |lock|
    abort "Ensayo en curso" unless lock.flock(File::LOCK_EX|File::LOCK_NB)
    GeneratedIncomeRehearsal.new(File.join(dir,"generado.sqlite"),ref,kit).exercise(mode,kit)
  end
end
