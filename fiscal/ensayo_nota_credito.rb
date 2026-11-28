# Replay a native refund from the earlier public SAT fixture. Only the sandbox PAC is used.
require_relative "ensayo_solicitud"
require_relative "ensayo_perdida"

class CreditHandoffRehearsal < InvoiceHandoffRehearsal
  SOURCE_UUID="38104663-3DFA-4F66-BDC1-F9DFD5B0730B"
  SOURCE_SHA="e79a2c6b2f5933af7a24cd12e0fb4d9b93eeffe3ee507624c832381d6294c4a8"
  class LostReply < DropStampResponse
    attr_reader :acknowledged
    def call(operation,params)
      super
    rescue InjectedTimeout
      @acknowledged=true
      raise
    end
  end
  class LookupOnly < Fiscal::TestSoap
    attr_reader :queries
    def call(operation,params)
      raise "La recuperación requiere una consulta por original" unless operation=="getEstatusCFDI"
      @queries=(@queries || 0)+1
      super
    end
  end

  def signed_credit(refund,original,styles)
    xml=Nokogiri::XML(original){|o|o.strict.nonet}
    root=xml.root
    cfdi={"c"=>Fiscal::Worker::CFDI}
    raise "Ingreso ajeno al ensayo" unless Digest::SHA256.hexdigest(original)==SOURCE_SHA &&
      root["TipoDeComprobante"]=="I" && root["Total"]=="120.00" && refund.fetch("amount")==12000 && refund.fetch("quantity")==1
    root["TipoDeComprobante"]="E"
    root["Serie"]="ENSAYONC"
    root["Folio"]=refund.fetch("id").delete("-").upcase
    root["Fecha"]=Time.iso8601(refund.fetch("at")).getlocal.strftime("%Y-%m-%dT%H:%M:%S")
    root.at_xpath("./c:Receptor",cfdi)["UsoCFDI"]="G02"
    group=Nokogiri::XML::Node.new("CfdiRelacionados",xml)
    group.namespace=root.namespace
    group["TipoRelacion"]="01"
    related=Nokogiri::XML::Node.new("CfdiRelacionado",xml)
    related.namespace=root.namespace
    related["UUID"]=SOURCE_UUID
    group.add_child(related)
    root.at_xpath("./c:Emisor",cfdi).add_previous_sibling(group)
    @fixture.seal(xml,styles)
  end

  def check_download(db,refund,source,styles)
    route="notas-credito/"+refund.fetch("id")
    detail=request(@office,route)
    bytes=request(@office,route+"/xml",raw:true)
    request(@cash,route+"/xml",denied:true)
    request(@other,route+"/xml",denied:true)
    xml=Nokogiri::XML(bytes){|config|config.strict.nonet}
    root=xml.root
    ns={"c"=>Fiscal::Worker::CFDI,"t"=>Fiscal::Worker::TFD}
    nodes=root.xpath("./c:CfdiRelacionados[@TipoRelacion='01']/c:CfdiRelacionado",ns)
    stamp=root.at_xpath("./c:Complemento/t:TimbreFiscalDigital",ns)
    uuid=detail.fetch("uuid")
    raise "Comprobante de egreso distinto" unless root["TipoDeComprobante"]=="E" && root["Total"]=="120.00" &&
      root["Moneda"]=="MXN" && nodes.size==1 && nodes.first["UUID"]==SOURCE_UUID &&
      stamp && stamp["UUID"].upcase==uuid && uuid!=SOURCE_UUID && root["Sello"]==stamp["SelloCFD"] &&
      @fixture.cert.public_key.verify(OpenSSL::Digest::SHA256.new,Base64.strict_decode64(root["Sello"]),@fixture.cadena(styles,bytes))
    income=db.one("SELECT * FROM fiscal_test_invoices WHERE sale=?",refund.fetch("sale"))
    raise "Cambió el ingreso de origen" unless income==source
    note=db.one("SELECT * FROM fiscal_test_credit_notes WHERE refund=?",refund.fetch("id"))
    original=signed_credit(refund,Base64.strict_decode64(source.fetch("original_b64")),styles)
    raise "Original o timbre distinto del resguardado" unless original.b==Base64.strict_decode64(note.fetch("original_b64")) &&
      Digest::SHA256.hexdigest(original)==note.fetch("xml_sha") && Base64.strict_decode64(note.fetch("stamped_b64"))==bytes
    raise "Devolución duplicada" unless db.one("SELECT count(*) AS n FROM refunds").fetch("n")==1 &&
      db.one("SELECT count(*) AS n FROM movements WHERE source_id=? AND source_kind='devolucion_cliente'",refund.fetch("id")).fetch("n")==1
    job=db.one("SELECT attempts,last_result,next_at FROM fiscal_test_credit_jobs WHERE refund=?",refund.fetch("id"))
    raise "Cola sin conciliar" unless job.values_at("attempts","last_result","next_at")==[2,"timbrado",nil]
    events=db.rows("SELECT operation,result FROM fiscal_test_credit_events WHERE refund=? AND operation IN ('timbrar','recuperar')",refund.fetch("id"))
    expected=[%w[timbrar envio],%w[timbrar sin_confirmacion],%w[recuperar consulta],%w[recuperar confirmado]]
    raise "Diario del PAC distinto" unless events.map{|event|event.values_at("operation","result")}.sort==expected.sort
    {uuid_egreso:uuid,uuid_ingreso:SOURCE_UUID,centavos:12000,sha256_xml_timbrado:Digest::SHA256.hexdigest(bytes),
      bytes_timbrados:bytes.bytesize,sello_verificado:true,ingreso_conservado:true}
  end

  def exercise(mode)
    ENV.update("ANAQUEL_FACTURA_ENSAYO"=>"1","SF_TEST_ISSUER"=>SatPublicFixture::ISSUER,
      "SF_TEST_RECIPIENT"=>SatPublicFixture::RECIPIENT,"TZ"=>"America/Mexico_City")
    db=Database.new(@path)
    source=db.one("SELECT * FROM fiscal_test_invoices WHERE uuid=?",SOURCE_UUID)
    raise "Se requiere el ingreso publicado por el ensayo de Anaquel" unless source &&
      source.values_at("state","xml_sha")==["timbrado",SOURCE_SHA] && db.one("SELECT count(*) AS n FROM sales").fetch("n")==1
    db.setup
    Fiscal::Queue.setup_schema(db)
    sale=source.fetch("sale")
    original=Base64.strict_decode64(source.fetch("original_b64"))
    styles=File.join(@reference,"xslt",JSON.parse(File.read(File.join(@reference,"xslt","transform.json"))).fetch("raiz"))
    cash=Store.new(db,{"operator"=>"ensayo-pac","role"=>"caja","location"=>BRANCH})
    ticket=cash.receipt(sale)
    result=cash.write("devoluciones","devolucion-sintetica-nota-01",{"sale"=>sale,"book"=>ticket.fetch("lines").first.fetch("book"),
      "shift"=>ticket.fetch("shift"),"quantity"=>1,"reason"=>"Devolución de libro de ensayo","payments"=>{"efectivo"=>12000}})
    refund=db.one("SELECT * FROM refunds WHERE id=?",result.fetch("id"))
    with_web do
      id=refund.fetch("id")
      route="notas-credito/"+id
      case mode
      when "preparar"
        raise "Devolución sin ingreso elegible" unless request(@office,route).fetch("uuid_ingreso")==SOURCE_UUID
        body={"devolucion"=>id,"xml_base64"=>Base64.strict_encode64(signed_credit(refund,original,styles))}
        2.times{request(@office,"notas-credito/preparar",body:body,key:"preparar-nota-ensayo")}
        request(@other,route,denied:true)
        puts JSON.generate(devolucion:id,centavos:refund.fetch("amount"),estado:request(@office,route).fetch("estado"))
      when "perder","recuperar"
        soap=(mode=="perder" ? LostReply : LookupOnly).new(*SatPublicFixture.public_login(File.join(@reference,"timbrado-doc.html")))
        worker=Fiscal::CreditWorker.new(db,Fiscal::TestPac.new(soap),SatPublicFixture::ISSUER,SatPublicFixture::RECIPIENT)
        queue=Fiscal::CreditQueue.new(db,worker)
        entry=db.one("SELECT state FROM fiscal_test_credit_notes WHERE refund=?",id)
        if mode=="perder"
          raise "Ya se intentó este egreso" unless entry.fetch("state")=="preparado"
          queue.process_one
          after=db.one("SELECT state,uuid,stamped_b64 FROM fiscal_test_credit_notes WHERE refund=?",id)
          raise "El PAC no confirmó el envío perdido" unless soap.acknowledged && !after.fetch("uuid") && !after.fetch("stamped_b64")
          puts JSON.generate(respuesta_descartada:true,estado:after.fetch("state"))
        else
          raise "Falta el envío al PAC" if entry.fetch("state")=="preparado"
          queue.process_one
          proof=check_download(db,refund,source,styles)
          puts JSON.generate(proof.merge(consultas_en_esta_ejecucion:soap.queries || 0))
        end
      when "verificar"
        puts JSON.generate(check_download(db,refund,source,styles))
      end
    end
  ensure
    db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  mode,directory,source,resources,kit=ARGV
  abort "Uso: ensayo_nota_credito.rb preparar|perder|recuperar|verificar CARPETA_PRIVADA BD_INGRESO_SINTETICO RECURSOS_PAC ZIP_SAT" unless ARGV.size==5 && %w[preparar perder recuperar verificar].include?(mode)
  raise "Carpeta privada requerida" unless File.realpath(directory)==File.expand_path(directory) && File.stat(directory).owned? && (File.stat(directory).mode&0077).zero?
  File.open(File.join(directory,"ensayo.lock"),File::RDWR|File::CREAT,0600) do |lock|
    abort "Ensayo en curso" unless lock.flock(File::LOCK_EX|File::LOCK_NB)
    target=File.join(directory,"egreso.sqlite")
    unless File.exist?(target)
      abort "Prepare primero el ensayo" unless mode=="preparar"
      ok=system("/usr/bin/sqlite3","-readonly",source,".backup main copia.tmp",chdir:directory)
      abort "No se pudo copiar la venta de ensayo" unless ok
      File.rename(File.join(directory,"copia.tmp"),target)
    end
    CreditHandoffRehearsal.new(target,resources,kit).exercise(mode)
  end
end
