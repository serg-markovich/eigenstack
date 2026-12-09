# eigenstack — context

## Now (2026-12-09)
MAINTENANCE — hardening finished and deployed (release `v1.2.0`). Stack: Traefik, socket-proxy, Vaultwarden, n8n.

Verified on the VPS (2026-12-09):
- All 4 services `healthy`; HSTS/nosniff headers live; Vaultwarden live sync fixed; `/admin` behind argon2 token.
- fail2ban: `traefik-dashboard` + `traefik-vaultwarden` ban in `DOCKER-USER` — live-tested from a phone (site unreachable).
- Root cron: `backup.sh` 03:00 (local tar → restic B2 → healthchecks), `health-alert.sh` every 10 min. No user cron jobs.
- Alerts: own Telegram bot (details from `health-alert.sh`) + healthchecks.io via HealthChecksBot
  (checks `eigenstack-backup` 1 d / 2 h grace, `eigenstack-host` 10 min / 20 min grace).
- Host (read-only snapshot 2026-12-09): SSH keys-only + no root ✅, UFW active ✅, unattended-upgrades ❌, sshd jail on nftables ⚠️ — see §Next.
- Host facts: openvz, Docker 29.7.2, `iptables` legacy (`f2b-*` chains appear lazily on first ban), fail2ban 1.0.2,
  4 GB RAM / no swap, disk 8%; n8n ~270 MB, others ~30 MB. Host TZ is UTC, Traefik logs in Europe/Berlin
  (harmless fail2ban warning; fix with `timedatectl set-timezone Europe/Berlin` if wanted).

## How to work (read first)
Planned work is split into **numbered sessions** below. One session = one conversation, done in order
(Session 1 → 2 → 3) unless the owner picks another. Within a session:
1. Read the session block + §Decisions. If a fact on the server contradicts the plan → stop and ask.
2. Branch `<type>/<topic>` from `main`. Small steps; after each: `make verify`, `shellcheck scripts/*.sh`, tests
   (mock `docker`/`restic`/`curl` in the scratchpad), commit (Conventional Commits).
3. Server: read-only over SSH only (command given by the owner in-session; never write host/IP/key into the repo).
   Anything with `sudo`, cron, or the live stack goes into an **Owner deploy** block of ready-to-paste commands.
4. No push / merge / tag — give the owner the commands. Never read `.env`, `/etc/eigenstack/*`, `backups/`.
5. Done = owner confirmed the deploy. Then: delete the session block, update §Now, CHANGELOG `[Unreleased]`, README if user-visible.

## Next
- [ ] **Host fixes (owner, ~10 min, commands in `docs/host-setup.md`):** install unattended-upgrades (§4, not installed);
  copy `fail2ban/jail.d/sshd.conf` + restart fail2ban (§5, stock nftables action fails on this OpenVZ host);
  `X11Forwarding no` (§2); confirm the extra account in the `docker` group is intended (§1).
- [ ] **Dependabot PRs** — one by one, never blind-merge: #4 vaultwarden 1.37.5 (patch, safe) · #3 traefik v3.8.0 (minor) ·
  #5 actions/checkout v7 · #6 socket-proxy `v0.5.0 → 3.4` (odd tag jump — verify upstream first) ·
  #7 n8n `1.123 → 3.5` (two majors — own plan + backup; consider a Dependabot ignore for n8n majors).

## Session 1 — backup reliability (code; owner runs one `sudo` test)
- `backup.sh` auto-discovers named volumes + owning services from `docker compose config --format json`;
  opt-out label `eigenstack.backup=false`. `add-service`/`remove-service` stop caring about backups.
- Merge `restic-offsite.sh` + `restic-restore.sh` into `backup.sh` subcommands (`run | offsite | restore | test`):
  one env loader, one healthchecks ping helper. Keep `make backup/offsite/restore` names.
- `make restore-test`: latest snapshot → temp volumes → isolated copies (no Traefik labels, not on `eigen-web`, no ports;
  n8n gets `N8N_ENCRYPTION_KEY` from the restored `.env`) → wait for health (+ SQLite `integrity_check`) → tear down →
  ping a 3rd healthchecks check; monthly root cron. Replaces the manual restore drill.
- Tests: mocked docker/restic locally (as for backup.sh), shellcheck, `make verify`; owner: `sudo make restore-test` once.

## Session 2 — host audit (code; owner runs one `sudo` check)
- `scripts/host-audit.sh` (read-only, `sudo`): checks every "Check:" line of `docs/host-setup.md` — sshd -T values,
  UFW, only Traefik publishes ports, unattended-upgrades, fail2ban jails + actions, `/etc/eigenstack` perms, root cron,
  logrotate, docker group members. Output: ✅/❌ per item, exit 1 on any ❌. `make host-audit`.

## Session 3 — first-run wizard `make init` (code; owner answers the prompts once)
- Interactive `scripts/init.sh`: asks base domain, ACME email, TZ, dashboard user + password; derives hosts
  (`traefik.`/`vault.`/`n8n.<domain>`); generates secrets (`N8N_ENCRYPTION_KEY` via `openssl rand`, dashboard bcrypt
  with `$$` escaping, Vaultwarden argon2 via `vaultwarden hash`); writes `.env` from `.env.example` (chmod 600,
  never overwrites an existing `.env` without asking). Optional step: render host files (fail2ban jails, logrotate,
  cron lines) with `$PWD` / `$(id -un)`, print the `sudo` commands instead of running them.
- Goal: zero personal values anywhere in the repo; a new user gets a working `.env` without reading every comment.

## Later
- Add a `LICENSE` file (README says MIT, file is missing) — needs a copyright holder line, owner decides the name.
- SSO (Authelia, forward-auth) — **trigger: first new service without its own auth, or n8n back in active use.**
  Today it would only add 2FA to the Traefik dashboard, Vaultwarden `/admin` and a 2nd layer before the n8n UI;
  Vaultwarden API/clients and n8n webhooks must bypass it anyway. Light setup: file users + SQLite + TOTP/WebAuthn.
- External uptime check (UptimeRobot, one monitor on n8n `/healthz`) — **trigger: n8n automations/public webhooks in active use.**
- Beszel (hub + agent) for metrics history; agent via socket-proxy `DOCKER_HOST`, never the raw socket.

## Not now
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
