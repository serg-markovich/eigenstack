# eigenstack

Public repo. Self-hosted cloud on a VPS: Docker Compose v2 with Traefik v3 (auto-TLS),
docker-socket-proxy, Vaultwarden, n8n; fail2ban + logrotate on the host; restic → offsite storage backups.
Infra only: YAML, Makefile, shell scripts. Technology only: nothing about clients, offers, prices or sales, also not in commits and PRs. Target: Ubuntu 24.04 VPS.

## Never
- Never track `traefik/certs/` (acme.json), `backups/`, `logs/`.
- Never mount `/var/run/docker.sock` anywhere: Docker API only via socket-proxy (`eigen-docker-proxy` network, `internal: true`).
- Every service keeps `<<: *hardening` (no capabilities, `no-new-privileges`) and its own network; add single capabilities with `cap_add`.
- Vaultwarden keeps `SIGNUPS_ALLOWED=false`.
- Do not run commands that touch the live stack or host (`make up/down/restart/update/release/backup/offsite/restore/restore-test/recover/db-backup/vault-admin-on/vault-admin-off`,
  `docker compose up/down`) unless asked.

## Commands
- Verify (does not touch running services): `make verify` · `make lint` (shellcheck, pinned in Makefile) · `make test`
- Lifecycle: `make up` / `make down` / `make restart` / `make logs` / `make status` / `make update`
- After an update: `make smoke` (read-only, exit 1 on any ❌)
- Release of an own product: `make release NAME=… VERSION=…` (live stack; `docs/own-product.md`)
- New install: `make init DOMAIN=…` · invite Vaultwarden users: `make vault-admin-on` / `make vault-admin-off`
- Backups: `sudo make backup` · `sudo make db-backup` · `sudo make restore-test` · `make offsite` / `make restore` · fresh install only: `sudo make recover` (all via `scripts/backup.sh`)
- Test VM (local, no live stack): `tests/vm.sh`, guide `docs/test-vm.md`
- Real stack, only in the VM or CI: `EIGEN_STACK_TEST=1 tests/stack.sh [full|single|product|upgrade]` (deletes the stack of its machine)
- Report in plain German for a non-technical owner: `sudo make report` (read-only)
- Host: `sudo make host-audit` (read-only) · `bash scripts/health-alert.sh`

## Where things live
- `compose.core.yml` (Traefik, socket-proxy) + one `compose.<service>.yml` each — single source of truth: services, networks, Traefik labels.
  `docker-compose.yml` only lists the default set; `COMPOSE_FILE` in `.env` replaces it.
- `traefik/traefik.yml` — static config (restart needed); `traefik/dynamic/` — TLS options and headers (hot reload).
- `fail2ban/`, `scripts/logrotate-eigenstack.conf` — host-level, deployed manually; guides in `docs/`.
- `.claude/skills/session/`: `/session` · `.claude/rules/services.md`: adding a service (loads with compose and Traefik files).
- Image updates, rollback: `docs/updating.md` (the only place for that procedure).

## Code conventions
- Changing fail2ban, DNS, or TLS config → update the matching guide in `docs/`.
- New env var → add it to `.env.example` (name and placeholder only).

## Git
- Anything the VPS runs (`docker-compose.yml`, `compose.*.yml`, `scripts/`, `traefik/`, `fail2ban/`, `Makefile`, image bumps) →
  branch `<type>/<topic>` + PR: CI gates it, and the branch is tested on the VPS before merge.
- Docs only (`*.md`, `docs/`, `.env.example`) → commit straight to `main`.
- Merging does not deploy: the owner runs `git pull` + `make update`.

## Done means
- `make verify`, `make lint` and `make test` pass (CI runs `lint` and `test`, plus `compose config` with `.env.example`).
- Change to compose, `.env.example`, scripts or Traefik → `tests/stack.sh` passes, all modes (CI: workflow "Real stack").
- Behavior change in `backup.sh` / `host-audit.sh` / `smoke.sh` / `release.sh` / `health-alert.sh` / `report.sh` / `init.sh` / `vault-admin.sh` → add or update a case in `tests/test-<script>.sh` (`init.sh` and `vault-admin.sh` share `test-init.sh`).
- Docs match the code: when a change makes README, `docs/` or `.env.example` stale, fix them in the same
  commit (grep for the old name/value).

## Docs rule
Readers are strangers who run their own server: README, `docs/`, CHANGELOG, script messages and PRs must make sense without knowing the author,
the author's server or earlier conversations. Explain a term at its first use; every command can be copied and says where it runs.
Docs hold the current state, how to do things, and decisions with their reason — nothing else.
History (what was fixed, removed, or found on which date) belongs in git and CHANGELOG, not in README or docs.
Do not document planned work as done; finished items are deleted (after owner OK), not marked done.

## Plan and decisions
- Plan and queue: `docs/plan.md` (numbered sessions, run with `/session`).
- Before architectural changes, check `docs/decisions.md`.
