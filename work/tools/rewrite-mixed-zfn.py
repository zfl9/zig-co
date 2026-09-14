#!/usr/bin/env python3
"""Rewrite mixed z_fn bodies to the spec's legal split.

Spec 1.1 forbids one body from holding both z_call and @yield, and the decision (2026-09-14,
docs/discussions/2026-09-14-d1-mixing-route.md) is to repair the inherited specimens rather than
relax the rule. The canonical split wraps the bare suspension into a leaf and calls it:
`_ = @yield();` becomes `z_call yield_leaf();`, where the leaf holds the single `_ = @yield();`.

The suspension count does not change: z_call only connects, and the leaf owns the parking, so a
case that yields N times still yields N times. Assertions stay untouched.

Only bodies that actually mix are rewritten. A pure leaf helper next to a mixed body (every
specimen here has one) keeps its own `@yield` untouched -- that is the whole reason this walks
bodies instead of lines.

Usage:
    python3 work/tools/rewrite-mixed-zfn.py [--dry-run] FILE...
    python3 work/tools/rewrite-mixed-zfn.py [--dry-run] --list NAMES.txt
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from zfn_bodies import strip_comments, zfn_bodies  # noqa: E402  (sibling module, shared scan)

HELPER = "yield_leaf"
HELPER_SOURCE = (
    "// Spec 1.1 forbids mixing z_call and @yield in one body: the bare suspension becomes a call\n"
    "// into this leaf, which suspends the same number of times (z_call only connects; the leaf\n"
    "// owns the parking).\n"
    "z_fn yield_leaf() void {\n"
    "    _ = @yield();\n"
    "}\n"
)
YIELD_STMT = "_ = @yield();"
YIELD_CALL = "_ = z_call yield_leaf();"


def plan(path: Path):
    """Return (new_source, report) or (None, report) when the file needs no rewrite."""
    src = path.read_text()
    mixed = [
        (name, start, end, body)
        for start, end, name, body in zfn_bodies(src)
        if "@yield" in strip_comments(body) and re.search(r"\bz_call\b", strip_comments(body))
    ]
    if not mixed:
        return None, f"{path.name}: no mixed body"
    assert f"z_fn {HELPER}(" not in src, f"{path.name}: {HELPER} already defined"
    help_count = sum(body.count(YIELD_STMT) for _, _, _, body in mixed)
    # A mixed body whose suspension is captured (`const a = @yield();`) is not something this
    # rewrite supports; fail loud rather than skip it and leave the mix in place.
    assert help_count > 0, f"{path.name}: mixed body without the `{YIELD_STMT}` form"
    for name, _, _, body in mixed:
        leftover = re.sub(re.escape(YIELD_STMT), "", strip_comments(body))
        assert "@yield" not in leftover, f"{path.name}:{name}: unexpected @yield form"
    # Rewrite the bodies back to front so earlier offsets stay valid, then insert the helper
    # before the first declaration that uses it.
    new_src = src
    for _, start, end, _ in sorted(mixed, key=lambda item: item[1], reverse=True):
        body = new_src[start:end]
        new_src = new_src[:start] + body.replace(YIELD_STMT, YIELD_CALL) + new_src[end:]
    first_start = min(start for _, start, _, _ in mixed)
    helper_at = new_src.rfind("\n", 0, first_start) + 1
    new_src = new_src[:helper_at] + HELPER_SOURCE + new_src[helper_at:]
    names = ", ".join(name for name, _, _, _ in mixed)
    return new_src, f"{path.name}: mixed bodies [{names}], {help_count} suspension(s) -> {HELPER}"


def main() -> int:
    args = sys.argv[1:]
    dry_run = "--dry-run" in args
    args = [a for a in args if a != "--dry-run"]
    if args and args[0] == "--list":
        names = Path(args[1]).read_text().split()
        files = [Path("tests-bug") / f"{name}.zig" for name in names]
    else:
        files = [Path(a) for a in args]
    changed = 0
    for path in files:
        new_src, report = plan(path)
        print(report)
        if new_src is None or dry_run:
            continue
        # Atomic write: the rewrite lands whole or not at all, so a crash mid-run cannot
        # leave a half-rewritten specimen behind.
        tmp = path.with_suffix(".zig.tmp")
        tmp.write_text(new_src)
        tmp.replace(path)
        changed += 1
    print(f"rewritten: {changed}/{len(files)}{' (dry run)' if dry_run else ''}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
