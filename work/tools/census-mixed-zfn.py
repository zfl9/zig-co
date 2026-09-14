#!/usr/bin/env python3
"""Census mixed z_fn bodies: which primitives actually sit inside them.

File-level greps mislead here. Every test driver (`pub fn main`) spawns and resumes, so
`@spawn`/`@resume` appear in most specimen files without ever sitting inside the mixed body;
only a per-body scan answers what the one-primitive rule would have to carry.

The scan brace-matches each `z_fn name(...) { ... }` body and counts the markers inside it, so
the output is the input set for the D1 decision (docs/discussions/2026-09-14-d1-mixing-route.md).

Usage:
    python3 work/tools/census-mixed-zfn.py tests-bug
"""
import re
import sys
from pathlib import Path

MARKERS = ("@yield", "z_call", "@spawn", "@resume", "@cancel", "@task")


def zfn_bodies(src: str):
    """Yield (name, body) for every `z_fn` declaration, braces matched."""
    for match in re.finditer(r"\bz_fn\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(", src):
        open_brace = src.find("{", match.end())
        if open_brace < 0:
            continue
        depth = 0
        for i in range(open_brace, len(src)):
            if src[i] == "{":
                depth += 1
            elif src[i] == "}":
                depth -= 1
                if depth == 0:
                    yield match.group(1), src[open_brace : i + 1]
                    break


def main() -> int:
    root = Path(sys.argv[1])
    plain = []
    extra = []
    value_yield = []
    for path in sorted(root.glob("*.zig")):
        src = path.read_text()
        for fn_name, body in zfn_bodies(src):
            has_yield = "@yield" in body
            has_call = re.search(r"\bz_call\b", body) is not None
            if not (has_yield and has_call):
                continue
            where = f"{path.stem}:{fn_name}"
            if re.search(r"[^_\s]\s*=\s*@yield\(\)", body):
                value_yield.append(where)
            present = [marker for marker in MARKERS if marker in body]
            if present == ["@yield", "z_call"]:
                plain.append(where)
            else:
                extra.append(f"{where} -> {','.join(present)}")
    print(f"mixed z_fn bodies = {len(plain) + len(extra)}")
    print(f"  void @yield + z_call only : {len(plain)}")
    for row in plain:
        print(f"      {row}")
    print(f"  additional primitives     : {len(extra)}")
    for row in extra:
        print(f"      {row}")
    print(f"  capturing @yield value    : {len(value_yield)}")
    for row in value_yield:
        print(f"      {row}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
