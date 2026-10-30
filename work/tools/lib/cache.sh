# cache.sh -- the one trim rule for the fork's caches (docs/conventions.md section 1, cache rows).
#
# A cache is disposable by definition, so the only decision is when to throw a whole directory away:
# never prune individual entries (zig's own manifest bookkeeping assumes it owns the tree), and never
# trim mid-run (a concurrent compiler holding a file it is about to open is a crash, not a cold start).
# Trim before launching, once, from the process that owns the tree.
#
# Sourced, not executed:
#     source "$SCRIPT_DIR/tools/lib/cache.sh"
#     zig_co_trim_cache work/cache/local 4096
# ZIG_CO_CACHE_KEEP=1 disables the rule for one run (keeping a cache you are about to compare against).

# zig_co_trim_cache <dir> <budget_mb>
#
# Drops the directory wholesale when it exceeds the budget. Silent when the directory does not exist
# or is within budget; says what it did when it fires, because an unexplained 4 GB rebuild is worse
# than the rebuild.
zig_co_trim_cache() {
    local dir="$1" budget_m="$2" used
    [ "${ZIG_CO_CACHE_KEEP:-}" = "1" ] && return 0
    [ -d "$dir" ] || return 0
    used=$(du -sm "$dir" 2>/dev/null | cut -f1)
    if [ "${used:-0}" -gt "$budget_m" ]; then
        echo "=== cache clear: $dir ${used}M > ${budget_m}M, rebuild wholesale ==="
        rm -rf "$dir"
        mkdir -p "$dir"
    fi
}

# zig_co_gate_cache <cache_root> <gate>
#
# Sets GATE_CACHE_LOCAL and GATE_CACHE_GLOBAL for a gate that compiles. The global cache is shared
# (it holds compiler_rt and the C headers, keyed by content; rebuilding it per gate costs seconds
# each time), the local one is per gate, because several gates need a cold local cache to observe a
# compilation at all.
zig_co_gate_cache() {
    GATE_CACHE_LOCAL="$1/$2"
    GATE_CACHE_GLOBAL="$1/global"
    mkdir -p "$GATE_CACHE_LOCAL" "$GATE_CACHE_GLOBAL"
}
