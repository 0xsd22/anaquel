require "json"

module WarehouseTimelineFixture
  BASE=9_007_199_254_740_993
  CUTOFF="2026-01-03T07:00:00-06:00"

  def self.publish(db,location:,article:)
    db.rows("CREATE TABLE pilot_opening(singleton boolean PRIMARY KEY,snapshot text,center_code text)")
    db.rows("CREATE TABLE pilot_biblio_publicacion(location text PRIMARY KEY,manifest text,archive_snapshot text,restore_identity text)")
    db.rows("CREATE TABLE pilot_hist_movimientos_publicacion(location text PRIMARY KEY,manifest text,archive_snapshot text,restore_identity text,controls text)")
    db.rows(<<~SQL)
      CREATE TABLE pilot_hist_movimientos_almacen(location text,articulo text,codigo bigint,fecha timestamp,
        tipo_mov text,operacion text,afecta_stock integer,cantidad integer,cantidad_total integer,saldo integer,
        reservado integer,documento bigint,tipo_doc text,fecha_documento timestamp,variacion bigint,operador text,
        PRIMARY KEY(location,codigo))
    SQL
    ids=[location,"a"*64,"b"*64,"restauracion-de-prueba"]
    db.rows("INSERT INTO pilot_opening VALUES(TRUE,?,'10')",ids[1])
    db.rows("INSERT INTO pilot_biblio_publicacion VALUES(?,?,?,?)",*ids)
    db.rows("INSERT INTO pilot_hist_movimientos_publicacion VALUES(?,?,?,?,?)",*ids,JSON.generate("corte"=>CUTOFF))
    saldo=1
    52.times do |i|
      fecha=i.zero? ? "2026-01-01 00:00:00.000" : "2026-01-02 23:59:59.997"
      delta=i.even? ? 2 : -3
      saldo+=delta
      doc=i.zero? ? nil : BASE+100+i
      db.rows("INSERT INTO pilot_hist_movimientos_almacen VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        location,article,BASE+i,fecha,"A","X",1,delta.abs,delta.abs+1,saldo,0,
        doc,doc && "CN",doc && fecha,i.zero? ? nil : delta,i.even? ? "OP-PRUEBA" : nil)
    end
  end
end
