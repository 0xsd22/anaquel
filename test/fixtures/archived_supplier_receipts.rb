# Synthetic publication shared by the API and browser tests.
module ArchivedSupplierReceiptFixture
  def self.seed(db,location:"Sala de ensayo")
    schema=db.postgres ? "public." : ""
    amount=db.postgres ? "numeric(16,4)" : "text"
    rate=db.postgres ? "numeric(5,2)" : "text"
    date=db.postgres ? "timestamp(3) without time zone" : "text"
    db.rows("CREATE TABLE #{schema}pilot_opening(singleton boolean PRIMARY KEY,snapshot text,center_code text)")
    db.rows("INSERT INTO #{schema}pilot_opening VALUES(true,'test-manifest','10')")
    db.rows("CREATE TABLE #{schema}pilot_distributor_publication(location text PRIMARY KEY,manifest text,archive_snapshot text,restore_identity text)")
    db.rows("CREATE TABLE #{schema}pilot_hist_entregas_publicacion(location text PRIMARY KEY,manifest text,archive_snapshot text,restore_identity text,controls #{db.postgres ? 'jsonb' : 'text'},published_at text)")
    db.rows("CREATE TABLE #{schema}pilot_hist_entregas_proveedor(location text,albaran bigint,proveedor text,proveedor_nombre text,referencia text,fecha #{date},fecha_alta #{date},tipo text,tipo_doc text,tipo_stock text,tipo_precio text,divisa text,divisa_nombre text,importe #{amount},gastos #{amount},descuento #{rate},PRIMARY KEY(location,albaran))")
    db.rows("CREATE TABLE #{schema}pilot_hist_entregas_partidas(location text,albaran bigint,linea integer,articulo text,descripcion text,documentadas integer,recibidas integer,tipo_stock text,tipo_precio text,precio #{amount},precio_ext #{amount},descuento #{rate},iva #{rate},pvp #{amount},PRIMARY KEY(location,albaran,linea))")
    db.rows("INSERT INTO #{schema}pilot_distributor_publication VALUES(?,'test-manifest','test-archive','test-restore')",location)
    db.rows("INSERT INTO #{schema}pilot_hist_entregas_publicacion VALUES(?,'test-manifest','test-archive','test-restore',?,?)",location,JSON.generate("corte"=>"2026-11-27T11:18:41-06:00"),"2026-11-27")
    db.rows("INSERT INTO books VALUES('archived-sku','9780306406157','ARC-001','Catálogo del ensayo','',300,NULL)")
    headers=[[7001,"0042","Editorial del ensayo","000009","2025-11-20 16:45:12.250","A","D","205.4321"],
             [7002,"0042","Editorial del ensayo","000009","2025-11-19 23:59:59.999","F","F",nil],
             [7003,"0007",nil,nil,nil,nil,"C","-7.0050"]]
    headers.each do |id,provider,name,reference,when_,type,mode,value|
      db.rows("INSERT INTO #{schema}pilot_hist_entregas_proveedor VALUES(?,?,?,?,?,?,?,'R',?,?,?,NULL,NULL,?,NULL,?)",location,id,provider,name,reference,when_,when_,type,mode,"V",value,"0.00")
    end
    52.times do |idx|
      n=idx+1
      db.rows("INSERT INTO #{schema}pilot_hist_entregas_partidas VALUES(?,7001,?,'archived-sku',?,2,1,'D','C','11.2345','0.0000','2.50','0.00','19.9999')",location,n,"Título impreso "+n.to_s)
    end
    db.rows("INSERT INTO #{schema}pilot_hist_entregas_partidas VALUES(?,7002,1,'sin-ficha','Sólo registro original',2,0,'F',NULL,NULL,NULL,NULL,NULL,NULL)",location)
    db.rows("INSERT INTO #{schema}pilot_hist_entregas_partidas VALUES(?,7002,2,'sin-ficha','Cantidades sin confirmar',NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL)",location)
  end
end
