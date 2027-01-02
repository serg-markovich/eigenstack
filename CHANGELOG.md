# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]

### Changed
- Docs: what belongs to the base and what to a service of your own, and a short way to add one without a change to files of this repo:
  [README](README.md#adding--removing-services). What `make release` cannot undo for an app that you did not write:
  [docs/own-product.md §3](docs/own-product.md#3-release-a-new-version).
- `docs/service-template.yml`: new services start with a read-only root filesystem.
- `health-alert.sh` reports when the last hourly database copy is older than 3 hours. Nothing to set up.
- `make backup`, `make restore-test` and `make recover` wait up to 30 minutes for a backup that is already running instead of failing at once.

### Fixed
- An offsite upload that hangs no longer blocks all later backups: `restic` is stopped after 25 minutes (hourly copy) or 6 hours (daily backup,
  restore test), and the run counts as failed.
- The daily backup removes stale locks from the restic repository, which a killed `restic` leaves behind and which made the cleanup of old snapshots fail.

## [2.1.0] - 2026-12-28
Run only the services you need, and a product of your own next to them: PostgreSQL is backed up and tested, and a new version that does not work goes
back by itself. The upgrade from v2.0.0 is the normal one; steps and the way back: [release notes](https://github.com/serg-markovich/eigenstack/releases/tag/v2.1.0).

### Added
- Choose the services: `COMPOSE_FILE` in `.env` runs, for example, only the password manager. Without it everything runs as before, and an update
  recreates no container because of this change: [README](README.md#choosing-services).
- n8n Code nodes run in their own container `n8n-runner`, without access to the credentials, the database and the environment of n8n. Python works
  in Code nodes again (native Python, no imports). It may use up to 512 MB of RAM. `make update` adds the new secret `N8N_RUNNERS_AUTH_TOKEN` to
  `.env`; start the stack with `make`, not with `docker compose up -d`: [docs/updating.md §5](docs/updating.md#5-the-n8n-runner).
- PostgreSQL in a service of your own: hourly copy with `pg_dump`, `make recover` loads it on top of the daily archive, and `make restore-test` reads
  every table. It needs no setting: [README](README.md#backup).
- Compose files of your own are in the backup, `make recover` brings them back and `make report` names them. Until the first `sudo make backup` after
  the update, the restore test warns that the snapshot has none.
- `EXECUTIONS_DATA_MAX_AGE` in `.env`: hours until finished n8n executions are deleted (default 336 = 14 days, as before).
- A product of your own: template for API, worker, PostgreSQL and Redis, and `make release NAME=… VERSION=…`, which checks the new version and goes back
  by itself if it does not work: [docs/own-product.md](docs/own-product.md).
- `make smoke` asks for the path in the label `eigenstack.smoke-path` instead of `/`, for an API that answers 404 there.

### Changed
- The daily backup no longer stops PostgreSQL.
- `make smoke` warns about a service without a healthcheck instead of failing, and counts 5xx answers only within `SINCE` (default 30 minutes).
- One compose file per service: `compose.core.yml`, `compose.vaultwarden.yml`, `compose.n8n.yml`. `docker-compose.yml` lists the default set.
  New services start from `docs/service-template.yml`.
- `make up`, `make down`, `make restart` and `make update` also remove containers of the stack that are no longer in the compose files. Volumes stay.

### Fixed
- `make restore-test` also starts what the services with data depend on, for example Redis. Without it such a service never became healthy.
- `make report` counts a running service without a healthcheck as running.
- `make report` says that the databases could be read only if the restore test did read them (SQLite and PostgreSQL).
- `health-alert.sh` checks the certificates of the services that run, not every `*_HOST` in `.env`: `SMTP_HOST` caused a false alert if the mail
  server does not answer on port 443.

## [2.0.0] - 2026-12-28
The base is now installed, backed up, destroyed, recovered and upgraded with real containers in CI for every change to the stack. New for the
owner of a server: a report in plain German. New for whoever operates it: one command each for install, checks and recovery.

**Upgrading needs steps by hand on the server:** [release notes](https://github.com/serg-markovich/eigenstack/releases/tag/v2.0.0), about 30 minutes, with a tested way back to v1.2.0.
**If you use n8n workflows, start with step 0 there:** workflows with nodes that n8n 3 dropped (Cron, Function and others) stop without a message in
the editor, and Python in Code nodes does not run. A new install follows the README.

### Changed
- The Traefik dashboard is no longer public. It listens on `127.0.0.1:8081` and is reached through an SSH tunnel; `TRAEFIK_DASHBOARD_HOST` is gone.
- One network per service instead of `eigen-web`: a compromised service cannot reach the others. All containers drop their Linux capabilities and
  get a process limit; Traefik, socket-proxy and Vaultwarden run with a read-only root filesystem.
- Vaultwarden `/admin` is off unless `make vault-admin-on` opens it for inviting users.
- Images: Traefik 3.6.1 → 3.8.3, Vaultwarden 1.37.2 → 1.38.0 (security fixes; clients from 2026.12 need it), n8n 1.123.102 → 3.7.6, socket-proxy
  v0.5.0 → 3.4 pinned by digest. n8n 3 blocks `$env` in Code nodes and switches Execute Command off.
- fail2ban: jail `traefik-n8n` (failed n8n logins) replaces `traefik-dashboard`; new `sshd` jail with iptables, because the stock nftables action
  fails on some hosts.
- Backup archives are named after the volume. `backup.sh` finds the volumes itself (opt out with the label `eigenstack.backup=false`).
- Restarts are shorter: healthchecks run every 2 s after a start. Traefik used to wait up to 60 s for the first one, also in every nightly backup.
- `make update` deletes images that no container uses.
- Docs hold the current state only: new host baseline `docs/host-setup.md`, `docs/disaster-recovery.md`, `docs/updating.md`, `docs/users.md`,
  `docs/handover.md`, `docs/compliance.md` (GDPR notes). MIT license, `SECURITY.md`.

### Added
- `make report`: a short German report for the owner along the STABIL questions; what the server cannot know is „nicht geprüft".
- `make init DOMAIN=…` writes `.env` with random secrets.
- `make recover`: fills a fresh server (`.env` and volumes) from an offsite snapshot. It checks everything before it writes and refuses if data exists.
- `make restore-test` (monthly): the latest snapshot in isolated throw-away containers, with health and SQLite checks.
- `make db-backup` (hourly): online copies of the databases. Data loss is now up to 1 hour instead of 24 for everything in them.
- `make smoke` after every update, `sudo make host-audit` for the host, both read-only. `host-audit` also finds a server that no longer looks for
  security updates because `apt-daily.timer` is off, as in some provider images.
- `RESTIC_APPEND_ONLY=1`: the server only adds snapshots. `RESTIC_OPTION`: one `-o` value for every restic call.
- Optional mail for Vaultwarden and n8n through one SMTP mailbox (`SMTP_*`).
- Tests: `tests/stack.sh` runs the real stack with a local certificate authority (CI and test VM), `make test` the scripts with mocks, `make lint`
  a pinned shellcheck; `tests/vm.sh` is a throw-away VM for drills.

### Fixed
- `health-alert.sh` checks the services again when a backup hangs for 30 minutes; it used to stay silent as long as the backup hung.
- `make offsite` reports a failed upload to healthchecks and does not prune after it.
- Install on a clean Ubuntu 24.04: missing packages and log folders kept fail2ban and the cron jobs from starting.

### Removed
- `make add-service` / `make remove-service`: the README has a template to paste instead.
- `ACME_EMAIL`: Traefik never used it.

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
