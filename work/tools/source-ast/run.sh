#!/bin/bash
# Run the Zig source-AST bridge: read spans of the upstream AST for the fork's source-shape gates.
#
# The tool reports spans of the fork's own AST, so it runs on the compiler this tree built, exactly
# like every other tool here: a second compiler on PATH would make the gates read one parser's spans
# and the pass another's. `ZIG_CO_ZIG` still overrides it, which is how a cross build or a separately
# installed binary can run the bridge.
#
# The bridge needs only a parser, and the fork's parser is upstream's: measured against the checked-in
# baseline fixture, the two emit byte-identical JSON apart from the version string. The guard below
# therefore compares the *parse* version -- the release the baseline fixture's byte spans were
# recorded on -- rather than the exact build string, because the fork reports `0.15.2+ztask.<hash>`
# and a span recorded on a different release would be meaningless even if the JSON still parsed.
set -eu

script_dir="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$script_dir/../lib/dir.sh"

zig_co_use_cache source-ast/local source-ast/global

expected_version="0.15.2"
zig_bin="$(zig_co_zig)"
actual_version="$("$zig_bin" version)"
parse_version="${actual_version%%+*}"

if [ "$parse_version" != "$expected_version" ]; then
    echo "zig-source-ast requires a Zig $expected_version parser, found $actual_version" >&2
    exit 1
fi

if [ "$#" -eq 1 ] && [ "$1" = "test" ]; then
    # The baseline fixture and the fact tests belong under the same version guard as the CLI
    # above: they pin byte spans, so a run on another Zig release is not a weaker check but a
    # meaningless one. `zig test` on the CLI root transitively runs the tests of the three
    # files it imports, so this one invocation covers the whole tool.
    exec "$zig_bin" test "$script_dir/zig_source_ast_cli.zig"
fi

exec "$zig_bin" run "$script_dir/zig_source_ast_cli.zig" -- "$@"
