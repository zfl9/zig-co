#!/usr/bin/env python3
"""Census mixed z_fn bodies: which primitives actually sit inside them.

File-level greps mislead here. Every test driver (`pub fn main`) spawns and resumes, so
`@spawn`/`@resume` appear in most specimen files without ever sitting inside the mixed body;
only a per-body scan answers what the one-primitive rule would have to carry.

The scan brace-matches each `z_fn name(...) { ... }` body and counts the primitives inside it, so
the output is the input set for the D1 decision (docs/discussions/2026-09-14-d1-mixing-route.md).

Usage:
    python3 work/tools/census-mixed-zfn.py tests-bug
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from zfn_bodies import strip_comments, zfn_bodies  # noqa: E402  (sibling module, shared scan)

PRIMITIVES = ("@yield", "z_call", "@spawn", "@resume", "@cancel", "@task")


def main() -> int:
    root = Path(sys.argv[1])
    plain = []
    extra = []
    value_yield = []
    for path in sorted(root.glob("*.zig")):
        src = path.read_text()
        for _, _, fn_name, body in zfn_bodies(src):
            code = strip_comments(body)
            has_yield = "@yield" in code
            has_call = re.search(r"\bz_call\b", code) is not None
            if not (has_yield and has_call):
                continue
            where = f"{path.stem}:{fn_name}"
            if re.search(r"[^_\s]\s*=\s*@yield\(\)", code):
                value_yield.append(where)
            present = [primitive for primitive in PRIMITIVES if primitive in code]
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
