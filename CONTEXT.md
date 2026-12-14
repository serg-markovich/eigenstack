# eigenstack — context

## Now
MAINTENANCE. Stack: Traefik v3.8.0, socket-proxy `3.4` (digest-pinned), Vaultwarden 1.37.5, n8n 3.6.0.
All `healthy`; `make smoke` and `restore-test` green. Host jobs: `docs/host-setup.md` §7; monitoring: README "Monitoring".
Host-specific details (provider, versions, resources) are kept outside the repo.

## Direction
Open-source chassis (MIT) that a small business (1–20 people, EU/DSGVO) can run in production. The paid part is
operating it (setup, updates, recovery, support under its own contract), not the code.
- Public chassis + private per-client config (`.env`, `compose.override.yml`, client docs). No client data in this repo.
- The owner's VPS is staging: updates are tested there, clients get a tagged release.
- Every session must stay usable for a single self-hoster too.

## How to work (read first)
One numbered session = one conversation, in order unless the owner picks another.
1. Read the session block + §Decisions. If a fact on the server contradicts the plan → stop and ask.
2. `git branch --no-merged main`, then branch per AGENTS.md §Git. Small steps; after each: `make verify`, `make lint`,
   `make test`, commit.
3. Server: read-only over SSH (never write host/IP/key into the repo). Anything with `sudo`, cron or the live stack
   goes into an **Owner deploy** block of ready-to-paste commands.
4. No push / merge / tag — give the owner the commands. Never read `.env`, `/etc/eigenstack/*`, `backups/`.
5. Done = owner confirmed the deploy. Then update §Now, CHANGELOG `[Unreleased]`, README if user-visible;
   propose deleting the session block, delete it after the owner confirms.

## Session 1 — data safety (owner runs one drill)
Gap: nothing restores into the live volumes of a new host, and the server's keys can delete its own offsite backups.
1. `backup.sh`: restore the latest snapshot (`.env` + volumes) into a fresh install; refuses if `.env` exists or a
   target volume is non-empty. Test case + Makefile target.
2. Append-only offsite: the server's storage key cannot delete (no delete permission or Object Lock); old snapshots go
   via a bucket lifecycle rule or `prune` from a trusted machine. Check restic + provider behaviour first.
3. Recovery kit kept outside the server: restic password, storage keys, copy of `N8N_ENCRYPTION_KEY`.
4. `docs/disaster-recovery.md`: new VPS → host-setup → clone → kit → restore → DNS → `make up` + `make smoke`;
   RPO (daily → up to 24 h) and RTO from the drill.
5. Drill on a temporary VPS: time it, write the RTO into the doc, destroy the VPS.

## Session 2 — less data loss for the databases
Decide first: hourly online `sqlite3 .backup` into the restic chain (RPO 1 h, nothing new) vs Litestream sidecar
(RPO seconds, new container). Also: n8n on SQLite vs Postgres (recommended by n8n for production). Files outside the DB
keep the regular backup. Update restore, `restore-test` and the DR doc.

## Session 3 — users and mail
- Optional SMTP relay via env (`SMTP_*` → Vaultwarden + n8n; empty = mail off): client's own mailbox or an EU
  transactional service (e.g. Brevo).
- Vaultwarden: first-user invite via temporarily enabled `/admin`, "2FA required" policy, Emergency Access.
- Offboarding checklist: Vaultwarden, n8n, SSH keys, shared secrets.

## Session 4 — admin access via VPN
SSH and the Traefik dashboard only through the VPN; publicly only 80/443. Choose WireGuard vs Tailscale/Headscale first.
Update `host-setup.md`, `host-audit.sh` (+ test), fail2ban docs.

## Session 5 — ownership and exit (no vendor lock-in)
All accounts in the client's name (domain, VPS, offsite storage, mail), operator has delegated access only. Sealed recovery kit at
the client, "how another admin takes over" page, handover template (what runs, access, RPO/RTO, contacts).

## Session 6 — multi-client operations
- Versioned releases (tags + CHANGELOG): staging → tag → clients. Client overlay layout; the chassis is never forked.
- External uptime check per client; alerts go to operator and client.
- `make init`: writes only `.env` (600), no sudo, refuses if `.env` exists (a rebuild restores `.env` from backup —
  a new `N8N_ENCRYPTION_KEY` loses n8n credentials). Follows `.env.example` conventions, so new services need no
  change: `*_HOST=<sub>.yourdomain.de` → user's domain; `changeme_generate_with_openssl` → `openssl rand`; other
  placeholders listed as "fill by hand". Dashboard bcrypt via `httpd:2.4-alpine htpasswd -niB` (stdin, `$` → `$$`).
  Vaultwarden `ADMIN_TOKEN` left empty (`/admin` off).

## Session 7 — compliance pack (doc templates)
TOM, retention and deletion (access logs 14 days, backups up to 6 months), AVV checklist (VPS, offsite storage EU region, mail).

## Next
- n8n, once it is used: run the task runner as an external container (internal mode is deprecated).

## Later
- SSO (Authelia) — **trigger: first service without its own auth.** Today it would cover only the Traefik dashboard
  (Vaultwarden clients and n8n webhooks must bypass it; n8n has its own users).
- Beszel for metrics history; agent via socket-proxy `DOCKER_HOST`, never the raw socket.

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
- Failover is manual: alerts detect, a human runs one restore command. Auto-failover on a false "server dead" leaves
  two instances accepting writes — worse than downtime.
- Mail only through an SMTP relay (client's mailbox or a transactional service); never run a mail server.
- Script tests are plain bash with mocks on `PATH`, run only in an isolated throw-away container (`make test`),
  so a forgotten mock can never reach the live stack or host.
