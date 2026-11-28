require_relative "../bin/ensayo_navegador"
require_relative "../store"

class InventoryWorkspaceBrowser < BrowserRehearsal
  def verify
    db=Database.new(@dbfile)
    begin
      manager=Store.new(db,{"operator"=>"Gerencia ficticia","role"=>"gerencia","location"=>"Sala de ensayo"})
      %w[Atlas Bosque Abanico].zip([1,2,0],[16,12,3]).each do |title,q,sales|
        book=manager.write("catalogo/alta",SecureRandom.uuid,{"title"=>title,"author"=>"De ensayo","code"=>"INV-"+title,"price"=>2000}).fetch("id")
        if q>0
          manager.write("inventario/documentos",SecureRandom.uuid,{"kind"=>"recepcion","reason"=>"Ensayo","reference"=>title,"lines"=>[{"book"=>book,"quantity"=>q}]})
        end
        db.rows("INSERT INTO demand_history VALUES (?, 'Sala de ensayo',?,?)",book,Date.today.iso8601,sales)
      end
      @web.go(@origin+"/gestion?tarea=1#inventario")
      @web.type("#credential",@manager+ENTER)
      @web.until_js("inventario de tres artículos","return document.querySelector('#invArticles').textContent==='3' && document.querySelector('#invSingle').textContent==='1'")
      @web.until_js("inicio con existencias y todo el catálogo", "return Array.from(document.querySelectorAll('#items tbody .book-link'),b=>b.textContent).join(',')==='Atlas,Bosque,Abanico'")
      @web.js("const s=document.querySelector('#stockSort');s.value='titulo';s.dispatchEvent(new Event('change'))")
      @web.until_js("orden alfabético", "return document.querySelector('#items tbody .book-link')?.textContent==='Abanico'")
      @web.type("#lookup","INV-Abanico"+ENTER)
      @web.until_js("localizar artículo en cero","return document.querySelectorAll('#items tbody tr').length===1 && document.querySelector('#items tbody tr').cells[2].textContent==='0'")
      @web.viewport(390,844)
      assert(@web.js(<<~'JS'),"controles accesibles en móvil")
        const card=document.querySelector('#stock .inventory-search-card').getBoundingClientRect();
        return ['lookup','stockBalance','stockSort'].every(id=>{
          const rect=document.getElementById(id).getBoundingClientRect();
          return rect.width>=44 && rect.height>=38 && rect.left>=card.left && rect.right<=innerWidth;
        });
      JS
      @web.viewport(1280,900)
      @web.click('#inventoryOverview [data-stock-filter="ultimo"]')
      @web.until_js("filtrar por último ejemplar","return document.querySelectorAll('#items tbody tr').length===1 && document.querySelector('#items tbody').textContent.includes('Atlas')")
      @web.click("#invViewRestock")
      @web.until_js("sugerencias de reposición","return document.querySelectorAll('#invRestockList article').length===3")
      @web.click('#invRestockList button[aria-label="Añadir Atlas"]')
      @web.click('#invRestockList button[aria-label="Añadir Bosque"]')
      @web.click('#invRestockList button[aria-label="Añadir Abanico"]')
      @web.click('#invDraftLines button[aria-label="Quitar Abanico del borrador"]')
      @web.type('#invDraftLines input[aria-label="Cantidad solicitada para Atlas"]',"5")
      @web.js(<<~'JS')
        const original=window.fetch.bind(window);
        window.fetch=async(path,options)=>{
          const r=await original(path,options);
          if(path.endsWith('/compras/borradores') && options?.method==='POST' && r.ok){
            window.fetch=original;throw new TypeError('Respuesta de ensayo perdida');
          }
          return r;
        };
      JS
      @web.click("#invCreateDraft")
      @web.until_js("pérdida de respuesta recuperable","return !document.querySelector('#pending').hidden && !document.querySelector('#gestionRetry').disabled")
      @web.click("#gestionRetry")
      @web.until_js("revisión exacta desde reposición","const u=new URL(location.href),d=document.querySelector('.sp-workspace .mo-dialog'); return u.pathname==='/app/pedidos-proveedor' && u.searchParams.has('borrador') && d?.innerText.includes('Atlas') && d.innerText.includes('Bosque')")
      drafts=manager.purchase_drafts(0);assert(drafts.length==1,"un borrador pese al reintento")
      draft=drafts.first;assert(@web.js("return new URL(location.href).searchParams.get('borrador')")==draft["id"],"folio persistido")
      assert(draft["items"].sort_by { |l| l["title"] }.map { |l| [l["title"],l["quantity"],l.dig("reposicion","sugerida")] }==[["Atlas",5,7],["Bosque",4,4]],"dos solicitudes con su recomendación de origen")
      assert(db.one("SELECT COUNT(*) AS n FROM purchase_orders")["n"]==0,"ningún pedido emitido")
    ensure
      db.close
    end
  end
end

if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-inventario-workspace-") do |tmp|
    InventoryWorkspaceBrowser.new(tmp,tmp).run do |suite,version|
      suite.verify
      puts "Existencias, reposición, edición, reintento y revisión del borrador verificados en #{version}."
    end
  end
end
