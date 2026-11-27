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
- Backups: `make backup` — sqlite snapshot, 7-day retention, cron-ready (03:00).
- CI: compose lint, stack smoke test, Trivy scan.
- Access-log rotation via host logrotate template (`scripts/logrotate-traefik.conf`).

### Broken / Incomplete
- Backup covers `db.sqlite3` only — attachments and RSA keys in `/data` not backed up.
- Deprecated websocket config: `WEBSOCKET_ENABLED` + port-3012 router.
- Trivy in CI cannot fail the build (no `--exit-code`); images use `latest` tags.

### Next Steps
1. Extend `make backup` to full `/data` (db + attachments + keys); add offsite copy.
2. Pin image versions, remove deprecated websocket router, add container healthchecks.
3. Make Trivy in CI fail the build on HIGH/CRITICAL findings.

## Security Notes
- Docker socket only via socket-proxy on internal `eigen-docker-proxy` network.
- All containers: `no-new-privileges:true`; TLS ≥ 1.2, `sniStrict`.
- Vaultwarden `SIGNUPS_ALLOWED=false`; admin token required; signups closed.

## More Docs
- `AGENTS.md` — AI assistant rules; `CONTEXT.md` — tech snapshot & debt.
- Host setup details: `fail2ban/`, `scripts/logrotate-traefik.conf`, cron example in git history.

## License
MIT
