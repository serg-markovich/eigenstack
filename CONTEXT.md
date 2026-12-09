# eigenstack — context

## Now (2026-12-09)
MAINTENANCE — hardening finished and deployed (release `v1.2.0`). Stack: Traefik, socket-proxy, Vaultwarden, n8n.

Verified on the VPS (2026-12-09):
- All 4 services `healthy`; HSTS/nosniff headers live; Vaultwarden live sync fixed; `/admin` behind argon2 token.
- fail2ban: `traefik-dashboard` + `traefik-vaultwarden` ban in `DOCKER-USER` — live-tested from a phone (site unreachable).
- Root cron: `backup.sh` 03:00 (volumes auto-discovered → local tar → restic B2 → healthchecks), `backup.sh test` monthly (1st, 04:00),
  `health-alert.sh` every 10 min. No user cron jobs.
- Backups (2026-12-09): `sudo make restore-test` passed on the VPS (n8n + vaultwarden restored, SQLite ok, both healthy; ~70 s).
  Third healthchecks check `HEALTHCHECKS_RESTORE_URL` (31 d / 2 d grace) lives in `/etc/eigenstack/restic.env`
  (it was missing there until 2026-12-09; first ping confirmed after the fix — an unset URL used to be silent).
- Rehearsal done: `restore-test` on `main` (vaultwarden 1.37.5 image on a restored copy) passed — SQLite ok, healthy. Running stack is still on the old tags.
- Alerts: own Telegram bot (details from `health-alert.sh`) + healthchecks.io via HealthChecksBot
  (checks `eigenstack-backup` 1 d / 2 h grace, `eigenstack-host` 10 min / 20 min grace).
- Host audit (`sudo make host-audit`, 2026-12-09): no ❌, no ⚠️. `deploy` account removed (unused); `apt upgrade` done (incl. docker-ce 29.10).
  Public listeners: only 22/80/443; `exim4` on loopback :25 only; `apache2`/`bind9`/`fetchmail`/`snmp`/`cifs-utils` installed but unused (provider image).
- Host facts: openvz, Docker 29.7.2, `iptables` legacy (`f2b-*` chains appear lazily on first ban), fail2ban 1.0.2,
  4 GB RAM / no swap, disk 8%; n8n ~270 MB, others ~30 MB. Host TZ is UTC, Traefik logs in Europe/Berlin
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
- [ ] **GitHub:** delete any Actions secret / deploy key that belonged to the removed `deploy` account (Settings → Secrets, Deploy keys).

## Session 1 — dependencies (Dependabot; owner deploys each step)
- Open PRs, one by one, never blind-merge: #4 vaultwarden 1.37.5 (patch, safe) · #3 traefik v3.8.0 (minor) ·
  #5 actions/checkout v7 · #6 socket-proxy `v0.5.0 → 3.4` (odd tag jump — verify upstream first) ·
  #7 n8n `1.123 → 3.5` (two majors — own plan: backup + restore-test first, read release notes, step through 2.x).
- Procedure per image bump: `docs/updating.md` (rule in AGENTS.md §Dependabot PRs). Summary, owner on the VPS:
  1. Release notes read; CI on the PR green.
  2. `git fetch && git checkout dependabot/<branch>`; stateful image (n8n, vaultwarden) → `sudo make restore-test` first.
  3. `sudo make backup` → `make update` → `make status` (all `healthy`) + real request (Traefik: both sites; n8n `/healthz`).
  4. OK → merge the PR on GitHub, `git checkout main && git pull`. Broken → `git checkout main && make update`; data problem → restore from backup.
  CI-only bump (#5): CI green → merge, nothing on the VPS.
- Order: #4 → #5 → #3, then #6 (verify the tag jump upstream first), then #7 as its own plan. Add `dependabot.yml` ignore for n8n majors.

## Session 2 — CI and tests (code)
- `shellcheck scripts/*.sh` already runs in CI (`ci.yml`); keep it clean locally with `pip install shellcheck-py`.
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
