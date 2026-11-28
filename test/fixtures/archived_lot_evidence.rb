module ArchivedLotEvidenceFixture
  def self.seed(db,location:,snapshot:,restore:,archive:,references:,returns:)
    schema=db.postgres ? "public." : ""
    db.rows("CREATE TABLE #{schema}pilot_hist_lotes_evidencia_publicacion(location text PRIMARY KEY,manifest text,restauracion text,archive_snapshot text,huella text,publicado text)")
    db.rows("CREATE TABLE #{schema}pilot_hist_lotes_referencias(location text,lote bigint,referencia_original text,PRIMARY KEY(location,lote))")
    db.rows("CREATE TABLE #{schema}pilot_hist_lotes_devoluciones(location text,lote bigint,linea bigint,albaran text,partida text,proveedor text,articulo text,unidades bigint,abonadas bigint,fecha text,PRIMARY KEY(location,lote,linea))")
    db.rows("INSERT INTO #{schema}pilot_hist_lotes_evidencia_publicacion VALUES(?,?,?,?,?,?)",location,snapshot,restore,archive,"d"*64,"2026-11-27")
    references.each{|lot,ref|db.rows("INSERT INTO #{schema}pilot_hist_lotes_referencias VALUES(?,?,?)",location,lot,ref)}
    returns.each do |row|
      db.rows("INSERT INTO #{schema}pilot_hist_lotes_devoluciones VALUES(?,?,?,?,?,?,?,?,?,?)",location,*row.values_at(*%w[lote linea albaran partida proveedor articulo unidades abonadas fecha]))
    end
  end
end
