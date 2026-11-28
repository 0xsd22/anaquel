require "tmpdir"
require_relative "../app"

module ArchivedReturnFixture
  def self.seed(db,location)
    db.rows("CREATE TABLE pilot_opening(singleton boolean,snapshot text,center_code text)")
    db.rows("CREATE TABLE pilot_hist_publicacion(singleton boolean,snapshot text,location text,controles text)")
    db.rows("CREATE TABLE pilot_hist_documentos(dia text,tipo text,folio text,albaran text PRIMARY KEY,importe text,comercial text)")
    db.rows("CREATE TABLE pilot_hist_partidas(albaran text,linea text,articulo text,titulo text,cantidad text,precio text,descuento text,importe text,PRIMARY KEY(albaran,linea))")
    db.rows("CREATE TABLE pilot_hist_cobros(albaran text,asiento text,partida text,forma text,vinculo text,importe text)")
    controls=%w[documentos partidas cobros].to_h{|t|[t,{"sha256"=>Digest::SHA256.hexdigest(t)}]}
    controls["detalle_conciliado"]={"ventas"=>{"diferencias"=>0},"pagos"=>{"diferencias"=>0}}
    db.rows("INSERT INTO pilot_opening VALUES(TRUE,?,'10')","a"*64)
    db.rows("INSERT INTO pilot_hist_publicacion VALUES(TRUE,?,?,?)","a"*64,location,JSON.generate(controls))
    [["501","89.0000","CN"],["502","30.0000","CN"],["503","5.0000","AT"]].each do |id,money,type|
      db.rows("INSERT INTO pilot_hist_documentos VALUES('2025-06-10',?,'1042',?,?,'1')",type+" · "+(type=="CN" ? "TICKET CONTADO" : "OTRO"),id,money)
    end
    db.rows("INSERT INTO pilot_hist_partidas VALUES('501','1','71','Cuaderno de prueba','3','30.0000',NULL,'90.0000')")
    db.rows("INSERT INTO pilot_hist_partidas VALUES('501','2','72','Ajuste de prueba','-1','1.0000',NULL,'-1.0000')")
    db.rows("INSERT INTO pilot_hist_partidas VALUES('502','1','71','Cuaderno de prueba','1','30.0000','0.0000','30.0000')")
    db.rows("INSERT INTO pilot_hist_cobros VALUES('501','301','1','EF · EFECTIVO','Con documento','59.0000')")
    db.rows("INSERT INTO pilot_hist_cobros VALUES('501','301','2','TD · TARJETA','Con documento','30.0000')")
  end
end

if $PROGRAM_NAME==__FILE__
  require "minitest/autorun"
  class ArchivedReturnApiTest < Minitest::Test
    Request=Struct.new(:path,:request_method,:body,:query,:headers) do
      def [](name); headers[name]; end
    end
    class Response<Hash
      attr_accessor :status,:body
    end
    def setup
      @dir=Dir.mktmpdir
      @target=File.join(@dir,"test.sqlite")
      @db=Database.new(@target)
      @db.setup
      ArchivedReturnFixture.seed(@db,"Anaquel")
      @tokens={};@actors={}
      %w[caja otra_caja gerencia contabilidad almacen otra_sede].each do |user|
        @tokens[user]=SecureRandom.hex(24)
        role={"otra_caja"=>"caja","otra_sede"=>"contabilidad"}.fetch(user,user)
        @actors[Digest::SHA256.hexdigest(@tokens.fetch(user))]={"role"=>role,"operator"=>user,"location"=>user=="otra_sede" ? "Otra" : "Anaquel"}
      end
      @app=App.new(@target,@actors)
      @params={"folio"=>"1042","dia"=>"2025-06-10"}
      @ticket=@params.merge("albaran"=>"501")
    end
    def teardown
      @db.close
      FileUtils.remove_entry(@dir)
    end
    def req(path,role:"caja",query:{},body:nil,code:200,key:SecureRandom.uuid)
      h={"authorization"=>"Bearer "+@tokens.fetch(role),"idempotency-key"=>key,"content-type"=>"application/json"}
      r=Response.new;r.status=200
      @app.call(Request.new("/api/v1/"+path,body ? "POST" : "GET",body && JSON.generate(body),query,h),r)
      assert_equal code,r.status,r.body
      JSON.parse(r.body)
    end
    def hist(tail,**opts)
      req("devoluciones/historicas/"+tail,**opts)
    end
    def ticket
      @shift=req("turnos/abrir",body:{"opening"=>0}).dig("turno","id")
      @candidate=hist("ticket",query:@ticket)
      @body=@ticket.merge("intento"=>SecureRandom.uuid,"turno"=>@shift,"motivo"=>"Cotejo de prueba","corte_id"=>@candidate["corte_id"],"partidas"=>[{"linea"=>1,"cantidad"=>2}])
    end
    def test_read_scope
      hist("tickets",query:@params,code:409)
      ticket
      hist("tickets",query:@params.merge("turno"=>SecureRandom.uuid),code:403)
      hits=hist("tickets",query:@params)
      assert_equal %w[501 502],hits.fetch("filas").map{|r|r["albaran"]}
      assert_equal hits,hist("tickets",query:@params.merge("folio"=>"00001042"))
      assert_equal @candidate,hist("ticket",query:@ticket.merge("folio"=>"00001042"))
      assert_empty hist("tickets",query:@params.merge("folio"=>"0000104")).fetch("filas")
      hist("ticket",query:@ticket.merge("albaran"=>"00501"),code:409)
      hist("ticket",query:@ticket.merge("folio"=>"1043"),code:409)
      hist("ticket",query:@params.merge("albaran"=>"503"),code:409)
      hist("tickets",query:@params.merge("dia"=>"2025-02-30"),code:409)
      hist("tickets",query:@params.merge("folio"=>"%"),code:409)
      hist("ticket",role:"almacen",query:@ticket,code:403)
      req("historia/fuentes/documento",query:{"albaran"=>"501"},code:403)
      assert_equal [3,0],@candidate.fetch("partidas").map{|l|l["disponibles"]}
      assert_equal ["59.0000","30.0000"],@candidate.fetch("pagos").map{|l|l["importe"]}
      (3..53).each{|i|@db.rows("INSERT INTO pilot_hist_partidas VALUES('501',?,NULL,NULL,NULL,NULL,NULL,NULL)",i.to_s)}
      assert_equal 50,hist("ticket",query:@ticket)["siguiente"]
      assert_equal [51,52,53],hist("ticket",query:@ticket.merge("offset"=>"50")).fetch("partidas").map{|r|r["linea"]}
      @db.rows("UPDATE pilot_opening SET snapshot=?","b"*64)
      assert_equal false,hist("tickets",query:@params)["publicado"]
      hist("solicitudes",body:@body,code:409)
    end
    def test_missing_payment_is_distinct_from_recorded_zero
      ticket
      assert_empty hist("ticket",query:@ticket.merge("albaran"=>"502")).fetch("pagos")
      @db.rows("UPDATE pilot_hist_cobros SET forma=NULL,importe=NULL WHERE partida='1'")
      @db.rows("UPDATE pilot_hist_cobros SET importe='0.0000' WHERE partida='2'")
      expected=[[nil,nil],["TD · TARJETA","0.0000"]]
      payments=hist("ticket",query:@ticket).fetch("pagos")
      assert_equal expected,payments.map{|r|r.values_at("forma","importe")}
      saved=hist("solicitudes",body:@body.merge("folio"=>"00001042"))
      assert_equal ["1042","501"],saved.values_at("folio","albaran")
      assert_equal payments,hist("solicitudes/"+saved["id"],role:"contabilidad").fetch("pagos")
    end
    def test_review_and_persistent_receipt
      ticket
      key=SecureRandom.uuid
      hist("solicitudes",body:@body.merge("corte_id"=>"f"*64),code:409)
      hist("solicitudes",body:@body.merge("partidas"=>[{"linea"=>2,"cantidad"=>1}]),code:409)
      hist("solicitudes",body:@body.merge("partidas"=>[{"linea"=>1,"cantidad"=>2},{"linea"=>1,"cantidad"=>1}]),code:409)
      c=hist("solicitudes",body:@body,key:key)
      assert_equal ["pendiente",1],c.values_at("estado","revision")
      assert_equal [3,2,"90.0000","30.0000",nil],c["partidas"].first.values_at("cantidad_original","cantidad","importe","precio","descuento")
      assert_equal c,hist("solicitudes",body:@body.merge("folio"=>"00001042"),key:key)
      assert_equal c,hist("solicitudes",body:@body,key:key)
      assert_equal c,hist("solicitudes",body:@body)
      assert_equal c,hist("solicitudes/"+c["id"])
      hist("solicitudes",body:@body.merge("intento"=>SecureRandom.uuid),code:409)
      hist("solicitudes",body:@body.merge("motivo"=>"Otro"),code:409)
      req("turnos/abrir",role:"otra_caja",body:{"opening"=>0})
      hist("solicitudes/"+c["id"],role:"otra_caja",code:403)
      hist("solicitudes",code:403)
      hist("solicitudes/"+c["id"],role:"otra_sede",code:403)
      assert_empty hist("solicitudes",role:"otra_sede")["filas"]
      assert_equal [c["id"]],hist("solicitudes",role:"contabilidad",query:@params.merge("folio"=>"00001042"))["filas"].map{|r|r["id"]}
      r={"id"=>c["id"],"revision"=>1,"estado"=>"rechazada","referencia"=>"Control documental"}
      hist("resolver",body:r,code:403)
      hist("resolver",body:r,role:"otra_sede",code:403)
      fixed=hist("resolver",body:r,role:"contabilidad")
      assert_equal [2,"rechazada"],fixed.values_at("revision","estado")
      assert_equal "Control documental",fixed.dig("resolucion","referencia")
      hist("resolver",body:r,role:"gerencia",code:409)
      reopened=hist("solicitudes",body:@body.merge("intento"=>SecureRandom.uuid,"partidas"=>[{"linea"=>1,"cantidad"=>3}]))
      hist("resolver",body:r.merge("id"=>reopened["id"],"estado"=>"resuelta"),role:"gerencia")
      assert_equal 0,hist("ticket",query:@ticket)["partidas"].first["disponibles"]
      @db.rows("UPDATE pilot_hist_partidas SET titulo='Cambio posterior',importe=NULL")
      @db.rows("DELETE FROM pilot_hist_cobros");@db.rows("DELETE FROM pilot_hist_publicacion")
      saved=hist("solicitudes/"+reopened["id"],role:"contabilidad")
      assert_equal @candidate["pagos"],saved["pagos"]
      assert_equal "90.0000",saved["partidas"].first["importe"]
      req("turnos/cerrar",body:{"shift"=>@shift,"counted"=>0})
      hist("solicitudes/"+c["id"],code:409)
      hist("solicitudes",body:@body,key:key,code:409)
      %w[stock movements sales refunds payments cash_entries].each{|t| assert_equal 0,@db.one("SELECT count(*) AS n FROM "+t)["n"]}
      assert @db.one("SELECT 1 FROM audit_events WHERE action='devoluciones/historicas/resolver'")
    end
  end
end
