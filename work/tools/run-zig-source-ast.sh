#!/bin/sh
set -eu

script_dir="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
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
