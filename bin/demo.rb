require_relative "../demo/server"
require_relative "../demo/video"

File.umask(0077)
# The public demo cannot inherit external integration credentials or store data.
%w[DATABASE_URL ANAQUEL_ACTORES ANAQUEL_ARCHIVO_XML ANAQUEL_LANZADOR_LOCAL
   ANAQUEL_FACTURA_ENSAYO ANAQUEL_PAC_TEST_DATABASE].each{|name|ENV.delete(name)}
ENV.keys.grep(/\A(?:SF_|SAT_|PAC_)/).each{|name|ENV.delete(name)}
app=DemoServer.new(limit:Integer(ENV.fetch("ANAQUEL_DEMO_MAX_SESSIONS","30")),ttl:Integer(ENV.fetch("ANAQUEL_DEMO_TTL","86400")),root:ENV["ANAQUEL_DEMO_DATA_DIR"])
bind=ENV.fetch("BIND","127.0.0.1");port=Integer(ENV.fetch("PORT","9292"))
begin
  server=WEBrick::HTTPServer.new(Port:port,BindAddress:bind,AccessLog:[],Logger:WEBrick::Log.new($stderr,WEBrick::Log::WARN),MaxClients:30)
  server.mount_proc("/"){|req,res|app.call(req,res)}
  server.mount("/anaquel-demo.mp4",DemoVideo,File.expand_path("../demo/media/anaquel-demo.mp4",__dir__))
  %w[INT TERM].each{|signal|trap(signal){server.shutdown}}
  puts "Anaquel · Tu librería, en orden.\nDemo: http://#{bind}:#{port}"
  $stdout.flush
  server.start
ensure
  app.close
end
