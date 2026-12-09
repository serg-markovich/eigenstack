# eigenstack — context

## Now (2026-12-09)
MAINTENANCE → HARDENING. Deployed on the VPS; server tree is clean at `731abc8` (no drift vs repo
except the jail `logpath`). Audit + live diagnostics on 2026-12-09 found real defects — see §Plan.

Facts from the server (2026-12-09):
- fail2ban 1.0.2 detects (3336 fails, 44 bans) but **bans do not block**: `defaults-debian.conf` sets
  `banaction = nftables` (input hook); Docker-published ports go through FORWARD. Live test: 6 bad
  dashboard logins from a phone → still reachable. Vaultwarden logins are not covered by any jail.
- Vaultwarden 1.37.2: `/notifications/hub` → **502** (router points to removed port 3012) → live sync broken.
  No HSTS header on responses.
- `health-alert.sh` has **never run**: user cron redirects into `logs/` which is `root:root` → shell
  fails before the script starts; and `/etc/eigenstack/` is `700 root` → user `serg` can't read `alert.env`.
- Backups run (user cron 03:00 `make backup`, root cron 03:30 restic). Archives are small
  (vaultwarden ~9 KB, n8n ~44 KB); `db.sqlite3` unchanged since 2026-09-02.
- No container log rotation (no `/etc/docker/daemon.json`, json-file without limits); no memory limits.
  4 GB RAM (3.5 GB available), no swap; disk 8% of 63 GB. Docker 29.7.2 (API 1.55).
- Stray container `pensive_moore` (`hello-world`, exited 2026-09-02) — not part of the stack.

## Plan — execution protocol (MANDATORY)
Work strictly **one step at a time, in order**. For every step:
1. Re-read the step. Make only the changes it lists (small, scoped; no drive-by refactors).
2. Verify: `make verify`; `shellcheck scripts/*.sh` if scripts changed; any step-specific check.
3. Show the diff summary, commit with Conventional Commits, tick the checkbox here (`[x]`).
4. Print the **Owner deploy** block for the step (if any), then **STOP and wait** for the owner's "next".
   Do not start the next step until the owner confirms deploy/test results.

Rules:
- Branch `chore/hardening` from `main`. No push / merge / tag unless asked.
- Server: read-only diagnostics over SSH are allowed (SSH command is given by the owner in-session;
  never write host/IP/key paths into the repo). No `sudo`, no edits on the host, no
  `make up/down/restart/backup`, no `docker compose up/down`, no cron edits — those go into the
  **Owner deploy** block for the owner to run.
- Never read or print `.env`, `/etc/eigenstack/*`, `backups/` contents.
- If a fact on the server contradicts this plan → stop and ask.
- Docs change with behavior (README, `docs/`, `.env.example`, `CHANGELOG.md` Unreleased).

### Steps
- [x] **1. Simplify (remove unused entities).**
  Delete `opencode.json`. Untrack `.vscode/settings.json` (`git rm --cached`), add `.vscode/` to `.gitignore`.
  Remove `setup-local` (Makefile target + `.PHONY`), the local Quick Start in README, mkcert mentions
  (README, `docs/dns.md`, `AGENTS.md` "mkcert locally"), `certs/` line in `.gitignore`.
  Compose: drop the commented `whoami` block; socket-proxy drop `SERVICES`/`TASKS` (Swarm-only);
  Traefik drop `DOCKER_API_VERSION=1.54` (auto-negotiation since v3.6.1).
  `.env.example`: one production block with placeholders (`yourdomain.de`, `admin@yourdomain.de`),
  no personal data. CI keeps working (its `make setup-local || true` is replaced in step 7).
  Owner deploy: `docker rm pensive_moore`; `git pull`; `make up` (Traefik/socket-proxy env changed).
  Check: dashboard + vault + n8n reachable.

- [x] **2. Vaultwarden: fix websocket, harden admin.**
  Remove the `vaultwarden-ws` router/service labels and `WEBSOCKET_ENABLED` (single port since 1.29).
  Document `ADMIN_TOKEN` as an argon2 hash: generate with `docker exec -it eigenstack-vaultwarden /vaultwarden hash`,
  store in `.env` **single-quoted** (`VAULTWARDEN_ADMIN_TOKEN='$argon2id$...'`) so compose does not
  interpolate `$`; note it in `.env.example` + README.
  Owner deploy: `git pull`; set the hashed token in `.env`; `make up`.
  Check: `curl -s -o /dev/null -w '%{http_code}' https://<vault-host>/notifications/hub` is no longer 502;
  `/admin` accepts the plain password; clients show live sync.

- [ ] **3. fail2ban: make bans effective; cover Vaultwarden.**
  Jail: `banaction = iptables-multiport` + `chain = DOCKER-USER` (Docker 29 uses iptables-nft;
  `DOCKER-USER` exists and is jumped from FORWARD — confirmed). Ports after DNAT are 80/443 (unchanged).
  New filter + jail `traefik-vaultwarden`: failed logins via Traefik JSON access log — confirm the
  exact pattern from real log lines first (expected: `RouterName":"vaultwarden@docker"`,
  `RequestPath":"/identity/connect/token"`, `DownstreamStatus":400`; JSON keys are alphabetical).
  The access log is readable over SSH without sudo — grep it, do not dump it.
  Update `docs/fail2ban.md`: why `DOCKER-USER`, live test procedure (second IP, expect timeout), unban command.
  Owner deploy: copy filter/jail files to `/etc/fail2ban/` (set real `logpath`), `sudo fail2ban-client reload`,
  `sudo fail2ban-regex <access.log> /etc/fail2ban/filter.d/traefik-vaultwarden.conf`,
  live test from a phone on dashboard **and** vault → must time out; `sudo iptables -S DOCKER-USER` shows `f2b-*`;
  `sudo fail2ban-client set <jail> unbanip <ip>`.

- [ ] **4. Backup: one safe script, one cron.**
  Add top-level `name: eigenstack` to compose (volume names `eigenstack_*` stop depending on the folder name).
  New `scripts/backup.sh` (`set -euo pipefail`), run as root:
  stop vaultwarden + n8n → `trap` on EXIT **always** starts them again → plain `tar` (no gzip — restic dedups)
  per volume → verify each archive (`tar tf` succeeds, non-empty) → retention 7 days → run
  `scripts/restic-offsite.sh` → healthchecks ping success only if the whole chain succeeded, `/fail` otherwise
  (move the ping out of `restic-offsite.sh` or make it skippable when called from backup.sh).
  Makefile `backup` → calls the script; old `*.tar.gz` cleanup still covered by retention. Update README
  (Backup section, cron line, restore notes for `.tar`).
  Owner deploy: remove user cron `0 3 * * * ... make backup` and root cron `30 3 * * * ... restic-offsite.sh`;
  add root cron `0 3 * * * /bin/bash /home/serg/eigenstack/scripts/backup.sh >> /home/serg/eigenstack/backups/backup.log 2>&1`;
  run once manually with `sudo`; check vault + n8n are up and healthchecks got the ping.

- [ ] **5. health-alert: make it actually run and catch failures.**
  Run from **root** cron (reads `alert.env`, writes `logs/`), every 10 min.
  Script: fail if `docker info` fails; compare expected services (`docker compose -f <root>/docker-compose.yml config --services`)
  with running/healthy containers (missing container = alert); memory via `MemAvailable`;
  healthchecks heartbeat on every run (`HEALTHCHECKS_URL` in `alert.env`: ping on OK, `/fail` on issues) —
  this is also the host dead-man switch; Telegram only on state change (state file under `/var/lib/eigenstack/`
  or `logs/`), plus a "resolved" message.
  Test: may copy the script to `/tmp` on the server and run it as `serg` (no Telegram/HC without `alert.env` — fine).
  Owner deploy: remove the user cron `0 */4 * * * ... health-alert.sh`; add root cron
  `*/10 * * * * /bin/bash /home/serg/eigenstack/scripts/health-alert.sh >> /home/serg/eigenstack/logs/alert.log 2>&1`;
  add `HEALTHCHECKS_URL` to `/etc/eigenstack/alert.env`; run once with `sudo`, confirm a Telegram test (e.g. stop n8n briefly).

- [ ] **6. Compose hygiene.**
  `x-logging` anchor (json-file, `max-size: 10m`, `max-file: "3"`) on all services.
  `mem_limit` — measure first (`docker stats --no-stream` over SSH), then set with headroom
  (rough: n8n 1g, vaultwarden 256m, traefik 256m, socket-proxy 64m).
  Healthchecks: Traefik `ping: {}` in `traefik.yml` + `traefik healthcheck --ping`; n8n `GET /healthz`
  (check which of wget/curl exists in the image); Vaultwarden has a built-in HEALTHCHECK.
  n8n `N8N_PROXY_HOPS=1`.
  Security headers: `traefik/dynamic/headers.yml` middleware (`stsSeconds: 31536000`, no preload,
  `contentTypeNosniff`, `referrerPolicy`) attached to the `websecure` entrypoint in `traefik.yml`.
  Pin images: vaultwarden `1.37.2`, socket-proxy to the currently running version (check over SSH).
  Owner deploy: `git pull`; `make up`; `docker restart eigenstack-traefik` (static config).
  Check: `docker ps` shows `healthy`; `curl -sI https://<vault-host>` has `strict-transport-security`.

- [ ] **7. CI: honest and cheap.**
  Remove "Pull latest images", "Start stack", Trivy. Keep `docker compose --env-file .env.example config --quiet`;
  add `shellcheck scripts/*.sh`. Optional: Dependabot for `docker-compose.yml` image tags.

- [ ] **8. External monitoring (owner, outside the repo).**
  healthchecks.io: `eigenstack-backup` (daily, grace 2 h) and `eigenstack-host` (period 10 min, grace 20 min),
  Telegram integration. UptimeRobot (or similar): HTTPS checks for vault (`/alive`) and n8n (`/healthz`).
  Repo: short README "Monitoring" update only.

- [ ] **9. Docs wrap-up.** README (Status, Working/Broken, Monitoring, Security Notes), `CHANGELOG.md`,
  this file: rewrite §Now, clear finished steps.

## Later (separate iteration)
- Beszel (hub + agent) for metrics history + Telegram alerts; agent must use socket-proxy via `DOCKER_HOST`, never the raw socket.

## Not now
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
- 2026-12-09: prefer fewer moving parts (simplify over add); lightweight monitoring (healthchecks + Telegram, later Beszel).
