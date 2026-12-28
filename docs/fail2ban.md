# fail2ban — brute-force protection

Host-level (not in Docker). Two jails read the Traefik JSON access log:
- `traefik-vaultwarden` — repeated failed logins (`POST /identity/connect/token` → 400).
- `traefik-n8n` — repeated failed logins (`POST /rest/login` → 401).

Install: [host-setup.md §5](host-setup.md#5-fail2ban). Two settings of the Traefik jails:

- `backend = auto`: fail2ban polls the file. Ubuntu's default `systemd` backend only reads journald.
- Optional: `ignoreip = 127.0.0.1/8 ::1 <your-ip>`, so that you do not lock yourself out.

## Why `chain = DOCKER-USER`

Traffic to Docker-published ports (80/443) is DNAT'ed and routed through the `FORWARD` chain, never `INPUT`. Ubuntu's default `banaction = nftables` (from `defaults-debian.conf`) and the plain iptables default (`chain = INPUT`) therefore ban **nothing** for container traffic — the jail counts failures and reports bans, but the IP keeps connecting. The jails here override this with `banaction = iptables-multiport` + `chain = DOCKER-USER`, which Docker evaluates first for forwarded packets.

Good to know:
- The `f2b-<jail>` chain and its `DOCKER-USER` jump are created **lazily, on the first ban**. Right after start `iptables -S | grep f2b` is empty — that is normal. Prove the mechanism with a harmless test ban (see below).
- A ban blocks the IP on ports 80/443 for **all** hosts (vault, n8n), whichever jail triggered it.
- Traefik logs in its container's `TZ`; if the host is in another timezone fail2ban warns `Detected a log entry 1h after the current time` but still counts the entry. Silence it with `timedatectl set-timezone <TZ>` on the host.

## Start and verify

```bash
sudo systemctl enable --now fail2ban      # after changes: sudo fail2ban-client reload (or restart)
sudo fail2ban-client status traefik-n8n
sudo fail2ban-client status traefik-vaultwarden
sudo iptables -S DOCKER-USER              # after the first ban: -A DOCKER-USER -p tcp -m multiport --dports 80,443 -j f2b-traefik-*
```

Mechanism check without waiting for an attacker (203.0.113.9 is a documentation address, nobody owns it):

```bash
sudo fail2ban-client set traefik-n8n banip 203.0.113.9
sudo iptables -S f2b-traefik-n8n    # expect: -s 203.0.113.9/32 -j REJECT
sudo fail2ban-client set traefik-n8n unbanip 203.0.113.9
```

Report fields: `Total failed` = matched events; `Total banned` = bans applied (not proof that traffic is blocked — see live test). Defaults: 5 failures in 10 min → 1 h ban.

## How matching works

- Filter parses the Traefik **JSON** access log. Precondition: `accessLog.format: json` in `traefik/traefik.yml`.
- n8n `failregex`: `ClientHost` + `DownstreamStatus: 401` + `POST /rest/login` + `RouterName: n8n@docker`. The editor itself asks `GET /rest/login` and gets a 401 before every login; that does **not** match.
- Vaultwarden `failregex`: `ClientHost` + `DownstreamStatus: 400` + `POST /identity/connect/token` + `RouterName: vaultwarden@docker` (wrong password).

## Test the filters manually

```bash
sudo fail2ban-regex ~/eigenstack/logs/traefik/access.log /etc/fail2ban/filter.d/traefik-n8n.conf
sudo fail2ban-regex ~/eigenstack/logs/traefik/access.log /etc/fail2ban/filter.d/traefik-vaultwarden.conf
```

Expect matches only for the respective router's lines. Run this after Traefik/fail2ban config changes.

## Live test (proves the ban actually blocks)

From a **different IP** (phone on mobile data, not your own host):
1. Enter 6 wrong logins on the n8n or the Vaultwarden login page.
2. On the server: the IP appears in `sudo fail2ban-client status <jail>` under `Banned IP list` and in `sudo iptables -S f2b-<jail>`.
3. Reload the page from the phone: it must **hang / time out**. Seeing the login page again means the ban is not effective.
4. Unban: `sudo fail2ban-client set <jail> unbanip <ip>`.

Note: Vaultwarden also rate-limits logins itself, so test the Vaultwarden jail with 6+ attempts, not 5.

## Extending

New internet-facing service with its own login → copy the filter, change `RouterName` to `<service>@docker`, add a jail with the same `logpath`. Keep one jail per router so ban counters don't mix.
