# GDPR notes and templates

What this stack does technically, as raw material for your own documents. **Not legal advice**: have the final documents checked.
Anything in `<…>` is yours to fill in.

## Where personal data is

| Data | Place | Deleted |
|---|---|---|
| IP addresses, requested paths | Traefik access log, `logs/traefik/` | after 14 days (logrotate) |
| Container logs | Docker, on the server | by size: 3 × 10 MB per container |
| Names, mail addresses, password vaults | Vaultwarden volume | when the account is deleted; vault contents are encrypted by the client |
| Execution history of n8n, with the data the workflows processed | n8n volume | 14 days after the run (`EXECUTIONS_DATA_MAX_AGE` in `.env`, in hours); at the latest beyond 10,000 runs. Runs with a tag or rating stay |
| What workflows store elsewhere, n8n accounts and credentials | n8n volume, other services | `<name the workflows and when you delete>` |
| All of the volumes and `.env` | `backups/` on the server | after 7 days |
| Same, encrypted with restic | offsite storage | up to 6 months, or your prune window with append-only storage |

Deleted data stays in the backups until they expire. State that in the records and in answers to deletion requests. After a recovery, repeat the
deletions made since the backup.

## Technical and organisational measures (TOM), draft

| Goal | Measure |
|---|---|
| Access to the server | SSH keys only, no root login, fail2ban, firewall; admin list checked with `make host-audit` |
| Access to applications | own account per person, closed sign-up, two-step login `<required / recommended>`, login attempts limited |
| Separation | one container and one network per service, no Linux capabilities beyond the listed ones; code from n8n workflows in a container of its own |
| Transport | HTTPS only, TLS 1.2 or newer, HSTS |
| Encryption at rest | offsite backups (restic), vault contents (client side). The disk of the VPS: `<ask the provider>` |
| Availability | hourly database copies, daily backup, monthly automatic restore test, alerts |
| Recovery | documented procedure, drill `<date of the last one>` |
| Updates | host: daily security updates; images: pinned, updated `<interval>` |
| Traceability | access log 14 days; changes to the setup in git |
| People | joining and leaving checklists in [users.md](users.md) |

## Processors (Art. 28), checklist

A data processing agreement is needed with everyone who can reach personal data for you:

- [ ] VPS provider: `<name, country, date>`
- [ ] Offsite storage: `<name, region, date>`
- [ ] Mail service, if `SMTP_*` is set: `<name, date>`
- [ ] Operator of this server, if external: `<name, date>`
- [ ] Every cloud service that n8n workflows send data to: `<list>`

Not processors as set up here, but check what they see: Let's Encrypt (host names, public in certificate logs), healthchecks.io and Telegram (server
name and error texts, no user data).

## Also needed, not covered here

Record of processing activities, privacy notice for the people concerned, procedure for data breaches (72 hours), and in Germany the works
council if there is one.
