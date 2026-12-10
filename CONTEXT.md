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

## Session 3 — first-run wizard `make init` (code; owner answers the prompts once)
- Interactive `scripts/init.sh`: asks base domain, ACME email, TZ, dashboard user + password; derives hosts
  (`traefik.`/`vault.`/`n8n.<domain>`); generates secrets (`N8N_ENCRYPTION_KEY` via `openssl rand`, dashboard bcrypt
  with `$$` escaping, Vaultwarden argon2 via `vaultwarden hash`); writes `.env` from `.env.example` (chmod 600,
  never overwrites an existing `.env` without asking). Optional step: render host files (fail2ban jails, logrotate,
  cron lines) with `$PWD` / `$(id -un)`, print the `sudo` commands instead of running them.
- Goal: zero personal values anywhere in the repo; a new user gets a working `.env` without reading every comment.

## Later
- SSO (Authelia, forward-auth) — **trigger: first new service without its own auth, or n8n in active use.**
  Vaultwarden API/clients and n8n webhooks must bypass it. Light setup: file users + SQLite + TOTP/WebAuthn.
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
