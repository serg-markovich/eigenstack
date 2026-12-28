# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]
**Upgrade of an existing server:** follow `docs/updating.md` §5.
- **Changed:** the Traefik dashboard is no longer public. It listens on `127.0.0.1:8081`, reached through an SSH tunnel; `TRAEFIK_DASHBOARD_HOST` is gone. The fail2ban jail `traefik-dashboard` is replaced by `traefik-n8n` (failed n8n logins).
- **Changed:** `eigen-web` is replaced by one network per service. All containers drop their Linux capabilities and get a process limit; Traefik, socket-proxy and Vaultwarden run with a read-only root filesystem.
- New hourly job `backup.sh db`: online copies of all SQLite databases, used by `make recover`. Data loss is now up to 1 hour instead of 24 for everything in the databases.
- New `RESTIC_APPEND_ONLY=1`: the server only adds snapshots. `host-audit` warns when it is not set.
- New `make init DOMAIN=…` writes `.env` with random secrets; `make vault-admin-on` / `vault-admin-off` open the Vaultwarden admin page only while inviting users.
- Optional mail for Vaultwarden and n8n through one SMTP mailbox (`SMTP_*`).
- Restarts are shorter: healthchecks run every 2 s after a start. Traefik does not route to a container before its first check, which took up to 60 s, also in every nightly backup.
- New guides: users, handover, GDPR notes.
- New `make report`: a short German report for the owner of the server along the STABIL questions; what the server cannot know is „nicht geprüft".
- `host-audit` fails when `apt-daily.timer` is off. Some provider images switch it off: then no security update is ever found, and "no pending updates" was wrong.
- New `tests/stack.sh`, also in CI: the real containers with a local certificate authority, from `make init` through backup, loss and recovery, and the upgrade from the last release.
- `make init` could fail at random after asking `htpasswd` for the dashboard password (a closed pipe under `pipefail`); it then wrote nothing.
- Install fixes found on a clean Ubuntu 24.04: `docs/host-setup.md` §1 installs `make`, `restic` and `htpasswd`, and creates the log folders. Without them fail2ban did not start at all (including the `sshd` jail) and the cron jobs could not run before the first manual backup.
- Quick Start covers the first n8n and Vaultwarden user; `.env` is created with mode 600; new section "Limitations".
- `make smoke` waits for a certificate or a page that is not there yet: it used to fail right after the first `make up` or an n8n restart.
- `ACME_EMAIL` removed: Traefik ignores environment variables when it has a config file, so the address was never used. The line in an existing `.env` can go.
- New `docs/disaster-recovery.md`; `tests/vm.sh` + `docs/test-vm.md`: a local throw-away VM for install and recovery drills.
- New `make recover` (`backup.sh recover [snapshot-id]`): fills a fresh install (`.env` + volumes) from an offsite snapshot, also from another host or repo path. Refuses if `.env`, running containers or volume data exist; archives and the paths in the snapshot are checked first, `.env` is written last.
- `health-alert.sh` checks the services again when a backup has been running for 30 minutes: a stuck `backup.sh` used to switch these checks off for as long as it hung. The script now has tests.
- Optional `RESTIC_OPTION` in `restic.env`: one `-o` value for every restic call.
- `make offsite` now pings healthchecks `/fail` when the upload fails (the `ERR` trap never fired inside `restic_push`) and skips `restic forget --prune` after a failed upload.
- CI: `actions/checkout` pinned by commit SHA.
- Removed `make add-service` / `make remove-service`: the generated block had no `mem_limit`/`healthcheck` (so `make smoke` always failed it) and line-based YAML edits were fragile. README has a copy-paste service template instead, with how to pick the healthcheck and memory limit.
- Script tests in `tests/` (`make test`, also in CI): `backup.sh` (stop/archive/restart order, services restarted and `/fail` on any failure, volume discovery and opt-out, retention, restore-test isolation/cleanup/SQLite check), `smoke.sh` (every ❌/⚠️ path) and `host-audit.sh` (every section). Run in a throw-away container: no network, no Docker socket, repo read-only.
- shellcheck pinned to `v0.12.0` (by digest) for CI and local use: `make lint`.
- `host-audit`: `cmd | grep -q` under `pipefail` could report a false result when the command got SIGPIPE (e.g. a `logrotate -d` error or a user cron job counted as clean); now uses here-strings.
- `make restore-test` first removes leftovers of a run that died without cleanup (`eigenrt-*` containers/volumes, `restore-test/run-*`).
- n8n `1.123.102 → 3.6.0` as a fresh install (instance was unused; old volume kept only in the backup). 3.x defaults: task runners, `$env` blocked in Code, Execute Command disabled, CSP enforced.
- Images: traefik `v3.6.1 → v3.8.0`, vaultwarden `1.37.2 → 1.37.5` (deployed 2026-12-09, `make smoke` green).
- Images: traefik `v3.8.0 → v3.8.3`, vaultwarden `1.37.5 → 1.38.0` (security fixes; clients 2026.12+ need it, accounts created with 1.38 need clients 2026.10.1+), n8n `3.6.0 → 3.7.6`.
- New `make smoke` (`scripts/smoke.sh`): read-only post-update check — running image = compose tag, healthy, 0 restarts, log errors, HTTPS/cert/redirect per host, Traefik 5xx, fail2ban log format. `docs/updating.md` uses it instead of manual `curl`/log reading.
- socket-proxy pinned to `3.4@sha256:…` (upstream deprecated versioned tags after `v0.5.0`; `3.4` is a weekly rebuild on haproxy 3.4). Same env API; ACLs re-tested (allowed: version/containers/networks/events; denied: images/volumes/info/POST).
- Dependabot ignores n8n major versions; majors follow their own plan (`docs/updating.md`).
- `backup.sh` logs a warning when a healthchecks URL is unset (success pings); `host-audit` checks that `restic.env`/`alert.env` set the expected variable names (names only, values never read).
- `host-audit` fails on stray `*.env` files in the repo directory and on a `.env` that is not mode 600; `.gitignore` now covers `*.env`.
- Added `LICENSE` (MIT), `SECURITY.md` (private vulnerability reporting) and `docs/updating.md` (Dependabot PR handling, update, rollback).
- New `make host-audit` (`scripts/host-audit.sh`, run with `sudo`): read-only check of every "Check:" in `docs/host-setup.md` (sshd, UFW, published ports, unattended-upgrades, fail2ban jails/actions, `/etc/eigenstack` perms, root cron, logrotate); ✅/❌/⚠️ per item, exit 1 on any ❌. Also lists login accounts with SSH key fingerprints, warns about non-sudo accounts / docker-group members, pending reboot, upgradable packages, and unexpected public listening ports.
- `backup.sh` discovers named volumes + owning services from `docker compose config` (opt-out label `eigenstack.backup=false`); archives are named `<volume>-<ts>.tar`. `add-service`/`remove-service` no longer touch backups.
- `restic-offsite.sh` and `restic-restore.sh` merged into `backup.sh` subcommands (`run | offsite | restore | test`); `make backup/offsite/restore` unchanged.
- New `make restore-test` (`backup.sh test`): latest snapshot → isolated throw-away containers → health + SQLite `integrity_check` → teardown → ping `HEALTHCHECKS_RESTORE_URL`; monthly root cron in `docs/host-setup.md` §7.
- No personal paths/users in the repo: host templates use `/path/to/eigenstack` + `YOUR_USER`; `docs/host-setup.md` fills them from `$PWD`/`$(id -un)`; cron install is copy-paste and idempotent.
- `docs/host-setup.md`: host baseline (SSH, UFW + Docker caveat, unattended-upgrades, fail2ban, secrets, root cron, logrotate) with checks and the reference VPS state.
- `fail2ban/jail.d/sshd.conf`: stock `[sshd]` jail uses iptables instead of the nftables action that fails on some hosts.
- README rewritten for the public repo: "What you get" (with how each item was verified), architecture diagram, design principles, host baseline.
- `make update` now runs `docker image prune -af` (old image versions were never removed).
- logrotate template renamed to `scripts/logrotate-eigenstack.conf`; also rotates `logs/alert.log` and `backups/backup.log`.

## [1.2.0] - 2026-12-09
Hardening release after a full audit; deployed and verified on the VPS.

### Upgrade notes (host)
- Cron moves to **root**: one `scripts/backup.sh` job (03:00) replaces `make backup` + `restic-offsite.sh`;
  `health-alert.sh` runs every 10 min. Remove the old user/root jobs (see README).
- Copy both fail2ban jails/filters to `/etc/fail2ban/` and restart fail2ban (docs/fail2ban.md).
- `HEALTHCHECKS_URL` in `/etc/eigenstack/alert.env` = a separate healthchecks.io check (host heartbeat).
- `VAULTWARDEN_ADMIN_TOKEN` should be an argon2 hash, single-quoted in `.env`.

### Fixed
- fail2ban banned nothing: the stock nftables action failed and would sit on `INPUT` anyway; jails now ban via
  `iptables-multiport` in `DOCKER-USER` (Docker-published ports go through `FORWARD`).
- Vaultwarden live sync (`/notifications/hub` → 502): removed the dead port-3012 router and `WEBSOCKET_ENABLED`.
- `health-alert.sh` never ran (user cron could not write root-owned `logs/` nor read `alert.env`).
- `make backup` could leave vaultwarden/n8n stopped on failure and silently ignore a failed archive.

### Added
- `scripts/backup.sh`: EXIT trap always restarts services, verifies archives, plain tar (restic dedup),
  offsite upload, one healthchecks ping for the whole chain (`/fail` otherwise).
- `health-alert.sh` rewrite: Docker daemon + every compose service (missing / not running / unhealthy),
  `MemAvailable`-based memory, heartbeat to healthchecks.io on every run, Telegram only on state change + "resolved",
  Telegram error descriptions in the log.
- fail2ban jail `traefik-vaultwarden` (failed logins on `/identity/connect/token`).
- Compose: shared log rotation (10m × 3), `mem_limit` per service, healthchecks (traefik `ping`, socket-proxy, n8n),
  `N8N_PROXY_HOPS=1`, `name: eigenstack`; Traefik security headers (HSTS, nosniff, referrer policy).
- n8n service (pinned `1.123.102`); offsite backup via restic → offsite storage (incl. `.env`), `make offsite` / `make restore`.
- `make add-service` / `make remove-service`; Dependabot for image tags and GitHub Actions.
- `docs/`: fail2ban guide (DOCKER-USER, lazy chains, live test) and DNS/TLS guide; `AGENTS.md` + `CONTEXT.md`.

### Changed
- Images pinned: vaultwarden `1.37.2`, socket-proxy `v0.5.0` (no more `latest`).
- CI: `compose config` with placeholder env + `shellcheck` (dropped the no-op stack start and filesystem Trivy scan).
- `.env.example`: single production template with placeholders.

### Removed
- Local-dev setup (`make setup-local`, mkcert), `opencode.json`, tracked `.vscode/`, commented `whoami` block,
  Swarm-only socket-proxy flags, `DOCKER_API_VERSION`.

## [1.1.0] - 2026-09-02
- Switched Traefik ACME from Let's Encrypt staging to production CA.
- Wired Traefik Docker provider through `socket-proxy` instead of direct `/var/run/docker.sock` access.
- Fixed automatic TLS certificate issuance for production subdomains.
- Removed invalid `defaultCertificate` pointing at `acme.json`.
- Explicitly bound Docker routers to the `le` certificate resolver.
- Passed ACME email via `TRAEFIK_CERTIFICATESRESOLVERS_LE_ACME_EMAIL` environment variable.
- Added production environment template (`.env.prod`).
- Secured Traefik dashboard with bcrypt hash.
- Disabled optional `whoami` service for production mode.
- Added GitHub Actions CI workflow with linting, container startup and Trivy security scan.
- Added `Self-Maintenance` section to `claude.md`.
- Updated `.gitignore` to exclude `traefik/certs/`.
- Stopped tracking generated `traefik/certs/acme.json` in Git.
- Updated README with production quick-start, backup and fail2ban instructions.
- Added automatic backup rotation (keeps 7 days).
- Added Traefik access logs and fail2ban configuration for dashboard brute-force protection.
- Enabled `accessLog.addInternals` so dashboard 401 events are visible to fail2ban.
- Set `backend = auto` in the fail2ban jail for file-based access log monitoring.
- Added logrotate template for the Traefik access log.
- Deployed and verified the stack on a VPS.

## [1.0.0] - 2026-04-21
- First stable release with production-ready configuration and CI.
