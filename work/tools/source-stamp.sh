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
# Scope: every input the compiler is built from, not only its Zig sources -- `src/` (Zig plus the
# C++ sources and headers CMake links into it), `lib/std/` (compiled against whole: entries outside
# lib/std/zig are loaded too, e.g. ztask.zig), `lib/compiler/` (the `aro` modules `translate_c`
# imports), and the files that configure the build (`build.zig`, `build.zig.zon`, CMakeLists.txt). A
# `.zig`-only scan left the C++ sources, those modules and the build configuration outside the digest,
# so a compiler built before such an edit satisfied the staleness check -- and the incremental path
# does not even read CMakeLists.txt, which freezes its arguments in build/stage3.args.
#
# All file types, not just *.zig: the roots above carry no generated artifacts, and a file type
# filter is exactly how the previous scope lost half the inputs.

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
        find src lib/std lib/compiler build.zig build.zig.zon CMakeLists.txt \
            -type f -print0 2>/dev/null | sort -z \
            | xargs -0 sha256sum 2>/dev/null | sha256sum | cut -d' ' -f1
    )
}

# Print the path of the stamp that records the fingerprint, given the source tree root.
# It sits beside the binary it describes, so removing that binary removes its stamp too.
zig_co_source_stamp_path() {
    printf '%s/build/stage3/.source-stamp' "$1"
}
