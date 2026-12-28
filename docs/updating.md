# Updating the stack

Images are pinned to exact versions in `compose.*.yml`. Dependabot opens a PR for each newer version (monthly).
**Merging a PR does not deploy anything.** A server only changes when you run `make update` on it.

A server that follows the releases:

```bash
sudo make backup
git fetch --tags && git checkout v<new>      # read its release notes first: https://github.com/serg-markovich/eigenstack/releases
make update && make smoke
```

From v1.2.0 there are steps by hand and a tested way back: [release notes of v2.0.0](https://github.com/serg-markovich/eigenstack/releases/tag/v2.0.0).
A new version of a product of your own: [own-product.md §3](own-product.md#3-release-a-new-version).
Sections 1 and 2 are for whoever maintains this repo or a fork.

## 1. Which kind of PR?

| PR | What to do |
|---|---|
| GitHub Actions bump | Actions are pinned by commit SHA (`# vX.Y.Z` comment); Dependabot updates both. CI green → merge. Nothing happens on the VPS. |
| Image patch/minor (Traefik) | Release notes → CI green → test the branch on the VPS (section 2) → merge. |
| socket-proxy digest bump | Upstream publishes only rolling tags (`3.4` = weekly rebuild on haproxy 3.4); we pin `3.4@sha256:…`, so the PR changes only the digest. Check the upstream commits since the last bump → CI green → test on the VPS (section 2) → merge. A move to a new haproxy line (e.g. `3.6`) is done by hand. |
| Stateful image (Vaultwarden, n8n) | Same, plus `sudo make restore-test` on the branch **before** updating (section 2, step 2). n8n and its runner always have the same version: one PR bumps both. |
| Tool images in `Makefile` (`SHELLCHECK_IMAGE`, `TEST_IMAGE`) | Dependabot does not see them. When you handle the monthly Actions PR, check for a new shellcheck release; `TEST_IMAGE` only when tests need it (it runs offline). Bump tag + digest together (`docker buildx imagetools inspect <image:tag>`), branch → `make lint` / `make test` → PR. Never touches the VPS. |
| Major version (e.g. n8n 1.x → 3.x) | Own plan: backup, release notes, step through each major, one service at a time. Dependabot ignores n8n majors (`.github/dependabot.yml`); they are done by hand. |

Never test several bumps at once, so a failure points to one change.
"CI green" means: the scripts pass their tests, and the real stack (`tests/stack.sh`, workflow "Real stack") was installed, backed up, lost,
recovered, and upgraded from the last release, all with fake data. What CI cannot see is your data, your host, real DNS and Let's Encrypt:
that is the branch on the VPS (section 2) + `make smoke`.

## 2. Test a PR branch on the VPS

```bash
cd ~/eigenstack
git fetch && git checkout dependabot/<branch>                   # compose now shows the new tag

sudo make restore-test        # stateful images only: runs the NEW image on a copy of real data, live stack untouched
sudo make backup              # stops services briefly, then restic → offsite storage
make update                   # pull, recreate changed services, prune unused images
```

Verify — `healthy` alone is not enough:

```bash
make smoke                    # exit 0 = all ✅ (details below)
```

`make smoke` (`scripts/smoke.sh`, no sudo, read-only) checks:
- every service runs the image tag from the compose files, is `healthy` (waits up to 120 s for first healthchecks), has 0 restarts. One without a
  healthcheck gets ⚠️ if it runs;
- no error/panic/fatal lines in the logs of the last `SINCE` (default `30m`, e.g. `make smoke SINCE=2h`);
- every Traefik host: HTTPS answers (not 5xx/404) on `/`, or on the path in the label `eigenstack.smoke-path` of the service; valid certificate ≥ 14 days, HTTP → HTTPS redirect;
- Traefik access log: no 5xx in the last `SINCE`, JSON key order still matches the fail2ban filters.

Stateful services also need one real action: log in to Vaultwarden (or sync a client), open the n8n UI, run a workflow with a Code node.

- **OK:** merge the PR on GitHub, then `git checkout main && git pull` on the VPS (do not stay on the PR branch).
- **Broken:** `git checkout main && make update` returns the old tag.

## 3. Rollback and its limit

Rolling back the image tag does **not** roll back data. If the new version migrated a database, the old image may
refuse to start. The way back is the backup, which is why it comes before every stateful update. Everything entered since then is lost:

```bash
ls backups/                                  # is the newest archive the one from before the update? If not, set archive=… by hand
docker compose down && git checkout v<old>
for s in vaultwarden n8n; do
  archive=$(ls backups/$s-data-2*.tar | tail -1)
  [ -n "$archive" ] && docker volume rm eigenstack_$s-data && docker compose create $s &&
    docker run --rm -v eigenstack_$s-data:/data -v "$PWD/backups":/in:ro alpine:3 tar xf "/in/${archive#backups/}" -C /data
done
make up && make smoke
```

Name only the services you run in the `for` line. v2.0.0 and older have no `compose.*.yml`: delete `COMPOSE_FILE` from `.env` before `make up`; all services then run.

`tests/stack.sh upgrade` goes this way back for real. Archives older than 7 days are only offsite: `sudo make restore` unpacks the newest snapshot.

## 4. Host packages

Security updates install daily (unattended-upgrades, [host-setup.md §4](host-setup.md#4-automatic-security-updates)).
A Docker/containerd package upgrade restarts the daemon — containers come back by themselves (~1 min).
When asked about a modified `sshd_config`, keep the local version. `sudo make host-audit` reports pending updates and reboots.

## 5. The n8n runner

The code of n8n Code nodes runs in the container `n8n-runner`. n8n and the runner share a secret, `N8N_RUNNERS_AUTH_TOKEN`. A server from v2.0.0 has
none in `.env`; `make update` adds it and says so. The normal update is enough.

- **`n8n-runner` is not healthy:** n8n does not accept its token, usually because the stack was started with `docker compose up -d` instead of
  `make`. Run `make update`. Without a token n8n keeps working and runs JavaScript itself; Python fails.
- **The runner is stopped:** workflows with a Code node fail after one minute, all others run. `health-alert.sh` reports it.
- **Back to v2.0.0:** `docker compose down && git checkout v2.0.0 && make up`. The data stays, n8n has the same version.
- Old Python code from n8n 1.x (`_input`, dot access, imports) must be rewritten for
  [native Python](https://docs.n8n.io/integrations/builtin/core-nodes/n8n-nodes-base.code).
- Finished executions are deleted after `EXECUTIONS_DATA_MAX_AGE` hours (`.env`, default 336 = 14 days). After a change: `make up`.
