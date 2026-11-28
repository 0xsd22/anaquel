require_relative "importes_xml"
require_relative "formas_ingreso"
require "nokogiri"
require "date"

module Fiscal
  # Builds a single domestic MXN CFDI in memory from a scoped native request.
  # The caller supplies trusted branch mappings, the test issuer and the local
  # time, then signs and stores the exact document within the write transaction.
  class IncomeGenerator
    class Invalid < StandardError; end
    CFDI="http://www.sat.gob.mx/cfd/4"
    XSI="http://www.w3.org/2001/XMLSchema-instance"
    RECEIVER=%w[rfc nombre cp regimen uso].freeze
    TAXES=%w[16 0 exento no_objeto].freeze
    include ImportesXML
    UUID=/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i
    RFC=/\A[A-ZÑ&]{3,4}[0-9]{6}[A-Z0-9]{3}\z/

    def self.build(db:,request:,mappings:,issuer:,issued_at:)
      new(db,request,mappings,issuer,issued_at).build
    end

    def initialize(db,request,mappings,issuer,issued_at)
      @db,@request,@mappings,@issuer,@issued_at=db,request,mappings,issuer,issued_at
    end

    def build
      unless @request.is_a?(Hash) && @issuer.is_a?(Hash) && @mappings.is_a?(Hash) && (@issued_at.is_a?(Time) || @issued_at.is_a?(DateTime))
        raise Invalid,"Falta la configuración de facturación de ensayo."
      end
      sale=@db.one(<<~SQL,@request["id"],@request["sale"],@request["location"])
        SELECT r.id,r.sale,r.location,r.rfc,r.nombre,r.cp,r.regimen,r.uso,s.total
        FROM invoice_requests r JOIN sales s ON s.id=r.sale JOIN shifts t ON t.id=s.shift AND t.location=r.location
        WHERE r.id=? AND r.sale=? AND r.location=?
      SQL
      unless sale && sale["sale"].match?(UUID) && RECEIVER.all?{|key|sale[key]==@request[key]}
        raise Invalid,"La solicitud y los datos del receptor deben corresponder a la venta."
      end
      total=sale.fetch("total")
      raise Invalid,"Sólo se puede facturar una venta con importe positivo." unless total.is_a?(Integer) && total.positive?
      lines=@db.rows(<<~SQL,sale.fetch("sale"))
        SELECT l.book,l.code,l.title,l.price,l.quantity,d.list_price
        FROM sale_lines l LEFT JOIN sale_discounts d ON d.sale=l.sale AND d.book=l.book WHERE l.sale=?
      SQL
      concepts=lines.sort_by{|line|line.fetch("book").b}.map{|line|concept(line)}
      unless !concepts.empty? && concepts.sum{|line|line.fetch(:charged)}==total
        raise Invalid,"Las partidas del ticket no coinciden con su total cobrado."
      end
      form=payment_form(sale.fetch("sale"),total)
      subtotal=cents(concepts.sum{|line|line.fetch(:amount)})
      discount=cents(concepts.sum{|line|line.fetch(:discount)})
      groups=concepts.reject{|line|line[:vat]=="no_objeto"}.group_by{|line|line.fetch(:vat)}.sort.map do |vat,rows|
        [vat,cents(rows.sum{|r|r.fetch(:base)}),cents(rows.sum{|r|r.fetch(:tax)})]
      end
      taxes=groups.sum{|_,_,tax|tax}
      unless subtotal-discount+taxes==total
        raise Invalid,"El redondeo fiscal por impuesto y descuento no reproduce los centavos cobrados."
      end
      attributes={"xmlns:cfdi"=>CFDI,"xmlns:xsi"=>XSI,"xsi:schemaLocation"=>CFDI+" http://www.sat.gob.mx/sitio_internet/cfd/4/cfdv40.xsd",
                  "Version"=>"4.0","Serie"=>"ENSAYO","Folio"=>sale["sale"].delete("-").upcase,"Fecha"=>@issued_at.strftime("%Y-%m-%dT%H:%M:%S"),
                  "FormaPago"=>form,"SubTotal"=>money(subtotal),"Moneda"=>"MXN","Total"=>money(total),"TipoDeComprobante"=>"I",
                  "Exportacion"=>"01","MetodoPago"=>"PUE","LugarExpedicion"=>field(@issuer["cp"],/\A[0-9]{5}\z/,"CP de expedición")}
      attributes["Descuento"]=money(discount) if concepts.any?{|line|line.fetch(:discount)>0}
      Nokogiri::XML::Builder.new(encoding:"UTF-8") do |xml|
        xml["cfdi"].Comprobante(attributes) do
          xml["cfdi"].Emisor("Rfc"=>field(@issuer["rfc"],RFC,"RFC del emisor"),"Nombre"=>literal(@issuer["nombre"],254,"nombre del emisor"),
                            "RegimenFiscal"=>field(@issuer["regimen"],/\A[0-9]{3}\z/,"régimen del emisor"))
          xml["cfdi"].Receptor("Rfc"=>field(sale["rfc"],RFC,"RFC del receptor"),"Nombre"=>literal(sale["nombre"],254,"nombre del receptor"),
                               "DomicilioFiscalReceptor"=>field(sale["cp"],/\A[0-9]{5}\z/,"CP del receptor"),
                               "RegimenFiscalReceptor"=>field(sale["regimen"],/\A[0-9]{3}\z/,"régimen del receptor"),
                               "UsoCFDI"=>field(sale["uso"],/\A[A-Z]{1,2}[0-9]{2}\z/,"uso del CFDI"))
          xml["cfdi"].Conceptos do
            concepts.each do |line|
              xml["cfdi"].Concepto(line.fetch(:attrs)) do
                unless line[:vat]=="no_objeto"
                  xml["cfdi"].Impuestos do
                    xml["cfdi"].Traslados { xml["cfdi"].Traslado(transfer(line[:vat],decimal(line[:base]),decimal(line[:tax]))) }
                  end
                end
              end
            end
          end
          unless groups.empty?
            header=groups.any?{|vat,_,_|vat!="exento"} ? {"TotalImpuestosTrasladados"=>money(taxes)} : {}
            xml["cfdi"].Impuestos(header) do
              xml["cfdi"].Traslados do
                groups.each{|vat,base,tax|xml["cfdi"].Traslado(transfer(vat,money(base),money(tax)))}
              end
            end
          end
        end
      end.doc
    end

    private

    def concept(line)
      sku=literal(line["code"],100,"código del artículo")
      mapping=@mappings[line["book"]]
      raise Invalid,"Falta la clasificación fiscal del artículo #{sku}." unless mapping.is_a?(Hash)
      vat=mapping["iva"]
      raise Invalid,"Revise el IVA configurado para #{sku}." unless TAXES.include?(vat)
      price=line["price"];qty=line["quantity"];list=line["list_price"] || price
      unless [qty,price,list].all?{|n|n.is_a?(Integer) && n.positive?} && list>=price
        raise Invalid,"Revise la cantidad, el descuento y el precio cobrado de #{sku}."
      end
      rate=vat=="16" ? 16 : 0
      # Micros of a peso. Extend the exact tax-inclusive unit price at quantity
      # before rounding to six places; avoid multiplying a rounded unit value.
      net=->(gross_cents){Rational(gross_cents*MICROS_PER_CENT*100,100+rate).round}
      unit=net.call(list)
      amount=net.call(list*qty)
      base=net.call(price*qty)
      tax=Rational(base*rate,100).round
      charged=price*qty
      raise Invalid,"El importe fiscal de #{sku} no coincide con la partida." unless cents(base+tax)==charged
      attrs={"ClaveProdServ"=>field(mapping["clave_prod_serv"],/\A[0-9]{8}\z/,"clave SAT de producto para #{sku}"),
             "NoIdentificacion"=>sku,"Cantidad"=>qty.to_s,"ClaveUnidad"=>field(mapping["clave_unidad"],/\A[A-Z0-9]{2,3}\z/,"clave SAT de unidad para #{sku}"),
             "Descripcion"=>literal(line["title"],1000,"descripción del artículo #{sku}"),"ValorUnitario"=>decimal(unit),
             "Importe"=>decimal(amount),"ObjetoImp"=>vat=="no_objeto" ? "01" : "02"}
      attrs["Unidad"]=literal(mapping["unidad"],20,"unidad de #{sku}") if mapping.key?("unidad")
      discount=amount-base
      attrs["Descuento"]=decimal(discount) if discount.positive?
      {attrs:attrs,vat:vat,charged:charged,amount:amount,discount:discount,base:base,tax:tax}
    end

    def payment_form(sale,total)
      forms=IncomePayments.predominant(@db,sale,total,request_id:@request.fetch("id"))
      raise Invalid,"Dos formas de pago empatan. Se requiere elegir la forma de pago del CFDI." unless forms.size==1
      forms.first || (raise Invalid,"El pago principal con tarjeta no identifica si fue débito o crédito.")
    rescue IncomePayments::Invalid=>e
      raise Invalid,e.message
    end

    def field(value,pattern,label)
      raise Invalid,"Revise #{label}." unless value.is_a?(String) && value.valid_encoding? && pattern.match?(value)
      value
    end

    def literal(value,max,label)
      unless value.is_a?(String) && value.valid_encoding? && value.size.between?(1,max) && !value.strip.empty? &&
             !value.match?(/[|[:cntrl:]\uFFFE\uFFFF]/)
        raise Invalid,"Revise #{label}."
      end
      value
    end

  end
end
