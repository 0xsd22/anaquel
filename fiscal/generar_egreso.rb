require_relative "impresion_solicitud"
require_relative "importes_xml"

module Fiscal
  # The worker supplies the verified and location-scoped income for this paid refund.
  class CreditGenerator
    class Invalid < StandardError; end
    include ImportesXML
    NS=InvoicePrint::NS
    ROUNDING="El redondeo del egreso no concilia con las partidas del ingreso y los reembolsos. Revise el XML con contabilidad."

    def self.build(db:,refund:,source:,issued_at:)
      new(db,refund,source,issued_at).build
    end

    def initialize(db,refund,source,issued_at)
      @db,@refund,@source,@issued_at=db,refund,source,issued_at
    end

    def build
      record=@source.merge("xml_sha"=>@source.fetch("source_xml_sha"),"uuid"=>@source.fetch("source_uuid"))
      begin
        income=InvoicePrint.new(record,Base64.strict_decode64(record.fetch("stamped_b64")))
      rescue ::Invalid,ArgumentError
        raise Invalid,"Revise el XML timbrado del ingreso y sus importes antes de generar el egreso."
      end
      root=income.root
      unless root["MetodoPago"]=="PUE" && root["FormaPago"].to_s.match?(/\A\d{2}\z/) && root["FormaPago"]!="99"
        raise Invalid,"El ingreso requiere una forma de pago identificada y pago en una exhibición."
      end
      sale,book,code,sold,qty,price,refund_amount=@source.values_at("sale","book","code","sold_quantity","quantity","price","amount")
      receipts=@db.rows("SELECT id,quantity FROM refunds WHERE sale=? AND book=?",sale,book)
      unless [sold,qty,price].all?{|v|v.is_a?(Integer) && v.positive?} && price*qty==refund_amount &&
             receipts.any?{|r|r.values_at("id","quantity")==[@refund,qty]}
        raise Invalid,"La partida de devolución no coincide con las unidades e importe reembolsados."
      end
      matches=income.concepts.select{|c|c["NoIdentificacion"]==code}
      books=@db.one("SELECT count(*) AS n FROM sale_lines WHERE sale=? AND code=?",sale,code).fetch("n")
      unless !code.to_s.empty? && matches.one? && books==1 && Rational(matches.first["Cantidad"])==sold
        raise Invalid,"El código y la cantidad vendida deben identificar un único concepto de la factura original."
      end
      line=matches.first
      vat=tax_treatment(line)
      gross=micros(line["Importe"])
      discount=micros(line["Descuento"] || "0")
      transfer=line.at_xpath("c:Impuestos/c:Traslados/c:Traslado",NS)
      tax=transfer && transfer["Importe"] ? micros(transfer["Importe"]) : 0
      unless cents(gross-discount+tax)==sold*price && (!transfer || micros(transfer["Base"])==gross-discount)
        raise Invalid,"El importe fiscal de la partida no coincide con el precio cobrado."
      end
      if vat=="16" && (tax-Rational((gross-discount)*16,100).round).abs>1
        raise Invalid,"El IVA asentado en la partida requiere revisión."
      end
      unless (Rational(line["ValorUnitario"])*sold-Rational(line["Importe"])).abs<=Rational(sold+1,2_000_000)
        raise Invalid,"El valor unitario y el importe de la partida requieren revisión."
      end

      # Project each posted return and the remaining units independently. A set of
      # notes with individually plausible totals can still over-credit a rounded tax cent.
      quantities=receipts.map{|r|r.fetch("quantity")}
      raise Invalid,"Revise las cantidades de las devoluciones." unless quantities.all?{|n|n.is_a?(Integer) && n.positive?}
      remaining=sold-quantities.sum
      raise Invalid,"Las devoluciones exceden la cantidad facturada." if remaining.negative?
      quantities<<remaining if remaining.positive?
      amounts=[gross,discount,tax]
      portions=quantities.uniq.to_h do |n|
        [n,amounts.map{|v|Rational(v*n,sold).round}]
      end
      paid_in_full=quantities.all? do |n|
        a,d,t=portions.fetch(n).map{|v|cents(v)}
        a-d+t==n*price
      end
      unless paid_in_full &&
             amounts.each_index.all?{|i|quantities.sum{|n|cents(portions.fetch(n)[i])}==cents(amounts[i])}
        raise Invalid,ROUNDING
      end
      amount,rebate,iva=portions.fetch(qty)
      base=amount-rebate
      attrs=line.attribute_nodes.reject(&:namespace).to_h{|a|[a.name,a.value]}
      attrs.merge!("Cantidad"=>qty.to_s,"Importe"=>decimal(amount))
      attrs["Descuento"]=decimal(rebate) if line["Descuento"]
      head={"xmlns:cfdi"=>InvoicePrint::CFDI,"xmlns:xsi"=>InvoicePrint::XSI,
            "xsi:schemaLocation"=>InvoicePrint::CFDI+" http://www.sat.gob.mx/sitio_internet/cfd/4/cfdv40.xsd",
            "Version"=>"4.0","Serie"=>"ENSAYONC","Folio"=>@refund.delete("-").upcase,"Fecha"=>@issued_at.strftime("%Y-%m-%dT%H:%M:%S"),
            "TipoDeComprobante"=>"E","FormaPago"=>root["FormaPago"],"MetodoPago"=>"PUE","Moneda"=>"MXN","Exportacion"=>"01",
            "LugarExpedicion"=>root["LugarExpedicion"],"SubTotal"=>money(cents(amount)),"Total"=>money(refund_amount)}
      head["Descuento"]=money(cents(rebate)) if line["Descuento"]
      issuer=income.issuer.attribute_nodes.reject(&:namespace).to_h{|a|[a.name,a.value]}
      receiver=income.recipient.attribute_nodes.reject(&:namespace).to_h{|a|[a.name,a.value]}.merge("UsoCFDI"=>"G02")
      note=Nokogiri::XML::Builder.new(encoding:"UTF-8") do |xml|
        xml["cfdi"].Comprobante(head) do
          xml["cfdi"].CfdiRelacionados("TipoRelacion"=>"01"){xml["cfdi"].CfdiRelacionado("UUID"=>record.fetch("uuid"))}
          xml["cfdi"].Emisor(issuer)
          xml["cfdi"].Receptor(receiver)
          xml["cfdi"].Conceptos do
            xml["cfdi"].Concepto(attrs){write_transfer(xml,vat,base,iva,false)}
          end
          write_transfer(xml,vat,base,iva,true)
        end
      end.doc
      reconcile_prior_notes(root,note.root)
      note
    end

    private

    # Different SKUs can share one rounded tax group in an income. Reserve
    # the amounts of all registered credit notes, including pending PAC sends.
    def reconcile_prior_notes(income,note)
      limit=fiscal_totals(income)
      used=fiscal_totals(note)
      previous=@db.rows(<<~SQL,@source.fetch("sale"),@source.fetch("source_uuid"),@refund)
        SELECT xml_sha,original_b64 FROM fiscal_test_credit_notes WHERE sale=? AND source_uuid=? AND refund<>?
      SQL
      previous.each do |row|
        bytes=Base64.strict_decode64(row.fetch("original_b64"))
        raise Invalid,"Revise la integridad de las notas anteriores." unless Digest::SHA256.hexdigest(bytes)==row.fetch("xml_sha")
        doc=Nokogiri::XML(bytes){|o|o.strict.nonet}
        unless !doc.internal_subset && doc.root&.namespace&.href==InvoicePrint::CFDI && doc.root["TipoDeComprobante"]=="E"
          raise Invalid,"Revise las notas anteriores del ingreso."
        end
        fiscal_totals(doc.root).each{|key,amount|used[key]+=amount}
      end
      raise Invalid,ROUNDING unless used.all?{|key,amount|limit.key?(key) && amount<=limit[key]}
      if used["Total"]==limit["Total"] && limit.any?{|key,amount|used[key]!=amount}
        raise Invalid,ROUNDING
      end
    rescue ArgumentError,Nokogiri::XML::SyntaxError
      raise Invalid,"Revise los importes de las notas anteriores del ingreso."
    end

    def fiscal_totals(root)
      totals=Hash.new(0)
      totals["SubTotal"]=header_amount(root["SubTotal"])
      totals["Descuento"]=header_amount(root["Descuento"] || "0")
      totals["Total"]=header_amount(root["Total"])
      tax=0
      root.xpath("c:Impuestos/c:Traslados/c:Traslado|c:Impuestos/c:Retenciones/c:Retencion",NS).each do |r|
        group=[r.name,r["Impuesto"],r["TipoFactor"],r["TasaOCuota"] && Rational(r["TasaOCuota"])]
        totals[[group,"Base"]]+=header_amount(r["Base"]) if r.name=="Traslado"
        unless r["TipoFactor"]=="Exento"
          amount=header_amount(r["Importe"])
          totals[[group,"Importe"]]+=amount
          tax+=r.name=="Retencion" ? -amount : amount
        end
      end
      unless totals["SubTotal"]-totals["Descuento"]+tax==totals["Total"]
        raise Invalid,"Revise el subtotal, los impuestos y el total del comprobante relacionado."
      end
      totals
    end

    def header_amount(value)
      raise Invalid,"Revise los importes en pesos del comprobante relacionado." unless value.to_s.match?(/\A\d{1,18}(?:\.\d{1,6})?\z/)
      number=Rational(value)
      raise Invalid,"Revise el redondeo en centavos del comprobante relacionado." unless number==number.round(2)
      number
    end

    def micros(text)
      (Rational(text)*1_000_000).to_i
    end

    def tax_treatment(line)
      tax=line.at_xpath("c:Impuestos",NS)
      return "no_objeto" if line["ObjetoImp"]=="01" && !tax
      rows=line.xpath("c:Impuestos/c:Traslados/c:Traslado",NS)
      if line["ObjetoImp"]=="02" && rows.one? && !tax.at_xpath("c:Retenciones",NS) && rows.first["Impuesto"]=="002"
        value=rows.first
        return "exento" if value["TipoFactor"]=="Exento"
        if value["TipoFactor"]=="Tasa"
          rate=Rational(value["TasaOCuota"])
          return "0" if rate.zero? && micros(value["Importe"]).zero?
          return "16" if rate==Rational(16,100)
        end
      end
      raise Invalid,"El tratamiento fiscal de la partida requiere revisión antes de generar la nota."
    end

    def write_transfer(xml,vat,base,iva,header)
      return if vat=="no_objeto"
      attrs=header && vat!="exento" ? {"TotalImpuestosTrasladados"=>money(cents(iva))} : {}
      amount=header ? money(cents(iva)) : decimal(iva)
      taxable=header ? money(cents(base)) : decimal(base)
      xml["cfdi"].Impuestos(attrs) do
        xml["cfdi"].Traslados{xml["cfdi"].Traslado(transfer(vat,taxable,amount))}
      end
    end
  end
end
