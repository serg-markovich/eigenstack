# Updating the stack

Images are pinned to exact versions in `docker-compose.yml`. Dependabot opens a PR for each newer version (monthly).
**Merging a PR does not deploy anything.** The VPS only changes when you run `git pull` and `make update`.

## 1. Which kind of PR?

| PR | What to do |
|---|---|
| GitHub Actions bump | Actions are pinned by commit SHA (`# vX.Y.Z` comment); Dependabot updates both. CI green → merge. Nothing happens on the VPS. |
| Image patch/minor (Traefik) | Release notes → CI green → test the branch on the VPS (section 2) → merge. |
| socket-proxy digest bump | Upstream publishes only rolling tags (`3.4` = weekly rebuild on haproxy 3.4); we pin `3.4@sha256:…`, so the PR changes only the digest. Check the upstream commits since the last bump → CI green → test on the VPS (section 2) → merge. A move to a new haproxy line (e.g. `3.6`) is done by hand. |
| Stateful image (Vaultwarden, n8n) | Same, plus `sudo make restore-test` on the branch **before** updating (section 2, step 2). |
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
- every service runs the image tag from `docker-compose.yml`, is `healthy` (waits up to 120 s for first healthchecks), has 0 restarts;
- no error/panic/fatal lines in the logs of the last `SINCE` (default `30m`, e.g. `make smoke SINCE=2h`);
- every Traefik host: HTTPS answers (not 5xx/404), valid certificate ≥ 14 days, HTTP → HTTPS redirect;
- Traefik access log: no 5xx since Traefik started, JSON key order still matches the fail2ban filters.

Stateful services also need one real action: log in to Vaultwarden (or sync a client), open the n8n UI.

- **OK:** merge the PR on GitHub, then `git checkout main && git pull` on the VPS (do not stay on the PR branch).
- **Broken:** `git checkout main && make update` returns the old tag.

## 3. Rollback and its limit

Rolling back the image tag does **not** roll back data. If the new version migrated a database, the old image may
refuse to start. The way back is the backup: `sudo make restore` (see README "Backup"). That is why the backup
comes before every stateful update, and why majors get their own plan.

## 4. Host packages

Security updates install daily (unattended-upgrades, [host-setup.md §4](host-setup.md#4-automatic-security-updates)).
A Docker/containerd package upgrade restarts the daemon — containers come back by themselves (~1 min).
When asked about a modified `sshd_config`, keep the local version. `sudo make host-audit` reports pending updates and reboots.

## 5. One-time steps after v1.2.0

On the server, after `git pull` and `make update`, from the repo directory:

```bash
# fail2ban: the dashboard jail is gone, n8n has one
sudo rm -f /etc/fail2ban/filter.d/traefik-dashboard.conf /etc/fail2ban/jail.d/traefik-dashboard.conf
sudo cp fail2ban/filter.d/traefik-n8n.conf /etc/fail2ban/filter.d/
sudo cp fail2ban/jail.d/traefik-n8n.conf /etc/fail2ban/jail.d/
sudo sed -i "s#/path/to/eigenstack#$PWD#" /etc/fail2ban/jail.d/traefik-n8n.conf
sudo systemctl restart fail2ban
docker network rm eigen-web          # no longer used
make vault-admin-off                 # /admin only while you invite users
```

Then repeat [host-setup.md §7](host-setup.md#7-scheduled-jobs-root-cron) for the hourly database job and run `sudo make host-audit`.
`TRAEFIK_DASHBOARD_HOST` and `ACME_EMAIL` in `.env` are no longer used.
