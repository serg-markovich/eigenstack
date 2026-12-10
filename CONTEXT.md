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

## Direction
Open-source chassis (this repo, MIT) that a small business (1–20 people, EU/DSGVO) can run in production; the paid part
is operating it (setup, updates, recovery, support under its own contract), not the code.
- Public chassis + **private per-client config** (`.env`, `compose.override.yml` for extra services, client docs).
  No client name, data or config ever enters this repo.
- The owner's own VPS is the staging instance: updates are tested here, clients get a tagged release, not `main`.
- Sessions 3–9 below are the path to that; each must stay usable for a single self-hoster too.

## Session 3 — data safety: recovery to a clean server + backups the server cannot delete (owner runs one drill)
Today `backup.sh restore` only unpacks into `restore-test/`, `test` uses throw-away containers: nothing restores into
the live volumes of a new host. And the server holds keys that can delete its own offsite backups (ransomware risk).
1. `backup.sh`: mode that restores the latest snapshot (`.env` + volume archives) into the compose volumes of a fresh
   install. Refuses if `.env` exists or any target volume is non-empty. Case in `tests/test-backup.sh`; Makefile target.
2. Append-only offsite: the server's B2 key cannot delete (no `deleteFiles`, or Object Lock); old snapshots are removed
   by a bucket lifecycle rule or `forget/prune` from a trusted machine. Check restic + B2 behaviour before choosing.
3. Recovery kit: what lives outside the server (restic password, B2 keys, copy of `N8N_ENCRYPTION_KEY`) and where
   (password manager with offline client copies + one copy outside it).
4. `docs/disaster-recovery.md`: new VPS → host-setup → clone → `restic.env` from the kit → restore → DNS → `make up`
   + `make smoke`. State RPO (daily → up to 24 h until Session 4) and the RTO measured in the drill.
5. Owner drill on a temporary cheap VPS: time it, write the RTO into the doc, destroy the VPS.

## Session 4 — near-zero data loss for the databases
Goal: RPO of seconds/minutes instead of 24 h. Decide first, then build:
- Litestream sidecar (continuous SQLite replication to B2, RPO ~seconds) vs hourly online `sqlite3 .backup` into the
  existing restic chain (RPO 1 h, no new container). Check WAL mode for n8n's SQLite and the B2 request volume.
- n8n on SQLite vs Postgres (n8n recommends Postgres for production); Postgres would need its own WAL archiving.
- Files outside the DB (Vaultwarden attachments, n8n binary data) keep the regular backup.
- Restore path + `restore-test` + DR doc updated to the new chain.

## Session 5 — users and mail
- SMTP relay, optional and env-driven (`SMTP_HOST/PORT/SECURITY/FROM/USERNAME/PASSWORD` → Vaultwarden + n8n; empty =
  mail off). Doc: client's own mailbox (M365, Google, IONOS…, app password) or an EU transactional service (e.g. Brevo).
- Vaultwarden: first-user invite via temporarily enabled `/admin`, org policy "2FA required", Emergency Access.
- Offboarding checklist: Vaultwarden, n8n, SSH keys, shared secrets.

## Session 6 — admin access via VPN
SSH and the Traefik dashboard reachable only through the VPN; publicly only 80/443. Choose WireGuard vs Tailscale/
Headscale first (same VPN as planned for users). Update `host-setup.md`, `host-audit.sh` (+ test), `fail2ban` docs.

## Session 7 — ownership and exit (no vendor lock-in, bus factor)
- All accounts in the client's name: domain, VPS, B2, mail; the operator gets delegated access only.
- Sealed recovery kit held by the client + a one-page "how another admin takes over" guide.
- Handover document template: what runs, where access lives, RPO/RTO, contacts.

## Session 8 — multi-client operations
- Versioned releases of the chassis (tags + CHANGELOG, semver); update flow: staging (owner VPS) → tag → clients.
- Client overlay layout (private repo or folder: `.env`, `compose.override.yml`); chassis code never forked per client.
- First-run wizard `make init`. Decided: writes only `.env` (chmod 600), no sudo, no external accounts; refuses if
  `.env` exists (edit by hand; a rebuild restores `.env` from backup — new `N8N_ENCRYPTION_KEY` = lost n8n credentials).
  Driven by `.env.example` conventions, so a templated service needs no `init` change: `*_HOST=<sub>.yourdomain.de`
  → user's domain; `changeme_generate_with_openssl` → `openssl rand`; any other placeholder is listed as "fill by hand".
  Dashboard bcrypt via `docker run --rm -i httpd:2.4-alpine htpasswd -niB` (password on stdin, `$` → `$$`).
  Vaultwarden `ADMIN_TOKEN` stays empty (`/admin` off). Host files stay in `docs/host-setup.md`.
- External uptime check per client (UptimeRobot or similar); alerts go to the operator and the client.

## Session 9 — compliance pack (doc templates)
TOM (technical and organisational measures, largely what this repo already does), retention and deletion (access logs
14 days, backups up to 6 months — what a deletion request means for backups), AVV checklist (VPS, B2 EU region, mail).

## Later
- SSO (Authelia, forward-auth) — **trigger: first new service without its own auth.** Today it would only cover the
  Traefik dashboard: Vaultwarden API/clients and n8n webhooks must bypass it, n8n has its own users.
  Light setup: file users + SQLite + TOTP/WebAuthn.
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
- Failover is manual: automatic detection (alerts) + one restore command run by a human. No auto-failover: a false
  "server dead" would leave two instances accepting writes, which is worse than downtime.
- Mail only through an SMTP relay (client's mailbox or a transactional service); never run a mail server.
- Script tests are plain bash with mocks on `PATH`, run only in an isolated throw-away container (`make test`),
  so a forgotten mock can never reach the live stack or host.
