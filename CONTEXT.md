# eigenstack — context

## Now (2026-12-09)
MAINTENANCE — hardening done (`v1.2.0`); dependencies updated and deployed (Session 1 closed). Stack: Traefik v3.8.0,
socket-proxy 3.4 (digest-pinned), Vaultwarden 1.37.5, n8n 3.6.0 (fresh install, owner account created, no workflows yet).

Verified on the VPS (2026-12-09):
- All 4 services `healthy`; HSTS/nosniff headers live; Vaultwarden live sync fixed; `/admin` behind argon2 token.
- fail2ban: `traefik-dashboard` + `traefik-vaultwarden` ban in `DOCKER-USER` — live-tested from a phone (site unreachable).
- Root cron: `backup.sh` 03:00 (volumes auto-discovered → local tar → restic B2 → healthchecks), `backup.sh test` monthly (1st, 04:00),
  `health-alert.sh` every 10 min. No user cron jobs.
- Backups (2026-12-09 16:44 UTC): `sudo make restore-test` passed on the n8n 3.6.0 snapshot (n8n + vaultwarden restored, SQLite ok, both healthy; ~75 s).
  Third healthchecks check `HEALTHCHECKS_RESTORE_URL` (31 d / 2 d grace) lives in `/etc/eigenstack/restic.env`
  (it was missing there until 2026-12-09; first ping confirmed after the fix — an unset URL used to be silent).
- Updates 2026-12-09: all via `make smoke` (all ✅). n8n: old 1.x volume only in backup snapshot `a856b823`.
  Dependabot ignores n8n majors; socket-proxy PRs are digest bumps of the rolling `3.4` tag (`docs/updating.md`).
- Alerts: own Telegram bot (details from `health-alert.sh`) + healthchecks.io via HealthChecksBot
  (checks `eigenstack-backup` 1 d / 2 h grace, `eigenstack-host` 10 min / 20 min grace).
- Host audit (`sudo make host-audit`, 2026-12-09): no ❌, no ⚠️. `deploy` account removed (unused); `apt upgrade` done (incl. docker-ce 29.10).
  Public listeners: only 22/80/443; `exim4` on loopback :25 only; `apache2`/`bind9`/`fetchmail`/`snmp`/`cifs-utils` installed but unused (provider image).
- Host facts: openvz, Docker 29.7.2, `iptables` legacy (`f2b-*` chains appear lazily on first ban), fail2ban 1.0.2,
  4 GB RAM / no swap, disk 9%; n8n 3.x ~580 MB idle, others ~30 MB. Host TZ is UTC, Traefik logs in Europe/Berlin
  (harmless fail2ban warning; fix with `timedatectl set-timezone Europe/Berlin` if wanted).

## How to work (read first)
Planned work is split into **numbered sessions** below. One session = one conversation, done in order
(Session 1 → 2 → 3) unless the owner picks another. Within a session:
1. Read the session block + §Decisions. If a fact on the server contradicts the plan → stop and ask.
2. Check `git branch --no-merged main` first (unmerged session branches), then branch `<type>/<topic>` from `main`. Small steps; after each: `make verify`, `shellcheck scripts/*.sh`, tests
   (mock `docker`/`restic`/`curl` in the scratchpad), commit (Conventional Commits).
3. Server: read-only over SSH only (command given by the owner in-session; never write host/IP/key into the repo).
   Anything with `sudo`, cron, or the live stack goes into an **Owner deploy** block of ready-to-paste commands.
4. No push / merge / tag — give the owner the commands. Never read `.env`, `/etc/eigenstack/*`, `backups/`.
5. Done = owner confirmed the deploy (never close a session block before that). Then: delete the session block, update §Now, CHANGELOG `[Unreleased]`, README if user-visible.

## Next
- After `fix/restore-test-leftovers` is merged: next `restore-test` removes the leftover `eigenrt-20261209161656` (from an aborted 16:16 UTC run).
- n8n when used: external task-runner container (internal mode deprecated), optional free community license key (Settings → Usage and plan).

## Session 2 — CI and tests (code)
- `shellcheck scripts/*.sh` already runs in CI (`ci.yml`); keep it clean locally with `pip install shellcheck-py`.
- Newer shellcheck (`koalaman/shellcheck:stable`) warns SC2337 (`cmd | grep -q` race under pipefail) 3× in `host-audit.sh`: use `<<<`.
- Move the mocks for `backup.sh` / `host-audit.sh` from the scratchpad into `tests/` and run them in CI.

## Session 3 — first-run wizard `make init` (code; owner answers the prompts once)
- Interactive `scripts/init.sh`: asks base domain, ACME email, TZ, dashboard user + password; derives hosts
  (`traefik.`/`vault.`/`n8n.<domain>`); generates secrets (`N8N_ENCRYPTION_KEY` via `openssl rand`, dashboard bcrypt
  with `$$` escaping, Vaultwarden argon2 via `vaultwarden hash`); writes `.env` from `.env.example` (chmod 600,
  never overwrites an existing `.env` without asking). Optional step: render host files (fail2ban jails, logrotate,
  cron lines) with `$PWD` / `$(id -un)`, print the `sudo` commands instead of running them.
- Goal: zero personal values anywhere in the repo; a new user gets a working `.env` without reading every comment.

## Later
- SSO (Authelia, forward-auth) — **trigger: first new service without its own auth, or n8n back in active use.**
  Today it would only add 2FA to the Traefik dashboard, Vaultwarden `/admin` and a 2nd layer before the n8n UI;
  Vaultwarden API/clients and n8n webhooks must bypass it anyway. Light setup: file users + SQLite + TOTP/WebAuthn.
- External uptime check (UptimeRobot, one monitor on n8n `/healthz`) — **trigger: n8n automations/public webhooks in active use.**
- Beszel (hub + agent) for metrics history; agent via socket-proxy `DOCKER_HOST`, never the raw socket.

## Not now
- Purging the unused provider packages (`apache2`, `bind9`, `fetchmail`, `snmp`, `cifs-utils`): inactive, not exposed; the audit guards the listeners.
- New services without a concrete need.
- Changing the TLS/DNS scheme (see `docs/dns.md`).
- Prometheus/Grafana/Loki — overkill for this size.
- Trivy in CI (a YAML-only repo gives it nothing to scan; revisit with image scans if wanted).
- `${VAR:?}` required-variable syntax (adds friction to `make verify` without `.env`).

## Open questions
- Does this n8n instance power `content-pipeline`? Neutral TODO: do not investigate until the owner raises it.

## Decisions
- Docker API only through socket-proxy with read-only access.
- Secrets live only in `.env` and host files under `/etc/eigenstack/`; the restic offsite backup includes `.env`.
- 2026-12-09: no local dev setup — the stack targets the VPS only.
- 2026-12-09: fail2ban bans via `iptables-multiport` in `DOCKER-USER` (not nftables) — required for Docker-published ports.
- 2026-12-09: host jobs run from **root** cron (need `/etc/eigenstack/*` and root-owned `logs/`).
- 2026-12-09: keep Vaultwarden (not used yet, vault empty); prefer fewer moving parts; lightweight monitoring
  (healthchecks + Telegram); external uptime monitoring deferred (see Later).
- 2026-12-09: deploys stay manual (`git pull` + `make update` over SSH); no push-triggered auto-deploy. The leftover `deploy` account
  (key `github-actions-deploy`, docker group) is being removed. Alternative if wanted: a timer that only *notifies* about new commits on `main`.
