# eigenstack — plan

## Now
MAINTENANCE. Stack: Traefik v3.8.3, socket-proxy `3.4` (digest-pinned), Vaultwarden 1.38.0, n8n 3.7.6 with its runner.
One compose file per service, chosen with `COMPOSE_FILE` in `.env` (default: all): README "Choosing services".
All `healthy`; `make smoke` and `restore-test` green. Host jobs: `docs/host-setup.md` §7; monitoring: README "Monitoring".
CI installs, breaks, recovers and upgrades the real stack, also with an example product on PostgreSQL: `tests/stack.sh`. Report in plain German: `make report`.
Host-specific details (provider, versions, resources) are kept outside the repo.

## Direction
A small, tested base for one server that anyone can run, check and take over. Between two ways take the one that is simpler and more reliable.
- **Every claim is checked by a test that anyone can repeat** (`make smoke`, `make restore-test`, CI), not only described.
- **A public base, never forked:** a server is a checkout of a release tag; everything of its own is in `.env` and in own compose files.
- The author's VPS is staging: updates are tested there, others install a tagged release.
- This repo holds only the technology and stays usable for a single self-hoster.

One numbered session = one conversation, in order unless the owner picks another. Procedure: the `/session` skill.

## Session 7 — running a product of one's own
- Template for API, worker, PostgreSQL and Redis, starting from `tests/stack-product/compose.app.yml`, which runs in CI. PostgreSQL does not start with the hardening of `docs/service-template.yml`: it needs
  `user: "70:70"` (alpine image) and a tmpfs for `/run/postgresql`. The database gets an internal network without Traefik.
- `make smoke` is red for a healthy product: a worker without a healthcheck, an API that answers 404 on `/`. A label for the path to check.
- Release of a new version: one command that changes the tag, checks the result and can go back. Changing the tag by hand works, 2–3 s of 404.
- Daily backup stops the database: the API answered 500, then 404, for 13 s with an almost empty database, longer with real data. Decide whether
  `pg_dump` can replace the stop for PostgreSQL.

## Later
- Offsite storage that refuses deletes — **trigger: before the first real passwords or data of others; not needed for development.** The repo supports it
  (`RESTIC_APPEND_ONLY=1`). Then: order it (recommendation and open checks: `docs/offsite-storage.md`), new repository, prune key and weekly
  `restic copy` on the laptop, recovery kit in two places, drill on the VM with the real kit.
- SSO (Authelia) — **trigger: first service without its own auth.** Today it would cover nothing
  (Vaultwarden clients and n8n webhooks must bypass it; n8n has its own users; the dashboard is not public).
- Beszel for metrics history; agent via socket-proxy `DOCKER_HOST`, never the raw socket.

## Not now
- Purging packages preinstalled by the provider image: inactive, not exposed; `host-audit` guards the listeners.
- New services without a concrete need.
- Changing the TLS/DNS scheme (see `docs/dns.md`).
- Prometheus/Grafana/Loki — overkill for this size.
- Trivy in CI (a YAML-only repo gives it nothing to scan).
- `${VAR:?}` required-variable syntax (adds friction to `make verify` without `.env`).
