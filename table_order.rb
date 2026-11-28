module TableOrder
  def self.sql(params,columns,fallback)
    key=params["ordenar"].to_s
    dir=params["direccion"].to_s
    return fallback if key.empty? && dir.empty?
    raise Invalid,"Columna o dirección de orden desconocida." unless columns.key?(key) && %w[asc desc].include?(dir)
    column=columns.fetch(key)
    "#{column} #{dir.upcase} NULLS LAST,#{fallback}"
  end
end
