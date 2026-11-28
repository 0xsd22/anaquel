require_relative "../bin/ensayo_navegador"
require_relative "../store"

class ReorderWorkspaceBrowser < BrowserRehearsal
  def review
    db=Database.new(@dbfile)
    db.rows("INSERT INTO books VALUES ('reorden',NULL,'RE-1','Ensayo de reposición','Autor',100,NULL)")
    db.rows("INSERT INTO stock VALUES ('reorden','Sala de ensayo',1)")
    today=Date.today.iso8601
    db.rows("INSERT INTO demand_history VALUES ('reorden','Sala de ensayo',?,30)",today)
    @web.go(@origin+"/app/inventario?vista=reposicion")
    @web.type("#key",@manager+ENTER)
    @web.until_js("demanda de catorce días","return document.querySelector('[data-add]')?.textContent==='Añadir 13'")
    @web.click("[data-add]")
    db.rows("UPDATE demand_history SET units=15 WHERE book='reorden' AND day=?",today)
    @web.click(".rs-save")
    @web.until_js("cambio de demanda antes de aprobar","return document.querySelector('[data-qty]')?.value==='6' && !document.querySelector('.rs-save').disabled")
    assert(db.one("SELECT count(*) n FROM purchase_drafts").fetch("n")==0,"sin borrador mientras se revisa la sugerencia")
    @web.type("[data-qty]","5")
    @web.click(".rs-save")
    @web.until_js("borrador abierto en Pedidos y entregas","return location.pathname==='/app/pedidos-proveedor' && new URL(location.href).searchParams.get('vista')==='borradores' && new URL(location.href).searchParams.has('borrador')")
    drafts=db.rows("SELECT * FROM purchase_drafts")
    assert(drafts.size==1,"un borrador de compra")
    line=JSON.parse(drafts.first.fetch("lines")).first
    assert(line["quantity"]==5 && line.dig("reposicion","sugerida")==6 && line.dig("reposicion","venta_neta_30d")==15,"decisión y datos de demanda conservados")
    filtered_review(db,today)
    puts "Reposición filtrada, selección persistida entre áreas y páginas, ficha de producto y saldo negativo verificados."
    puts "Reposición calculada, cambio de demanda, cantidad elegida y borrador único en Pedidos y entregas verificados."
  ensure
    db&.close
  end
  def area(slug)
    @web.js("const s=document.querySelector('.rs-facets [data-book-filter=area]');s.value=arguments[0];s.dispatchEvent(new Event('change'));",slug)
  end
  def facet(key,text)
    @web.type(".rs-facets [data-book-filter="+key+"]",text)
    @web.until_js("opción de "+key,"const o=[...document.querySelectorAll('.rs-facets [role=option]')].find(n=>n.getClientRects().length && n.textContent===arguments[0]);if(!o)return false;o.click();return true",text)
    @web.until_js("filtro de "+key,"return document.querySelector('[data-remove-book-filter='+arguments[0]+']')?.textContent.includes(arguments[1])",key,text)
  end
  def filtered_review(db,today)
    52.times do |n|
      key="rs-%03d"%n;code="RS-%03d"%n
      book=n<51
      db.rows("INSERT INTO books VALUES(?,NULL,?,?,?,200,NULL)",key,code,book ? "Lecturas de ensayo "+n.to_s : "Cuaderno físico de ensayo","Autora local")
      db.rows("INSERT INTO stock VALUES(?,'Sala de ensayo',?)",key,book ? 0 : -6)
      db.rows("INSERT INTO demand_history VALUES(?,'Sala de ensayo',?,30)",key,today)
      db.rows("INSERT INTO book_business_source VALUES(?,?,?,'Prueba')",key,book ? "libreria" : "papeleria",book ? "Novela" : "Cuadernos")
      db.rows("INSERT INTO book_distributors VALUES(?,'DIST','Distribuciones del Sur')",key)
      db.rows("INSERT INTO book_categories VALUES(?,'TEMA','Ficción local')",key)
    end
    @web.go(@origin+"/app/inventario?vista=reposicion&area=libreria")
    @web.until_js("área de Librería y primera página completa","return document.querySelector('.rs-facets [data-book-filter=area]')?.value==='libreria' && document.querySelectorAll('.rs-row').length===50")
    @web.click(".rs-books [data-add='0']");@web.type(".rs-lines [data-qty='rs-000']","3")
    @web.click(".rs-next")
    @web.until_js("página dos y cantidad retenida","return document.querySelectorAll('.rs-row').length===1 && document.querySelector('.rs-books')?.textContent.includes('RS-050') && document.querySelector('[data-qty=rs-000]').value==='3'")
    area("papeleria")
    @web.until_js("saldo negativo visible y sin pedido ficticio por la diferencia","return document.querySelector('.rs-negative')?.textContent.includes('0 unidades') && document.querySelector('.rs-books [data-add]')?.textContent==='Añadir 14' && !new URL(location.href).searchParams.has('offset_reposicion')")
    @web.click(".rs-books [data-add]");@web.click(".rs-books h3 a")
    @web.until_js("ficha individual de la sugerencia","return location.pathname==='/app/producto' && new URL(location.href).searchParams.get('id')==='rs-051'")
    @web.js("history.back();return true")
    @web.until_js("regreso conserva el borrador individual","return document.querySelectorAll('.rs-lines [data-qty]').length===2 && document.querySelector('[data-qty=rs-000]').value==='3'")
    @web.viewport(390,844);area("libreria")
    facet("distribuidor","Distribuciones del Sur");facet("categoria","Ficción local");facet("subcategoria","Novela");facet("autor","Autora local")
    @web.type(".rs-facets [data-book-filter=titulo]","Lecturas de ensayo 50"+ENTER)
    @web.until_js("título filtrado","return document.querySelectorAll('.rs-row').length===1 && document.querySelector('.rs-books').textContent.includes('RS-050')")
    @web.click(".rs-exact summary");@web.type("#rs-product-query","RS-050"+ENTER)
    @web.until_js("producto exacto del catálogo","return !!document.querySelector('[data-pick=rs-050]')")
    @web.click("[data-pick=rs-050]")
    @web.until_js("artículo seleccionado por id y filtros combinados","return new URL(location.href).searchParams.get('articulo')==='rs-050' && document.querySelector('.rs-scope button')?.textContent.includes('RS-050') && document.querySelectorAll('.rs-row').length===1 && document.documentElement.scrollWidth<=innerWidth")
    @web.go(@web.js("return location.href"))
    @web.until_js("filtros y cantidades persisten al recargar","return document.querySelectorAll('.rs-row').length===1 && document.querySelector('.rs-books').textContent.includes('RS-050') && document.querySelector('.rs-facets [data-book-filter=distribuidor]').value==='Distribuciones del Sur' && document.querySelectorAll('.rs-lines [data-qty]').length===2")
    @web.click(".rs-save")
    @web.until_js("borrador de productos de dos áreas","return location.pathname==='/app/pedidos-proveedor' && new URL(location.href).searchParams.get('vista')==='borradores' && new URL(location.href).searchParams.has('borrador')")
    id=@web.js("return new URL(location.href).searchParams.get('borrador')")
    asked=JSON.parse(db.one("SELECT lines FROM purchase_drafts WHERE id=?",id).fetch("lines")).to_h { |l| [l.fetch("book"),l.fetch("quantity")] }
    assert(asked=={"rs-000"=>3,"rs-051"=>14},"se conservan cantidades de otras páginas y áreas, sin añadir el producto consultado")
  end

end
if $PROGRAM_NAME==__FILE__
  Dir.mktmpdir("anaquel-reposicion-"){|tmp|ReorderWorkspaceBrowser.new(tmp,tmp).run{|suite,_|suite.review}}
end
