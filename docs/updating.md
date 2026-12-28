# Updating the stack

Images are pinned to exact versions in `docker-compose.yml`. Dependabot opens a PR for each newer version (monthly).
**Merging a PR does not deploy anything.** The VPS only changes when you run `git pull` and `make update`.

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
- every service runs the image tag from `docker-compose.yml`, is `healthy` (waits up to 120 s for first healthchecks), has 0 restarts;
- no error/panic/fatal lines in the logs of the last `SINCE` (default `30m`, e.g. `make smoke SINCE=2h`);
- every Traefik host: HTTPS answers (not 5xx/404), valid certificate ≥ 14 days, HTTP → HTTPS redirect;
- Traefik access log: no 5xx since Traefik started, JSON key order still matches the fail2ban filters.

Stateful services also need one real action: log in to Vaultwarden (or sync a client), open the n8n UI, run a workflow with a Code node.

- **OK:** merge the PR on GitHub, then `git checkout main && git pull` on the VPS (do not stay on the PR branch).
- **Broken:** `git checkout main && make update` returns the old tag.

## 3. Rollback and its limit

Rolling back the image tag does **not** roll back data. If the new version migrated a database, the old image may
refuse to start. The way back is the backup: `sudo make restore` (see README "Backup"). That is why the backup
comes before every stateful update, and why majors get their own plan. From this version to v1.2.0 the way back is tested: section 5.

## 4. Host packages

Security updates install daily (unattended-upgrades, [host-setup.md §4](host-setup.md#4-automatic-security-updates)).
A Docker/containerd package upgrade restarts the daemon — containers come back by themselves (~1 min).
When asked about a modified `sshd_config`, keep the local version. `sudo make host-audit` reports pending updates and reboots.

## 5. From v1.2.0

Once, on a server that still runs v1.2.0. Plan 30 minutes; the services are away for one or two of them. Run everything from the repo directory.
Tested on a server set up by the v1.2.0 docs, with data in Vaultwarden and n8n: both logins, the vault, the n8n credentials and a published
workflow (webhook → Code node) survive, also the step of n8n from 1.x to 3.x. `tests/stack.sh upgrade` repeats this in CI, and the way back.

**0. n8n workflows.** n8n 3 has dropped old nodes. A workflow that uses one looks active after the upgrade but never runs again, and only the log
says so. List them while the old version runs; no output = nothing to do:

```bash
docker compose exec -T n8n n8n export:workflow --all 2>/dev/null </dev/null | python3 -c '
import json, re, sys
gone = r"\.(aiTransform|cron|function|functionItem|htmlExtract|iCal|interval|itemLists|moveBinaryData|openAi|orbit|read(BinaryFiles?|PDF)|start"
gone += r"|workflowTrigger|writeBinaryFile|lmOpenAi|manualChatTrigger|openAiAssistant|tool(HttpRequest|SerpApi)|memory(ChatRetriever|Motorhead|Zep)"
gone += r"|document(Binary|Json)InputLoader|documentGithubLoader|vectorStore(Zep.*|.*(Insert|Load)))$|langchain\.code$"
text = sys.stdin.read()
for flow in json.JSONDecoder().raw_decode(text[text.index("[{"):])[0] if "[{" in text else []:
    for node in flow["nodes"]:
        code = json.dumps(node["parameters"])
        why = [w for w, hit in (("node is gone", re.search(gone, node["type"])), ("Python in a Code node", "\"language\": \"python" in code),
            ("needs a signing secret", node["type"].endswith(".slackTrigger")), ("Execute Command is off", node["type"].endswith(".executeCommand")),
            ("$env is blocked", "$env" in code)) if hit]
        if why: print(flow["name"], "/", node["name"], ":", ", ".join(why))
'
```

- Node is gone: replace it before the upgrade: Cron and Interval → Schedule Trigger, Function → Code; the others are in the
  [n8n 3.0 list](https://docs.n8n.io/changelog/v30-breaking-changes). Self-installed community nodes are no longer loaded either.
- Python in a Code node: does not run in v2.0.0. Later versions have a runner for it (section 6), but with native Python: `_input` and dot access
  are gone, imports are off. Rewrite it for [native Python](https://docs.n8n.io/integrations/builtin/core-nodes/n8n-nodes-base.code) or in JavaScript.
- Slack Trigger: add the signing secret to the Slack credential first.
- Values from `$env`: put them into a credential or into the workflow.

**1. Backup with the old version.** It is the only way back: the new versions change their databases, and the old ones may not read them.

```bash
sudo make backup
cp -p .env .env.v1.2.0               # step 2 deletes two lines that the old version needs
ls backups/vaultwarden-2*.tar backups/n8n-2*.tar     # the newest of each is the way back; deleted after 7 days, then only offsite
```

**2. New version.**

```bash
git pull
make update
sed -i '/^TRAEFIK_DASHBOARD_HOST=/d; /^ACME_EMAIL=/d' .env   # gone; health-alert.sh would report the old host as down
docker compose restart traefik       # reads its static config only at the start
make vault-admin-off                 # /admin only while you invite users
```

**3. Host.** Safe to run again.

```bash
# fail2ban: the dashboard jail is gone, n8n and sshd have one
sudo rm -f /etc/fail2ban/filter.d/traefik-dashboard.conf /etc/fail2ban/jail.d/traefik-dashboard.conf
sudo cp fail2ban/filter.d/traefik-*.conf /etc/fail2ban/filter.d/
sudo cp fail2ban/jail.d/*.conf /etc/fail2ban/jail.d/
sudo sed -i "s#/path/to/eigenstack#$PWD#" /etc/fail2ban/jail.d/traefik-*.conf
sudo systemctl restart fail2ban
sudo chmod 755 backups logs logs/traefik               # logrotate skips folders that a group may write to
sudo rm -f /etc/logrotate.d/traefik-access             # replaced by /etc/logrotate.d/eigenstack, next step
sudo systemctl enable --now apt-daily.timer            # off in some provider images: then no update is ever found
docker network rm eigen-web 2>/dev/null || true        # no longer used
```

**4. Cron and log rotation:** the blocks in [host-setup.md §7](host-setup.md#7-scheduled-jobs-root-cron) and
[§8](host-setup.md#8-log-rotation). If you added IPs to `ignoreip` in a jail, add them again.

**5. Check.** A new backup comes before the restore test: the new version names its archives differently.

```bash
make smoke
sudo make backup && sudo make restore-test
sudo make host-audit
docker compose logs n8n | grep 'cannot run on this instance'      # no output = every published workflow has its nodes
```

Run each workflow once and look at *Executions* in n8n: only that shows whether your own workflows still do what they should.

v1.2.0 had no rules for the host itself. What `host-audit` finds in SSH, firewall and updates is explained in
[host-setup.md §2–§4](host-setup.md#2-ssh-keys-only-no-root). The dashboard is reached through an SSH tunnel: README "Traefik dashboard".

### Back to v1.2.0

Tested with the backup of step 1: data, both logins, the n8n credentials and the workflow are there again. **Everything entered since that backup is
lost**; note new passwords first. The images are downloaded again, so plan ten minutes.

```bash
docker compose down
git checkout v1.2.0
cp -p .env.v1.2.0 .env
for s in vaultwarden n8n; do
  archive=$(ls backups/$s-2*.tar | tail -1)
  [ -n "$archive" ] && docker volume rm eigenstack_$s-data && docker compose create $s &&
    docker run --rm -v eigenstack_$s-data:/data -v "$PWD/backups":/in:ro alpine:3 tar xf "/in/${archive#backups/}" -C /data
done
make up
```

Then log in to both and run one workflow; v1.2.0 has no `make smoke`. Without `.env.v1.2.0`: keep `.env` and add the lines `TRAEFIK_DASHBOARD_HOST=…`
and `ACME_EMAIL=…` again. Once you are sure to stay on the new version, delete `.env.v1.2.0`: it holds all secrets.

If step 4 was already done, delete the lines with `backup.sh db` and `backup.sh test` in `sudo crontab -e`: the old script ignores the word
behind its name and would stop the services for a full backup every hour. The rest of steps 3 and 4 can stay, except that the public dashboard
of v1.2.0 has no fail2ban jail then: copy both `traefik-dashboard.conf` back as described in `docs/fail2ban.md` of v1.2.0.
Next attempt: `git checkout main`, then from step 1.

## 6. From v2.0.0: the n8n runner

New container `n8n-runner` for the code in n8n Code nodes. n8n and the runner share a secret, `N8N_RUNNERS_AUTH_TOKEN`. `make update` adds it to
`.env` if it is missing, so the normal update is enough:

```bash
sudo make backup
git pull
make update          # prints: N8N_RUNNERS_AUTH_TOKEN added to .env
make smoke           # n8n-runner must be healthy
```

- **`n8n-runner` is not healthy:** n8n does not accept its token, usually because the stack was started with `docker compose up -d` instead of
  `make`. Run `make update`. Without a token n8n keeps working and runs JavaScript itself, as before; Python fails.
- **The runner is stopped:** workflows with a Code node fail after one minute, all others run. `health-alert.sh` reports it.
- **Back:** `docker compose down && git checkout v2.0.0 && make up`. The data stays: n8n has the same version, and the extra line in `.env` does no harm.
- The runner may use up to 512 MB of RAM (about 90 MB after a small script).
- Finished executions were deleted after 14 days before, too: that is the default of n8n. It is now written down and can be changed with
  `EXECUTIONS_DATA_MAX_AGE` in `.env` (hours), then `make up`.
