# eigenstack — agent rules

Public repo. Self-hosted cloud on a VPS: Docker Compose v2 with Traefik v3 (auto-TLS),
docker-socket-proxy, Vaultwarden, n8n; fail2ban + logrotate on the host; restic → Backblaze B2 backups.
Infra only: YAML, Makefile, shell scripts. Target: Ubuntu 24.04 VPS.

## Never
- Never commit or read `.env`; never track `traefik/certs/` (acme.json), `backups/`, `logs/`.
- Never mount `/var/run/docker.sock` anywhere: Docker API only via socket-proxy (`eigen-docker-proxy` network, `internal: true`).
- Every service keeps `security_opt: - no-new-privileges:true`.
- Vaultwarden keeps `SIGNUPS_ALLOWED=false`.
- Do not run commands that touch the live stack or host (`make up/down/restart/update/backup/offsite/restore`, `docker compose up/down`) unless asked.

## Commands
- Verify (does not touch running services): `make verify` (`docker compose config --quiet`)
- Lifecycle: `make up` / `make down` / `make restart` / `make logs` / `make status` / `make update`
- After an update: `make smoke` (read-only post-update check, exit 1 on any ❌)
- Backups: `sudo make backup` → `scripts/backup.sh` (local tar + restic B2 + healthchecks) · `make offsite` / `make restore` (needs `/etc/eigenstack/restic.env`)
- New service scaffold: `make add-service` / `make remove-service`
- Health check: `bash scripts/health-alert.sh` (alerts via `/etc/eigenstack/alert.env`)

## Where things live
- `docker-compose.yml` — single source of truth: services, networks, Traefik labels.
- `traefik/traefik.yml` — static config (restart needed); `traefik/dynamic/` — TLS options (hot reload).
- `fail2ban/`, `scripts/logrotate-eigenstack.conf` — host-level, deployed manually; guides in `docs/`.

## Code conventions
- New service: `eigen-web` network + Traefik labels (`tls` + `certresolver=le`) + README entry.
- Changing fail2ban, DNS, or TLS config → update the matching guide in `docs/`.
- New env var → add it to `.env.example` (name and placeholder only).

## Dependabot PRs
- Merging a PR does not deploy. The owner deploys: `git pull` + `make update`.
- CI-only bumps (github-actions): CI green → merge.
- Image bumps: read the release notes; CI green; then on the VPS check out the PR branch.
  Stateful images (n8n, vaultwarden): run `sudo make restore-test` on the branch first (it runs the new image on a copy of real data).
  Then backup → `make update` → services `healthy` AND a real request works (Traefik: both sites) → merge → back to `main`.
- Major versions (n8n) and socket-proxy: own plan in CONTEXT.md, step by step, never several at once.
- Rolling back an image does not roll back data; the backup is the way back.

## Done means
- `make verify` passes.

## Context
Read `CONTEXT.md` before planning, multi-file changes, or any task touching
status, roadmap, or past decisions. Skip it for small single-file fixes covered above.
- §How to work — session protocol; §Now / §Next — current state and quick items
- §Session N — planned work, one session per conversation, in order
- §Decisions — do not reverse without asking
After work that changes state, update §Now / §Next and remove the finished session block.

## Workspace baseline
- Docs and commits in English. Conventional Commits (`feat:`, `fix:`, `docs:`, `ci:`, `chore:`).
- Never read, print, or commit `.env`, keys, or tokens.
- Small, scoped changes; do not refactor unrelated code.
- Behavior change → add or update a test where the repo has tests; user-visible change → update docs.
- Keep docs true to the code: when a change makes README, `docs/`, `.env.example` or CONTEXT.md stale, fix them in the same
  commit (grep for the old name/value). Do not document planned work as done; remove finished items instead of leaving them.
- Do not push, merge, tag, or release unless asked. Cloud/remote session: work on a branch, open a PR.
