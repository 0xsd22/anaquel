require_relative "../inventory_file_reader"
require "open3"
require "zlib"
require "cgi"

module SupplierFileFixture
  extend self
  # Small stored ZIP, generated in memory for fixture XLSX workbooks.
  def zip(entries)
    bytes="".b; index="".b
    entries.each do |name,body|
      data=body.b;pos=bytes.size;crc=Zlib.crc32(data);len=data.bytesize
      bytes<<[0x04034b50,20,0,0,0,0,crc,len,len,name.bytesize,0].pack("VvvvvvVVVvv")<<name<<data
      index<<[0x02014b50,20,20,0,0,0,0,crc,len,len,name.bytesize,0,0,0,0,0,pos].pack("VvvvvvvVVVvvvvvVV")<<name
    end
    offset=bytes.size
    bytes+index+[0x06054b50,0,0,entries.size,entries.size,index.size,offset,0].pack("VvvvvVVv")
  end

  def xlsx(rows, sheet_name="Recepción", styles:nil)
    ns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    rel="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    xml=rows.map.with_index do |row,i|
      cells=row.map.with_index do |value,j|
        next if value.nil?
        ref=(65+j).chr+(i+1).to_s
        if value.is_a?(Hash)
          formula=value.key?(:formula) ? "<f>"+CGI.escapeHTML(value.fetch(:formula))+"</f>" : ""
          %(<c r="#{ref}" s="#{Integer(value.fetch(:style,0))}">#{formula}<v>#{value.fetch(:number,20)}</v></c>)
        elsif value.is_a?(Integer)
          %(<c r="#{ref}"><v>#{value}</v></c>)
        else
          %(<c r="#{ref}" t="inlineStr"><is><t>#{CGI.escapeHTML(value)}</t></is></c>)
        end
      end.join
      %(<row r="#{i+1}">#{cells}</row>)
    end.join
    entries={"[Content_Types].xml"=>'<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>',
      "xl/workbook.xml"=>%(<workbook xmlns="#{ns}" xmlns:r="#{rel}"><sheets><sheet name="#{CGI.escapeHTML(sheet_name)}" sheetId="1" r:id="rId1"/></sheets></workbook>),
      "xl/_rels/workbook.xml.rels"=>%(<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="#{rel}/worksheet" Target="worksheets/sheet1.xml"/></Relationships>),
      "xl/worksheets/sheet1.xml"=>%(<worksheet xmlns="#{ns}"><sheetData>#{xml}</sheetData></worksheet>)}
    entries["xl/styles.xml"]=styles if styles
    zip(entries)
  end

  def pdfobjects(objects)
    out="%PDF-1.4\n".b;offsets=[0]
    objects.each_with_index{|s,i|offsets<<out.size;out<<(i+1).to_s<<" 0 obj\n"<<s.b<<"\nendobj\n"}
    pos=out.size
    out<<"xref\n0 #{objects.size+1}\n0000000000 65535 f \n"
    offsets.drop(1).each{|o|out<<format("%010d 00000 n \n",o)}
    out<<"trailer\n<< /Size #{objects.size+1} /Root 1 0 R >>\nstartxref\n#{pos}\n%%EOF\n"
  end

  def pdf(rows)
    stream=rows.map.with_index{|row,i|row.map.with_index{|v,j|v && "BT /F1 15 Tf 1 0 0 1 #{[30,150,360,480][j]} #{740-i*36} Tm (#{v}) Tj ET"}.compact.join("\n")}.join("\n")
    pdfobjects(["<< /Type /Catalog /Pages 2 0 R >>","<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
      "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>","<< /Length #{stream.bytesize} >>\nstream\n#{stream}\nendstream"])
  end

  def image_pdf(jpeg,width,height,filter="DCTDecode")
    draw="q 612 0 0 792 0 0 cm /Image0 Do Q"
    pdfobjects(["<< /Type /Catalog /Pages 2 0 R >>","<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /XObject << /Image0 4 0 R >> >> /Contents 5 0 R >>",
      "<< /Type /XObject /Subtype /Image /Width #{width} /Height #{height} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /#{filter} /Length #{jpeg.bytesize} >>\nstream\n".b+jpeg+"\nendstream",
      "<< /Length #{draw.bytesize} >>\nstream\n#{draw}\nendstream"])
  end
  def scanned_pdf(original)
    Dir.mktmpdir("anaquel-scan-ensayo-") do |dir|
      source=File.join(dir,"source.pdf");File.binwrite(source,original)
      image=File.join(dir,"image")
      if RUBY_PLATFORM.include?("darwin")
        draw=<<~'JS'
          ObjC.import("PDFKit");ObjC.import("AppKit");
          function run(a){
            const p=$.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(a[0])).pageAtIndex(0);
            const bitmap=$.NSBitmapImageRep.imageRepWithData(p.thumbnailOfSizeForBox($.NSMakeSize(1224,1584),0).TIFFRepresentation);
            bitmap.representationUsingTypeProperties($.NSBitmapImageFileTypeJPEG,$({})).writeToFileAtomically(a[1],true);
            return [Number(bitmap.pixelsWide),Number(bitmap.pixelsHigh)].join(",");
          }
        JS
        out,status=Open3.capture2("/usr/bin/osascript","-l","JavaScript","-e",draw,source,image)
        raise "No se pudo generar el escaneo sintético" unless status.success?
        image_pdf(File.binread(image),*out.strip.split(",").map(&:to_i))
      else
        ok=system("pdftoppm","-scale-to","1600","-singlefile",source,image)
        raise "No se pudo generar el escaneo sintético" unless ok
        File.open(image+".ppm","rb") do |io|
          raise "Imagen no válida" unless io.gets.strip=="P6"
          width,height=io.gets.split.map(&:to_i)
          raise "Profundidad no admitida" unless io.gets.strip=="255"
          image_pdf(Zlib.deflate(io.read),width,height,"FlateDecode")
        end
      end
    end
  end

end

if $PROGRAM_NAME==__FILE__
  f=SupplierFileFixture
  rows=[["SKU","Descripción","Cant.","Importe"],["E-01","Cuaderno",3,900],["E-02","Plumas",nil,440],["E-03","Libros",{:formula=>"2*10"},22],["Subtotal",nil,nil,1362]]
  result=SupplierFile.extract("archivo.XLSX",f.xlsx(rows))
  raise "Un precio o fórmula se tomó como unidades" unless result.map{|r|r["quantity"]}==[3,nil,nil] && result[1]["advertencias"].any?
  raise "No se conservó la fila física" unless result[1]["origen"].end_with?("fila 3")
  sample=[["SKU","Descripcion","Cantidad","Precio"],["E-01","Cuaderno", "3","900"],["E-02","Plumas",nil,"440"],["Total",nil,nil,"1340"]]
  pdf=f.pdf(sample)
  found=SupplierFile.extract("factura.pdf",pdf)
  raise "Cantidad PDF incorrecta: #{found.map{|r|r.slice('codigo','quantity','advertencias')}}" unless found.map{|r|r["quantity"]}==[3,nil] && found.first["codigo"]=="E-01"
  noqty=SupplierFile.extract("sin-cantidad.xlsx",f.xlsx([["Código","Descripción","Precio"],["X1","Algo",99]]))
  raise "Precio contado como cantidad" if noqty.first["quantity"]
  begin
    SupplierFile.extract("demasiados.xlsx",f.xlsx([["SKU","Cantidad"]]+Array.new(501){["X",1]}));raise "Se truncó el documento"
  rescue SupplierFile::Error=>e
    raise unless e.message.include?("500")
  end
  repeated=SupplierFile.extract("duplicadas.xlsx",f.xlsx([["ISBN-13","Cantidad","Unidades","Precio"],["000004",1,2,440]]))
  raise "Se inventó cantidad o desaparecieron ceros" unless repeated.first["quantity"].nil? && repeated.first["codigo"]=="000004"
  unknown=SupplierFile.extract("sin-encabezado.xlsx",f.xlsx([["000003","Ejemplo",4,80]]))
  raise "Se omitió fila sin encabezados" unless unknown.size==1 && unknown.first["quantity"].nil? && unknown.first["texto"].include?("000003")
  begin
    SupplierFile.extract("texto.pdf",f.xlsx(rows));raise "Aceptó otro formato"
  rescue SupplierFile::Error=>e
    raise unless e.message.include?("extensión")
  end
  if ENV["ANAQUEL_TEST_BIFF"]
    legacy=SupplierFile.extract("factura.xls",File.binread(ENV.fetch("ANAQUEL_TEST_BIFF")))
    raise "Lectura BIFF incorrecta" unless legacy.map{|r|r["quantity"]}==[3,2]
  end
  scan=ENV["ANAQUEL_TEST_SCAN"]
  if scan || ARGV.include?("--ocr")
    scanned=SupplierFile.extract("escaneo.pdf",scan ? File.binread(scan) : f.scanned_pdf(pdf))
    raise "OCR no confirmado o cantidad inventada" unless scanned.map{|r|r["quantity"]}==[3,nil] &&
      scanned.map{|r|r["codigo"]}==%w[E-01 E-02] && scanned.all?{|r|r.fetch("ocr") && r["advertencias"].include?(SupplierFile::OCR_NOTE)}
  end
  if ARGV.first=="--exportar-pdf"
    File.binwrite(ARGV.fetch(1),pdf)
  end
  puts "Excel y PDF nativos verificados: posiciones, cantidades, columnas de precio, fórmulas, renglones ambiguos y límite."
end
