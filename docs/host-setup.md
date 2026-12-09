# Host setup — Ubuntu 24.04 baseline

Everything the stack expects **outside** Docker. Run once on a fresh VPS, then keep it as the reference.
Commands are copy-paste ready: run them **from the repo directory** as your admin user — paths and the
user name are filled in from `$PWD` and `$(id -un)`. `<admin>` below = the account you create in §1.
Each section ends with a check; the reference VPS state (2026-12-09) is noted where it matters.
`sudo make host-audit` runs all of these checks at once (read-only; ✅/❌ per item, exit 1 on any ❌).

## 1. Admin user and Docker

```bash
adduser <admin> && usermod -aG sudo <admin>            # as root, once; then work as <admin>, never as root
curl -fsSL https://get.docker.com | sudo sh             # Docker Engine + Compose v2
sudo usermod -aG docker "$(id -un)"                    # log out/in afterwards
git clone https://github.com/serg-markovich/eigenstack.git && cd eigenstack
```

> Clone over **HTTPS** and keep it that way: the repo is public and the server only ever runs `git pull`, so no GitHub
> credential (SSH key, token, deploy key) has to live on the VPS. Check: `git remote -v` shows `https://`.
> Push from your own machine, never from the server. If you ever need a push from the VPS, create a dedicated deploy key
> for this repository only and document why.

> Membership in the `docker` group is **root-equivalent**. Keep it to admin accounts only.
> Check: `getent group docker` — every member listed must be intentional. `make host-audit` also lists every account with a login
> shell, its SSH key fingerprints, and warns about accounts without sudo (leftover CI/deploy users) — remove them:
> `gpasswd -d <user> docker; usermod -L -s /usr/sbin/nologin <user>`, later `userdel -r <user>`.

## 2. SSH: keys only, no root

Copy your key first (`ssh-copy-id`), confirm key login works, then:

```bash
sudo tee /etc/ssh/sshd_config.d/10-eigenstack.conf >/dev/null <<'CONF'
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
X11Forwarding no
CONF
sudo sshd -t && sudo systemctl reload ssh
```

Keep the current session open and test a **new** login before closing it.
Check: `sudo sshd -T | grep -E 'permitrootlogin|passwordauthentication|x11forwarding'` → `no` / `no` / `no`.

## 3. Firewall (UFW) — and its Docker caveat

```bash
sudo ufw default deny incoming && sudo ufw default allow outgoing
sudo ufw allow 22/tcp && sudo ufw allow 80/tcp && sudo ufw allow 443/tcp
sudo ufw enable
```

> **UFW does not protect Docker-published ports.** Docker DNATs published ports through `FORWARD`,
> bypassing UFW's `INPUT` rules. Rules of this stack: only Traefik publishes ports (80/443);
> every other service has **no `ports:`** and is reached via the `eigen-web` network. The same reason
> makes fail2ban ban in `DOCKER-USER` (see [fail2ban.md](fail2ban.md)).

Check: `sudo ufw status verbose`; `docker ps --format '{{.Names}} {{.Ports}}'` → only Traefik shows `0.0.0.0:`.
`make host-audit` also fails on any public listener other than 22/80/443 (`ss -tlnH`; loopback listeners such as a local MTA are fine).

## 4. Automatic security updates

```bash
sudo apt install -y unattended-upgrades
sudo dpkg-reconfigure -plow unattended-upgrades      # answer "Yes" → writes 20auto-upgrades
```

Run `sudo apt update && sudo apt upgrade` once now: unattended-upgrades only handles new updates, not a backlog.
A Docker/containerd upgrade restarts the daemon (containers come back by themselves, ~1 min downtime); when asked about a
modified `sshd_config`, keep the local version.
Security patches install daily; no automatic reboot by default. Containers use `restart: unless-stopped`,
so a manual reboot brings the stack back by itself.
Check: `make host-audit` warns about a pending reboot and upgradable packages. `cat /etc/apt/apt.conf.d/20auto-upgrades` (both values `"1"`); `sudo unattended-upgrade --dry-run -d | tail -3`.

## 5. fail2ban

```bash
sudo apt install -y fail2ban
sudo cp fail2ban/filter.d/traefik-*.conf /etc/fail2ban/filter.d/
sudo cp fail2ban/jail.d/*.conf /etc/fail2ban/jail.d/
sudo sed -i "s#/path/to/eigenstack#$PWD#" /etc/fail2ban/jail.d/traefik-*.conf
sudo systemctl restart fail2ban
```

`jail.d/sshd.conf` switches Ubuntu's stock `[sshd]` jail from the nftables action (fails on some hosts,
e.g. OpenVZ) to iptables on `INPUT`. Details, live test and test-ban: [fail2ban.md](fail2ban.md).
Check: `sudo fail2ban-client status` → `sshd, traefik-dashboard, traefik-vaultwarden`.

## 6. Secrets outside the repo

```bash
sudo install -d -m 700 /etc/eigenstack
sudo install -m 600 /dev/null /etc/eigenstack/restic.env   # B2 + restic password + HEALTHCHECKS_URL (backup) + HEALTHCHECKS_RESTORE_URL (restore test)
sudo install -m 600 /dev/null /etc/eigenstack/alert.env    # TG_BOT_TOKEN, TG_CHAT_ID, HEALTHCHECKS_URL (host check)
```

Contents: see README "Offsite" and "Monitoring". `.env` in the repo holds the app secrets and is never committed.
Check: `sudo stat -c '%a %U' /etc/eigenstack /etc/eigenstack/*` → `700 root`, `600 root`. `make host-audit` also fails on any
stray `*.env` copy inside the repo directory (accidental-commit risk) and on a repo `.env` that is not `600`.
It also checks that the expected variable names are set in `restic.env` / `alert.env` (names only; values are never read).

## 7. Scheduled jobs (root cron)

All jobs need root (they read `/etc/eigenstack/*` and write root-owned `logs/`):

```bash
{ sudo crontab -l 2>/dev/null | grep -v eigenstack/scripts/
  echo "0 3 * * *    /bin/bash $PWD/scripts/backup.sh >> $PWD/backups/backup.log 2>&1"
  echo "0 4 1 * *    /bin/bash $PWD/scripts/backup.sh test >> $PWD/backups/backup.log 2>&1"
  echo "*/10 * * * * /bin/bash $PWD/scripts/health-alert.sh >> $PWD/logs/alert.log 2>&1"
} | sudo crontab -
```
Re-running is safe: old eigenstack lines are replaced, other root jobs are kept.

Check: `sudo crontab -l | grep eigenstack` → three lines; `crontab -l` (user) has no eigenstack jobs.

## 8. Log rotation

```bash
sed -e "s#/path/to/eigenstack#$PWD#g" -e "s#YOUR_USER#$(id -un)#g" scripts/logrotate-eigenstack.conf \
  | sudo tee /etc/logrotate.d/eigenstack >/dev/null
sudo logrotate -d /etc/logrotate.d/eigenstack 2>&1 | grep -iE 'error|considering'
```

If an older `/etc/logrotate.d/traefik-access` exists, delete it (same file in two configs = logrotate error).
Container logs are rotated by Docker (`x-logging` in compose); `make update` prunes unused images.

## 9. Timezone (optional)

Match the host to `TZ` in `.env`, so fail2ban stops warning about "log entry 1h after the current time":

```bash
sudo timedatectl set-timezone Europe/Berlin && sudo systemctl restart fail2ban
```

## 10. Deploys: manual by design

Updates are pulled by hand: `git pull`, review, `sudo make backup`, `make update`. Auto-deploy from GitHub Actions
(push to `main` → SSH into the VPS) is possible but **not recommended** here:

- The CI key must log in as a user that can run Docker. `docker` group = root-equivalent, so a leaked secret,
  a compromised third-party action or a bad workflow change means full control of the server.
- The runner connects from changing cloud IPs, so SSH has to stay open to the world (more brute-force noise).
- Nothing takes a backup before a risky bump (e.g. an n8n major) or checks health afterwards.
- A public repo makes workflow mistakes visible to everyone.

If you still want it: dedicated non-admin user, key restricted in `authorized_keys` with `command="..."` to one
deploy script, no `docker` group membership beyond what that script needs (prefer a socket-proxy-style limited API),
secret scoped to a protected `production` environment with required reviewer, `make backup` before `make update`.
A lighter alternative is a timer on the VPS that only **notifies** (Telegram) about new commits on `main`.
Remove stale CI users and keys: `getent group docker`, `~/.ssh/authorized_keys` of every account.

## Reference VPS state (2026-12-09)

| Item | State |
|---|---|
| SSH keys-only, no root login | ✅ |
| UFW active | ✅ |
| `/etc/eigenstack` 700 root | ✅ |
| Root cron (backup, health), logrotate | ✅ |
| unattended-upgrades | ✅ |
| fail2ban `sshd` jail (iptables) | ✅ |
| `X11Forwarding no` | ✅ |
| `docker` group | ✅ admin only (a leftover unused CI account was removed) |
| Upgrades / public ports | ✅ no pending updates; only 22/80/443 listen publicly (`exim4` on loopback; unused `apache2`/`bind9` installed but off) |
| Host timezone | UTC (optional, section 9) |
