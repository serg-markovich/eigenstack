# CONTEXT.md — Technical Snapshot & Tech Debt

## Project Map
```
eigenstack/
├─ docker-compose.yml        # 4 services: socket-proxy, traefik, vaultwarden, n8n (whoami disabled)
├─ Makefile                  # lifecycle: up/down/restart/logs/update/backup/setup-local
├─ .env.example              # single env template (local defaults + commented prod block)
├─ traefik/
│  ├─ traefik.yml            # static: entrypoints 80/443, ACME prod CA, JSON access log
│  ├─ dynamic/tls.yml        # TLS min 1.2, sniStrict
│  └─ certs/                 # acme.json (git-ignored)
├─ fail2ban/                 # jail.d + filter.d: ban dashboard 401 brute-force
├─ docs/                     # host guides: fail2ban, DNS/TLS
├─ scripts/                  # restic offsite/restore, health-alert, add/remove-service, logrotate
├─ logs/traefik/             # access.log (git-ignored)
└─ .github/workflows/ci.yml  # compose lint, stack smoke test, Trivy scan
```

## Entrypoints & Data Flow
- `make up` → compose starts socket-proxy → traefik → vaultwarden.
- Internet :80 → permanent HTTPS redirect → :443 (Let's Encrypt HTTP-01, resolver `le`).
- Traefik discovers routers via container labels (`exposedByDefault: false`) through `tcp://socket-proxy:2375`.
- vaultwarden: UI on port 80; second router on port 3012 for `/notifications/hub` (deprecated websocket setup).
- n8n: UI/webhooks on port 5678, host `${N8N_HOST}`; credentials encrypted with `N8N_ENCRYPTION_KEY` in volume `n8n-data`.
- Access log (JSON) → `./logs/traefik/access.log` host bind → fail2ban + logrotate on host.
- Backup (nightly): 03:00 `make backup` → tar of full vaultwarden + n8n volumes; 03:30 restic → Backblaze B2 (encrypted, incl. `.env`); retention 7d/5w/6m.

## External Dependencies
- Images: `traefik:v3.6.1`, `tecnativa/docker-socket-proxy:latest`, `vaultwarden/server:latest`, `n8nio/n8n:1.123.102` (Docker Hub).
- Let's Encrypt production ACME; ports 80/443 must be publicly reachable.
- Host-level: fail2ban, logrotate, cron (`make backup` daily 03:00), mkcert (local dev only).

## Required Env Vars (from `.env.example`)
- `BASE_DOMAIN`, `TRAEFIK_DASHBOARD_HOST`, `ACME_EMAIL`, `TZ`
- `VAULTWARDEN_HOST`, `VAULTWARDEN_ADMIN_TOKEN`
- `N8N_HOST`, `N8N_ENCRYPTION_KEY`
- `TRAEFIK_DASHBOARD_AUTH` (htpasswd hash, `$` escaped as `$$`)

## Tech Debt & Risks
- Unpinned `latest` images (vaultwarden, socket-proxy) — non-reproducible deploys.
- `WEBSOCKET_ENABLED` + port-3012 router deprecated since Vaultwarden 1.29 (single-port websocket). [NEEDS CHECK: deployed image version]
- Monitoring: restic script pings healthchecks.io (dead-man switch); `scripts/health-alert.sh` (cron 4h) → Telegram; `make add-service` scaffolds new services.
- CI: Trivy scan never fails build (no `--exit-code`); `make setup-local || true` masks mkcert absence on runner. [NEEDS CHECK: runner image contents]
- socket-proxy enables `SERVICES`/`TASKS` APIs (Swarm-only, unused).
- No container `healthcheck` definitions.
- fail2ban filter regex has no automated test (`fail2ban-regex`).

## Revival Effort Estimate: Low
Copy `.env.example` → `.env`, fill hosts/tokens, run `make up` (prod: DNS + open ports 80/443). No build step; images pull directly.
