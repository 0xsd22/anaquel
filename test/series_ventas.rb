require "minitest/autorun"
require_relative "../store"

class ArticleSeriesTest < Minitest::Test
  def setup
    @db=Database.new(":memory:")
    @db.setup
    @store=Store.new(@db,{"role"=>"contabilidad","location"=>"Anaquel","operator"=>"Analista"})
    @query={"fuente"=>"actual","area"=>"libreria","desde"=>"2025-02-01","hasta"=>"2025-02-03"}
    @db.rows("INSERT INTO shifts VALUES('caja','Caja','Anaquel',?,0,NULL,NULL)",timestamp(1,1))
    @db.rows("INSERT INTO shifts VALUES('otro','Otro','Otra',?,0,NULL,NULL)",timestamp(1,1))
    8.times do |i|
      @db.rows("INSERT INTO books(id,code,title,author,price) VALUES(?,?,?,'',?)","p#{i}",i.to_s,"Producto #{i}",(i+1)*100)
      @db.rows("INSERT INTO book_business_source VALUES(?,?,?,?)","p#{i}",i==7 ? "restaurante" : "libreria",i==6 ? nil : "Grupo #{i}","prueba")
      @db.rows("INSERT INTO book_categories VALUES(?,?,?)","p#{i}","A","Materia #{i}") if i<6
      @db.rows("INSERT INTO sales VALUES(?,?,?,?)","v#{i}","caja",timestamp(2,1),(i+1)*100)
      @db.rows("INSERT INTO sale_lines VALUES(?,?,?,?,?,?,?)","v#{i}","p#{i}","Producto #{i}",i.to_s,(i+1)*100,10,1)
    end
    @db.rows("INSERT INTO book_categories VALUES('p1','B','Materia 0'),('p1','C','MATERIA 0')")
    @db.rows("INSERT INTO refunds VALUES('dev','caja','v0','p0',1,100,?,'Ensayo')",timestamp(2,3))
    @db.rows("INSERT INTO sales VALUES('ajena','otro',?,10000)",timestamp(2,3))
    @db.rows("INSERT INTO sale_lines VALUES('ajena','p1','Otro','1',10000,10,1)")
  end

  def teardown
    @db.close
  end

  def timestamp(month,day)
    Time.local(2025,month,day,12).utc.iso8601(6)
  end

  def chart(**options)
    @store.sales_article_series(@query.merge(options.transform_keys(&:to_s)))
  end

  def test_exact_signed_additive_buckets_keep_residual_and_missing_category
    r=chart(dimension:"subcategoria")
    assert_equal [true,7,"dia","importe","MXN"],r.values_at("aditivo","grupos","intervalo","metrica","unidad_monetaria")
    expected=[["2025-02-01","2025-02-01","completa"],["2025-02-02","2025-02-02","completa"],["2025-02-03","2025-02-03","completa"]]
    assert_equal expected,r.fetch("periodos").map{|p|p.values_at("desde","hasta","cobertura")}
    series=r.fetch("series")
    assert_equal ["Sin subcategoría","Grupo 5","Grupo 4","Grupo 3","Grupo 2","Otros"],series.map{|s|s["etiqueta"]}
    assert_equal({"area"=>"libreria","subcategoria"=>BookFilters::MISSING},series.first["filtro"])
    assert_nil series.last["filtro"]
    assert_equal ["3.0000","0.0000","-1.0000"],series.last["valores"]
    assert_equal "2.0000",series.last["total"]
    whole=@store.sales_articles(@query)
    assert_equal Rational(whole["totales"]["importe"]),series.sum{|s|Rational(s["total"])}
    r.fetch("periodos").each_with_index do |p,i|
      day=whole.fetch("diario").find{|d|d["dia"]==p["desde"]}
      assert_equal day ? Rational(day.fetch("importe")) : 0,series.sum{|s|Rational(s.fetch("valores")[i])}
    end
  end

  def test_shared_groups_and_same_dimension_filter
    r=chart(dimension:"categoria")
    refute r.fetch("aditivo")
    assert_equal 7,r.fetch("grupos")
    assert_equal 5,r.fetch("series").size
    assert r.fetch("series").none?{|s|s["filtro"].nil?}
    f=chart(dimension:"categoria",categoria:"matéria 0",metrica:"unidades")
    assert f["aditivo"]
    assert_equal 1,f["grupos"]
    assert_equal [2,0,-1],f.fetch("series").first["valores"]
    missing=chart(dimension:"categoria",categoria:BookFilters::MISSING)
    assert_equal ["Sin materia","7.0000"],missing.fetch("series").first.values_at("etiqueta","total")
    food=chart(area:"restaurante",dimension:"titulo")
    assert_equal "p7",food.fetch("series").first.dig("filtro","articulo")
  end

  def test_long_periods_partial_bounds_dates_without_coverage_and_permissions
    months=chart(dimension:"titulo",desde:"2024-12-10",hasta:"2025-03-08")
    assert_equal "mes",months["intervalo"]
    assert_equal %w[sin_datos parcial completa completa],months["periodos"].map{|p|p["cobertura"]}
    assert_equal "2024-12-10",months["periodos"].first["desde"]
    assert_equal "2025-03-08",months["periodos"].last["hasta"]
    assert_equal [nil,"0.0000","7.0000","0.0000"],months.fetch("series").first["valores"]
    years=chart(desde:"1900-01-01",hasta:"2100-12-31")
    assert_equal ["año",201], [years["intervalo"],years["periodos"].size]
    empty=chart(articulo:"ausente")
    assert_equal [0,[]],empty.values_at("grupos","series")
    assert_raises(Invalid){chart(dimension:"equivocada")}
    assert_raises(Invalid){chart(metrica:"documentos")}
    assert_raises(Invalid){chart(hasta:"2025-01-01")}
    assert_raises(Forbidden){Store.new(@db,{"role"=>"caja","location"=>"Anaquel","operator"=>"Caja"}).sales_article_series(@query)}
  end
end
