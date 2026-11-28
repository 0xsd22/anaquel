# Adapting Anaquel for a bookstore in any country

[Handbook](README.md)

Catalog, stock, purchasing, consignment, holds, and reporting are useful bookstore concepts across countries. The current implementation is not fully localized: the interface is Spanish, money formatting commonly uses `es-MX`/`MXN`, amounts generally use integer hundredths, and several browser date calculations explicitly use `America/Mexico_City`. Mexican fiscal code is separate and test-oriented.

You may deploy a rehearsal anywhere. Before using it as the store's system of record, verify and implement the adaptations below. There is no `COUNTRY` or `CURRENCY` environment switch that completes this work today.

| Area | Current behavior | Work required for another locale |
| --- | --- | --- |
| Language | Spanish UI and domain terms | Translate labels, errors, receipts, and help; preserve API field names unless versioning the contract |
| Currency | MXN labels/formatting; money commonly in integer cents | Centralize currency/precision, review rounding and every amount parser/export; do not relabel MXN as another currency or combine currencies |
| Business dates | Server `ANAQUEL_ZONA`; some UI dates hardcoded to Mexico City | Configure store timezone and update browser calculations; test midnight, daylight saving, closed days, and year comparisons |
| Taxes | Mexican CFDI models and sample classifications | Implement local tax rates, inclusive/exclusive pricing, exemptions, rounding, and any required invoice/fiscalization process |
| Receipts/invoices | Current Spanish formats and Mexican fiscal assumptions | Local required fields, numbering, returns/credit notes, retention, and permitted corrections |
| Payments | Recorded cash/card workflows | Local methods and terminal reconciliation; implement actual provider integrations separately |
| Identifiers | Internal codes, ISBNs, and aliases | Preserve source IDs, leading zeros, editions, non-book items, and local barcode formats |
| Privacy and hosting | Operator/customer data in your deployment | Select regions, access policy, retention, backup handling, and lawful processing appropriate to the store |
| Supplier interchange | Receipt previews and API workflows | Build/validate any local EDI or distributor-specific adapter; SINLI and other formats are not a universal turnkey connector here |

Start implementation review at [store.rb](../store.rb), [cashier UI](../web/caja.js), [management UI](../web/mesa.js), [sales reporting](../web/mesa_ventas.js), and [fiscal modules](../fiscal). Changing `ANAQUEL_ZONA` alone does not update every browser timezone.

Use a country acceptance matrix with sample sales, discounts, returns, tax treatments, payment methods, midnight transactions, and printed outputs. Compare results against the store's accountant-approved expected values. Keep fiscal credentials disabled until the relevant integration is implemented and validated. For Mexico, follow [SAT/CFDI status and setup](mexico-sat.md).
