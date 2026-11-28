require "date"
require_relative "table_order"
require_relative "book_filters"

module HistoricalInvoiceCoverage
  SCHEMA=<<~SQL.freeze
    CREATE TABLE IF NOT EXISTS pilot_hist_cobertura_publicacion (
      location TEXT PRIMARY KEY, manifest TEXT NOT NULL, corte TEXT NOT NULL, archivo_sha TEXT NOT NULL,
      facturas_sha TEXT NOT NULL, cabeceras INTEGER NOT NULL CHECK(cabeceras>=0)
    );
    CREATE TABLE IF NOT EXISTS pilot_hist_cobertura_facturas (
      location TEXT NOT NULL REFERENCES pilot_hist_cobertura_publicacion(location),
      factura BIGINT NOT NULL, fecha TEXT, serie TEXT, folio TEXT, importe_origen TEXT, uuid_origen TEXT,
      estado TEXT NOT NULL CHECK(estado IN ('sin_xml','por_revisar','verificada')),
      xml_candidatos INTEGER NOT NULL CHECK(xml_candidatos>=0), huella_verificada TEXT,
      PRIMARY KEY(location,factura),
      CHECK ((estado='sin_xml' AND xml_candidatos=0 AND huella_verificada IS NULL)
         OR (estado='por_revisar' AND xml_candidatos>0 AND huella_verificada IS NULL)
         OR (estado='verificada' AND xml_candidatos>0 AND LENGTH(huella_verificada)=64 AND huella_verificada IS NOT NULL))
    );
    CREATE INDEX IF NOT EXISTS pilot_hist_cobertura_fecha ON pilot_hist_cobertura_facturas(location,fecha DESC,factura DESC);
  SQL
  COVERAGE_STATES=%w[sin_xml por_revisar verificada].freeze
  COVERAGE_FIELDS=%w[factura fecha serie folio importe_origen uuid_origen estado xml_candidatos huella_verificada].freeze
  COVERAGE_ORDER={"factura"=>"factura","fecha"=>"fecha","serie"=>"serie","folio"=>"CAST(folio AS BIGINT)",
    "importe_origen"=>"CAST(importe_origen AS NUMERIC)","estado"=>"estado","uuid_origen"=>"uuid_origen","xml_candidatos"=>"xml_candidatos"}.freeze

  def invoice_coverage_marker
    return unless voucher_tables?("pilot_hist_cobertura_publicacion","pilot_hist_cobertura_facturas","pilot_hist_publicacion","pilot_opening")
    db.one(<<~SQL,location)
      SELECT c.corte,c.cabeceras,c.archivo_sha FROM pilot_hist_cobertura_publicacion c
      JOIN pilot_opening o ON o.singleton AND o.center_code='10' AND o.snapshot=c.manifest
      JOIN pilot_hist_publicacion h ON h.singleton AND h.snapshot=c.manifest AND h.location=c.location
      WHERE c.location=?
    SQL
  end

  def invoice_coverage_filters(query)
    fields=%w[estado q desde hasta limit offset ordenar direccion]
    raise Invalid,"Filtro de facturas desconocido." unless (query.keys-fields).empty?
    state=query.fetch("estado","pendientes")
    raise Invalid,"Estado de cobertura desconocido." unless (COVERAGE_STATES+%w[todas pendientes]).include?(state)
    where=["location=?"];args=[location]
    if state=="pendientes"
      where<<"estado IN ('sin_xml','por_revisar')"
    elsif state!="todas"
      where<<"estado=?";args<<state
    end
    %w[desde hasta].each do |key|
      next unless query.key?(key)
      value=query.fetch(key)
      raise Invalid,"Escriba la fecha completa." unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      Date.iso8601(value)
      where<<(key=="desde" ? "fecha>=?" : "fecha<=?")
      args<<value
    end
    if query["desde"] && query["hasta"] && query["desde"]>query["hasta"]
      raise Invalid,"La fecha final debe ser posterior o igual a la inicial."
    end
    term=query.fetch("q","")
    raise Invalid,"Búsqueda inválida." unless term.is_a?(String) && term.size<=160 && !term.match?(/[[:cntrl:]]/)
    unless term.strip.empty?
      number="COALESCE(folio,'')";series="COALESCE(serie,'')"
      expressions=["CAST(factura AS TEXT)","uuid_origen",series+"||"+number,series+"||' '||"+number,series+"||'-'||"+number]
      where<<"("+expressions.map{|col|"anaquel_buscar("+col+") LIKE ? ESCAPE '!'"}.join(" OR ")+")"
      args.concat([BookFilters.pattern(term)]*expressions.length)
    end
    [where.join(" AND "),args]
  rescue ArgumentError
    raise Invalid,"Escriba una fecha válida."
  end

  def historical_invoice_candidates(query,offset=0)
    allow("gerencia","contabilidad")
    integer(offset,0,2_147_483_647)
    id=query["factura"]
    unless (query.keys-%w[factura offset]).empty? && id.is_a?(String) && id.match?(/\A[0-9]{1,19}\z/) && id.to_i<=9_223_372_036_854_775_807
      raise Invalid,"Indique el número de factura de origen."
    end
    db.transaction(read_only:true) do
      marker=invoice_coverage_marker
      invoice=marker && db.one("SELECT factura,xml_candidatos FROM pilot_hist_cobertura_facturas WHERE location=? AND factura=?",location,id.to_i)
      raise Invalid,"No se encontró esa factura en el corte de la tienda." unless invoice
      raise Invalid,"El índice de comprobantes aún no está publicado." unless voucher_tables?("pilot_hist_xml_candidatos","pilot_hist_xml_revision")
      args=[marker.fetch("archivo_sha"),invoice.fetch("factura").to_s]
      from=<<~SQL
        FROM pilot_hist_xml_candidatos c JOIN pilot_hist_xml_revision x
          ON x.archivo_sha=c.archivo_sha AND x.huella_xml=c.huella_xml
        WHERE c.archivo_sha=? AND c.factura=?
      SQL
      total=db.one("SELECT count(*) AS n "+from,*args).fetch("n").to_i
      raise Invalid,"Las coincidencias XML difieren del corte publicado." unless total==invoice.fetch("xml_candidatos").to_i
      sql="SELECT x.huella_xml,x.serie_xml,x.folio_xml,x.importe_xml,x.moneda_xml,x.resultado,c.procedencia "+from
      rows=db.rows(sql+" ORDER BY x.huella_xml LIMIT 50 OFFSET ?",*args,offset)
      {"factura"=>invoice.fetch("factura"),"total"=>total,"filas"=>rows}
    end
  end

  def historical_invoice_coverage(query,offset=0,csv:nil)
    allow("gerencia","contabilidad")
    integer(offset,0,2_147_483_647)
    size=query.fetch("limit","50").to_s
    raise Invalid,"El tamaño de página debe ser de 1 a 100." unless size.match?(/\A[1-9]\d{0,2}\z/) && size.to_i<=100
    limit=size.to_i
    where,args=invoice_coverage_filters(query)
    order=TableOrder.sql(query,COVERAGE_ORDER,"fecha DESC NULLS LAST,factura DESC")
    totals=COVERAGE_STATES.to_h{|state|[state,0]}
    result={"disponible"=>false,"corte"=>nil,"archivo_sha"=>nil,"totales"=>totals.merge("total"=>0),
      "total_filtrado"=>0,"filas"=>[],"offset"=>offset,"limit"=>limit}
    db.transaction(read_only:true) do
      marker=invoice_coverage_marker
      unless marker
        raise Invalid,"La cobertura de facturas aún no está disponible." if csv
        next result
      end
      db.rows("SELECT estado,COUNT(*) AS n FROM pilot_hist_cobertura_facturas WHERE location=? GROUP BY estado",location).each do |r|
        totals[r.fetch("estado")]=r.fetch("n").to_i
      end
      total=totals.values.sum
      raise Invalid,"La cantidad de facturas difiere del corte publicado." unless total==marker.fetch("cabeceras").to_i
      from=" FROM pilot_hist_cobertura_facturas WHERE "+where
      sql="SELECT "+COVERAGE_FIELDS.join(",")+from+" ORDER BY "+order
      if csv
        csv<<["corte",*COVERAGE_FIELDS]
        db.each_export_batch(sql,args) do |batch|
          batch.each do |row|
            cells=COVERAGE_FIELDS.map do |field|
              value=row.fetch(field)
              next value unless value.is_a?(String) && value.match?(/\A(?:[[:space:]]*[=+@-]|[\t\r\n])/)
              next value if field=="importe_origen" && value.match?(/\A-\d+(?:\.\d+)?\z/)
              "'"+value
            end
            csv<<[marker.fetch("corte"),*cells]
          end
        end
        next
      end
      matched=db.one("SELECT COUNT(*) AS n"+from,*args).fetch("n").to_i
      rows=db.rows(sql+" LIMIT ? OFFSET ?",*args,limit,offset)
      result.merge("disponible"=>true,"corte"=>marker.fetch("corte"),"archivo_sha"=>marker.fetch("archivo_sha"),
        "totales"=>totals.merge("total"=>total),"total_filtrado"=>matched,"filas"=>rows)
    end
  end
end
