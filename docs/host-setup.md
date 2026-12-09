# Host setup — Ubuntu 24.04 baseline

Everything the stack expects **outside** Docker. Run once on a fresh VPS, then keep it as the reference.
Each section ends with a check; the reference VPS state (2026-12-09) is noted where it matters.

## 1. Admin user and Docker

```bash
sudo adduser serg && sudo usermod -aG sudo serg      # work as a normal user, never as root
curl -fsSL https://get.docker.com | sudo sh            # Docker Engine + Compose v2
sudo usermod -aG docker serg                           # log out/in afterwards
git clone https://github.com/serg-markovich/eigenstack.git ~/eigenstack
```

> Membership in the `docker` group is **root-equivalent**. Keep it to admin accounts only.
> Check: `getent group docker` — every member listed must be intentional.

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

## 4. Automatic security updates

```bash
sudo apt install -y unattended-upgrades
sudo dpkg-reconfigure -plow unattended-upgrades      # answer "Yes" → writes 20auto-upgrades
```

Security patches install daily; no automatic reboot by default. Containers use `restart: unless-stopped`,
so a manual reboot brings the stack back by itself.
Check: `cat /etc/apt/apt.conf.d/20auto-upgrades` (both values `"1"`); `sudo unattended-upgrade --dry-run -d | tail -3`.

## 5. fail2ban

```bash
sudo apt install -y fail2ban
sudo cp ~/eigenstack/fail2ban/filter.d/traefik-*.conf /etc/fail2ban/filter.d/
sudo cp ~/eigenstack/fail2ban/jail.d/*.conf /etc/fail2ban/jail.d/
sudo sed -i "s#/path/to/eigenstack#$HOME/eigenstack#" /etc/fail2ban/jail.d/traefik-*.conf
sudo systemctl restart fail2ban
```

`jail.d/sshd.conf` switches Ubuntu's stock `[sshd]` jail from the nftables action (fails on some hosts,
e.g. OpenVZ) to iptables on `INPUT`. Details, live test and test-ban: [fail2ban.md](fail2ban.md).
Check: `sudo fail2ban-client status` → `sshd, traefik-dashboard, traefik-vaultwarden`.

## 6. Secrets outside the repo

```bash
sudo install -d -m 700 /etc/eigenstack
sudo install -m 600 /dev/null /etc/eigenstack/restic.env   # B2 + restic password + HEALTHCHECKS_URL (backup check)
sudo install -m 600 /dev/null /etc/eigenstack/alert.env    # TG_BOT_TOKEN, TG_CHAT_ID, HEALTHCHECKS_URL (host check)
```

Contents: see README "Offsite" and "Monitoring". `.env` in the repo holds the app secrets and is never committed.
Check: `sudo stat -c '%a %U' /etc/eigenstack /etc/eigenstack/*` → `700 root`, `600 root`.

## 7. Scheduled jobs (root cron)

Both jobs need root (they read `/etc/eigenstack/*` and write root-owned `logs/`):

```bash
sudo crontab -e
0 3 * * *    /bin/bash /home/serg/eigenstack/scripts/backup.sh >> /home/serg/eigenstack/backups/backup.log 2>&1
*/10 * * * * /bin/bash /home/serg/eigenstack/scripts/health-alert.sh >> /home/serg/eigenstack/logs/alert.log 2>&1
```

Check: `sudo crontab -l | grep eigenstack` → two lines; `crontab -l` (user) has no eigenstack jobs.

## 8. Log rotation

```bash
sudo cp ~/eigenstack/scripts/logrotate-eigenstack.conf /etc/logrotate.d/eigenstack
sudo logrotate -d /etc/logrotate.d/eigenstack 2>&1 | grep -iE 'error|considering'
```

Container logs are rotated by Docker (`x-logging` in compose); `make update` prunes unused images.

## 9. Timezone (optional)

Match the host to `TZ` in `.env`, so fail2ban stops warning about "log entry 1h after the current time":

```bash
sudo timedatectl set-timezone Europe/Berlin && sudo systemctl restart fail2ban
```

## Reference VPS state (2026-12-09)

| Item | State |
|---|---|
| SSH keys-only, no root login | ✅ |
| UFW active | ✅ |
| `/etc/eigenstack` 700 root | ✅ |
| Root cron (backup, health), logrotate | ✅ |
| unattended-upgrades | ❌ not installed → section 4 |
| fail2ban `sshd` jail | ⚠️ stock nftables action → section 5 override |
| `X11Forwarding` | ⚠️ `yes` → section 2 |
| `docker` group | ⚠️ one extra account besides the admin → verify it is intended (section 1) |
| Host timezone | UTC (optional, section 9) |
