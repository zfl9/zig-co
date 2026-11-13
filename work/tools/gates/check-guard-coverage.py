#!/usr/bin/env python3
"""List the z-dialect guard messages that no `tests-reject/` case pins.

Why: `check-reject-annotations.sh` proves that every annotation matches a real error (fidelity),
but nothing proves the converse. A guard can exist with no case exercising it, which is how the
defer-depth gate shipped covering only `@yield` while `zcall` -- the other suspending primitive --
went untested. This gate diffs the guard inventory against the annotations and prints the uncovered
guards, so coverage holes are found by tooling instead of by memory.

Guard inventory. A guard is a message passed to a helper that fails the node: the AstGen syntax
gates (`failNode`/`failTok`/`failOff` and their `Notes` variants), Sema's `fail()`, and the lowering
pass's own `errMsg`/`errNote`. The message is read from the AST bridge's call facts, so a helper that
spans several lines is read whole and a `"` inside the message cannot end it early.

Messages reach those helpers through two shapes, and both are inventory:

  * the helper called directly with a literal (`astgen.failNode(node, "zfn cannot be inline", .{})`);
  * a thin wrapper that forwards its message argument to `failNode`
    (`zFnScopeTopOrFail(astgen, node, "@yield is not allowed outside a zfn")`). The wrapper is in
    `FORWARDING_HELPERS`, and a new one has to be added there: the bridge reports the call it sees,
    not the one the message ends up in, so an unfollowed wrapper hides its messages.

A message is kept when it names a z surface and contains a space, so bare tag spellings like
`"zcall"` are not mistaken for messages. A z surface is either a primitive (`zfn`, `zcall`, `@yield`,
`@spawn`, `@resume`, `@cancel`, `@task`, `@Task`), the context type (`ZTaskContext`), or the
declarations the primitives read (`std.ztask`): the hook validators report against the field family,
and the `@Task()`/`DriveStatus` chain reports against the std module, so a vocabulary that only knew
primitives walked straight past both families.

`alwaysAssert` invariant messages are deliberately out of scope: they are internal backstops, not
user-facing guards, and no case can reach them by design. The lowering pass's `internal` family stays
out for the same reason and by a property of its wording: an internal note names the check or the
read (`could not read this body`, `the emitted body failed \\`{s}\\``), never a construct, so the
z-surface filter drops it. An internal note that starts naming a construct is a guard that changed
audience, and this gate reporting it is the right answer.

Coverage. A guard is covered when some `// error:` annotation contains its text -- the same substring
relation `check-reject-annotations.sh` uses, so an annotation may carry extra context. The reverse
direction counts too when the annotation has substance (20 columns): a case may stop pinning where
the rendering starts ("... as its second parameter" while the template continues ", found '{f}'"),
and that annotation prefixes the template's literal head instead of containing it. Requiring both
directions keeps one short annotation from claiming a family of messages.

Messages that are intentionally unpinned go into `guard-coverage-allowlist.txt`, one message per line
(trailing ` # reason` comments allowed); that file is the only place a gap may be silenced, so the
allowlist doubles as the record of which guards are knowingly untested. Each entry carries a
machine-checked pin -- a `tests-reject/` case or a source fact -- and this gate re-checks them before
honoring the entry, so an allowlisted gap cannot outlive the evidence that justified it.

Output: one GAP line per uncovered guard plus a single closing summary line, so a caller can tail the
log and still see the summary above it; --verbose also lists the covered guards.

Usage:
    python3 work/tools/gates/check-guard-coverage.py [-v|--verbose] [--allowlist PATH]
"""

import argparse
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceText, load_files  # noqa: E402

GUARD_SOURCES = (
    "lib/std/zig/AstGen.zig",
    "src/Sema.zig",
    "src/z_lowering.zig",
)
CASE_DIR = REPO_ROOT / "tests-reject"
POSITIVE_DIR = REPO_ROOT / "tests"
DEFAULT_ALLOWLIST = Path(__file__).resolve().parent / "guard-coverage-allowlist.txt"

# The helpers that fail a node with their message argument. The lowering pass spells its two
# differently and is the only file that uses them.
FAIL_HELPERS = frozenset({"failNode", "failTok", "failOff", "failNodeNotes", "failTokNotes", "fail"})
LOWERING_HELPERS = frozenset({"errMsg", "errNote"})
LOWERING_FILE = "z_lowering.zig"

# Helpers that forward their message argument to a failing helper. Each entry is one hop the bridge
# cannot see: it reports this call, whose message is the guard, rather than the `failNode` the
# wrapper ends up calling.
FORWARDING_HELPERS = frozenset({"zFnScopeTopOrFail"})

# `walkUnsupportedNote` is the decision record for which AIR tags the pass acknowledges as
# unsupported: it returns the note text, and the instruction refusal prints it. A case pins the
# refusal, so every string in its table is a guard even though no failing helper names it.
UNSUPPORTED_NOTE_FN = "walkUnsupportedNote"

Z_SURFACES = (
    "zfn",
    "zcall",
    "z_yield",
    "z_call",
    "z_spawn",
    "z_resume",
    "z_cancel",
    "@yield",
    "@spawn",
    "@resume",
    "@cancel",
    "@task",
    "@Task",
    "ZTaskContext",
    "std.ztask",
)

ANNOTATION = re.compile(r"^// error: *(.*)$", re.M)
ASSERTION = re.compile(r"@panic|expect")
REJECT_PIN = re.compile(r"pin: (tests-reject/[A-Za-z0-9_.-]+\.zig)")
POSITIVE_PIN = re.compile(r"pin: (tests/[A-Za-z0-9_.-]+\.zig)")
SOURCE_PIN = re.compile(r'pin: source:([^ ]+) has\("([^"]+)"\)')
TEMPLATE_BREAK = 12
PREFIX_MIN = 20


# One Zig string token: everything between its quotes, escapes intact. The alternation is what keeps
# a `\"` from ending the token early, which a `"[^"]*"` scan cannot do.
STRING_TOKEN = re.compile(r'"((?:[^"\\]|\\.)*)"')


def decoded(run, source):
    """Return one literal run's text, or None when the argument had no literal.

    A run is one or more string tokens joined by `++`, so the message is the concatenation of their
    contents. Taking the span's outer characters instead would leave the seams in the middle of the
    text (`... needs \" ++\n                    \"{d} bytes`), and a substring check against an
    annotation would then never match a message the compiler renders as one line.
    """
    if run["span"]["end"] <= run["span"]["start"]:
        return None
    return "".join(STRING_TOKEN.findall(source.slice(run["span"])))


def is_z_surface(message):
    """True when a message names a z construct and is prose rather than a bare tag."""
    if " " not in message:
        return False
    return any(surface in message for surface in Z_SURFACES)


def unsupported_notes(record, source):
    """Return [(site, text)] for the notes `walkUnsupportedNote` can return.

    The table is a `return switch (tag)` whose arms are one string each, so the function has no
    calls for the fact layer to report: its messages reach a case through the instruction refusal
    that prints them. The literals are therefore read from the function's own `body_span`, which the
    index gives, rather than from a guess at where the body ends.
    """
    function = next(
        (item for item in record["functions"] if item["name"] == UNSUPPORTED_NOTE_FN), None
    )
    if function is None:
        return []
    body = source.slice(function["body_span"])
    base = function["body_span"]["start"]
    found = []
    for match in re.finditer(r'"([^"]*)"', body):
        site = f"{function['name']}:{source.line_of(base + match.start())}"
        found.append((site, match.group(1)))
    return found


def guard_inventory(records, sources):
    """Return [(site, message)] for every guard message, first site wins, sorted by message."""
    found: dict[str, str] = {}
    for path, record in records.items():
        source = sources[path]
        name = Path(path).name
        for fact in record["token_facts"]:
            if fact["kind"] != "call":
                continue
            if fact["name"]["end"] <= fact["name"]["start"]:
                continue
            callee = source.collapsed(fact["name"])
            tail = callee.rsplit(".", 1)[-1]
            known = (
                tail in FAIL_HELPERS
                or tail in FORWARDING_HELPERS
                or (name == LOWERING_FILE and tail in LOWERING_HELPERS)
            )
            if not known:
                continue
            for run in fact["arg_literals"]:
                message = decoded(run, source)
                if message is None or not is_z_surface(message):
                    continue
                site = f"{path}:{source.line_of(run['span']['start'])}"
                found.setdefault(message, site)

    for path, record in records.items():
        if Path(path).name != LOWERING_FILE:
            continue
        for site, message in unsupported_notes(record, sources[path]):
            if not is_z_surface(message):
                continue
            found.setdefault(message, f"{path}:{site.rsplit(':', 1)[1]}")

    return sorted((site, message) for message, site in found.items())


def annotations():
    """Return every `// error:` annotation text under the reject corpus."""
    texts = []
    for case in sorted(CASE_DIR.glob("*.zig")):
        for match in ANNOTATION.finditer(case.read_text()):
            texts.append(match.group(1))
    return texts


def probe_of(message):
    """Return the text an annotation must hold to cover this message.

    A template carries placeholders (`{f}`, `{s}`), and a case pins the rendered text, so the
    comparison falls back to the literal prefix. A prefix shorter than 12 columns would match almost
    anything, so those are compared whole.
    """
    if "{" in message:
        prefix = message.split("{", 1)[0]
        if len(prefix) >= TEMPLATE_BREAK:
            return prefix
    return message


def covered(message, texts):
    """True when an annotation covers this message, in either direction."""
    probe = probe_of(message)
    if any(probe in text for text in texts):
        return True
    if len(probe) >= PREFIX_MIN:
        return any(len(text) >= PREFIX_MIN and probe.startswith(text) for text in texts)
    return False


def allowlist_entries(path):
    """Return [(message, raw line)] for every non-comment entry."""
    if not path.is_file():
        return []
    entries = []
    for line in path.read_text().splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        entries.append((line.split(" #", 1)[0].strip(), line))
    return entries


def verify_pins(path):
    """Re-check what every allowlist entry claims; return (failures, pin count)."""
    failures = 0
    pins = 0
    for message, line in allowlist_entries(path):
        own = 0
        for case in REJECT_PIN.findall(line):
            own += 1
            pins += 1
            target = CASE_DIR / Path(case).name
            if not target.is_file():
                print(f"allowlist pin: FAIL -- {case} does not exist (entry: {message})", file=sys.stderr)
                failures += 1
            elif not ANNOTATION.search(target.read_text()):
                print(
                    f"allowlist pin: FAIL -- {case} carries no '// error:' annotation"
                    f" (entry: {message})",
                    file=sys.stderr,
                )
                failures += 1
        for case in POSITIVE_PIN.findall(line):
            own += 1
            pins += 1
            target = POSITIVE_DIR / Path(case).name
            if not target.is_file():
                print(f"allowlist pin: FAIL -- {case} does not exist (entry: {message})", file=sys.stderr)
                failures += 1
            elif not ASSERTION.search(target.read_text()):
                print(
                    f"allowlist pin: FAIL -- {case} carries no assertion (entry: {message})",
                    file=sys.stderr,
                )
                failures += 1
        for source_path, literal in SOURCE_PIN.findall(line):
            own += 1
            pins += 1
            target = REPO_ROOT / source_path
            if not target.is_file():
                print(
                    f"allowlist pin: FAIL -- {source_path} does not exist (entry: {message})",
                    file=sys.stderr,
                )
                failures += 1
            elif literal not in target.read_text():
                print(
                    f"allowlist pin: FAIL -- {source_path} no longer contains '{literal}'"
                    f" (entry: {message})",
                    file=sys.stderr,
                )
                failures += 1
        if own == 0:
            print(f"allowlist pin: FAIL -- no pin for entry: {message}", file=sys.stderr)
            failures += 1
    return failures, pins


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("-v", "--verbose", action="store_true")
    parser.add_argument("--allowlist", default=str(DEFAULT_ALLOWLIST))
    args = parser.parse_args(argv)

    paths = [str(REPO_ROOT / name) for name in GUARD_SOURCES]
    missing = [path for path in paths if not Path(path).is_file()]
    if missing:
        for path in missing:
            print(f"guard source not found: {path}", file=sys.stderr)
        return 2

    allowlist = Path(args.allowlist)
    pin_failures, pin_count = verify_pins(allowlist)

    texts = annotations()
    if not texts:
        print(f"no '// error:' annotations found under {CASE_DIR}", file=sys.stderr)
        return 2

    records = load_files(paths)
    sources = {path: SourceText(path, record) for path, record in records.items()}
    inventory = guard_inventory(records, sources)

    allowlisted_messages = {message for message, _ in allowlist_entries(allowlist)}
    # An entry that no longer names a guard is an entry that cannot fire: the message was reworded,
    # or the check that produced it was deleted. Either way the reason and the pins now describe
    # nothing, and silence here would keep a decision record alive after its subject was gone.
    # This is stricter than counting the file's entries, which reports a silenced gap that the
    # inventory never asked about.
    inventory_messages = {message for _, message in inventory}
    for message in sorted(allowlisted_messages - inventory_messages):
        print(
            f"allowlist stale: FAIL -- no guard produces `{message}`; drop the entry or restore the"
            f" check it names",
            file=sys.stderr,
        )
        pin_failures += 1
    guards = 0
    covered_count = 0
    gaps = 0
    silenced = 0
    if args.verbose:
        print(f"=== guard coverage (cases: {CASE_DIR}, allowlist: {allowlist}) ===")
    for site, message in inventory:
        guards += 1
        if covered(message, texts):
            covered_count += 1
            if args.verbose:
                print(f"COVERED   {message}  ({site})")
            continue
        if message in allowlisted_messages:
            silenced += 1
            if args.verbose:
                print(f"ALLOWED   {message}  ({site})")
            continue
        gaps += 1
        print(f"GAP       {message}  ({site})")

    # An empty inventory would report a clean sweep of nothing, which is what a renamed failing
    # helper would look like, so treat it as a failure of the scan rather than a verdict.
    if guards == 0:
        print("guard coverage: FAIL -- no z-surface guard literals found in the guard sources", file=sys.stderr)
        print(
            "  the helpers or the z vocabulary changed; update the scan instead of trusting it",
            file=sys.stderr,
        )
        return 2

    verdict = "OK" if gaps == 0 and pin_failures == 0 else "FAIL"
    print(
        f"guard coverage: {verdict}  guards={guards} covered={covered_count} gaps={gaps} "
        f"allowlisted={silenced} pins={pin_count}"
    )
    return 0 if gaps == 0 and pin_failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
