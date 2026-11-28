CREATE TABLE IF NOT EXISTS books (
 id TEXT PRIMARY KEY, isbn TEXT, code TEXT UNIQUE NOT NULL, title TEXT NOT NULL,
 author TEXT NOT NULL, price BIGINT CHECK(price >= 0), cost BIGINT CHECK(cost >= 0)
);
CREATE INDEX IF NOT EXISTS books_isbn ON books(isbn);
CREATE TABLE IF NOT EXISTS demand_history (
 book TEXT REFERENCES books NOT NULL, location TEXT NOT NULL, day TEXT NOT NULL, units BIGINT NOT NULL,
 PRIMARY KEY(location,day,book)
);
CREATE INDEX IF NOT EXISTS books_isbn_scanned ON books(UPPER(REPLACE(REPLACE(isbn,'-',''),' ','')));
CREATE TABLE IF NOT EXISTS book_aliases (
 book TEXT NOT NULL REFERENCES books, kind TEXT NOT NULL, value TEXT NOT NULL,
 PRIMARY KEY(book,kind,value)
);
CREATE INDEX IF NOT EXISTS book_alias_value ON book_aliases(value,book);
CREATE INDEX IF NOT EXISTS books_by_title ON books(title,id);
CREATE TABLE IF NOT EXISTS stock (
 book TEXT REFERENCES books NOT NULL, location TEXT NOT NULL,
 quantity BIGINT NOT NULL, PRIMARY KEY(book,location)
);
CREATE TABLE IF NOT EXISTS shifts (
 id TEXT PRIMARY KEY, cashier TEXT NOT NULL, location TEXT NOT NULL,
 opened TEXT NOT NULL, opening BIGINT NOT NULL CHECK(opening >= 0),
 closed TEXT, counted BIGINT CHECK(counted >= 0)
);
CREATE UNIQUE INDEX IF NOT EXISTS one_shift ON shifts(cashier) WHERE closed IS NULL;
CREATE INDEX IF NOT EXISTS shifts_last_closed ON shifts(cashier,location,closed DESC,id DESC) WHERE closed IS NOT NULL;
CREATE TABLE IF NOT EXISTS shift_cash_counts (
 shift TEXT PRIMARY KEY REFERENCES shifts(id), pieces_json TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS sales (
 id TEXT PRIMARY KEY, shift TEXT REFERENCES shifts NOT NULL, at TEXT NOT NULL,
 total BIGINT NOT NULL CHECK(total >= 0)
);
CREATE INDEX IF NOT EXISTS sales_by_date ON sales(at,shift);
CREATE TABLE IF NOT EXISTS sale_lines (
 sale TEXT REFERENCES sales NOT NULL, book TEXT REFERENCES books NOT NULL,
 title TEXT NOT NULL, code TEXT NOT NULL, price BIGINT NOT NULL, cost BIGINT,
 quantity BIGINT NOT NULL CHECK(quantity > 0), PRIMARY KEY(sale,book)
);
CREATE TABLE IF NOT EXISTS payments (
 sale TEXT REFERENCES sales NOT NULL, method TEXT NOT NULL CHECK(method IN ('efectivo','tarjeta')),
 amount BIGINT NOT NULL CHECK(amount >= 0), PRIMARY KEY(sale,method)
);
CREATE TABLE IF NOT EXISTS movements (
 id TEXT PRIMARY KEY, book TEXT REFERENCES books NOT NULL, location TEXT NOT NULL,
 delta BIGINT NOT NULL, source_kind TEXT NOT NULL, source_id TEXT NOT NULL,
 operator TEXT NOT NULL, at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS movements_by_source ON movements(source_kind,source_id);
CREATE INDEX IF NOT EXISTS movements_by_book ON movements(book,location,at,id);
CREATE TABLE IF NOT EXISTS requests (
 operator TEXT NOT NULL, request_key TEXT NOT NULL, digest TEXT NOT NULL, response TEXT,
 PRIMARY KEY(operator,request_key)
);
CREATE TABLE IF NOT EXISTS purchase_drafts (
 id TEXT PRIMARY KEY, operator TEXT NOT NULL, at TEXT NOT NULL, location TEXT NOT NULL,
 lines TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS cash_entries (
 id TEXT PRIMARY KEY, shift TEXT REFERENCES shifts NOT NULL, at TEXT NOT NULL,
 operator TEXT NOT NULL, reason TEXT NOT NULL, amount BIGINT NOT NULL CHECK(amount<>0)
);
CREATE TABLE IF NOT EXISTS refunds (
 id TEXT PRIMARY KEY, shift TEXT REFERENCES shifts NOT NULL, sale TEXT REFERENCES sales NOT NULL,
 book TEXT REFERENCES books NOT NULL, quantity BIGINT NOT NULL CHECK(quantity>0),
 amount BIGINT NOT NULL CHECK(amount>=0),
 at TEXT NOT NULL, reason TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS refunds_by_date ON refunds(at,shift);
CREATE INDEX IF NOT EXISTS refunds_by_sale ON refunds(sale,book);
CREATE TABLE IF NOT EXISTS refund_payments (
 refund TEXT REFERENCES refunds NOT NULL, method TEXT NOT NULL CHECK(method IN ('efectivo','tarjeta')),
 amount BIGINT NOT NULL CHECK(amount>=0), PRIMARY KEY(refund,method)
);
CREATE TABLE IF NOT EXISTS stock_documents (
 id TEXT PRIMARY KEY, operator TEXT NOT NULL, at TEXT NOT NULL, location TEXT NOT NULL,
 kind TEXT NOT NULL, reference TEXT NOT NULL, reason TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS stock_count_lines (
 document TEXT NOT NULL REFERENCES stock_documents(id), book TEXT NOT NULL REFERENCES books(id),
 movement TEXT NOT NULL UNIQUE REFERENCES movements(id), expected BIGINT NOT NULL,
 counted BIGINT NOT NULL CHECK(counted>=0), delta BIGINT NOT NULL CHECK(delta=counted-expected),
 PRIMARY KEY(document,book)
);
CREATE TABLE IF NOT EXISTS audit_events (
 id TEXT PRIMARY KEY, operator TEXT NOT NULL, location TEXT NOT NULL, action TEXT NOT NULL,
 request_key TEXT NOT NULL, at TEXT NOT NULL,
 FOREIGN KEY(operator,request_key) REFERENCES requests(operator,request_key)
);
CREATE TABLE IF NOT EXISTS purchase_orders (
 id TEXT PRIMARY KEY, draft TEXT UNIQUE REFERENCES purchase_drafts NOT NULL,
 supplier TEXT NOT NULL, location TEXT NOT NULL, operator TEXT NOT NULL,
 at TEXT NOT NULL, state TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS purchase_lines (
 purchase_order TEXT REFERENCES purchase_orders NOT NULL, book TEXT REFERENCES books NOT NULL,
 ordered BIGINT NOT NULL CHECK(ordered>0), received BIGINT NOT NULL CHECK(received>=0 AND received<=ordered),
 PRIMARY KEY(purchase_order,book)
);
CREATE TABLE IF NOT EXISTS purchase_reorder_reviews (
 order_id TEXT PRIMARY KEY REFERENCES purchase_orders(id), revision TEXT NOT NULL, decision_json TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS receipts (
 document TEXT PRIMARY KEY REFERENCES stock_documents, purchase_order TEXT REFERENCES purchase_orders NOT NULL,
 reference TEXT NOT NULL, UNIQUE(purchase_order,reference)
);
CREATE TABLE IF NOT EXISTS price_changes (
 id TEXT PRIMARY KEY, book TEXT REFERENCES books NOT NULL, operator TEXT NOT NULL, at TEXT NOT NULL,
 previous BIGINT, price BIGINT NOT NULL, reason TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS discounts (
 id TEXT PRIMARY KEY, book TEXT REFERENCES books NOT NULL, location TEXT NOT NULL, price BIGINT NOT NULL,
 starts TEXT NOT NULL, ends TEXT NOT NULL, reason TEXT NOT NULL, operator TEXT NOT NULL, at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS discount_book ON discounts(location,book,starts,ends);
CREATE TABLE IF NOT EXISTS sale_discounts (
 sale TEXT NOT NULL, book TEXT NOT NULL, discount TEXT REFERENCES discounts NOT NULL, list_price BIGINT NOT NULL,
 PRIMARY KEY(sale,book), FOREIGN KEY(sale,book) REFERENCES sale_lines(sale,book)
);
CREATE TABLE IF NOT EXISTS locations (name TEXT PRIMARY KEY);

CREATE TABLE IF NOT EXISTS sale_card_types (
 sale TEXT NOT NULL PRIMARY KEY,
 method TEXT NOT NULL DEFAULT 'tarjeta' CHECK(method='tarjeta'),
 tarjeta_tipo TEXT NOT NULL CHECK(tarjeta_tipo IN ('debito','credito')),
 FOREIGN KEY(sale,method) REFERENCES payments(sale,method)
);

CREATE TABLE IF NOT EXISTS shift_terminal_batches (
 shift TEXT NOT NULL PRIMARY KEY REFERENCES shifts,
 reportado BIGINT NOT NULL CHECK(reportado BETWEEN -999999999 AND 999999999),
 esperado BIGINT NOT NULL,
 diferencia BIGINT NOT NULL CHECK(diferencia=reportado-esperado),
 referencia TEXT CHECK(referencia IS NULL OR length(referencia) BETWEEN 1 AND 40)
);

CREATE TABLE IF NOT EXISTS invoice_requests (
 id TEXT PRIMARY KEY, sale TEXT NOT NULL UNIQUE REFERENCES sales,
 location TEXT NOT NULL, created_at TEXT NOT NULL, created_by TEXT NOT NULL,
 rfc TEXT NOT NULL, nombre TEXT NOT NULL, cp TEXT NOT NULL, regimen TEXT NOT NULL, uso TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS invoice_requests_branch_date ON invoice_requests(location,created_at,id);
CREATE TABLE IF NOT EXISTS invoice_request_revisions (
 request_id TEXT PRIMARY KEY REFERENCES invoice_requests, revision INTEGER NOT NULL CHECK(revision>=2)
);

CREATE TABLE IF NOT EXISTS invoice_request_documents (
 request_id TEXT NOT NULL PRIMARY KEY REFERENCES invoice_requests(id),
 xml_sha TEXT NOT NULL CHECK(length(xml_sha)=64)
);

CREATE TABLE IF NOT EXISTS invoice_request_card_evidence (
 request_id TEXT NOT NULL PRIMARY KEY REFERENCES invoice_requests(id),
 tarjeta_tipo TEXT NOT NULL CHECK(tarjeta_tipo IN ('debito','credito')),
 referencia_terminal TEXT NOT NULL CHECK(length(referencia_terminal) BETWEEN 1 AND 64),
 actor TEXT NOT NULL, at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS sale_cash_tenders (
 sale TEXT NOT NULL PRIMARY KEY,
 method TEXT NOT NULL DEFAULT 'efectivo' CHECK(method='efectivo'),
 efectivo_recibido BIGINT NOT NULL CHECK(efectivo_recibido BETWEEN 1 AND 999999999),
 cambio BIGINT NOT NULL CHECK(cambio>=0 AND cambio<efectivo_recibido),
 FOREIGN KEY(sale,method) REFERENCES payments(sale,method)
);

CREATE TABLE IF NOT EXISTS sale_terminal_refs (
 sale TEXT NOT NULL PRIMARY KEY,
 method TEXT NOT NULL DEFAULT 'tarjeta' CHECK(method='tarjeta'),
 referencia TEXT NOT NULL CHECK(length(referencia) BETWEEN 1 AND 64),
 FOREIGN KEY(sale,method) REFERENCES payments(sale,method)
);
CREATE TABLE IF NOT EXISTS refund_terminal_refs (
 refund TEXT NOT NULL PRIMARY KEY,
 method TEXT NOT NULL DEFAULT 'tarjeta' CHECK(method='tarjeta'),
 referencia TEXT NOT NULL CHECK(length(referencia) BETWEEN 1 AND 64),
 FOREIGN KEY(refund,method) REFERENCES refund_payments(refund,method)
);
CREATE INDEX IF NOT EXISTS sale_terminal_refs_referencia ON sale_terminal_refs(referencia);
CREATE INDEX IF NOT EXISTS refund_terminal_refs_referencia ON refund_terminal_refs(referencia);

CREATE TABLE IF NOT EXISTS agent_keys (
 id TEXT PRIMARY KEY, token_digest TEXT NOT NULL UNIQUE, owner_digest TEXT NOT NULL,
 operator TEXT NOT NULL, role TEXT NOT NULL, location TEXT NOT NULL,
 nombre TEXT NOT NULL, alcance TEXT NOT NULL CHECK (alcance IN ('lectura','lectura_escritura')),
 xml_original INTEGER NOT NULL CHECK(xml_original IN (0,1)),
 creada TEXT NOT NULL, revocada TEXT
);
CREATE INDEX IF NOT EXISTS agent_keys_owner ON agent_keys(owner_digest,creada,id);
CREATE TABLE IF NOT EXISTS agent_key_changes (
 owner_digest TEXT NOT NULL, retry_digest TEXT NOT NULL, operation_digest TEXT NOT NULL,
 key_id TEXT REFERENCES agent_keys, action TEXT NOT NULL, at TEXT NOT NULL,
 PRIMARY KEY(owner_digest,retry_digest)
);
CREATE TABLE IF NOT EXISTS agent_write_audit (
 id TEXT PRIMARY KEY, key_id TEXT NOT NULL REFERENCES agent_keys,
 action TEXT NOT NULL, source TEXT NOT NULL, at TEXT NOT NULL,
 UNIQUE(key_id,action,source)
);

CREATE TABLE IF NOT EXISTS consignment_opening_reviews (
 location TEXT NOT NULL, corte_id TEXT NOT NULL, articulo TEXT NOT NULL,
 revision INTEGER NOT NULL CHECK(revision>0), estado_revision TEXT NOT NULL CHECK(estado_revision IN ('en_revision','cotejado')),
 referencia TEXT NOT NULL CHECK(length(referencia) BETWEEN 1 AND 120),
 nota TEXT NOT NULL CHECK(length(nota) BETWEEN 1 AND 1000),
 unidades_contadas BIGINT CHECK(unidades_contadas BETWEEN 0 AND 999999999),
 operador TEXT NOT NULL, fecha TEXT NOT NULL,
 PRIMARY KEY(location,corte_id,articulo,revision)
);

CREATE TABLE IF NOT EXISTS fiscal_product_reviews (
 location TEXT NOT NULL, book TEXT NOT NULL REFERENCES books(id), revision INTEGER NOT NULL CHECK(revision>0),
 state TEXT NOT NULL CHECK(state IN ('aprobada','retirada')),
 product_code TEXT, unit_code TEXT, unit_label TEXT, vat TEXT,
 reference TEXT NOT NULL CHECK(length(reference) BETWEEN 1 AND 120), operator TEXT NOT NULL, at TEXT NOT NULL,
 PRIMARY KEY(location,book,revision),
 CHECK((state='aprobada' AND product_code IS NOT NULL AND length(product_code)=8 AND unit_code IS NOT NULL
        AND length(unit_code) BETWEEN 2 AND 3 AND vat IS NOT NULL AND vat IN ('16','0','exento','no_objeto')
        AND (unit_label IS NULL OR length(unit_label) BETWEEN 1 AND 20))
    OR (state='retirada' AND product_code IS NULL AND unit_code IS NULL AND unit_label IS NULL AND vat IS NULL))
);

CREATE TABLE IF NOT EXISTS fiscal_test_globals (
 id TEXT PRIMARY KEY, location TEXT NOT NULL, day TEXT NOT NULL,
 forma_pago TEXT NOT NULL CHECK(forma_pago IN ('01','04','28')), reference TEXT NOT NULL,
 operator TEXT NOT NULL, at TEXT NOT NULL, total BIGINT NOT NULL CHECK(total>0),
 xml_sha TEXT NOT NULL UNIQUE CHECK(length(xml_sha)=64), original_b64 TEXT NOT NULL,
 state TEXT NOT NULL, uuid TEXT UNIQUE, stamped_b64 TEXT, issue_lease TEXT, lease_until TEXT
);
CREATE INDEX IF NOT EXISTS fiscal_globals_by_day ON fiscal_test_globals(location,day,at,id);
CREATE TABLE IF NOT EXISTS fiscal_test_global_sales (
 sale TEXT PRIMARY KEY REFERENCES sales(id), global_id TEXT NOT NULL REFERENCES fiscal_test_globals(id),
 total BIGINT NOT NULL CHECK(total>0), efectivo BIGINT NOT NULL CHECK(efectivo>=0),
 debito BIGINT NOT NULL CHECK(debito>=0), credito BIGINT NOT NULL CHECK(credito>=0),
 CHECK(total=efectivo+debito+credito)
);
CREATE INDEX IF NOT EXISTS fiscal_global_members ON fiscal_test_global_sales(global_id,sale);

CREATE TABLE IF NOT EXISTS open_price_reviews (
 location TEXT NOT NULL, book TEXT NOT NULL REFERENCES books(id), revision INTEGER NOT NULL CHECK(revision>0),
 active INTEGER NOT NULL CHECK(active IN (0,1)), reason TEXT NOT NULL, operator TEXT NOT NULL, at TEXT NOT NULL,
 PRIMARY KEY(location,book,revision)
);
CREATE TABLE IF NOT EXISTS catalog_cost_reviews (
 location TEXT NOT NULL, book TEXT NOT NULL REFERENCES books(id), revision INTEGER NOT NULL CHECK(revision>0),
 previous_cost BIGINT CHECK(previous_cost>=0), cost BIGINT CHECK(cost BETWEEN 0 AND 999999999),
 reference TEXT NOT NULL, operator TEXT NOT NULL, at TEXT NOT NULL,
 PRIMARY KEY(location,book,revision),
 CHECK((previous_cost IS NOT NULL OR cost IS NOT NULL) AND (previous_cost IS NULL OR cost IS NULL OR previous_cost<>cost))
);
CREATE TABLE IF NOT EXISTS sale_open_prices (
 sale TEXT NOT NULL, book TEXT NOT NULL, location TEXT NOT NULL, revision INTEGER NOT NULL,
 unit_price BIGINT NOT NULL CHECK(unit_price BETWEEN 1 AND 999999999), catalog_price BIGINT CHECK(catalog_price>=0),
 operator TEXT NOT NULL, at TEXT NOT NULL, PRIMARY KEY(sale,book),
 FOREIGN KEY(sale,book) REFERENCES sale_lines(sale,book),
 FOREIGN KEY(location,book,revision) REFERENCES open_price_reviews(location,book,revision)
);

CREATE TABLE IF NOT EXISTS archived_return_cases (
 id TEXT PRIMARY KEY, location TEXT NOT NULL, shift TEXT NOT NULL REFERENCES shifts(id),
 operator TEXT NOT NULL, created_at TEXT NOT NULL, snapshot TEXT NOT NULL, source_id TEXT NOT NULL,
 albaran TEXT NOT NULL, folio TEXT NOT NULL, dia TEXT NOT NULL, importe TEXT, pagos_json TEXT NOT NULL,
 motivo TEXT NOT NULL, intent_hash TEXT NOT NULL,
 estado TEXT NOT NULL CHECK(estado IN ('pendiente','resuelta','rechazada')), revision INTEGER NOT NULL CHECK(revision>=1)
);
CREATE INDEX IF NOT EXISTS archived_returns_by_source ON archived_return_cases(location,albaran,estado);
CREATE INDEX IF NOT EXISTS archived_returns_by_status ON archived_return_cases(location,estado,created_at,id);
CREATE TABLE IF NOT EXISTS archived_return_lines (
 case_id TEXT NOT NULL REFERENCES archived_return_cases(id), linea INTEGER NOT NULL, articulo TEXT, titulo TEXT,
 original_quantity BIGINT NOT NULL, requested_quantity BIGINT NOT NULL CHECK(requested_quantity>0 AND requested_quantity<=original_quantity),
 precio TEXT, descuento TEXT, importe TEXT, PRIMARY KEY(case_id,linea)
);
CREATE TABLE IF NOT EXISTS archived_return_decisions (
 case_id TEXT NOT NULL REFERENCES archived_return_cases(id), revision INTEGER NOT NULL,
 estado TEXT NOT NULL CHECK(estado IN ('resuelta','rechazada')), referencia TEXT NOT NULL,
 operator TEXT NOT NULL, at TEXT NOT NULL, PRIMARY KEY(case_id,revision)
);
