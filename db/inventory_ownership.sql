CREATE TABLE IF NOT EXISTS inventory_ownership_reviews (
 location TEXT NOT NULL, book TEXT NOT NULL REFERENCES books, version INTEGER NOT NULL,
 consigned BIGINT NOT NULL CHECK(consigned>=0), firm BIGINT NOT NULL CHECK(firm>=0),
 firm_in BIGINT NOT NULL, unknown_in BIGINT NOT NULL, supplier_units BIGINT NOT NULL,
 operator TEXT NOT NULL, reference TEXT NOT NULL, reviewed_at TEXT NOT NULL,
 PRIMARY KEY(location,book,version)
);
CREATE INDEX IF NOT EXISTS ownership_changes ON movements(location,book) WHERE source_kind<>'apertura';
