# eigenstack — plan

## Now
MAINTENANCE, `v2.1.0`. Stack: Traefik v3.8.3, socket-proxy `3.4` (digest-pinned), Vaultwarden 1.38.0, n8n 3.7.6 with its runner.
One compose file per service, chosen with `COMPOSE_FILE` in `.env` (default: all): README "Choosing services".
All `healthy`; `make smoke` and `restore-test` green. Host jobs: `docs/host-setup.md` §7; monitoring: README "Monitoring".
A product of your own: template, releases and backup in `docs/own-product.md`.
CI installs, breaks, recovers and upgrades the real stack, also with an example product on PostgreSQL: `tests/stack.sh`. Report in plain German: `make report`.
Host-specific details (provider, versions, resources) are kept outside the repo.

## Direction
A small, tested base for one server that anyone can run, check and take over. Between two ways take the one that is simpler and more reliable.
- **Every claim is checked by a test that anyone can repeat** (`make smoke`, `make restore-test`, CI), not only described.
- The author's VPS is staging: updates are tested there, others install a tagged release.
- This repo holds only the technology and stays usable for a single self-hoster.

## Next
### Session 7: test a service of your own before it goes on a server
`tests/stack.sh app <compose file> <old version> <new version>`: a mode for any app with a `compose.<name>.yml`, in the test VM or in CI.
1. Install → smoke → sample data → backup → restore test → new version → back to the old one → removal → a list of what is left (volume, network,
   image, lines in `.env`) → install again, is the data back? A step that the app does not survive is a result, not a failure of the test.
2. Sample data: a small script per app with `add` and `check`, like `tests/stack-client.py`. Without it the mode says that updates were tested on an empty database.
3. The result is a table with versions, date, times and memory. CI runs the mode with the example product, no list of apps in this repo.

Done when the example product and one real app went through, and README names the command.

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
