require "minitest/autorun"
require_relative "../store"

class FiscalReviewTest < Minitest::Test
  def setup
    @db=Database.new(":memory:")
    @db.rows("ATTACH DATABASE ':memory:' AS public")
    fields={
      "fiscal"=>"resultado archivos",
      "xml_revision"=>"archivo_sha huella_xml emision_xml serie_xml folio_xml moneda_xml importe_xml tipo_xml resultado candidatos documentos_verificados",
      "xml_candidatos"=>"archivo_sha huella_xml factura fecha_origen serie_origen folio_origen tipo_origen importe_origen procedencia",
      "xml_documentos"=>"archivo_sha huella_xml albaran folio tipo dia importe tipo_vinculo"
    }
    fields.each{|t,fields|@db.rows("CREATE TABLE public.pilot_hist_"+t+"("+fields.split.map{|f|f+" text"}.join(",")+")")}
    @archive="a"*64
    @key={"archivo_sha"=>@archive,"huella_xml"=>"0"*64}
    51.times{|i|@db.rows("INSERT INTO public.pilot_hist_xml_revision VALUES(?,?,NULL,NULL,NULL,NULL,NULL,NULL,'faltante',?, '0')",@archive,"%064x"%i,i.zero? ? "2" : "0")}
    @db.rows("INSERT INTO public.pilot_hist_fiscal VALUES('faltante','51')")
    %w[4 5].each{|f|@db.rows("INSERT INTO public.pilot_hist_xml_candidatos VALUES(?,?,?,NULL,NULL,NULL,NULL,NULL,'solo_uuid')",@archive,@key.fetch("huella_xml"),f)}
  end
  def teardown;@db.close;end
  def store(role)
    Store.new(@db,{"role"=>role,"operator"=>"Prueba","location"=>"Sucursal de ejemplo"})
  end
  def test_counts_nullable_values_ambiguity_no_sale_links
    client=store("contabilidad")
    client.stub(:history_publication,{"fuentes"=>true,"fuentes_fiscales"=>true}) do
      pages=[0,50].map{|n|client.historical_source("fiscal",{"resultado"=>"faltante"},n)}
      assert_equal [50,1],pages.map{|p|p["filas"].size}
      assert_equal [true,false],pages.map{|p|p["siguiente"]}
      assert_equal "51",pages.first.dig("resumen","archivos")
      assert_equal 51,pages.flat_map{|p|p["filas"].map{|r|r["huella_xml"]}}.uniq.size
      r=client.historical_source("comprobante",@key,0)
      assert_nil r.dig("resumen","folio_xml")
      assert_nil r.dig("resumen","importe_xml")
      assert_equal %w[4 5],r.fetch("filas").map{|row|row.fetch("factura")}
      assert_nil r.dig("filas",0,"importe_origen")
      assert_empty client.historical_source("comprobante",@key.merge("seccion"=>"documentos"),0).fetch("filas")
      assert_empty client.historical_source("comprobante",@key.merge("huella_xml"=>"%064x"%1),0).fetch("filas")
      assert_raises(Invalid){client.historical_source("comprobante",@key.merge("seccion"=>"xml"),0)}
      assert_raises(Invalid){client.historical_source("comprobante",@key.merge("archivo_sha"=>"../privado"),0)}
      assert_raises(Invalid){client.historical_source("comprobante",@key.merge("archivo_sha"=>"b"*64),0)}
    end
  end
  def test_credit_notes_in_both_directions_and_branch_scope
    @db.rows("CREATE TABLE public.pilot_hist_xml_relaciones(location,manifest,archivo_sha,egreso_sha,ingreso_sha,tipo_relacion)")
    @db.rows("CREATE TABLE public.pilot_hist_documentos(albaran)")
    xml=->(index,kind){
      sha=Digest::SHA256.hexdigest("cfdi de prueba #{index}")
      @db.rows("INSERT INTO public.pilot_hist_xml_revision VALUES(?,?,'2026-10-25','F',?,'MXN','123.45',?,'uuid_serie_folio_importe','1','1')",@archive,sha,index.to_s,kind)
      @db.rows("INSERT INTO public.pilot_hist_documentos VALUES(?)",index.to_s)
      @db.rows("INSERT INTO public.pilot_hist_xml_documentos(archivo_sha,huella_xml,albaran) VALUES(?,?,?)",@archive,sha,index.to_s)
      sha
    }
    invoice=xml.call(0,"I")
    notes=(1..52).map{|idx|xml.call(idx,"E")}
    notes.each{|sha|@db.rows("INSERT INTO public.pilot_hist_xml_relaciones VALUES('Sucursal de ejemplo','s',?,?,?,'01')",@archive,sha,invoice)}
    # One credit note also belongs to a commercial document outside the published branch.
    @db.rows("INSERT INTO public.pilot_hist_xml_documentos(archivo_sha,huella_xml,albaran) VALUES(?,?,'otra')",@archive,notes.last)
    client=store("contabilidad")
    client.stub(:history_publication,{"fuentes_fiscales"=>true}) do
      refute client.historical_credit_notes({},0).fetch("publicado")
      client.stub(:credit_note_publication,{"manifest"=>"s","archivo_sha"=>@archive}) do
        page=client.historical_credit_notes({},0)
        assert_equal [true,51,50,true],[page["publicado"],page["total"],page["filas"].size,page["siguiente"]]
        tail=client.historical_credit_notes({"archivo_sha"=>@archive,"huella_xml"=>invoice},50)
        assert_equal [51,1,false],[tail["total"],tail["filas"].size,tail["siguiente"]]
        assert_equal notes.first(51).sort,(page["filas"]+tail["filas"]).map{|r|r["egreso_sha"]}.sort
        single=client.historical_credit_notes({"archivo_sha"=>@archive,"huella_xml"=>notes.first},0)
        assert_equal [notes.first,invoice,"123.45","123.45","MXN"],single.fetch("filas").first.values_at("egreso_sha","ingreso_sha","egreso_importe","ingreso_importe","moneda")
        assert_empty client.historical_credit_notes({"archivo_sha"=>@archive,"huella_xml"=>notes.last},0).fetch("filas")
        assert_empty client.historical_credit_notes({"archivo_sha"=>"b"*64,"huella_xml"=>invoice},0).fetch("filas")
        assert_raises(Invalid){client.historical_credit_notes({"huella_xml"=>invoice},0)}
        assert_raises(Invalid){client.historical_credit_notes({},-1)}
      end
    end
    %w[almacen compras_agente caja].each{|r|assert_raises(Forbidden){store(r).historical_credit_notes({},0)}}
    assert_raises(Forbidden){client.historical_credit_notes({},0)}
  end
  def test_roles_and_snapshot
    %w[fiscal comprobante].each do |mode|
      %w[caja almacen compras_agente].each do |role|
        s=store(role)
        s.stub(:history_publication,{"fuentes"=>true,"fuentes_fiscales"=>true}){assert_raises(Forbidden){s.historical_source(mode,{},0)}}
      end
      s=store("gerencia")
      s.stub(:history_publication,nil){assert_raises(Forbidden){s.historical_source(mode,{},0)}}
      s.stub(:history_publication,{"fuentes"=>true}){assert_raises(Invalid){s.historical_source(mode,{},0)}}
    end
  end
end
