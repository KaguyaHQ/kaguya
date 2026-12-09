# Deploying Kaguya

Kaguya ships as a Phoenix LiveView app with a dedicated Postgres database,
Meilisearch for search, and (optionally) Grafana Alloy for metrics.

There are two ways to run it:

- **`deploy/` (this directory)** is the app stack **without** a bundled reverse
  proxy. Use this when TLS/ingress is handled separately (a standalone Caddy,
  Cloudflare, an existing nginx, etc.). The app + meilisearch join a shared
  external `edge` network that your proxy routes to. This is how kaguya.io runs.
- **`deploy/example/`** is a **self-contained** stack that bundles Caddy with
  automatic HTTPS. Clone, point DNS at the box, `docker compose up`, and you get
  a working TLS site with no separate proxy. Best starting point for self-hosting.

The commands below assume you've set `HETZNER_HOST` to your server's address:

```bash
export HETZNER_HOST=your.server.ip   # or hostname
```

(The name is historical; it can point at any host.)

## What's here

| File                  | Purpose                                                  |
| --------------------- | -------------------------------------------------------- |
| `docker-compose.yml`  | App stack (kaguya, meilisearch, alloy), no proxy         |
| `alloy/config.alloy`  | Grafana Alloy scrape targets + remote write (optional)   |
| `server-setup.sh`     | One-shot bootstrap for a fresh Ubuntu box                |
| `deploy.sh`           | Run on the server by CI after an image push              |
| `example/`            | Self-contained stack (bundles Caddy + auto-HTTPS)        |

## First-time setup

> Self-hosting from scratch with no separate proxy? Use `deploy/example/`
> instead: it bundles Caddy and serves TLS out of the box. The steps below are
> for the proxy-less stack (you bring your own ingress).

1. Provision a Linux box (the app runs comfortably in ~4 GB RAM).
2. Run the bootstrap as root. It creates a `deploy` user, hardens SSH, installs
   Docker, sets up a firewall and swap:
   ```bash
   ssh root@$HETZNER_HOST 'bash -s' < deploy/server-setup.sh
   ```
3. Create the shared ingress network your proxy and these apps both join:
   ```bash
   ssh deploy@$HETZNER_HOST 'docker network create edge'
   ```
4. Copy the config files to the server:
   ```bash
   scp deploy/docker-compose.yml deploy/deploy.sh "deploy@${HETZNER_HOST}:/home/deploy/kaguya/"
   scp -r deploy/alloy "deploy@${HETZNER_HOST}:/home/deploy/kaguya/"
   ```
5. Create `/home/deploy/kaguya/.env` from `.env.example` with real values.
6. Bring it up:
   ```bash
   ssh deploy@$HETZNER_HOST 'cd /home/deploy/kaguya && docker compose up -d'
   ```
7. Point your reverse proxy at `kaguya:8080` (app) and `meilisearch:7700`
   (search) over the `edge` network, and have it terminate TLS.

## Deploy

Every push to `main` starts a deployment through GitHub Actions
(`.github/workflows/deploy.yml`). First, the reusable checks workflow compiles
the application, checks formatting, and runs the Elixir and JavaScript tests
on Linux with PostgreSQL 17. Failed checks block deployment. Pull requests run
the same checks without deploying.

After checks pass, the workflow builds the image, pushes it to GHCR, syncs the
ops files, and restarts the container on the server. Runs queue behind an active
deployment; newer pushes do not cancel migrations or restarts. Set `HETZNER_HOST`
and `HETZNER_SSH_KEY` as repository secrets so the workflow can reach your box.

Manual deployment remains available for `main` and runs the same checks:

```bash
# Trigger a deploy from your machine (uses the gh CLI)
./scripts/deploy.sh
```

From PowerShell, use `gh workflow run deploy.yml --repo KaguyaHQ/kaguya --ref main`.

On deploy, the server-side `deploy.sh` runs Ecto migrations and restarts the app
container with the new image. Ingress is not touched (your proxy is separate).

## TLS

This stack does not terminate TLS; your reverse proxy does. For a turnkey setup,
`deploy/example/` ships a Caddy with automatic HTTPS via Let's Encrypt: point
your domain's DNS at the box and Caddy provisions and renews certificates on its
own.

## Day-to-day operations

```bash
# Status
ssh deploy@$HETZNER_HOST 'cd /home/deploy/kaguya && docker compose ps'

# Logs
ssh deploy@$HETZNER_HOST 'cd /home/deploy/kaguya && docker compose logs -f kaguya'

# Restart a service
ssh deploy@$HETZNER_HOST 'cd /home/deploy/kaguya && docker compose restart kaguya'

# Ecto migrations (also run automatically on deploy)
ssh deploy@$HETZNER_HOST 'cd /home/deploy/kaguya && docker compose run --rm kaguya /app/bin/migrate'

# IEx console on the running release
ssh -t deploy@$HETZNER_HOST 'cd /home/deploy/kaguya && docker compose exec kaguya /app/bin/kaguya remote'

# Rollback to a previous image (see scripts/rollback.sh)
./scripts/rollback.sh           # list recent deploys
./scripts/rollback.sh <sha>     # roll back to a specific build
```

## Removing a cover image

For privacy or takedown requests, `Kaguya.Covers.remove_cover/2` deletes a VN
cover's row, likes, stored variants and archived original, promotes the next
cover (or leaves none), purges Cloudflare and reindexes search. Find the image
ID in the cover URL (`images.kaguya.io/visual_novels/<id>-256w.webp`).

```bash
# Dry run (default): prints what would change, touches nothing
ssh deploy@$HETZNER_HOST 'cd /home/deploy/kaguya && docker compose exec kaguya \
  /app/bin/kaguya rpc "Kaguya.Covers.remove_cover(\"<image-id>\") |> IO.inspect()"'

# Execute after reviewing the dry run
ssh deploy@$HETZNER_HOST 'cd /home/deploy/kaguya && docker compose exec kaguya \
  /app/bin/kaguya rpc "Kaguya.Covers.remove_cover(\"<image-id>\", dry_run: false) |> IO.inspect()"'
```

`{:ok, result}` means everything succeeded. `{:error, {:incomplete, result}}`
means the database change went through but a file deletion or the purge failed;
`result.deleted` and `result.purge` say which. Afterwards, check that the image
URLs return 404. If VNDB still hosts the image, the dump sync can re-import it
when the VN has no cover, so ask the requester to contact VNDB as well.

## Environment variables

See `.env.example` for the full list. Runtime essentials:

| Variable           | Purpose                          |
| ------------------ | -------------------------------- |
| `DATABASE_URL`                    | Postgres connection string                |
| `KAGUYA_POSTGRES_ADMIN_PASSWORD` | Dedicated Postgres administrator password |
| `PHX_HOST`                        | Public hostname                           |
| `SECRET_KEY_BASE`                 | Phoenix secret                            |
| `MEILI_MASTER_KEY`                | Meilisearch auth                          |
| `SENTRY_DSN`                      | Error tracking (optional)                 |

Email signup, login, resend, and the legacy password-reset form require
Cloudflare Turnstile. Set `TURNSTILE_SITE_KEY`, `TURNSTILE_SECRET_KEY`, and
`TURNSTILE_HOSTNAMES` (comma-separated allowed hostnames, normally `kaguya.io`)
in the server's `.env`. Keep the secret key out of source control and chat.
Restrict the Cloudflare widget to those same production hostnames. Missing
configuration or failed verification blocks email issuance; Google OAuth
continues to work independently.

All five login-email entrypoints share a normalized-recipient cooldown of
60 seconds. Hammer's sliding-window checks run in a supervised process so
concurrent requests cannot send twice and rejected retries do not extend the
wait. The confirmation page shows the remaining time supplied by the server.
The existing eight-requests-per-IP-per-15-minutes limit also applies.
Recipient cooldowns live in memory and reset when the app restarts. There is
no global email cap or database-backed limiter.

For local browser testing, use Cloudflare's documented test site key
`1x00000000000000000000AA`, test secret
`1x0000000000000000000000000000000AA`, and `TURNSTILE_HOSTNAMES=localhost`.
Test secret keys are rejected in production. Automated Elixir tests stub
Siteverify with `Req.Test` and never call Cloudflare or send real email.
The registered LiveView hook loads Cloudflare's hosted SDK on auth forms;
the SDK cannot be bundled or self-hosted.

## Database backups

`backup-postgres.sh` streams a custom-format Postgres dump directly into an
encrypted Restic repository. On the production host it runs daily from the
`deploy` user's crontab and retains 7 daily, 4 weekly, and 6 monthly snapshots.
It expects `/home/deploy/kaguya/.backup.env` with `AWS_ACCESS_KEY_ID`,
`AWS_SECRET_ACCESS_KEY`, `AWS_DEFAULT_REGION`, `RESTIC_PASSWORD`, and an R2
`RESTIC_REPOSITORY` URL.

```bash
# Run and verify a backup manually
ssh deploy@$HETZNER_HOST 'cd /home/deploy/kaguya && ./backup-postgres.sh'
ssh deploy@$HETZNER_HOST \
  'cd /home/deploy/kaguya && docker run --rm --env-file .backup.env restic/restic:0.18.1 check'
```

## Monitoring (optional)

`alloy/config.alloy` scrapes Caddy, the Phoenix backend (PromEx metrics at
`/metrics`), and host metrics, and remote-writes to a Prometheus endpoint. It's
entirely optional. Drop the `alloy` service from `docker-compose.yml` if you
don't want it. Configure the remote-write target via the `GRAFANA_CLOUD_*` env
vars.

| Target  | Endpoint              | Metrics                                          |
| ------- | --------------------- | ------------------------------------------------ |
| Caddy   | `caddy:2019`          | HTTP request rate, latency, in-flight            |
| Backend | `kaguya:8080/metrics` | Phoenix HTTP, Ecto queries, BEAM VM, Oban jobs   |
| Host    | node_exporter         | CPU, memory, disk, network, load                 |
