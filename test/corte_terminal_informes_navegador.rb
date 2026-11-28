# Chromium, its profile and the native SQLite database are disposable. All tenders are fictional.
require_relative "tipos_tarjeta_navegador"
require "csv"

class TerminalReportBrowser < CardTypeBrowser
  def initialize(tmp,output)
    super
    @roles={"gerencia"=>@manager,"caja"=>@cash}
    %w[contabilidad almacen otra].each do |role|
      key=SecureRandom.hex(24)
      @roles[role]=key
      @actors[Digest::SHA256.hexdigest(key)]={operator:"Prueba de informe",role:role=="otra" ? "gerencia" : role,
        location:role=="otra" ? "Otra sucursal" : "Sala de ensayo"}
    end
  end
  def shift_menu
    @web.js("if(!document.querySelector('#shiftMenu').open)document.querySelector('#shiftMenu summary').click()")
  end
  def open_shift(amount)
    shift_menu
    @web.type("#cash",amount)
    @web.click("#shiftButton")
    @web.until_js("turno vigente","return !document.querySelector('#checkout').hidden")
    @db.one("SELECT id FROM shifts WHERE closed IS NULL").fetch("id")
  end
  def close_shift(cash,observed=nil,reference=nil,pieces:nil)
    shift_menu
    if pieces
      @web.click("#denominationMode")
      pieces.each { |value,qty| @web.type("#denom-"+value,qty.to_s) }
      assert(@web.js("return document.querySelector('#denominationTotal').textContent.endsWith(arguments[0])","$"+cash),"total físico de las piezas")
    else
      @web.type("#cash",cash)
    end
    assert(@web.js("return !document.querySelector('#terminalCompare').checked"),"terminal opcional sin valor heredado")
    if observed
      @web.click("#terminalCompare")
      @web.type("#terminalTotal",observed)
      @web.type("#terminalReference",reference) if reference
      @web.until_js("comparación visible","return document.querySelector('#terminalVariance').innerText.includes(arguments[0])",observed=="0" ? "$0.00" : "$1.25")
    end
    if reference
      @web.viewport(390,844)
      @web.until_js("arqueo accesible en móvil",<<~'JS')
        const close=document.querySelector('#shiftButton'), rect=close.getBoundingClientRect();
        return document.documentElement.scrollWidth<=innerWidth && rect.width>0 && rect.right<=innerWidth;
      JS
      if (dir=ENV["ANAQUEL_PANEL_CAPTURAS"])
        stat=File.stat(dir)
        raise "Directorio privado de capturas requerido" unless stat.directory? && stat.uid==Process.uid && (stat.mode&0077).zero?
        @web.js("document.getElementById('terminalSection').scrollIntoView({block:'center'})")
        @web.shot(File.join(dir,"cotejo-terminal-movil.png"))
      end
      @web.viewport(1440,1100)
      if dir
        @web.js("document.getElementById('shiftMenu').scrollIntoView({block:'center'})")
        @web.shot(File.join(dir,"cotejo-terminal.png"))
      end
    end
    @web.click("#shiftButton")
    @web.until_js("turno cerrado","return document.querySelector('#turn').textContent.includes('Turno cerrado') && document.querySelector('#checkout').hidden")
  end
  def select_report(role)
    @web.go("about:blank")
    @web.go(@origin+"/gestion?tarea=1#informes")
    @web.type("#credential",@roles.fetch(role)+ENTER)
    @web.until_js("informes autorizados","return !document.querySelector('#desk').hidden")
    @web.click("#reportLibrary [data-report=caja]")
    @web.until_js("tres turnos de ensayo","return document.querySelectorAll('#result [data-source=turno]').length===3")
  end
  def open_detail(id)
    @web.js("Array.from(document.querySelectorAll('#result [data-source=turno]')).find(b=>b.textContent===arguments[0]).click()",id)
    @web.until_js("detalle de turno","return document.querySelector('#reportSource').open && document.querySelector('#sourceContent').textContent.includes('Corte de terminal')")
    @web.js("return Object.fromEntries(Array.from(document.querySelectorAll('#sourceContent dt'),term=>[term.textContent,term.nextElementSibling.textContent]))")
  end
  def get_report(role,resource)
    http=Net::HTTP.new("127.0.0.1",URI(@origin).port,nil)
    http.get("/api/v1/"+resource,{"Authorization"=>"Bearer "+@roles.fetch(role)})
  end
  def export_csv
    @web.js(<<~'JS')
      const click=HTMLAnchorElement.prototype.click,create=URL.createObjectURL;
      let csv;
      URL.createObjectURL=function(blob){csv=blob;return create.call(URL,blob);};
      HTMLAnchorElement.prototype.click=function(){
        window.downloadedCSV=csv.text();URL.createObjectURL=create;HTMLAnchorElement.prototype.click=click;
      };
    JS
    @web.click("#export")
    @web.until_js("exportación del informe","return !!window.downloadedCSV")
    CSV.parse(@web.js("return window.downloadedCSV").sub(/\A\uFEFF/,""),headers:true)
  end
  def exercise
    manager_flow
    @db=Database.new(@dbfile)
    manager=Store.new(@db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
    book=manager.catalog("ENS-001").first.fetch("id")
    manager.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reference"=>"Prueba local","reason"=>"Ensayo de informes","lines"=>[{"book"=>book,"quantity"=>1}]})
    cash_login
    first=open_shift("20")
    scan;@web.click("#modeSplit");@web.type("#card","70");pick(1,"debito");charge("Tarjeta de débito $70.00")
    scan;@web.click("#modeCard");pick(2,"credito");charge("Tarjeta de crédito $120.00")
    @web.click("#refundMenu summary");@web.type("#refundCard","120");@web.type("#refundReason","Devolución sintética"+ENTER)
    @web.until_js("reembolso a crédito","return document.querySelector('#status').textContent.includes('Tarjeta de crédito') && !document.querySelector('#checkout').hidden")
    close_shift("69.50","71.25","ENSAYO-042")
    zero=open_shift("0");close_shift("0","0")
    omitted=open_shift("0");close_shift("0")
    %w[gerencia contabilidad].each do |role|
      select_report(role)
      summaries=@web.js(<<~'JS')
        const rows=[...document.querySelectorAll("#result tbody tr")];
        return Object.fromEntries(rows.map(row=>[row.querySelector("[data-source=turno]").textContent,[...row.cells].map(c=>c.textContent)]));
      JS
      assert(summaries[first].last(3)==["$70.00","$71.25","+$1.25"] && summaries[zero].last(3)==["$0.00","$0.00","$0.00"] && summaries[omitted].last(3)==["$0.00","Sin registrar","—"],"resumen de los tres turnos")
      facts=open_detail(first)
      expected={"Efectivo esperado"=>"$70.00","Efectivo contado"=>"$69.50","Diferencia de efectivo"=>"-$0.50",
        "Neto de tarjeta en Anaquel"=>"$70.00","Total reportado por la terminal"=>"$71.25",
        "Diferencia (terminal menos Anaquel)"=>"+$1.25","Referencia del lote"=>"ENSAYO-042"}
      assert(expected.all?{|label,value|facts[label]==value},"arqueos separados y lectura persistida por "+role)
      detail=@web.js("return document.querySelector('#sourceContent').innerText")
      assert(detail.include?("Tarjetas del turno") && detail.include?("Crédito") && detail.include?("Débito") && detail.include?("Devolución"),"detalle de crédito, débito y devolución")
      @web.click("#sourceClose");z=open_detail(zero)
      assert(z["Total reportado por la terminal"]=="$0.00" && z["Diferencia (terminal menos Anaquel)"]=="$0.00" && z["Referencia del lote"]=="Sin registrar","cero observado")
      @web.click("#sourceClose");old=open_detail(omitted)
      assert(old["Registro de terminal"]=="Sin corte de terminal registrado" && old["Neto de tarjeta en Anaquel"]=="$0.00" && !old.key?("Total reportado por la terminal"),"sin corte distinto de cero")
      @web.click("#sourceClose")
    end
    csv=export_csv
    ref=csv.find{|r|r["turno"]==first}
    assert(ref && ref.values_at("terminal_esperado","terminal_reportado","terminal_diferencia","terminal_referencia")==["7000","7125","125","ENSAYO-042"],"CSV del botón con evidencia exacta en centavos")
    assert(csv.find{|r|r["turno"]==zero}["terminal_reportado"]=="0" && csv.find{|r|r["turno"]==omitted}["terminal_reportado"].nil?,"CSV conserva cero y ausencia")
    assert((csv.headers-%w[turno cajero apertura cierre fondo ventas_efectivo ventas_tarjeta devolucion_efectivo devolucion_tarjeta otros_movimientos esperado contado diferencia terminal_esperado terminal_reportado terminal_diferencia terminal_referencia]).empty?,"exportación comercial sin otros datos personales")
    old=CSV.parse(get_report("gerencia","informes/caja?format=csv").body,headers:true)
    assert(old.size==3 && old.headers.none?{|h|h.start_with?("terminal_")},"CSV previo compatible")
    %w[caja almacen].each do |role|
      ["informes/caja","informes/caja?format=csv&incluir_terminal=1","informes/fuentes/turno?id="+first].each{|path|assert(get_report(role,path).code=="403","informe protegido para "+role)}
    end
    assert(JSON.parse(get_report("otra","informes/caja").body).empty? && get_report("otra","informes/fuentes/turno?id="+first).code=="409","aislamiento entre sucursales")
    puts "Gerencia y contabilidad verificaron tres cierres, dos tickets, una devolución, columnas CSV y permisos."
  ensure
    @db&.close
  end
end
if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  Dir.mktmpdir("anaquel-terminal-informes-"){|tmp|TerminalReportBrowser.new(tmp,tmp).run{|s,_|s.exercise}}
end
