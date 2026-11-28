# macOS: ruby test/etiquetas_pdf.rb [private directory for the two PDFs]
require_relative "../bin/ensayo_navegador"
require_relative "../store"
require "fiddle/import"

# Render the actual Chromium PDF at 600 dpi through Apple's PDF renderer.
module PDFPixels
  extend Fiddle::Importer
  dlload "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
         "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
  extern "void* CFDataCreate(void*, void*, long)"
  extern "void CFRelease(void*)"
  extern "void* CGDataProviderCreateWithCFData(void*)"
  extern "void CGDataProviderRelease(void*)"
  extern "void* CGPDFDocumentCreateWithProvider(void*)"
  extern "size_t CGPDFDocumentGetNumberOfPages(void*)"
  extern "void* CGPDFDocumentGetPage(void*, size_t)"
  extern "void CGPDFDocumentRelease(void*)"
  extern "void* CGColorSpaceCreateDeviceGray()"
  extern "void CGColorSpaceRelease(void*)"
  extern "void* CGBitmapContextCreate(void*,size_t,size_t,size_t,size_t,void*,unsigned int)"
  extern "void CGContextScaleCTM(void*,double,double)"
  extern "void CGContextDrawPDFPage(void*,void*)"
  extern "void CGContextRelease(void*)"

  def self.render(pdf)
    each_page(pdf,1){|pixels,width,height| return [pixels,width,height]}
  end

  def self.each_page(pdf,expected)
    boxes=pdf.scan(%r{/MediaBox\s*\[0\s+0\s+([\d.]+)\s+([\d.]+)\]}).uniq
    raise "El lote debe tener un solo tamaño de página" unless boxes.size==1
    w,h=boxes.first.map(&:to_f)
    raise "Tamaño de etiqueta incorrecto" unless (w*25.4/72-62).abs<0.5 && (h*25.4/72-54).abs<0.5
    scale=600.0/72
    width,height=[w,h].map{|x|(x*scale).ceil}
    data=CFDataCreate(nil,pdf,pdf.bytesize)
    provider=CGDataProviderCreateWithCFData(data)
    doc=CGPDFDocumentCreateWithProvider(provider)
    raise "El número de páginas difiere de las etiquetas esperadas" if doc.null? || CGPDFDocumentGetNumberOfPages(doc)!=expected
    space=CGColorSpaceCreateDeviceGray()
    (1..expected).each do |number|
      pixels="\xff".b*(width*height)
      ctx=CGBitmapContextCreate(pixels,width,height,8,width,space,0)
      raise "No se pudo crear el raster" if ctx.null?
      begin
        CGContextScaleCTM(ctx,scale,scale)
        CGContextDrawPDFPage(ctx,CGPDFDocumentGetPage(doc,number))
      ensure
        CGContextRelease(ctx)
      end
      yield pixels,width,height
    end
  ensure
    CGColorSpaceRelease(space) if space && !space.null?
    CGPDFDocumentRelease(doc) if doc && !doc.null?
    CGDataProviderRelease(provider) if provider && !provider.null?
    CFRelease(data) if data && !data.null?
  end

  def self.verify(pdf,bits,before,after,min_height_mm)
    pixels,width,height=render(pdf)
    # Both reference labels use four 300-dpi printer dots per module.
    x=8
    runs=[]
    bits.scan(/1+/){runs<<[Regexp.last_match.begin(0),Regexp.last_match[0].size]}
    matching=0
    (0...height).step(4) do |y|
      bars=[]
      pixels.byteslice(y*width,width).scan(/[\x00-\x7f]+/n){bars<<[Regexp.last_match.begin(0),Regexp.last_match[0].size]}
      next unless bars.size==runs.size
      start=bars[0][0]
      next unless start>=before*x-2 && width-start-bits.size*x>=after*x-2
      correct=runs.zip(bars).all?{|(i,n),(pos,len)| (pos-start-i*x).abs<=2 && (len-n*x).abs<=2}
      matching+=1 if correct
    end
    raise "Las barras, altura o zonas libres no coinciden con el vector de referencia" unless matching*4*25.4/600>=min_height_mm
  end
end

module LabelPopup
  def with_popup(known)
    target=Timeout.timeout(8) do
      loop do
        pages=command("Target.getTargets").fetch("targetInfos").select{|t|t["type"]=="page"}
        found=pages.find{|t|!known.include?(t["targetId"])}
        break found.fetch("targetId") if found
        sleep 0.05
      end
    end
    previous=@session
    @session=command("Target.attachToTarget",{targetId:target,flatten:true}).fetch("sessionId")
    yield
  ensure
    @session=previous if previous
    command("Target.closeTarget",{targetId:target}) if target
  end
end

class LabelRehearsal < BrowserRehearsal
  # Known reference encoding of 9780000000002, independent from the app's lookup tables.
  EAN="101"+"0111011"+"0001001"+"0100111"+"0001101"+"0100111"+"0001101"+"01010"+("1110010"*5)+"1101100"+"101"
  # Code 128 B: Start B, A=33, B=34, checksum 102, stop.
  CODE_B=%w[211214 111323 131123 411131 2331112].map{|s|s.chars.each_with_index.map{|n,i|(i.even? ? "1" : "0")*n.to_i}.join}.join

  def labels
    raise "Configure chrome-headless-shell con protocolo CDP" unless @web.is_a?(PipeDriver)
    @web.extend(LabelPopup)
    db=Database.new(@dbfile)
    owner=Store.new(db,{"role"=>"gerencia","operator"=>"Ensayo etiquetas","location"=>"Sala de ensayo"})
    examples=[
      ["ISBN-01","Libro ficticio ISBN","978-0-000-00000-2","9780000000002",EAN,11,7,22.5,"isbn.pdf"],
      ["AB","Libro ficticio interno","9780000000003","AB",CODE_B,10,10,15.5,"codigo-interno.pdf"]
    ]
    ids=examples.map{|code,title,isbn,*_|owner.write("catalogo/alta",SecureRandom.uuid,{"code"=>code,"title"=>title,"author"=>"Autora ficticia","isbn"=>isbn,"price"=>2400}).fetch("id")}
    @web.go(@origin+"/gestion?tarea=1#inventario")
    @web.type("#credential",@manager+ENTER)
    @web.until_js("inicio inventario","return document.querySelector('#items tbody button')!==null")
    examples.each_with_index do |(code,title,_isbn,expected,bits,before,after,minheight,filename),i|
      if i.zero?
        @web.type("#lookup",code+ENTER)
        @web.until_js("resultado único","return document.querySelectorAll('#items tbody tr').length===1 && document.querySelector('#items tbody button')?.textContent===arguments[0]",title)
        @web.click("#items tbody button")
        label_button="#printLabel"
      else
        @web.emulate("Page.navigate",{url:@origin+"/app/inventario?q="+code})
        screen=@web.until_js("acceso o catálogo","return document.querySelector('.mi-book') ? 'inventario' : document.querySelector('#signin:not([hidden])') ? 'acceso' : false")
        @web.type("#key",@manager+ENTER) if screen=="acceso"
        @web.until_js("libro en la mesa nueva","return document.querySelector('.mi-book')?.textContent===arguments[0]",title)
        @web.click(".mi-book")
        @web.until_js("etiqueta desde la ficha","return location.pathname==='/app/producto' && !!document.querySelector('.mp-current [data-inv=label]')")
        label_button='[data-inv="label"]'
      end
      owner.write("catalogo/precios",SecureRandom.uuid,{"book"=>ids[i],"previous"=>2400,"price"=>2595,"reason"=>"Cambio de ensayo"})
      known=@web.command("Target.getTargets").fetch("targetInfos").map{|t|t["targetId"]}
      @web.click(label_button)
      @web.with_popup(known) do
        @web.until_js("etiqueta lista","return document.querySelector('.readable')?.textContent===arguments[0] && document.fonts.status==='loaded'",expected)
        assert(@web.js("return document.querySelector('#label h2').textContent===arguments[0] && document.querySelector('#label strong').textContent==='$25.95 MXN'",title),"título y precio vigente")
        @web.js("window.print=()=>{window.__labelPrinted=true}")
        owner.write("catalogo/precios",SecureRandom.uuid,{"book"=>ids[i],"previous"=>2595,"price"=>2675,"reason"=>"Cambio antes de confirmar"})
        @web.type(".controls button",ENTER,clear:false)
        @web.until_js("nuevo precio antes de imprimir","return document.querySelector('#label strong').textContent==='$26.75 MXN' && !window.__labelPrinted")
        @web.type(".controls button",ENTER,clear:false)
        @web.until_js("impresión desde teclado","return window.__labelPrinted===true")
        pdf=Base64.strict_decode64(@web.command("Page.printToPDF",{preferCSSPageSize:true,displayHeaderFooter:false,printBackground:false}).fetch("data"))
        PDFPixels.verify(pdf,bits,before,after,minheight)
        File.open(File.join(@output,filename),"wb",0600){|f|f.write(pdf)}
      end
      assert(owner.catalog(expected).any?{|b|b["id"]==ids[i]},"código impreso localizable en caja")
    end
    assert(@web.js("return ['ÁC','A'.repeat(70)].every(code=>!stockLabels.symbol({code}).bits && stockLabels.symbol({code}).reason.includes('en texto'))"),"alternativa explícita para códigos incompatibles")
    assert(BookISBN.ean13("0-306-40615-2")=="9780306406157" && BookISBN.ean13("0-306-40615-1").nil?,"ISBN-10 y control inválido")
    puts "Dos PDF de 62 × 54 mm verificados a 600 dpi: EAN-13 y Code 128 B."
  ensure
    db.close if db
  end
end

if $PROGRAM_NAME==__FILE__
  abort "Uso: ruby test/etiquetas_pdf.rb [directorio privado]" if ARGV.size>1
  File.umask(0077)
  Dir.mktmpdir("anaquel-prueba-etiquetas-") do |tmp|
    output=tmp
    if ARGV.first
      parent=File.expand_path(ARGV.first)
      FileUtils.mkdir_p(parent,mode:0700)
      stat=File.stat(parent)
      abort "Indique un directorio privado propio" unless stat.uid==Process.uid && (stat.mode&0077).zero?
      output=Dir.mktmpdir("anaquel-etiquetas-",parent)
    end
    LabelRehearsal.new(tmp,output).run{|suite,_|suite.labels}
    puts output if ARGV.first
  end
end
