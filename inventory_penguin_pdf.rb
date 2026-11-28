# PRH invoices print the unit price on a separate detail line and three amounts on
# the item line. Identify the columns by their printed headings, never by money alone.
require_relative "isbn"

module SupplierFile
  module PenguinPDF
    extend self
    HEADINGS={"cant"=>:qty,"cantidad"=>:qty,"cveprodsa"=>:sat,"cveprodsat"=>:sat,
      "cveproducto"=>:code,"isbn"=>:code,"cveprodcliente"=>:customer_code,"titulo"=>:title,
      "impbruto"=>:gross,"importebruto"=>:gross,"descuento"=>:discount,"impneto"=>:net,"importeneto"=>:net}.freeze
    REQUIRED=[:qty,:code,:title,:gross,:discount,:net].freeze
    CURRENCIES=%w[MXN USD EUR CAD GBP].freeze

    def text_key(value)
      SupplierFile.normalize(value).delete(" ")
    end

    def headings(cells)
      return unless cells.any?{|c|c[:text].match?(/\bt[ií]tulo\b/i)}
      parts=cells.flat_map{|c|c[:parts]}
      found={};i=0
      while i<parts.size
        matched=[3,parts.size-i].min.downto(1).find do |n|
          HEADINGS.key?(text_key(parts[i,n].map{|p|p[:text]}.join(" ")))
        end
        unless matched
          i+=1;next
        end
        group=parts[i,matched]
        role=HEADINGS.fetch(text_key(group.map{|p|p[:text]}.join(" ")))
        return if found.key?(role) || group.any?{|p|p[:unsafe]}
        found[role]=[group.first[:left],group.last[:right]]
        i+=matched
      end
      found if REQUIRED.all?{|role| found.key?(role)} && found.keys.select{|r|REQUIRED.include?(r)}==REQUIRED
    end

    def amount(text)
      match=/\A\$?((?:\d{1,3}(?:,\d{3})+|\d{1,12}))\.(\d{2})\z/.match(text)
      return unless match
      match[1].delete(",").to_i*100+match[2].to_i
    end

    def centered(part,left,right)
      middle=(part[:left]+part[:right])/2.0
      middle>=left && middle<right
    end

    def band(parts,a,key)
      idx=a.keys.index(key);pos=a.values[idx]
      left=idx.zero? ? -Float::INFINITY : (a.values[idx-1][1]+pos[0])/2.0
      right=idx==a.size-1 ? Float::INFINITY : (pos[1]+a.values[idx+1][0])/2.0
      parts.select{|p|centered(p,left,right)}
    end

    def verified_text(parts)
      parts.map{|p|p[:text]}.join(" ") unless parts.empty? || parts.any?{|p|p[:unsafe]}
    end

    def item(cells,a)
      parts=cells.flat_map{|c|c[:parts]}
      qty_parts=band(parts,a,:qty); code_parts=band(parts,a,:code)
      q=verified_text(qty_parts).to_s
      code=verified_text(code_parts).to_s
      money=%i[gross discount net].map{|k|amount(verified_text(band(parts,a,k)).to_s)}
      # A damaged row remains visible when its other independent columns identify it.
      printed_barcode=code_parts.any?{|p|p[:text].match?(/\A97[89]\d{9,12}\z/)}
      return unless printed_barcode || (q.match?(/\A\d{1,5}\z/) && (money.compact.size>=2 || !code.empty?)) ||
                    (money.compact.size==3 && (!qty_parts.empty? || !code_parts.empty?))
      qty=q.to_i if q.match?(/\A\d{1,4}\z/) && q.to_i.positive?
      code=nil unless code.match?(/\A[[:alnum:]][[:alnum:]_\/.\-]{1,79}\z/)
      previous=a.values.fetch(a.keys.index(:title)-1)
      title_parts=parts.select{|p|p[:left]>=previous.last && p[:right]<a.fetch(:gross).first}
      title=verified_text(title_parts)
      notes=[]
      notes<<"Revise la cantidad impresa." unless qty
      notes<<"Revise la clave del producto impresa." unless code
      notes<<"Verifique el dígito de control del ISBN impreso." if code && code.match?(/\A97[89]\d{10}\z/) && !BookISBN.ean13(code)
      notes<<"Revise el título impreso." unless title
      notes<<"Revise los importes bruto, descuento y neto impresos." if money.any?(&:nil?)
      notes<<"El bruto menos el descuento no coincide con el neto impreso." if money.none?(&:nil?) && money[0]-money[1]!=money[2]
      {code:code,title:title,qty:qty,money:money,notes:notes}
    end

    def unit_price(cells)
      parts=cells.flat_map{|c|c[:parts]}
      i=parts.index{|p|%w[punit preciounitario].include?(text_key(p[:text]))}
      return unless i && parts[i+1] && !parts[i][:unsafe] && !parts[i+1][:unsafe]
      return if parts[i+1][:left]-parts[i][:right] > parts[i][:h]*2
      amount(parts[i+1][:text])
    end

    def heading_value(lines,label,re)
      values=[]
      lines.each_with_index do |cells,i|
        header=cells.find{|c|text_key(c[:text])==label && !c[:unsafe]}
        next unless header && lines[i+1]
        aligned=lines[i+1].select{|c|centered(c,header[:left]-header[:h],header[:right]+header[:h]) && !c[:unsafe] && c[:text].match?(re)}
        values<<aligned.first[:text] if aligned.one?
      end
      values.uniq
    end

    def extract(pages,output)
      layouts=pages.map{|p|SupplierFile.pdf_lines(p.fetch("words"))}
      heads=layouts.map{|lines|lines.map{|cells|headings(cells)}}
      return unless heads.any?{|h|h.any?}
      sources=layouts.flatten(1)
      brand=sources.any?{|cells|text_key(cells.reject{|c|c[:unsafe]}.map{|c|c[:text]}.join(" ")).include?("penguinrandomhouse")}
      return unless brand || sources.any?{|cells|unit_price(cells)}
      currencies=sources.flat_map do |cells|
        parts=cells.flat_map{|c|c[:parts]}
        idx=parts.index{|p|text_key(p[:text])=="moneda"}
        idx ? parts.drop(idx+1).select{|p|CURRENCIES.include?(p[:text]) && !p[:unsafe]}.map{|p|p[:text]} : []
      end.uniq
      currency=currencies.first if currencies.one?
      refs=layouts.flat_map{|lines|heading_value(lines,"entregasap",/\A\d{3,30}\z/)}.uniq
      units=layouts.flat_map{|lines|heading_value(lines,"totalunidades",/\A\d{1,8}\z/)}.uniq
      document={"proveedor"=>brand ? "Penguin Random House" : nil,"referencia"=>refs.one? ? refs.first : nil,
                "tipo_referencia"=>refs.one? ? "Entrega SAP" : nil}
      previous=nil
      layouts.each_with_index do |lines,p|
        page=pages.fetch(p)
        origin="Página #{p+1}"
        if page["mode"]=="unread"
          SupplierFile.append(output,origin,nil,nil,nil,[page["reason"] || "Página sin texto verificable."],"")
          next
        end
        anchor=heads[p].any? ? nil : previous
        before=output.size
        lines.each_with_index do |cells,i|
          if heads[p][i]
            anchor=previous=heads[p][i];next
          end
          next unless anchor
          parts=cells.flat_map{|c|c[:parts]}
          if parts.any?{|c|text_key(c[:text])=="subtotal" && c[:left]>=anchor[:gross][0]-c[:h]*2}
            anchor=nil;next
          end
          row=item(cells,anchor)
          next unless row
          # PUnit belongs only to the immediate auxiliary row underneath the article.
          unit=unit_price(lines[i+1] || [])
          notes=row[:notes]
          notes<<SupplierFile::OCR_NOTE if page["mode"]=="ocr"
          notes<<"Falta un precio unitario impreso verificable." unless unit
          notes<<"Confirme la moneda de los importes impresos." unless currency
          gross,discount,net=row[:money]
          notes<<"Cantidad por precio unitario difiere del bruto impreso." if unit && row[:qty] && gross && row[:qty]*unit!=gross
          SupplierFile.append(output,origin+", línea #{i+1}",row[:code],row[:title],row[:qty],notes,[row[:code],row[:title]].compact.join(" "))
          output.last.merge!("precio_unitario"=>unit,"tipo_precio"=>unit ? "unitario" : nil,"moneda"=>currency,
                             "importe_bruto"=>gross,"descuento"=>discount,"importe_linea"=>net)
        end
        if before==output.size && (heads[p].any? || !sources_footers?(lines))
          SupplierFile.append(output,origin,nil,nil,nil,["Página sin partidas verificables. Contrástela con el original."],"")
        end
      end
      if units.size>1 || (units.one? && output.sum{|r|r["quantity"].to_i}!=units.first.to_i)
        SupplierFile.append(output,"Documento",nil,nil,nil,["Las cantidades extraídas no concilian con el total de unidades impreso."],"")
      end
      document
    end

    def sources_footers?(lines)
      lines.any?{|cells|cells.any?{|c|%w[subtotal sellodigital sellodigitaldelsat].include?(text_key(c[:text]))}}
    end
  end
end
