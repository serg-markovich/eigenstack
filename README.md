# eigenstack

## Status
MAINTENANCE — personal infra stack, deployed and stable on a VPS; only hardening tasks remain.

## Overview
Self-hosted personal cloud via Docker Compose; single `.env` configures everything.
- Traefik v3 — reverse proxy, auto-TLS (Let's Encrypt), JSON access logs.
- docker-socket-proxy — read-only Docker API access; direct socket never mounted.
- Vaultwarden — self-hosted Bitwarden-compatible password manager (signups disabled).
- n8n — workflow automation (own user management; webhook host is public by design).
- Host-level fail2ban + logrotate — dashboard brute-force protection, log retention.

## Quick Start (local)
```bash
sudo apt install mkcert
git clone https://github.com/serg-markovich/eigenstack.git && cd eigenstack
cp .env.example .env   # set BASE_DOMAIN, hosts, tokens
make setup-local       # mkcert CA + certs + /etc/hosts
make up
curl -k https://vault.eigenstack.local   # verify
```

## Quick Start (production)
```bash
cp .env.example .env   # switch to prod hosts, set ACME_EMAIL, tokens, htpasswd ($$-escaped)
                       # n8n also needs N8N_HOST + N8N_ENCRYPTION_KEY and a DNS A record
make up                     # requires ports 80/443 public + DNS pointing at server
```

## Status & Roadmap

### Working
- Auto-TLS via Let's Encrypt production CA; permanent HTTP→HTTPS redirect.
- Dashboard behind basic auth; 401s logged (`addInternals`) and banned by fail2ban (5 fails / 10 min → 1 h ban).
- Backups: `make backup` — full volumes (vaultwarden, n8n), 7-day retention, cron-ready (03:00); offsite via restic → B2.
- CI: compose lint, stack smoke test, Trivy scan.
- Access-log rotation via host logrotate template (`scripts/logrotate-traefik.conf`).

### Broken / Incomplete
- Deprecated websocket config: `WEBSOCKET_ENABLED` + port-3012 router.
- Trivy in CI cannot fail the build (no `--exit-code`); images use `latest` tags (except n8n).

## Backup

```bash
make backup    # full volumes (vaultwarden, n8n) → backups/*.tar.gz, 7-day retention
```

Cron (user): `0 3 * * * cd ~/eigenstack && make backup >> ~/eigenstack/backups/backup.log 2>&1`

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

Cron (root): `30 3 * * * /bin/bash /home/serg/eigenstack/scripts/restic-offsite.sh >> /home/serg/eigenstack/backups/offsite.log 2>&1`

Retention: 7 daily / 5 weekly / 6 monthly. Monthly: `sudo make restore`, verify `restore-test/`, plus integrity check: `sudo bash -c 'set -a; . /etc/eigenstack/restic.env; set +a; restic check'`.

## Monitoring (lightweight)
- **Backup dead-man switch**: restic script pings healthchecks.io (success + `/fail`); missing ping = email. Add `HEALTHCHECKS_URL=https://hc-ping.com/<uuid>` to `/etc/eigenstack/restic.env`.
- **Resource alerts**: `scripts/health-alert.sh` (cron `0 */4 * * *`, log → `logs/alert.log`) — disk >80%, memory >85%, stopped/unhealthy containers, TLS <14 days → Telegram (`TG_BOT_TOKEN` + `TG_CHAT_ID` in `/etc/eigenstack/alert.env`, chmod 600; bot via @BotFather, chat id via `getUpdates`).

## Adding & removing services

```bash
make add-service     # scaffold: compose block + Traefik labels + no-new-privileges, validated
make remove-service  # removes service block, unused volume declaration, env hint
```

Flow: run **locally** → review diff → commit + push → on server `git pull`, set `<NAME>_HOST` in `.env` → `make up` (TLS auto; wildcard DNS already resolves). If the service keeps data: add its volume tar to the `backup` recipe; on removal delete data with `docker volume rm eigenstack_<volume>` — scripts never delete data.

## Security Notes
- Docker socket only via socket-proxy on internal `eigen-docker-proxy` network.
- All containers: `no-new-privileges:true`; TLS ≥ 1.2, `sniStrict`.
- Vaultwarden `SIGNUPS_ALLOWED=false`; admin token required; signups closed.

## More Docs
- `AGENTS.md` — AI assistant rules; `CONTEXT.md` — tech snapshot & debt.
- Host setup details: `fail2ban/`, `scripts/logrotate-traefik.conf`, cron example in git history.

## License
MIT
