# eigenstack — plan

## Now
MAINTENANCE. Stack: Traefik v3.8.3, socket-proxy `3.4` (digest-pinned), Vaultwarden 1.38.0, n8n 3.7.6.
All `healthy`; `make smoke` and `restore-test` green. Host jobs: `docs/host-setup.md` §7; monitoring: README "Monitoring".
CI installs, breaks, recovers and upgrades the real stack: `tests/stack.sh`. Report for the client: `make report`.
Host-specific details (provider, versions, resources) are kept outside the repo.

## Direction
Proof and tool of Eigenstack: a company of 1–20 people without its own admin (EU, GDPR) gets a small, tested base, can see that it works, and can
change whoever operates it. Between two ways take the one that is simpler and more reliable for that company.
- **Proof:** every claim is checked by a test that anyone can repeat (`make smoke`, `make restore-test`, CI), not only described.
- **Tool:** public chassis (MIT) + private per-client config (`.env`, `compose.override.yml`, client docs). No client data in this repo.
- The owner's VPS is staging: updates are tested there, others install a tagged release.
- Every session must stay usable for a single self-hoster too.

Order: release → n8n → services as add-ons → first client.

One numbered session = one conversation, in order unless the owner picks another. Procedure: the `/session` skill.

## Session 3 — release v2.0.0
Not before 2027-01-04 (a week on the owner's VPS since 2026-12-28). Why 2.0.0 and not 1.3.0: the upgrade needs steps by hand on the server and the
public dashboard address is gone. The upgrade from v1.2.0 with data and a workflow, and the way back, are
tested on the VM by the written steps (`docs/updating.md` §5) and in CI (`tests/stack.sh upgrade`).
1. VPS: `make smoke` and `sudo make host-audit` without ❌, the nightly backups of the week are there, `sudo make -s report` reads right,
   `docker compose logs n8n | grep 'cannot run on this instance'` prints nothing.
2. `CHANGELOG.md`: `[Unreleased]` → `[2.0.0] - <date>`. README "Status": `v2.0.0`. `docs/host-setup.md` §1: clone with `--branch v2.0.0`.
3. `git tag -a v2.0.0`, GitHub release. Text: the CHANGELOG section, its first two paragraphs are the summary.
Self-hosters and clients then install tags, not `main`, and `tests/stack.sh upgrade` starts from the new tag by itself.

## Session 4 — n8n ready for real use
- Task runner as an external container (n8n: internal mode is deprecated), same version as n8n, in a network with n8n only, `*hardening`, no
  secrets except the runner token (`make init` creates it). Dependabot must bump both images together.
- Delete old executions by default, 14 days, adjustable in `.env`; note it in `docs/compliance.md`.
- Test in `tests/stack.sh`: a workflow with a Code node runs in the runner and cannot read the environment of n8n.

## Session 5 — services as add-ons
One file per service (`services/vaultwarden.yml`, `services/n8n.yml`), chosen in `.env` through `COMPOSE_FILE`; `docker-compose.yml` keeps Traefik and
socket-proxy. Reason: someone who wants only a password manager should not run n8n. A service file brings its network and adds it to Traefik itself.
- Without a choice in `.env` everything runs as today: an existing server changes nothing at `git pull`.
- Backup, restore test, `recover` (it warns about `COMPOSE_*` in `.env` today), smoke, health alert, audit and Dependabot must follow the choice.
- README template and `.claude/rules/services.md` become a template file. No new service in this session (see "Not now").
Done when: `tests/stack.sh` passes with both services and with Vaultwarden alone.

## Session 6 — first client setup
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
