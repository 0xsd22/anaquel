CREATE TABLE IF NOT EXISTS supplier_imports (
 id TEXT PRIMARY KEY, location TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('recepcion','devolucion_proveedor')),
 file_sha TEXT NOT NULL, filename TEXT NOT NULL, created_at TEXT NOT NULL, created_by TEXT NOT NULL,
 stock_document TEXT UNIQUE REFERENCES stock_documents, supplier TEXT, reference TEXT, review_sha TEXT,
 posted_by TEXT, posted_at TEXT, UNIQUE(location,kind,file_sha)
);
CREATE INDEX IF NOT EXISTS supplier_imports_location ON supplier_imports(location,created_at,id);
CREATE TABLE IF NOT EXISTS supplier_import_lines (
 import_id TEXT NOT NULL REFERENCES supplier_imports, line_number INTEGER NOT NULL CHECK(line_number>0),
 source_data TEXT NOT NULL, book TEXT REFERENCES books, quantity INTEGER CHECK(quantity BETWEEN 1 AND 9999),
 omitted_reason TEXT, PRIMARY KEY(import_id,line_number)
);
CREATE TABLE IF NOT EXISTS supplier_document_references (
 location TEXT NOT NULL, kind TEXT NOT NULL, supplier_key TEXT NOT NULL, reference_key TEXT NOT NULL,
 stock_document TEXT NOT NULL UNIQUE REFERENCES stock_documents, PRIMARY KEY(location,kind,supplier_key,reference_key)
);

CREATE TABLE IF NOT EXISTS supplier_scanned_returns (
 location TEXT NOT NULL, draft_id TEXT NOT NULL, review_sha TEXT NOT NULL, stock_document TEXT UNIQUE REFERENCES stock_documents,
 response TEXT, PRIMARY KEY(location,draft_id)
);

CREATE TABLE IF NOT EXISTS supplier_original_objects (
 sha256 TEXT PRIMARY KEY CHECK(length(sha256)=64),
 byte_size INTEGER NOT NULL CHECK(byte_size BETWEEN 1 AND 5242880),
 content_b64 TEXT NOT NULL CHECK(length(content_b64)=4*((byte_size+2)/3))
);
CREATE TABLE IF NOT EXISTS supplier_import_originals (
 import_id TEXT PRIMARY KEY REFERENCES supplier_imports,
 sha256 TEXT NOT NULL REFERENCES supplier_original_objects
);
CREATE INDEX IF NOT EXISTS supplier_import_originals_sha ON supplier_import_originals(sha256);

CREATE TABLE IF NOT EXISTS supplier_import_reviews (
 import_id TEXT PRIMARY KEY REFERENCES supplier_imports,
 revision INTEGER NOT NULL CHECK(revision>=0),
 source_header TEXT NOT NULL,
 decisions TEXT NOT NULL,
 reviewed_by TEXT,
 reviewed_at TEXT
);

CREATE TABLE IF NOT EXISTS supplier_import_terms (
 import_id TEXT PRIMARY KEY REFERENCES supplier_imports,
 modality TEXT NOT NULL CHECK(modality IN ('en_firme','consignacion'))
);
CREATE TABLE IF NOT EXISTS supplier_import_lots (
 import_id TEXT NOT NULL REFERENCES supplier_imports,
 book TEXT NOT NULL REFERENCES books, lot TEXT NOT NULL UNIQUE REFERENCES consignment_lots,
 PRIMARY KEY(import_id,book,lot)
);

CREATE TABLE IF NOT EXISTS supplier_import_orders (
 import_id TEXT PRIMARY KEY REFERENCES supplier_imports,
 purchase_order TEXT NOT NULL REFERENCES purchase_orders
);
CREATE INDEX IF NOT EXISTS supplier_import_orders_by_order ON supplier_import_orders(purchase_order,import_id);

-- The original uniform-term table remains valid for populated installations.
CREATE TABLE IF NOT EXISTS supplier_import_mixed (
 import_id TEXT PRIMARY KEY REFERENCES supplier_imports
);
CREATE TABLE IF NOT EXISTS supplier_import_line_terms (
 import_id TEXT NOT NULL REFERENCES supplier_import_mixed,
 line_number INTEGER NOT NULL,
 modality TEXT NOT NULL CHECK(modality IN ('en_firme','consignacion')),
 PRIMARY KEY(import_id,line_number),
 FOREIGN KEY(import_id,line_number) REFERENCES supplier_import_lines(import_id,line_number)
);

CREATE UNIQUE INDEX IF NOT EXISTS supplier_import_lots_import_lot ON supplier_import_lots(import_id,lot);
CREATE TABLE IF NOT EXISTS supplier_import_line_lots (
 import_id TEXT NOT NULL, line_number INTEGER NOT NULL, lot TEXT NOT NULL,
 PRIMARY KEY(import_id,line_number),
 FOREIGN KEY(import_id,line_number) REFERENCES supplier_import_lines(import_id,line_number),
 FOREIGN KEY(import_id,lot) REFERENCES supplier_import_lots(import_id,lot)
);
