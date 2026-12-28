# Ownership and handover

The owner of the data owns all accounts. Whoever operates the server gets delegated access that can be taken back, so the operator can be
replaced at any time.

## Who holds what

| Account | In the name of | Operator gets |
|---|---|---|
| Domain and DNS | owner | delegated user, DNS only |
| VPS | owner | delegated user or project access |
| Offsite storage | owner | delegated user; the server holds an add-only key |
| Mailbox for `SMTP_*` | owner | the SMTP password only |
| healthchecks.io, Telegram bot | operator or owner | – |
| Vaultwarden organization | owner | a normal member account, if needed at all |

## Recovery kit

Contents: [disaster-recovery.md](disaster-recovery.md) §0. The owner keeps one copy that works without the operator: sealed on paper, or in a
password manager outside this server. Renew it whenever a key in it changes, and use it in the yearly drill: a kit nobody has tried is a guess.

## Another admin takes over

1. Owner: give the new admin access at the providers and the recovery kit.
2. New admin: own account and SSH key on the server ([host-setup.md](host-setup.md) §1–§2), then `sudo make host-audit`, `make smoke`.
3. `sudo make -s report` shows the owner the state of the server in plain German; keep it with the handover record.
4. `sudo make restore-test` proves that the backups can be read.
5. Remove the old admin: checklist "Someone leaves" in [users.md](users.md).
6. No access to the server at all? Treat it as lost: [disaster-recovery.md](disaster-recovery.md).

## Template: handover record

Keep it with the owner, never in this public repo.

```text
Date:                         Version (git describe):
Services and addresses:
Local changes (COMPOSE_FILE in .env, own compose files):
Accounts and who has access:
Data loss accepted (RPO):     Time to recover (RTO):
Last restore test:            Last recovery drill:
Recovery kit: where, last checked:
Alerts go to:                 Contact in an emergency:
Updates: who, how often:
```
