require "minitest/autorun"
require "tmpdir"
require_relative "../fiscal/cola"

class FiscalQueueHealthTest < Minitest::Test
  Request=Struct.new(:path,:request_method)
  Response=Struct.new(:status,:body,:headers) { def []=(key,value); headers[key]=value; end }
  Reply=Struct.new(:code,:body)

  def setup
    @now=0.0
    @health=Fiscal::QueueHealth.new(clock: -> { @now })
    @db=Database.new(":memory:")
    @db.setup
    @queue=Fiscal::Queue.new(@db,nil)
    @queue.setup
  end

  def teardown
    @db.close
  end

  def response(path="/health",method="GET")
    res=Response.new(nil,nil,{})
    @health.respond(Request.new(path,method),res)
    assert_equal "no-store",res.headers["Cache-Control"]
    res
  end

  def assert_health(code,state)
    res=response
    assert_equal code,res.status
    assert_equal({"servicio"=>"cola_fiscal_ensayo","estado"=>state},JSON.parse(res.body))
    assert_equal(code==200,Fiscal::QueueHealth.ready_reply?(Reply.new(code.to_s,res.body)))
  end

  def test_only_a_recent_completed_poll_in_this_process_is_ready
    assert_health 503,"iniciando"
    @now=Fiscal::QueueHealth::MAX_AGE
    assert_health 503,"ciclo_vencido"
    assert_nil @health.poll(@queue)
    assert_health 200,"listo"
    # Poll blocked in another thread. The HTTP reader remains responsive.
    entered=::Queue.new;release=::Queue.new
    waiting=Object.new
    waiting.define_singleton_method(:process_one){entered << true;release.pop}
    thread=Thread.new { @health.poll(waiting) }
    entered.pop
    @now+=Fiscal::QueueHealth::MAX_AGE-1
    assert_health 200,"listo"
    @now+=1
    assert_health 503,"ciclo_vencido"
    release << true
    thread.value
    assert_health 200,"listo"
  ensure
    if thread&.alive?
      release << true
      thread.join
    end
  end

  def test_failed_database_poll_drops_readiness_without_public_error_data
    @health.poll(@queue)
    @db.rows("DROP TABLE fiscal_test_jobs")
    assert_raises(SQLite3::SQLException) { @health.poll(@queue) }
    assert_health 503,"error_de_ciclo"
    @queue.setup
    assert_nil @health.poll(@queue)
    assert_health 200,"listo"
    unexpected=response("/otra/ruta-privada")
    assert_equal 404,unexpected.status
    refute_includes unexpected.body,"privada"
    assert_equal 405,response("/health","POST").status
  end

  def test_waiting_for_web_setup_is_not_a_completed_poll
    @health.waiting_for_schema
    assert_health 503,"esperando_esquema"
    @now+=Fiscal::QueueHealth::MAX_AGE
    assert_health 503,"ciclo_vencido"
    @health.waiting_for_schema
    assert_health 503,"esperando_esquema"
    assert_nil @health.poll(@queue)
    assert_health 200,"listo"
  end

  def test_probe_rejects_web_health_malformed_or_stale_responses
    [Reply.new("200",'{"ok":true}'),Reply.new("200","[]"),Reply.new("200","error de transporte"),
      Reply.new("503",'{"servicio":"cola_fiscal_ensayo","estado":"listo"}')].each do |reply|
      refute Fiscal::QueueHealth.ready_reply?(reply)
    end
    assert_nil Fiscal::QueueHealth.port({})
    assert_equal 8080,Fiscal::QueueHealth.port({"PORT"=>"8080"})
    assert_equal 9341,Fiscal::QueueHealth.port({"FISCAL_HEALTH_PORT"=>"9341","PORT"=>"8080"})
    assert_raises(ArgumentError){Fiscal::QueueHealth.port({"PORT"=>"65536"})}
  end

  def test_worker_rejects_invalid_configuration_and_unrelated_schema_errors_before_polling
    require "timeout"
    Dir.mktmpdir("anaquel-fiscal-inicio-") do |dir|
      path=File.join(dir,"estado.sqlite")
      env={"PORT"=>nil,"FISCAL_HEALTH_PORT"=>nil,"ANAQUEL_PAC_TEST_DATABASE"=>path,"SF_TEST_ISSUER"=>"emisor",
        "SF_TEST_RECIPIENT"=>"receptor","SF_TEST_USER"=>"usuario","SF_TEST_PASSWORD"=>"clave-sintetica"}
      run=lambda do
        output=File.join(dir,"salida")
        pid=spawn(env,RbConfig.ruby,File.expand_path("../fiscal/cola.rb",__dir__),"servir",out:output,err:[:child,:out])
        begin
          _,status=Timeout.timeout(4){Process.wait2(pid)}
          pid=nil
          assert_equal 1,status.exitstatus
          err=File.read(output)
          assert_includes err,"Error del servicio fiscal"
          refute_includes err,path
          refute_includes err,"clave-sintetica"
        ensure
          if pid
            Process.kill("KILL",pid) rescue nil
            Process.wait(pid) rescue nil
          end
        end
      end
      env["SF_TEST_USER"]=" "
      run.call
      env["SF_TEST_USER"]="usuario"
      env["SF_TEST_ISSUER"]=" "
      run.call
      env["SF_TEST_ISSUER"]="emisor"
      malformed=Database.new(File.join(dir,"nucleo-invalido.sqlite"))
      malformed.rows("CREATE TABLE sales(id TEXT PRIMARY KEY)")
      malformed.rows("CREATE TABLE refunds(id TEXT PRIMARY KEY)")
      malformed.rows("CREATE TABLE invoice_requests(unrelated TEXT)")
      malformed.close
      env["ANAQUEL_PAC_TEST_DATABASE"]=File.join(dir,"nucleo-invalido.sqlite")
      run.call
      env["ANAQUEL_PAC_TEST_DATABASE"]=path
      db=Database.new(path);db.setup
      db.rows("DROP TABLE IF EXISTS fiscal_test_jobs")
      db.rows("CREATE TABLE fiscal_test_jobs(unrelated integer)")
      db.close
      run.call
    end
  end

  def test_term_while_waiting_for_core_is_a_clean_exit_without_fiscal_tables
    require "timeout"
    Dir.mktmpdir("anaquel-fiscal-espera-") do |dir|
      path=File.join(dir,"vacia.sqlite")
      env={"PORT"=>nil,"FISCAL_HEALTH_PORT"=>nil,"ANAQUEL_PAC_TEST_DATABASE"=>path,"SF_TEST_ISSUER"=>"emisor",
        "SF_TEST_RECIPIENT"=>"receptor","SF_TEST_USER"=>"usuario","SF_TEST_PASSWORD"=>"clave-sintetica"}
      pid=spawn(env,RbConfig.ruby,File.expand_path("../fiscal/cola.rb",__dir__),"servir",out:File::NULL,err:[:child,:out])
      begin
        Timeout.timeout(5){sleep 0.02 until File.exist?(path)}
        Process.kill("TERM",pid)
        _,status=Timeout.timeout(4){Process.wait2(pid)}
        pid=nil
        assert_predicate status,:success?
        db=Database.new(path)
        assert_empty db.rows("SELECT name FROM sqlite_master WHERE type='table'")
      ensure
        if pid
          Process.kill("KILL",pid) rescue nil
          Process.wait(pid) rescue nil
        end
        db&.close
      end
    end
  end

  if ENV["ANAQUEL_ENSAYO_SALUD_HTTP"]=="1"
    def test_running_worker_uses_real_loopback_health_and_stops_on_database_failure
      require "socket"
      require "open3"
      require "timeout"
      Dir.mktmpdir("anaquel-salud-fiscal-") do |dir|
        path=File.join(dir,"ensayo.sqlite")
        db=Database.new(path)
        socket=TCPServer.new("127.0.0.1",0)
        number=socket.local_address.ip_port
        socket.close
        env={"FISCAL_HEALTH_PORT"=>number.to_s,"FISCAL_HEALTH_BIND"=>"127.0.0.1","ANAQUEL_PAC_TEST_DATABASE"=>path,
          "SF_TEST_ISSUER"=>"AAA010101AAA","SF_TEST_RECIPIENT"=>"XAXX010101000","SF_TEST_USER"=>"ensayo","SF_TEST_PASSWORD"=>"clave-sintetica"}
        cli=File.expand_path("../fiscal/cola.rb",__dir__)
        probe_env=env.select{|k,_| k.start_with?("FISCAL_HEALTH_")}
        file=File.join(dir,"trabajador.log")
        pid=spawn(env,RbConfig.ruby,cli,"servir",out:file,err:[:child,:out])
        begin
          Timeout.timeout(10) do
            loop do
              begin
                r=Net::HTTP.new("127.0.0.1",number,nil).get("/health")
                break if r.code=="503" && JSON.parse(r.body)["estado"]=="esperando_esquema"
              rescue Errno::ECONNREFUSED
              end
              sleep 0.1
            end
          end
          assert_empty db.rows("SELECT name FROM sqlite_master WHERE type='table'")
          db.setup
          Timeout.timeout(10) do
            loop do
              _,_,status=Open3.capture3(probe_env,RbConfig.ruby,cli,"salud")
              break if status.success?
              sleep 0.1
            end
          end
          raw=Net::HTTP.new("127.0.0.1",number,nil).get("/health")
          assert_equal "200",raw.code
          assert_equal({"servicio"=>"cola_fiscal_ensayo","estado"=>"listo"},JSON.parse(raw.body))
          db.rows("DROP TABLE fiscal_test_jobs")
          _,status=Timeout.timeout(10){Process.wait2(pid)}
          pid=nil
          assert_equal 1,status.exitstatus
          output,_,status=Open3.capture3(probe_env,RbConfig.ruby,cli,"salud")
          refute status.success?
          assert_equal "no_disponible",JSON.parse(output)["estado"]
          log=File.read(file)
          refute_includes log,path
          refute_includes log,env["SF_TEST_PASSWORD"]
          refute_includes log,"fiscal_test_jobs"
        ensure
          if pid
            Process.kill("TERM",pid) rescue nil
            Process.wait(pid) rescue nil
          end
          db.close
        end
      end
    end
  end
end
