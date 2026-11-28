# Barcode scanners, printing, and payments

[Handbook](README.md)

## Barcode scanner: keyboard mode

Anaquel's browser UI accepts scanner input as keyboard text followed by Enter. There is no device-pairing wizard or serial-port driver in the app. USB HID keyboard mode is the simplest path; a Bluetooth scanner must be paired to the operating system in keyboard mode. Compatibility depends on the device and its configuration, so test your actual scanner rather than buying on a model-name promise.

1. Connect/pair the scanner using its manufacturer's instructions. Select **USB HID / keyboard wedge** (or Bluetooth HID), not a serial/COM mode.
2. Configure an **Enter/CR suffix** and no extra prefix. Match the scanner's keyboard layout to the computer.
3. Open a plain text editor and scan a book. Verify the exact identifier and that each scan ends on a new line. Preserve leading zeros. Configure the symbologies actually used by your books/labels; ISBN book barcodes are commonly EAN-13.
4. In a rehearsal store, create/import the product with its ISBN or internal code, price, and stock. An identifier is a lookup key, not an automatic catalog-data download.
5. Open **Caja**, sign in with the right operator, open a turno, and focus the product search field. Scan one item, then the same item twice. Check the selected edition, quantity, and total before completing a test sale.
6. Try an unknown barcode and a duplicate/ambiguous ISBN. Resolve the selection shown by the UI; do not let an agent guess a product from the title.

If a scan types text but does not add a book, check focus, the Enter suffix, open turno, and any unresolved readings. If characters differ from the printed identifier, check the scanner's keyboard locale and prefix/suffix configuration. Rapid scans are queued, but ambiguous products and missing/open prices still require resolution.

Scanning is also used in product selectors, inventory tasks, and supplier returns; follow the field's label and submit behavior. These are distinct workflows: scanning into a receipt draft does not itself confirm stock receipt.

Implementation: [cash register input](../web/caja.js), [product autocomplete](../web/mesa_autocompletar_producto.js), [supplier-return scanner](../web/mesa_devolver_escaner.js).

## Receipt and label printers

Printing uses the browser/operating-system print dialog, not a direct ESC/POS connection. Install the printer normally and first print an OS test page. In Anaquel choose the relevant receipt/label print action, select the printer, disable browser headers/footers, and check scaling and margins in preview.

Cash-movement slips use a 72 mm content width; product labels currently use a 62 × 54 mm page. Do not assume every 58 mm printer or label roll will fit. Test the actual output and adapt the print CSS to your printer/media where needed. Check text, totals, barcode readability, clipping, and a second scan of the printed barcode.

See [cash-slip CSS](../web/comprobante_efectivo.css), [label CSS](../web/etiqueta.css), and [POS print styles](../web/pos.css). Silent printing, automatic drawer opening, serial printers, and fiscal printers are not provided as generic built-in integrations. A drawer opened by an OS printer driver is device configuration, not an Anaquel command.

## Card terminal and other payment methods

Anaquel records payment information and terminal references; it does not automatically charge a bank card. Complete the payment on the store's terminal/provider, verify its result, and record the corresponding payment and voucher reference in Anaquel. Reconcile the terminal batch against the closed turno. Never enter card numbers, CVV, or PINs into reference fields.

An integrated terminal, online payment gateway, mobile wallet, or country-specific payment rail requires a separate adapter and end-to-end settlement/refund testing. The public demo uses fictional payments. `ANAQUEL_MODO_CAJA=operacion` changes the intended UI mode; it is not payment-provider configuration.

For an agent, `ruby bin/anaquel reconcile-terminal TURNO --file vouchers.csv` compares a UTF-8 CSV with headers `folio,tipo,importe`; use `cobro` or `devolucion` and positive decimal amounts in the current currency convention. See `/guia-de-agentes` for the full contract. A report can return successfully while still containing differences.

## Importing supplier documents

The existing preview flow accepts PDF, XLS, and XLSX supplier documents. Use **Recibir PDF o Excel**, review supplier/reference, matched editions, quantities, costs, and modality, then confirm explicitly. This is a receipt workflow, not a universal historical-data importer. PDF extraction/OCR can misread codes and decimal separators. The Docker image includes extraction dependencies; source-only installations must install the dependencies used by the chosen parser.

## Before a real opening day

Rehearse scanning, duplicate/unknown identifiers, receipt printing, label rescanning, a payment recorded from the terminal, a return, and turno reconciliation in your own staging environment. Test the store's network outage/recovery procedure. Record device configuration so another employee or agent can reproduce it.
