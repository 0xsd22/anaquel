require "json"
require_relative "book_filters"
class Database
  class SchemaSetupBusy < StandardError; end
  attr_reader :postgres
  def initialize(target)
    @postgres = target.match?(%r{\Apostgres(?:ql)?://})
    if postgres
      require "pg"
      @db = PG.connect(target)
      @db.type_map_for_results = PG::BasicTypeMapForResults.new(@db)
    else
      require "sqlite3"
      @db = SQLite3::Database.new(target)
      @db.create_function("anaquel_buscar",1,SQLite3::Constants::TextRep::UTF8){|fn,value| fn.result=BookFilters.normalize(value.to_s.dup.force_encoding("UTF-8"))}
      @db.results_as_hash = true
      @db.busy_timeout(8000)
      @db.execute("PRAGMA foreign_keys=ON")
    end
  end
  def setup
    sql = %w[schema commitments catalog_metadata supplier_imports inventory_ownership supplier_order_returns opening_age].map { |name| File.read(File.join(__dir__, "db",name+".sql")) }.join("\n")
    view_clause=postgres ? "CREATE OR REPLACE VIEW" : "CREATE VIEW IF NOT EXISTS"
    sql+=<<~SQL
      #{view_clause} effective_supplier_import_terms AS
      SELECT import_id,modality FROM supplier_import_terms
      UNION ALL SELECT import_id,'mixta' AS modality FROM supplier_import_mixed;
      #{view_clause} effective_supplier_import_line_lots AS
      SELECT a.import_id,a.line_number,r.book,a.lot
      FROM supplier_import_line_lots a
      JOIN supplier_import_lines l ON l.import_id=a.import_id AND l.line_number=a.line_number
      JOIN supplier_import_lots r ON r.import_id=a.import_id AND r.lot=a.lot AND r.book=l.book
      UNION ALL
      SELECT l.import_id,l.line_number,l.book,r.lot FROM supplier_import_lines l
      JOIN supplier_import_lots r ON r.import_id=l.import_id AND r.book=l.book
      LEFT JOIN supplier_import_line_terms t ON t.import_id=l.import_id AND t.line_number=l.line_number
      LEFT JOIN supplier_import_terms h ON h.import_id=l.import_id
      WHERE l.omitted_reason IS NULL AND COALESCE(t.modality,h.modality)='consignacion'
        AND NOT EXISTS(SELECT 1 FROM supplier_import_lots other WHERE other.import_id=r.import_id AND other.book=r.book AND other.lot<>r.lot)
        AND NOT EXISTS(SELECT 1 FROM supplier_import_line_lots a JOIN supplier_import_lots n ON n.lot=a.lot
                       WHERE a.import_id=l.import_id AND n.book=l.book);
    SQL
    if postgres
      sql=sql.gsub("CREATE VIEW IF NOT EXISTS effective_book_", "CREATE OR REPLACE VIEW effective_book_")
      sql=<<~SQL + sql
        CREATE OR REPLACE FUNCTION anaquel_buscar(text) RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE AS
        $$ SELECT lower(trim(translate(coalesce($1,''),'ÁÉÍÓÚÜÑÀÈÌÒÙÂÊÎÔÛÄËÏÖÇáéíóúüñàèìòùâêîôûäëïöç','AEIOUUNAEIOUAEIOUAEIOCaeiouunaeiouaeiouaeioc'))) $$;
      SQL
      sql+=<<~SQL
        CREATE OR REPLACE FUNCTION anaquel_fragmentos_catalogo(text) RETURNS text[] LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE AS
        $$ SELECT COALESCE(array_agg(DISTINCT substr($1,pos,n)),ARRAY[]::text[])
           FROM (VALUES (2),(3)) lengths(n) CROSS JOIN LATERAL generate_series(1,char_length($1)-n+1) positions(pos) $$;
        CREATE INDEX IF NOT EXISTS books_catalogo_texto ON books USING gin
          (anaquel_fragmentos_catalogo(anaquel_buscar(title || ' ' || author)));
        CREATE INDEX IF NOT EXISTS books_catalogo_titulo ON books(anaquel_buscar(title) COLLATE "C",id);
        CREATE INDEX IF NOT EXISTS books_catalogo_codigo ON books(anaquel_buscar(code) COLLATE "C",id);
        CREATE INDEX IF NOT EXISTS books_catalogo_isbn ON books(isbn COLLATE "C");
        CREATE INDEX IF NOT EXISTS supplier_import_receipt_reference ON supplier_imports(location,anaquel_buscar(supplier),anaquel_buscar(reference))
          WHERE kind='recepcion' AND stock_document IS NOT NULL;
        CREATE INDEX IF NOT EXISTS purchase_receipt_reference ON receipts(anaquel_buscar(reference),purchase_order);
      SQL
      %w[books.author book_publishers.label book_categories.label book_genres.label].each do |entry|
        table,column=entry.split(".")
        sql+="\nCREATE INDEX IF NOT EXISTS #{table}_#{column}_buscar ON #{table}(anaquel_buscar(#{column}));"
      end
    end
    if ENV["ANAQUEL_FACTURA_ENSAYO"]=="1"
      require_relative "invoice_request_processing"
      fiscal=InvoiceRequestProcessing
    end
    if postgres
      with_schema_setup do
        @db.exec(sql)
        upgrade_postgres_lot_keys
        fiscal.setup_schema(self) if fiscal
      end
    else
      with_sqlite_lot_upgrade(sql) do
        previous=@db.get_first_value("SELECT sql FROM sqlite_master WHERE type='view' AND name='effective_book_distributors'")
        @db.execute("DROP VIEW effective_book_distributors") if previous && !previous.include?("book_distributor_state")
        @db.execute_batch(sql)
        fiscal.setup_schema(self) if fiscal
      end
    end
  end
  # Web setup and fiscal command-line processes share one transaction-scoped lock.
  def with_schema_setup(wait:true)
    if postgres
      return @db.transaction do
        if wait
          @db.exec("SELECT pg_advisory_xact_lock(9321,48)")
        elsif !one("SELECT pg_try_advisory_xact_lock(9321,48) AS acquired").fetch("acquired")
          raise SchemaSetupBusy
        end
        yield
      end
    end
    return @db.transaction(:immediate){yield} if wait
    timeout=@db.get_first_value("PRAGMA busy_timeout").to_i
    @db.busy_timeout(0)
    acquired=false
    begin
      @db.transaction(:immediate) do
        acquired=true
        yield
      end
    rescue SQLite3::BusyException
      raise if acquired
      raise SchemaSetupBusy
    ensure
      @db.busy_timeout(timeout)
    end
  end

  # Upgrade the two original single-rate keys without changing any business row.
  # Setup already holds the database setup lock and transaction.
  def upgrade_postgres_lot_keys
    [
      ["consignment_lots","UNIQUE (location, supplier, reference, book)","UNIQUE (location,supplier,reference,book,unit_due)"],
      ["supplier_import_lots","PRIMARY KEY (import_id, book)","PRIMARY KEY (import_id,book,lot)"]
    ].each do |table,previous,current|
      constraint=@db.exec_params(<<~SQL,[table,previous]).first
        SELECT conname FROM pg_constraint WHERE conrelid=to_regclass($1) AND pg_get_constraintdef(oid)=$2
      SQL
      if constraint
        name=@db.quote_ident(constraint.fetch("conname"))
        @db.exec("ALTER TABLE "+table+" DROP CONSTRAINT "+name+", ADD "+current)
      end
    end
  end

  def with_sqlite_lot_upgrade(schema)
    # SQLite cannot alter an existing table key. Disable FK actions only on this
    # private connection, copy inside the same locked transaction, and check
    # all resulting references before commit. Never rename the original table.
    legacy_rename=@db.get_first_value("PRAGMA legacy_alter_table").to_i
    @db.execute("PRAGMA foreign_keys=OFF")
    @db.execute("PRAGMA legacy_alter_table=ON")
    @db.transaction(:immediate) do
      changed=false
      {"consignment_lots"=>/UNIQUE\s*\(location,\s*supplier,\s*reference,\s*book\)/i,
       "supplier_import_lots"=>/PRIMARY KEY\s*\(import_id,\s*book\)/i}.each do |table,older|
        old=@db.get_first_value("SELECT sql FROM sqlite_master WHERE type='table' AND name=?",table)
        next unless old && old.match?(older)
        backup_name=table+"_upgrade_rates"
        ddl=schema[/CREATE TABLE IF NOT EXISTS #{table} \(.*?\n\);/m] or raise "No se encontró el esquema de "+table
        dependents=@db.execute("SELECT sql FROM sqlite_master WHERE tbl_name=? AND type IN ('index','trigger') AND sql IS NOT NULL",table)
        @db.execute(ddl.sub("IF NOT EXISTS "+table,backup_name))
        @db.execute("INSERT INTO "+backup_name+" SELECT * FROM "+table)
        @db.execute("DROP TABLE "+table)
        @db.execute("ALTER TABLE "+backup_name+" RENAME TO "+table)
        dependents.each{|r|@db.execute(r.fetch("sql"))}
        changed=true
      end
      yield
      if changed && !@db.execute("PRAGMA foreign_key_check").empty?
        raise "La actualización de lotes no conservó todas las referencias"
      end
    end
  ensure
    @db.execute("PRAGMA legacy_alter_table="+legacy_rename.to_s)
    @db.execute("PRAGMA foreign_keys=ON")
  end
  private :upgrade_postgres_lot_keys,:with_sqlite_lot_upgrade

  def rows(sql, *args)
    if postgres
      idx = 0
      @db.exec_params(sql.gsub("?") { "$#{idx += 1}" }, args).to_a
    else
      @db.execute(sql,args).map { |r| r.select { |k,_| k.is_a?(String) } }
    end
  end
  def one(sql,*args)
    rows(sql,*args).first
  end
  # The caller owns the snapshot. A cursor keeps large exports bounded while
  # PostgreSQL evaluates the filters and global ordering just once.
  def each_export_batch(sql,args)
    if postgres
      rows("DECLARE anaquel_export NO SCROLL CURSOR FOR "+sql,*args)
      loop do
        batch=rows("FETCH FORWARD 500 FROM anaquel_export")
        break if batch.empty?
        yield batch
      end
      rows("CLOSE anaquel_export")
    else
      batch=[]
      @db.execute(sql,args) do |row|
        batch << row.select{|key,_|key.is_a?(String)}
        if batch.size==500
          yield batch
          batch=[]
        end
      end
      yield batch unless batch.empty?
    end
  end
  def transaction(read_only: false)
    statement = if read_only
      postgres ? "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY" : "BEGIN"
    else
      postgres ? "BEGIN" : "BEGIN IMMEDIATE"
    end
    rows(statement)
    begin
      result = yield
      rows("COMMIT")
      result
    rescue StandardError
      rows("ROLLBACK")
      raise
    end
  end
  def lock
    postgres ? " FOR UPDATE" : ""
  end
  def close
    @db.close
  end
end
