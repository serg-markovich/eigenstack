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

## Session 1 — data safety with a real provider (needs the owner)
Done in the repo: append-only mode, hourly database copies, `make recover`, test VM, recovery guide, drills with fake data.
Done when: a drill with the real storage and the real recovery kit passed, and a delete attempt with the server's key failed.
1. Owner: order the storage. Recommendation: Hetzner Storage Box, `docs/offsite-storage.md`; check its section "Not verified".
2. Server: new repository, `RESTIC_APPEND_ONLY=1`; keep the old repository until the first restore from the new one passed.
3. Laptop: key for pruning, weekly `restic copy` and prune.
4. Owner: recovery kit outside the server (`docs/disaster-recovery.md` §0), in two places.
5. Drill on the VM with the real kit; write the real duration into the guide.

## Session 2 — release
Tag the current state after it ran on the owner's VPS for a week: `CHANGELOG.md` [Unreleased] → version, `git tag`, GitHub release. Clients and
self-hosters then install tags, not `main`.

## Session 3 — first client setup
- Layout: chassis as a checkout of a tag, everything of the client in `.env` and `docker-compose.override.yml`; the chassis is never forked.
- External uptime check per client; alerts go to operator and client.
- Fill in `docs/handover.md` and `docs/compliance.md` for a real case; have a lawyer check the GDPR part once.

## Next
- n8n, once it is used: run the task runner as an external container (internal mode is deprecated).

## Later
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
