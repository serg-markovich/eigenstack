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
rc=0
for t in test-*.sh; do
    echo "== $t"
    bash "$t" || rc=1
done
[ "$rc" -eq 0 ] && echo "✅ all tests passed" || echo "❌ tests failed"
exit "$rc"
