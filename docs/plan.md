# eigenstack — plan

## Now
MAINTENANCE. Stack: Traefik v3.8.3, socket-proxy `3.4` (digest-pinned), Vaultwarden 1.38.0, n8n 3.7.6.
All `healthy`; `make smoke` and `restore-test` green. Host jobs: `docs/host-setup.md` §7; monitoring: README "Monitoring".
Host-specific details (provider, versions, resources) are kept outside the repo.

## Direction
Open-source chassis (MIT) that a small business (1–20 people, EU/DSGVO) can run in production. The paid part is
operating it (setup, updates, recovery, support under its own contract), not the code.
- Public chassis + private per-client config (`.env`, `compose.override.yml`, client docs). No client data in this repo.
- The owner's VPS is staging: updates are tested there, clients get a tagged release.
- Every session must stay usable for a single self-hoster too.

One numbered session = one conversation, in order unless the owner picks another. Procedure: the `/session` skill.

## Session 1 — the real stack in CI
Today CI checks syntax and mocked scripts; whether the containers start and work together is only seen on the VM or the VPS.
1. One script that starts the real stack with a local test CA (Pebble), creates a user and data, runs `make smoke`, backup, `db`, loss,
   `recover`, and checks the data. Same script on the VM and in GitHub Actions.
2. CI runs it for changes to compose, scripts and Traefik, so a Dependabot image PR shows by itself whether the new version works.
Done when: a deliberately broken image tag and a broken network fail the PR check.

## Session 2 — n8n ready for real use
- Task runner as an external container (n8n: internal mode is deprecated), in its own network with n8n only.
- Delete old executions by default: the database stays small and personal data does not pile up (`docs/compliance.md`).
- Example workflow: backup and health status as a weekly report.

## Session 3 — release
Tag after a week on the owner's VPS: `CHANGELOG.md` [Unreleased] → version, `git tag`, GitHub release. Self-hosters and clients then
install tags, not `main`.

## Session 4 — services as add-ons
A service becomes a file of its own (`services/<name>.yml`, switched on in `.env`) instead of a block pasted into `docker-compose.yml`. Backup, smoke
test and audit already discover services by themselves. The first add-on is the owner's choice, by a concrete need.

## Session 5 — first client setup
- Layout: chassis as a checkout of a tag, everything of the client in `.env` and `docker-compose.override.yml`; the chassis is never forked.
- External uptime check per client; alerts go to operator and client.
- Fill in `docs/handover.md` and `docs/compliance.md` for a real case; have a lawyer check the GDPR part once.

## Later
- Offsite storage that refuses deletes — **trigger: before the first real passwords or client data; not needed for development.** The repo supports it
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
