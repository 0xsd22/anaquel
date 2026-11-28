# A partial refund of the discounted paper line on the published synthetic income.
# Only the explicit perder and recuperar stages communicate with the test PAC.
require_relative "ensayo_ingreso_generado"
require_relative "ensayo_nota_credito"

class GeneratedCreditRehearsal < GeneratedIncomeRehearsal
  INCOME_UUID="BB6EB53E-6859-4495-B02F-E51D2DD0FB7F"
  STAMPED_SHA="04690df742c2956292f8289fc028556c2ead48433242dc79098e23a992bd32f8"
  SIGNED_SHA="57ebeb2933b27775c7dbde3e226690ac6c425e4406aff7f9288a11242233749c"
  NS={"c"=>Fiscal::Worker::CFDI,"t"=>Fiscal::Worker::TFD}.freeze

  def source(db)
    income=db.one("SELECT * FROM fiscal_test_invoices WHERE uuid=?",INCOME_UUID)
    raise "Se requiere el ingreso sintético cotejado de $356.00" unless income && income["state"]=="timbrado" &&
      Digest::SHA256.hexdigest(Base64.strict_decode64(income.fetch("stamped_b64")))==STAMPED_SHA &&
      Digest::SHA256.hexdigest(Base64.strict_decode64(income.fetch("original_b64")))==SIGNED_SHA &&
      income.fetch("xml_sha")==SIGNED_SHA && db.one("SELECT COUNT(*) AS n FROM sales").fetch("n")==1
    check_document(db,income.fetch("sale"),Base64.strict_decode64(income.fetch("stamped_b64")))
    income
  end

  def prepare(db,sale)
    cash=Store.new(db,{"operator"=>"ensayo-generador","role"=>"caja","location"=>BRANCH})
    item=db.one("SELECT book,price,quantity FROM sale_lines WHERE sale=? AND code=?",sale,"ENS-GEN-PAPEL")
    raise "Partida de origen distinta" unless item && item.values_at("price","quantity")==[5800,2]
    refund=cash.write("devoluciones","devolver-un-papel",{"sale"=>sale,"shift"=>cash.current_shift.fetch("id"),
      "book"=>item.fetch("book"),"quantity"=>1,"reason"=>"Devolución parcial de ensayo","payments"=>{"tarjeta"=>5800}})
    id=refund.fetch("id")
    detail=request(@office,"notas-credito/"+id)
    raise "Nota de otra factura" unless detail.values_at("uuid_ingreso","total")==[INCOME_UUID,5800]
    body={"devolucion"=>id,"uuid_ingreso"=>INCOME_UUID}
    request(@cash,"notas-credito/generar",body:body,key:"generar-caja",denied:true)
    request(@other,"notas-credito/generar",body:body,key:"generar-otro-puesto",denied:true)
    # Ignore the first successful acknowledgment, as an interrupted client would.
    request(@office,"notas-credito/generar",body:body,key:"generar-reembolso-parcial")
    request(@office,"notas-credito/generar",body:body,key:"generar-reembolso-parcial")
    request(@office,"notas-credito/generar",body:body,key:"reabrir-reembolso-parcial")
    id
  end

  def check_credit(bytes,refund)
    root=Nokogiri::XML(bytes){|o|o.strict.nonet}.root
    value=->(element,name){BigDecimal(element[name])}
    raise "Cabecera de egreso distinta" unless root["TipoDeComprobante"]=="E" && root["Moneda"]=="MXN" &&
      root["FormaPago"]=="28" && root["Folio"]==refund.delete("-").upcase &&
      %w[SubTotal Descuento Total].map{|key|value.call(root,key)}==[60,10,58]
    raise "Receptor o relación de UUID distintos" unless root.at_xpath("./c:Receptor",NS).attributes.values_at("Rfc","UsoCFDI").map(&:value)==[RECIPIENT.fetch("rfc"),"G02"] &&
      root.xpath("./c:CfdiRelacionados[@TipoRelacion='01']/c:CfdiRelacionado/@UUID",NS).map(&:value)==[INCOME_UUID]
    lines=root.xpath("./c:Conceptos/c:Concepto",NS)
    raise "La nota no corresponde a la unidad de papel devuelta" unless lines.one? &&
      lines.first["NoIdentificacion"]=="ENS-GEN-PAPEL" && lines.first["ClaveProdServ"]=="14111500" &&
      %w[Cantidad ValorUnitario Importe Descuento].map{|key|value.call(lines.first,key)}==[1,60,60,10]
    [lines.first,root].each do |element|
      taxes=element.xpath("./c:Impuestos/c:Traslados/c:Traslado",NS)
      raise "IVA del egreso distinto al del papel facturado" unless taxes.one? && taxes.first["Impuesto"]=="002" &&
        taxes.first["TipoFactor"]=="Tasa" && %w[Base TasaOCuota Importe].map{|key|value.call(taxes.first,key)}==[50,BigDecimal("0.16"),8]
    end
    styles=File.join(@reference,"xslt",Fiscal::SandboxSigner::ROOT_XSLT)
    signature=Base64.strict_decode64(root["Sello"])
    raise "El sello no corresponde a la cadena del SAT" unless @fixture.cert.public_key.verify(OpenSSL::Digest::SHA256.new,signature,@fixture.cadena(styles,bytes))
    root
  end

  def verify(db,id,record)
    route="notas-credito/"+id
    bytes=request(@office,route+"/xml",raw:true)
    request(@cash,route+"/xml",denied:true)
    request(@other,route+"/xml",denied:true)
    saved=db.one("SELECT * FROM fiscal_test_credit_notes WHERE refund=?",id)
    uuid=request(@office,route).fetch("uuid")
    root=check_credit(bytes,id)
    stamps=root.xpath("./c:Complemento/t:TimbreFiscalDigital",NS)
    raise "Sello, folio u original distinto en la descarga" unless saved.fetch("state")=="timbrado" && uuid &&
      uuid!=INCOME_UUID && uuid==saved["uuid"] && stamps.one? && stamps.first["UUID"].upcase==uuid &&
      stamps.first["SelloCFD"]==root["Sello"] && !stamps.first["SelloSAT"].to_s.empty? && saved["original_b64"]==record["original_b64"] &&
      Base64.strict_decode64(saved.fetch("stamped_b64"))==bytes
    expected=[%w[timbrar envio],%w[timbrar sin_confirmacion],%w[recuperar consulta],%w[recuperar confirmado]]
    events=db.rows("SELECT operation,result FROM fiscal_test_credit_events WHERE refund=? AND operation IN ('timbrar','recuperar')",id)
    job=db.one("SELECT attempts,last_result,next_at FROM fiscal_test_credit_jobs WHERE refund=?",id)
    raise "Envío o consulta duplicados" unless events.map{|e|e.values_at("operation","result")}.sort==expected.sort &&
      job.values_at("attempts","last_result","next_at")==[2,"timbrado",nil]
    {uuid_ingreso:INCOME_UUID,uuid_egreso:uuid,subtotal_centavos:6000,descuento_centavos:1000,iva_centavos:800,
      reembolso_centavos:5800,envios:1,consultas:1,bytes_timbrados:bytes.bytesize,sha256_timbrado:Digest::SHA256.hexdigest(bytes)}
  end

  def exercise(mode,kit)
    bundle=File.join(File.dirname(@path),"firma")
    ENV.update("ANAQUEL_FACTURA_ENSAYO"=>"1","SF_TEST_ISSUER"=>SatPublicFixture::ISSUER,"SF_TEST_RECIPIENT"=>SatPublicFixture::RECIPIENT,
      "ANAQUEL_FIRMA_ENSAYO_DIR"=>bundle,"TZ"=>"America/Mexico_City")
    db=Database.new(@path)
    income=source(db)
    if mode=="preparar"
      Dir.mkdir(bundle,0700) unless File.exist?(bundle)
      Fiscal::SandboxSigner.prepare(bundle,kit,File.join(@reference,"xslt")) if Dir.empty?(bundle)
      db.setup
      Fiscal::Queue.setup_schema(db)
    end
    with_web do
      id=mode=="preparar" ? prepare(db,income.fetch("sale")) : db.one("SELECT id FROM refunds WHERE sale=?",income.fetch("sale")).fetch("id")
      record=db.one("SELECT * FROM fiscal_test_credit_notes WHERE refund=?",id)
      raise "Nota de prueba no identificada" unless record && record.values_at("sale","source_uuid","source_xml_sha")==[income.fetch("sale"),INCOME_UUID,SIGNED_SHA]
      original=Base64.strict_decode64(record.fetch("original_b64"))
      check_credit(original,id)
      raise "Original distinto o documentos repetidos" unless Digest::SHA256.hexdigest(original)==record.fetch("xml_sha") &&
        %w[refunds refund_payments fiscal_test_credit_notes fiscal_test_credit_jobs].all?{|table|db.one("SELECT COUNT(*) AS n FROM "+table).fetch("n")==1} &&
        db.one("SELECT COUNT(*) AS n FROM movements WHERE source_kind='devolucion_cliente' AND source_id=? AND delta=1",id).fetch("n")==1
      result={devolucion:id,original_sha256:record.fetch("xml_sha")}
      if %w[perder recuperar].include?(mode)
        allowed=mode=="perder" ? "preparado" : "timbrado_por_verificar"
        raise "El estado de la nota no admite este paso" unless record.fetch("state")==allowed
        soap=(mode=="perder" ? CreditHandoffRehearsal::LostReply : CreditHandoffRehearsal::LookupOnly).new(*SatPublicFixture.public_login(File.join(@reference,"timbrado-doc.html")))
        worker=Fiscal::CreditWorker.new(db,Fiscal::TestPac.new(soap),SatPublicFixture::ISSUER,SatPublicFixture::RECIPIENT)
        status=Fiscal::CreditQueue.new(db,worker).process_one
        raise "La cola aún no tiene un trabajo disponible" unless status
        if mode=="perder"
          after=db.one("SELECT state,uuid,stamped_b64 FROM fiscal_test_credit_notes WHERE refund=?",id)
          raise "El PAC no confirmó el egreso o el trabajador recibió la respuesta" unless soap.acknowledged && after.values_at("state","uuid","stamped_b64")==["timbrado_por_verificar",nil,nil]
          result.merge!(acuse_descartado:true,proxima_revision:status.fetch("proxima_revision"))
        else
          raise "El PAC no devolvió la nota mediante una sola consulta" unless status["estado"]=="timbrado" && soap.queries==1
        end
      end
      result.merge!(verify(db,id,record)) if %w[recuperar verificar].include?(mode)
      raise "Cambió la factura original" unless source(db)==income
      puts JSON.generate(result)
    end
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  mode,dir,source,ref,kit=ARGV
  abort "Uso: ensayo_egreso_generado.rb preparar|perder|recuperar|verificar CARPETA_PRIVADA BD_INGRESO_GENERADO RECURSOS_PAC ZIP_PÚBLICO_SAT" unless ARGV.size==5 && %w[preparar perder recuperar verificar].include?(mode)
  stat=File.lstat(dir)
  abort "Se requiere una carpeta privada" unless stat.directory? && stat.owned? && (stat.mode&0077).zero?
  target=File.join(dir,"egreso-generado.sqlite")
  File.open(File.join(dir,"ensayo.lock"),File::RDWR|File::CREAT,0600) do |lock|
    abort "Ensayo en curso" unless lock.flock(File::LOCK_EX|File::LOCK_NB)
    unless File.exist?(target)
      abort "Prepare primero el ensayo" unless mode=="preparar" && File.file?(source)
      raise "Falló la copia del ingreso" unless system("/usr/bin/sqlite3","-readonly",source,".backup main copia.tmp",chdir:dir)
      File.rename(File.join(dir,"copia.tmp"),target)
    end
    GeneratedCreditRehearsal.new(target,ref,kit).exercise(mode,kit)
  end
end
