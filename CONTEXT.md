# eigenstack — context

## Now
MAINTENANCE. Stack: Traefik v3.8.0, socket-proxy `3.4` (digest-pinned), Vaultwarden 1.37.5, n8n 3.6.0.
All `healthy`; `make smoke` and `restore-test` green.

- Host jobs: as in `docs/host-setup.md` §7; monitoring: README "Monitoring".
- Host-specific details (provider, versions, resources) are kept outside the repo.

## How to work (read first)
Planned work is split into **numbered sessions** below. One session = one conversation, done in order
unless the owner picks another. Within a session:
1. Read the session block + §Decisions. If a fact on the server contradicts the plan → stop and ask.
2. Check `git branch --no-merged main` first, then branch per AGENTS.md §Git. Small steps; after each: `make verify`,
   `make lint`, `make test`, commit.
3. Server: read-only over SSH only (never write host/IP/key into the repo).
   Anything with `sudo`, cron, or the live stack goes into an **Owner deploy** block of ready-to-paste commands.
4. No push / merge / tag — give the owner the commands. Never read `.env`, `/etc/eigenstack/*`, `backups/`.
5. Done = owner confirmed the deploy. Then: update §Now, CHANGELOG `[Unreleased]`, README if user-visible;
   propose deleting the session block and delete it after the owner confirms.

## Next
- n8n, once it is used: run the task runner as an external container (internal mode is deprecated).

## Session 3 — disaster recovery to a clean server (code + docs; owner runs one drill)
Goal: a dead VPS is replaced from the offsite backup by a written, tested procedure with known RPO/RTO.
Today `backup.sh restore` only unpacks into `restore-test/` and `test` uses throw-away containers: nothing restores
into the live volumes of a new host.
1. `backup.sh`: new mode that restores the latest snapshot (`.env` + volume archives) into the compose volumes of a
   fresh install. Refuses if `.env` exists or any target volume is non-empty (can never overwrite live data).
   Case in `tests/test-backup.sh`; Makefile target.
2. `docs/disaster-recovery.md`: new VPS → host-setup → clone → `restic.env` from the recovery kit → restore → DNS →
   `make up` + `make smoke`. State RPO (daily backup → up to 24 h) and the RTO measured in the drill.
3. Recovery kit (README or the new doc): what must live outside the server — restic password, B2 keys, second copy of
   `N8N_ENCRYPTION_KEY` — and where (password manager whose clients keep an offline copy, plus one copy outside it).
4. Owner drill: full run on a temporary cheap VPS, time it, write the RTO into the doc, destroy the VPS.

## Later
- First-run wizard `make init` — **trigger: first external user, or using the repo as a chassis for client installs.**
  Decided: writes only `.env` (chmod 600), no sudo, no external accounts; refuses if `.env` exists (edit by hand;
  a server rebuild restores `.env` from backup, never re-inits — new `N8N_ENCRYPTION_KEY` = lost n8n credentials).
  Driven by `.env.example` conventions, so a templated service needs no `init` change: `*_HOST=<sub>.yourdomain.de`
  → user's domain; `changeme_generate_with_openssl` → `openssl rand`; any other placeholder is listed as "fill by hand".
  Dashboard bcrypt via `docker run --rm -i httpd:2.4-alpine htpasswd -niB` (password on stdin, `$` → `$$`).
  Vaultwarden `ADMIN_TOKEN` stays empty (`/admin` off); a doc section covers enabling it to invite the first user.
  Host files (fail2ban, cron, logrotate) stay in `docs/host-setup.md`.
- SSO (Authelia, forward-auth) — **trigger: first new service without its own auth.** Today it would only cover the
  Traefik dashboard: Vaultwarden API/clients and n8n webhooks must bypass it, n8n has its own users.
  Light setup: file users + SQLite + TOTP/WebAuthn.
- External uptime check (UptimeRobot, one monitor on n8n `/healthz`) — **trigger: n8n automations/public webhooks in active use.**
- Beszel (hub + agent) for metrics history; agent via socket-proxy `DOCKER_HOST`, never the raw socket.

## Not now
- Purging packages preinstalled by the provider image: inactive, not exposed; `host-audit` guards the listeners.
- New services without a concrete need.
- Changing the TLS/DNS scheme (see `docs/dns.md`).
- Prometheus/Grafana/Loki — overkill for this size.
- Trivy in CI (a YAML-only repo gives it nothing to scan).
- `${VAR:?}` required-variable syntax (adds friction to `make verify` without `.env`).

## Decisions
- Docker API only through socket-proxy with read-only access.
- Secrets live only in `.env` and host files under `/etc/eigenstack/`; the restic offsite backup includes `.env`.
- fail2ban uses `iptables-multiport`: Docker-published ports are banned in `DOCKER-USER` (they go through FORWARD,
  not INPUT), sshd in `INPUT`. iptables, not nftables, because Docker on the host manages iptables.
- Host jobs run from **root** cron (need `/etc/eigenstack/*` and root-owned `logs/`).
- Deploys stay manual (`git pull` + `make update` over SSH); no push-triggered auto-deploy (reasons: `docs/host-setup.md` §10).
- n8n majors are done by hand, not by Dependabot (`.github/dependabot.yml` ignore); see `docs/updating.md`.
- Script tests are plain bash with mocks on `PATH`, run only in an isolated throw-away container (`make test`),
  so a forgotten mock can never reach the live stack or host.
