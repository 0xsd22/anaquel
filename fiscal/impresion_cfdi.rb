require_relative "../bin/ensayo_navegador"
require "erb"
require "cgi"
require "uri"
require "zlib"
require "rubygems/package"
require "nokogiri"
require "sqlite3"
require "digest"
require "openssl"

class PrintedTestInvoice
  ORIGINAL="d5430feae8d8c87976d4f684084a31f4afe070d0d79cbc3a4e238f74e5ec305c"
  STAMPED="e93b05cf0c7726c0af153ed0b4cc04793b5f94b702ad9dada1e69128eb086d47"
  UUID="79A3434F-7C60-46BC-8FC8-C16BD57AB0A1"
  CFDI="http://www.sat.gob.mx/cfd/4"
  TFD="http://www.sat.gob.mx/TimbreFiscalDigital"
  NS={"c"=>CFDI,"t"=>TFD}.freeze
  attr_reader :root,:stamp,:issuer,:recipient,:concepts,:tax,:cadena,:qr_value

  def initialize(evidence)
    db=SQLite3::Database.new(File.join(evidence,"respuesta-perdida.sqlite"),readonly:true)
    db.results_as_hash=true
    rows=db.execute("SELECT f.xml_sha,f.original_b64,f.stamped_b64,f.uuid,f.state,s.total FROM fiscal_test_invoices f JOIN sales s ON s.id=f.sale")
    raise "Se requiere el expediente de timbrado sintético" unless rows.size==1
    r=rows.first
    original=Base64.strict_decode64(r.fetch("original_b64"))
    printed=Base64.strict_decode64(r.fetch("stamped_b64"))
    raise "El XML no es el comprobante sintético aprobado" unless r["state"]=="timbrado" && r["uuid"]==UUID && r["xml_sha"]==ORIGINAL && Digest::SHA256.hexdigest(original)==ORIGINAL && Digest::SHA256.hexdigest(printed)==STAMPED
    a=Nokogiri::XML(original) { |o| o.strict.nonet }
    b=Nokogiri::XML(printed) { |o| o.strict.nonet }
    @root=b.root
    raise "Comprobante no reconocido" unless !a.internal_subset && !b.internal_subset && root.namespace.href==CFDI && root.name=="Comprobante" && root["Version"]=="4.0"
    marks=root.xpath("./c:Complemento/t:TimbreFiscalDigital",NS)
    @stamp=marks.first
    raise "No coincide el timbre original" unless marks.size==1 && stamp["UUID"]==UUID && stamp["Version"]=="1.1" && stamp["SelloCFD"]==a.root["Sello"] && a.root["Sello"]==root["Sello"]
    @issuer=root.at_xpath("./c:Emisor",NS)
    @recipient=root.at_xpath("./c:Receptor",NS)
    @concepts=root.xpath("./c:Conceptos/c:Concepto",NS)
    @tax=root.at_xpath("./c:Impuestos/c:Traslados/c:Traslado",NS)
    raise "Datos fiscales ajenos al ensayo" unless issuer["Rfc"]=="EKU9003173C9" && recipient["Rfc"]=="URE180429TM6" && root["Moneda"]=="MXN" && root["TipoDeComprobante"]=="I" && tax["Impuesto"]=="002" && tax["TipoFactor"]=="Exento"
    subtotal=concepts.sum do |item|
      amount=Rational(item["Cantidad"])*Rational(item["ValorUnitario"])
      raise "Importe de concepto incorrecto" unless amount==Rational(item["Importe"])
      amount
    end
    total=Rational(root["Total"])
    raise "El impuesto o el total no concuerdan con la venta" unless subtotal==Rational(root["SubTotal"]) && subtotal==Rational(tax["Base"]) && total==subtotal && total*100==r["total"]
    @cadena="||"+%w[Version UUID FechaTimbrado RfcProvCertif Leyenda SelloCFD NoCertificadoSAT].map { |key| value=stamp[key];value.to_s.split.join(" ") unless value.to_s.empty? }.compact.join("|")+"||"
    amount=root["Total"].sub(/(\.\d*?)0+\z/,'\1').sub(/\.\z/,"")
    @qr_value="https://verificacfdi.facturaelectronica.sat.gob.mx/default.aspx?"+URI.encode_www_form([["id",stamp["UUID"]],["re",issuer["Rfc"]],["rr",recipient["Rfc"]],["tt",amount],["fe",root["Sello"][-8,8]]])
  ensure
    db.close if db
  end

  def h(value)
    CGI.escapeHTML(value.to_s)
  end

  def qr_svg
    matrix=RQRCodeCore::QRCode.new(qr_value,level: :m).modules
    size=matrix.size+8
    runs=[]
    matrix.each_with_index do |row,y|
      x=0
      while x<row.size
        if row[x]
          start=x
          x+=1 while x<row.size && row[x]
          length=x-start
          runs << "M#{start+4} #{y+4}h#{length}v1h-#{length}z"
        else
          x+=1
        end
      end
    end
    %(<svg xmlns="http://www.w3.org/2000/svg" class="qr" role="img" aria-label="Código QR de verificación del CFDI de ensayo" viewBox="0 0 #{size} #{size}" shape-rendering="crispEdges"><rect width="#{size}" height="#{size}" fill="white"/><path d="#{runs.join}" fill="black"/></svg>)
  end

  def html
    ERB.new(File.read(File.join(__dir__,"factura_ensayo.erb"))).result(binding)
  end

  def verify_pdf_text(text)
    flat=text.gsub(/[[:space:]]+/,"")
    expected=[UUID,root["Serie"],root["Folio"],root["Total"],issuer["Rfc"],issuer["Nombre"],recipient["Rfc"],recipient["Nombre"],root["NoCertificado"],stamp["NoCertificadoSAT"],root["Fecha"],stamp["FechaTimbrado"],stamp["RfcProvCertif"],root["Sello"],stamp["SelloSAT"],cadena,"ENSAYO · SIN VALIDEZ FISCAL","Este documento es una representación impresa de un CFDI."]
    expected+=concepts.map{|c|c["Descripcion"]}
    expected.each_with_index{|value,index|raise "Falta un dato en el texto del PDF (#{index+1})" unless flat.include?(value.gsub(/[[:space:]]+/,""))}
  end
end

class InvoicePrintRun
  QR_GEM_SHA="cf4989dc82d24e2877984738c4ee569308625fed2a810960f1b02d68d0308d1a"
  JSQR_SRI="sha512-dxLob7q65Xg2DvstYkRpkYtmKm2sPJ9oFhrhmudT1dZvNFFTlroai3AWSpLey/w5vMcLBXRgOJsbXpdN9HzU/A=="
  def qr_tools(runtime,temp)
    gem=File.join(runtime,"rqrcode_core-1.2.0.gem")
    archive=File.join(runtime,"jsqr-1.4.0.tgz")
    raise "Paquete QR de Ruby no verificado" unless Digest::SHA256.file(gem).hexdigest==QR_GEM_SHA
    raise "Lector de QR no verificado" unless "sha512-"+Base64.strict_encode64(Digest::SHA512.file(archive).digest)==JSQR_SRI
    dest=File.join(temp,"rqrcode")
    Gem::Package.new(gem).extract_files(dest)
    $LOAD_PATH.unshift(File.join(dest,"lib"))
    require "rqrcode_core"
    Zlib::GzipReader.open(archive) do |stream|
      Gem::Package::TarReader.new(stream).each{|entry|return entry.read if entry.file? && entry.full_name=="package/dist/jsQR.js"}
    end
    raise "Paquete lector sin jsQR"
  end

  def decode(page,reader,raster)
    page.go("about:blank")
    page.command("Runtime.evaluate",{expression:reader})
    decoded=page.js(<<~'JS',Base64.strict_encode64(File.binread(raster)))
      const data=arguments[0];
      return (async () => {
        const image=new Image();
        image.src='data:image/png;base64,'+data;
        await image.decode();
        const canvas=document.createElement('canvas');
        canvas.width=image.naturalWidth; canvas.height=image.naturalHeight;
        const ctx=canvas.getContext('2d');
        ctx.drawImage(image,0,0);
        const pixels=ctx.getImageData(0,0,canvas.width,canvas.height);
        const result=jsQR(pixels.data,pixels.width,pixels.height,{inversionAttempts:'dontInvert'});
        if(!result)return null;
        const {topLeftCorner:a,topRightCorner:b,bottomLeftCorner:c}=result.location;
        return {value:result.data, sideMm:Math.min(Math.hypot(a.x-b.x,a.y-b.y),Math.hypot(a.x-c.x,a.y-c.y))*215.9/canvas.width};
      })();
    JS
    raise "El lector independiente no pudo leer el QR del PDF" unless decoded
    decoded
  end

  def run(evidence,runtime,output)
    invoice=PrintedTestInvoice.new(evidence)
    FileUtils.mkdir_p(output,mode:0700)
    Dir.mktmpdir("cfdi-procesar-") do |temp|
      reader=qr_tools(runtime,temp)
      html_path=File.join(temp,"factura.html")
      File.binwrite(html_path,invoice.html)
      page=PipeDriver.new(File::NULL)
      begin
        version=page.open(ENV.fetch("CHROMIUM_BINARY",File.join(runtime,"chrome-headless-shell-mac-arm64","chrome-headless-shell")),File.join(temp,"chrome"))
        page.go("file://"+URI::DEFAULT_PARSER.escape(html_path))
        data=page.command("Page.printToPDF",{preferCSSPageSize:true,displayHeaderFooter:false,printBackground:true}).fetch("data")
        pdf_path=File.join(temp,"factura.pdf")
        File.binwrite(pdf_path,Base64.strict_decode64(data))
        png_path=File.join(temp,"pagina.png")
        info,_,status=Open3.capture3("/usr/bin/osascript","-l","JavaScript",File.join(__dir__,"verificar_pdf.js"),pdf_path,png_path)
        raise "PDFKit no pudo leer la página carta" unless status.success?
        pdf=JSON.parse(info)
        invoice.verify_pdf_text(pdf.fetch("text"))
        qr=decode(page,reader,png_path)
        raise "El QR difiere de la expresión fiscal esperada" unless qr["value"]==invoice.qr_value && qr["sideMm"]>=27.5
        args=URI.decode_www_form(URI.parse(qr["value"]).query).to_h
        raise "Campos QR incorrectos" unless args.keys.sort==%w[fe id re rr tt] && args["id"]==invoice.stamp["UUID"] && args["re"]==invoice.issuer["Rfc"] && args["rr"]==invoice.recipient["Rfc"] && Rational(args["tt"])==Rational(invoice.root["Total"]) && args["fe"]==invoice.root["Sello"][-8,8]
        final=Dir.mktmpdir("factura-carta-",output)
        FileUtils.cp(html_path,File.join(final,"factura-ensayo.html"))
        FileUtils.cp(pdf_path,File.join(final,"factura-ensayo.pdf"))
        summary={uuid:invoice.stamp["UUID"],total:invoice.root["Total"],moneda:invoice.root["Moneda"],paginas:pdf["pages"],tamano_puntos:[pdf["width"],pdf["height"]],qr_leido:true,qr_lado_mm:qr["sideMm"].round(1),texto_pdf_verificado:true,sha256_xml:PrintedTestInvoice::STAMPED,sha256_pdf:Digest::SHA256.file(pdf_path).hexdigest,navegador:version}
        File.write(File.join(final,"verificacion.json"),JSON.pretty_generate(summary)+"\n")
        puts JSON.generate(summary.merge(carpeta:final))
      ensure
        page.close if page
      end
    end
  end
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  abort "Uso: ruby fiscal/impresion_cfdi.rb CARPETA_EXPEDIENTE_PAC CARPETA_HERRAMIENTAS CARPETA_SALIDA" unless ARGV.size==3
  begin
    InvoicePrintRun.new.run(*ARGV.map{|p|File.expand_path(p)})
  rescue StandardError=>e
    warn e.is_a?(RuntimeError) ? e.message : "Error de representación impresa (#{e.class})"
    exit 1
  end
end
