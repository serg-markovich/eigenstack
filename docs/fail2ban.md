# fail2ban — dashboard brute-force protection

Host-level (not in Docker). Bans IPs that hit the Traefik dashboard with repeated 401s.

## Install

```bash
sudo apt update && sudo apt install fail2ban
sudo cp fail2ban/filter.d/traefik-dashboard.conf /etc/fail2ban/filter.d/
sudo cp fail2ban/jail.d/traefik-dashboard.conf /etc/fail2ban/jail.d/
```

## Configure the jail

Edit `/etc/fail2ban/jail.d/traefik-dashboard.conf`:

```text
logpath = /home/serg/eigenstack/logs/traefik/access.log
backend = auto
```

- `backend = auto` — fail2ban polls the file. Required: Ubuntu's default `systemd` backend only reads journald, and the access log is a plain file.
- Optional: `ignoreip = 127.0.0.1/8 ::1 <your-ip>` to avoid self-lockout.

## Start and verify

```bash
sudo systemctl enable --now fail2ban
sudo fail2ban-client status traefik-dashboard
```

Report fields: `Total failed` = matched 401 events; `Total banned` = bans applied. Defaults: 5 failures in 10 min → 1 h ban.

## How matching works

- Filter parses the Traefik **JSON** access log. Preconditions (both set in `traefik/traefik.yml`): `accessLog.format: json` and `accessLog.addInternals: true` — without `addInternals` the dashboard router's 401s are not logged.
- `failregex` matches: `ClientHost` + `DownstreamStatus: 401` + `RouterName: dashboard@docker`. A 401 from any other router (e.g. `vaultwarden@docker`) does **not** match.

## Test the filter manually

```bash
sudo fail2ban-regex ~/eigenstack/logs/traefik/access.log /etc/fail2ban/filter.d/traefik-dashboard.conf
```

Expect matches only for `dashboard@docker` 401 lines. Run this after Traefik/fail2ban config changes.

## Extending

New internet-facing service with its own login → copy the filter, change `RouterName` to `<service>@docker`, add a jail with the same `logpath`. Keep one jail per router so ban counters don't mix.
