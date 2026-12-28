# Disaster recovery

The server is gone or cannot be trusted. This brings the stack back on a new Ubuntu 24.04 host from the offsite backup.

- **Data loss (RPO):** up to 1 hour for the databases (hourly copy), up to 24 hours for other files (daily backup at 03:00).
- **Duration (RTO):** plan for one hour plus the DNS change. Measured in the test VM with a few MB of data and pasted
  commands: about 10 minutes, of which host setup 2, image download 5, `make recover` 3 seconds, start and `make smoke` 1.5.

## 0. What you need: the recovery kit

Keep it outside the server. Vaultwarden runs on that server, so it cannot be the only place.

| Item | Why |
|---|---|
| Repository address, storage keys and restic password (everything in `restic.env`) | without the password the backup cannot be read |
| Login of the VPS provider, the DNS provider and the storage provider | new host, new IP |
| SSH key of the admin | login on the new host |
| Contents of `alert.env` | alerts; can also be created anew |

`.env` with `N8N_ENCRYPTION_KEY` is inside the backup.

## 1. Stop the old server

If it still runs, shut it down at the provider and keep the disk. Two running copies both accept changes.
After a break-in: create new storage keys, block the old ones and note the time of the break-in.

## 2. New host

Follow [host-setup.md](host-setup.md) §1–§6. Do **not** create `.env`, and leave the cron jobs (§7) for step 5: a backup of a
half-finished host is worthless. Fill in `/etc/eigenstack/restic.env` and `alert.env` from the kit.

## 3. Choose the snapshot and recover

```bash
sudo bash -c 'set -a; . /etc/eigenstack/restic.env; set +a; restic snapshots'
sudo make recover SNAPSHOT=<id>
```

Without a break-in leave `SNAPSHOT` out: it takes the newest daily snapshot and the newest database copy. After a break-in take the last one from **before** it and never `latest`: whoever had the server can add
snapshots with any date.

- With an ID no hourly database copy is used, unless you name one: `sudo DB_SNAPSHOT=<id> make recover SNAPSHOT=<id>`.
- It refuses, before changing anything, if `.env` exists, containers of the stack run or a target volume has data. It checks every archive and
  database first and writes `.env` last: no `.env` means the recovery is not complete.
- If it stops half way, it names the volumes it wrote. Remove those by hand and run it again; it never deletes a volume.
- The restored `.env` also brings the choice of services (`COMPOSE_FILE`). Compose files that are missing in the folder come back from the backup, for example your own
  `compose.<name>.yml` or `docker-compose.override.yml`; it names each one and never overwrites a file. Look through them before `make up`. Backups made
  before this existed have none: put your files back by hand first. The same goes for other files your services need. Other `COMPOSE_*` lines can make Compose run another stack: you get a warning, check them before `make up`.
- For a newer copy of a PostgreSQL database it starts only the database server for a moment, without access from outside.
- It needs disk space for the whole snapshot (up to 8 days of archives) plus the largest volume unpacked.
- `restic.env` with `RESTIC_OPTION`: add `-o "$RESTIC_OPTION"` to the `restic snapshots` call.

## 4. DNS and start

Point the DNS record to the new IP and wait until `dig +short <host>` shows it: certificates are issued only then.
They are not in the backup, Traefik requests new ones.

```bash
make up && make smoke
```

## 5. Check and finish

- Log in to Vaultwarden and open an entry; log in to n8n and open a credential.
- Install the cron jobs and log rotation (host-setup §7–§8), then `sudo make backup` and `sudo make host-audit`.
- After a break-in: the attacker could read `.env` and the backup. Change the restic password, the Vaultwarden admin token, the dashboard
  password, the Telegram bot token, every password stored in n8n, and the storage keys.

## Drill

Once a year, and after changes to `backup.sh`: run steps 2–5 in the [test VM](test-vm.md) with fake data.
