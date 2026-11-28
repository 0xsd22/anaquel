# Anaquel handbook / Guía de Anaquel

Start here if you run a bookstore or are an agent helping one. The guides use English for international readers and retain the Spanish labels shown in the application.

Anaquel provides bookstore workflows and source code you can adapt. The current interface is Spanish, money is presented as MXN, and fiscal integrations are Mexico-specific test implementations. It is **not yet a country-neutral, production-certified tax system**. Read the country guide before using real transactions outside the supported assumptions.

| Task | Guide |
| --- | --- |
| Give an agent a clear setup brief | [Agent quickstart and handoff prompts](agents.md) |
| Host your own installation | [Railway + Neon deployment](deployment.md) |
| Connect a scanner, printer, or payment terminal | [Hardware and payments](hardware.md) |
| Adapt currency, taxes, language, and business dates | [Stores in any country](international.md) |
| Understand Mexican SAT / CFDI integration | [Mexico and SAT](mexico-sat.md) |
| Move from Geslib or another system | [Extraction, migration, and reconciliation](migration.md) |
| Inspect API request/response schemas | [OpenAPI](openapi.json), or authenticated `/api/v1/openapi.json` |

Try the [public demo](https://www.anaquel.xyz) with fictional data. A real store needs its own deployment, database, staff credentials, backups, and any country-specific adaptations. Do not put customer records into the public demo.

The [license](../LICENSE) permits internal commercial use, modification, and free redistribution. Selling copies or licenses to the software is prohibited; services and hosted access are treated separately in the license. “Source available” describes this more precisely than “open source.”

Documentation checked against repository behavior and linked provider documentation on 2026-11-28. Deployment examples are instructions, not a claim that every provider/country/hardware combination has been tested.
