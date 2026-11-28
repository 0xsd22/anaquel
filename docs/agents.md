# Start with an agent

[Handbook](README.md) · [Repository instructions](../AGENTS.md)

Anaquel has a Ruby CLI and a discoverable HTTP API. An agent can inspect its actual permissions and request schemas before acting. It does not need to infer endpoints from screenshots. There is no bundled Anaquel MCP server; use the CLI or HTTP API with the agent's existing tools.

## Fastest evaluation

Give your agent this brief:

> Clone https://github.com/0xsd22/anaquel. Read AGENTS.md and docs/README.md. Start a private local demo with `bundle install` and `bundle exec ruby bin/demo.rb`, or use Docker as described in README.md. Verify `/health`, then show me the local URL and how to open the Gerencia and Caja roles. Use only fictional data. Explain the current country/currency/fiscal limitations before proposing real-store use. Do not provision paid services or contact a fiscal provider as part of this evaluation.

The public demo at https://www.anaquel.xyz needs no setup. It is for exploration, not storing a business's records. Its API also depends on the visitor cookie, so a key copied from that demo is not a standalone production API credential. For repeatable agent work, use your own local demo or a private store deployment.

## Connect to your store

1. Deploy a private store using [the deployment guide](deployment.md).
2. Sign in and open **Mi cuenta → Claves de API**. Create a named **Solo lectura** key for the agent initially. Grant **Lectura y escritura** only when its task needs authorized writes. Keys inherit the owner's role/location; discovery shows the effective permissions.
3. Supply `ANAQUEL_API_URL` and `ANAQUEL_API_KEY` through your agent runner's secret mechanism. The URL is the installation's HTTPS origin (optionally ending in `/api/v1`); do not use the GitHub URL. Never put the key in a prompt, issue, screenshot, or committed file.
4. From the repository, run:

```sh
ruby bin/anaquel --help
ruby bin/anaquel whoami
ruby bin/anaquel discover --mine
ruby bin/anaquel discover --schemas
ruby bin/anaquel find inventario
ruby bin/anaquel search 'a title from your catalog'
```

The CLI itself uses Ruby's standard library; the server requires its bundled dependencies. You can also download the CLI from your installation's `/descargas/anaquel`. `/guia-de-agentes` is the interactive guide, and `/api/v1/openapi.json` is the authenticated contract.

For a complete paginated read, use `ruby bin/anaquel list RUTA --all` after confirming that the route supports pagination. Output is one JSON object per page, not one merged array. Use `--param NAME=VALUE` for filters; keep route names separate from query strings. `batch` accepts up to eight GET queries. Revoke the agent key from the account when it is no longer needed.

## Reliable writes

First read the route schema and current record. Prepare a JSON body and an operation ID; then use:

```sh
ruby bin/anaquel write RUTA --file request.json --key bookstore-operation-0001
```

`RUTA` is a discovered write route, not a literal endpoint. The operation key is an idempotency identifier, **not** the API credential. Keep it stable when retrying the same operation with the same actor, route, and body. If the response is lost, reconcile or retry identically; do not generate a new key and duplicate the write. A changed business operation needs a new identifier. Review conflict responses rather than retrying changed quantities blindly.

A concrete, limited workflow is `purchase-draft --line PRODUCT_ID=2 --key bookstore-order-0001`. It creates a draft for review; it does not mean goods were received. Do not turn a historical ticket into a new `ventas` write during migration.

## Deployment brief for an agent

Copy and fill in this brief; references to secrets should point to a secure store rather than contain secret values:

> Deploy my own Anaquel instance from my fork. Read docs/deployment.md and docs/international.md first. Country: [country]. Currency: [currency]. Business timezone: [IANA timezone]. Language: [language]. Store/location IDs: [IDs]. Hosting preference: Railway + Neon. Authorized accounts/projects: [references]. Budget and region constraints: [constraints]. Credential source: [secret-store references]. Prepare a staging deployment, configure HTTPS and healthchecks, create separate staff credentials, and document backup/restore. Report localization or fiscal implementation gaps honestly. Before changing the live store or incurring costs, use the authorization I have given; ask only for missing required authorization. Finish with deployed URLs, commit, verification results, and recovery instructions without secrets.

## Migration brief for an agent

> Read docs/migration.md and the source of migration/catalog.rb and migration/reconcile.rb. Source software/version: [name/version]. Country/currency/timezone: [values]. Export location: [private path]. Cutoff: [timestamp with timezone]. Scope: [catalog, opening stock, obligations, historical reporting, fiscal originals]. Work against a restored source copy and a separate empty rehearsal target. Inventory the files and schemas, record hashes and source IDs, produce the field map and exception report, and identify unavailable importers before importing. Run a repeatable rehearsal; independently reconcile stock, sales, invoices, open orders, and consignments. Do not replay history as live sales, infer missing values, overwrite the production source, or publish business data. Provide a cutover/rollback plan and a plain-language report of what is and is not migrated.

## Expected handoff

An agent should leave a reproducible runbook, exact commit/configuration references, credential-storage locations (not values), verification evidence, unresolved issues, and rollback steps. For migrations also provide the source manifest, mapping, import ledger, totals, exceptions, and restored-copy instructions. Avoid declaring success from “the script exited zero” alone.
