require_relative "../../historial_cobertura"

module InvoiceCoverageFixture
  def self.seed(db,location:)
    HistoricalInvoiceCoverage::SCHEMA.split(";").reject{|s|s.strip.empty?}.each{|q|db.rows(q)}
    db.rows("CREATE TABLE pilot_hist_publicacion(singleton BOOLEAN PRIMARY KEY,snapshot TEXT,location TEXT)")
    db.rows("CREATE TABLE pilot_opening(singleton BOOLEAN PRIMARY KEY,snapshot TEXT,center_code TEXT)")
    db.rows("INSERT INTO pilot_hist_publicacion VALUES(TRUE,?,?)","a"*64,location)
    db.rows("INSERT INTO pilot_opening VALUES(TRUE,?,'10')","a"*64)
    db.rows("INSERT INTO pilot_hist_cobertura_publicacion VALUES(?,?,?,?,?,?)",location,"a"*64,"2026-11-27","b"*64,"c"*64,4)
    [
      [1,"2026-02-03","F%C","12","-12.2500",nil,"sin_xml",0,nil],
      [2,"2026-02-03","FC","2","9.0000",nil,"por_revisar",2,nil],
      [3,"2026-01-17","FC","10","100.0000","00000000-0000-0000-0000-000000000ABC","verificada",1,"d"*64],
      [4,"2026-01-18","=3+3","1","1.0000",nil,"sin_xml",0,nil]
    ].each{|row|db.rows("INSERT INTO pilot_hist_cobertura_facturas VALUES(?,?,?,?,?,?,?,?,?,?)",location,*row)}
    db.rows("CREATE TABLE pilot_hist_xml_candidatos(archivo_sha TEXT,huella_xml TEXT,factura TEXT,procedencia TEXT,PRIMARY KEY(archivo_sha,huella_xml,factura))")
    db.rows("CREATE TABLE pilot_hist_xml_revision(archivo_sha TEXT,huella_xml TEXT,serie_xml TEXT,folio_xml TEXT,importe_xml TEXT,moneda_xml TEXT,resultado TEXT,PRIMARY KEY(archivo_sha,huella_xml))")
    [
      ["b"*64,"7"*64,"2","solo_serie_folio","FC","2","95.00","MXN","moneda_importe_difieren"],
      ["b"*64,"8"*64,"2","solo_uuid","FX","9","9.00","USD","serie_folio_difieren"],
      ["b"*64,"d"*64,"3","uuid_y_serie_folio","FC","10","100.00","MXN","uuid_serie_folio_importe"],
      ["e"*64,"5"*64,"2","solo_uuid","OTRA","8","99.00","MXN","serie_folio_difieren"]
    ].each do |zip,sha,invoice,source,*xml|
      db.rows("INSERT INTO pilot_hist_xml_candidatos VALUES(?,?,?,?)",zip,sha,invoice,source)
      db.rows("INSERT INTO pilot_hist_xml_revision VALUES(?,?,?,?,?,?,?)",zip,sha,*xml)
    end
  end
end
