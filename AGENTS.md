# AGENTS.md — Rules & Environment for AI Assistants

## Tech Stack
- Docker Compose v2 infra repo: Traefik v3.6.1, docker-socket-proxy, Vaultwarden. No application code, no package manager.
- Files: YAML (compose + Traefik static/dynamic), Makefile, shell fragments. Target: Ubuntu 24.04 (VPS prod, mkcert local).

## Commands
| Purpose | Command |
|---|---|
| Start / stop stack | `make up` / `make down` |
| Restart / logs / status | `make restart` / `make logs` / `make status` |
| Pull images + recreate | `make update` |
| Local TLS + /etc/hosts (once) | `make setup-local` (requires `mkcert`) |
| Backup Vaultwarden + n8n volumes | `make backup` (stops both briefly; keeps 7 days) |
| Offsite push / restore drill | `make offsite` / `make restore` (restic + B2, needs `/etc/eigenstack/restic.env`) |
| Add / remove new service (interactive) | `make add-service` / `make remove-service` (scaffold + compose validation) |
| Health check (disk/mem/containers/TLS) | `bash scripts/health-alert.sh` (alerts via `/etc/eigenstack/alert.env`) |

## Architecture & Boundaries
- `docker-compose.yml` — single source of truth: all services, networks, Traefik labels.
- `traefik/traefik.yml` — static config (entrypoints 80/443, ACME, providers); changes require Traefik restart.
- `traefik/dynamic/` — dynamic TLS options; hot-reloaded, no restart.
- `fail2ban/` — host-level jail + filter for dashboard 401s; deployed manually to `/etc/fail2ban/`.
- `scripts/logrotate-traefik.conf` — host-level logrotate template for access log.
- `docs/` — host-level setup guides (fail2ban, DNS/TLS). Update when changing related configs.

## Hard Rules
- NEVER commit `.env`. Never track `traefik/certs/` (acme.json), `backups/`, `logs/`.
- Docker socket only via socket-proxy (`eigen-docker-proxy` network, `internal: true`). Never mount `/var/run/docker.sock` elsewhere.
- Every service: `security_opt: - no-new-privileges:true`.
- Vaultwarden: keep `SIGNUPS_ALLOWED=false`.
- New service: attach `eigen-web` network + Traefik labels (`tls` + `certresolver=le`) + update README.
- After compose edits: verify with `docker compose config --quiet`.
- Commits: imperative, purpose-focused (`feat/`, `fix/`, `docs/` branches off main).
