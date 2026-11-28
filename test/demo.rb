require "minitest/autorun"
require "minitest/mock"
require_relative "../demo/server"

class DemoTest < Minitest::Test
  Request=Struct.new(:request_method,:path,:query,:body,:headers,:cookies) do
    def [](name);headers[name.downcase];end
  end
  class Response < Hash
    attr_accessor :status,:body
    def initialize;super;@status=200;end
  end
  def setup
    @server=DemoServer.new(limit:2,ttl:60)
  end
  def teardown
    @server.close
  end
  def request(path,body:nil,cookie:nil,key:nil,origin:"http://localhost:9292",method:nil)
    headers={"host"=>"localhost:9292","origin"=>origin,"content-type"=>"application/json","idempotency-key"=>SecureRandom.uuid}
    headers["authorization"]="Bearer #{key}" if key
    cookies=cookie ? [WEBrick::Cookie.new(DemoServer::COOKIE,cookie)] : []
    req=Request.new(method || (body ? "POST" : "GET"),path,{},body && JSON.generate(body),headers,cookies)
    response=Response.new
    @server.call(req,response)
    response
  end
  def start(role="gerencia",cookie:nil)
    res=request("/demo/start",body:{role:role},cookie:cookie)
    assert_equal 200,res.status,res.body
    [res["Set-Cookie"].split(";").first.split("=").last,JSON.parse(res.body).fetch("key")]
  end
  def test_fixture_and_static_pages
    status=JSON.parse(request("/demo/status").body)
    assert_equal 48,status.dig("fixtures","books")
    assert_equal 180,status.dig("fixtures","sales")
    res=request("/")
    assert_equal 200,res.status
    assert_includes res.body,"Anaquel"
    assert_includes res.body,'src="/demo.js"'
    assert_equal 401,request("/api/v1/catalogo").status
    assert_equal 200,request("/health").status
  end
  def test_private_workspaces_roles_and_reset
    a,ka=start
    b,kb=start
    catalog=JSON.parse(request("/api/v1/catalogo",cookie:a,key:ka).body)
    assert_equal 48,catalog.length
    assert_equal 401,request("/api/v1/catalogo",cookie:b,key:ka).status
    body={"code"=>"ONLY-A","title"=>"Libro creado en A","author"=>"Demo","price"=>1000,"cost"=>500}
    assert_equal 200,request("/api/v1/catalogo/alta",body:body,cookie:a,key:ka).status
    assert_equal 49,JSON.parse(request("/api/v1/catalogo",cookie:a,key:ka).body).length
    assert_equal 48,JSON.parse(request("/api/v1/catalogo",cookie:b,key:kb).body).length
    _,cash=start("caja",cookie:a)
    assert_equal 403,request("/api/v1/catalogo/alta",body:body,cookie:a,key:cash).status
    reset=request("/demo/reset",body:{role:"gerencia"},cookie:a)
    assert_equal 200,reset.status
    assert_equal 401,request("/api/v1/catalogo",cookie:a,key:ka).status
    assert_equal 48,JSON.parse(request("/api/v1/catalogo",cookie:b,key:kb).body).length
  end
  def test_origin_validation_capacity_and_bad_input
    assert_equal 403,request("/demo/start",body:{},origin:"https://evil.example").status
    assert_equal 403,request("/demo/reset",method:"GET").status
    assert_equal 400,request("/demo/start",body:{role:"admin"}).status
    start;start
    assert_equal 503,request("/demo/start",body:{}).status
  end

  def test_invoice_simulation_is_downloadable_and_not_a_cfdi
    cookie,key=start
    list=JSON.parse(request("/api/v1/facturacion/solicitudes",cookie:cookie,key:key).body)
    folio=list.fetch("filas").first.fetch("folio")
    response=request("/api/v1/facturacion/solicitudes/generar",body:{folio:folio,revision:1},cookie:cookie,key:key)
    assert_equal 200,response.status,response.body
    detail=JSON.parse(request("/api/v1/facturacion/solicitudes/#{folio}",cookie:cookie,key:key).body)
    assert detail.fetch("simulacion")
    assert detail.fetch("documento_disponible")
    xml=request("/api/v1/facturacion/solicitudes/#{folio}/xml",cookie:cookie,key:key)
    assert_equal 200,xml.status,xml.body
    assert_includes xml.body,'xmlns="urn:anaquel:demo"'
    refute_includes xml.body,"cfdi:Comprobante"
    html=request("/api/v1/facturacion/solicitudes/#{folio}/impresion",cookie:cookie,key:key)
    assert_equal 200,html.status,html.body
    assert_includes html.body,"SIN VALIDEZ FISCAL"
  end
  def test_workspace_survives_restart_and_activity_renews_expiry
    @server.close
    Dir.mktmpdir("anaquel-persistence-test") do |root|
      @server=DemoServer.new(limit:2,ttl:60,root:root)
      now=Time.now
      cookie,key=start
      Time.stub(:now,now+40) { assert_equal 200,request("/api/v1/catalogo",cookie:cookie,key:key).status }
      @server.close
      Time.stub(:now,now+70) do
        @server=DemoServer.new(limit:2,ttl:60,root:root)
        assert_equal 200,request("/api/v1/catalogo",cookie:cookie,key:key).status
      end
      Time.stub(:now,now+131) { assert_equal 401,request("/api/v1/catalogo",cookie:cookie,key:key).status }
      @server.close
    end
  end

end
