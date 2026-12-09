# Security policy

## Reporting a vulnerability

Please **do not open a public issue** for security problems.
Use GitHub's private reporting: the repository's **Security** tab → **Report a vulnerability**.
Include what you found, how to reproduce it, and which file or service is affected.

You can expect an acknowledgement within a few days. This is a small personal infrastructure project
maintained on a best-effort basis; fixes for confirmed issues are prioritised over everything else.

## Scope

In scope: the Compose stack, Traefik/fail2ban/logrotate configs, and the scripts in this repository.
Out of scope: vulnerabilities in upstream images (Traefik, Vaultwarden, n8n, docker-socket-proxy) — report those upstream.

## What this repository never contains

Secrets (`.env`, `/etc/eigenstack/*`, ACME certificates, backups). If you find one committed, please report it.
The security model of the stack is described in [README.md](README.md#security-notes) and [docs/host-setup.md](docs/host-setup.md).
