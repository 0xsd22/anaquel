require "net/http"
require "openssl"
require "nokogiri"
require "base64"

module Fiscal
  class ContractError < StandardError; end
  # A cancellation response may wrap the receipt in a SOAP envelope.
  def self.cancellation_receipt_for?(bytes,uuid)
    return false if bytes.to_s.empty? || !TestPac::UUID.match?(uuid.to_s)
    doc=Nokogiri::XML(bytes){|options|options.strict.nonet}
    return false if doc.internal_subset
    receipt=doc.xpath("//*[local-name()='Acuse' or local-name()='CancelaCFDResult']")
    return false if receipt.empty?
    keys=".//*[local-name()='UUID'] | .//@*[local-name()='UUID']"
    expected=[uuid.upcase]
    receipt.any?{|node|node.xpath(keys).map{|id|id.content.strip.upcase}.uniq==expected} &&
      doc.xpath("//*[local-name()='UUID'] | //@*[local-name()='UUID']").all?{|id|id.content.strip.upcase==uuid.upcase}
  rescue Nokogiri::XML::SyntaxError
    false
  end

  class ProviderError < StandardError
    attr_reader :code
    def initialize(code,diagnostic=nil)
      @code=code
      # Provider messages sometimes echo supplied data. Only emit known field names.
      fields=%w[emailNotifica correo email uuid uuids rfcEmisor csdCer csdKey csdPassword derCertCSD derKeyCSD contrasenaCSD certificado motivo].select do |name|
        diagnostic.to_s.match?(/\b#{name}\b/i)
      end
      hint=fields.empty? ? "" : " (#{fields.join(", ")})"
      super("Código PAC #{code}#{hint}")
    end
  end

  # The PAC's documentation and downloadable examples use different parameter
  # spellings for cancellation. The test WSDL determines names, order and XML namespace.
  class TestSoap
    HOST="testing.solucionfactible.com"
    SERVICES={"timbrar"=>"Timbrado","cancelarAsincrono"=>"Cancelacion","cancelar"=>"Cancelacion",
              "getStatusCancelacionAsincrona"=>"Cancelacion","buscar"=>"Utilerias","getEstatusCFDI"=>"Utilerias"}.freeze
    NS={"w"=>"http://schemas.xmlsoap.org/wsdl/","s"=>"http://schemas.xmlsoap.org/wsdl/soap/",
        "x"=>"http://www.w3.org/2001/XMLSchema","e"=>"http://schemas.xmlsoap.org/soap/envelope/"}.freeze
    def initialize(user,password)
      @auth={"usuario"=>user,"password"=>password}
      @wsdls={}
    end

    def fetch(service,request)
      raise ContractError,"Servicio de pruebas desconocido" unless SERVICES.value?(service)
      http=Net::HTTP.new(HOST,443,nil)
      http.use_ssl=true
      http.verify_mode=OpenSSL::SSL::VERIFY_PEER
      http.open_timeout=8
      http.read_timeout=30
      http.max_retries=0
      response=http.start { |connection| connection.request(request) }
      raise ContractError,"HTTP #{response.code} del PAC" unless response.is_a?(Net::HTTPSuccess)
      response.body
    end

    def xml(bytes)
      doc=Nokogiri::XML(bytes) { |options| options.strict.nonet }
      raise ContractError,"Documento XML no admitido" if doc.internal_subset
      doc
    end

    def split_qname(node,name)
      prefix,local=name.to_s.split(":",2)
      local ? [node.namespaces["xmlns:"+prefix],local] : [node.namespaces["xmlns"],prefix]
    end

    def declaration(doc,namespace,kind,name)
      doc.xpath("//x:schema",NS).select { |s| s["targetNamespace"]==namespace }.each do |schema|
        found=schema.xpath("x:"+kind,NS).find { |candidate| candidate["name"]==name }
        return found if found
      end
      raise ContractError,"El WSDL requiere una declaración no disponible"
    end

    def append_fields(doc,element,parent,params)
      schema=element.ancestors.find { |a| a.name=="schema" }
      complex=element.at_xpath("x:complexType",NS)
      unless complex
        namespace,type=split_qname(element,element["type"])
        complex=declaration(doc,namespace,"complexType",type)
      end
      sequence=complex.at_xpath("x:sequence",NS)
      raise ContractError,"Estructura WSDL no reconocida" unless sequence
      remaining=params.dup
      fields=sequence.xpath("x:element",NS)
      if fields.size==1 && fields.first["type"].to_s.split(":").last=="RequestBuscar" && params.key?("parametros")
        remaining={fields.first["name"]=>params}
      end
      fields.each do |field|
        name=field["name"]
        raise ContractError,"Campo WSDL no reconocido" unless name
        canonical={"user"=>"usuario","pass"=>"password","transactionId"=>"consulta","uuid"=>"consulta"}.fetch(name,name)
        # The cancellation payload uses the fiscal UUID string. Status queries use the transaction UUID.
        canonical="uuid" if canonical=="consulta" && remaining.key?("uuid")
        value=remaining.delete(canonical)
        next if value.nil? && field["minOccurs"]=="0"
        child=Nokogiri::XML::Node.new(name,parent.document)
        parent.add_child(child)
        field_schema=field.ancestors.find { |a| a.name=="schema" } || schema
        qualified=field["form"]=="qualified" || (field["form"].nil? && field_schema["elementFormDefault"]=="qualified")
        if qualified
          child.namespace=child.add_namespace_definition("sf#{child.ancestors.size}",field_schema["targetNamespace"])
        else
          child.namespace=nil
        end
        if value.nil?
          raise ContractError,"Campo requerido por el PAC: #{name}" unless field["nillable"]=="true"
          child.add_namespace_definition("xsi","http://www.w3.org/2001/XMLSchema-instance")
          child["xsi:nil"]="true"
        elsif value.is_a?(Hash)
          append_fields(doc,field,child,value)
        else
          child.content=value.to_s
        end
      end
      raise ContractError,"El WSDL no reconoce campos solicitados" unless remaining.empty?
    end

    def envelope(wsdl,op,params)
      binding=wsdl.xpath("//w:binding/w:operation",NS).find { |n| n["name"]==op && n.at_xpath("s:operation",NS) }
      raise ContractError,"Operación SOAP 1.1 no encontrada" unless binding
      action=binding.at_xpath("s:operation",NS)["soapAction"]
      _,type=split_qname(binding.parent,binding.parent["type"])
      port_type=wsdl.xpath("//w:portType",NS).find { |n| n["name"]==type }
      operation=port_type && port_type.xpath("w:operation",NS).find { |n| n["name"]==op }
      input=operation && operation.at_xpath("w:input",NS)
      raise ContractError,"Falta mensaje de entrada WSDL" unless input
      _,msg=split_qname(input,input["message"])
      message=wsdl.xpath("//w:message",NS).find { |n| n["name"]==msg }
      part=message && message.at_xpath("w:part",NS)
      raise ContractError,"Mensaje SOAP no admitido" unless part
      namespace,wrapper=split_qname(part,part["element"])
      root=declaration(wsdl,namespace,"element",wrapper)
      soap=xml('<soap:Envelope xmlns:soap="http://schemas.xmlsoap.org/soap/envelope/"><soap:Body/></soap:Envelope>')
      wrap=Nokogiri::XML::Node.new(wrapper,soap)
      soap.root.element_children.first.add_child(wrap)
      wrap.namespace=wrap.add_namespace_definition("pac",namespace)
      append_fields(wsdl,root,wrap,@auth.merge(params))
      [soap.to_xml,action]
    end

    def request_parts(op,params)
      service=SERVICES.fetch(op)
      path="/ws/services/"+service
      wsdl=(@wsdls[service] ||= xml(fetch(service,Net::HTTP::Get.new(path+"?wsdl"))))
      body,action=envelope(wsdl,op,params)
      raise ContractError,"Solicitud de timbrado excede 5 MB" if op=="timbrar" && body.bytesize>5_000_000
      [service,path,body,action]
    end
    def call(op,params)
      service,path,body,action=request_parts(op,params)
      post=Net::HTTP::Post.new(path)
      post["Content-Type"]="text/xml; charset=utf-8"
      post["SOAPAction"]='"'+action.to_s+'"'
      post.body=body
      response=xml(fetch(service,post))
      result=response.at_xpath("/e:Envelope/e:Body/*[not(local-name()='Fault')]/*[local-name()='return']",NS)
      raise ContractError,"Respuesta SOAP sin resultado" unless result
      result
    end
  end

  class TestPac
    UUID=/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i
    def initialize(soap, cancellation_fields: {})
      @soap=soap
      @cancellation_fields=cancellation_fields
    end
    def field(node,key)
      node.at_xpath("./*[local-name()='#{key}']")&.text
    end
    def status(node)
      value=field(node,"status")
      raise ContractError,"Respuesta sin código de operación" unless value.to_s.match?(/\A\d+\z/)
      Integer(value,10)
    end
    def stamp(bytes)
      result=@soap.call("timbrar",{"cfdi"=>Base64.strict_encode64(bytes),"zip"=>"false"})
      raise ProviderError,status(result) unless status(result)==200
      stamps=result.xpath("./*[local-name()='resultados']")
      raise ContractError,"Se esperaba un resultado por comprobante" unless stamps.size==1
      stamp=stamps.first
      raise ProviderError,status(stamp) unless status(stamp)==200
      stamped_document(stamp)
    end
    def recover(original)
      response=@soap.call("getEstatusCFDI",{"cfdi"=>Base64.strict_encode64(original)})
      code=status(response)
      raise ProviderError,code unless [202,307].include?(code)
      [*stamped_document(response),code==202 ? "cancelado" : "timbrado"]
    end
    def stamped_document(stamp)
      uuid=field(stamp,"uuid").to_s.upcase
      raise ContractError,"UUID de timbrado inválido" unless uuid.match?(UUID)
      [uuid,Base64.strict_decode64(field(stamp,"cfdiTimbrado").to_s.gsub(/\s+/,""))]
    end
    def cancel(uuid,issuer,reason,replacement)
      params={"uuid"=>[uuid,reason,replacement].join("|"),"rfcEmisor"=>issuer}
      result=@soap.call("cancelarAsincrono",params.merge(@cancellation_fields))
      code=status(result)
      return [code,nil] if code==701
      raise ProviderError.new(code,field(result,"mensaje")) unless code==200
      id=field(result,"mensaje").to_s.strip
      raise ContractError,"El PAC no devolvió ID de transacción" unless id.match?(UUID)
      [code,id.upcase]
    end
    def cancellation_status(transaction)
      result=@soap.call("getStatusCancelacionAsincrona",{"consulta"=>transaction})
      code=status(result)
      raise ProviderError,code unless [200,204,211,213,702].include?(code)
      value=field(result,"acuseSAT") || field(result,"acuseSat")
      ack=if !value.to_s.strip.empty?
        value.lstrip.start_with?("<") ? value : Base64.strict_decode64(value.gsub(/\s+/,""))
      end
      [code,ack]
    end
    def certificate_status(uuid,issuer)
      result=@soap.call("buscar",{"parametros"=>{"uuid"=>uuid,"emisorRFC"=>issuer}})
      raise ProviderError,status(result) unless status(result)==200
      found=result.xpath("./*[local-name()='cfdis']").select { |row| field(row,"uuid").to_s.upcase==uuid && field(row,"emisorRFC")==issuer }
      return "sin_resultado" if found.empty?
      raise ContractError,"Consulta ambigua de UUID" unless found.size==1
      {"true"=>"cancelado","1"=>"cancelado","false"=>"vigente","0"=>"vigente"}.fetch(field(found.first,"cancelado")) { raise ContractError,"Estado fiscal desconocido" }
    end
  end
end
