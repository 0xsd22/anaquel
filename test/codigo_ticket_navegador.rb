# Local scanner simulation. Apple's Vision reads a raster of each sale PDF, independently of the app encoder.
require_relative "comprobante_cierre_pdf"

module ReceiptCodeReader
  extend self

  def decode(pdf_bytes,dpi:300)
    raise ArgumentError,"Resolución incorrecta" unless dpi.is_a?(Integer) && dpi.between?(150,600)
    Dir.mktmpdir("anaquel-lectura-ticket-") do |dir|
      file=File.join(dir,"ticket.pdf")
      File.open(file,"wb",0600){|f|f.write(pdf_bytes)}
      script=<<~'JS'
        ObjC.import("PDFKit");ObjC.import("AppKit");ObjC.import("Vision");
        function run(args){
          const doc=$.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(args[0]));
          if(Number(doc.pageCount)!==1)throw Error("Se esperaba un ticket de una página");
          const page=doc.pageAtIndex(0),box=page.boundsForBox(0),scale=Number(args[1])/72;
          if(Math.abs(box.size.width*25.4/72-80)>0.5)throw Error("Se esperaba papel de 80 mm");
          const image=page.thumbnailOfSizeForBox($.NSMakeSize(Math.round(box.size.width*scale),Math.round(box.size.height*scale)),0);
          const detector=$.VNDetectBarcodesRequest.alloc.init;
          detector.symbologies=$.NSArray.arrayWithObject($.VNBarcodeSymbologyCode128);
          const reader=$.VNImageRequestHandler.alloc.initWithDataOptions(image.TIFFRepresentation,$({}));
          if(!reader.performRequestsError($.NSArray.arrayWithObject(detector),Ref()))throw Error("Error del lector local de barras");
          const results=detector.results,values=[];
          for(let i=0;i<results.count;i++)values.push(ObjC.unwrap(results.objectAtIndex(i).payloadStringValue));
          return JSON.stringify(values);
        }
      JS
      out,err,rc=Open3.capture3("/usr/bin/osascript","-l","JavaScript","-e",script,file,dpi.to_s)
      raise "No se pudo leer el raster del ticket: "+err[0,220] unless rc.success?
      values=JSON.parse(out)
      raise "El ticket impreso debe contener un único Code 128 de 40 dígitos" unless values.size==1 && values.first.is_a?(String) && values.first.match?(/\A[0-9]{40}\z/)
      values.first
    end
  end
end

class SaleBarcodeBrowser < ClosingSlipPrint
  def ledger(book,refunded:false)
    row=@db.one(<<~SQL,book)
      SELECT (SELECT count(*) FROM sales) AS ventas,(SELECT count(*) FROM payments) AS cobros,
        (SELECT count(*) FROM movements WHERE source_kind='venta') AS salidas,
        (SELECT count(*) FROM refunds) AS devoluciones,(SELECT count(*) FROM refund_payments) AS reembolsos,
        (SELECT count(*) FROM movements WHERE source_kind='devolucion_cliente') AS entradas,quantity AS existencia
        FROM stock WHERE book=?
    SQL
    count=refunded ? 1 : 0
    assert(row.values_at("ventas","cobros","salidas","devoluciones","reembolsos","entradas","existencia")==[1,1,1,count,count,count,1+count],
      "cada operación económica y física se registra exactamente una vez")
  end

  def decode_ticket(filename,sale)
    text=rendered_pdf("ticket","print","sale",filename)
    assert(text.include?(sale) && text.include?("Total $120.00"),"folio e importe impresos")
    bytes=File.binread(File.join(@output,filename))
    digits=ReceiptCodeReader.decode(bytes)
    expected=Integer(sale.delete("-"),16).to_s.rjust(40,"0")
    assert(digits==expected,"el código impreso contiene los 128 bits del folio")
    digits
  end

  def exercise
    @db=Database.new(@dbfile)
    manager=Store.new(@db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
    book=manager.write("catalogo/alta",SecureRandom.uuid,{"code"=>"ENS-001","title"=>"Libro de lectura de prueba","author"=>"","price"=>12000}).fetch("id")
    manager.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reference"=>"ENS-BARRAS","reason"=>"Ensayo","lines"=>[{"book"=>book,"quantity"=>2}]})
    @web.go(@origin+"/app/caja")
    @web.type("#token",@cash+ENTER)
    @web.until_js("sesión de caja","return !document.querySelector('#workspace').hidden")
    @web.type("#cash","20"+ENTER)
    @web.until_js("turno abierto","return !document.querySelector('#checkout').hidden")
    scan
    @web.type("#tendered","120")
    @web.click("#charge")
    @web.until_js("ticket confirmado","return !document.querySelector('#ticket').hidden && document.querySelector('#itemCount').textContent==='0 ejemplares'")
    sale=@db.one("SELECT id FROM sales").fetch("id")
    digits=decode_ticket("venta.pdf",sale)
    ledger(book)

    # Observe the real lookup responses so the still-visible receipt cannot make a lookup appear successful.
    @web.js(<<~'JS')
      window.lecturasTicket=[];
      const real=window.fetch.bind(window);
      window.fetch=async function(...args){
        const response=await real(...args),u=new URL(args[0],location.href);
        if(response.ok && (u.pathname.startsWith('/api/v1/ventas/') || u.pathname==='/api/v1/devoluciones/disponibilidad')){
          const data=await response.clone().json();
          window.lecturasTicket.push([u.pathname,u.searchParams.get('venta'),data.id||data.venta]);
        }
        return response;
      };
    JS
    @web.click("#registerTools summary");@web.click("#findTicket summary")
    @web.type("#folio",digits+ENTER)
    @web.until_js("lectura exacta de ticket para reimpresión",<<~'JS',sale)
      const id=arguments[0];
      return window.lecturasTicket.some(x=>x[0]==='/api/v1/ventas/'+id && x[2]===id) &&
        !document.querySelector('#findTicket').open && document.querySelector('#ticket').dataset.preview==='true';
    JS
    assert(decode_ticket("reimpresion.pdf",sale)==digits,"original y reimpresión producen la misma lectura")
    ledger(book)

    @web.click("#refundMenu summary")
    # Opening the refund panel may automatically load the last sale; require a new GET after the scan.
    @web.until_js("pantalla de devoluciones","return !document.querySelector('#refund').hidden")
    @web.js("window.lecturasTicket.length=0")
    @web.type("#refundFolio",digits+ENTER)
    @web.until_js("lectura de la venta original para devolución",<<~'JS',sale,book)
      const [id,book]=arguments;
      return window.lecturasTicket.some(x=>x[0]==='/api/v1/devoluciones/disponibilidad' && x[1]===id && x[2]===id) &&
        !document.querySelector('#refund').hidden && document.querySelector('#refundBook').value===book &&
        document.querySelector('#refundPreview').textContent.includes('$120.00');
    JS
    @web.type("#refundReason","Devolución de prueba con ticket impreso")
    ledger(book)
    @web.click("#submitRefund")
    @web.until_js("confirmación de devolución","return !document.querySelector('#refundMenu').open && document.querySelector('#status').dataset.level==='success'")
    ledger(book,refunded:true)
    record=@db.one("SELECT r.sale,r.book,r.quantity,r.amount,p.method,p.amount AS pagado FROM refunds r JOIN refund_payments p ON p.refund=r.id")
    assert(record.values_at("sale","book","quantity","amount","method","pagado")==[sale,book,1,12000,"efectivo",12000],
      "devolución confirmada vinculada únicamente al ticket leído")
  ensure
    @db&.close
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  Dir.mktmpdir("anaquel-barras-ticket-") do |tmp|
    SaleBarcodeBrowser.new(tmp,tmp).run do |suite,_|
      suite.exercise
      puts "Dos PDF de 80 mm leídos como Code 128; una venta, un pago y una salida. Devolución registrada sólo al confirmar."
    end
  end
end
