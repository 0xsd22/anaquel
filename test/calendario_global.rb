require "minitest/autorun"
require_relative "../store"

class FiscalCalendarTest < Minitest::Test
  def setup
    @db=Database.new(":memory:");@db.setup
    @account=Store.new(@db,{"location"=>"Centro","role"=>"contabilidad","operator"=>"Persona de ensayo"})
    @db.rows("INSERT INTO books VALUES('p',NULL,'0001','Producto ficticio','',100,NULL)")
    {"s"=>"Centro","t"=>"Otra"}.each do |id,site|
      @db.rows("INSERT INTO shifts(id,cashier,location,opened,opening) VALUES(?,?,?,'2024-01-01T12:00:00Z',0)",id,id,site)
    end
    [["enero","s","2024-02-01T05:59:59.999999Z",1000],["febrero","s","2024-02-01T06:00:00Z",2000],
     ["bisiesto","s","2024-03-01T05:59:59.999999Z",1200],["otra","t","2024-04-01T12:00:00Z",5000]].each do |args|
      @db.rows("INSERT INTO sales(id,shift,at,total) VALUES(?,?,?,?)",*args)
    end
    @db.rows("INSERT INTO cash_entries VALUES('retiro','s','2024-02-02T12:00:00Z','Ensayo','Retiro',-10)")
    @db.rows("INSERT INTO refunds VALUES('dev','s','enero','p',1,1000,'2024-03-01T06:00:00Z','Ensayo')")
  end

  def teardown
    @db.close
  end

  def test_month_uses_local_boundaries_and_separate_refund_date
    feb=@account.global_review_month({"mes"=>"2024-02"})
    assert_equal ["Centro","2024-02","2024-03-01"],feb.values_at("sucursal","mes","ultimo_dia_con_actividad")
    assert_equal [["2024-02-29",1200],["2024-02-01",2000]],feb.fetch("dias").map{|d|d.values_at("dia","ventas_centavos")}
    assert_equal [2,0,3200,0,3200],feb.fetch("totales").values_at("ventas","devoluciones","ventas_centavos","devoluciones_centavos","neto_centavos")
    march=@account.global_review_month({"mes"=>"2024-03"})
    assert_equal ["2024-03-01",0,1,-1000],march.fetch("dias").first.values_at("dia","ventas","devoluciones","neto_centavos")
    assert_equal(-1000,march.fetch("totales").fetch("devoluciones_centavos"))
    assert_empty @account.global_review_month({"mes"=>"2024-04"}).fetch("dias")
  end

  def test_access_and_validation
    %w[2024-2 2024-00 2024-13 desconocido].each{|v|assert_raises(Invalid){@account.global_review_month({"mes"=>v})}}
    caja=Store.new(@db,{"role"=>"caja","location"=>"Centro","operator"=>"Caja de ensayo"})
    assert_raises(Forbidden){caja.global_review_month({})}
    blank=Store.new(@db,{"role"=>"gerencia","location"=>"Sucursal sin ventas","operator"=>"Gerencia de ensayo"})
    report=blank.global_review_month({})
    assert_nil report.fetch("ultimo_dia_con_actividad")
    assert_empty report.fetch("dias")
    assert_equal 0,report.fetch("totales").fetch("neto_centavos")
  end
end
