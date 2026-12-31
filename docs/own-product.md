# Running a product of your own

An API with a worker, PostgreSQL and Redis next to the other services, on the same server. Backup, restore test, recovery, alerts and report
cover it without further settings. A single service without a database is simpler: [README](../README.md#adding--removing-services).

## 1. Requirements for the image

- It comes from a registry, and every version has its own tag. For a private registry run `docker login` on the server once.
- It runs as a normal user, not as root: the containers have no Linux capabilities.
- The API answers a health path (for example `/healthz`) with 200 only if it reaches its database, and with an error otherwise.
- The API runs its database migrations when it starts. A separate container for them, which ends after its work, makes `make smoke` red.

## 2. Install

On the server, in the folder of eigenstack. The example product is called `app`:

```bash
cp docs/product-template.yml compose.app.yml
nano compose.app.yml       # replace <name> with app, <NAME> with APP, and the other values in <…>
nano .env                  # add the lines below
```

```bash
COMPOSE_FILE=compose.core.yml:compose.vaultwarden.yml:compose.app.yml     # the services you run, plus the new file
APP_HOST=app.example.de
APP_VERSION=1.0.0
APP_DB_PASSWORD=…          # output of: openssl rand -hex 32 (it is part of an address, so only letters and digits)
```

```bash
make verify && make up && make smoke
sudo make backup && sudo make restore-test
```

`compose.app.yml` is only on this server and in its backup. `git status` shows it as an untracked file; updates of eigenstack do not touch it.

## 3. Release a new version

```bash
make release NAME=app VERSION=1.1.0
```

It downloads the image, writes the version to `.env`, replaces the containers that use it, and checks them: healthy, no restarts, the health path answers
through HTTPS. If that fails, or you press Ctrl-C, or the SSH connection breaks, the old version comes back by itself and the command ends with an error.

- **Interruption:** the API does not answer for a few seconds, because the old container stops before the new one starts.
- **Back later:** the same command with the old version. `make update` deletes images that no container uses, so the old one is then downloaded again.
- **The data does not go back.** A migration stays when the old version returns. Write migrations so that the previous version still works with the
  new tables: first add, and remove only one release later. Before a risky one run `sudo make db-backup`.
- **An app that you did not write** may refuse to start with the old version once the new one has changed its database. `make release` then cannot go
  back by itself and says that the old version does not work either. Run `sudo make backup` before every new version, and read in the
  documentation of the app how it goes back. Without a way of its own: put back the archive ([updating.md §3](updating.md#3-rollback-and-its-limit)).

## 4. What the backup does

| | Daily (`make backup`) | Hourly (`make db-backup`) |
|---|---|---|
| PostgreSQL | copy of its files, the server keeps running | `pg_dump` of every database |
| Uploaded files | archive; the API is stopped while it is written | – |
| Redis | nothing: it holds only data in memory | – |

An API without a volume of its own is never stopped. If the files grow large, keep them in object storage instead of a volume.
