#!/usr/bin/env bash
# scripts/report.sh with every host tool mocked. Runs as root in the test container and writes fixtures to /var/lib/apt
# (tests/run.sh only runs inside `make test`).
# shellcheck disable=SC2016  # mock bodies are single-quoted on purpose: they expand when the mock runs
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

SECRET_VALUE="not-a-real-secret-4711"   # must never show up in the output

ago() { date -d "-$1" -Is; }   # time stamp as in the logs

# a server where everything works
setup() {
    R="$T/repo"
    export STACK_DIR="$R"
    mkdir -p "$R/backups" "$R/logs" "$T/home"
    printf '%s\n' "$(ago '20 days') restore test OK (n8n-data vaultwarden-data), databases checked: 2" "$(ago '27 hours') backup FAILED (exit 1)" \
        "$(ago '3 hours') backup OK" "$(ago '3 hours') restoring services" "$(ago '20 minutes') database copy OK (2)" >"$R/backups/backup.log"
    printf '%s\n' "$(ago '15 minutes') all checks OK" "$(ago '5 minutes') all checks OK" >"$R/logs/alert.log"
    rm -rf /var/lib/apt/periodic /var/lib/apt/lists/*; mkdir -p /var/lib/apt/periodic /var/lib/apt/lists
    touch /var/lib/apt/periodic/upgrade-stamp /var/lib/apt/periodic/update-success-stamp
    export REBOOT_FLAG="$T/reboot"
    cat >"$T/cfg.json" <<JSON
{"name": "eigenstack", "services": {
  "n8n": {"image": "n8nio/n8n:3.7.6", "environment": {"TZ": "Europe/Berlin", "N8N_ENCRYPTION_KEY": "$SECRET_VALUE"},
          "labels": {"traefik.http.routers.n8n.rule": "Host(\`n8n.example.test\`)"}},
  "socket-proxy": {"image": "tecnativa/docker-socket-proxy:3.4@sha256:abc"}}}
JSON
    printf '%s\n' "n8n running healthy" "socket-proxy running healthy" >"$T/ps"
    mock docker '
case "$*" in
  "compose config --format json") [ ! -f "$T/no-docker" ] && cat "$T/cfg.json" ;;
  "compose ps "*) [ ! -f "$T/no-docker" ] && cat "$T/ps" ;;
  "image inspect "*) echo 2026-12-01T10:00:00.123456789Z ;;
  *) echo "unexpected: docker $*" >&2; exit 99 ;;
esac'
    printf '%s\n' "sudo:x:27:anna" "docker:x:999:anna,bernd" >"$T/group"
    mock getent 'grep -E "^(sudo|admin|docker):" "$T/group"'
    mock sshd 'echo "permitrootlogin ${ROOT_LOGIN:-no}"; echo "listenaddress 192.0.2.7:22"'
    mock git 'case "$*" in *ls-files*compose.app.yml*) echo compose.app.yml ;; *ls-files*) ;; *status*) [ ! -f "$T/no-git" ] && cat "$T/changes" 2>/dev/null; [ ! -f "$T/no-git" ] ;; *describe*) echo v9.8.7 ;; esac'
    mock apt-get 'cat "$T/apt" 2>/dev/null; exit "${APT_RC:-0}"'
    mock openssl '
case "$1" in
  s_client) cat >/dev/null ;;
  x509) cat >/dev/null; [ -z "${NO_CERT:-}" ] || exit 1
    echo "notAfter=$(date -u -d "+${CERT_DAYS_LEFT:-60} days" "+%b %e %H:%M:%S %Y GMT")" ;;
esac'
}

report() { rc=0; bash "$R/scripts/report.sh" >"$T/out" 2>&1 || rc=$?; expect "exit 0" [ "$rc" -eq 0 ]; }
says() { has "$T/out" "$1"; }

case_all_good() {
    setup; report
    expect "nothing to do" has_not "$T/out" '❗'
    expect "counts" says 'Auf einen Blick: 9 in Ordnung, 0 handeln, 5 nicht geprüft'
    expect "title with the hosts" says '^STABIL-Bericht für n8n.example.test$'
    local l
    for l in "S – Standort" "T – Transparenz" "A – Austauschbarkeit" "B – Backup geprüft" "I – Instandhaltungszeit" "L – Laufender Betrieb ohne Sie"; do
        expect "$l" says "^$l$"
    done
    expect "restore test" says '✅ in Ordnung: Wiederherstellungstest: zuletzt [0-9.]{10}, [0-9:]{5} Uhr'
    expect "databases were read" says 'SQLite und PostgreSQL ließen sich vollständig lesen'
    expect "a failure before the success does not count" says '✅ in Ordnung: Tägliche Sicherung'
    expect "admins of both groups, once" says 'Server: anna, bernd\. '
    expect "location is unknown" says '➖ nicht geprüft: In welchem Land'
    expect "version" says 'dokumentierten Version \(v9.8.7\)'
    expect "tag without digest" says 'socket-proxy 3.4 vom 01.12.2026'
    expect "no secret" has_not "$T/out" "$SECRET_VALUE"
    expect "no address" has_not "$T/out" '([0-9]{1,3}\.){3}[0-9]{1,3}'
}

case_read_only() {
    setup
    find "$R" /var/lib/apt -type f -exec md5sum {} + | sort >"$T/before"
    report
    find "$R" /var/lib/apt -type f -exec md5sum {} + | sort >"$T/after"
    expect "no file changed" cmp "$T/before" "$T/after"
    expect "nothing sent" has_not "$CALLS" '^(curl|restic|ssh) '
    expect "certificate from the own server" has "$CALLS" 'openssl s_client -connect 127.0.0.1:443 -servername n8n.example.test'
    expect "docker only reads" has_not "$CALLS" 'docker (compose (up|down|stop|start|restart|run|exec|pull)|run|exec|rm|pull)'
}

case_old_backup() {
    setup
    printf '%s\n' "$(ago '60 days') restore test OK (x)" "$(ago '1 day') restore test FAILED (exit 1)" "$(ago '50 hours') backup OK" \
        "$(ago '9 hours') database copy OK (2)" >"$R/backups/backup.log"
    report
    expect "failed restore test" says '❗ handeln: Wiederherstellungstest ist zuletzt fehlgeschlagen .*Letzter Erfolg: [0-9]'
    expect "old backup" says '❗ handeln: Tägliche Sicherung ist überfällig'
    expect "old database copy" says '❗ handeln: Stündliche Kopie der Datenbanken ist überfällig'
    echo "$(ago '40 days') restore test OK (x)" >"$R/backups/backup.log"; report
    expect "monthly test missed" says '❗ handeln: Wiederherstellungstest ist überfällig'
    echo "$(ago '1 day') restore test FAILED (exit 1)" >"$R/backups/backup.log"; report
    expect "never a success" says 'Letzter Erfolg: keiner im Protokoll'
}

case_rotated_log() {
    setup
    grep -v 'restore test' "$R/backups/backup.log" >"$T/new"
    grep 'restore test' "$R/backups/backup.log" | gzip >"$R/backups/backup.log.2.gz"
    mv "$T/new" "$R/backups/backup.log"; report
    expect "found in the compressed log" says '✅ in Ordnung: Wiederherstellungstest'
}

# whatever cannot be read is "nicht geprüft", never "in Ordnung"
case_nothing_known() {
    setup
    rm -rf "$R/backups" "$R/logs" /var/lib/apt/periodic
    touch "$T/no-docker" "$T/no-git"; : >"$T/group"; mock sshd 'exit 1'
    report
    expect "nothing is ok" says 'Auf einen Blick: 0 in Ordnung, 0 handeln, 1[0-9] nicht geprüft'
    expect "title without hosts" says '^STABIL-Bericht$'
}

case_bad_log_lines() {
    setup
    printf '%s\n' "backup OK" "yesterday backup OK" "$(date -d '+3 days' -Is) backup OK" "$(ago '1 hour') WARN: no backup OK" >"$R/backups/backup.log"
    report
    expect "no usable time stamp" says '➖ nicht geprüft: Tägliche Sicherung'
}

case_updates() {
    setup; touch -d '-19 days' /var/lib/apt/periodic/update-success-stamp; report
    expect "old lists: 0 pending proves nothing" says '❗ handeln: Der Server sucht nicht mehr nach Sicherheitsupdates'
    setup; printf '%s\n' "Inst a [1] (2 Ubuntu:24.04/noble-security [amd64])" "Inst b [1] (2 Docker:noble [amd64])" >"$T/apt"
    touch "$REBOOT_FLAG"; report
    expect "only security updates count" says '❗ handeln: 1 Sicherheitsupdate des'
    expect "reboot" says '❗ handeln: Der Server braucht einen Neustart'
    setup; touch -d '-9 days' /var/lib/apt/periodic/upgrade-stamp; report
    expect "automatic updates stopped" says '❗ handeln: Die automatische Installation .* lief zuletzt'
    setup; rm /var/lib/apt/periodic/upgrade-stamp; report
    expect "never ran" says '➖ nicht geprüft: Ob Sicherheitsupdates automatisch'
    echo "Inst a [1] (2 Ubuntu:24.04/noble-security [amd64])" >"$T/apt"; report
    expect "pending counts also when the automatic run is unknown" says '❗ handeln: 1 Sicherheitsupdate des'
    setup; export APT_RC=100; report
    expect "apt broken" says '➖ nicht geprüft: Ob Sicherheitsupdates des'
}

case_databases_not_read() {
    setup
    local end
    for end in "" ", databases checked: 0"; do
        printf '%s\n' "$(ago '30 days') restore test OK (x), databases checked: 2" "$(ago '2 days') restore test OK (x)$end" >"$R/backups/backup.log"
        report
        expect "test counts" says '✅ in Ordnung: Wiederherstellungstest'
        expect "no claim about databases" has_not "$T/out" 'ließen sich vollständig lesen'
    done
}

case_certificates() {
    setup; export CERT_DAYS_LEFT=5; report
    expect "expires soon" says '❗ handeln: Das Zertifikat für n8n.example.test läuft'
    export NO_CERT=1; report
    expect "none" says '❗ handeln: n8n.example.test hat kein gültiges Zertifikat'
}

case_operation() {
    setup; echo "n8n running unhealthy" >"$T/ps"
    echo "$(ago '4 minutes') eigenstack alert on host-4711:" >>"$R/logs/alert.log"
    export ROOT_LOGIN=yes; echo " M docker-compose.yml" >"$T/changes"; touch "$R/docker-compose.override.yml" "$R/compose.app.yml" "$R/compose.n8n.yml"; report
    expect "service down" says '❗ handeln: Nur 0 von 2 Diensten'
    expect "alert" says '❗ handeln: Die automatische Überwachung meldet eine Störung'
    expect "root login" says '❗ handeln: Eine Anmeldung ohne eigenes Konto'
    expect "changed files" says '❗ handeln: 1 Datei weicht von'
    expect "own files named, those of the repo not" says 'Ergänzungen \(compose.app.yml, docker-compose.override.yml\)'
    expect "log text not quoted" has_not "$T/out" 'host-4711'
    echo "$(ago '2 hours') all checks OK" >"$R/logs/alert.log"; report
    printf '%s\n' "n8n running healthy" "socket-proxy running " >"$T/ps"; report
    expect "no healthcheck: running is enough" says '✅ in Ordnung: Alle 2 Dienste laufen'
    expect "monitoring stopped" says '❗ handeln: Die automatische Überwachung lief zuletzt'
}

run_case "healthy server → 9 in Ordnung, no secrets, no IP" case_all_good
run_case "read-only, sends nothing" case_read_only
run_case "old backup, failed or missed restore test → handeln" case_old_backup
run_case "restore test that read no database → no claim about databases" case_databases_not_read
run_case "restore test only in a rotated log → found" case_rotated_log
run_case "nothing readable → nicht geprüft, never in Ordnung" case_nothing_known
run_case "log lines without a usable time → nicht geprüft" case_bad_log_lines
run_case "updates: old lists, pending, stopped, unknown" case_updates
run_case "certificate missing / expiring → handeln" case_certificates
run_case "services, monitoring, root login, local changes → handeln" case_operation
summary
