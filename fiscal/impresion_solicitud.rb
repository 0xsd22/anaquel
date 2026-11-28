require "nokogiri"
require "base64"
require "digest"
require "date"
require "erb"
require "cgi"
require "uri"
require "rqrcode_core"

module Fiscal
  class InvoicePrint
    CFDI="http://www.sat.gob.mx/cfd/4"
    TFD="http://www.sat.gob.mx/TimbreFiscalDigital"
    XSI="http://www.w3.org/2001/XMLSchema-instance"
    NS={"c"=>CFDI,"t"=>TFD}.freeze
    STATES={"timbrado"=>"Timbrado de ensayo","cancelado"=>"CANCELADO EN ENSAYO",
      "cancelacion_solicitada"=>"Cancelación solicitada · Estado de cancelación sin confirmar",
      "cancelacion_en_proceso"=>"Cancelación en proceso · Estado de cancelación sin confirmar",
      "cancelacion_por_verificar"=>"Cancelación por verificar · Estado de cancelación sin confirmar",
      "cancelacion_rechazada"=>"Cancelación rechazada en el ensayo","cancelacion_no_registrada"=>"Cancelación no registrada en el ensayo"}.freeze
    CSS=File.binread(File.join(__dir__,"impresion_solicitud.css")).force_encoding("UTF-8").freeze
    STYLE_HASH=Base64.strict_encode64(Digest::SHA256.digest(CSS)).freeze
    TEMPLATE=ERB.new(File.read(File.join(__dir__,"impresion_solicitud.erb"),encoding:"UTF-8"))
    attr_reader :root,:stamp,:issuer,:recipient,:concepts,:state,:cadena,:qr_value

    def initialize(record,bytes)
      @state=record.fetch("state")
      original=Base64.strict_decode64(record.fetch("original_b64"))
      invalid unless Digest::SHA256.hexdigest(original)==record.fetch("xml_sha")
      source=parse(original)
      @root=parse(bytes)
      stamps=root.xpath("./c:Complemento/t:TimbreFiscalDigital",NS)
      invalid unless stamps.size==1 && root.xpath(".//t:TimbreFiscalDigital",NS).size==1 && source.xpath(".//t:TimbreFiscalDigital",NS).empty?
      @stamp=stamps.first
      # The PAC adds only the timbre. Prefixes, attribute ordering, formatting,
      # and xsi:schemaLocation are independent of the fiscal values.
      unmarked=root.dup
      complement=unmarked.at_xpath("./c:Complemento",NS)
      complement.xpath("./t:TimbreFiscalDigital",NS).remove
      complement.remove if complement.element_children.empty? && !source.at_xpath("./c:Complemento",NS)
      invalid unless comparable(source)==comparable(unmarked)
      validate_invoice(record)
      @cadena="||"+%w[Version UUID FechaTimbrado RfcProvCertif Leyenda SelloCFD NoCertificadoSAT ].map{|k|v=stamp[k];v.split.join(" ") if v && !v.empty?}.compact.join("|")+"||"
      total=root["Total"].sub(/(\.\d*?)0+\z/,'\1').sub(/\.\z/,"").sub(/\A0+(?=\d)/,"")
      args=[["id",stamp["UUID"]],["re",issuer["Rfc"]],["rr",recipient["Rfc"]],["tt",total],["fe",root["Sello"][-8,8]]]
      @qr_value="https://verificacfdi.facturaelectronica.sat.gob.mx/default.aspx?"+URI.encode_www_form(args)
    rescue Nokogiri::XML::SyntaxError,ArgumentError
      invalid
    end

    def html
      TEMPLATE.result(binding)
    end

    private

    def invalid
      raise Invalid,"El XML no admite una representación impresa verificable de este ingreso de ensayo."
    end

    def parse(xml)
      invalid if xml.bytesize>2*1024*1024
      doc=Nokogiri::XML(xml){|o|o.strict.nonet}
      n=doc.root
      invalid unless !doc.internal_subset && n && n.namespace&.href==CFDI && n.name=="Comprobante" && n["Version"]=="4.0"
      n
    end

    def comparable(n)
      attrs=n.attribute_nodes.reject{|a|a.namespace&.href==XSI && a.name=="schemaLocation"}.map{|a|[a.namespace&.href.to_s,a.name,a.value]}.sort
      [n.namespace&.href,n.name,attrs,n.xpath("text()").map(&:text).reject{|v|v.strip.empty?},n.element_children.map{|v|comparable(v)}]
    end

    def node(n,required,optional,children,ns=CFDI)
      invalid unless n.namespace&.href==ns && required.all?{|attr|!n[attr].to_s.strip.empty?}
      invalid unless n.attribute_nodes.all?{|a|(!a.namespace && (required+optional).include?(a.name)) || (a.namespace&.href==XSI && a.name=="schemaLocation")}
      invalid unless n.xpath("text()").all?{|t|t.text.strip.empty?}
      invalid unless n.element_children.all?{|c|c.namespace&.href==CFDI && children.include?(c.name) || c.namespace&.href==TFD && children.include?("t:"+c.name)}
    end

    def only(n,path,optional:false)
      items=n.xpath(path,NS)
      return if optional && items.empty?
      invalid unless items.one?
      items.first
    end

    def decimal(value)
      invalid unless value.to_s.match?(/\A\d{1,18}(?:\.\d{1,6})?\z/)
      Rational(value)
    end

    def validate_invoice(record)
      node(root,%w[Version Folio Fecha Sello NoCertificado Certificado SubTotal Moneda Total TipoDeComprobante Exportacion LugarExpedicion],
        %w[Serie FormaPago CondicionesDePago Descuento TipoCambio MetodoPago Confirmacion],%w[Emisor Receptor Conceptos Impuestos Complemento])
      invalid unless STATES.key?(state) && root["TipoDeComprobante"]=="I" && root["Moneda"]=="MXN" && root["Exportacion"]=="01" &&
        (!root["TipoCambio"] || decimal(root["TipoCambio"])==1) && [nil,"PUE","PPD"].include?(root["MetodoPago"])
      invalid unless root["NoCertificado"].match?(/\A\d{20}\z/) && decimal(root["Total"])*100==record.fetch("total") &&
        [record.fetch("sale"),record.fetch("sale").delete("-").upcase].include?(root["Folio"])
      @issuer=only(root,"./c:Emisor");@recipient=only(root,"./c:Receptor")
      node(issuer,%w[Rfc Nombre RegimenFiscal],[],[])
      node(recipient,%w[Rfc Nombre DomicilioFiscalReceptor RegimenFiscalReceptor UsoCFDI],[],[])
      invalid unless %w[Rfc Nombre DomicilioFiscalReceptor RegimenFiscalReceptor UsoCFDI].map{|k|recipient[k]}==record.values_at("rfc","nombre","cp","regimen","uso")
      node(only(root,"./c:Complemento"),[],[],["t:TimbreFiscalDigital"])
      node(stamp,%w[Version UUID FechaTimbrado RfcProvCertif SelloCFD NoCertificadoSAT SelloSAT],%w[Leyenda],[],TFD)
      invalid unless [issuer["Rfc"],recipient["Rfc"],stamp["RfcProvCertif"]].all?{|rfc|rfc.match?(/\A[A-ZÑ&]{3,4}\d{6}[A-Z0-9]{3}\z/)}
      invalid unless stamp["Version"]=="1.1" && stamp["UUID"].upcase==record.fetch("uuid").upcase && stamp["SelloCFD"]==root["Sello"] &&
        stamp["NoCertificadoSAT"].match?(/\A\d{20}\z/) && root["Sello"].size>=8
      %w[SelloCFD SelloSAT].each{|k|Base64.strict_decode64(stamp[k])}
      %w[Fecha FechaTimbrado].zip([root,stamp]).each{|k,n|invalid unless n[k].match?(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\z/) && DateTime.iso8601(n[k])}
      container=only(root,"./c:Conceptos")
      node(container,[],[],["Concepto"]);@concepts=container.element_children
      invalid if concepts.empty?
      concepts.each do |c|
        node(c,%w[ClaveProdServ Cantidad ClaveUnidad Descripcion ValorUnitario Importe ObjetoImp],%w[NoIdentificacion Unidad Descuento],["Impuestos"])
        %w[Cantidad ValorUnitario Importe].each{|k|decimal(c[k])}
        invalid if c["Descuento"] && decimal(c["Descuento"])>decimal(c["Importe"])
        validate_taxes(c,false)
      end
      validate_taxes(root,true)
      reconcile_tax_groups
      subtotal=decimal(root["SubTotal"])
      discount=root["Descuento"] ? decimal(root["Descuento"]) : 0
      total_tax=only(root,"./c:Impuestos",optional:true)
      applied=total_tax && total_tax["TotalImpuestosTrasladados"]
      withheld=total_tax && total_tax["TotalImpuestosRetenidos"]
      invalid unless subtotal==concepts.sum{|c|decimal(c["Importe"])}.round(2) &&
        discount==concepts.sum{|c|c["Descuento"] ? decimal(c["Descuento"]) : 0}.round(2) &&
        subtotal-discount+(applied ? decimal(applied) : 0)-(withheld ? decimal(withheld) : 0)==decimal(root["Total"])
    end

    def validate_taxes(parent,global)
      tax=only(parent,"./c:Impuestos",optional:true)
      return unless tax
      node(tax,[],global ? %w[TotalImpuestosRetenidos TotalImpuestosTrasladados] : [],%w[Retenciones Traslados])
      invalid if tax.element_children.empty?
      {"Retenciones"=>"Retencion","Traslados"=>"Traslado"}.each do |section,child|
        group=only(tax,"./c:"+section,optional:true)
        key=section=="Retenciones" ? "TotalImpuestosRetenidos" : "TotalImpuestosTrasladados"
        if group.nil?
          invalid if global && tax[key]
          next
        end
        node(group,[],[],[child]);invalid if group.element_children.empty?
        amounts=[]
        group.element_children.each do |r|
          if global && child=="Retencion"
            node(r,%w[Impuesto Importe],[],[])
          elsif child=="Traslado" && r["TipoFactor"]=="Exento"
            node(r,%w[Base Impuesto TipoFactor],[],[])
          else
            node(r,%w[Base Impuesto TipoFactor TasaOCuota Importe],[],[])
            invalid unless %w[Tasa Cuota].include?(r["TipoFactor"])
          end
          %w[Base TasaOCuota Importe].each{|k|decimal(r[k]) if r[k]}
          amounts<<decimal(r["Importe"]) if r["Importe"]
        end
        if global && (!amounts.empty? || tax[key])
          invalid unless tax[key] && decimal(tax[key])==amounts.sum.round(2)
        end
      end
    end

    # The global retention is grouped by tax, whereas transfers are grouped
    # by tax, factor, and rate. Preserve an exempt transfer without an amount.
    def reconcile_tax_groups
      groups=Hash.new{|h,k|h[k]=[0,0]}
      group_key=->(r){r.name=="Retencion" ? [r.name,r["Impuesto"]] : [r.name,r["Impuesto"],r["TipoFactor"],r["TasaOCuota"] && decimal(r["TasaOCuota"])]}
      concepts.each do |c|
        tax_rows(c).each do |r|
          sums=groups[group_key.call(r)]
          sums[0]+=decimal(r["Base"]);sums[1]+=decimal(r["Importe"]) if r["Importe"]
        end
      end
      tax_rows(root).each do |r|
        sums=groups.delete(group_key.call(r))
        invalid unless sums && (!r["Base"] || decimal(r["Base"])==sums[0].round(2)) &&
          (!r["Importe"] || decimal(r["Importe"])==sums[1].round(2))
      end
      invalid unless groups.empty?
    end

    def h(value)
      CGI.escapeHTML(value.to_s)
    end

    def tax_rows(node)
      node.xpath("./c:Impuestos/c:Traslados/c:Traslado|./c:Impuestos/c:Retenciones/c:Retencion",NS)
    end

    def tax_text(t)
      labels={"Base"=>"Base","TasaOCuota"=>"Tasa o cuota","Importe"=>"Importe"}
      kind=t.name=="Retencion" ? "Retención" : "Traslado"
      [kind+" "+t["Impuesto"],t["TipoFactor"],*labels.map{|k,label|label+" "+t[k] if t[k]}].compact.join(" · ")
    end

    def qr_svg
      matrix=RQRCodeCore::QRCode.new(qr_value,level: :m).modules
      size=matrix.size+8
      path=matrix.flat_map.with_index{|row,y|row.each_index.select{|x|row[x]}.map{|x|"M#{4+x} #{4+y}h1v1h-1z"}}.join
      %(<svg xmlns="http://www.w3.org/2000/svg" class="qr" role="img" aria-label="Código QR de verificación del CFDI de ensayo" viewBox="0 0 #{size} #{size}" shape-rendering="crispEdges"><rect width="#{size}" height="#{size}" fill="white"/><path d="#{path}" fill="black"/></svg>)
    end
  end
end
