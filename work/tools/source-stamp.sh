# source-stamp.sh -- shared helper: fingerprint of the sources the stage3 compiler is built
# from. Sourced by build.sh (which records it after a successful build) and by run.sh (which
# verifies it before a matrix). One definition, so the two can never disagree about scope;
# a silent mismatch would disable the check entirely. Not executable on its own.
#
# Why content instead of mtime: git pull and branch checkouts rewrite file times without
# changing content, so comparing timestamps reports an unbuilt tree after every pull even
# though the binary still matches. Verified on this repository, where a pull plus a branch
# swap touched src/arch/*/CodeGen.zig while the sources were byte-identical.
#
# Scope: the compiler's Zig sources plus the script that configures its compilation, i.e.
# src/, lib/std/ and build.zig. lib/std is covered whole rather than just lib/std/zig
# because the compiler is built against all of it and loads entries outside lib/std/zig
# (e.g. ztask.zig).

# Print the fingerprint of the source tree rooted at $1. Paths enter the digest as well, so
# a rename counts as a change; they are relative to the root, so moving the checkout does not.
zig_co_source_fingerprint() {
    local root="$1"
    (
        cd "$root" || return 1
        # Byte-wise ordering: sort is locale-sensitive, and a UTF-8 collation (a common host
        # default) reorders the file list, so an identical tree would otherwise fingerprint
        # differently per host -- a handoff's value computed under en_US.UTF-8 disagreed with
        # the C-locale one for exactly this reason.
        export LC_ALL=C
        find src lib/std build.zig -name '*.zig' -print0 2>/dev/null | sort -z \
            | xargs -0 sha256sum 2>/dev/null | sha256sum | cut -d' ' -f1
    )
}

# Print the path of the stamp that records the fingerprint, given the source tree root.
# It sits beside the binary it describes, so removing that binary removes its stamp too.
zig_co_source_stamp_path() {
    printf '%s/build/stage3/.source-stamp' "$1"
}
