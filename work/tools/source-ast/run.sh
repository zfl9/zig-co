#!/bin/bash
# Run the Zig source-AST bridge: read spans of the upstream AST for the fork's source-shape gates.
#
# The tool reports spans of the fork's own AST, so it runs on the compiler this tree built, exactly
# like every other tool here: a second compiler on PATH would make the gates read one parser's spans
# and the pass another's. `ZIG_CO_ZIG` still overrides it, which is how a cross build or a separately
# installed binary can run the bridge.
#
# The bridge needs this fork's parser, not upstream's. It reads `is_zfn` off the function's keyword
# token, and `zfn` is a token only the fork's tokenizer has: `std.zig.Token.Tag` in a stock 0.15.2
# has no `keyword_zfn`, so the tool does not compile there at all. That failure is loud but late --
# it names an enum field, not the binary that was picked -- so the guard checks the marker first.
#
# Two halves, because they fail for different reasons:
#
#   * the `+ztask` build metadata, which is what makes a binary this tree's rather than a stock one.
#     `build.zig` always appends it, so its absence means `ZIG_CO_ZIG` or `./zig` points at an
#     upstream compiler.
#   * the base version `0.15.2`, which is the release the baseline fixture's byte spans were recorded
#     on. `std.zig.Ast` spans move between releases, so a different base makes the fixture
#     meaningless rather than merely weaker. The fork's exact build string is
#     `0.15.2+ztask.<fingerprint>`, and the fingerprint changes every build, so the comparison stops
#     at the metadata marker rather than pinning it.
set -eu

script_dir="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$script_dir/../lib/dir.sh"

zig_co_use_cache source-ast/local source-ast/global

expected_version="0.15.2"
expected_metadata="ztask"
zig_bin="$(zig_co_zig)"
actual_version="$("$zig_bin" version)"

# `0.15.2+ztask.<fingerprint>`: the base version, the marker, and the build metadata.
parse_version="${actual_version%%+*}"
if [ "$parse_version" != "$expected_version" ]; then
    echo "zig-source-ast requires a Zig $expected_version parser, found $actual_version" >&2
    exit 1
fi

case "$actual_version" in
    *"+$expected_metadata".*|*"+$expected_metadata") ;;
    *)
        echo "zig-source-ast requires this fork's compiler ($expected_version+$expected_metadata.<fingerprint>)," >&2
        echo "  found: $actual_version ($zig_bin)" >&2
        echo "  the tool reads the 'keyword_zfn' token tag, which a stock $expected_version tokenizer does not have;" >&2
        echo "  point ZIG_CO_ZIG at this tree's ./zig, or run ./work/build.sh to produce it" >&2
        exit 1
        ;;
esac

if [ "$#" -eq 1 ] && [ "$1" = "test" ]; then
    # The baseline fixture and the fact tests belong under the same version guard as the CLI
    # above: they pin byte spans, so a run on another Zig release is not a weaker check but a
    # meaningless one. `zig test` on the CLI root transitively runs the tests of the three
    # files it imports, so this one invocation covers the whole tool.
    exec "$zig_bin" test "$script_dir/zig_source_ast_cli.zig"
fi

exec "$zig_bin" run "$script_dir/zig_source_ast_cli.zig" -- "$@"
