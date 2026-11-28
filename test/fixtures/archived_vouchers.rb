# Minimal synthetic publication matching the voucher archive reader.
module ArchivedVoucherFixture
  CUT="2026-11-27T11:18:41-06:00"
  def self.seed(db,location:"Sala de ensayo",opening_snapshot:nil)
    amount=db.postgres ? "numeric(19,4)" : "text"
    json=db.postgres ? "jsonb" : "text"
    manifest=opening_snapshot || "manifest-ensayo"
    unless opening_snapshot
      db.rows("CREATE TABLE pilot_opening(singleton boolean PRIMARY KEY,snapshot text,center_code text)")
      db.rows("INSERT INTO pilot_opening VALUES(true,?,'10')",manifest)
    end
    db.rows("CREATE TABLE pilot_biblio_publicacion(location text PRIMARY KEY,manifest text,archive_snapshot text,restore_identity text)")
    db.rows("INSERT INTO pilot_biblio_publicacion VALUES(?,?,'archivo-ensayo','restauracion-ensayo')",location,manifest)
    db.rows("CREATE TABLE pilot_hist_vales_publicacion(location text PRIMARY KEY,manifest text,archive_snapshot text,restore_identity text,corte text,filas integer,sha256 text,controls #{json})")
    db.rows("INSERT INTO pilot_hist_vales_publicacion VALUES(?,?,'archivo-ensayo','restauracion-ensayo',?,53,?,'{}')",location,manifest,CUT,"f"*64)
    db.rows(<<~SQL)
      CREATE TABLE pilot_hist_vales_clientes(
        location text,registro text,albaran_emision bigint,numdoc_emision bigint,tipo_vale text,tipo_documento text,
        fecha_documento_emision date,fecha_alta date,fecha_vencimiento date,importe_firmado_emision #{amount},
        albaran_origen bigint,vinculo_origen text,fecha_aplicacion date,albaran_aplicacion bigint,vinculo_aplicacion text,
        pago_menciona_vale boolean,vencimiento_al_corte text,numdoc_origen bigint,tipo_documento_origen text,fecha_documento_origen date,
        importe_firmado_origen #{amount},numdoc_aplicacion bigint,tipo_documento_aplicacion text,fecha_documento_aplicacion date,
        importe_firmado_aplicacion #{amount}, PRIMARY KEY(location,registro,albaran_emision))
    SQL
    insert="INSERT INTO pilot_hist_vales_clientes VALUES("+Array.new(25,"?").join(",")+")"
    53.times do |i|
      history=i==1
      relative=%w[anterior posterior mismo_dia sin_fecha][i%4]
      expiry={"anterior"=>"2026-11-26","posterior"=>"2026-11-28","mismo_dia"=>"2026-11-27"}[relative]
      origin=["misma_sucursal","sin_referencia","otra_sucursal","documento_no_localizado"][i%4]
      prior=origin=="sin_referencia" ? nil : 8201+i
      db.rows(insert,location,history ? "historico" : "actual",7001+i,i<2 ? 42 : 1000+i,"V",i.even? ? "VD" : "VA",
        "2026-06-01","2026-06-01",expiry,i==0 ? "-10.1250" : i==1 ? "125.4000" : nil,prior,origin,
        history ? "2026-09-15" : nil,history ? 8102 : nil,history ? "misma_sucursal" : "sin_referencia",
        history ? 1 : 0,relative,prior && 50+i,prior && "CN",prior && "2026-05-01",prior && "22.2500",
        history ? 100 : nil,history ? "CN" : nil,history ? "2026-09-15" : nil,history ? "140.5000" : nil)
    end
    return unless db.postgres
    db.rows("CREATE TABLE pilot_hist_publicacion(singleton boolean PRIMARY KEY,snapshot text,location text,inicio text,fin text,controles jsonb)")
    db.rows("INSERT INTO pilot_hist_publicacion VALUES(true,'manifest-ensayo',?,'2025-01-01','2026-11-27',?)",location,JSON.generate("detalle_conciliado"=>{}))
    db.rows("CREATE TABLE pilot_hist_documentos(albaran text PRIMARY KEY,folio text,tipo text,dia text,importe text)")
    db.rows("CREATE TABLE pilot_hist_partidas(albaran text,linea text,articulo text,titulo text,cantidad text,precio text,descuento text,importe text)")
    [["7001","42","VD · Vale","2026-06-01","-10.1250"],["7002","42","VA · Vale","2026-06-01","125.4000"],
      ["8201","50","CN · Venta","2026-05-01","22.2500"],["8102","100","CN · Venta","2026-09-15","140.5000"]].each do |row|
      db.rows("INSERT INTO pilot_hist_documentos VALUES(?,?,?,?,?)",*row)
    end
  end
end
