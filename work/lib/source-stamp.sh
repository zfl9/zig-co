# source-stamp.sh -- shared helper: the fingerprint of the sources the stage3 compiler is built
# from. Sourced by build.sh (which records it after a successful build), run.sh and
# run-cross-targets.sh (which verify it before a matrix).
#
# There is exactly one implementation, and it is not here: `build.zig`'s `sourceFingerprint`
# computes the digest, and `zig build -Dprint-source-stamp` exposes it. That function also feeds
# the compiler's own version metadata, so the value in `build/stage3/.source-stamp` and the one
# baked into the binary cannot drift -- the same reason a second shell implementation was wrong.
#
# Why content instead of mtime: git pull and branch checkouts rewrite file times without changing
# content, so comparing timestamps reports an unbuilt tree after every pull even though the
# binary still matches.
#
# Scope lives in build.zig, not here: `src/` (Zig plus the C++ sources and headers CMake links
# into it), `lib/std/` (compiled against whole, entries outside lib/std/zig included),
# `lib/compiler/` (the `aro` modules `translate_c` imports) and the files that configure the build
# (`build.zig`, `build.zig.zon`, `CMakeLists.txt`), all file types.

# Print the fingerprint of the source tree rooted at $1, using the compiler at $2 (default
# $1/zig, the tree's own).
#
# The build script is read from the tree, so the answer describes the sources as they are now even
# when the compiler in $2 is older. A failure leaves the output empty, which the callers treat as
# "does not match" -- the safe direction for a staleness check.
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
