# eigenstack — plan

## Now
MAINTENANCE. Stack: Traefik v3.8.0, socket-proxy `3.4` (digest-pinned), Vaultwarden 1.37.5, n8n 3.6.0.
All `healthy`; `make smoke` and `restore-test` green. Host jobs: `docs/host-setup.md` §7; monitoring: README "Monitoring".
Host-specific details (provider, versions, resources) are kept outside the repo.

## Direction
Open-source chassis (MIT) that a small business (1–20 people, EU/DSGVO) can run in production. The paid part is
operating it (setup, updates, recovery, support under its own contract), not the code.
- Public chassis + private per-client config (`.env`, `compose.override.yml`, client docs). No client data in this repo.
- The owner's VPS is staging: updates are tested there, clients get a tagged release.
- Every session must stay usable for a single self-hoster too.

One numbered session = one conversation, in order unless the owner picks another. Procedure: the `/session` skill.

## Session 1 — data safety (owner runs one drill)
Gap: nothing restores into the live volumes of a new host, and the server's keys can delete its own offsite backups.
Goal: a lost or compromised VPS comes back on a new host from the recovery kit alone; the server cannot delete its
backups. Done when: a drill on a clean VM passed using only the DR doc and the kit, RTO/RPO are written down, and a
delete attempt with the server's key did not stop a restore.
Copies (3-2-1): archives on the VPS (fast rollback) · offsite storage in the EU the server cannot delete · weekly
pull copy on the owner's laptop (owner's stack only, not for clients).
Split: steps 1–2 one session (no VPS code), 3 one session (PR), 4–5 one session (PR + owner's manual setup), 6 one session.
1. Storage decision: Hetzner Storage Box with snapshots vs B2 with a no-delete key (or another EU S3). Check restic
   behaviour with each first. Result: one line in `docs/decisions.md` with the reason.
   State: the proposal is ready (`docs/offsite-storage.md`); it waits for the owner's decision.
2. Local test VM on the laptop: Ubuntu 24.04 on KVM, cloud-init, ssh on `localhost:2222`, a "clean" snapshot; guide in
   `docs/`. Result: ssh works, revert to the clean snapshot takes seconds.
   State: done, `tests/vm.sh` + `docs/test-vm.md`.
3. `backup.sh`: restore the latest snapshot (`.env` + volumes) into a fresh install; refuses if `.env` exists or a
   target volume is non-empty. Test case + Makefile target. Result: `make verify/lint/test` green, restore passes on the VM.
   State: done, passed on the VM (branch `feat/data-safety`, not merged).
4. Offsite the server cannot delete: drop `--prune` from the server (`restic_push` in `backup.sh`); old snapshots are
   pruned from the laptop. Attack drill on the VM: delete repo files with its key, then restore from the storage's
   snapshot. Result: the delete did not stop the restore.
   State: the attack drill passed on the VM against a local append-only `rclone serve restic`. Open: the storage decision (step 1),
   the change in `backup.sh`, the same drill against the real storage.
5. Recovery kit outside the server: restic password, storage keys, copy of `N8N_ENCRYPTION_KEY`. Not only in
   Vaultwarden (it runs on the same VPS): KeePass on the laptop + paper. Laptop: weekly `restic copy` + prune.
   Result: kit in two places off the VPS, a fresh snapshot on the laptop.
6. `docs/disaster-recovery.md`: new host → host-setup → clone → kit → restore → `make up` + `make smoke` (TLS on the VM
   against a local test CA: no public IP; Let's Encrypt and DNS are checked on the first real move). Drill on the VM with only the doc and
   the kit, timed. Result: RTO and RPO (daily → up to 24 h) written in the doc.
   State: doc written, drill passed with fake data and a hand-made kit. Open: repeat with the real kit (step 5).

## Session 2 — less data loss for the databases
Decide first: hourly online `sqlite3 .backup` into the restic chain (RPO 1 h, nothing new) vs Litestream sidecar
(RPO seconds, new container). Also: n8n on SQLite vs Postgres (recommended by n8n for production). Files outside the DB
keep the regular backup. Update restore, `restore-test` and the DR doc.

## Session 3 — users and mail
- Optional SMTP relay via env (`SMTP_*` → Vaultwarden + n8n; empty = mail off): client's own mailbox or an EU
  transactional service (e.g. Brevo).
- Vaultwarden: first-user invite via temporarily enabled `/admin`, "2FA required" policy, Emergency Access.
- Offboarding checklist: Vaultwarden, n8n, SSH keys, shared secrets.

## Session 4 — admin access via VPN
SSH and the Traefik dashboard only through the VPN; publicly only 80/443. Choose WireGuard vs Tailscale/Headscale first.
Update `host-setup.md`, `host-audit.sh` (+ test), fail2ban docs.

## Session 5 — ownership and exit (no vendor lock-in)
All accounts in the client's name (domain, VPS, offsite storage, mail), operator has delegated access only. Sealed recovery kit at
the client, "how another admin takes over" page, handover template (what runs, access, RPO/RTO, contacts).

## Session 6 — multi-client operations
- Versioned releases (tags + CHANGELOG): staging → tag → clients. Client overlay layout; the chassis is never forked.
- External uptime check per client; alerts go to operator and client.
- `make init`: writes only `.env` (600), no sudo, refuses if `.env` exists (a rebuild restores `.env` from backup —
  a new `N8N_ENCRYPTION_KEY` loses n8n credentials). Follows `.env.example` conventions, so new services need no
  change: `*_HOST=<sub>.yourdomain.de` → user's domain; `changeme_generate_with_openssl` → `openssl rand`; other
  placeholders listed as "fill by hand". Dashboard bcrypt via `httpd:2.4-alpine htpasswd -niB` (stdin, `$` → `$$`).
  Vaultwarden `ADMIN_TOKEN` left empty (`/admin` off).

## Session 7 — compliance pack (doc templates)
TOM, retention and deletion (access logs 14 days, backups up to 6 months), AVV checklist (VPS, offsite storage EU region, mail).

## Next
- n8n, once it is used: run the task runner as an external container (internal mode is deprecated).

## Later
- SSO (Authelia) — **trigger: first service without its own auth.** Today it would cover only the Traefik dashboard
  (Vaultwarden clients and n8n webhooks must bypass it; n8n has its own users).
- Beszel for metrics history; agent via socket-proxy `DOCKER_HOST`, never the raw socket.

## Not now
- Purging packages preinstalled by the provider image: inactive, not exposed; `host-audit` guards the listeners.
- New services without a concrete need.
- Changing the TLS/DNS scheme (see `docs/dns.md`).
- Prometheus/Grafana/Loki — overkill for this size.
- Trivy in CI (a YAML-only repo gives it nothing to scan).
- `${VAR:?}` required-variable syntax (adds friction to `make verify` without `.env`).
