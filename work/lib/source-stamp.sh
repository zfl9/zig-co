# source-stamp.sh -- shared helper for the stage3 source fingerprint.
#
# build.zig's sourceFingerprint computes the digest and `zig build -Dprint-source-stamp` exposes it;
# build.sh records the verified value after a successful build and run.sh / run-cross-targets.sh
# check it before running a matrix. Content, not mtime, so git checkouts do not look stale.

zig_co_source_fingerprint() {
    local root="$1" zig="${2:-$1/zig}"
    [ -x "$zig" ] || return 1
    (
        cd "$root" || return 1
        # A failure leaves the output empty (the callers treat that as "does not match"), and
        # must not abort a caller running under `set -e`.
        "$zig" build -Dprint-source-stamp --summary none 2>/dev/null || true
    )
}

# Print the path of the stamp that records the fingerprint, given the source tree root.
# It sits beside the binary it describes, so removing that binary removes its stamp too.
zig_co_source_stamp_path() {
    printf '%s/build/stage3/.source-stamp' "$1"
}
