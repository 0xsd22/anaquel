# Run inside the disposable PostgreSQL web rehearsal after the synthetic supplier receipt.
require "json"
require "base64"
require "net/http"
require "open3"
require "securerandom"
require "tempfile"

http=Net::HTTP.new("127.0.0.1",8080,nil)
headers={"Authorization"=>"Bearer "+ENV.fetch("TEST_TOKEN"),"Content-Type"=>"application/json"}
def post(http,headers,path,body,key)
  response=http.post("/api/v1/"+path,JSON.generate(body),headers.merge("Idempotency-Key"=>key))
  raise "Fallo en #{path} (#{response.code})" unless response.code=="200"
  JSON.parse(response.body)
end

download=http.get("/descargas/anaquel")
raise "CLI descargada incorrecta" unless download.code=="200" && download.body.b==File.binread("/app/bin/anaquel") &&
  download["content-disposition"].include?('filename="anaquel"')
Tempfile.create(["anaquel-",".rb"]) do |cli|
  cli.binmode
  cli.write(download.body)
  cli.flush
  invoke=lambda do |secret,expected,*args|
    env={"ANAQUEL_API_KEY"=>secret,"ANAQUEL_API_URL"=>"http://127.0.0.1:8080/api/v1"}
    out,err,status=Open3.capture3(env,RbConfig.ruby,cli.path,*args)
    raise "La CLI expuso la clave" if [out,err].any?{|text|text.include?(secret)}
    raise "Resultado incorrecto en #{args.first}: #{status.exitstatus}" unless status.exitstatus==expected
    JSON.parse(expected.zero? ? out : err)
  end
  issued=[]
  begin
    %w[lectura lectura_escritura].each do |scope|
      payload={"nombre"=>"Ensayo CLI "+scope,"alcance"=>scope}
      nonce=SecureRandom.uuid
      record=post(http,headers,"cuenta/claves",payload,nonce)
      issued<<record
      replay=post(http,headers,"cuenta/claves",payload,nonce)
      raise "Se repitió el secreto" unless replay["id"]==record["id"] && !replay.key?("clave")
      secret=record.fetch("clave")
      identity=invoke.call(secret,0,"whoami")
      raise "Identidad delegada incorrecta" unless identity.values_at("role","location","agente","alcance")==["gerencia","Prueba local",true,scope]
      routes=invoke.call(secret,0,"discover","--mine").fetch("operaciones")
      raise "Descubrimiento de rutas de titular" if routes.any?{|r|r.fetch("ruta").start_with?("/cuenta/claves")}
      drafts=routes.select{|r|r.fetch("ruta")=="/compras/borradores"}.map{|r|r.fetch("metodo")}
      raise "Descubrimiento distinto del alcance" unless drafts.sort==(scope=="lectura" ? ["GET"] : ["GET","POST"])
      definition=invoke.call(secret,0,"discover","/compras/borradores","--schemas")
      raise "Falta el esquema de las partidas" unless definition.fetch("components").fetch("schemas").key?("CantidadLibro")
      found=invoke.call(secret,0,"search","000074")
      book=found.find{|r|r.fetch("code")=="000074"}.fetch("id")
      item=invoke.call(secret,0,"product",book)
      raise "Producto incorrecto" unless item.fetch("id")==book
      raise "El agente administró claves" unless invoke.call(secret,3,"get","/cuenta/claves")["http"]==403
      proof=invoke.call(secret,0,"get","/inventario/recepciones/referencia","--param","proveedor=Proveedor ficticio","--param","referencia=REC-ENSAYO").fetch("recepcion_existente")
      raise "Referencia incorrecta en la CLI descargada" unless proof.fetch("unidades")==3
      receipt_path="/proveedores/pedidos/"+proof.fetch("importacion")+"/recepciones/"+proof.fetch("documento")
      selected=invoke.call(secret,0,"list",receipt_path,"--all").fetch("resultado")
      raise "Partidas de otra remisión" unless selected.values_at("documento","total_articulos","unidades_recibidas")==[proof.fetch("documento"),1,3] &&
        selected.fetch("filas").first.fetch("recepciones").all?{|line|line.fetch("documento")==proof.fetch("documento")}
      history=invoke.call(secret,0,"list",receipt_path+"/devoluciones","--all","--param","ordenar=unidades","--param","direccion=desc").fetch("resultado")
      raise "Desglose de devoluciones incorrecto" unless history.fetch("filas").sum{|r|r.fetch("unidades")}==selected.fetch("unidades_devueltas")

      Tempfile.create(["proveedor-",".xlsx"]) do |sheet|
        sheet.binmode;sheet.write(Base64.strict_decode64(ENV.fetch("TEST_WORKBOOK")));sheet.flush
        if scope=="lectura"
          raise "Carga con clave de lectura" unless invoke.call(secret,3,"receipt-preview",sheet.path)["http"]==403
        else
          existing=invoke.call(secret,0,"receipt-preview",sheet.path)
          raise "La segunda carga creó otro documento" unless existing.values_at("id","documento","estado")==[proof.fetch("importacion"),proof.fetch("documento"),"registrado"]
        end
      end
      args=["purchase-draft","--line",book+"=2","--key",SecureRandom.uuid]
      if scope=="lectura"
        raise "Escritura con lectura" unless invoke.call(secret,3,*args)["http"]==403
      else
        draft=invoke.call(secret,0,*args)
        repeated=invoke.call(secret,0,*args)
        raise "Borrador repetido" unless draft.fetch("id")==repeated.fetch("id")
        rows=invoke.call(secret,0,"get","/compras/borradores")
        raise "El personal no puede consultar el borrador de su agente" unless rows.count{|r|r["id"]==draft["id"]}==1
      end
    end
  ensure
    issued.each do |record|
      post(http,headers,"cuenta/claves/"+record.fetch("id")+"/revocar",{},SecureRandom.uuid)
      raise "Revocación ineficaz" unless invoke.call(record.fetch("clave"),3,"whoami")["http"]==401
    end
  end
end
puts "CLI descargable y claves PostgreSQL: dos alcances, búsqueda y ficha, un borrador al reintentar, administración y revocación verificadas."
