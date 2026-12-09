# shellcheck shell=bash
# Helpers for tests/test-*.sh. Sourced, never run directly.
# Each case runs in a subshell with a fresh $T: a copy of the repo scripts in $T/repo, mocks in $T/bin
# (first in PATH), every mock call appended to $CALLS as "<cmd> <args>".

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
passed=0 failed=0

# mock <name> [bash body]: executable in $T/bin that logs its call, then runs the body (default: exit 0)
mock() {
    # shellcheck disable=SC2016  # $* and $CALLS expand when the mock runs
    printf '#!/usr/bin/env bash\necho "%s $*" >>"$CALLS"\n%s\n' "$1" "${2:-exit 0}" >"$T/bin/$1"
    chmod +x "$T/bin/$1"
}

# expect <description> <command...>: one assertion; the case fails on the first miss
expect() {
    local what="$1"; shift
    if ! "$@"; then
        echo "     ✗ $what"
        [ -s "$T/out" ] && sed 's/^/       | /' "$T/out" | tail -20
        exit 1   # leaves the case subshell
    fi
}
has()     { grep -qE -- "$2" "$1"; }       # has <file> <ERE>
has_not() { ! grep -qE -- "$2" "$1"; }
# before <file> <ERE a> <ERE b>: first match of a comes before first match of b
before() {
    local a b
    a=$(grep -nE -- "$2" "$1" | head -1 | cut -d: -f1)
    b=$(grep -nE -- "$3" "$1" | head -1 | cut -d: -f1)
    [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
}

# run_case <name> <function>
# The subshell must not sit in `if`/`||`/`&&`: bash would silently ignore its set -e there.
run_case() {
    local rc
    (
        set -e
        T="$(mktemp -d)"
        trap 'rm -rf "$T"' EXIT
        export T CALLS="$T/calls.log"
        mkdir -p "$T/bin" "$T/repo/scripts"
        cp "$REPO"/scripts/*.sh "$T/repo/scripts/"
        : >"$CALLS"
        # anything that can reach the outside world fails loudly unless the case mocks it
        for c in docker restic curl openssl ssh sudo; do mock "$c" "echo 'unexpected $c call' >&2; exit 99"; done
        export PATH="$T/bin:$PATH"
        "$2"
    )
    rc=$?
    if [ "$rc" -eq 0 ]; then
        echo "  ✓ $1"; passed=$((passed + 1))
    else
        echo "  ✗ $1"; failed=$((failed + 1))
    fi
}

summary() {
    echo "  $passed passed, $failed failed"
    [ "$failed" -eq 0 ]
}
