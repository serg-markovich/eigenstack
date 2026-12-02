# PLAN — eigenstack

## Goal

Self-hosted personal cloud on a VPS: Traefik v3 + docker-socket-proxy + Vaultwarden + n8n, protected by fail2ban, with restic+B2 backups. A single `.env` configures everything.

## Status

MAINTENANCE — deployed and stable on the VPS; only hardening tasks remain (per the README).

## Next steps

- [ ] TODO: extract concrete hardening tasks from `CONTEXT.md` / the README roadmap.
- [ ] Periodically check `make status` and `bash scripts/health-alert.sh`.

## Not now

- Adding new services without need (`make add-service` — when actually required).
- Changing the TLS/DNS scheme without a reason (see `docs/dns.md`).

## Open questions

- Is this n8n instance used for `../site_content_pipeline` (the editorial chain)?

## Links

- [AGENTS.md](../AGENTS.md) (make command table), [CONTEXT.md](../CONTEXT.md), [README.md](../README.md)
- `docs/dns.md`, `docs/fail2ban.md`; `../_hub/context/infrastructure.md` — service map.
