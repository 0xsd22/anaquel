# Mexico: SAT, CFDI, and the current integration boundary

[Handbook](README.md) · [International adaptation](international.md)

## What is available today

| Mode | Result |
| --- | --- |
| Public demo | Fictional invoice documents using `urn:anaquel:demo`; no SAT/PAC call and no fiscal validity |
| Repository fiscal test code | CFDI 4.0 test signing, PAC test transport, queues, recovery, and cancellation-related workflows |
| Production Mexican invoicing | Not a turnkey supported configuration in this release; requires implementation and validation |

“Connect SAT” is not a login-password field. In a typical provider-based workflow, a business supplies its issuer configuration and CSD signing material, creates the invoice XML, and submits it to an authorized certification provider (PAC). Consult the SAT's [CSD procedure](https://www.sat.gob.mx/gobmx/Paginas/ficha_108_cff.html) and [authorized-provider directory](https://wwwmat.sat.gob.mx/aplicacion/30796/proveedor-de-certificacion-de-factura-electronica-). These explain the external requirements, not an integration already completed by Anaquel.

## Why production credentials cannot simply be pasted in

[The transport](../fiscal/solucion_factible.rb) uses `testing.solucionfactible.com`. [SandboxSigner](../fiscal/firma_ensayo.rb) and [SatPublicFixture](../fiscal/ensayo_pac.rb) pin a public test issuer, recipient, certificate, ZIP checksum, and XSLT inventory. Workers use `fiscal_test_*` tables. These are deliberate test contracts, not arbitrary production-certificate loaders. Do not replace constants or remove validation checks to pretend the sandbox is production-ready.

## Developer setup for a private fiscal rehearsal

Use a dedicated private installation started with `app.rb`, never the public demo. Start with a separate PostgreSQL rehearsal database and synthetic sales. Required assets include the exact public SAT test kit expected by `SatPublicFixture::KIT_SHA` and the compatible local XSLT set expected by `SandboxSigner::STYLES_SHA`. They are not bundled here. A newer or differently packaged kit must be reviewed and tested; it may fail the pinned checks. Check certificate validity as well.

| Variable | Purpose |
| --- | --- |
| `DATABASE_URL` | Web application's rehearsal database |
| `ANAQUEL_FACTURA_ENSAYO` | `1` enables fiscal rehearsal features |
| `ANAQUEL_FIRMA_ENSAYO_DIR` | Private signing-resource directory |
| `ANAQUEL_PAC_TEST_DATABASE` | Worker database; use the same rehearsal data as the web application |
| `SF_TEST_USER`, `SF_TEST_PASSWORD` | PAC sandbox credentials held in a secret manager |
| `SF_TEST_ISSUER`, `SF_TEST_RECIPIENT` | Test RFCs matching the fixture/signer constants |
| `ANAQUEL_ZONA` | Store's fiscal business timezone |

Prepare an existing, private, empty directory with the exact verified resources:

```sh
bundle exec ruby fiscal/preparar_firma_ensayo.rb /private/test-signing /private/sat-test-kit.zip /private/test-xslt
```

The command materializes test signing files and verifies the resource hashes. Consult `SandboxSigner#mappings` and the Facturación classification workflow before generating a document; signing assets alone do not configure the store's product classifications. The system also needs web credentials, a location, and synthetic transactions.

The worker entry point is:

```sh
bundle exec ruby fiscal/cola.rb resumen
bundle exec ruby fiscal/cola.rb una-vez
# For a supervised, continuously running private test worker:
bundle exec ruby fiscal/cola.rb servir
```

`una-vez` and `servir` contact the PAC **test** service for queued work. Run them only after reviewing the rehearsal queue and credentials. The web process and fiscal worker are separate services. Some standalone rehearsal utilities need `/usr/bin/unzip` or `/usr/bin/xsltproc`; the general demo Docker image is not a complete fiscal-rehearsal environment.

Relevant entry points include [income worker](../fiscal/worker.rb), [queue](../fiscal/cola.rb), [credit-note worker](../fiscal/credit_worker.rb), [global worker](../fiscal/global_worker.rb), and [generated-income rehearsal](../fiscal/ensayo_ingreso_generado.rb). They are developer tools; inspect their arguments and resources rather than assuming an end-user setup wizard exists.

## Work needed before real issuance

Implement an explicit production provider adapter and protected CSD loader; configure issuer RFC/name/regime/postcode and store locations; validate recipient data, catalog classifications, taxes, payment methods, and document types with the business's fiscal requirements. Test income invoices, applicable credit notes/global invoices, cancellation and substitution, duplicate submission, provider timeout recovery, XML verification, and status reconciliation.

Store original XMLs, acknowledgments, IDs, and audit trails durably. Separate sandbox and production credentials, databases, and services. Build backup/restore and certificate-expiry procedures. Do not assume that a printed ticket is a CFDI or that an apparently successful network response proves a valid stamped document. This release does not certify the store's compliance or provide universal Mexican tax treatment for every book/product.
