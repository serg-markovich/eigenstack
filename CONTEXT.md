# eigenstack — context

## Now (2026-12-09)
MAINTENANCE — hardening finished and deployed (release `v1.2.0`). Stack: Traefik, socket-proxy, Vaultwarden, n8n.

Verified on the VPS (2026-12-09):
- All 4 services `healthy`; HSTS/nosniff headers live; Vaultwarden live sync fixed; `/admin` behind argon2 token.
- fail2ban: `traefik-dashboard` + `traefik-vaultwarden` ban in `DOCKER-USER` — live-tested from a phone (site unreachable).
- Root cron: `backup.sh` 03:00 (local tar → restic B2 → healthchecks), `health-alert.sh` every 10 min. No user cron jobs.
- Alerts: own Telegram bot (details from `health-alert.sh`) + healthchecks.io via HealthChecksBot
  (checks `eigenstack-backup` 1 d / 2 h grace, `eigenstack-host` 10 min / 20 min grace).
- Host facts: openvz, Docker 29.7.2, `iptables` legacy (`f2b-*` chains appear lazily on first ban), fail2ban 1.0.2,
  4 GB RAM / no swap, disk 8%; n8n ~270 MB, others ~30 MB. Host TZ is UTC, Traefik logs in Europe/Berlin
  (harmless fail2ban warning; fix with `timedatectl set-timezone Europe/Berlin` if wanted).

## Next
- [ ] Dependabot PRs — review one by one, never blind-merge:
  #4 vaultwarden 1.37.5 (patch, safe) · #3 traefik v3.8.0 (minor, read notes) · #5 actions/checkout v7 ·
  #6 socket-proxy `v0.5.0 → 3.4` (odd tag jump — verify upstream versioning first) ·
  #7 n8n `1.123 → 3.5` (two majors — needs a migration plan + backup; consider a Dependabot ignore for n8n majors).
- [ ] Before putting real passwords into Vaultwarden: restore drill that actually opens the restored `.tar`
  (`tar tf restore-test/.../vaultwarden-*.tar`), not just `restic restore`.

## Later
- External uptime check (UptimeRobot, one monitor on n8n `/healthz`) — **trigger: when n8n automations / public
  webhooks are actively used again**. Internal checks already cover containers, host, backups, TLS.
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
