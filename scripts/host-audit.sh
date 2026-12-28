#!/usr/bin/env bash
# Host audit: verifies every "Check:" line of docs/host-setup.md. Read-only.
# Run as root:  sudo make host-audit   (or: sudo bash scripts/host-audit.sh)
# Output: ✅ ok / ❌ fail / ⚠️ needs a human look (warnings never fail the run).
# Exit code: 1 if any ❌, else 0.
set -uo pipefail

STACK_DIR="${STACK_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
SECRETS_DIR="${SECRETS_DIR:-/etc/eigenstack}"
fails=0
warns=0

ok()   { echo "✅ $1"; }
bad()  { echo "❌ $1"; fails=$((fails + 1)); }
warn() { echo "⚠️  $1"; warns=$((warns + 1)); }
section() { echo; echo "== $1"; }
have() { command -v "$1" >/dev/null 2>&1; }

if [ "$(id -u)" -ne 0 ] && [ -z "${HOST_AUDIT_ALLOW_NONROOT:-}" ]; then
    echo "Run as root: sudo make host-audit" >&2
    exit 2
fi

# --- 1. Accounts, SSH keys, docker group -------------------------------------
section "1. Accounts and Docker group (docker = root-equivalent)"
sudo_members=$(getent group sudo | cut -d: -f4)
while IFS=: read -r user _ uid _ _ home shell; do
    case "$shell" in */nologin|*/false|"") continue ;; esac
    [ "$uid" -ge 1000 ] || continue   # root login is covered by the sshd checks
    keys=0; ak="$home/.ssh/authorized_keys"
    if [ -r "$ak" ]; then
        keys=$(ssh-keygen -lf "$ak" 2>/dev/null | wc -l)
        ssh-keygen -lf "$ak" 2>/dev/null | awk -v u="$user" '{print "   key " u ": " $2 " " $3}'
    fi
    if [[ ",$sudo_members," == *",$user,"* ]]; then
        ok "account $user: admin (sudo), $keys SSH key(s)"
    else
        warn "account $user has a login shell but no sudo ($keys SSH key(s)) — still needed? (gpasswd -d $user docker; usermod -L -s /usr/sbin/nologin $user)"
    fi
done < <(getent passwd)
members=$(getent group docker | cut -d: -f4)
if [ -z "$members" ]; then
    warn "docker group is empty or missing"
else
    bad_members=""
    for m in ${members//,/ }; do
        [[ ",$sudo_members," == *",$m,"* ]] || bad_members="$bad_members $m"
    done
    if [ -z "$bad_members" ]; then ok "docker group members are all admins: $members"; else warn "docker group has non-sudo member(s):$bad_members"; fi
fi

# --- 2. sshd -----------------------------------------------------------------
section "2. SSH: keys only, no root"
if have sshd; then
    sshd_conf=$(sshd -T 2>/dev/null)
    for pair in permitrootlogin passwordauthentication kbdinteractiveauthentication x11forwarding; do
        val=$(awk -v k="$pair" '$1 == k {print $2}' <<<"$sshd_conf")
        if [ "$val" = "no" ]; then ok "sshd $pair no"; else bad "sshd $pair = '${val:-unset}' (want no)"; fi
    done
else
    bad "sshd not found"
fi

# --- 3. UFW + published ports ------------------------------------------------
section "3. Firewall and published ports"
if have ufw; then
    ufw_out=$(ufw status verbose 2>/dev/null)
    if grep -q '^Status: active' <<<"$ufw_out"; then ok "UFW active"; else bad "UFW not active"; fi
    if grep -qE '^Default: deny \(incoming\)' <<<"$ufw_out"; then ok "UFW default deny incoming"; else bad "UFW default incoming is not deny"; fi
    for p in 22 80 443; do
        if grep -qE "^$p/tcp +ALLOW IN" <<<"$ufw_out"; then ok "UFW allows $p/tcp"; else bad "UFW does not allow $p/tcp"; fi
    done
else
    bad "ufw not installed"
fi
if have docker; then
    # Only Traefik may publish ports on the host (UFW does not cover Docker-published ports).
    exposed=$(docker ps --format '{{.Names}}	{{.Ports}}' 2>/dev/null \
        | awk -F'\t' '$2 ~ /(0\.0\.0\.0|\[?::\]?):[0-9]+->/ && $1 !~ /traefik/ {print $1}')
    if [ -z "$exposed" ]; then ok "only Traefik publishes ports"; else bad "non-Traefik container publishes ports: $(tr '\n' ' ' <<<"$exposed")"; fi
else
    bad "docker not found"
fi

if have ss; then
    # Anything reachable from outside must be SSH or Traefik; loopback listeners (e.g. local MTA) are fine.
    public=$(ss -tlnH 2>/dev/null | awk '{print $4}' | grep -vE '^(127\.|\[::1\]|::1)' \
        | sed -E 's/.*:([0-9]+)$/\1/' | sort -un | grep -vxE '22|80|443')
    if [ -z "$public" ]; then ok "only 22/80/443 listen on public interfaces"; else bad "unexpected public listener port(s): $(tr '\n' ' ' <<<"$public")"; fi
else
    warn "ss not found, listening ports not checked"
fi

# --- 4. unattended-upgrades --------------------------------------------------
section "4. Automatic security updates"
if grep -q '^Status: install ok installed' <<<"$(dpkg -s unattended-upgrades 2>/dev/null)"; then
    ok "unattended-upgrades installed"
    auto=/etc/apt/apt.conf.d/20auto-upgrades
    if [ -r "$auto" ] \
        && grep -qE 'Update-Package-Lists[[:space:]]+"1"' "$auto" \
        && grep -qE 'Unattended-Upgrade[[:space:]]+"1"' "$auto"; then
        ok "20auto-upgrades enables daily upgrades"
    else
        bad "$auto missing or values not \"1\" (dpkg-reconfigure -plow unattended-upgrades)"
    fi
    # Some provider images switch this timer off: then the lists never change and "no pending updates" below is worthless
    if systemctl is-active --quiet apt-daily.timer; then ok "apt-daily.timer fetches the package lists"
    else bad "apt-daily.timer is off, no new updates are found (sudo systemctl enable --now apt-daily.timer)"; fi
else
    bad "unattended-upgrades not installed"
fi

section "4b. Pending updates and reboot"
if [ -f /var/run/reboot-required ]; then warn "reboot required (/var/run/reboot-required)"; else ok "no reboot pending"; fi
pending=$(apt-get -s upgrade 2>/dev/null | grep -c '^Inst')
if [ "$pending" -gt 0 ]; then warn "$pending package(s) upgradable (sudo apt upgrade)"; else ok "no pending package updates"; fi

# --- 5. fail2ban -------------------------------------------------------------
section "5. fail2ban"
if have fail2ban-client && fail2ban-client ping >/dev/null 2>&1; then
    ok "fail2ban running"
    status=$(fail2ban-client status 2>/dev/null)
    # a jail is needed for every chosen service with a login filter (fail2ban/filter.d); all of them if the choice is unreadable
    services=$(cd "$STACK_DIR" && docker compose config --services 2>/dev/null)
    jails=(sshd)
    for jail in vaultwarden n8n; do
        if [ -z "$services" ] || grep -qx "$jail" <<<"$services"; then jails+=("traefik-$jail"); fi
    done
    for jail in "${jails[@]}"; do
        if grep -qE "Jail list:.*(^|[[:space:],])$jail([[:space:],]|$)" <<<"$status"; then
            ok "jail $jail loaded"
            actions=$(fail2ban-client get "$jail" actions 2>/dev/null)
            if grep -qi 'nftables' <<<"$actions"; then
                bad "jail $jail uses an nftables action (want iptables; see docs/fail2ban.md)"
            elif grep -qi 'iptables' <<<"$actions"; then
                ok "jail $jail action: iptables"
            else
                warn "jail $jail actions not recognised: $(tr '\n' ' ' <<<"$actions")"
            fi
        else
            bad "jail $jail not loaded"
        fi
    done
else
    bad "fail2ban not installed or not running"
fi

# --- 6. secrets --------------------------------------------------------------
section "6. Secrets outside the repo"
if [ -d "$SECRETS_DIR" ]; then
    got=$(stat -c '%a %U' "$SECRETS_DIR")
    if [ "$got" = "700 root" ]; then ok "$SECRETS_DIR 700 root"; else bad "$SECRETS_DIR is '$got' (want 700 root)"; fi
    for f in "$SECRETS_DIR"/*; do
        [ -e "$f" ] || continue
        got=$(stat -c '%a %U' "$f")
        if [ "$got" = "600 root" ]; then ok "$(basename "$f") 600 root"; else bad "$(basename "$f") is '$got' (want 600 root)"; fi
    done
else
    bad "$SECRETS_DIR missing"
fi
# Variable NAMES only (values are never read or printed). Missing core backup vars would break offsite silently.
has_var() { grep -qE "^[[:space:]]*(export[[:space:]]+)?$2=.+" "$1" 2>/dev/null; }
if [ -r "$SECRETS_DIR/restic.env" ]; then
    for v in RESTIC_REPOSITORY RESTIC_PASSWORD; do
        if has_var "$SECRETS_DIR/restic.env" "$v"; then ok "restic.env sets $v"; else bad "restic.env does not set $v"; fi
    done
    for v in HEALTHCHECKS_URL HEALTHCHECKS_RESTORE_URL; do
        if has_var "$SECRETS_DIR/restic.env" "$v"; then ok "restic.env sets $v"; else warn "restic.env does not set $v (healthchecks check will never turn green)"; fi
    done
fi
if [ -r "$SECRETS_DIR/restic.env" ]; then
    if grep -qE '^[[:space:]]*(export[[:space:]]+)?RESTIC_APPEND_ONLY=.?1' "$SECRETS_DIR/restic.env"; then ok "restic.env: append-only storage"
    else warn "restic.env does not set RESTIC_APPEND_ONLY=1: a break-in here can delete the offsite backups (docs/offsite-storage.md)"; fi
fi
if [ -r "$SECRETS_DIR/alert.env" ]; then
    for v in TG_BOT_TOKEN TG_CHAT_ID HEALTHCHECKS_URL; do
        if has_var "$SECRETS_DIR/alert.env" "$v"; then ok "alert.env sets $v"; else warn "alert.env does not set $v"; fi
    done
fi
# Secrets belong in .env (this repo dir, 600) or /etc/eigenstack — a stray copy here risks an accidental commit.
stray=$(find "$STACK_DIR" -maxdepth 2 \( -name '*.env' -o -name '.env.*' \) ! -name '.env' ! -name '.env.example' ! -path '*/.git/*' 2>/dev/null)
if [ -z "$stray" ]; then ok "no stray env files in the repo directory"; else bad "stray env file(s) in the repo dir (move to $SECRETS_DIR or delete): $(tr '\n' ' ' <<<"$stray")"; fi
if [ -f "$STACK_DIR/.env" ]; then
    got=$(stat -c '%a' "$STACK_DIR/.env")
    if has_var "$STACK_DIR/.env" VAULTWARDEN_ADMIN_TOKEN; then warn "Vaultwarden /admin is on (make vault-admin-off when the users are invited)"
    else ok "Vaultwarden /admin is off"; fi
    case "$got" in 600|400) ok ".env mode $got" ;; *) bad ".env mode is $got (want 600: chmod 600 .env)" ;; esac
fi

# --- 7. cron -----------------------------------------------------------------
section "7. Scheduled jobs"
n=$(crontab -l 2>/dev/null | grep -cE 'scripts/(backup|health-alert)\.sh')
if [ "$n" -eq 4 ]; then ok "root cron has 4 eigenstack jobs"; else bad "root cron has $n eigenstack jobs (want 4; docs/host-setup.md §7)"; fi
admin="${SUDO_USER:-}"
if [ -n "$admin" ] && [ "$admin" != root ]; then
    if grep -q 'scripts/' <<<"$(crontab -u "$admin" -l 2>/dev/null)"; then
        bad "user $admin has eigenstack cron jobs (they belong in root cron)"
    else
        ok "user $admin has no eigenstack cron jobs"
    fi
fi

# --- 8. logrotate ------------------------------------------------------------
section "8. Log rotation"
if [ -f /etc/logrotate.d/eigenstack ]; then
    ok "/etc/logrotate.d/eigenstack present"
    if grep -qi 'error' <<<"$(logrotate -d /etc/logrotate.d/eigenstack 2>&1)"; then
        bad "logrotate -d reports errors"
    else
        ok "logrotate -d clean"
    fi
else
    bad "/etc/logrotate.d/eigenstack missing"
fi
if [ -e /etc/logrotate.d/traefik-access ]; then bad "stale /etc/logrotate.d/traefik-access (duplicates eigenstack config)"; fi

# --- 9. timezone (optional) --------------------------------------------------
section "9. Timezone (optional)"
tz=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo unknown)
ok "host timezone: $tz"

echo
if [ "$fails" -eq 0 ]; then
    echo "Host audit passed ($warns warning(s))."
else
    echo "Host audit: $fails failure(s), $warns warning(s)."
fi
[ "$fails" -eq 0 ]
