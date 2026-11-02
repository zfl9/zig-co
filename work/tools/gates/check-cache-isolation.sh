#!/bin/bash
# check-cache-isolation.sh -- the compiler's caches stay inside the project, and the environment that
# puts them there still reaches every command that compiles.
#
# Two failures this catches, neither visible in a green run:
#
#   * a script -- or a tool a script starts behind its back -- that compiles without a cache
#     environment writes ~/.cache/zig. Deleting that directory is not a fix: the next run recreates
#     it, which is exactly how it reached 11G here (a `zig build --help` without cache arguments
#     compiled the build runner into it, once per gate pass);
#   * ZIG_LOCAL_CACHE_DIR and ZIG_GLOBAL_CACHE_DIR are internal knobs: they live in std.zig's
#     EnvVar list and do not appear in --help. If upstream renames or drops one, every cache this
#     tree owns silently moves to the host default and nothing else notices -- the builds still
#     work, they just stop being the directories the layout contract names.
#
# Three checks, each with HOME and XDG_CACHE_HOME pointed into a scratch directory, so a leak lands
# somewhere it can be seen instead of on the machine:
#
#  1. `zig env` reports the global cache this gate exported (the knob is honoured at all);
#  2. a compile writes into the exported local cache (the knob reaches the compiler itself, not just
#     the introspection) and touches neither HOME nor XDG_CACHE_HOME;
#  3. a gate that compiles without declaring a cache of its own -- check-build-config.sh runs
#     `zig build --help` in the tree root -- still writes nothing into HOME when the runner starts
#     it. That is the inheritance floor in gates.sh, and it is the half that catches a new gate
#     written by someone who did not know it needs a cache.
#
# Usage: check-cache-isolation.sh      (no arguments; the scratch directory is its own)
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"
ZIG="$(zig_co_zig)"
SCRATCH="$(zig_co_scratch_dir gate-cache-isolation)"
# Step 3 launches the runner, which is a run owner and takes the whole cache tree; under the pool this
# gate inherits that state, and run by hand it has to establish it, or the inner run is refused the
# groups this gate did not lock.
zig_co_trim_all || exit 2
zig_co_use_cache gates/cache-isolation/local
HOME_PROBE="$SCRATCH/home"
XDG_PROBE="$SCRATCH/xdg-cache"
mkdir -p "$HOME_PROBE" "$XDG_PROBE"

fail() {
    echo "cache isolation: FAIL -- $*" >&2
    exit 1
}

# Nothing may appear under either directory, at any depth: the compiler's default global cache is
# $XDG_CACHE_HOME/zig, defaulting to $HOME/.cache/zig, so these two cover both spellings.
host_writes() {
    find "$HOME_PROBE" "$XDG_PROBE" -mindepth 1 -maxdepth 3 2>/dev/null | head -5
}

[ -x "$ZIG" ] || { echo "cache isolation: FAIL -- no compiler at $ZIG (build it with ./work/build.sh)" >&2; exit 2; }

# (1) The introspection agrees with the environment. `zig env` prints the global cache as JSON; it
# does not print the local one, which is why (2) compiles something.
reported="$(HOME="$HOME_PROBE" XDG_CACHE_HOME="$XDG_PROBE" "$ZIG" env 2>/dev/null |
    sed -n 's/^ *\.global_cache_dir = "\(.*\)",$/\1/p')"
[ -n "$reported" ] || fail "'zig env' printed no global_cache_dir"
if [ "$(realpath -m "$reported")" != "$(realpath -m "$ZIG_GLOBAL_CACHE_DIR")" ]; then
    fail "ZIG_GLOBAL_CACHE_DIR is not honoured (exported $ZIG_GLOBAL_CACHE_DIR, resolved $reported)"
fi

# (2) A real compile lands in the exported local cache. Checked by content rather than by existence:
# the gate itself creates the directory, so an empty one proves nothing. A build-exe with -femit-bin
# keeps its output entry under z/ rather than under o/ (o/ holds objects for build-obj and for the
# build system's compile steps), so the assertion is "the cache gained entries", not "a particular
# subdirectory grew".
printf 'pub fn main() void {}\n' >"$SCRATCH/probe.zig"
if ! HOME="$HOME_PROBE" XDG_CACHE_HOME="$XDG_PROBE" \
    "$ZIG" build-exe "$SCRATCH/probe.zig" -femit-bin="$SCRATCH/probe" >"$SCRATCH/probe.log" 2>&1; then
    fail "the probe did not compile: $(sed -n '1p' "$SCRATCH/probe.log")"
fi
[ -x "$SCRATCH/probe" ] || fail "no probe binary at $SCRATCH/probe"
local_entries="$(find "$ZIG_LOCAL_CACHE_DIR" -mindepth 2 -maxdepth 2 2>/dev/null | wc -l)"
[ "$local_entries" -ge 1 ] ||
    fail "ZIG_LOCAL_CACHE_DIR stayed empty after a compile ($ZIG_LOCAL_CACHE_DIR): the local knob
  is not reaching the compiler"

# (3) The inheritance floor: a gate that compiles and declares no cache, started the way the runner
# starts it. The cache variables are cleared, so a pass cannot come from this gate having handed them
# over; the runner's own export is what has to hold. ZIG_CO_RUN_ROOT keeps the inner run's directory
# out of the shared log tree (and its prune away from the run this gate is part of), and
# ZIG_CO_CACHE_KEEP keeps the inner run from trimming a cache another gate may be compiling into.
inner_log="$SCRATCH/inner-gates.log"
env -u ZIG_LOCAL_CACHE_DIR -u ZIG_GLOBAL_CACHE_DIR \
    HOME="$HOME_PROBE" XDG_CACHE_HOME="$XDG_PROBE" \
    ZIG_CO_RUN_ROOT="$SCRATCH/runroot" ZIG_CO_CACHE_KEEP=1 \
    "$PROJ_ROOT/work/gates.sh" --only build-config -j1 >"$inner_log" 2>&1
inner_rc=$?
[ "$inner_rc" -eq 0 ] || fail "a gate run without cache variables did not pass (rc=$inner_rc):
$(sed -n '1,10p' "$inner_log")"

leaked="$(host_writes)"
[ -z "$leaked" ] || fail "the compiler wrote to the host cache directory:
$leaked"

echo "cache isolation: OK (global knob honoured, compile kept in work/cache, no host writes;"
echo "  $local_entries local cache entr(y/ies) after one compile)"
