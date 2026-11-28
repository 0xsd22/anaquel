require "json"
require "tmpdir"
require "timeout"
require_relative "inventory_penguin_pdf"

# Decodes a supplier document locally. Product matching and stock writes belong to the caller.
module SupplierFile
  class Error < StandardError; end
  MAX_BYTES = 5 * 1024 * 1024
  MAX_ROWS = 500
  OCR_NOTE="Texto reconocido con OCR. Verifique el producto y las unidades con el original.".freeze
  COLUMNS = {
    "codigo" => %w[codigo clave sku ean ean13 isbn isbn10 isbn13 barcode code] +
      ["clave del producto","clave del articulo","codigo articulo","codigo de articulo","codigo producto","codigo de producto","codigo de barras","clave producto","clave articulo","referencia articulo","item code","product code"],
    "titulo" => %w[titulo descripcion concepto articulo producto title description product item] +
      ["nombre del articulo","descripcion del articulo","descripcion de articulo","descripcion del producto","nombre producto","nombre del producto","titulo del libro","descripcion producto","product description"],
    "quantity" => %w[cantidad cant unidades uds ud und unds pzas pza piezas ejemplares recibidas recibidos qty quantity] +
      ["cant recibida","cant surtida","cantidad recibida","cantidad entregada","cantidad surtida","unidades recibidas","unidades entregadas","unidades surtidas","cantidad de piezas","no de ejemplares","piezas recibidas","qty received"],
    "dinero" => %w[precio precios coste costo subtotal total importe iva descuento pvp punit] +
      ["precio unitario","precio de lista","precio venta","precio compra","costo unitario","importe total","total mxn","unit price","p u"]
  }.freeze
  extend self

  def normalize(value)
    value.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/,"").downcase.gsub(/[^a-z0-9]+/," ").strip
  end

  def role(text)
    key=normalize(text)
    COLUMNS.each{|name,names|return name if names.include?(key) || (name=="codigo" && %w[isbn13 isbn10 ean13].include?(key.delete(" ")))}
    nil
  end

  def extract(filename,bytes)
    extract_document(filename,bytes).fetch("filas")
  end

  def extract_document(filename,bytes)
    ext=File.extname(filename.to_s).downcase.delete_prefix(".")
    raise Error,"Elija un archivo .xlsx, .xls o .pdf." unless %w[xlsx xls pdf].include?(ext)
    raise Error,"El archivo está vacío o supera 5 MiB." unless bytes.is_a?(String) && bytes.bytesize.between?(1,MAX_BYTES)
    signatures={"xls"=>"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1".b,"xlsx"=>"PK\x03\x04".b,"pdf"=>"%PDF-".b}
    raise Error,"El contenido no corresponde a la extensión del archivo." unless bytes.b.start_with?(signatures.fetch(ext))
    payload=Dir.mktmpdir("anaquel-lectura-") do |dir|
      path=File.join(dir,"documento."+ext)
      File.open(path,"wb",0o600){|f|f.write(bytes)}
      command=if ext=="pdf" && RUBY_PLATFORM.include?("darwin")
        ["/usr/bin/osascript","-l","JavaScript",File.join(__dir__,"inventory_pdf_macos.js"),path]
      else
        ["/usr/bin/python3","-I",File.join(__dir__,"inventory_file_reader.py"),ext,path]
      end
      decode(command,dir)
    end
    raise Error,payload.fetch("error") if payload.is_a?(Hash) && payload["error"]
    output=[]
    document={"proveedor"=>nil,"referencia"=>nil,"tipo_referencia"=>nil}
    Timeout.timeout(8) do
      if ext=="pdf"
        document.merge!(read_pdf(payload,output) || {})
      else
        payload.each do |sheet|
          name="Hoja "+sheet.fetch("name")
          if sheet["hidden"]
            append(output,name,nil,nil,nil,["Hoja oculta. Revísela por separado antes de incluir sus partidas."],"")
          else
            interpret(sheet.fetch("rows"),output){|number|name+", fila "+number.to_s}
          end
        end
      end
    end
    raise Error,"No se encontraron filas de productos. Incluya una columna Cantidad y otra de Código o Descripción." if output.empty?
    document.merge("filas"=>output)
  rescue Timeout::Error
    raise Error,"El documento es demasiado complejo. Divídalo en archivos más pequeños."
  end

  def decode(command,dir)
    output=File.join(dir,"salida");errors=File.join(dir,"diagnostico")
    limits={pgroup:true,in:File::NULL,out:output,err:errors,rlimit_fsize:12*1024*1024,rlimit_cpu:40}
    limits[:rlimit_as]=512*1024*1024 if RUBY_PLATFORM.include?("linux")
    pid=Process.spawn(*command,limits)
    status=Timeout.timeout(44){Process.wait2(pid).last}
    unless status.success?
      detail=File.binread(errors,500).force_encoding("UTF-8").scrub.strip
      raise Error,(status.exitstatus==2 && !detail.empty? ? detail : "No se pudo leer el documento dentro de los límites permitidos.")
    end
    raise Error,"El documento contiene demasiado texto." if File.size(output)>6*1024*1024
    JSON.parse(File.binread(output))
  rescue Timeout::Error
    Process.kill("KILL",-pid) rescue nil
    Process.wait(pid) rescue nil
    raise Error,"Se agotó el tiempo de lectura. Divida el documento en archivos más pequeños."
  rescue JSON::ParserError,Errno::ENOENT
    raise Error,"El lector local no pudo procesar el documento. Intente guardarlo como .xlsx."
  end

  def append(output,source,code,title,quantity,notes,text)
    raise Error,"El documento supera 500 renglones. Divídalo antes de importarlo." if output.length>=MAX_ROWS
    output<<{"line"=>output.length+1,"origen"=>source,"codigo"=>code,"titulo"=>title,
      "quantity"=>quantity,"ocr"=>notes.include?(OCR_NOTE),"advertencias"=>notes.uniq,"texto"=>text[0,360]}
  end

  def headers(cells)
    fields=cells.map{|_,text,unsafe|role(text) unless unsafe}
    fields.any?{|f|%w[codigo titulo].include?(f)} && fields.any?{|f|%w[quantity dinero].include?(f)}
  end

  def footer?(texts)
    label=normalize(texts.first)
    label.match?(/\A(?:subtotal|sub total|total|totales|total general|total mxn|total de unidades|importe total|iva|impuesto|descuento)(?:\z|\s+\d)/) ||
      label.match?(/\A(?:pagina|page) \d+(?: (?:de|of) \d+)?\z/)
  end

  def read_row(cells,schema,output,source,extra=[])
    texts=cells.map{|_,t,_|t}.reject(&:empty?)
    if texts.empty?
      append(output,source,nil,nil,nil,extra+["Fila con fórmula o celda no verificable."],"") if cells.any?{|_,_,unsafe|unsafe}
      return
    end
    return if footer?(texts)
    code=title=nil;quantities=[]
    notes=extra.dup
    cells.each do |idx,text,unsafe|
      next if text.empty? && !unsafe
      case schema[idx]
      when "codigo"
        code||=text unless unsafe || text.empty?
      when "titulo"
        title||=text unless unsafe || text.empty?
      when "quantity"
        quantities<<(!unsafe && text.match?(/\A\d{1,6}(?:[.,]0{1,2})?\z/) ? text.to_i : nil)
      end
    end
    qty=quantities.first if schema.values.count("quantity")==1 && quantities.size==1 && quantities.first.to_i.between?(1,9999)
    notes<<"Falta un código o una descripción de producto verificable." unless code || title
    notes<<"Revise la cantidad. Se requiere una sola columna de unidades con un entero de 1 a 9999." unless qty
    if [code,title].compact.any?{|v|v.length>240}
      code=nil if code.to_s.length>240;title=nil if title.to_s.length>240
      notes<<"El identificador o la descripción superan 240 caracteres. Revise el original."
    end
    qty=nil unless code || title
    append(output,source,code,title,qty,notes,texts.join(" | "))
  end

  SHEET_NAMES={"autor"=>"autor","autora"=>"autor","editorial"=>"editorial","distribuidor"=>"distribuidor",
    "distribuidora"=>"distribuidor","materia"=>"materia","moneda"=>"moneda","divisa"=>"moneda"}.freeze
  RETAIL_HEADING=/\A(?:p\.?v\.?p\.?|precio (?:de )?venta al publico)(?=\z|\s|\(|\[)/

  def sheet_columns(cells)
    columns=Hash.new{|h,k|h[k]=[]}
    cells.each do |idx,text,unsafe|
      key=text.downcase.unicode_normalize(:nfd).gsub(/\p{Mn}/,"").strip.gsub(/\s+/," ")
      field=SHEET_NAMES[key]
      currency=nil
      if (prefix=RETAIL_HEADING.match(key))
        field="pvp"
        suffix=prefix.post_match.strip
        if !suffix.empty?
          unit=suffix.match(/\A(?:\((mxn|usd|eur)\)|\[(mxn|usd|eur)\]|(mxn|usd|eur))\z/)
          currency=unit.captures.compact.first.upcase if unit
          unsafe=true unless unit
        end
      end
      columns[field]<<[idx,currency,unsafe] if field
    end
    columns
  end

  def sheet_price(text)
    # Accept a decimal plus optional, explicit currency. A separator followed by
    # three digits can mean thousands or fractional units; never guess.
    match=/\A(?:(MXN|USD|EUR)\s*)?\$?\s*(\d[.,\d]{0,12})(?:\s+(MXN|USD|EUR))?\z/i.match(text)
    return unless match
    number=match[2]
    number=number.delete(",") if number.match?(/\A\d{1,3}(?:,\d{3})+\.\d{1,2}\z/)
    number=number.delete(".") if number.match?(/\A\d{1,3}(?:\.\d{3})+,\d{1,2}\z/)
    amount=/\A(\d{1,7})(?:[.,](\d{1,2}))?\z/.match(number)
    currencies=[match[1],match[3]].compact.map(&:upcase).uniq
    return unless amount && currencies.size<=1
    [amount[1].to_i*100+amount[2].to_s.ljust(2,"0").to_i,currencies.first]
  end

  def sheet_metadata(cells,columns)
    facts={}
    warnings=[]
    values=cells.to_h{|idx,text,unsafe,format_currency|[idx,[text,unsafe,format_currency]]}
    %w[autor editorial distribuidor materia].each do |key|
      cols=columns.fetch(key,[])
      next if cols.empty?
      if cols.one?
        idx,_,bad=cols.first
        value,unsafe=values[idx]
        next unless value && !value.empty?
        if !bad && !unsafe && value.size<=240 && value.match?(/\p{L}/) && !value.match?(/\A[=+@-]|[[:cntrl:]]/)
          facts[key]=value
          next
        end
      end
      warnings<<"Revise la columna de #{key} en el archivo."
    end
    prices=columns.fetch("pvp",[])
    return [facts,warnings] if prices.empty?
    idx,header_currency,bad=prices.first
    raw,unsafe,format_currency=values[idx]
    price=sheet_price(raw) if prices.one? && !bad && raw && (!unsafe || format_currency)
    currencies=[header_currency,format_currency,price && price.last].compact.reject{|v|v=="$"}
    currencies_cols=columns.fetch("moneda",[])
    if currencies_cols.one?
      index,_,bad_header=currencies_cols.first
      value,bad_cell=values[index]
      if bad_header || bad_cell
        price=nil
      elsif value && !value.empty?
        iso={"pesos mexicanos"=>"MXN","mxn"=>"MXN","usd"=>"USD","eur"=>"EUR"}[value.downcase]
        iso ? currencies<<iso : price=nil
      end
    elsif currencies_cols.size>1
      price=nil
    end
    if price && currencies.uniq.size<=1
      facts.merge!("precio_unitario"=>price.first,"tipo_precio"=>"pvp","moneda"=>currencies.first)
    elsif raw || unsafe || prices.size>1
      warnings<<"Revise el PVP y su moneda en el archivo."
    end
    [facts,warnings]
  end

  def interpret(rows,output)
    headings=rows.map do |_,cells|
      schema=cells.to_h{|idx,text,unsafe|[idx,(role(text) unless unsafe)]}
      next unless schema.value?("codigo") || schema.value?("titulo")
      extra=sheet_columns(cells)
      [schema,extra] if schema.value?("quantity") || schema.value?("dinero") || extra.key?("pvp")
    end
    has_header=headings.any?
    schema=extra=nil
    rows.each_with_index do |(number,cells),index|
      if headings[index]
        schema,extra=headings[index]
        next
      end
      next if cells.empty?
      if schema || !has_header
        metadata,notes=extra && !extra.empty? ? sheet_metadata(cells,extra) : [{},[]]
        before=output.size
        read_row(cells,schema || {},output,yield(number),notes)
        output.last.merge!(metadata) if output.size>before
      elsif cells.size>1 && cells.any?{|_,t,_|t.match?(/\d/)} && !footer?(cells.map{|c|c[1]})
        read_row(cells,{},output,yield(number))
      end
    end
  end

  # PDF glyph coordinates identify the columns. Never infer a quantity from the last numeric token.
  def pdf_lines(words)
    lines=[]
    words.sort_by{|x,y,w,h,_,_|[y+h/2.0,x]}.each do |word|
      x,y,w,h,text,_unsafe=word
      next if text.empty? || h<=0 || w<=0
      center=y+h/2.0
      line=lines.last
      if !line || (center-line[:y]).abs > [line[:h],h].min*0.5
        line={y:center,h:h,words:[]};lines<<line
      end
      line[:words]<<word
    end
    lines.map do |line|
      cells=[]
      line[:words].sort_by(&:first).each do |x,_y,w,h,text,flag|
        part={left:x,right:x+w,h:h,text:text,unsafe:flag}
        previous=cells.last
        if previous && x-previous[:right]<h*0.65
          previous[:text]+=" "+text;previous[:right]=[previous[:right],x+w].max;previous[:unsafe]||=flag;previous[:parts]<<part
        else
          cells<<part.merge(parts:[part])
        end
      end
      cells
    end
  end

  def pdf_headings(cells)
    # Some printers separate adjacent column headings with a single space. Only split a
    # run if every word belongs to a documented column name; preserve unknown headings.
    cells.flat_map do |cell|
      parts=cell[:parts]
      next [cell] if parts.size<2 || role(cell[:text])
      groups=[];i=0
      while i<parts.length
        length=[5,parts.size-i].min.downto(1).find{|n|role(parts[i,n].map{|p|p[:text]}.join(" "))}
        break unless length
        chunk=parts[i,length];groups<<chunk.first.merge(right:chunk.last[:right],text:chunk.map{|p|p[:text]}.join(" "),unsafe:chunk.any?{|p|p[:unsafe]})
        i+=length
      end
      i==parts.size && groups.size>1 ? groups : [cell]
    end
  end

  def read_pdf(pages,output)
    raise Error,"El PDF supera 25 páginas." if pages.size>25
    raise Error,"El PDF tiene demasiado texto." if pages.sum{|page|page.fetch("words").size}>40000
    if pages.empty? || pages.all?{|p|p["mode"]=="unread" && p["words"].empty?}
      raise Error,"No se pudo reconocer texto en este PDF escaneado. Use una copia más nítida, aplique OCR o exporte a Excel."
    end
    verified=PenguinPDF.extract(pages,output)
    return verified if verified
    pages.each_with_index do |page,i|
      origin="Página "+(i+1).to_s
      if page["mode"]=="unread"
        append(output,origin,nil,nil,nil,[page["reason"] || "No se pudo verificar el texto de esta página. Revise el original o aplique OCR."],page["words"].map{|w|w[4]}.join(" "))
        next
      end
      notes=page["mode"]=="ocr" ? [OCR_NOTE] : []
      lines=pdf_lines(page.fetch("words"))
      heading_rows=lines.map do |cells|
        candidate=pdf_headings(cells)
        candidate if headers(candidate.map.with_index{|c,j|[j,c[:text],c[:unsafe]]})
      end
      own_header=heading_rows.any?
      anchors=nil
      lines.each_with_index do |cells,j|
        indexed=cells.map.with_index{|c,k|[k,c[:text],c[:unsafe]]}
        if heading_rows[j]
          anchors=heading_rows[j];next
        end
        next if !anchors && own_header && (cells.size==1 || cells.none?{|c|c[:text].match?(/\A\d+\z/)})
        if anchors
          schema=anchors.map.with_index{|c,k|[k,role(c[:text])]}.to_h
          mapped=cells.flat_map{|c|c[:parts]}.map do |c|
            midpoint=(c[:left]+c[:right])/2
            col=(0...anchors.size-1).find{|k|midpoint<(anchors[k][:right]+anchors[k+1][:left])/2} || anchors.size-1
            a=anchors[col];margin=[c[:h],a[:h]].min*0.9
            uncertain=schema[col]=="quantity" && (midpoint<a[:left]-margin || midpoint>a[:right]+margin)
            [col,c[:text],c[:unsafe] || uncertain || a[:unsafe]]
          end
          grouped=mapped.group_by(&:first).map{|col,parts|[col,parts.map{|p|p[1]}.join(" "),parts.any?{|p|p[2]}]}
          read_row(grouped,schema,output,origin+", línea "+(j+1).to_s,notes)
        else
          read_row(indexed,{},output,origin+", línea "+(j+1).to_s,notes)
        end
      end
    end
    nil
  end
end
