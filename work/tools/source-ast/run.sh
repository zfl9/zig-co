#!/usr/bin/env bash
# Run the Zig source-AST bridge: read spans of the upstream AST for the fork's source-shape gates.
#
# The tool reports spans of the upstream AST, and its checked-in baseline fixture names the compiler
# that produced it (0.15.2). The fork binary reports `0.15.2+ztask.<hash>` and the baseline test
# refuses it, which is the same guard by another route. Run this with `zig` on PATH meaning stock
# 0.15.2; everything else in the repository uses the fork binary.
set -eu

script_dir="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$script_dir/../lib/dir.sh"

# The bridge compiles with the stock compiler, so it gets its own cache generation: not the shared
# stage3 one (different compiler, same nominal version string) and not the build chain's. Without
# this the bridge writes ~/.cache/zig -- it runs on every gate pass, so that leak is not occasional.
zig_co_use_cache source-ast/local source-ast/global

expected_version="0.15.2"
actual_version="$(zig version)"

if [ "$actual_version" != "$expected_version" ]; then
    echo "zig-source-ast requires system Zig $expected_version, found $actual_version" >&2
    exit 1
fi

if [ "$#" -eq 1 ] && [ "$1" = "test" ]; then
    # The baseline fixture and the fact tests belong under the same version guard as the CLI
    # above: they pin byte spans, so a run on another Zig release is not a weaker check but a
    # meaningless one. `zig test` on the CLI root transitively runs the tests of the three
    # files it imports, so this one invocation covers the whole tool.
    exec zig test "$script_dir/zig_source_ast_cli.zig"
fi

exec zig run "$script_dir/zig_source_ast_cli.zig" -- "$@"
