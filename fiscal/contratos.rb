require_relative "solucion_factible"

if __FILE__==$PROGRAM_NAME
  # Read WSDL only. The constructed sample envelopes do not leave this process.
  soap=Fiscal::TestSoap.new("prueba-local","prueba-local")
  uuid="00000000-0000-4000-8000-000000000000"
  checks={"timbrar"=>{"cfdi"=>"","zip"=>"false"},"buscar"=>{"parametros"=>{"uuid"=>uuid,"emisorRFC"=>"AAA010101AAA"}},
          "cancelarAsincrono"=>{"uuid"=>uuid+"|02|","rfcEmisor"=>"AAA010101AAA"},
          "getStatusCancelacionAsincrona"=>{"consulta"=>uuid}}
  checks.each do |op,params|
    service,_,_,action=soap.request_parts(op,params)
    puts "#{service} · #{op} · #{action}"
  end
end
