# Sólo datos sintéticos en SQLite temporal o en el contenedor desechable de staging.
require "tmpdir"
require File.join(ENV.fetch("ANAQUEL_APP_ROOT",File.expand_path("..",__dir__)),"fiscal/cola")

class QueueFixturePac
  UUID="EEEEEEEE-0000-4000-A000-000000000001"
  attr_reader :sends,:reads
  def initialize
    @sends=@reads=0
  end
  def stamp(xml)
    @sends+=1
    @original=xml
    raise Net::ReadTimeout
  end
  def recover(xml)
    @reads+=1
    raise "Original inesperado" unless xml==@original
    mark='<cfdi:Complemento><t:TimbreFiscalDigital xmlns:t="http://www.sat.gob.mx/TimbreFiscalDigital" UUID="'+UUID+'" SelloCFD="prueba"/></cfdi:Complemento>'
    [UUID,xml.sub("</cfdi:Comprobante>",mark+"</cfdi:Comprobante>"),"timbrado"]
  end
  def cancellation_status(_)
    [200,"<Acuse><UUID>"+UUID+"</UUID></Acuse>"]
  end
  def certificate_status(*)
    "cancelado"
  end
end

def rehearse_queue(target)
  db=Database.new(target)
  if db.postgres
    raise "Base inesperada" unless db.one("SELECT current_database() AS db")["db"]=="anaquel_fiscal_ensayo"
    raise "Se requiere una base desechable vacía" if db.one("SELECT to_regclass('public.sales')::text AS ventas")["ventas"]
  end
  db.setup
  db.rows("INSERT INTO shifts VALUES('t','prueba','Ensayo','2026',0,NULL,NULL)")
  db.rows("INSERT INTO sales VALUES('v','t','2026',1000)")
  db.rows("INSERT INTO payments VALUES('v','efectivo',1000)")
  pac=QueueFixturePac.new
  now=Time.now.utc
  new_queue=->(connection) do
    w=Fiscal::Worker.new(connection,pac,"AAA010101AAA","XAXX010101000")
    [Fiscal::Queue.new(connection,w,clock: ->{now}),w]
  end
  queue,worker=new_queue.call(db)
  queue.setup
  xml='<cfdi:Comprobante xmlns:cfdi="http://www.sat.gob.mx/cfd/4" Version="4.0" TipoDeComprobante="I" MetodoPago="PUE" FormaPago="01" Moneda="MXN" Total="10.00" Sello="prueba" Certificado="simulado" NoCertificado="prueba"><cfdi:Emisor Rfc="AAA010101AAA"/><cfdi:Receptor Rfc="XAXX010101000"/></cfdi:Comprobante>'
  worker.register("v",xml)
  raise "La preparación inició un envío" if queue.process_one
  queue.enqueue("v")
  other=Database.new(target)
  replacement,_=new_queue.call(other)
  # The first worker dies immediately after reserving its job.
  raise "Reserva compartida" unless queue.reserve && !replacement.process_one
  now+=Fiscal::Queue::LEASE_SECONDS+1
  result=replacement.process_one
  raise "No se registró la espera" unless result["proxima_revision"] && pac.sends==1
  queue.enqueue("v")
  raise "Se perdió el plazo de reintento" if queue.process_one
  now=Time.iso8601(result.fetch("proxima_revision"))+1
  raise "No se recuperó el timbre" unless queue.process_one.fetch("estado")=="timbrado"
  raise "Duplicación fiscal" unless !queue.process_one && pac.sends==1 && pac.reads==1
  row=worker.record("v")
  raise "Falta XML de respaldo" unless row["uuid"]==QueueFixturePac::UUID && Base64.strict_decode64(row["original_b64"])==xml && Base64.strict_decode64(row["stamped_b64"]).include?(row["uuid"])
  # Simulate an already requested cancellation. The queue may only poll its status.
  db.rows("UPDATE fiscal_test_invoices SET state='cancelacion_solicitada',reason='02' WHERE sale='v'")
  queue.enqueue("v")
  raise "Cancelación sin confirmar" unless replacement.process_one["estado"]=="cancelado" && worker.record("v")["ack_b64"] && !queue.process_one
  puts JSON.generate(envios:pac.sends,recuperaciones:pac.reads,acuse_guardado:true,reinicio_y_reserva:true,base:db.postgres ? "postgres" : "sqlite")
ensure
  other&.close
  db&.close
end

if __FILE__==$PROGRAM_NAME
  File.umask(0077)
  if (url=ENV["ANAQUEL_FISCAL_REHEARSAL_DATABASE"])
    abort "Se requiere Postgres de ensayo" unless url.start_with?("postgres://","postgresql://")
    rehearse_queue(url)
  else
    Dir.mktmpdir("anaquel-cola-"){|dir|rehearse_queue(File.join(dir,"cola.sqlite"))}
  end
end
