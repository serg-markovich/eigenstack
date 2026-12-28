#!/usr/bin/env bash
# Runs every tests/test-*.sh. Use `make test`: it starts this in a throw-away container
# (no network, no Docker socket, repo read-only). The host-audit cases write fixtures into /etc,
# so this refuses to run anywhere else.
set -uo pipefail

if [ "${EIGEN_TEST_SANDBOX:-}" != 1 ] || [ ! -f /.dockerenv ]; then
    echo "run the tests with: make test" >&2
    exit 2
fi

cd "$(dirname "$0")" || exit 1
# all files at the same time: no two of them write to the same path outside their own folder
rc=0
logs="$(mktemp -d)"
declare -A pids
for t in test-*.sh; do bash "$t" >"$logs/$t" 2>&1 & pids[$t]=$!; done
for t in test-*.sh; do
    wait "${pids[$t]}" || rc=1
    echo "== $t"; cat "$logs/$t"
done
[ "$rc" -eq 0 ] && echo "✅ all tests passed" || echo "❌ tests failed"
exit "$rc"
