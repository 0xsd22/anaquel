# Canonical scannable book identifiers for the label and the catalog lookup.
module BookISBN
  def self.ean13(value)
    raw=value.to_s.delete(" -").upcase
    if raw.match?(/\A\d{9}[0-9X]\z/)
      sum=raw.chars.each_with_index.sum { |c,i| (c=="X" ? 10 : c.to_i)*(10-i) }
      return unless sum%11==0
      body="978"+raw[0,9]
    elsif raw.match?(/\A(?:978\d|979[1-9])\d{9}\z/)
      body=raw[0,12]
    else
      return
    end
    canonical=body+ean_check_digit(body)
    canonical if raw.size==10 || canonical==raw
  end

  def self.ean_check_digit(body)
    ((-body.chars.each_with_index.sum { |c,i| c.to_i*(i.even? ? 1 : 3) })%10).to_s
  end

  # The keyboard scanner may prepend its AIM symbology identifier. The entire
  # reading can also be a real catalog code, so both interpretations are exact.
  def self.scan_hits(code)
    payload=case code
    when /\A\]E0([0-9]{13})\z/
      digits=Regexp.last_match(1)
      digits if ean_check_digit(digits[0,12])==digits[-1]
    when /\A\]C0([\x20-\x7e]+)\z/
      Regexp.last_match(1)
    end
    hits,args=catalog_hits([code,payload].compact)
    return ["SELECT input,book,1 AS scan_priority FROM (#{hits}) hits",args] unless payload
    sql=<<~SQL
      SELECT CAST(? AS TEXT) AS input,book,MAX(CASE WHEN hits.input=? THEN 2 ELSE 1 END) AS scan_priority
      FROM (#{hits}) hits GROUP BY book
    SQL
    [sql,[code,code,*args]]
  end

  def self.equivalents(raw)
    isbn=ean13(raw)
    return [] unless isbn
    return [isbn] unless isbn.start_with?("978")
    core=isbn[3,9]
    digit=(-core.chars.each_with_index.sum { |c,i| c.to_i*(10-i) })%11
    [isbn,core+(digit==10 ? "X" : digit.to_s)]
  end
  # One row per submitted code and product, including codes shared by several editions.
  def self.catalog_hits(codes)
    terms=codes.flat_map do |input|
      variants=equivalents(input)
      ([input]+variants).uniq.map { |value| [input,value,variants.include?(value) ? 1 : 0] }
    end
    values=(["(CAST(? AS TEXT),CAST(? AS TEXT),CAST(? AS INTEGER))"]*terms.size).join(",")
    sql=<<~SQL
      WITH terms(input,k,isbn) AS (VALUES #{values})
      SELECT t.input,b.id AS book FROM terms t JOIN books b ON t.input=t.k AND b.code=t.k
      UNION SELECT t.input,b.id FROM terms t JOIN books b ON b.isbn=t.k
      UNION SELECT t.input,b.id FROM terms t JOIN books b ON t.isbn=1 AND UPPER(REPLACE(REPLACE(b.isbn,'-',''),' ',''))=t.k
      UNION SELECT t.input,a.book FROM terms t JOIN book_aliases a ON a.value=t.k
        AND (t.input=t.k OR a.kind IN ('isbn','isbn_sin_guiones','ean'))
    SQL
    [sql,terms.flatten]
  end

end
