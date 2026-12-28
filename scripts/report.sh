#!/usr/bin/env bash
# Report for the owner of the server: short German text along the six STABIL letters (eigenstack.de/stabil).
# Usage: sudo make report   (read-only, sends nothing; `sudo make -s report > bericht.txt` keeps it)
# The questions are the ones of the self-check on the site: change them there first.
# Every line says "in Ordnung", "handeln" or "nicht geprüft". Whatever this script cannot read or know is "nicht geprüft",
# never "in Ordnung"; so without sudo most lines are. No secrets, no IP addresses, no quotes from log files.
# Exit code 0 whenever the report was written, also with findings.
# shellcheck disable=SC1111,SC2015,SC2016  # German quotes, `a && b || continue` on purpose, python code in single quotes
set -uo pipefail

ROOT="${STACK_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "$ROOT" || exit 1
BACKUP_HOURS=26     # daily backup
DB_HOURS=3          # hourly database copy
RESTORE_DAYS=35     # monthly restore test
UPDATE_DAYS=3       # daily package lists and security updates
ALERT_MINUTES=30    # health-alert.sh runs every 10 minutes
CERT_DAYS=14        # Traefik renews 30 days before the end
APT=/var/lib/apt
REBOOT_FLAG="${REBOOT_FLAG:-/var/run/reboot-required}"

n_ok=0 n_act=0 n_na=0 body=""
line() { body+="$1"$'\n'; }
ok()   { n_ok=$((n_ok + 1));   line "  ✅ in Ordnung: $*"; }
act()  { n_act=$((n_act + 1)); line "  ❗ handeln: $*"; }
na()   { n_na=$((n_na + 1));   line "  ➖ nicht geprüft: $*"; }
note() { line "  ℹ️  $*"; }
letter() { line ""; line "$1 – $2"; line "  $3"; }

NOW=$(date +%s)
root=""; [ "$(id -u)" -eq 0 ] && root=1
# the config holds secrets: only names, hosts and the time zone are taken out of it
cfg="$(docker compose config --format json 2>/dev/null)" || cfg=""
pick() { python3 -I -c 'import json, re, sys
c = json.load(sys.stdin); s = c["services"]
if sys.argv[1] == "services": print(*s, sep="\n")
if sys.argv[1] == "images": print(*(n + " " + v["image"] for n, v in s.items()), sep="\n")
if sys.argv[1] == "tz": print(next((v["environment"]["TZ"] for v in s.values() if (v.get("environment") or {}).get("TZ")), ""))
if sys.argv[1] == "hosts":
    print(*sorted({h for v in s.values() for l in (v.get("labels") or {}).values() for h in re.findall(r"Host\(`([^`]+)`\)", str(l))}), sep="\n")
' "$1" <<<"$cfg" 2>/dev/null; }
tz="$(pick tz)"; [ -z "$tz" ] || export TZ="$tz"
hosts="$(pick hosts)"

when() { date -d "@$1" '+%d.%m.%Y, %H:%M Uhr'; }
day()  { date -d "@$1" +%d.%m.%Y; }
age()  { echo $((NOW - $1)); }   # seconds
many() { if [ "$1" -eq 1 ]; then echo "$1 $2"; else echo "$1 $3"; fi; }

# last_log <log file> <ERE after the time stamp>: time of the newest matching line, also in the rotated files; empty if there is none
last_log() {
    local f t newest=""
    for f in "$1" "$1".*; do
        [ -r "$f" ] || continue
        t="$(zcat -f -- "$f" 2>/dev/null | awk -v re="^($2)" '{ rest = substr($0, index($0, " ") + 1) } rest ~ re { t = $1 } END { print t }')"
        [[ "$t" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:+-]+$ ]] && t="$(date -d "$t" +%s 2>/dev/null)" || continue
        # a time in the future proves nothing
        [ "$t" -le $((NOW + 300)) ] && { [ -z "$newest" ] || [ "$t" -gt "$newest" ]; } && newest=$t
    done
    echo "$newest"
}

# job <max seconds> <good time> <failure time> <what, as start of a sentence> <what good means> <what is missing>
job() {
    if [ -z "$2" ] && [ -z "$3" ]; then na "$4. $6"
    elif [ -n "$3" ] && [ "$3" -gt "${2:-0}" ]; then
        act "$4 ist zuletzt fehlgeschlagen ($(when "$3")). Letzter Erfolg: $([ -n "$2" ] && when "$2" || echo "keiner im Protokoll")."
    elif [ "$(age "$2")" -gt "$1" ]; then act "$4 ist überfällig. Letzter Erfolg: $(when "$2")."
    else ok "$4: zuletzt $(when "$2").${5:+ $5}"; fi
}

standort() {
    letter "S" "Standort" "Wissen Sie sicher, in welchem Land Ihre Daten tatsächlich liegen?"
    na "In welchem Land der Server und die externe Sicherung stehen. Das steht in den Verträgen mit den beiden Anbietern."
}

transparenz() {
    letter "T" "Transparenz" "Könnten Sie heute eine aktuelle Liste zeigen, wer Zugriff auf Ihre Systeme hat?"
    local groups admins
    groups="$(getent group sudo admin docker | cut -d: -f4)"
    admins="$(tr ',' '\n' <<<"$groups" | grep -v '^$' | sort -u | paste -sd, | sed 's/,/, /g')"
    if [ -n "$admins" ]; then
        note "Administratoren mit vollem Zugriff auf den Server: $admins. Kennen Sie jeden Namen, und braucht jeder den Zugriff noch?"
    else na "Wer den Server verwalten darf. Die Gruppen sudo und docker sind leer, der Zugriff ist anders geregelt."; fi
    if [ -n "$root" ] && command -v sshd >/dev/null; then
        case "$(sshd -T 2>/dev/null | awk '$1 == "permitrootlogin" { print $2 }')" in
            no) ok "Niemand kann sich ohne eigenes Konto (als „root“) am Server anmelden." ;;
            "") na "Ob eine Anmeldung ohne eigenes Konto (als „root“) möglich ist." ;;
            *)  act "Eine Anmeldung ohne eigenes Konto (als „root“) ist möglich. Dann steht nicht jeder Zugriff in der Liste oben." ;;
        esac
    else na "Ob eine Anmeldung ohne eigenes Konto (als „root“) möglich ist."; fi
    na "Wer Konten in den Anwendungen und bei den Anbietern (Server, Domain, Sicherung) hat."
}

austauschbarkeit() {
    letter "A" "Austauschbarkeit" "Könnten Sie den Anbieter innerhalb weniger Tage wechseln, wenn er die Preise verdoppelt?"
    local git=(git --no-optional-locks -c "safe.directory=$ROOT") changes
    if changes="$("${git[@]}" status --porcelain --untracked-files=no 2>/dev/null)"; then
        if [ -z "$changes" ]; then ok "Der Aufbau entspricht der öffentlich dokumentierten Version ($("${git[@]}" describe --tags --always 2>/dev/null)), ohne Änderungen an ihren Dateien."
        else act "$(many "$(wc -l <<<"$changes")" "Datei weicht" "Dateien weichen") von der öffentlich dokumentierten Version ab. Ein Nachfolger braucht dazu eine Erklärung."; fi
    else na "Ob der Aufbau der öffentlich dokumentierten Version entspricht."; fi
    local own=() f
    for f in compose.*.y*ml docker-compose.override.y*ml; do
        [ -f "$f" ] || continue
        # without git nobody can tell for the other files
        if [[ "$f" == docker-compose.override.* ]] || [ -n "$("${git[@]}" ls-files --others -- "$f" 2>/dev/null)" ]; then own+=("$f"); fi
    done
    if [ "${#own[@]}" -gt 0 ]; then
        note "Es gibt eigene Ergänzungen ($(printf '%s\n' "${own[@]}" | paste -sd, | sed 's/,/, /g')). Sie werden mitgesichert und gehören in die Übergabe-Unterlagen."
    fi
    na "Ob Server, Domain und externe Sicherung auf den Namen Ihrer Firma laufen."
}

backup() {
    letter "B" "Backup geprüft" "Wurde Ihre Datensicherung in den letzten sechs Monaten wirklich einmal vollständig wiederhergestellt?"
    local log=backups/backup.log tested databases=""
    tested="$(last_log $log 'restore test OK')"
    # tests without a database, or by an older version that did not read PostgreSQL, prove nothing about databases
    if [ -n "$tested" ] && [ "$(last_log $log 'restore test OK .*databases checked: [1-9]')" = "$tested" ]; then
        databases=" Alle Datenbanken der Typen SQLite und PostgreSQL ließen sich vollständig lesen."
    fi
    job $((RESTORE_DAYS * 86400)) "$tested" "$(last_log $log 'restore test FAILED')" "Wiederherstellungstest" \
        "Die Sicherung wurde in eine getrennte Kopie zurückgespielt, die Anwendungen starteten.$databases" \
        "Im Protokoll steht kein Test."
    job $((BACKUP_HOURS * 3600)) "$(last_log $log 'backup OK')" "$(last_log $log 'backup FAILED')" "Tägliche Sicherung" \
        "Sie wurde verschlüsselt in den eingerichteten Sicherungsspeicher übertragen." "Im Protokoll steht keine Sicherung."
    job $((DB_HOURS * 3600)) "$(last_log $log 'database copy OK')" "$(last_log $log 'database copy FAILED')" "Stündliche Kopie der Datenbanken" \
        "Sie umfasst SQLite und PostgreSQL." "Im Protokoll steht keine Kopie."
}

updates() {
    local lists stamp pending f t
    # when the package lists were fetched; the files themselves carry the time of the publisher, which is never later
    lists=0
    for f in "$APT"/periodic/update-success-stamp "$APT"/periodic/update-stamp "$APT"/lists/*_InRelease; do
        t="$(stat -c %Y "$f" 2>/dev/null)" && [ "$t" -gt "$lists" ] && lists=$t
    done
    stamp="$(stat -c %Y "$APT/periodic/upgrade-stamp" 2>/dev/null)"
    if [ "$lists" -eq 0 ]; then na "Sicherheitsupdates des Betriebssystems."
    elif [ "$(age "$lists")" -gt $((UPDATE_DAYS * 86400)) ]; then
        act "Der Server sucht nicht mehr nach Sicherheitsupdates, zuletzt am $(day "$lists"). Neue Updates werden deshalb nicht installiert."
    elif ! pending="$(apt-get -s upgrade 2>/dev/null)"; then na "Ob Sicherheitsupdates des Betriebssystems ausstehen."
    else
        pending="$(grep -c '^Inst .*-security' <<<"$pending")"
        if [ "$pending" -gt 0 ]; then act "$(many "$pending" "Sicherheitsupdate" "Sicherheitsupdates") des Betriebssystems noch nicht installiert."; fi
        if [ -z "$stamp" ]; then na "Ob Sicherheitsupdates automatisch installiert werden."
        elif [ "$(age "$stamp")" -gt $((UPDATE_DAYS * 86400)) ]; then act "Die automatische Installation von Sicherheitsupdates lief zuletzt am $(day "$stamp")."
        elif [ "$pending" -gt 0 ]; then note "Die automatische Installation lief zuletzt am $(day "$stamp")."
        else ok "Sicherheitsupdates des Betriebssystems werden täglich installiert, zuletzt geprüft am $(day "$stamp"). Keines steht aus."; fi
    fi
    if [ -e "$REBOOT_FLAG" ]; then act "Der Server braucht einen Neustart, damit installierte Updates wirken."; fi
}

versions() {
    local name image created text=""
    while read -r name image; do
        [ -n "$name" ] || continue
        created="$(docker image inspect -f '{{.Created}}' "$image" 2>/dev/null)" && created="$(date -d "$created" +%s 2>/dev/null)" || continue
        image="${image%@*}"
        text+="${text:+; }$name ${image##*:} vom $(day "$created")"
    done < <(pick images)
    [ -z "$text" ] || note "Eingesetzte Versionen: $text."
    na "Ob es für die Anwendungen neuere Versionen gibt."
}

certificates() {
    local host end days
    [ -n "$hosts" ] || { na "Zertifikate für die verschlüsselte Verbindung."; return; }
    while read -r host; do
        # asks the own Traefik directly, so nothing leaves the server
        end="$(timeout 10 openssl s_client -connect 127.0.0.1:443 -servername "$host" -verify_hostname "$host" -verify_return_error </dev/null 2>/dev/null \
            | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)"
        if [ -z "$end" ] || ! end="$(date -d "$end" +%s 2>/dev/null)"; then act "$host hat kein gültiges Zertifikat. Browser zeigen eine Warnung."; continue; fi
        days=$(((end - NOW) / 86400))
        if [ "$days" -lt "$CERT_DAYS" ]; then act "Das Zertifikat für $host läuft am $(day "$end") ab und wurde nicht automatisch erneuert."
        else ok "Zertifikat für $host gültig bis $(day "$end"), wird automatisch erneuert."; fi
    done <<<"$hosts"
}

betrieb() {
    letter "L" "Laufender Betrieb ohne Sie" "Könnte jemand anderes ohne Ihren aktuellen IT-Ansprechpartner weitermachen?"
    local expected running last
    expected="$(pick services | grep -c .)"
    if [ "$expected" -eq 0 ] || ! running="$(docker compose ps --format '{{.Service}} {{.State}} {{.Health}}' 2>/dev/null)"; then na "Ob alle Dienste laufen."
    else
        running="$(grep -cE ' running (healthy)?$' <<<"$running")"
        if [ "$running" -eq "$expected" ]; then ok "Alle $expected Dienste laufen."
        else act "Nur $running von $expected Diensten laufen fehlerfrei."; fi
    fi
    last="$(last_log logs/alert.log '(all checks OK|eigenstack alert on )')"
    if [ -z "$last" ]; then na "Ob die automatische Überwachung läuft."
    elif [ "$(age "$last")" -gt $((ALERT_MINUTES * 60)) ]; then act "Die automatische Überwachung lief zuletzt am $(when "$last"). Ein Ausfall bliebe unbemerkt."
    elif [ "$(last_log logs/alert.log 'all checks OK')" != "$last" ]; then act "Die automatische Überwachung meldet eine Störung (letzte Prüfung $(when "$last"))."
    else ok "Die automatische Überwachung läuft alle zehn Minuten, zuletzt $(when "$last"), ohne Störung."; fi
    na "Ob die Übergabe-Unterlagen vollständig sind und die Notfallzugänge außerhalb des Servers liegen."
}

standort
transparenz
austauschbarkeit
backup
letter "I" "Instandhaltungszeit" "Wissen Sie, wie schnell eine bekannte Sicherheitslücke bei Ihnen geschlossen wird?"
updates
versions
certificates
betrieb

echo "STABIL-Bericht${hosts:+ für $(paste -sd, <<<"$hosts" | sed 's/,/, /g')}"
echo "Stand: $(when "$NOW")"
echo
echo "Auf einen Blick: $n_ok in Ordnung, $n_act handeln, $n_na nicht geprüft."
echo "Der Server hat diesen Bericht selbst erstellt. „Nicht geprüft“ heißt: Das kann er nicht wissen, fragen Sie Ihren IT-Ansprechpartner."
printf '%s' "$body"
[ -n "$root" ] || echo "Hinweis: ohne sudo gestartet, deshalb fehlen Prüfungen (sudo make report)." >&2
