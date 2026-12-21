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
- Mail only through an SMTP relay (client's mailbox or a transactional service); never run a mail server.
- Script tests are plain bash with mocks on `PATH`, run only in an isolated throw-away container (`make test`),
  so a forgotten mock can never reach the live stack or host.
