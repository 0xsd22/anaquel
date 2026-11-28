# Deploy your bookstore

[Handbook](README.md) · [Agent quickstart](agents.md)

## Choose the right mode

| | Public / private demo | Your store |
| --- | --- | --- |
| Application | `bin/demo.rb` | `app.rb` |
| Database | Separate SQLite database per visitor | Dedicated PostgreSQL database |
| Initial data | Fictional, automatically seeded | Empty; import or create your own catalog |
| Credentials | Demo role buttons | Individual staff/API keys |
| Persistence | Optional private mounted directory | PostgreSQL; back up separately |
| Fiscal behavior | Simulated documents only | Production tax integration still requires development |

**The Docker image defaults to demo mode.** Setting `DATABASE_URL` alone does not change this: the demo deliberately discards external database and fiscal credentials. Override the start command for a store.

## Recommended starting architecture: Railway + Neon

Our suggested starting point is one Railway web service and one dedicated Neon PostgreSQL database, in nearby regions. Railway runs the Ruby application and HTTPS endpoint; Neon stores the business data. This is a deployment recommendation, not a requirement or a promise of free hosting. Review current pricing, availability, backup retention, and data-residency requirements with each provider.

An alternative is Railway with its own PostgreSQL service, which keeps infrastructure in one account. A VPS or another Docker host plus managed PostgreSQL can also run the app, but you must manage TLS, networking, updates, monitoring, and recovery yourself. No payment or fiscal provider is automatically connected by choosing a host.

### 1. Prepare code and the database

1. Fork this repository into your own GitHub account. Keep credentials and real exports out of Git.
2. Create a separate Neon project/database for the store and another for rehearsal/staging. Select a region near the Railway service.
3. In Neon's **Connect** dialog select the correct branch, database, and role. Copy the **direct** PostgreSQL connection string and retain its TLS settings. Store it as a secret, not in this document or a shell transcript.
4. Use a database owner/schema role for initial deployment: startup creates tables, indexes, views, and functions. Restrict access to this dedicated database.

For this version, start with the direct connection: `app.rb` runs schema setup on startup and the application uses database transactions and cursors. Do not substitute a transaction-pooler endpoint without testing those operations. Scaling connection counts should be a deliberate later change. See [Neon connection setup](https://neon.com/docs/connect/connect-from-any-app) and [pooling constraints](https://neon.com/docs/connect/connection-pooling).

### 2. Create an initial staff credential

Run the following locally in a private directory outside the repository. It creates files with private permissions and does not print the key. Set the operator and location to your own store values before running it. The location must exactly match the location used in your inventory import.

```ruby
# Save as bootstrap.rb in your private directory; run: ruby bootstrap.rb
require "json"
require "digest"
require "securerandom"
File.umask(0077)
key = SecureRandom.urlsafe_base64(32)
actor = {"operator"=>"Store manager", "role"=>"gerencia", "location"=>"Main store"}
File.write("manager-key.txt", key, mode:"wx", perm:0600)
File.write("actors.json", JSON.generate(Digest::SHA256.hexdigest(key)=>actor), mode:"wx", perm:0600)
puts "Created manager-key.txt and actors.json; store both privately."
```

Put the contents of `actors.json` in Railway's secret variable `ANAQUEL_ACTORES`. Use the original key from `manager-key.txt` at the login screen. Create a separate random key and digest entry for each staff member; do not replace existing entries when adding someone. Roles are `gerencia`, `caja`, `almacen`, `contabilidad`, and `compras_agente`. The last is an API role, not a normal browser login.

Once signed in, staff can create scoped agent keys in **Mi cuenta → Claves de API**. See [agents](agents.md).

### 3. Configure Railway

Create a service from your GitHub fork. Railway detects the root `Dockerfile`. Configure these service variables:

| Variable | Store value |
| --- | --- |
| `DATABASE_URL` | Your private direct PostgreSQL URL with TLS |
| `ANAQUEL_ACTORES` | JSON object produced above |
| `BIND` | `0.0.0.0` |
| `PORT` | `8080`, matching the public target port |
| `ANAQUEL_ZONA` | `America/Mexico_City` for that timezone; see country limitations before changing it |
| `ANAQUEL_MODO_CAJA` | `operacion` for the intended operational UI; this does not enable payment processing or production tax support |

Set the **Start Command** to:

```text
/app/bin/demo-entrypoint bundle exec ruby app.rb
```

Despite its name, the entrypoint accepts any command and drops root privileges before running it. Railway's custom command can override the image entrypoint, so include it explicitly. See [Railway start commands](https://docs.railway.com/deployments/start-command).

Set healthcheck `/health`, allow 120 seconds for startup initially, and start with one replica. Leave Railway Config File empty unless you deliberately maintain a currently supported config format. Do not add a legacy `railway.json` based on old examples. Configure a restart policy and monitor deployment errors.

Deploy and verify that `/health` succeeds, `/app` shows the normal login, and unauthenticated API access is denied. Then log in and check your own operator/location. An empty catalog is expected. A demo role chooser means you are running the wrong start command.

### 4. Domain and HTTPS

First verify the Railway-generated HTTPS URL. Add your custom domain in the service's networking settings, targeting port 8080. Copy **both** the CNAME and ownership TXT records returned for your own domain; do not reuse the public Anaquel demo's DNS values. Wait for verification and a valid certificate, then test a real GET request and login.

For a DNS provider that cannot flatten a root CNAME, use `www.your-domain` for Railway and redirect the root domain to it. GoDaddy supports root-domain forwarding: select HTTPS, Permanent (301), and no masking; keep the `www` CNAME pointing to Railway. [Railway domain documentation](https://docs.railway.com/networking/domains/working-with-domains) · [GoDaddy forwarding](https://www.godaddy.com/help/forward-my-godaddy-domain-12123).

### 5. Persistence, backups, and upgrades

Store mode persists records and browser-session digests in PostgreSQL. Sessions renew with activity, expire after 24 hours idle, and have a 7-day maximum. Browser cookies are session cookies; browser session restoration can preserve them. Explicit logout revokes the session.

Enable database backups with retention appropriate to the store. Also keep an encrypted independent logical export using PostgreSQL backup tools. Restore into a separate database and verify catalog counts, stock, sales, and outstanding obligations; a successful backup job alone does not prove restoration works. Preserve any separately mounted fiscal XML/archive files and credentials through your private backup process. Do not store secrets in public GitHub artifacts.

Before each upgrade: record the deployed commit, back up, rehearse startup against a restored database, and check schema changes. Rolling back an image does not reverse database changes. Avoid destructive schema rollback; choose a tested restore or forward fix. Test scanning, a sale/return, stock, and reports in staging before changing the store.

Monitor health, error rates, database capacity/connections, and backup success. Choose an operational plan for network outages: the browser's pending-operation recovery is not full offline POS support. Reuse the same idempotency key when retrying a submitted write.

## Deploy only a demo

Use the Docker defaults, or explicitly set `/app/bin/demo-entrypoint bundle exec ruby bin/demo.rb`. Keep one replica. No Neon/PostgreSQL connection is needed.

To retain isolated visitor workspaces through deployments, attach a Railway volume at `/data` and set `ANAQUEL_DEMO_DATA_DIR=/data/anaquel-demo`. Keep `ANAQUEL_DEMO_TTL=86400` for 24-hour idle expiry; the maximum workspace lifetime is 7 days. Without this directory, data is temporary. This directory must belong exclusively to the demo; it is not a store backup location. [Railway volumes](https://docs.railway.com/volumes).

## Common setup failures

| Symptom | Check |
| --- | --- |
| Demo appears instead of your store | Start command must run `app.rb` |
| Login fails | Original key versus SHA-256 digest; valid JSON; correct role |
| Empty stock after import | Exact `location` match; selected database/branch |
| Healthcheck fails | Startup logs, database TLS/credentials, schema permissions, `BIND` and port |
| Domain returns 404 | CNAME, TXT ownership verification, service and target port |
| Certificate warning | Wait for issuance; verify domain spelling and DNS destination |
| Data disappears on demo restart | Volume, data-directory variable, and entrypoint permissions |
| Slow first database connection | Provider compute startup, region, and plan behavior |
