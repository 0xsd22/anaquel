require_relative "../inventory_file_reader"
require_relative "inventory_file_reader"
require "rubygems/package"
require "open3"
require "stringio"

module SupplierLayoutCheck
  extend self
  FIELDS=%w[codigo titulo quantity precio_unitario tipo_precio moneda importe_bruto descuento importe_linea ocr advertencias].freeze

  def check(ok,msg)
    raise "Comprobación PDF: "+msg unless ok
  end

  def words(y,cols)
    cols.map{|x,text|[x,y,text.size*3.8,6.0,text,false]}
  end

  def header(y)
    words(y,[[26,"Cant"],[55,"Cve.Prod.SAT"],[114,"Cve.Producto"],[174,"Cve.Prod.Cliente"],
      [302,"Título"],[428,"Imp.Bruto"],[488,"Descuento"],[556,"Imp.Neto"]])
  end

  def line(y,code,title,qty,gross,discount,net)
    words(y,[[29,qty],[57,"55101500"],[115,code],[251,title],[440,gross],[495,discount],[565,net]])
  end

  def page(first:,ocr:false)
    data=words(3,[[24,"Penguin"],[51,"Random"],[79,"House"]])
    data+=words(15,[[110,"Pedido SAP"],[211,"Entrega SAP"],[450,"Total unidades"]])
    data+=words(25,[[114,"901111"],[214,"000454"],[472,"3"]])
    data+=header(36)
    data+=words(44,[[24,"Importe con letra: ejemplo"]]) # Footer and table overlap vertically.
    data+=first ? line(55,"9780306406157","Título uno","2","200.00","40.00","160.00") :
                  line(55,"SKU-002","Título dos","1","200.00","20.00","180.00")
    data+=words(65,[[79,"PUnit:"],[104,first ? "100.00" : "200.00"],[280,"Base:"],[305,"150.00"],[360,"Impuesto:"]])
    data+=words(80,[[340,"Moneda"],[392,"MXN"],[535,"Subtotal"],[569,"400.00"]])
    {"mode"=>ocr ? "ocr" : "text","words"=>data}
  end

  def pdf
    pages=[page(first:true),page(first:false)]
    objects=["<< /Type /Catalog /Pages 2 0 R >>","<< /Type /Pages /Kids [4 0 R 6 0 R] /Count 2 >>",
      "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    pages.each_with_index do |pg,i|
      stream=pg.fetch("words").map do |x,y,_,_,word,_|
        ascii=word.tr("íó","io")
        "BT /F1 6 Tf #{x} #{780-y} Td (#{ascii}) Tj ET"
      end.join("\n")
      objects<<"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents #{5+i*2} 0 R >>"
      objects<<"<< /Length #{stream.bytesize} >>\nstream\n#{stream}\nendstream"
    end
    SupplierFileFixture.pdfobjects(objects)
  end

  def synthetic
    raw=[page(first:true),page(first:false,ocr:true)]
    rows=[]
    meta=SupplierFile.read_pdf(raw,rows)
    check(meta=={"proveedor"=>"Penguin Random House","referencia"=>"000454","tipo_referencia"=>"Entrega SAP"},"metadatos de entrega")
    check(rows.size==2 && rows.map{|r|r["quantity"]}==[2,1],"encabezados repetidos, notas y total de tres unidades")
    check(rows.first.values_at("codigo","titulo","precio_unitario","tipo_precio","moneda","importe_bruto","descuento","importe_linea")==
          ["9780306406157","Título uno",10000,"unitario","MXN",20000,4000,16000],"columnas impresas verificadas")
    check(rows.first["advertencias"].empty? && rows[1]["ocr"] && rows[1]["advertencias"].include?(SupplierFile::OCR_NOTE),"revisión de OCR")
    # A misprinted discount and missing PUnit flag only the affected fields; tax/base is never a unit price.
    changed=page(first:true)
    changed["words"].reject!{|w|w[4]=="PUnit:"}
    changed["words"].find{|w|w[4]=="40.00"}[4]="15.00"
    changed["words"].find{|w|w[4]=="MXN"}[4]="?"
    damaged=[]
    SupplierFile.read_pdf([changed],damaged)
    check(damaged[0]["quantity"]==2 && damaged[0]["precio_unitario"].nil? && damaged[0]["moneda"].nil?,"sin precio ni moneda inferidos")
    check(damaged[0]["advertencias"].size>=3 && damaged.last["advertencias"].any?{|s|s.include?("unidades impreso")},"importes y unidades discrepantes requieren revisión")
    xlsx=SupplierFileFixture.xlsx([["SKU","Cantidad"],["001",2]])
    document=SupplierFile.extract_document("ensayo.xlsx",xlsx)
    check(document.values_at("proveedor","referencia","tipo_referencia")==[nil,nil,nil] && document.fetch("filas")==SupplierFile.extract("ensayo.xlsx",xlsx),"API anterior y formato genérico")
    puts "PDF sintético: dos páginas, columna de precio unitario, descuento, pie solapado, OCR y discrepancias verificados."
  end

  # Compare the same document in both real application runtimes. The Linux container has
  # no network or host mounts, keeps temporary data in RAM and emits only counts/differences.
  def compare_linux(file)
    input=File.binread(file)
    doc=SupplierFile.extract_document("entrega.pdf",input)
    raise "El ensayo requiere una entrega PRH reconocida" unless doc.fetch("proveedor")=="Penguin Random House"
    expected=doc.merge("filas"=>doc.fetch("filas").map{|r|r.slice(*FIELDS)})
    root=File.expand_path("..",__dir__)
    buffer=StringIO.new("".b)
    Gem::Package::TarWriter.new(buffer) do |tar|
      files=%w[inventory_file_reader.rb inventory_file_reader.py inventory_penguin_pdf.rb isbn.rb].to_h{|n|[n,File.binread(File.join(root,n))]}
      files["entrega.pdf"]=input
      files["esperado.json"]=JSON.generate(expected)
      files["check.rb"]=<<~'CHECK'
        require_relative "inventory_file_reader"
        expected=JSON.parse(File.binread("esperado.json"))
        actual=SupplierFile.extract_document("entrega.pdf",File.binread("entrega.pdf"))
        ref=expected.fetch("filas");rows=actual.fetch("filas")
        metadata=(actual.reject{|k,_|k=="filas"}==expected.reject{|k,_|k=="filas"})
        fields=ref.flat_map(&:keys).uniq
        differences=fields.to_h{|k|[k,ref.each_index.count{|i|!rows[i] || ref[i][k]!=rows[i][k]}]}
        puts JSON.generate(paginas_motor:"Poppler",filas:rows.size,unidades:rows.sum{|r|r["quantity"].to_i},
          bruto_centavos:rows.sum{|r|r["importe_bruto"].to_i},descuento_centavos:rows.sum{|r|r["descuento"].to_i},
          neto_centavos:rows.sum{|r|r["importe_linea"].to_i},metadatos_iguales:metadata,diferencias_por_campo:differences)
        exit 2 unless ref.size==rows.size && metadata && differences.values.all?(&:zero?)
      CHECK
      files.each{|name,data|tar.add_file_simple(name,0600,data.bytesize){|f|f.write(data)}}
    end
    cli=File.expand_path("~/anaquel-tools/docker/docker/docker")
    socket="unix://"+File.expand_path("~/anaquel-vm/c10-sql/sock/docker.sock")
    args=[cli,"--host",socket,"run","--rm","--pull=never","--network","none","--read-only","--tmpfs","/tmp:rw,nosuid,nodev,size=96m",
          "-i","--entrypoint","/bin/sh","anaquel-ensayo:salud-servicios","-ec","cd /tmp; tar -xf -; ruby check.rb"]
    out,_err,status=Open3.capture3(*args,stdin_data:buffer.string,binmode:true)
    puts JSON.generate(JSON.parse(out)) unless out.strip.empty?
    check(status.success?,"el contenedor local no confirmó la coincidencia (salida #{status.exitstatus})")
  end
end

if __FILE__==$PROGRAM_NAME
  if ARGV.empty?
    SupplierLayoutCheck.synthetic
  elsif ARGV.size==2 && ARGV.first=="--comparar-linux"
    SupplierLayoutCheck.compare_linux(ARGV.last)
  else
    abort "Uso: ruby test/penguin_pdf.rb [--comparar-linux ARCHIVO.pdf]"
  end
end
