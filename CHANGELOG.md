# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]
- health-alert: print Telegram's error description when a send fails.
- CI: replaced the no-op stack start and filesystem Trivy scan with `compose config` (placeholder env) + `shellcheck`; added Dependabot for image tags and actions.
- Compose hygiene: log rotation (10m x 3) via `x-logging`, `mem_limit` per service, healthchecks (traefik, socket-proxy, n8n), `N8N_PROXY_HOPS=1`, images pinned (vaultwarden `1.37.2`, socket-proxy `v0.5.0`), HSTS/nosniff/referrer headers middleware.
- health-alert: root cron every 10 min; detects Docker down and missing containers (vs `compose config --services`); heartbeat to healthchecks.io on every run; Telegram only on state change + recovery.
- Backup: new `scripts/backup.sh` (always restarts services, verifies archives, plain tar, offsite + single healthchecks ping); compose `name: eigenstack`.
- docs/fail2ban.md: lazy chain creation, ban scope, timezone warning, test-ban procedure.
- fail2ban: bans now applied in `DOCKER-USER` (previously ineffective for Docker ports); new `traefik-vaultwarden` jail.
- Vaultwarden: removed dead websocket router (port 3012, 502) and `WEBSOCKET_ENABLED`; `ADMIN_TOKEN` documented as argon2 hash.
- Simplified: removed local-dev setup (`make setup-local`, mkcert), `opencode.json`, tracked `.vscode/`, commented `whoami` block, Swarm-only socket-proxy flags and `DOCKER_API_VERSION`; `.env.example` is now a single production template.
- Added `docs/`: fail2ban setup guide and DNS/TLS guide (wildcard records, Cloudflare proxy caveat).
- Added backup dead-man switch: restic script pings healthchecks.io (`HEALTHCHECKS_URL`).
- Added `scripts/health-alert.sh`: disk/memory/container/TLS checks with Telegram alerts.
- Added `make add-service`: interactive scaffold for new services with Traefik labels.
- Added `make remove-service`: removes service block, unused volume declaration, env hint.
- Added n8n service (pinned `1.123.102`) behind Traefik TLS on `${N8N_HOST}`.
- Extended `make backup` to full-volume tar of vaultwarden and n8n (was: DB only).
- Added offsite backup: restic → Backblaze B2, encrypted, incl. `.env`; `make offsite` / `make restore`.
- Replaced `claude.md` with audit-generated `AGENTS.md` and `CONTEXT.md`.
- Merged `.env.prod` into a single `.env.example` (prod block commented, placeholder hosts).

## [1.1.0] - 2026-09-02
- Switched Traefik ACME from Let's Encrypt staging to production CA.
- Wired Traefik Docker provider through `socket-proxy` instead of direct `/var/run/docker.sock` access.
- Fixed automatic TLS certificate issuance for production subdomains.
- Removed invalid `defaultCertificate` pointing at `acme.json`.
- Explicitly bound Docker routers to the `le` certificate resolver.
- Passed ACME email via `TRAEFIK_CERTIFICATESRESOLVERS_LE_ACME_EMAIL` environment variable.
- Added production environment template (`.env.prod`).
- Secured Traefik dashboard with bcrypt hash.
- Disabled optional `whoami` service for production mode.
- Added GitHub Actions CI workflow with linting, container startup and Trivy security scan.
- Added `Self-Maintenance` section to `claude.md`.
- Updated `.gitignore` to exclude `traefik/certs/`.
- Stopped tracking generated `traefik/certs/acme.json` in Git.
- Updated README with production quick-start, backup and fail2ban instructions.
- Added automatic backup rotation (keeps 7 days).
- Added Traefik access logs and fail2ban configuration for dashboard brute-force protection.
- Enabled `accessLog.addInternals` so dashboard 401 events are visible to fail2ban.
- Set `backend = auto` in the fail2ban jail for file-based access log monitoring.
- Added logrotate template for the Traefik access log.
- Deployed and verified the stack on a VPS.

## [1.0.0] - 2026-04-21
- First stable release with production-ready configuration and CI.
