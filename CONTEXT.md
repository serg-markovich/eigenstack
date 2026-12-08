# eigenstack — context

## Now (2026-12-08)
MAINTENANCE. Deployed and stable on the VPS. Nightly backups: 03:00 `make backup` (Vaultwarden + n8n volumes),
03:30 restic → B2 (retention 7d/5w/6m); restic pings healthchecks.io; `health-alert.sh` every 4h → Telegram.

## Next
- [ ] Pin `latest` images (vaultwarden, socket-proxy) for reproducible deploys.
- [ ] Drop the deprecated Vaultwarden websocket setup (`WEBSOCKET_ENABLED` + port-3012 router; single-port since 1.29) — check the deployed version first.
- [ ] CI: make the Trivy scan fail the build (`--exit-code`).

## Not now
- New services without a concrete need.
- Changing the TLS/DNS scheme (see `docs/dns.md`).

## Open questions
- Does this n8n instance power `content-pipeline`? Neutral TODO: do not investigate until the owner raises it.

## Decisions
- Docker API only through socket-proxy with read-only access.
- Secrets live only in `.env` and host files under `/etc/eigenstack/`; the restic offsite backup includes `.env`.
