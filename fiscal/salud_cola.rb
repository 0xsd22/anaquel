require "json"
require "net/http"
require "webrick"

module Fiscal
  class QueueHealth
    SERVICE="cola_fiscal_ensayo"
    MAX_AGE=180

    def initialize(clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @clock=clock
      @started=@clock.call
      @mutex=Mutex.new
      @failed=false
      @last_poll=nil
    end

    def waiting_for_schema
      @mutex.synchronize { @schema_wait=@clock.call }
    end

    # A completed reserve on an empty queue is a successful database transaction.
    def poll(queue)
      result=queue.process_one
      @mutex.synchronize { @last_poll=@clock.call; @schema_wait=nil; @failed=false }
      result
    rescue StandardError
      @mutex.synchronize { @failed=true }
      raise
    end

    def state
      @mutex.synchronize do
        return "error_de_ciclo" if @failed
        return "ciclo_vencido" if @clock.call-(@last_poll || @schema_wait || @started)>=MAX_AGE
        return "esperando_esquema" if @schema_wait
        @last_poll ? "listo" : "iniciando"
      end
    end

    def respond(req,res)
      res["Content-Type"]="application/json; charset=utf-8"
      res["Cache-Control"]="no-store"
      if req.path=="/health" && req.request_method=="GET"
        current=state
        res.status=current=="listo" ? 200 : 503
        res.body=JSON.generate(servicio:SERVICE,estado:current)
      else
        res.status=req.path=="/health" ? 405 : 404
        res["Allow"]="GET" if res.status==405
        res.body=JSON.generate(error:"Ruta no disponible")
      end
    end

    def start(port,bind)
      started=::Queue.new
      @server=WEBrick::HTTPServer.new(Port:port,BindAddress:bind,AccessLog:[],
        Logger:WEBrick::Log.new(File::NULL,WEBrick::Log::FATAL),StartCallback: -> { started << true })
      @server.mount_proc("/") { |req,res| respond(req,res) }
      @listener=Thread.new do
        begin
          @server.start
        ensure
          started << false
        end
      end
      raise IOError,"No se pudo iniciar la verificación fiscal" unless started.pop
    end

    def stop
      @server&.shutdown
      @listener&.join
    end

    def self.port(env=ENV)
      value=env["FISCAL_HEALTH_PORT"] || env["PORT"]
      return unless value
      port=Integer(value,10)
      raise ArgumentError,"Puerto de salud inválido" unless port.between?(1,65535)
      port
    end

    def self.ready_reply?(response)
      return false unless response && response.code=="200"
      value=JSON.parse(response.body)
      value.is_a?(Hash) && value["servicio"]==SERVICE && value["estado"]=="listo"
    rescue JSON::ParserError,TypeError
      false
    end

    # Probe the listener in the existing worker process, without opening its DB.
    def self.probe
      number=port
      return false unless number
      bind=ENV["FISCAL_HEALTH_BIND"] || ENV["BIND"] || "127.0.0.1"
      host={"0.0.0.0"=>"127.0.0.1","::"=>"::1"}.fetch(bind,bind)
      http=Net::HTTP.new(host,number,nil)
      http.open_timeout=2
      http.read_timeout=2
      http.max_retries=0
      ready_reply?(http.get("/health"))
    rescue StandardError
      false
    end
  end
end
