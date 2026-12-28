# eigenstack

**For whom:** a company of 1–20 people without its own admin, or a single self-hoster, who wants a few services such as a password manager
and automations on one server of their own.

**What it gives you:**
- A small base with safe defaults: HTTPS, closed sign-ups, brute-force protection, encrypted backups, alerts that also fire when the whole server is down.
- Proof that it works: one command checks the running stack, another one restores the last backup into a separate copy and tests it, a third one
  writes a [report](#report-for-the-owner) that a non-technical owner can read.
- Freedom to change whoever operates it: plain Docker Compose and shell scripts, no private tooling, and a [handover guide](docs/handover.md).

Technically: one VPS with Docker Compose and Traefik v3. Every claim below was verified on the live server, not just configured.

**Status:** MAINTENANCE — deployed, `v1.2.0`. Services today: Vaultwarden, n8n.

## What you get

| Area | What | Verified by |
|---|---|---|
| TLS & headers | Let's Encrypt per host, HTTP→HTTPS, TLS ≥ 1.2, `sniStrict`, HSTS + nosniff + referrer policy | `curl -sI` on every host |
| Admin surface | Traefik dashboard only through an SSH tunnel, Vaultwarden `/admin` off by default | `make host-audit`, `curl` from outside |
| Docker API | Only via read-only socket-proxy on an `internal` network; the socket is never mounted elsewhere | compose config |
| Containers | One network per service (a compromised one cannot reach the others), all capabilities dropped, `no-new-privileges`, read-only root filesystem except n8n, code from n8n workflows in a container without secrets of n8n, memory and process limits, healthchecks, pinned images + Dependabot | `make smoke` after every update |
| Brute force | fail2ban bans Vaultwarden and n8n login abuse in `DOCKER-USER` (UFW/`INPUT` can't see Docker ports) | live test from a phone: banned IP can't connect |
| Backups | Nightly volume archives, always restarts services, archives verified, restic → offsite storage (encrypted, 7d/5w/6m); hourly online copies of the databases | `make restore-test` (monthly, automated) |
| Alerting | Telegram on state change + healthchecks.io heartbeat (alerts when the host or cron is dead) | stopped n8n → alert → "resolved" |
| Disk hygiene | Docker log rotation, logrotate for host logs, unused images pruned on update | `docker inspect`, `logrotate -d` |
| Scripts | `init.sh`, `vault-admin.sh`, `backup.sh`, `host-audit.sh`, `smoke.sh`, `report.sh`, `health-alert.sh` tested with mocked `docker`/`restic`/`curl` in an isolated container; pinned shellcheck | CI on every PR: `make lint` + `make test` |
| Whole stack | Install, users, backup, restore test, loss of everything, recovery, the upgrade from the last release and the way back, with real containers | CI on every PR that touches the stack: [`tests/stack.sh`](tests/stack.sh) |

```mermaid
flowchart LR
  inet([Internet]) -->|80/443| traefik[Traefik<br/>TLS · headers · access log]
  traefik --> vw[Vaultwarden]
  traefik --> n8n[n8n]
  n8n <--> runner[n8n-runner<br/>Code nodes, no internet]
  traefik -. read-only API .-> proxy[socket-proxy] -.-> sock[(docker.sock)]
  f2b[fail2ban] -. reads access log, bans in DOCKER-USER .-> traefik
  vw --> vols[(volumes)]
  n8n --> vols
  vols -->|backup.sh 03:00| local[(backups/*.tar)] -->|restic, encrypted| offsite[(offsite storage)]
  health[health-alert.sh every 10 min] --> tg[Telegram]
  health --> hc[healthchecks.io] -->|silence = alert| tg
```

## Design principles
- **Fewer moving parts:** one compose file, one `.env`, host jobs in root cron; no service without a concrete need.
- **Safe defaults:** signups closed, nothing but Traefik publishes ports, secrets only in `.env` and `/etc/eigenstack/` (700).
- **Trust only what was tested:** bans, alerts and restores are live-tested; docs record how to repeat each test.

## Quick Start
1. Prepare the host: [docs/host-setup.md](docs/host-setup.md) (SSH, UFW, updates, fail2ban, secrets, cron, logrotate).
2. DNS: wildcard `*.yourdomain.de` → server IP ([docs/dns.md](docs/dns.md)).
3. Start:
```bash
cd eigenstack           # cloned in step 1
make init DOMAIN=example.de        # writes .env (600) with random secrets, prints the dashboard password once
make up                # requires ports 80/443 public + DNS pointing at server
make smoke             # waits for healthchecks and the first certificates; exit 0 = all good
```
4. First users:
   - **n8n:** open `https://<N8N_HOST>` right away and create the owner account. Until then anyone who finds the host can do it.
   - **Vaultwarden:** `make vault-admin-on`, open the printed address, invite your address under *Users*, create the account with
     it on the normal sign-up page, then `make vault-admin-off`. More: [docs/users.md](docs/users.md).
5. Set up the [offsite backup](#offsite-restic--s3-compatible-storage) and run `sudo make backup && sudo make restore-test`.

`make update` pulls the pinned images, recreates changed services and deletes images no container uses. Then `make smoke` checks that the stack really runs the new tags and answers from outside (see `docs/updating.md`).

## Host baseline
Not in Docker, but part of the security model — see [docs/host-setup.md](docs/host-setup.md):
SSH keys-only without root login · UFW 22/80/443 (does **not** cover Docker ports — only Traefik publishes) ·
unattended security upgrades · fail2ban (`sshd` + Traefik jails) · secrets in `/etc/eigenstack` (700) · root cron · logrotate.

Check the host against this baseline any time: `sudo make host-audit` (read-only).

## Roadmap
- SSO (Authelia) when services without their own auth are added; external uptime check; metrics history (Beszel).

## Backup

`scripts/backup.sh` (run as root, `sudo make backup`) discovers every named, non-external volume in `docker-compose.yml` together with the services that mount it, stops those services, writes plain `backups/<volume>-<ts>.tar` per volume (no gzip, so restic can deduplicate), verifies each archive, **always** starts the services again (EXIT trap), prunes local archives >7 days, then pushes offsite via restic and pings healthchecks.io once the whole chain succeeded (`/fail` otherwise). A new service with a named volume is backed up automatically; opt a volume out with a label:

```yaml
volumes:
  cache-data:
    labels:
      eigenstack.backup: "false"
```

Subcommands: `backup.sh [run|db|offsite|restore|test|recover]` (`make backup / db-backup / offsite / restore / restore-test / recover`).

`backup.sh db` (hourly cron) copies every SQLite database of the running services with the online backup API into `backups/db/` and
pushes it as a separate snapshot (tag `db`). Nothing stops. `make recover` puts the newest copy on top of the daily archive. Files outside
the databases (Vaultwarden attachments, n8n binary data) come only from the daily backup.

Cron (root: 03:00 backup, hourly databases, monthly restore test) — installed with the real repo path by [docs/host-setup.md §7](docs/host-setup.md#7-scheduled-jobs-root-cron).

Restore a volume archive: `tar xf backups/<file>.tar -C <target-dir>` (older archives are `.tar.gz` → `tar xzf`).

### Offsite (restic → S3-compatible storage)

Encrypted push of `backups/` + `.env` (all secrets). One-time setup:

```bash
# 1. Storage provider: create a private bucket + access key (any restic backend works)
sudo apt install restic
sudo install -d -m 700 /etc/eigenstack
sudo nano /etc/eigenstack/restic.env   # AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY,
                                       # RESTIC_PASSWORD (long random; losing it loses backups)
                                       # RESTIC_REPOSITORY=s3:<endpoint>/<bucket>
sudo chmod 600 /etc/eigenstack/restic.env
sudo bash -c 'set -a; . /etc/eigenstack/restic.env; set +a; restic init'
sudo make backup && sudo make restore-test   # first run + automated restore test
```

Offsite upload is part of `backup.sh run`; `make offsite` runs it standalone (it pings healthchecks itself in that case).

Optional in `restic.env`: `RESTIC_OPTION` is passed as `-o` to every restic call, for backends that need one,
e.g. `RESTIC_OPTION='rclone.program=ssh user@host'`.

`RESTIC_APPEND_ONLY=1` in `restic.env`: this server never deletes snapshots. Use it with storage where its key may only add data, and prune
from another machine: [docs/offsite-storage.md](docs/offsite-storage.md).

Retention: 7 daily / 5 weekly / 6 monthly, applied here unless append-only is set. Integrity check of the repository (occasionally): `sudo bash -c 'set -a; . /etc/eigenstack/restic.env; set +a; restic check'`.

### Recover on a new host

`make recover` fills a **fresh** install with `.env` and all volumes from an offsite snapshot. The new host may have
another hostname and repo path. Prepare the host ([docs/host-setup.md](docs/host-setup.md)), clone the repo, do not create
`.env`, put the same repository and password into `/etc/eigenstack/restic.env`, then:

```bash
sudo bash -c 'set -a; . /etc/eigenstack/restic.env; set +a; restic snapshots'   # add -o "$RESTIC_OPTION" if you use it
sudo make recover SNAPSHOT=<id>   # without SNAPSHOT: latest
make up && make smoke
```

The whole way, from a lost server to checked users: [docs/disaster-recovery.md](docs/disaster-recovery.md).

- After a break-in always pass an ID: someone with the server's key can add a newer junk snapshot, and `latest` takes it.
- With `latest` the newest hourly database copy is used too. With an ID it is not, unless you name one: `sudo DB_SNAPSHOT=<id> make recover SNAPSHOT=<id>`.
- `.env` and the data are taken as they are in the snapshot. `COMPOSE_*` lines in `.env` can make Compose run another stack:
  you get a warning, check them before `make up`.
- It refuses, before changing anything, if `.env` exists, containers of the stack run or a target volume has data.
  The volumes are checked again right before they are written.
- Every archive is unpacked and its SQLite databases are checked before the first volume is written. `.env` comes last
  (mode 600), so no `.env` means the recovery is not complete.
- If it stops half way, it names the volumes it wrote. Remove those by hand and run it again; it never deletes a volume.
- It needs free disk space for the whole snapshot (up to 8 days of archives) plus the largest volume unpacked in `restore-test/`.

## Monitoring (lightweight)
- **Restore test** (`sudo make restore-test`, monthly root cron): restores the latest snapshot into temporary volumes, starts isolated copies of the services (no Traefik labels, no ports, internal network only; secrets from the restored `.env`), waits for health, runs SQLite `integrity_check` on every database, tears everything down and pings a third healthchecks.io check (`HEALTHCHECKS_RESTORE_URL` in `/etc/eigenstack/restic.env`; period 31 days, grace 2 days). Live services are never stopped.
- **Backup dead-man switch**: `backup.sh` pings healthchecks.io after the whole chain (`/fail` on error); a missing daily ping alerts too. `HEALTHCHECKS_URL=https://hc-ping.com/<uuid>` in `/etc/eigenstack/restic.env` (check: period 1 day, grace 2 h). `HEALTHCHECKS_DB_URL` (optional) does the same for the hourly database copy (period 1 h, grace 1 h).
- **Health alerts + host heartbeat**: `scripts/health-alert.sh` (root cron every 10 min, log → `logs/alert.log`) checks Docker daemon, every compose service (missing / not running / unhealthy), disk >80%, memory >85% (available), TLS <14 days. Telegram fires only when the set of issues changes (plus a 24 h reminder and a "resolved" message). It pings `HEALTHCHECKS_URL` on **every** run (`/fail` on issues), so a dead host or dead cron also alerts via healthchecks.io.
  - Setup in `/etc/eigenstack/alert.env` (chmod 600): `TG_BOT_TOKEN`, `TG_CHAT_ID` (bot via @BotFather, chat id via `getUpdates`), `HEALTHCHECKS_URL=https://hc-ping.com/<uuid>` (a separate check: period 10 min, grace 20 min).
  - Cron (root, every 10 min) — installed by [docs/host-setup.md §7](docs/host-setup.md#7-scheduled-jobs-root-cron).
- **Two alert channels by design**: your own bot carries the details from `health-alert.sh`; healthchecks.io (its Telegram integration) alerts when a check goes silent — the only path that still works if the whole host is down.

## Report for the owner

`sudo make -s report > bericht.txt` writes a short text in German for someone who is not technical: backup, last restore test, security updates,
server admins, certificates, running services, sorted by the six questions of the [STABIL self-check](https://eigenstack.de/stabil).
- Each point is „in Ordnung", „handeln" (do something) or „nicht geprüft". What the server cannot know, e.g. in which country it stands, is „nicht geprüft".
- It only reads, sends nothing, and holds no secrets and no IP addresses. It does name the server admins, so treat the file as internal.
- Backups count from the log of the [cron jobs](docs/host-setup.md#7-scheduled-jobs-root-cron), not when started by hand.

## Adding & removing services

Paste this block at the end of `docker-compose.yml` and replace `<name>`, `<NAME>`, `<image>:<version>`, `<port>`:

```yaml
  # ---------------------------------------------------------------------------
  # <name> — what it does, in one line
  # ---------------------------------------------------------------------------
  <name>:
    image: <image>:<version>             # current stable release from the upstream releases page (check the major)
    container_name: eigenstack-<name>
    <<: *hardening                       # no capabilities; if it fails to start, add only what it needs with `cap_add`
    restart: unless-stopped
    networks:
      - eigen-<name>                     # also add it under the top-level `networks:` (with `name:`) and to `traefik`
    volumes:
      - <name>-data:/data                # only if it keeps state; also add `<name>-data:` under the top-level `volumes:`
    environment:
      - TZ=${TZ}
    labels:
      - "traefik.enable=true"
      - "traefik.http.routers.<name>.rule=Host(`${<NAME>_HOST}`)"
      - "traefik.http.routers.<name>.tls=true"
      - "traefik.http.routers.<name>.tls.certresolver=le"
      - "traefik.http.routers.<name>.entrypoints=websecure"
      - "traefik.http.routers.<name>.service=<name>"
      - "traefik.http.services.<name>.loadbalancer.server.port=<port>"   # port the app listens on inside the container
    logging: *default-logging
    mem_limit: 256m                      # starting point; adjust after watching `docker stats`
    healthcheck:                         # drop only if the image has its own HEALTHCHECK
      test: ["CMD", "wget", "-qO", "/dev/null", "http://127.0.0.1:<port>/"]   # use a tool the image contains
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 60s
      start_interval: 2s                 # Traefik routes only to healthy containers: quick checks = short restarts
```

The two values only you can decide, and how to check them:
- **Healthcheck:** `make smoke` fails a service that is not `healthy`. Built-in check? After `docker pull <image>:<version>`: `docker image inspect -f '{{json .Config.Healthcheck}}' <image>:<version>` (not `null` → you can drop the block, like Vaultwarden). Which tool is in the image? `docker run --rm --entrypoint sh <image>:<version> -c 'command -v wget curl'`.
- **Memory:** start with 256m, check `docker stats` after a day of use, and set about 1.5× the peak.

Then add `<NAME>_HOST=<name>.yourdomain.de` to `.env.example` (and the real value to `.env` on the server), run `make verify` → branch + PR → on the server `git pull`, `make up`, `make smoke`. Security headers and TLS options apply to every router via the entrypoint; wildcard DNS needs no step; a named volume is backed up automatically.

Removing: delete the block, its volume declaration (if unused) and the `<NAME>_HOST` lines, same PR flow; on the server `docker compose up -d --remove-orphans`. The data stays in the volume until `docker volume rm eigenstack_<volume>`.

## Limitations

- **Tested:** install by this README, backup, restore test and recovery on a second clean machine, in a local Ubuntu 24.04 VM
  and in CI, with a local certificate authority. Real DNS and Let's Encrypt run only on the author's server.
- **Data loss:** up to 1 hour for the databases, up to 24 hours for files outside them (attachments, n8n binary data).
- **A break-in on the server can reach the backups.** The server holds the storage key and the restic password, so an attacker can
  read every backup, and delete them all if the key may delete. Use append-only storage with `RESTIC_APPEND_ONLY=1`:
  [docs/offsite-storage.md](docs/offsite-storage.md). Tested with a local append-only server, not yet with a storage provider.
- **No mail by default:** set `SMTP_*` in `.env` for Vaultwarden invitations and n8n password resets.
- **One server:** no failover. A dead host means downtime until you recover by hand.
- **SSH is public**, protected by keys only and fail2ban. There is no VPN.

## Security Notes
- Vaultwarden `SIGNUPS_ALLOWED=false`; `/admin` is off unless you switch it on (`make vault-admin-on`, random password, argon2 hash in `.env`).
- n8n is behind its own user management + fail2ban on its login (webhooks are public by design).
- JavaScript and Python of n8n Code nodes run in `n8n-runner`, without access to the credentials, the database and the environment of n8n.
  Imports are limited to what its image allows (`crypto`, `moment`; none in Python).

### Traefik dashboard

It listens on the loopback of the server only. From your machine:

```bash
ssh -L 8081:127.0.0.1:8081 <admin>@<server>     # then open http://localhost:8081/dashboard/ (user admin)
```

- Headers live in `traefik/dynamic/headers.yml`; TLS options in `traefik/dynamic/tls.yml`.

## More Docs
- `CLAUDE.md` — AI assistant rules; `docs/plan.md` — state and planned work; `docs/decisions.md` — decisions.
- Host guides: `docs/host-setup.md` (host baseline), `docs/fail2ban.md` (brute-force protection), `docs/dns.md` (records, Cloudflare, TLS), `docs/updating.md` (image updates and rollback), `docs/disaster-recovery.md` (new server from a backup), `docs/test-vm.md` (try it all in a local VM), `docs/users.md` (joining, leaving, 2FA, mail), `docs/handover.md` (accounts, another admin takes over), `docs/compliance.md` (GDPR notes and templates), [SECURITY.md](SECURITY.md) (reporting).

## License
MIT — see [LICENSE](LICENSE).
