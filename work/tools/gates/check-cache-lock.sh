#!/bin/bash
# check-cache-lock.sh -- the per-group cache lock still excludes a second owner.
#
# A top-level run must hold a group lock before it clears, trims or compiles, while a nested run
# inherits the owner's grown set instead of taking its own. Both halves are invisible in a green
# suite: without the first, two runs can `rm -rf` the same global cache; without the second, the
# gates pool would deadlock on its own lock. This gate drives the helper against a private TMP_ROOT,
# so it never touches the real cache tree or the pool's lock.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"

TMP="$TMP_ROOT/scratch"
mkdir -p "$TMP"
work="$(mktemp -d "$TMP/cache-lock.XXXXXX")"
trap 'rm -rf "$work"' EXIT
failed=0
fail() {
    echo "cache lock: FAIL  $*" >&2
    failed=1
}

# Hold global in one process until the ready marker is written, then release it after the tester
# has tried the second acquisition. The subshell must not inherit the gates pool's lock, or the
# helper would treat this as a nested owner and never exercise flock.
(
    source "$SCRIPT_DIR/../lib/dir.sh"
    TMP_ROOT="$work"
    unset ZIG_CO_CACHE_LOCKED_GROUPS
    zig_co_cache_lock global
    touch "$work/ready"
    sleep 1
) &
holder=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ -e "$work/ready" ] && break
    sleep 0.05
done
[ -e "$work/ready" ] || { fail "the holder never acquired the global lock"; wait "$holder"; exit 1; }

# A non-waiting second owner must be refused by name.
if ( source "$SCRIPT_DIR/../lib/dir.sh"; TMP_ROOT="$work"; unset ZIG_CO_CACHE_LOCKED_GROUPS; ZIG_CO_CACHE_LOCK_WAIT=0 zig_co_cache_lock global ) 2>"$work/busy.err"; then
    fail "a second owner acquired the global lock while the holder held it"
fi
grep -q "cache group 'global' is busy" "$work/busy.err" || fail "the refusal did not name the busy group"

# Once the holder exits, the same lock is available again.
wait "$holder"
( source "$SCRIPT_DIR/../lib/dir.sh"; TMP_ROOT="$work"; unset ZIG_CO_CACHE_LOCKED_GROUPS; zig_co_cache_lock global ) \
    || fail "the global lock stayed held after the holder exited"

# A nested owner may use a group in its inherited set, but must not invent a new one.
( source "$SCRIPT_DIR/../lib/dir.sh"; TMP_ROOT="$work"; ZIG_CO_CACHE_LOCKED_GROUPS="global"; zig_co_cache_lock global ) \
    || fail "a nested owner could not reuse an inherited group"
if ( source "$SCRIPT_DIR/../lib/dir.sh"; TMP_ROOT="$work"; ZIG_CO_CACHE_LOCKED_GROUPS="global"; zig_co_cache_lock unit ) 2>"$work/nested.err"; then
    fail "a nested owner acquired a group its parent did not hold"
fi
grep -q "nested cache user needs 'unit'" "$work/nested.err" || fail "the nested refusal did not name the missing group"

if [ "$failed" -ne 0 ]; then
    exit 1
fi
echo "cache lock: OK  global exclusion, reacquisition and nested inheritance"
