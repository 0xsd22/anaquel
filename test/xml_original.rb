require "minitest/autorun"
require "tmpdir"
require "stringio"
require_relative "../app"

class OriginalXMLTest < Minitest::Test
  Response=Struct.new(:status,:body,:headers){def []=(k,v);headers[k]=v;end}
  def setup
    @db=Database.new(":memory:")
    @db.rows("ATTACH DATABASE ':memory:' AS public")
    @db.rows("CREATE TABLE public.pilot_hist_xml_revision(archivo_sha TEXT, huella_xml TEXT, resultado TEXT)")
    @db.rows("CREATE TABLE public.pilot_hist_xml_documentos(archivo_sha TEXT, huella_xml TEXT, albaran TEXT)")
    @db.rows("CREATE TABLE public.pilot_hist_documentos(albaran TEXT)")
    @db.rows("INSERT INTO public.pilot_hist_documentos VALUES ('7')")
    @bytes="<?xml version='1.0' encoding='UTF-8'?>\r\n<Prueba>Á</Prueba>\r\n".b
    @sha=Digest::SHA256.hexdigest(@bytes)
    @pair={"archivo_sha"=>"a"*64,"huella_xml"=>@sha}
    @db.rows("INSERT INTO public.pilot_hist_xml_revision VALUES (?,?,'uuid_serie_folio_importe')",*@pair.values)
    @db.rows("INSERT INTO public.pilot_hist_xml_documentos VALUES (?,?,'7')",*@pair.values)
    @store=Store.new(@db,{"operator"=>"Prueba","role"=>"contabilidad","location"=>"Sucursal ficticia"})
    @dir=Dir.mktmpdir
    @path=File.join(@dir,"objects",@sha[0,2],@sha)
    FileUtils.mkdir_p(File.dirname(@path));File.binwrite(@path,@bytes)
    @audit=StringIO.new
    @app=App.new(nil,{},fiscal_archive:@dir,fiscal_audit:@audit)
  end
  def teardown;@db.close;FileUtils.remove_entry_secure(@dir);end
  def read(pair=@pair,publication={"fuentes"=>true,"fuentes_fiscales"=>true})
    r=Response.new(200,nil,{})
    @store.stub(:history_publication,publication){@app.send_historical_xml(r,@store,pair)}
    r
  end
  def test_bytes_and_verified_pairs
    r=read
    assert_equal @bytes,r.body
    assert_equal "application/xml",r.headers["Content-Type"]
    assert_equal 'attachment; filename="cfdi-'+@sha+'.xml"',r.headers["Content-Disposition"]
    assert_equal @sha,JSON.parse(@audit.string)["huella_xml"]
    assert_raises(Forbidden){read(@pair,nil)}
    assert_equal 404,read(@pair.merge("archivo_sha"=>"b"*64)).status
    @db.rows("INSERT INTO public.pilot_hist_xml_documentos VALUES (?,?,'otro')",*@pair.values)
    assert_equal 404,read.status
    @db.rows("DELETE FROM public.pilot_hist_xml_documentos WHERE albaran='otro'")
    @db.rows("UPDATE public.pilot_hist_xml_revision SET resultado='moneda_importe_difieren'")
    assert_equal 404,read.status
    assert_equal 1,@audit.string.lines.size
  end
  def test_unreadable_altered_or_redirected_object
    assert_raises(Invalid){read(@pair.merge("huella_xml"=>"../documento.xml"))}
    File.binwrite(@path,@bytes+" ")
    assert_raises(IOError){read}
    File.rename(@path,@path+".original")
    assert_raises(Errno::ENOENT){read}
    File.symlink(@path+".original",@path)
    assert_raises(IOError){read}
    assert_empty @audit.string
  end
end
