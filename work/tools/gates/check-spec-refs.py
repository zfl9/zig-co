#!/usr/bin/env python3
"""Ratchet the spec section references the test corpus carries.

`docs/z-spec.md` numbers its subsections per part, so a bare "spec 1.1" does not tell a reader
which rule it means: inside section 1 alone that number has named the classification constraint, the
"must contain a z element" rule and the mix ban, in comments that sit a few lines apart. A pointer
also rots -- a renumbering leaves every one of them naming a different clause.

The rule this gate enforces: a test comment states the rule it relies on instead of pointing at a
section number. Sites written before the rule are grandfathered in `spec-refs-allowlist.txt`, one
`<path>:<section>` entry with the reading it relies on, and the list only shrinks: an entry whose
reference is gone fails the gate until the line is deleted, which is what makes this a ratchet
rather than a snapshot of a count. A root with no `*.zig` under the scanned test trees is a failure
rather than a clean scan: a canary passes an explicit `--root`, and a wrong one used to report the
empty corpus as the target state.

Blind spots, by construction:
  * only `*.zig` under the test trees is scanned -- prose in `tests-*/README.md` and the design docs
    discusses the spec on purpose, and history there names the section it was written against;
  * the pattern needs the word "spec"/"Spec" before the number, so a bare "§5.2" would pass; no such
    spelling exists today, and a check for it would be a new rule rather than this one;
  * a slash-joined pair ("spec 5.5.1/5.5.5") registers the first number only;
  * a section is compared as spelled, so "5.5" and "5.5.4" are different entries: the allowlist pins
    the granularity the site actually cites;
  * a reference inside a string literal or a doc comment counts the same as one in a line comment.

Usage:
    check-spec-refs.py [--root DIR] [--allow work/tools/gates/spec-refs-allowlist.txt] [--list]
"""

import argparse
import collections
import pathlib
import re
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

SCAN_DIRS = ("tests", "tests-reject", "tests-shape", "tests-probe", "tests-bug", "tests-fail")
SPEC_REF = re.compile(r"[Ss]pec\s*§?\s*([0-9]+(?:\.[0-9]+)*)")


def parse_args(argv):
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--root", default=None, help="repository root to scan from (default: this repository)")
    parser.add_argument(
        "--allow",
        default=None,
        help="baseline allowlist file (default: spec-refs-allowlist.txt next to this tool)",
    )
    parser.add_argument("--list", action="store_true", help="print every reference found")
    return parser.parse_args(argv)


def scan(root):
    """Return ({(path, section): [line numbers]}, files scanned) over the test corpus."""
    found = collections.defaultdict(list)
    scanned = 0
    for directory in SCAN_DIRS:
        base = root / directory
        if not base.is_dir():
            continue
        for path in sorted(base.glob("**/*.zig")):
            scanned += 1
            text = path.read_text()
            for lineno, line in enumerate(text.splitlines(), 1):
                for match in SPEC_REF.finditer(line):
                    found[(path.relative_to(root).as_posix(), match.group(1))].append(lineno)
    return found, scanned


def load_allowlist(path):
    """Return {(path, section): reason}; refuse a file with a duplicate entry."""
    allowed = {}
    duplicates = []
    for lineno, raw in enumerate(path.read_text().splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        entry, _, reason = line.partition("#")
        entry = entry.strip()
        spec_path, sep, section = entry.rpartition(":")
        if not sep or not spec_path or not section:
            duplicates.append(f"{path}:{lineno}: not <path>:<section>: {raw.strip()}")
            continue
        key = (spec_path, section)
        if key in allowed:
            duplicates.append(f"{path}:{lineno}: duplicate entry for {spec_path}:{section}")
            continue
        allowed[key] = reason.strip()
    return allowed, duplicates


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    root = pathlib.Path(args.root).resolve() if args.root else REPO_ROOT
    # The default lives next to the tool, so a driver can call this from any directory; an explicit
    # --allow is taken relative to the caller, which is how a canary run points it at a scratch list.
    if args.allow is None:
        allow_path = pathlib.Path(__file__).resolve().parent / "spec-refs-allowlist.txt"
    else:
        allow_path = pathlib.Path(args.allow).expanduser().resolve()
    if not allow_path.is_file():
        print(f"FAIL allowlist: {allow_path} does not exist", file=sys.stderr)
        return 1
    found, scanned = scan(root)
    if scanned == 0:
        print(
            f"FAIL scan: no *.zig under {root} ({', '.join(SCAN_DIRS)});"
            " a scan that looked at nothing is not a passing check",
            file=sys.stderr,
        )
        return 1
    allowed, problems = load_allowlist(allow_path)

    if args.list:
        for (spec_path, section), lines in sorted(found.items()):
            where = ", ".join(str(n) for n in lines)
            print(f"  {spec_path}  spec {section}  (line {where})")

    # A reference the baseline does not carry is new: state the rule in the comment instead.
    uncovered = sorted(key for key in found if key not in allowed)
    # An entry the corpus no longer carries is spent: delete it, or the list stops shrinking.
    stale = sorted(key for key in allowed if key not in found)

    occ = sum(len(lines) for lines in found.values())
    for spec_path, section in uncovered:
        lines = ", ".join(str(n) for n in found[(spec_path, section)])
        print(f"FAIL new spec reference: {spec_path} spec {section} (line {lines})", file=sys.stderr)
        print(
            "     write the rule into the comment (which constraint, which clause), not the number",
            file=sys.stderr,
        )
    for spec_path, section in stale:
        print(f"FAIL spent allowlist entry: {spec_path}:{section}", file=sys.stderr)
        print(f"     no such reference left; delete the line from {allow_path}", file=sys.stderr)
    for problem in problems:
        print(f"FAIL allowlist: {problem}", file=sys.stderr)

    if uncovered or stale or problems:
        print(
            f"spec refs: {occ} occurrence(s) over {len(found)} (file, section) pair(s), "
            f"{len(allowed)} allowlisted",
            file=sys.stderr,
        )
        return 1

    if occ == 0:
        # Zero is the target state, not an empty scan: the corpus carries no spec references and the
        # allowlist has nothing left to grandfather. Reporting it as "0 occurrence(s) over 0 pair(s),
        # all allowlisted" reads like a gate that looked at nothing, which is the opposite of what it
        # just proved.
        print("spec refs OK: none in the corpus, allowlist empty (that is the target state)")
        return 0

    print(
        f"spec refs OK: {occ} occurrence(s) over {len(found)} (file, section) pair(s), "
        f"all allowlisted ({allow_path.name})"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
