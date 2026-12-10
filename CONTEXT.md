# eigenstack — context

## Now
MAINTENANCE. Stack: Traefik v3.8.0, socket-proxy `3.4` (digest-pinned), Vaultwarden 1.37.5 (vault empty),
n8n 3.6.0 (owner account set, no workflows). All `healthy`; `make smoke` and `restore-test` green.

- Root cron: `backup.sh` 03:00 (volumes → local tar → restic B2 → healthchecks), `backup.sh test` monthly (1st, 04:00),
  `health-alert.sh` every 10 min. No user cron jobs.
- healthchecks.io checks: `eigenstack-backup` (1 d / 2 h grace), `eigenstack-host` (10 min / 20 min),
  restore test (31 d / 2 d). URLs in `/etc/eigenstack/restic.env` and `alert.env`. Alerts: own Telegram bot + healthchecks.io.
- Host: openvz, Ubuntu 24.04, Docker 29.10, `iptables` legacy (`f2b-*` chains appear on the first ban), fail2ban 1.0.2,
  4 GB RAM / no swap; n8n ~580 MB idle, others ~30 MB. Public listeners only 22/80/443.
  Provider image ships unused `apache2`/`bind9`/`fetchmail`/`snmp`/`cifs-utils` (inactive; `host-audit` guards listeners).
- Host TZ is UTC, Traefik logs in Europe/Berlin → harmless fail2ban warning (`timedatectl set-timezone Europe/Berlin` if wanted).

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

## Session 3 — first-run wizard `make init` (code; owner answers the prompts once)
- Interactive `scripts/init.sh`: asks base domain, ACME email, TZ, dashboard user + password; derives hosts
  (`traefik.`/`vault.`/`n8n.<domain>`); generates secrets (`N8N_ENCRYPTION_KEY` via `openssl rand`, dashboard bcrypt
  with `$$` escaping, Vaultwarden argon2 via `vaultwarden hash`); writes `.env` from `.env.example` (chmod 600,
  never overwrites an existing `.env` without asking). Optional step: render host files (fail2ban jails, logrotate,
  cron lines) with `$PWD` / `$(id -un)`, print the `sudo` commands instead of running them.
- Goal: zero personal values anywhere in the repo; a new user gets a working `.env` without reading every comment.

## Later
- SSO (Authelia, forward-auth) — **trigger: first new service without its own auth, or n8n in active use.**
  Today it would only add 2FA to the Traefik dashboard, Vaultwarden `/admin` and a 2nd layer before the n8n UI;
  Vaultwarden API/clients and n8n webhooks must bypass it anyway. Light setup: file users + SQLite + TOTP/WebAuthn.
- External uptime check (UptimeRobot, one monitor on n8n `/healthz`) — **trigger: n8n automations/public webhooks in active use.**
- Beszel (hub + agent) for metrics history; agent via socket-proxy `DOCKER_HOST`, never the raw socket.

## Not now
- Purging the unused provider packages: inactive, not exposed; the audit guards the listeners.
- New services without a concrete need.
- Changing the TLS/DNS scheme (see `docs/dns.md`).
- Prometheus/Grafana/Loki — overkill for this size.
- Trivy in CI (a YAML-only repo gives it nothing to scan).
- `${VAR:?}` required-variable syntax (adds friction to `make verify` without `.env`).

## Decisions
- Docker API only through socket-proxy with read-only access.
- Secrets live only in `.env` and host files under `/etc/eigenstack/`; the restic offsite backup includes `.env`.
- No local dev setup — the stack targets the VPS only.
- fail2ban bans via `iptables-multiport` in `DOCKER-USER` (not nftables) — required for Docker-published ports.
- Host jobs run from **root** cron (need `/etc/eigenstack/*` and root-owned `logs/`).
- Fewer moving parts; lightweight monitoring (healthchecks + Telegram); external uptime monitoring deferred (see Later).
- Deploys stay manual (`git pull` + `make update` over SSH); no push-triggered auto-deploy (reasons: `docs/host-setup.md` §10).
- n8n majors are done by hand, not by Dependabot (`.github/dependabot.yml` ignore); see `docs/updating.md`.
- Script tests are plain bash with mocks on `PATH` (no bats), run by `make test` in a throw-away container
  (`--network none`, no Docker socket, repo read-only): a forgotten mock can never reach the live stack or host,
  and `host-audit` cases can write `/etc` fixtures as root. `tests/run.sh` refuses to run outside that container.
- Tool images used by `make lint` / `make test` are pinned by tag + digest in the Makefile (Dependabot does not see
  them): bump by hand, procedure in `docs/updating.md`.
