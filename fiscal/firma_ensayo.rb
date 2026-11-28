require "base64"
require "digest"
require "json"
require "nokogiri"
require "openssl"

module Fiscal
  class SandboxSigner
    class Invalid < StandardError; end
    ISSUER={"rfc"=>"EKU9003173C9","nombre"=>"ESCUELA KEMPER URGATE","regimen"=>"601","cp"=>"42501"}.freeze
    RECIPIENT="URE180429TM6"
    SERIAL="30001000000500003416"
    CERT_SHA="92be3ef448e0fd01467f3b0cbd8e77b568d84ea58f22f5afa400b2ec99bbbb53"
    ROOT_XSLT="ab2bcf6c16d49d4bf033591adacbf72a05c822bcb95bdd7341ab2cbd53932527.xslt"
    STYLES_SHA="b5dde12a67f0e872298b83e19da2a1b9d3f673c750faaefbc288656f33134e7d"
    CFDI={"c"=>"http://www.sat.gob.mx/cfd/4"}.freeze

    def self.configured?
      dir=ENV["ANAQUEL_FIRMA_ENSAYO_DIR"]
      ENV["ANAQUEL_FACTURA_ENSAYO"]=="1" && ENV["SF_TEST_ISSUER"]==ISSUER["rfc"] &&
        ENV["SF_TEST_RECIPIENT"]==RECIPIENT && !dir.to_s.empty? &&
        ["csd.cer","csd.key","clave.txt",File.join("xslt",ROOT_XSLT)].all?{|name|File.readable?(File.join(dir,name))}
    end

    def self.from_env
      raise Invalid,"La firma de prueba no está configurada." unless configured?
      new(ENV.fetch("ANAQUEL_FIRMA_ENSAYO_DIR"))
    end

    def self.verify_styles(directory)
      files=Dir.glob(File.join(directory,"*.xslt")).sort
      inventory=files.map{|file|File.basename(file)+" "+Digest::SHA256.file(file).hexdigest+"\n"}.join
      raise Invalid,"Revise el paquete de cadena original de prueba." unless Digest::SHA256.hexdigest(inventory)==STYLES_SHA
    end

    def initialize(directory)
      @directory=directory
      cer=File.binread(File.join(directory,"csd.cer"))
      raise Invalid,"Se requiere el certificado público de ensayo." unless Digest::SHA256.hexdigest(cer)==CERT_SHA
      @cert=OpenSSL::X509::Certificate.new(cer)
      raise Invalid,"El certificado de ensayo está fuera de vigencia." unless Time.now.utc.between?(@cert.not_before,@cert.not_after)
      pem64=Base64.encode64(File.binread(File.join(directory,"csd.key")))
      encrypted="-----BEGIN ENCRYPTED PRIVATE KEY-----\n"+pem64+"-----END ENCRYPTED PRIVATE KEY-----\n"
      @key=OpenSSL::PKey.read(encrypted,File.binread(File.join(directory,"clave.txt")).strip)
      raise Invalid,"La clave de ensayo no corresponde al certificado." unless @cert.check_private_key(@key)
      styles=File.join(directory,"xslt")
      self.class.verify_styles(styles)
      @transform=File.open(File.join(styles,ROOT_XSLT)){|io|Nokogiri::XSLT.parse(io)}
    rescue SystemCallError,OpenSSL::OpenSSLError,Nokogiri::XML::SyntaxError
      raise Invalid,"Revise los recursos de firma de prueba del servidor."
    end

    def issuer
      ISSUER
    end

    def mappings(location)
      path=File.join(@directory,"catalogo.json")
      begin
        data=File.binread(path)
      rescue Errno::ENOENT
        return {}
      end
      catalog=JSON.parse(data)
      raise Invalid,"Revise el catálogo fiscal de prueba del servidor." unless catalog.is_a?(Hash)
      branch=catalog.fetch(location,{})
      raise Invalid,"Revise la configuración de los artículos en el catálogo fiscal de prueba." unless branch.is_a?(Hash)
      branch
    rescue SystemCallError,JSON::ParserError
      raise Invalid,"Revise el catálogo fiscal de prueba del servidor."
    end

    def seal(doc)
      root=doc.root
      unless root && root.name=="Comprobante" && root.namespace&.href==CFDI.fetch("c") &&
          root["Version"]=="4.0" && root["TipoDeComprobante"]=="I" &&
          root.at_xpath("./c:Emisor",CFDI)&.[]("Rfc")==ISSUER.fetch("rfc") &&
          root.at_xpath("./c:Receptor",CFDI)&.[]("Rfc")==RECIPIENT && !root.at_xpath("./c:InformacionGlobal",CFDI) && !doc.internal_subset
        raise Invalid,"El comprobante no corresponde al ingreso individual de ensayo."
      end
      sign_document(doc)
    end

    def sign_credit(doc)
      root=doc.root
      groups=root&.xpath("./c:CfdiRelacionados",CFDI)
      links=root&.xpath("./c:CfdiRelacionados/c:CfdiRelacionado",CFDI)
      if !root || doc.internal_subset || root.name!="Comprobante" || root.namespace&.href!=CFDI.fetch("c") ||
          %w[Version Serie TipoDeComprobante Moneda].map{|k|root[k]}!=%w[4.0 ENSAYONC E MXN] ||
          !root["Folio"].to_s.match?(/\A[0-9A-F]{32}\z/) ||
          root.xpath("./c:Emisor",CFDI).map{|n|n["Rfc"]}!=[ISSUER.fetch("rfc")] ||
          root.xpath("./c:Receptor",CFDI).map{|n|[n["Rfc"],n["UsoCFDI"]]}!=[[RECIPIENT,"G02"]] ||
          !groups.one? || groups.first["TipoRelacion"]!="01" || !links.one? ||
          !links.first["UUID"].to_s.match?(/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i) ||
          root.at_xpath("./c:InformacionGlobal | ./c:Complemento",CFDI)
        raise Invalid,"El comprobante no corresponde a la nota de crédito de ensayo."
      end
      sign_document(doc)
    end

    def seal_global(doc)
      root=doc.root
      receiver=root&.at_xpath("./c:Receptor",CFDI)
      unless root && root.name=="Comprobante" && root.namespace&.href==CFDI.fetch("c") &&
          root["Version"]=="4.0" && root["Serie"]=="ENSAYOGLOBAL" && root["TipoDeComprobante"]=="I" &&
          root["LugarExpedicion"]==ISSUER.fetch("cp") && !doc.internal_subset &&
          root.at_xpath("./c:Emisor",CFDI)&.[]("Rfc")==ISSUER.fetch("rfc") &&
          root.at_xpath("./c:InformacionGlobal",CFDI)&.[]("Periodicidad")=="01" && receiver &&
          %w[Rfc Nombre DomicilioFiscalReceptor RegimenFiscalReceptor UsoCFDI].map{|key|receiver[key]}==
            ["XAXX010101000","PUBLICO EN GENERAL",ISSUER.fetch("cp"),"616","S01"]
        raise Invalid,"El comprobante no corresponde a la factura global diaria de ensayo."
      end
      sign_document(doc)
    end

    private

    def sign_document(doc)
      root=doc.root
      root["NoCertificado"]=SERIAL
      root["Certificado"]=Base64.strict_encode64(@cert.to_der)
      cadena=@transform.apply_to(doc)
      raise Invalid,"La cadena original del comprobante es inválida." unless cadena.start_with?("||4.0|") && cadena.end_with?("||")
      signature=@key.sign(OpenSSL::Digest::SHA256.new,cadena)
      root["Sello"]=Base64.strict_encode64(signature)
      bytes=doc.to_xml(encoding:"UTF-8")
      recovered=@transform.apply_to(Nokogiri::XML(bytes){|config|config.strict.nonet})
      raise Invalid,"El sello del comprobante no se pudo verificar." unless @cert.public_key.verify(OpenSSL::Digest::SHA256.new,signature,recovered)
      bytes
    rescue OpenSSL::OpenSSLError,Nokogiri::XML::SyntaxError
      raise Invalid,"No se pudo sellar el comprobante de ensayo."
    end
  end
end
