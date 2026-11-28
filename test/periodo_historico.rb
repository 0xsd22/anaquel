require "minitest/autorun"
require "csv"
require_relative "../store"

class HistoricalPeriodTest < Minitest::Test
  PUBLICATION={"inicio"=>"2020-01-01","fin"=>"2023-12-31"}.freeze
  def setup
    @db=Database.new(":memory:")
    @db.rows("ATTACH DATABASE ':memory:' AS public")
    @db.rows("CREATE TABLE public.pilot_hist_ventas(dia text,tipo text,documentos text,positivos text,negativos text,neto text)")
    @db.rows("CREATE TABLE public.pilot_hist_pagos(dia text,forma text,vinculo text,partidas text,entradas text,salidas text,neto text)")
    @db.rows("INSERT INTO public.pilot_hist_ventas VALUES('2020-01-01','+Fórmula','1','10.0000','0.0000','10.0000'),('2023-12-31','Venta','3','10.5000','-2.0000','8.5000')")
    @db.rows("INSERT INTO public.pilot_hist_pagos VALUES('2020-01-01','EF','Con documento','4','0.0625','-0.1250','-0.0625'),('2023-12-31','TJ','Sin documento','2','125.0625','-0.0625','125.0000')")
  end
  def teardown;@db.close;end
  def client(role="contabilidad")
    Store.new(@db,{"role"=>role,"location"=>"Sucursal ficticia","operator"=>"Prueba"})
  end
  def test_full_period_and_signed_totals
    s=client
    s.stub(:history_publication,PUBLICATION) do
      a=s.history_period_totals("ventas",{})
      assert_equal ["2020-01-01","2023-12-31",2],a.values_at("desde","hasta","grupos")
      assert_equal({"documentos"=>4,"positivos"=>"20.5000","negativos"=>"-2.0000","neto"=>"18.5000"},a["totales"])
      b=s.history_period_totals("pagos",{})
      assert_equal({"partidas"=>6,"entradas"=>"125.1250","salidas"=>"-0.1875","neto"=>"124.9375"},b["totales"])
      assert_equal ["Con documento","Sin documento"],b["por_vinculo"].map{|r|r["vinculo"]}
      assert_equal %w[-0.0625 125.0000],b["por_vinculo"].map{|r|r["neto"]}
      collections=CSV.parse(CSV.generate{|out|s.history_period_csv("pagos",{},out)},headers:true)
      assert_equal ["Fecha","Forma de pago","Vínculo","Partidas","Positivos de origen","Negativos de origen","Neto"],collections.headers
      assert_equal ["125.0625","-0.0625","125.0000"],collections.first.values_at("Positivos de origen","Negativos de origen","Neto")
      day=s.history_period_totals("pagos",{"desde"=>"2020-01-01","hasta"=>"2020-01-01"})
      assert_equal "0.0000",day["por_vinculo"][1]["entradas"]
      csv=CSV.parse(CSV.generate{|out|s.history_period_csv("ventas",{},out)},headers:true)
      assert_equal 2,csv.size
      assert_equal "'+Fórmula",csv[-1]["Tipo de documento"]
      assert_equal "-2.0000",csv[0]["Importes negativos"]
      empty={"desde"=>"2021-01-01","hasta"=>"2021-01-01"}
      assert_equal "0.0000",s.history_period_totals("ventas",empty).dig("totales","neto")
      assert_equal 1,CSV.parse(CSV.generate{|out|s.history_period_csv("pagos",empty,out)}).size
      assert_equal 2,s.historical_report("ventas",{},0)["filas"].size
      assert_raises(Invalid){s.history_period_totals("ventas",{"desde"=>"0001-01-01","hasta"=>"2020-01-01"})}
      assert_raises(Invalid){s.history_period_totals("ventas",{"desde"=>"2023-01-01","hasta"=>"2020-01-01"})}
      assert_raises(ArgumentError){s.history_period_totals("ventas",{"desde"=>"2020-02-30","hasta"=>"2020-03-01"})}
      assert_raises(KeyError){s.history_period_totals("ventas",{"desde"=>"2020-01-01"})}
    end
  end
  def test_export_crosses_multiple_internal_batches
    @db.transaction do
      1003.times{|i|@db.rows("INSERT INTO public.pilot_hist_ventas VALUES('2022-04-30',?,'1','0.0001','0.0000','0.0001')","Tipo "+i.to_s.rjust(4,"0"))}
    end
    s=client("gerencia")
    s.stub(:history_publication,PUBLICATION) do
      csv=CSV.parse(CSV.generate{|out|s.history_period_csv("ventas",{"desde"=>"2022-04-30","hasta"=>"2022-04-30"},out)},headers:true)
      assert_equal 1003,csv.size
      assert_equal (0..1002).map{|i|"Tipo "+i.to_s.rjust(4,"0")},csv["Tipo de documento"]
      assert_equal ["0.0001"],csv["Neto"].uniq
    end
  end
  def test_permissions_precede_reads
    %w[caja almacen compras_agente].each do |role|
      s=client(role)
      s.stub(:history_publication,PUBLICATION) do
        assert_raises(Forbidden){s.history_period_totals("ventas",{})}
        assert_raises(Forbidden){CSV.generate{|out|s.history_period_csv("pagos",{},out)}}
      end
    end
    s=client("gerencia")
    s.stub(:history_publication,nil){assert_raises(Forbidden){s.history_period_totals("pagos",{})}}
  end
end
