# eigenstack — agent rules

Public repo. Self-hosted cloud on a VPS: Docker Compose v2 with Traefik v3 (auto-TLS),
docker-socket-proxy, Vaultwarden, n8n; fail2ban + logrotate on the host; restic → offsite storage backups.
Infra only: YAML, Makefile, shell scripts. Target: Ubuntu 24.04 VPS.

## Never
- Never track `traefik/certs/` (acme.json), `backups/`, `logs/`.
- Never mount `/var/run/docker.sock` anywhere: Docker API only via socket-proxy (`eigen-docker-proxy` network, `internal: true`).
- Every service keeps `security_opt: - no-new-privileges:true`.
- Vaultwarden keeps `SIGNUPS_ALLOWED=false`.
- Do not run commands that touch the live stack or host (`make up/down/restart/update/backup/offsite/restore/restore-test`,
  `docker compose up/down`) unless asked.

## Commands
- Verify (does not touch running services): `make verify` · `make lint` (shellcheck, pinned in Makefile) · `make test`
- Lifecycle: `make up` / `make down` / `make restart` / `make logs` / `make status` / `make update`
- After an update: `make smoke` (read-only, exit 1 on any ❌)
- Backups: `sudo make backup` · `sudo make restore-test` · `make offsite` / `make restore` (all via `scripts/backup.sh`)
- Host: `sudo make host-audit` (read-only) · `bash scripts/health-alert.sh`

## Where things live
- `docker-compose.yml` — single source of truth: services, networks, Traefik labels.
- `traefik/traefik.yml` — static config (restart needed); `traefik/dynamic/` — TLS options and headers (hot reload).
- `fail2ban/`, `scripts/logrotate-eigenstack.conf` — host-level, deployed manually; guides in `docs/`.
- Image updates, rollback: `docs/updating.md` (the only place for that procedure).

## Code conventions
- New service: start from the template in README §Adding & removing services (`eigen-web`, Traefik labels with
  `tls` + `certresolver=le`, `mem_limit`, `healthcheck`, `no-new-privileges`) + README entry.
  Pin the current stable release from the upstream releases page (check the major, not just the tag date).
- Changing fail2ban, DNS, or TLS config → update the matching guide in `docs/`.
- New env var → add it to `.env.example` (name and placeholder only).

## Git
- Anything the VPS runs (`docker-compose.yml`, `scripts/`, `traefik/`, `fail2ban/`, `Makefile`, image bumps) →
  branch `<type>/<topic>` + PR: CI gates it, and the branch is tested on the VPS before merge.
- Docs only (`*.md`, `docs/`, `.env.example`) → commit straight to `main`.
- Merging does not deploy: the owner runs `git pull` + `make update`.

## Done means
- `make verify`, `make lint` and `make test` pass (CI runs `lint` and `test`, plus `compose config` with `.env.example`).
- Behavior change in `backup.sh` / `host-audit.sh` / `smoke.sh` → add or update a case in `tests/test-<script>.sh`.
- Docs match the code: when a change makes README, `docs/`, `.env.example` or CONTEXT.md stale, fix them in the same
  commit (grep for the old name/value).

## Docs rule
Docs hold the current state, how to do things, and decisions with their reason — nothing else.
History (what was fixed, removed, or found on which date) belongs in git and CHANGELOG, not in README/docs/CONTEXT.
Do not document planned work as done; finished items are deleted (after owner OK), not marked done.

## Context
`CONTEXT.md` is read at session start (see Workspace baseline). Key sections:
- §How to work — session protocol; §Now / §Next — current state and quick items
- §Session N — planned work, one session per conversation, in order
- §Decisions — do not reverse without asking
A finished §Session N block is a finished item (see Workspace baseline).

## Workspace baseline
- Docs and commits in English. Conventional Commits (`feat:`, `fix:`, `docs:`, `ci:`, `chore:`).
- Never read, print, or commit `.env`, keys, or tokens.
- Small, scoped changes; do not refactor unrelated code.
- Behavior change → add or update a test where the repo has tests; user-visible change → update docs.
- Do not push, merge, tag, or release unless asked. Cloud/remote session: work on a branch, open a PR.
- Session: start by reading this repo's `CONTEXT.md` §Now / §Next, even for a concrete task. At the end, if state
  changed, update §Now / §Next and propose deleting finished items; delete only after the owner confirms.
