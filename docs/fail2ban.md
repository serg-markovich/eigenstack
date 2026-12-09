# fail2ban — brute-force protection

Host-level (not in Docker). Two jails read the Traefik JSON access log:
- `traefik-dashboard` — repeated 401s on the dashboard.
- `traefik-vaultwarden` — repeated failed logins (`POST /identity/connect/token` → 400).

## Install

```bash
sudo apt update && sudo apt install fail2ban
sudo cp fail2ban/filter.d/traefik-*.conf /etc/fail2ban/filter.d/
sudo cp fail2ban/jail.d/*.conf /etc/fail2ban/jail.d/   # traefik-* jails + sshd override (iptables instead of nftables)
```

## Configure the jail

Edit `logpath` in **both** `/etc/fail2ban/jail.d/traefik-dashboard.conf` and `traefik-vaultwarden.conf`:

```text
logpath = /path/to/eigenstack/logs/traefik/access.log   # real path — or run from the repo dir:
#   sudo sed -i "s#/path/to/eigenstack#$PWD#" /etc/fail2ban/jail.d/traefik-*.conf
backend = auto
```

- `backend = auto` — fail2ban polls the file. Required: Ubuntu's default `systemd` backend only reads journald, and the access log is a plain file.
- Optional: `ignoreip = 127.0.0.1/8 ::1 <your-ip>` to avoid self-lockout.

## Why `chain = DOCKER-USER`

Traffic to Docker-published ports (80/443) is DNAT'ed and routed through the `FORWARD` chain, never `INPUT`. Ubuntu's default `banaction = nftables` (from `defaults-debian.conf`) and the plain iptables default (`chain = INPUT`) therefore ban **nothing** for container traffic — the jail counts failures and reports bans, but the IP keeps connecting. (On the reference VPS the stock nftables action additionally failed outright: `add rule inet f2b-table ... @addr-set-...` → `No such file or directory`, logged as `Failed to execute ban`.) The jails here override this with `banaction = iptables-multiport` + `chain = DOCKER-USER`, which Docker evaluates first for forwarded packets.

Good to know:
- The `f2b-<jail>` chain and its `DOCKER-USER` jump are created **lazily, on the first ban**. Right after start `iptables -S | grep f2b` is empty — that is normal. Prove the mechanism with a harmless test ban (see below).
- A ban blocks the IP on ports 80/443 for **all** hosts (dashboard, vault, n8n), whichever jail triggered it.
- Traefik logs in its container's `TZ`; if the host is in another timezone fail2ban warns `Detected a log entry 1h after the current time` but still counts the entry. Silence it with `timedatectl set-timezone <TZ>` on the host.

## Start and verify

```bash
sudo systemctl enable --now fail2ban      # after changes: sudo fail2ban-client reload (or restart)
sudo fail2ban-client status traefik-dashboard
sudo fail2ban-client status traefik-vaultwarden
sudo iptables -S DOCKER-USER              # after the first ban: -A DOCKER-USER -p tcp -m multiport --dports 80,443 -j f2b-traefik-*
```

Mechanism check without waiting for an attacker (203.0.113.9 is a documentation address, nobody owns it):

```bash
sudo fail2ban-client set traefik-dashboard banip 203.0.113.9
sudo iptables -S f2b-traefik-dashboard    # expect: -s 203.0.113.9/32 -j REJECT
sudo fail2ban-client set traefik-dashboard unbanip 203.0.113.9
```

Report fields: `Total failed` = matched events; `Total banned` = bans applied (not proof that traffic is blocked — see live test). Defaults: 5 failures in 10 min → 1 h ban.

## How matching works

- Filter parses the Traefik **JSON** access log. Preconditions (both set in `traefik/traefik.yml`): `accessLog.format: json` and `accessLog.addInternals: true` — without `addInternals` the dashboard router's 401s are not logged.
- Dashboard `failregex`: `ClientHost` + `DownstreamStatus: 401` + `RouterName: dashboard@docker`. A 401 from any other router does **not** match.
- Vaultwarden `failregex`: `ClientHost` + `DownstreamStatus: 400` + `POST /identity/connect/token` + `RouterName: vaultwarden@docker` (wrong password).

## Test the filters manually

```bash
sudo fail2ban-regex ~/eigenstack/logs/traefik/access.log /etc/fail2ban/filter.d/traefik-dashboard.conf
sudo fail2ban-regex ~/eigenstack/logs/traefik/access.log /etc/fail2ban/filter.d/traefik-vaultwarden.conf
```

Expect matches only for the respective router's lines. Run this after Traefik/fail2ban config changes.

## Live test (proves the ban actually blocks)

From a **different IP** (phone on mobile data, not your own host):
1. Enter 6 wrong passwords on the dashboard (basic-auth prompt) — or 6 wrong logins on the Vaultwarden login page.
2. On the server: the IP appears in `sudo fail2ban-client status <jail>` under `Banned IP list` and in `sudo iptables -S f2b-<jail>`.
3. Reload the page from the phone: it must **hang / time out**. Seeing the login prompt or a 401 again means the ban is not effective.
4. Unban: `sudo fail2ban-client set <jail> unbanip <ip>`.

Note: Vaultwarden also rate-limits logins itself, so test the Vaultwarden jail with 6+ attempts, not 5.

## Extending

New internet-facing service with its own login → copy the filter, change `RouterName` to `<service>@docker`, add a jail with the same `logpath`. Keep one jail per router so ban counters don't mix.
