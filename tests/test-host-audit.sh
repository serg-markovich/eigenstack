#!/usr/bin/env bash
# scripts/host-audit.sh with every host tool mocked. Runs as root in the test container and writes
# fixtures to /etc (tests/run.sh only runs inside `make test`).
# shellcheck disable=SC2016  # mock bodies are single-quoted on purpose: they expand when the mock runs
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

SECRET_VALUE="not-a-real-secret-4711"   # must never show up in the output

# a host that passes every check
setup() {
    export STACK_DIR="$T/repo" SECRETS_DIR="$T/etc-eigenstack" SUDO_USER=admin
    mkdir -p "$T/home/admin/.ssh" /etc/apt/apt.conf.d /etc/logrotate.d
    echo "ssh-ed25519 AAAA admin" >"$T/home/admin/.ssh/authorized_keys"
    printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' \
        >/etc/apt/apt.conf.d/20auto-upgrades
    echo "# test" >/etc/logrotate.d/eigenstack
    rm -f /etc/logrotate.d/traefik-access /var/run/reboot-required

    mkdir -p "$SECRETS_DIR" && chmod 700 "$SECRETS_DIR"
    printf '%s\n' "RESTIC_REPOSITORY=s3:x" "RESTIC_PASSWORD=$SECRET_VALUE" RESTIC_APPEND_ONLY=1 \
        "HEALTHCHECKS_URL=https://hc.test/a" "export HEALTHCHECKS_RESTORE_URL=https://hc.test/b" >"$SECRETS_DIR/restic.env"
    printf '%s\n' "TG_BOT_TOKEN=$SECRET_VALUE" "TG_CHAT_ID=1" "HEALTHCHECKS_URL=https://hc.test/c" >"$SECRETS_DIR/alert.env"
    chmod 600 "$SECRETS_DIR"/*.env
    echo "X=1" >"$STACK_DIR/.env" && chmod 600 "$STACK_DIR/.env"
    cp "$REPO/.env.example" "$STACK_DIR/"

    printf '%s\n' "root:x:0:0::/root:/bin/bash" "admin:x:1000:1000::$T/home/admin:/bin/bash" \
        "nobody:x:65534:65534::/nonexistent:/usr/sbin/nologin" >"$T/passwd"
    printf '%s\n' "sudo:x:27:admin" "docker:x:999:admin" >"$T/group"
    mock getent 'if [ "$1" = passwd ]; then cat "$T/passwd"; else grep "^$2:" "$T/group"; fi'
    mock ssh-keygen 'echo "256 SHA256:test admin (ED25519)"'
    printf '%s\n' "permitrootlogin no" "passwordauthentication no" "kbdinteractiveauthentication no" \
        "x11forwarding no" "port 22" >"$T/sshd"
    mock sshd 'cat "$T/sshd"'
    printf '%s\n' "Status: active" "Default: deny (incoming), allow (outgoing), deny (routed)" "" \
        "To Action From" "22/tcp                     ALLOW IN    Anywhere" \
        "80/tcp                     ALLOW IN    Anywhere" "443/tcp                    ALLOW IN    Anywhere" >"$T/ufw"
    mock ufw 'cat "$T/ufw"'
    printf 'eigenstack-traefik\t0.0.0.0:80->80/tcp, [::]:443->443/tcp\neigenstack-n8n\t5678/tcp\n' >"$T/dockerps"
    printf '%s\n' traefik vaultwarden n8n >"$T/services"
    mock docker 'case "$*" in ps*) cat "$T/dockerps" ;; "compose config --services") cat "$T/services" ;; esac'
    printf '%s\n' "LISTEN 0 4096 0.0.0.0:22 0.0.0.0:*" "LISTEN 0 4096 [::]:443 [::]:*" \
        "LISTEN 0 100 127.0.0.1:25 0.0.0.0:*" "LISTEN 0 100 [::1]:25 [::]:*" >"$T/ss"
    mock ss 'cat "$T/ss"'
    mock dpkg 'printf "Package: unattended-upgrades\nStatus: install ok installed\n"; [ -f "$T/filler" ] && exec cat "$T/filler"; exit 0'
    mock apt-get 'cat "$T/apt" 2>/dev/null'
    mock systemctl '[ ! -f "$T/no-timer" ]'
    echo "sshd traefik-vaultwarden traefik-n8n" >"$T/jails"
    mock fail2ban-client '
case "$1" in
  ping) echo pong ;;
  status) printf "|- Number of jail:\t3\n\`- Jail list:\t%s\n" "$(sed "s/ /, /g" "$T/jails")" ;;
  get) cat "$T/action.$2" 2>/dev/null || echo "iptables-multiport" ;;
esac'
    printf '%s\n' "0 3 * * * /bin/bash /srv/eigenstack/scripts/backup.sh" \
        "30 * * * * /bin/bash /srv/eigenstack/scripts/backup.sh db" \
        "0 4 1 * * /bin/bash /srv/eigenstack/scripts/backup.sh test" \
        "*/10 * * * * /bin/bash /srv/eigenstack/scripts/health-alert.sh" >"$T/crontab.root"
    mock crontab 'if [ "$1" = -u ]; then cat "$T/crontab.$2" 2>/dev/null; [ -f "$T/filler" ] && exec cat "$T/filler"; exit 0; fi; cat "$T/crontab.root"'
    mock logrotate 'cat "$T/logrotate" 2>/dev/null; [ -f "$T/filler" ] && exec cat "$T/filler"; exit 0'
    mock timedatectl 'echo Europe/Berlin'
}

audit() { rc=0; bash "$T/repo/scripts/host-audit.sh" >"$T/out" 2>&1 || rc=$?; }
# fails <ERE>: a ❌ line matching the pattern
fails() { has "$T/out" "^❌ .*$1"; }

case_all_good() {
    setup; audit
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "no ❌" has_not "$T/out" '❌'
    expect "no warnings" has "$T/out" 'Host audit passed \(0 warning'
    expect "secret values never printed" has_not "$T/out" "$SECRET_VALUE"
}

# match first, then 2 MB: with `cmd | grep -q` under pipefail the producer gets SIGPIPE and the result flips.
# The mocks `exec cat` the filler so they die from SIGPIPE (exit 141) like a real single-process tool.
case_large_output_no_sigpipe() {
    setup
    head -c 2000000 /dev/zero | tr '\0' 'x' | fold -w 100 >"$T/filler"
    echo "error: bad config" >"$T/logrotate"
    echo "0 * * * * /srv/eigenstack/scripts/backup.sh" >"$T/crontab.admin"
    audit
    expect "dpkg status still found" has "$T/out" '✅ unattended-upgrades installed'
    expect "logrotate error still caught" fails 'logrotate -d reports errors'
    expect "user cron still caught" fails 'user admin has eigenstack cron jobs'
}

case_sshd_and_firewall() {
    setup
    sed -i 's/passwordauthentication no/passwordauthentication yes/; /x11forwarding/d' "$T/sshd"
    sed -i 's/Status: active/Status: inactive/; /^80\/tcp/d' "$T/ufw"
    audit
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "password auth" fails "sshd passwordauthentication = 'yes'"
    expect "unset option" fails "sshd x11forwarding = 'unset'"
    expect "ufw inactive" fails 'UFW not active'
    expect "port 80 missing" fails 'UFW does not allow 80/tcp'
}

case_exposed_ports() {
    setup
    printf 'eigenstack-n8n\t0.0.0.0:5678->5678/tcp\n' >>"$T/dockerps"
    echo "LISTEN 0 4096 0.0.0.0:8080 0.0.0.0:*" >>"$T/ss"
    audit
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "container port" fails 'non-Traefik container publishes ports: eigenstack-n8n'
    expect "listener, loopback ignored" fails 'unexpected public listener port\(s\): 8080 $'
}

case_fail2ban() {
    setup
    echo "sshd traefik-n8n" >"$T/jails"
    echo "nftables-multiport" >"$T/action.sshd"
    audit
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "nftables" fails 'jail sshd uses an nftables action'
    expect "missing jail" fails 'jail traefik-vaultwarden not loaded'
    expect "prefix is not a match" has "$T/out" '✅ jail traefik-n8n loaded'
    echo sshd >"$T/jails"
    printf '%s\n' traefik vaultwarden >"$T/services"; audit
    expect "chosen service needs its jail" fails 'jail traefik-vaultwarden not loaded'
    expect "service not chosen → no jail needed" has_not "$T/out" 'traefik-n8n'
    : >"$T/services"; audit
    expect "choice unreadable → all jails needed" fails 'jail traefik-n8n not loaded'
}

case_secrets() {
    setup
    chmod 644 "$SECRETS_DIR/restic.env"
    sed -i '/RESTIC_PASSWORD/d; /HEALTHCHECKS_URL/d; /APPEND_ONLY/d' "$SECRETS_DIR/restic.env"
    echo "VAULTWARDEN_ADMIN_TOKEN='$SECRET_VALUE'" >>"$STACK_DIR/.env"
    sed -i '/TG_CHAT_ID/d' "$SECRETS_DIR/alert.env"
    echo "RESTIC_PASSWORD=$SECRET_VALUE" >"$STACK_DIR/restic.env"
    chmod 644 "$STACK_DIR/.env"
    audit
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "file mode" fails "restic.env is '644 root'"
    expect "backups can be deleted" has "$T/out" '⚠️  restic.env does not set RESTIC_APPEND_ONLY=1'
    expect "admin page on" has "$T/out" '⚠️  Vaultwarden /admin is on'
    expect "core var missing" fails 'restic.env does not set RESTIC_PASSWORD'
    expect "ping URL missing → warning only" has "$T/out" '^⚠️  restic.env does not set HEALTHCHECKS_URL'
    expect "alert var missing → warning only" has "$T/out" '^⚠️  alert.env does not set TG_CHAT_ID'
    expect "stray env file" fails "stray env file.*$STACK_DIR/restic.env"
    expect ".env.example is not stray" has_not "$T/out" 'stray.*env.example'
    expect ".env mode" fails '.env mode is 644'
    expect "secret values never printed" has_not "$T/out" "$SECRET_VALUE"
}

case_cron_logrotate() {
    setup
    sed -i '/health-alert/d' "$T/crontab.root"
    touch /etc/logrotate.d/traefik-access
    audit
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "job count" fails 'root cron has 3 eigenstack jobs'
    expect "stale logrotate config" fails 'stale /etc/logrotate.d/traefik-access'
    rm -f /etc/logrotate.d/traefik-access
}

case_no_package_lists() {
    setup; touch "$T/no-timer"; audit
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "timer off" fails 'apt-daily.timer is off'
}

case_warnings_only() {
    setup
    echo "deploy:x:1001:1001::$T/home/deploy:/bin/bash" >>"$T/passwd"
    sed -i 's/^docker:.*/docker:x:999:admin,deploy/' "$T/group"
    printf 'Inst a\nInst b\n' >"$T/apt"
    touch /var/run/reboot-required
    audit
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "login account without sudo" has "$T/out" '^⚠️  account deploy has a login shell but no sudo'
    expect "docker group" has "$T/out" '^⚠️  docker group has non-sudo member\(s\): deploy'
    expect "updates" has "$T/out" '^⚠️  2 package\(s\) upgradable'
    expect "reboot" has "$T/out" '^⚠️  reboot required'
    rm -f /var/run/reboot-required
}

run_case "healthy host → exit 0, no secret values printed" case_all_good
run_case "match before large output → no SIGPIPE false result" case_large_output_no_sigpipe
run_case "sshd / UFW misconfigured → ❌" case_sshd_and_firewall
run_case "published port / public listener → ❌" case_exposed_ports
run_case "fail2ban jail missing / nftables → ❌" case_fail2ban
run_case "secret file modes, vars, stray env → ❌/⚠️" case_secrets
run_case "cron jobs / stale logrotate → ❌" case_cron_logrotate
run_case "package lists are not fetched → ❌" case_no_package_lists
run_case "warnings never fail the run" case_warnings_only
summary
