# eigenstack — context

## Now (2026-12-09)
HARDENING — repo work done on branch `chore/hardening` (steps 1–7, 9 below), **not yet deployed**.
The VPS still runs `731abc8`; everything in §Owner deploy has to be done by the owner (needs sudo/cron).

Defects found by the 2026-12-09 audit and fixed in the branch (verify after deploy):
- fail2ban banned nothing: the nftables ban action errored out (`Failed to execute ban`) and would in any case sit on
  `INPUT` while Docker traffic goes through `FORWARD` → jails now use `iptables-multiport` + `chain = DOCKER-USER`; new `traefik-vaultwarden` jail.
- Vaultwarden live sync was broken (`/notifications/hub` → 502, dead port-3012 router) → router removed.
- `health-alert.sh` had never run (user cron could not write root-owned `logs/`, nor read `alert.env`)
  → root cron, rewritten (Docker down, missing containers, heartbeat, state-change alerts).
- Backup could leave vaultwarden/n8n stopped on failure → `scripts/backup.sh` with EXIT trap; one root cron.
- No log rotation / memory limits / healthchecks / HSTS; `latest` tags → fixed in compose + Traefik config.
- Verified 2026-12-09: dashboard jail bans via `DOCKER-USER` (live test from a phone: page unreachable). `traefik-vaultwarden` jail also confirmed by the owner (6 wrong logins → banned). `f2b-*` chains appear lazily on first ban.
- Server facts: virtualization is **openvz** (iptables works), Docker 29.7.2, `iptables` is **legacy** (DOCKER-USER lives there), fail2ban 1.0.2,
  4 GB RAM / no swap, disk 8%. n8n uses ~270 MB, others ~30 MB.

## Owner deploy (run in this order after merging the branch)
1. `docker rm pensive_moore` (stray hello-world).
2. Vaultwarden admin token (optional but recommended): `docker run --rm -it vaultwarden/server:1.37.2 /vaultwarden hash`;
   put the result into `.env` single-quoted: `VAULTWARDEN_ADMIN_TOKEN='$argon2id$...'`.
3. `cd ~/eigenstack && git pull && make up && docker compose restart traefik`
   (recreates all services: pinned images, log rotation, limits; restart picks up `traefik.yml`).
   Check: `docker compose ps` → traefik/n8n/socket-proxy/vaultwarden `healthy`;
   `curl -sI https://<vault-host> | grep -i strict-transport`; `curl -s -o /dev/null -w '%{http_code}' https://<vault-host>/notifications/hub` ≠ 502.
4. fail2ban (docs/fail2ban.md): `sudo cp fail2ban/filter.d/traefik-*.conf /etc/fail2ban/filter.d/`,
   `sudo cp fail2ban/jail.d/traefik-*.conf /etc/fail2ban/jail.d/`, set `logpath` in both jails to
   `/home/serg/eigenstack/logs/traefik/access.log`, `sudo fail2ban-client reload`,
   `sudo iptables -S DOCKER-USER` shows `f2b-*`, then the **live test from a phone** (must time out) and unban.
5. Backup: `crontab -e` (user) → delete the `make backup` line; `sudo crontab -e` → replace the restic line with
   `0 3 * * * /bin/bash /home/serg/eigenstack/scripts/backup.sh >> /home/serg/eigenstack/backups/backup.log 2>&1`;
   run once: `sudo bash ~/eigenstack/scripts/backup.sh`; confirm services are up and healthchecks got a ping.
6. Health: `crontab -e` (user) → delete the health-alert line; `sudo crontab -e` → add
   `*/10 * * * * /bin/bash /home/serg/eigenstack/scripts/health-alert.sh >> /home/serg/eigenstack/logs/alert.log 2>&1`;
   add `HEALTHCHECKS_URL=https://hc-ping.com/<uuid>` (new, separate check) to `/etc/eigenstack/alert.env`;
   run once with sudo; test an alert by stopping n8n for ~1 min, expect Telegram + later "resolved".
7. Restore drill (before putting real passwords into Vaultwarden): `sudo make restore`, inspect `restore-test/`, delete it.

## Remaining step — external monitoring (owner, outside the repo)
- [ ] healthchecks.io: `eigenstack-backup` (daily, grace 2 h) and `eigenstack-host` (period 10 min, grace 20 min), Telegram integration.
- [ ] UptimeRobot / Better Stack: HTTPS checks for vault (`/alive`) and n8n (`/healthz`) from outside.

## Later (separate iteration)
- Beszel (hub + agent) for metrics history + Telegram alerts; agent must use socket-proxy via `DOCKER_HOST`, never the raw socket.

## Not now
- Trivy in CI (filesystem scan of a YAML-only repo found nothing; revisit with `trivy config`/image scans if wanted).
- New services without a concrete need.
- Changing the TLS/DNS scheme (see `docs/dns.md`).
- Prometheus/Grafana/Loki — overkill for this size.
- `${VAR:?}` required-variable syntax (adds friction to `make verify` without `.env`).

## Open questions
- Does this n8n instance power `content-pipeline`? Neutral TODO: do not investigate until the owner raises it.

## Decisions
- Docker API only through socket-proxy with read-only access.
- Secrets live only in `.env` and host files under `/etc/eigenstack/`; the restic offsite backup includes `.env`.
- 2026-12-09: no local dev setup — `setup-local`/mkcert removed; the stack targets the VPS only.
- 2026-12-09: keep Vaultwarden — not used yet (owner waited for the stack to mature); vault is empty,
  so step 2/6 changes carry no data risk. Before first real use: finish steps 1–6 and do a restore drill.
- 2026-12-09: fail2ban bans via `iptables-multiport` in `DOCKER-USER` (not nftables) — required for Docker-published ports.
- 2026-12-09: prefer fewer moving parts (simplify over add); lightweight monitoring (healthchecks + Telegram, later Beszel).
