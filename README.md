# eigenstack

## Status
MAINTENANCE — personal infra stack on a VPS (`v1.2.0`). Hardened and monitored: fail2ban, verified backups, health alerts + heartbeat, log rotation.

## Overview
Self-hosted personal cloud via Docker Compose; single `.env` configures everything.
- Traefik v3 — reverse proxy, auto-TLS (Let's Encrypt), JSON access logs.
- docker-socket-proxy — read-only Docker API access; direct socket never mounted.
- Vaultwarden — self-hosted Bitwarden-compatible password manager (signups disabled).
- n8n — workflow automation (own user management; webhook host is public by design).
- Host-level fail2ban + logrotate — dashboard and Vaultwarden brute-force protection, log retention.

`make update` pulls the pinned images, recreates changed services and deletes images no container uses.

## Quick Start
```bash
git clone https://github.com/serg-markovich/eigenstack.git && cd eigenstack
cp .env.example .env   # hosts, ACME_EMAIL, tokens, htpasswd ($$-escaped), N8N_HOST + N8N_ENCRYPTION_KEY
make up                # requires ports 80/443 public + DNS pointing at server
```

## Status & Roadmap

### Working
- Auto-TLS via Let's Encrypt production CA; permanent HTTP→HTTPS redirect.
- Dashboard behind basic auth; 401s logged (`addInternals`); fail2ban bans dashboard and Vaultwarden brute-force in `DOCKER-USER` (5 fails / 10 min → 1 h ban).
- Backups: `sudo make backup` — full volumes (vaultwarden, n8n), 7-day local retention, offsite via restic → B2, one root cron (03:00).
- Disk hygiene: container logs rotated by Docker (`x-logging`); host logs (Traefik access log, `alert.log`, `backup.log`) via `scripts/logrotate-eigenstack.conf` → `/etc/logrotate.d/eigenstack`; `make update` prunes unused images.

### Known gaps
- No external uptime check — deferred until n8n automations/public webhooks are in active use (internal checks cover containers, host, backups, TLS).
- No metrics history (candidate: Beszel).

## Backup

`scripts/backup.sh` (run as root, `sudo make backup`): stops vaultwarden + n8n, writes plain `backups/<service>-<ts>.tar` per volume (no gzip, so restic can deduplicate), verifies each archive, **always** starts the services again (EXIT trap), prunes local archives >7 days, then pushes offsite via restic and pings healthchecks.io once the whole chain succeeded (`/fail` otherwise).

Cron (root): `0 3 * * * /bin/bash /home/serg/eigenstack/scripts/backup.sh >> /home/serg/eigenstack/backups/backup.log 2>&1`

Restore a volume archive: `tar xf backups/<file>.tar -C <target-dir>` (older archives are `.tar.gz` → `tar xzf`).

### Offsite (restic → Backblaze B2)

Encrypted push of `backups/` + `.env` (all secrets). One-time setup:

```bash
# 1. B2: create private bucket + app key
sudo apt install restic
sudo install -d -m 700 /etc/eigenstack
sudo nano /etc/eigenstack/restic.env   # B2_ACCOUNT_ID, B2_ACCOUNT_KEY,
                                       # RESTIC_PASSWORD (long random; losing it loses backups)
                                       # RESTIC_REPOSITORY=b2:<bucket>  (s3: form needs AWS_* keys)
sudo chmod 600 /etc/eigenstack/restic.env
sudo bash -c 'set -a; . /etc/eigenstack/restic.env; set +a; restic init'
sudo make offsite && sudo make restore   # first run + restore drill
```

Offsite upload is part of `backup.sh`; `make offsite` runs it standalone (it pings healthchecks itself in that case).

Retention: 7 daily / 5 weekly / 6 monthly. Monthly: `sudo make restore`, verify `restore-test/`, plus integrity check: `sudo bash -c 'set -a; . /etc/eigenstack/restic.env; set +a; restic check'`.

## Monitoring (lightweight)
- **Backup dead-man switch**: `backup.sh` pings healthchecks.io after the whole chain (`/fail` on error); a missing daily ping alerts too. `HEALTHCHECKS_URL=https://hc-ping.com/<uuid>` in `/etc/eigenstack/restic.env` (check: period 1 day, grace 2 h).
- **Health alerts + host heartbeat**: `scripts/health-alert.sh` (root cron every 10 min, log → `logs/alert.log`) checks Docker daemon, every compose service (missing / not running / unhealthy), disk >80%, memory >85% (available), TLS <14 days. Telegram fires only when the set of issues changes (plus a 24 h reminder and a "resolved" message). It pings `HEALTHCHECKS_URL` on **every** run (`/fail` on issues), so a dead host or dead cron also alerts via healthchecks.io.
  - Setup in `/etc/eigenstack/alert.env` (chmod 600): `TG_BOT_TOKEN`, `TG_CHAT_ID` (bot via @BotFather, chat id via `getUpdates`), `HEALTHCHECKS_URL=https://hc-ping.com/<uuid>` (a separate check: period 10 min, grace 20 min).
  - Cron (root): `*/10 * * * * /bin/bash /home/serg/eigenstack/scripts/health-alert.sh >> /home/serg/eigenstack/logs/alert.log 2>&1`
- **Two alert channels by design**: your own bot carries the details from `health-alert.sh`; healthchecks.io (its Telegram integration) alerts when a check goes silent — the only path that still works if the whole host is down.

## Adding & removing services

```bash
make add-service     # scaffold: compose block + Traefik labels + no-new-privileges, validated
make remove-service  # removes service block, unused volume declaration, env hint
```

Flow: run **locally** → review diff → commit + push → on server `git pull`, set `<NAME>_HOST` in `.env` → `make up` (TLS auto; wildcard DNS already resolves). If the service keeps data: add it to `SERVICES`/`VOLUMES` in `scripts/backup.sh`; on removal delete data with `docker volume rm eigenstack_<volume>` — scripts never delete data.

## Security Notes
- Docker socket only via socket-proxy on internal `eigen-docker-proxy` network.
- All containers: `no-new-privileges:true`, rotated logs, memory limits; TLS ≥ 1.2, `sniStrict`, HSTS + nosniff headers (`traefik/dynamic/headers.yml`).
- Vaultwarden `SIGNUPS_ALLOWED=false`; `/admin` protected by an argon2-hashed `ADMIN_TOKEN` (single-quoted in `.env`, see `.env.example`).

## More Docs
- `AGENTS.md` — AI assistant rules; `CONTEXT.md` — tech snapshot & debt.
- Host guides: `docs/fail2ban.md` (brute-force protection), `docs/dns.md` (records, Cloudflare, TLS).

## License
MIT
