# Filtered accounting export from the same snapshot and ordering as the web table.
module GlobalTicketCSV
  FIELDS=%w[dia_xml serie_xml folio_xml folio_rt albaran_rt folio_ticket dia_ticket albaran
    estado conceptos candidatos_cn importe_ticket_origen importe_xml diferencia_xml_menos_ticket
    importe_conceptos_xml descuento_xml traslados_xml retenciones_xml importe_partidas_origen
    importe_cobros_origen version ordinal archivo_sha huella_xml].freeze
  AMOUNTS=%w[importe_ticket_origen importe_xml diferencia_xml_menos_ticket importe_conceptos_xml
    descuento_xml traslados_xml retenciones_xml importe_partidas_origen importe_cobros_origen].freeze

  def self.write(store,query,csv)
    csv<<FIELDS
    store.historical_global_invoices(query,0) do |batch|
      batch.each do |row|
        csv<<FIELDS.map do |field|
          value=row.fetch(field)
          next value unless value.is_a?(String) && value.match?(/\A[[:space:]]*[=+@-]/)
          # Negative fixed-point MXN amounts are numbers when opened in a spreadsheet.
          next value if AMOUNTS.include?(field) && value.match?(/\A-\d+(?:\.\d+)?\z/)
          "'"+value
        end
      end
    end
  end
end
