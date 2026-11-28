require "minitest/autorun"
require_relative "../store"

class GlobalInvoiceReportTest < Minitest::Test
  ZIP="a"*64
  SHA="b"*64
  def setup
    @db=Database.new(":memory:")
    @db.rows("ATTACH DATABASE ':memory:' AS public")
    {
      "globales_facturas"=>"location text,archivo_sha text,huella_xml text,albaran_rt text,folio_rt text",
      "globales_tickets"=>"location text,archivo_sha text,huella_xml text,ordinal integer,albaran text,folio_ticket text,dia_ticket text,dia_xml text,version text,conceptos integer,candidatos_cn integer," +
        HistoricalReporting::GLOBAL_MONEY.map{|f|f+" numeric"}.join(",")+",estado text",
      "xml_revision"=>"archivo_sha text,huella_xml text,tipo_xml text,moneda_xml text,serie_xml text,folio_xml text,resultado text,documentos_verificados text",
      "xml_documentos"=>"archivo_sha text,huella_xml text,albaran text,tipo_vinculo text",
      "documentos"=>"albaran text,folio text,tipo text"
    }.each{|name,fields|@db.rows("CREATE TABLE public.pilot_hist_"+name+"("+fields+")")}
    header("Sala",SHA,"101","0004")
    51.times{|n|pair(SHA,n+1,n+1000,"diferencia_mayor_un_centavo",102,100)}
    pair(SHA,52,1051,"diferencia_hasta_un_centavo","99.99",100)
    pair(SHA,53,1052,"importe_exacto",100,100)
    pair(SHA,54,nil,"folio_cn_ambiguo",20,nil)
    pair(SHA,55,1054,"diferencia_mayor_un_centavo",800,100,scope:"Otra")
    # An invoice without a valid XML-to-RT link and a ticket with a mismatching document must stay private.
    header("Sala","e"*64,"102","0009",verified:false)
    pair("e"*64,1,8200,"importe_exacto",3,3)
    pair(SHA,56,9000,"importe_exacto",3,3,type:"RT · Resumen")
    @manager=actor("gerencia")
  end
  def teardown;@db.close;end
  def actor(role,branch="Sala")
    Store.new(@db,{"operator"=>"Operador","role"=>role,"location"=>branch})
  end
  def header(location,sha,rt,folio,verified:true)
    @db.rows("INSERT INTO public.pilot_hist_globales_facturas VALUES(?,?,?,?,?)",location,ZIP,sha,rt,rt)
    @db.rows("INSERT INTO public.pilot_hist_xml_revision VALUES(?,?,'I','MXN','S',?,?,'1')",ZIP,sha,folio,verified ? "uuid_serie_folio_importe" : "importe_distinto")
    @db.rows("INSERT INTO public.pilot_hist_xml_documentos VALUES(?,?,?,'documento_resumen')",ZIP,sha,rt)
    @db.rows("INSERT INTO public.pilot_hist_documentos VALUES(?,?,'RT · Resumen')",rt,rt)
  end
  def pair(sha,ord,id,status,printed,ticket,scope:"Sala",type:"CN · Ticket")
    folio=id ? format("%06d",id) : "repetido"
    @db.rows("INSERT INTO public.pilot_hist_documentos VALUES(?,?,?)",id.to_s,folio,type) if id
    delta=ticket && (Rational(printed.to_s)-ticket).to_f
    values=[scope,ZIP,sha,ord,id && id.to_s,folio,id && "2023-05-01","2023-05-01","4.0",2,id ? 1 : 2,
      ticket,printed,0,0,0,printed,delta,ticket,nil,status]
    @db.rows("INSERT INTO public.pilot_hist_globales_tickets VALUES("+Array.new(values.size,"?").join(",")+")",*values)
  end
  def read(query={},offset=0,service=@manager,&block)
    service.stub(:global_invoice_publication,{"snapshot"=>"snapshot","archivo_sha"=>ZIP}) do
      service.historical_global_invoices(query,offset,&block)
    end
  end
  def test_coverage_pagination_and_stream
    rows=read({"severidad"=>"todos"})
    assert_equal 54,rows.fetch("total")
    assert rows.fetch("siguiente")
    sums=rows.fetch("totales")
    assert_equal [1,108,1,1,51,1,53],sums.values_at("facturas","conceptos","exactos","centavo","mayores","no_comparables","comparables")
    assert_equal [Rational("5421.99"),Rational("5401.99"),5300,Rational("101.99"),Rational("102.01")],
      %w[importe_xml importe_xml_comparable importe_tickets_comparables diferencia magnitud].map{|field|Rational(sums.fetch(field))}
    assert_equal 53,read.fetch("total")
    options={"severidad"=>"mayor","ordenar"=>"ticket","direccion"=>"desc"}
    first=read(options);last=read(options,50)
    assert_equal 50,first.fetch("filas").size
    assert first.fetch("siguiente")
    refute last.fetch("siguiente")
    assert_equal "001000",last.fetch("filas").first.fetch("folio_ticket")
    streamed=[];read(options){|batch|streamed.concat(batch)}
    assert_equal first.fetch("filas")+last.fetch("filas"),streamed
    assert(streamed.all?{|row|row.fetch("importe_xml").is_a?(String)})
  end
  def test_exact_lookup_identification_and_unknown_amounts
    options={"severidad"=>"todos","factura"=>"0004","ticket"=>"001051","huella_xml"=>SHA,"archivo_sha"=>ZIP,"ordinal"=>"52"}
    r=read(options,0,actor("contabilidad"))
    assert_equal 1,r.fetch("total")
    assert_equal ["1051","101",SHA,"-0.01"],r.fetch("filas").first.values_at("albaran","albaran_rt","huella_xml","diferencia_xml_menos_ticket")
    assert_equal 0,read(options.merge("factura"=>"4")).fetch("total")
    unknown=read({"severidad"=>"no_comparable"})
    assert_nil unknown.fetch("filas").first.fetch("albaran")
    assert_nil unknown.fetch("totales").fetch("diferencia")
    assert_nil unknown.fetch("totales").fetch("importe_tickets_comparables")
    assert_equal 0,read({"ticket"=>"009000","severidad"=>"todos"}).fetch("total")
    assert_equal 0,read({"huella_xml"=>"e"*64,"severidad"=>"todos"}).fetch("total")
    assert_equal 0,read({"severidad"=>"todos"},0,actor("contabilidad","Otra sucursal")).fetch("total")
  end
  def test_authorization_marker_and_validation
    %w[caja almacen compras_agente].each{|role|assert_raises(Forbidden){read({},0,actor(role))}}
    @manager.stub(:global_invoice_publication,nil) do
      result=@manager.historical_global_invoices({},0)
      assert_equal false,result.fetch("publicado")
      assert_empty result.fetch("filas")
      assert_raises(Invalid){@manager.historical_global_invoices({},0){flunk}}
    end
    [{"ordinal"=>"1"},{"severidad"=>"desconocida"},{"huella_xml"=>"mala"},{"ticket"=>"00\n7"},
     {"ordenar"=>"desconocida","direccion"=>"asc"}].each{|params|assert_raises(Invalid){read(params)}}
    assert_raises(Invalid){read({},-1)}
  end

  def test_active_publication_is_bound_to_opening_and_to_own_branch
    @db.rows("CREATE TABLE public.pilot_hist_globales_publicacion(location,snapshot,archivo_sha)")
    @db.rows("CREATE TABLE public.pilot_hist_publicacion(location,snapshot,singleton)")
    @db.rows("CREATE TABLE public.pilot_opening(snapshot,singleton,center_code)")
    @db.rows("INSERT INTO public.pilot_hist_globales_publicacion VALUES('Sala','snapshot',?)",ZIP)
    @db.rows("INSERT INTO public.pilot_hist_publicacion VALUES('Sala','snapshot',1)")
    @db.rows("INSERT INTO public.pilot_opening VALUES('snapshot',1,'10')")
    other=actor("gerencia","Otra")
    other.stub(:global_invoice_tables?,true) do
      assert_raises(Forbidden){other.historical_global_invoices({},0)}
      assert_raises(Forbidden){other.historical_global_invoices({},0){flunk}}
    end
    @manager.stub(:global_invoice_tables?,true) do
      @manager.stub(:history_publication,{"fuentes_fiscales"=>true}) do
        assert @manager.historical_global_invoices({"severidad"=>"mayor"},0).fetch("publicado")
        @db.rows("UPDATE public.pilot_opening SET snapshot='otra'")
        refute @manager.historical_global_invoices({},0).fetch("publicado")
      end
    end
  end
end
