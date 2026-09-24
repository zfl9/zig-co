#!/bin/sh
set -eu

script_dir="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
expected_version="0.15.2"
actual_version="$(zig version)"

if [ "$actual_version" != "$expected_version" ]; then
    echo "zig-source-ast requires system Zig $expected_version, found $actual_version" >&2
    exit 1
fi

exec zig run "$script_dir/zig_source_ast_cli.zig" -- "$@"
