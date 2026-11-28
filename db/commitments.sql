CREATE TABLE IF NOT EXISTS customer_holds (
 id TEXT PRIMARY KEY, location TEXT NOT NULL, customer_ref TEXT NOT NULL, operator TEXT NOT NULL,
 created_at TEXT NOT NULL, expires_at TEXT NOT NULL,
 state TEXT NOT NULL CHECK(state IN ('activo','liberado','vencido','entregado')),
 closed_at TEXT, closed_by TEXT, sale TEXT UNIQUE REFERENCES sales
);
CREATE TABLE IF NOT EXISTS hold_lines (
 hold_id TEXT NOT NULL REFERENCES customer_holds, book TEXT NOT NULL REFERENCES books,
 quantity BIGINT NOT NULL CHECK(quantity>0), PRIMARY KEY(hold_id,book)
);
CREATE INDEX IF NOT EXISTS hold_lines_by_book ON hold_lines(book,hold_id);
CREATE INDEX IF NOT EXISTS active_holds ON customer_holds(location,state,expires_at);

CREATE TABLE IF NOT EXISTS consignment_lots (
 id TEXT PRIMARY KEY, location TEXT NOT NULL, supplier TEXT NOT NULL, reference TEXT NOT NULL,
 book TEXT NOT NULL REFERENCES books, unit_due BIGINT NOT NULL CHECK(unit_due>=0), received_at TEXT NOT NULL,
 received BIGINT NOT NULL CHECK(received>0), on_hand BIGINT NOT NULL CHECK(on_hand>=0),
 net_sold BIGINT NOT NULL CHECK(net_sold>=0), settled BIGINT NOT NULL CHECK(settled>=0),
 UNIQUE(location,supplier,reference,book,unit_due)
);
CREATE INDEX IF NOT EXISTS consigned_stock ON consignment_lots(location,book,received_at,id);
CREATE TABLE IF NOT EXISTS consignment_events (
 id TEXT PRIMARY KEY, lot TEXT NOT NULL REFERENCES consignment_lots, kind TEXT NOT NULL,
 source TEXT NOT NULL, reference TEXT NOT NULL, operator TEXT NOT NULL, at TEXT NOT NULL,
 quantity BIGINT NOT NULL, sale TEXT REFERENCES sales, refund TEXT REFERENCES refunds
);
CREATE INDEX IF NOT EXISTS consignment_source_sale ON consignment_events(sale,lot);
CREATE INDEX IF NOT EXISTS consignment_source_lot ON consignment_events(lot,at);
