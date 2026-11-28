require_relative "global_worker"
require_relative "salud_cola"

module Fiscal
  # The operator enqueues a signed test sale. Polling an uncertain result never
  # creates a new sale, submits another stamp, or requests a cancellation.
  class Queue
    JOBS="fiscal_test_jobs"
    KEY="sale"
    LEASE_SECONDS=180
    CANCEL_PENDING=%w[cancelacion_por_verificar cancelacion_solicitada cancelacion_en_proceso].freeze

    def initialize(db,worker,clock: -> { Time.now.utc })
      @db,@worker,@clock=db,worker,clock
    end
    class CoreSchemaPending < StandardError; end

    def setup(wait:true)
      @db.with_schema_setup(wait:wait) do
        unless %w[sales refunds invoice_requests].all?{|table|GlobalWorker.table?(@db,table)}
          raise CoreSchemaPending,"Falta preparar la base de datos de Anaquel."
        end
        # SQLite permits creating a foreign key to a column that does not exist.
        @db.rows("SELECT s.id,r.id,q.id FROM sales s CROSS JOIN refunds r CROSS JOIN invoice_requests q LIMIT 0")
        self.class.setup_schema(@db)
      end
    rescue Database::SchemaSetupBusy
      raise CoreSchemaPending,"Anaquel está preparando la base de datos."
    end
    def self.setup_schema(db)
      Worker.setup_schema(db)
      db.rows(<<~SQL)
        CREATE TABLE IF NOT EXISTS fiscal_test_jobs (
          sale TEXT PRIMARY KEY REFERENCES fiscal_test_invoices(sale),
          objetivo TEXT NOT NULL, next_at TEXT, claim TEXT, expires TEXT, attempts INTEGER NOT NULL,
          last_result TEXT NOT NULL
        )
      SQL
      db.rows("CREATE INDEX IF NOT EXISTS fiscal_jobs_due ON fiscal_test_jobs(next_at,sale)")
      CreditWorker.setup_schema(db)
      GlobalWorker.setup_schema(db)
    end
    def enqueue(sale)
      @db.transaction { enqueue_in_transaction(sale) }
    end
    def enqueue_in_transaction(sale)
      invoice=@worker.record(sale,true)
      unless %w[preparado timbrado_pendiente timbrado_por_verificar].include?(invoice["state"]) || CANCEL_PENDING.include?(invoice["state"])
        return {"estado"=>invoice["state"]}
      end
      objetivo=CANCEL_PENDING.include?(invoice["state"]) ? "seguimiento" : "timbrado"
      @db.rows(<<~SQL,sale,objetivo,@clock.call.iso8601(6))
        INSERT INTO #{self.class::JOBS}(#{self.class::KEY},objetivo,next_at,attempts,last_result) VALUES(?,?,?,0,'en_cola')
        ON CONFLICT(#{self.class::KEY}) DO UPDATE SET objetivo=excluded.objetivo,next_at=excluded.next_at,claim=NULL,expires=NULL,attempts=0,last_result='en_cola'
        WHERE #{self.class::JOBS}.next_at IS NULL OR #{self.class::JOBS}.objetivo<>excluded.objetivo
      SQL
      {"estado"=>"en_cola"}
    end
    def reserve
      @db.transaction do
        now=@clock.call
        lock=@db.postgres ? " FOR UPDATE SKIP LOCKED" : ""
        job=@db.one("SELECT #{self.class::KEY},attempts FROM #{self.class::JOBS} WHERE next_at<=? AND (expires IS NULL OR expires<=?) ORDER BY next_at,#{self.class::KEY} LIMIT 1"+lock,now.iso8601(6),now.iso8601(6))
        next unless job
        claim=SecureRandom.uuid
        @db.rows("UPDATE #{self.class::JOBS} SET claim=?,expires=?,attempts=attempts+1 WHERE #{self.class::KEY}=?",claim,(now+LEASE_SECONDS).iso8601(6),job[self.class::KEY])
        job.merge("claim"=>claim)
      end
    end
    def process_one
      job=reserve
      return unless job
      sale=job.fetch(self.class::KEY)
      retry_in=nil
      begin
        invoice=@worker.record(sale)
        state=case invoice.fetch("state")
        when "preparado"
          @worker.stamp(sale).fetch("state")
        when "timbrado_pendiente","timbrado_por_verificar"
          @worker.stamp(sale,recover_only:true).fetch("state")
        when *CANCEL_PENDING
          @worker.status(sale).fetch("state")
        else
          invoice.fetch("state")
        end
        retry_in=60 if CANCEL_PENDING.include?(state)
      rescue StandardError => e
        # Untrusted XML and SOAP bodies must never be copied into service logs.
        state=e.is_a?(ProviderError) ? "pac_#{e.code}" : "consulta_pendiente"
        retry_in=[15*(2**[job.fetch("attempts"),6].min),900].min
      end
      due=retry_in && (@clock.call+retry_in).iso8601(6)
      saved=@db.rows("UPDATE #{self.class::JOBS} SET claim=NULL,expires=NULL,next_at=?,last_result=? WHERE #{self.class::KEY}=? AND claim=? RETURNING #{self.class::KEY}",due,state,sale,job.fetch("claim"))
      return {"estado"=>"reserva_vencida"} if saved.empty?
      {"estado"=>state,"proxima_revision"=>due}
    end
    def summary
      @db.rows("SELECT last_result AS estado,COUNT(*) AS trabajos,MIN(next_at) AS siguiente FROM #{self.class::JOBS} GROUP BY last_result ORDER BY last_result")
    end
  end

  class CreditQueue < Queue
    JOBS="fiscal_test_credit_jobs"
    KEY="refund"
  end

  class GlobalQueue < Queue
    JOBS="fiscal_test_global_jobs"
    KEY="global_id"

    def process_one
      super if available?
    end

    def summary
      available? ? super : []
    end

    private

    def available?
      @installed ||= GlobalWorker.table?(@db,JOBS)
    end
  end

  class DocumentQueues
    def initialize(*queues)
      @queues=queues
    end

    def summary
      @queues.flat_map(&:summary).group_by { |row| row.fetch("estado") }.sort.map do |state,rows|
        {"estado"=>state,"trabajos"=>rows.sum { |row| row.fetch("trabajos") },"siguiente"=>rows.map { |row| row["siguiente"] }.compact.min}
      end
    end

    def process_one
      available=@queues
      @queues=available.rotate
      available.each do |queue|
        result=queue.process_one
        return result if result
      end
      nil
    end
  end
end

if $PROGRAM_NAME==__FILE__
  File.umask(0077)
  ENV["TZ"]=ENV.fetch("ANAQUEL_ZONA","America/Mexico_City")
  mode,sale=ARGV
  if mode=="salud" && ARGV.size==1
    ready=Fiscal::QueueHealth.probe
    puts JSON.generate(servicio:Fiscal::QueueHealth::SERVICE,estado:ready ? "listo" : "no_disponible")
    exit(ready ? 0 : 1)
  end
  abort "Uso: cola.rb encolar VENTA | una-vez | servir | resumen | salud" unless (mode=="encolar" && ARGV.size==2) || (%w[una-vez servir resumen].include?(mode) && ARGV.size==1)
  begin
    if mode=="servir"
      stop=false
      %w[INT TERM].each{|sig|trap(sig){stop=true}}
      health=Fiscal::QueueHealth.new
      port=Fiscal::QueueHealth.port
      health.start(port,ENV["FISCAL_HEALTH_BIND"] || ENV["BIND"] || "127.0.0.1") if port
    end
    target=ENV.fetch("ANAQUEL_PAC_TEST_DATABASE")
    raise ArgumentError,"Configure la base de ensayo" if target.strip.empty?
    db=Database.new(target)
    pac=if %w[una-vez servir].include?(mode)
      user=ENV.fetch("SF_TEST_USER")
      password=ENV.fetch("SF_TEST_PASSWORD")
      raise ArgumentError,"Configure el acceso de ensayo" if user.strip.empty? || password.strip.empty?
      Fiscal::TestPac.new(Fiscal::TestSoap.new(user,password))
    end
    queue=Fiscal::Queue.new(db,Fiscal::Worker.new(db,pac,ENV.fetch("SF_TEST_ISSUER"),ENV.fetch("SF_TEST_RECIPIENT")))
    if mode=="servir"
      until stop
        begin
          queue.setup(wait:false)
          break
        rescue Fiscal::Queue::CoreSchemaPending
          health.waiting_for_schema
          sleep(1) unless stop
        end
      end
    else
      queue.setup
    end
    credit=Fiscal::CreditQueue.new(db,Fiscal::CreditWorker.new(db,pac,ENV.fetch("SF_TEST_ISSUER"),ENV.fetch("SF_TEST_RECIPIENT")))
    global=Fiscal::GlobalQueue.new(db,Fiscal::GlobalWorker.new(db,pac))
    all=Fiscal::DocumentQueues.new(queue,credit,global)
    case mode
    when "encolar" then puts JSON.generate(queue.enqueue(sale))
    when "una-vez" then puts JSON.generate(all.process_one || {"estado"=>"sin_trabajos"})
    when "resumen" then puts JSON.generate(all.summary)
    when "servir"
      $stdout.sync=true
      until stop
        result=health.poll(all)
        result ? puts(JSON.generate(result)) : sleep(2)
      end
    end
  rescue StandardError=>e
    warn "Error del servicio fiscal de ensayo (#{e.class})."
    exit 1
  ensure
    health&.stop
    db&.close
  end
end
