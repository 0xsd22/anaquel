# Migrate from Geslib or another bookstore system

[Handbook](README.md) · [Agent handoff prompt](agents.md#migration-brief-for-an-agent)

The goal is to preserve meaning and auditability, not just copy rows. Use the same process for Geslib, another POS/ERP, spreadsheets, or a custom application, but build mappings against the actual source version. The source remains the authority until the store accepts the reconciled migration and switches over.

## What the public repository can do today

| Capability | Status |
| --- | --- |
| Import normalized catalog and non-negative opening stock | Available: `migration/catalog.rb`, empty target required |
| Compare independently exported source/target totals | Available: `migration/reconcile.rb` |
| Preview supplier PDF/XLS/XLSX receipts | Available; not an importer for the whole store/history |
| Read historical-reporting structures | Code exists, but depends on separately populated publication/archive structures and some fixed legacy assumptions |
| Extract any Geslib installation automatically | Not bundled; version-specific export/restore and mapping required |
| Import all historical sales, invoices, consignments, orders, and archives | Not a complete generic pipeline in this release |
| Turn on historical screens just by importing catalog CSV | Not supported |

In particular, [historical reporting](../historia.rb) expects additional `pilot_hist_*`/opening structures and branch/publication conventions that normal `db.setup` does not provide. An agent must implement and validate those adapters and remove inappropriate fixed assumptions for the new store. Do not manufacture publication flags to expose incomplete data.

## 1. Collect a small intake brief

Record software/vendor and exact version; cloud versus local installation; database engine/version if known; store and warehouse IDs; currency and decimal precision; timezone; language/encoding; active modules; history date range; and the intended cutoff timestamp. Record whether the scope is opening balances only or full searchable history.

Ask what records must remain legally or operationally accessible, who owns the export authorization, and what downtime is acceptable. Keep personal/fiscal data private and minimize it in samples shared with an agent. Do not upload a real backup to the public demo.

## 2. Extract from Geslib

There is no reliable universal menu path or database schema across Geslib versions. Identify the specific product/version from the installed application's information screen or contract before following any instructions. Do not confuse unrelated products with similar names.

Use, in order of availability:

1. The installation's supported full backup/export procedure, requested from its administrator or vendor. Obtain restore instructions, engine/version, attachments, and a data dictionary.
2. Supported CSV/Excel or API exports with stable IDs, full date coverage, and all pages. Export transaction **headers and lines**, not just dashboard summaries.
3. An authorized read-only extraction from a **restored copy** of the database, using its actual schema. Identify relationships and business meanings before writing extraction SQL. Keep the live source untouched.

A web-shop feed or catalog export may contain descriptions and availability without transaction history, payment breakdowns, supplier ownership, or open obligations. SINLI exchanges are also not evidence of a complete business backup. Obtain the missing datasets separately.

There is an independent [Geslib export-file parser](https://github.com/numaxlab/geslib-files) whose own documentation describes reading Geslib exports. It is not included or tested as an Anaquel migration adapter. Inspect the exact format/version and license before considering it; a parser alone does not recover every historical dataset. Vendor-specific click paths and credentials must come from the store's own supported documentation.

### Export request you can send to the source-system administrator

> We are preparing an authorized migration of our bookstore. Please provide a restorable backup and/or complete machine-readable exports for our exact software version, with the extraction timestamp, currency, encoding, and timezone. Include catalog and all identifiers; warehouses and stock balances; suppliers and ownership/consignment lots; sales and returns with headers, lines, discounts, taxes and payments; invoices and original fiscal files/statuses; supplier orders, receipts and returns; open customer orders/holds, vouchers/credits and balances. Preserve original IDs and links between documents, lines, products and parties. Include deleted/cancelled-state definitions, a schema/data dictionary, restore instructions, and independent control totals by store/date/currency. Identify any data excluded by the export, retention window, pagination, or optional modules.

This is a template, not an instruction for an agent to send messages without authorization.

## 3. Extract from other software

| Source access | Extraction approach |
| --- | --- |
| Supported API | Use a read-only token, follow pagination/rate limits, capture stable IDs and deletion/cancellation states; save raw responses and export timestamps |
| CSV/XLSX reports | Export all dates/locations and both details and totals; preserve codes as text and document delimiter, encoding, decimal/date formats |
| Database backup | Use the vendor's backup method and a compatible isolated restore; inspect keys/schema and query the restored copy read-only |
| PDF reports only | Preserve PDFs, extract/OCR into reviewable staging files, and manually resolve uncertain fields; do not promise a lossless full migration |

A database copy must be internally consistent. Do not simply copy a live database file or invent a `pg_dump`/SQL Server/MySQL command before identifying the actual engine, permissions, backup method, and restore procedure. SaaS exports may omit old/deleted records; ask the provider to explain coverage.

## 4. Keep evidence and map fields

Store exports outside the repository in a private workspace with `raw/`, `normalized/`, `reports/`, and `logs/`. Keep originals immutable. Create a manifest recording source/version, cutoff, extraction time, timezone/currency, each file's SHA-256, row count, date coverage, and known exclusions. Hash the original bytes before conversion.

Create an explicit mapping sheet:

| Entity | Preserve / resolve |
| --- | --- |
| Product | Source primary key, internal code, ISBN/aliases, edition, title, author, price/cost and currency |
| Stock | Location, physical/on-hand versus available/reserved, owned versus consigned, negative balances |
| Sale/return | Original document and line IDs, timestamps, signs, quantities, tax/discounts, payment splits, links to returns |
| Invoice | Fiscal identifier, original XML/PDF/acknowledgments, state and sale links |
| Supplier obligation | Supplier, original order/receipt/line, remaining quantity, cost, currency, ownership and lot |
| Customer obligation | Hold/order, deposit/credit/voucher, outstanding balance, expiry and fulfilment state |

Retain a source-ID → target-ID crosswalk and one import-ledger entry per source object/batch. ISBN alone is not a primary key: editions, duplicate ISBNs, and non-book merchandise need their own identities. Do not strip leading zeros, merge by title, guess tax treatment, or convert null/missing values to zero. Distinguish signed returns from new sales and document totals from product-line totals.

## 5. Runnable catalog/opening-stock rehearsal

The included example files are fictional and follow the importer exactly:

- [books.csv](examples/migration/books.csv): `legacy_id,isbn,internal_code,title,author,price_cents,cost_cents`
- [stock.csv](examples/migration/stock.csv): `legacy_id,location,quantity`

Use UTF-8 CSV with a header row. `legacy_id` becomes the product ID; `internal_code` must be unique. Prices are non-negative integer **MXN cents under the current importer convention**; `cost_cents` may be empty. Quantities must be non-negative integers. Each `(legacy_id,location)` stock row must be unique and refer to a catalog item. The location must match staff configuration. The importer does not populate every publisher/author/ownership metadata structure.

For a disposable local rehearsal, set `DATABASE_URL` to a new SQLite path **outside the repository**, for example `/private/path/rehearsal.sqlite`, then run from the repository root:

```sh
bundle exec ruby migration/catalog.rb docs/examples/migration/books.csv docs/examples/migration/stock.csv
```

For a network store use a **separate empty PostgreSQL rehearsal database**, not the current production database. The importer calls `db.setup`, requires an empty catalog, uses a transaction, and records file fingerprints. Re-running the exact same files does not import twice; changed files are rejected after the opening has been registered. There is no dry-run flag or replace-existing mode. Correct input by creating a fresh rehearsal target, not by deleting import markers from a live store.

Negative stock, multiple currencies, supplier ownership, reservations, open balances, and historical documents require explicit additional adapters. Report these before importing; never clamp them to zero or treat all consigned inventory as owned. The catalog importer does not complete the migration on its own.

## 6. Separate opening balances from historical transactions

Choose the cutover timestamp once. Opening stock is the balance at that timestamp. Historical transactions explain how the source got there; replaying them through current sales/receipt APIs will change the opening stock again and can duplicate revenue or invoices.

For full history, build a staging adapter that preserves source IDs, headers/lines/payments and states, validates them, and publishes read-only historical structures only after reconciliation. For an opening-only migration, preserve the old system or an independently usable archive for historical lookup. State explicitly which historical questions the new installation cannot answer.

Do not regenerate or reissue historical fiscal invoices as part of import. Preserve original files and their statuses and link them to the migrated records where supported. Missing originals belong in an exception report.

## 7. Reconcile independently

Export source control totals directly from the source and target control totals independently from the imported database. Do not calculate both sides from the same transformed CSV. The included reconciler expects these five UTF-8 files in **each** directory:

| File | Key columns | Integer measures |
| --- | --- | --- |
| `stock.csv` | `legacy_id,location` | `quantity` |
| `ventas.csv` | `business_date,currency,method,kind` | `documents,amount_cents` |
| `facturas.csv` | `uuid` | `documents` |
| `pedidos.csv` | `document,line,legacy_id` | `open_quantity` |
| `consignacion.csv` | `supplier,document,legacy_id,location` | `quantity,amount_cents` |

Use unique nonempty keys. Empty domains still need header-only files and a recorded explanation that they are out of scope or truly empty. Do not use that shortcut to hide an incomplete export. Source and target must use the same mapped IDs, business-day rules, currency units, and sign conventions.

```sh
bundle exec ruby migration/reconcile.rb /private/source-controls /private/target-controls /private/reconciliation
```

Exit code 2 means differences were found; missing rows are distinguished from zero. The report includes source-only rows, target-only rows, and value differences. It does not generate the control exports or validate every invoice/line/relationship. Add checks for catalog uniqueness, orphan relationships, date coverage, line-to-header amounts, tax/discount totals, payment splits, ownership lots, and original-file hashes.

Review a sample of ordinary sales, mixed payments, returns, cancelled documents, partial receipts, multi-location stock, consignment lots, and customer credits against the original application. Resolve each discrepancy or document an owner-accepted exception before cutover.

## 8. Cutover and recovery

Rehearse from the original export until the process is repeatable. Record scripts, versions, manifest, crosswalk, ledger, counts, and reconciliation. Confirm required country-specific adaptations separately.

At cutover, pause source writes during the agreed window, take the final consistent export/backup, and apply the rehearsed full or delta process with duplicate detection. Reconcile again before staff begin entering new transactions. Keep the source backup and an accessible historical archive. Make clear which system accepts new transactions; avoid parallel uncoordinated entry.

Prepare rollback before switching: retain the previous service and database snapshot, define who decides to revert, and account for any transactions entered after cutover. Restoring an old snapshot without preserving those new transactions loses business activity. Do not delete the old system merely because the initial import completed.
