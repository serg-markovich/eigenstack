# Decisions

Decisions of this repo with their reasons. Do not reverse one without asking the owner.

- Docker API only through socket-proxy with read-only access.
- Secrets live only in `.env` and host files under `/etc/eigenstack/`; the restic offsite backup includes `.env`.
- fail2ban uses `iptables-multiport`: Docker-published ports are banned in `DOCKER-USER` (they go through FORWARD,
  not INPUT), sshd in `INPUT`. iptables, not nftables, because Docker on the host manages iptables.
- Host jobs run from **root** cron (need `/etc/eigenstack/*` and root-owned `logs/`).
- Deploys stay manual (`git pull` + `make update` over SSH); no push-triggered auto-deploy (reasons: `docs/host-setup.md` §10).
- n8n majors are done by hand, not by Dependabot (`.github/dependabot.yml` ignore); see `docs/updating.md`.
- Failover is manual: alerts detect, a human runs one restore command. Auto-failover on a false "server dead" leaves
  two instances accepting writes — worse than downtime.
- Mail only through an SMTP relay (an existing mailbox or a transactional service); never run a mail server.
- 2026-12-28: Traefik dashboard only on the loopback, reached through an SSH tunnel. Instead of a VPN: WireGuard needs a kernel module that
  OpenVZ hosts lack, Tailscale adds a third party, and SSH with keys is needed anyway.
- 2026-12-28: One Docker network per service, shared only with Traefik. Instead of one common network, where a compromised service
  reaches all others. Costs three lines per new service.
- 2026-12-28: Hourly SQLite online copies through restic. Instead of Litestream: one more container per database and its own restore path,
  for a gain (seconds instead of an hour) that this size does not need. n8n stays on SQLite for the same reason.
- 2026-12-28: `RESTIC_APPEND_ONLY` is a switch, off by default, because storage that allows deletes needs pruning from the server.
- 2026-12-28: `make report` reads the logs of the cron jobs. Instead of asking the restic repository, because the report must send nothing and
  not touch the storage key. Backups started by hand are therefore not in it.
- 2026-12-28: n8n Code nodes run in an external runner; without a token n8n falls back to its internal mode. Instead of always external, where n8n
  does not start at all without the token (an old `.env`, a restore test with an old backup). The missing token shows up as an unhealthy runner.
- 2026-12-28: One compose file per service, chosen with `COMPOSE_FILE`; `docker-compose.yml` includes them all as the default. Instead of Compose
  profiles, where an existing server without a choice would start no services after `git pull`. The files are in the main folder and are called
  `compose.<name>.yml`, instead of `services/<name>.yml`: Dependabot reads only files with "compose" in the name.
- 2026-12-31: A server is a checkout of a release tag; everything of its own is in `.env` and in own compose files next to it, never in this repo.
  Instead of a fork or a private branch, where every update is a merge. The price: CI and Dependabot do not see own services, their owner tests and
  updates them (README "Adding & removing services").
- 2026-12-28: PostgreSQL is copied hourly with `pg_dump` inside its container. Instead of WAL archiving (minutes instead of an hour, but its own
  storage, restore path and settings in every database) and instead of a file copy, which is not consistent while the server runs.
- 2026-12-28: The backup holds all compose files of the main folder and `recover` adds only the missing ones. Instead of asking git which files are
  one's own: a file committed only on the server would then be lost, and an install without git could not tell.
- 2026-12-28: The daily backup copies a running PostgreSQL with `pg_basebackup` into the same archive as before; if that is not possible, it stops the
  server. Instead of `pg_dump`, which would need another way to restore: today recovery and restore test unpack one kind of archive. Services with
  files are still stopped, because their files must not change while they are archived.
- 2026-12-28: `make release` replaces the container and goes back by itself; a few seconds without an answer are accepted. Instead of two versions side
  by side, which needs a second set of containers and database migrations that suit both at once.
- Script tests are plain bash with mocks on `PATH`, run only in an isolated throw-away container (`make test`),
  so a forgotten mock can never reach the live stack or host.
