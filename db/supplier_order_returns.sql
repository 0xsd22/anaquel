CREATE TABLE IF NOT EXISTS supplier_order_returns (
  document TEXT PRIMARY KEY REFERENCES stock_documents,
  supplier_import TEXT REFERENCES supplier_imports,
  purchase_order TEXT REFERENCES purchase_orders,
  CHECK ((supplier_import IS NULL AND purchase_order IS NOT NULL) OR
         (supplier_import IS NOT NULL AND purchase_order IS NULL))
);
CREATE INDEX IF NOT EXISTS supplier_returns_by_import ON supplier_order_returns(supplier_import,document);
CREATE INDEX IF NOT EXISTS supplier_returns_by_order ON supplier_order_returns(purchase_order,document);
CREATE TABLE IF NOT EXISTS supplier_order_return_lines (
  document TEXT NOT NULL REFERENCES supplier_order_returns,
  receipt TEXT NOT NULL REFERENCES stock_documents,
  book TEXT NOT NULL REFERENCES books,
  source_line INTEGER NOT NULL CHECK(source_line>=0),
  quantity INTEGER NOT NULL CHECK(quantity BETWEEN 1 AND 9999),
  PRIMARY KEY(document,receipt,book,source_line)
);
CREATE INDEX IF NOT EXISTS supplier_returns_by_source ON supplier_order_return_lines(receipt,book,source_line);

-- Printed return slips retain the product identity recorded at dispatch.
CREATE TABLE IF NOT EXISTS supplier_return_item_snapshots (
 movement TEXT PRIMARY KEY REFERENCES movements(id),
 title TEXT NOT NULL, code TEXT NOT NULL, isbn TEXT
);
