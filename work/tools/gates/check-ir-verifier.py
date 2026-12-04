#!/usr/bin/env python3
"""Pin the LLVM verifier's place in the pipeline as a source invariant.

`assertions_on` in src/zig_llvm.cpp adds VerifierPass on the way in and on the way out. A
ReleaseFast build that drops the flag removes both calls while every Debug test stays green,
so no runtime case can observe the regression. This gate checks what the source can show: one
unconditional true definition, no assignment that flips it, no preprocessor conditional around
the definition, either site, or either guard, and a guard on the line immediately before every
site.

The input is C++, not Zig, so the preprocessor depth is read from the text itself. The source
AST bridge publishes facts for Zig sources only; it has no #if nesting facts to offer here.
"""

import pathlib
import re
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

CONDITIONAL = re.compile(r"^\s*#\s*(?:ifdef|ifndef|if)\b")
ELSE_BRANCH = re.compile(r"^\s*#\s*(?:else|elif)\b")
ENDIF = re.compile(r"^\s*#\s*endif\b")
DEFINITION = re.compile(r"^static const bool assertions_on = true;\s*$")
FLIPPED = re.compile(r"assertions_on\s*=\s*(?:false|0)")
SITE = re.compile(r"VerifierPass\(\)")
GUARD = re.compile(r"if\s*\(assertions_on\)")
MENTION = re.compile(r"assertions_on")

DEPTH_LABELS = {"def": "flag", "site": "verifier", "gate": "gate"}


def display(path: pathlib.Path) -> str:
    """Spell a path the way the gate's failure messages have always spelled it."""
    text = str(path)
    prefix = str(REPO_ROOT) + "/"
    return text[len(prefix):] if text.startswith(prefix) else text


def scan(source: pathlib.Path):
    """Return (records, counts, leftover preprocessor depth) for one C++ source."""
    records = []
    counts = {"def": 0, "flipped": 0, "site": 0, "gate": 0}
    depth = 0
    for number, line in enumerate(source.read_text().splitlines(), 1):
        if CONDITIONAL.match(line):
            depth += 1
            continue
        if ELSE_BRANCH.match(line) or ENDIF.match(line):
            if ENDIF.match(line) and depth > 0:
                depth -= 1
            continue
        if DEFINITION.match(line):
            kind = "def"
        elif FLIPPED.search(line):
            kind = "flipped"
        elif SITE.search(line):
            kind = "site"
        elif GUARD.search(line):
            kind = "gate"
        elif MENTION.search(line):
            kind = "other"
        else:
            continue
        records.append((kind, number, depth))
        if kind in counts:
            counts[kind] += 1
    return records, counts, depth


def fail(message: str) -> int:
    print(f"ir verifier: FAIL -- {message}", file=sys.stderr)
    return 1


def main(argv: list[str]) -> int:
    source = REPO_ROOT / "src/zig_llvm.cpp"
    if argv:
        if argv[0] != "--file" or len(argv) < 2 or not argv[1]:
            print(f"usage: {sys.argv[0]} [--file PATH]", file=sys.stderr)
            return 2
        source = pathlib.Path(argv[1])

    if not source.is_file() or source.stat().st_size == 0:
        print(f"ir verifier: FAIL -- no source at {display(source)}", file=sys.stderr)
        return 2

    records, counts, depth_left = scan(source)
    shown = display(source)

    bad_depth = "".join(
        f"{DEPTH_LABELS[kind]}@{line} "
        for kind, line, depth in records
        if kind in DEPTH_LABELS and depth != 0
    )
    gated_lines = {line for kind, line, _ in records if kind in ("def", "gate")}
    sites_ungated = "".join(
        f"{line} "
        for kind, line, _ in records
        if kind == "site" and line - 1 not in gated_lines
    )

    if counts["def"] == 0 and counts["site"] == 0:
        return fail(f"no 'assertions_on' and no 'VerifierPass()' in {shown}: the gate keys on both names")
    if counts["flipped"] != 0:
        return fail("the flag is set to false somewhere: both verifier sites then compile into nothing, silently")
    if counts["def"] != 1:
        return fail(
            "expected one 'static const bool assertions_on = true;' definition, "
            f"found {counts['def']}: the flag was renamed or duplicated ({shown})"
        )
    if bad_depth:
        return fail(f"inside a preprocessor conditional: {bad_depth}(a release build drops whatever it wraps)")
    if counts["site"] < 2:
        return fail(
            "expected the verifier on the way in and on the way out "
            f"(2 'VerifierPass()' sites), found {counts['site']}"
        )
    if counts["site"] != counts["gate"]:
        return fail(
            f"{counts['site']} 'VerifierPass()' site(s) but {counts['gate']} "
            "'if (assertions_on)' gate(s): one site is ungated"
        )
    if sites_ungated:
        return fail(f"site(s) {sites_ungated}are not gated by 'if (assertions_on)' on the preceding line")
    if depth_left != 0:
        return fail(
            f"{depth_left} unterminated preprocessor conditional(s) in {shown}: "
            "the depth scan cannot be trusted"
        )

    print(f"ir verifier: OK  flag=unconditional verifier_sites={counts['site']}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
