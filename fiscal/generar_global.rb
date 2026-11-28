require_relative "importes_xml"
require_relative "firma_ensayo"
require "date"

module Fiscal
  class GlobalGenerator
    include ImportesXML
    class Invalid < StandardError; end
    VAT=%w[16 0 exento no_objeto].freeze
    UUID=/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/
    CFDI=SandboxSigner::CFDI.fetch("c")

    def initialize(issuer:,issued_at:)
      raise Invalid,"Revise el emisor de ensayo." unless issuer==SandboxSigner::ISSUER && (issued_at.is_a?(Time) || issued_at.is_a?(DateTime))
      @issuer,@issued_at=issuer,issued_at
    end

    def build(id:,day:,forma_pago:,tickets:)
      begin
        date=Date.iso8601(day.to_s)
      rescue ArgumentError
        raise Invalid,"La fecha de la factura global es inválida."
      end
      raise Invalid,"Revise el folio, la fecha y la forma de pago." unless id.is_a?(String) && id.match?(UUID) &&
        date.iso8601==day.to_s && date<=@issued_at.to_date && %w[01 04 28].include?(forma_pago)
      raise Invalid,"Seleccione de 1 a 200 tickets distintos." unless tickets.is_a?(Array) && tickets.size.between?(1,200)
      rows=tickets.map{|ticket|concept(ticket)}.sort_by{|row|row.fetch(:id)}
      raise Invalid,"Hay tickets repetidos en la factura." unless rows.map{|row|row[:id]}.uniq.size==rows.size
      subtotal=cents(rows.sum{|row|row[:amount]})
      discount=cents(rows.sum{|row|row[:discount]})
      by_vat=rows.flat_map{|row|row[:taxes]}.group_by(&:first).sort.map do |vat,parts|
        [vat,cents(parts.sum{|part|part[1]}),cents(parts.sum{|part|part[2]})]
      end
      total=rows.sum{|row|row[:charged]}
      tax=by_vat.sum{|part|part[2]}
      raise Invalid,"El redondeo fiscal no coincide con los centavos cobrados." unless subtotal-discount+tax==total
      attrs={"xmlns:cfdi"=>CFDI,"xmlns:xsi"=>"http://www.w3.org/2001/XMLSchema-instance",
        "xsi:schemaLocation"=>CFDI+" http://www.sat.gob.mx/sitio_internet/cfd/4/cfdv40.xsd","Version"=>"4.0",
        "Serie"=>"ENSAYOGLOBAL","Folio"=>id.delete("-").upcase,"Fecha"=>@issued_at.strftime("%Y-%m-%dT%H:%M:%S"),
        "FormaPago"=>forma_pago,"SubTotal"=>money(subtotal),"Moneda"=>"MXN","Total"=>money(total),
        "TipoDeComprobante"=>"I","Exportacion"=>"01","MetodoPago"=>"PUE","LugarExpedicion"=>@issuer.fetch("cp")}
      attrs["Descuento"]=money(discount) if rows.any?{|r|r[:discount].positive?}
      Nokogiri::XML::Builder.new(encoding:"UTF-8") do |xml|
        xml["cfdi"].Comprobante(attrs) do
          xml["cfdi"].InformacionGlobal("Periodicidad"=>"01","Meses"=>date.strftime("%m"),"Año"=>date.year.to_s)
          xml["cfdi"].Emisor("Rfc"=>@issuer.fetch("rfc"),"Nombre"=>@issuer.fetch("nombre"),"RegimenFiscal"=>@issuer.fetch("regimen"))
          xml["cfdi"].Receptor("Rfc"=>"XAXX010101000","Nombre"=>"PUBLICO EN GENERAL","DomicilioFiscalReceptor"=>@issuer.fetch("cp"),
            "RegimenFiscalReceptor"=>"616","UsoCFDI"=>"S01")
          xml["cfdi"].Conceptos do
            rows.each do |row|
              xml["cfdi"].Concepto(row[:attrs]){write_transfers(xml,row[:taxes],{},false)}
            end
          end
          header=by_vat.any?{|vat,_,_|vat!="exento"} ? {"TotalImpuestosTrasladados"=>money(tax)} : {}
          write_transfers(xml,by_vat,header,true)
        end
      end.doc
    end

    private

    def concept(ticket)
      unless ticket.is_a?(Hash) && ticket[:id].is_a?(String) && ticket[:id].match?(UUID) &&
          ticket[:total_centavos].is_a?(Integer) && ticket[:total_centavos].positive? && ticket[:lines].is_a?(Array) && !ticket[:lines].empty?
        raise Invalid,"Revise el folio, el total y las partidas del ticket."
      end
      groups=Hash.new{|h,vat|h[vat]=[0,0]}
      charged=0
      ticket[:lines].each do |line|
        raise Invalid,"Revise la partida fiscal." unless line.is_a?(Hash)
        net=line[:total_centavos]; list=line.fetch(:lista_centavos,net); vat=line[:iva]
        unless VAT.include?(vat) && net.is_a?(Integer) && net.positive? && list.is_a?(Integer) && list>=net
          raise Invalid,"Revise el precio y la clasificación fiscal de las partidas."
        end
        charged+=net
        groups[vat][0]+=net
        groups[vat][1]+=list
      end
      raise Invalid,"El total del ticket difiere de sus partidas." unless charged==ticket[:total_centavos]
      amount=base=0
      taxes=[]
      groups.sort.each do |vat,(gross,list)|
        rate=vat=="16" ? 16 : 0
        before_tax=->(n){Rational(n*MICROS_PER_CENT*100,100+rate).round}
        net=before_tax.call(gross)
        amount+=before_tax.call(list)
        base+=net
        taxes<<[vat,net,gross*MICROS_PER_CENT-net] unless vat=="no_objeto"
      end
      attrs={"ClaveProdServ"=>"01010101","NoIdentificacion"=>ticket[:id],"Cantidad"=>"1","ClaveUnidad"=>"ACT",
        "Descripcion"=>"Venta","ValorUnitario"=>decimal(amount),"Importe"=>decimal(amount),"ObjetoImp"=>taxes.empty? ? "01" : "02"}
      discount=amount-base
      attrs["Descuento"]=decimal(discount) if discount.positive?
      {id:ticket[:id],charged:charged,attrs:attrs,amount:amount,discount:discount,taxes:taxes}
    end

    def write_transfers(xml,parts,attrs,header)
      return if parts.empty?
      formatter=header ? :money : :decimal
      xml["cfdi"].Impuestos(attrs) do
        xml["cfdi"].Traslados do
          parts.each{|vat,base,tax|xml["cfdi"].Traslado(transfer(vat,send(formatter,base),send(formatter,tax)))}
        end
      end
    end
  end
end
