module Fiscal
  module ImportesXML
    MICROS_PER_CENT=10_000
    private

    def transfer(vat,base,amount)
      attrs={"Base"=>base,"Impuesto"=>"002","TipoFactor"=>vat=="exento" ? "Exento" : "Tasa"}
      return attrs if vat=="exento"
      attrs.merge("TasaOCuota"=>vat=="16" ? "0.160000" : "0.000000","Importe"=>amount)
    end

    def cents(micros)
      (micros+MICROS_PER_CENT/2)/MICROS_PER_CENT
    end

    def money(cents)
      format("%d.%02d",cents/100,cents%100)
    end

    def decimal(micros)
      format("%d.%06d",micros/1_000_000,micros%1_000_000).sub(/(\.\d{2,}?)0+\z/,'\1')
    end
  end
end
