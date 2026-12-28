# Users: joining, leaving, mail

## Mail (optional)

Set `SMTP_*` in `.env` (see `.env.example`), then `make up`. One mailbox serves Vaultwarden (invitations) and n8n (password reset,
invitations). STARTTLS on port 587. Use an existing mailbox or a transactional service in the EU; never run a mail server here.
Check: "Forgot password" on the n8n login page must deliver a mail.

## Someone joins

1. **Vaultwarden:** `make vault-admin-on` → open the printed address → *Users* → invite → `make vault-admin-off`. The person creates the
   account with exactly that address (without mail: send them the link to the vault). Then invite them to the organization in the web
   vault and give access to collections, not to single passwords.
2. **n8n:** *Settings → Users → Invite*. Without mail n8n shows a link to pass on.
3. Both: switch on two-step login on the first day.

Require it in Vaultwarden: *Admin Console → Settings → Policies → Require two-step login*. Members without it are removed from the
organization when the policy is switched on, so announce it first.

**Forgotten master password:** nobody can reset it for a personal vault. Set up *Emergency access* (Settings) with a second trusted person
for every account that matters, and print the two-step recovery code.

## Someone leaves

- [ ] Vaultwarden: remove from the organization, then delete or disable the account (`make vault-admin-on` → *Users*).
- [ ] Change every shared password the person could see. Removing the account does not make them forget it.
- [ ] n8n: delete the user, transfer their workflows and credentials to someone else.
- [ ] n8n: renew the API keys and tokens of credentials they could edit.
- [ ] Server admins only: remove the SSH key and the account, `sudo make host-audit` lists what is left.
- [ ] Server admins only: change the storage keys, the restic password and the secrets in `.env`.
- [ ] Remove access at the VPS, DNS, storage and mail provider.
