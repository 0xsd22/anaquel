require "minitest/autorun"
require "minitest/mock"
require "stringio"
require "tmpdir"
require "fileutils"
require "webrick"
require_relative "../web_sessions"

class WebSessionsTest < Minitest::Test
  def setup
    @person={"role"=>"almacen","operator"=>"Almacén de prueba","location"=>"Ensayo"}
    @key=SecureRandom.hex(32)
    @scope=Digest::SHA256.hexdigest(@key)
    @directory=Dir.mktmpdir("anaquel-session-test")
    @target=File.join(@directory,"sessions.sqlite")
    @service=WebSessions.new({@scope=>@person},target:@target)
    @tab=SecureRandom.hex(16)
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def call(action, tab:@tab, origin:"https://prueba.invalid", key:nil, cookie:nil)
    headers=["POST /sesion-web/#{action} HTTP/1.1","Host: prueba.invalid","Content-Type: application/json","Content-Length: 2","X-Anaquel-Tab: "+tab]
    headers<<"Origin: "+origin if origin
    headers<<"Authorization: Bearer "+key if key
    headers<<"Cookie: "+cookie if cookie
    req=WEBrick::HTTPRequest.new(WEBrick::Config::HTTP)
    req.parse(StringIO.new(headers.join("\r\n")+"\r\n\r\n{}"))
    res=WEBrick::HTTPResponse.new(WEBrick::Config::HTTP)
    @service.call(req,res)
    [res.status,JSON.parse(res.body),res["Set-Cookie"]]
  end

  def test_renewal_scope_expiry_and_logout
    status,auth,header=call("entrar",key:@key)
    assert_equal 200,status
    assert_includes header,"; Secure"
    assert_includes header,"HttpOnly"
    assert_includes header,"SameSite=Strict"
    refute_includes header,"Max-Age"
    refute_includes header,"Expires"
    refute_equal @key,auth.fetch("clave")
    digest=Digest::SHA256.hexdigest(auth["clave"])
    cookie=header.split(";").first
    assert_equal @person,@service.actor(digest)
    assert_equal @scope,auth["espacio"]
    assert_equal auth,call("continuar",cookie:cookie)[1]
    assert_equal 401,call("continuar",tab:SecureRandom.hex(16),cookie:cookie)[0]
    assert_equal 401,call("entrar",key:@key,origin:"https://otro.invalid")[0]
    assert_equal 401,call("continuar",cookie:cookie,origin:nil)[0]
    assert_equal 401,call("entrar",key:auth["clave"])[0]
    assert_equal 200,call("salir",cookie:cookie)[0]
    assert_nil @service.actor(digest)
    assert_equal 401,call("continuar",cookie:cookie)[0]
    _,next_login,header=call("entrar",key:@key)
    Time.stub(:now,Time.now+WebSessions::IDLE_SECONDS+1) do
      assert_nil @service.actor(Digest::SHA256.hexdigest(next_login["clave"]))
      assert_equal 401,call("continuar",cookie:header.split(";").first)[0]
    end
  end
  def test_survives_restart_renews_activity_and_enforces_absolute_expiry
    now=Time.now
    _,auth,header=call("entrar",key:@key)
    digest=Digest::SHA256.hexdigest(auth.fetch("clave"))
    @service=WebSessions.new({@scope=>@person},target:@target)
    Time.stub(:now,now+20*3600) { assert_equal @person,@service.actor(digest) }
    Time.stub(:now,now+30*3600) { assert_equal 200,call("continuar",cookie:header.split(";").first)[0] }
    (2..7).each do |day|
      Time.stub(:now,now+day*23*3600) { assert_equal @person,@service.actor(digest) }
    end
    Time.stub(:now,now+WebSessions::MAX_SECONDS+1) { assert_nil @service.actor(digest) }
    db=Database.new(@target)
    refute_includes db.rows("SELECT * FROM browser_sessions").to_json,auth.fetch("clave")
    db.close
  end

  def test_removed_credential_invalidates_session
    _,auth,header=call("entrar",key:@key)
    @service=WebSessions.new({},target:@target)
    assert_nil @service.actor(Digest::SHA256.hexdigest(auth.fetch("clave")))
    assert_equal 401,call("continuar",cookie:header.split(";").first)[0]
  end

end
