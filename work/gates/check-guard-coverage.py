#!/usr/bin/env python3
"""Check that every user-facing coroutine guard is pinned by a reject case or allowlisted.

Guard messages come from calls to AstGen/Sema/pass failure helpers and from forwarding wrappers
derived from their signature shape. The gate compares the inventory with `tests-reject/`
annotations, reports uncovered messages, and validates every `allowlist-guard-coverage.txt` entry
against its pinned case or source fact. Internal assertions and lowering internal notes are outside
the inventory; a message names a z surface.

Usage:
    python3 work/gates/check-guard-coverage.py [-v|--verbose] [--allowlist PATH]
"""

import argparse
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceText, load_files  # noqa: E402

GUARD_SOURCES = (
    "lib/std/zig/AstGen.zig",
    "src/Sema.zig",
)
CASE_DIR = REPO_ROOT / "tests-reject"
POSITIVE_DIR = REPO_ROOT / "tests"
DEFAULT_ALLOWLIST = Path(__file__).resolve().parent / "allowlist-guard-coverage.txt"

# The helpers that carry a guard's message: the `fail*` family fails a node with it, and `errMsg`
# builds the message a later `failWithOwnedErrorMsg` raises. Most Sema guards that attach notes are
# written the `errMsg` way (build the message, add notes, fail with it), so an inventory that only
# knew `fail*` could not see them.
MESSAGE_HELPERS = frozenset({
    "failNode",
    "failTok",
    "failOff",
    "failNodeNotes",
    "failTokNotes",
    "fail",
    "errMsg",
})
# The lowering file adds `errNote`; a Sema note stays out because its guards reach the inventory
# through `errMsg`/`fail`, and the note annotates a message one of those already carries.
LOWERING_ONLY_HELPERS = frozenset({"errNote"})
LOWERING_FILE = "z_lowering.zig"

# Helpers that forward a caller's message onward. Each one is a hop the fact layer cannot see: the
# bridge reports the wrapper's call, whose message argument is the guard, rather than the helper the
# wrapper ends up calling.
#
# The set is derived from the source, not listed by hand, because a hand list fails the way it
# failed once already: a new wrapper nobody listed takes its messages out of the inventory, and the
# guard count merely drops with nothing to report it. `forwarding_helpers` reads the shape --
# a function that passes one of its own `[]const u8` parameters into a helper's message slot --
# which is the definition of forwarding and nothing else. The frozen set below is the
# expected answer, so a derived difference is a failure rather than a silent widening.
def message_helpers(path):
    """Return the helpers that carry a guard's message, in the file whose call sites this gate reads."""
    helpers = set(MESSAGE_HELPERS)
    if Path(path).name == LOWERING_FILE:
        helpers |= LOWERING_ONLY_HELPERS
    return helpers


# What `forwarding_helpers` must derive today. The derivation is the authority -- this constant is
# the record of what it currently finds, so a reader reviewing a change sees the hop list in the
# diff, and a wrapper appearing or disappearing reddens the gate instead of moving the guard count.
# `failIfComptime` is the shared comptime frame check; `zirZResumeOrCancel` reaches it with the
# caller's sentence, so the resume/cancel literals live one hop above the helper.
EXPECTED_FORWARDING_HELPERS = frozenset({"zFnScopeTopOrFail", "failIfComptime", "zirZResumeOrCancel"})

# The message argument's position in each message helper's call. `Sema.fail` and the full-sentence
# forwarders it feeds take `(block, src, msg, ...)`; `Sema.errMsg`, the lowering pass's helpers and
# the node helpers take the message at position 1.
MESSAGE_ARGUMENT = {"fail": 2, "failIfComptime": 2}


def message_argument(helper):
    """Return the index of the message parameter in a message helper's call.

    The map holds the helpers whose message is not at the node-helper position (1). A discovered
    wrapper is looked up the same way when something forwards into it, so a wrapper with a
    different shape must be added here before it can serve as a hop.
    """
    return MESSAGE_ARGUMENT.get(helper, 1)


# A parameter that carries a message. `comptime` may precede the name: a format string has to be
# comptime-known, so a helper that forwards one declares `comptime msg: []const u8`.
STRING_PARAMETER = re.compile(
    r"(?:comptime\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(?:comptime\s+)?\[\]const u8"
)
IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")

Z_SURFACES = (
    "zfn",
    "zcall",
    "zfor",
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
    "ZContext",
    "std.co",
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


def string_parameters(source, function):
    """Return the `[]const u8` parameter names of one function, read from its signature."""
    head = source.slice(function["span"])
    left = head.find("(")
    right = head.find(")", left + 1)
    if left < 0 or right < 0:
        return set()
    return set(STRING_PARAMETER.findall(head[left : right + 1]))


def innermost_function(functions, offset):
    """Return the function whose body holds this offset, innermost first."""
    best = None
    for function in functions:
        body = function["body_span"]
        if body["start"] <= offset < body["end"]:
            if best is None or body["start"] >= best["body_span"]["start"]:
                best = function
    return best


def forwarding_helpers(path, record, source):
    """Return the functions that pass one of their own string parameters to a message helper.

    That shape is what makes a message reachable only through a call site: the wrapper's body holds
    the identifier, and the literal is one frame up. A function that builds its own message
    (`failWithNumberError` renders with `{s}` and `{f}` itself) does not qualify, because its
    literals are in its own body where the inventory already reads them.

    A message helper is never returned even when it forwards to a sibling: `failNode` calling
    `failNodeNotes` passes its own `format` through, but the message is still a literal at
    `failNode`'s own call sites, which the inventory reads directly.

    The derivation is transitive because a hop can lead to another hop: `@resume`/`@cancel` reach
    `failIfComptime` through `zirZResumeOrCancel`, which passes its own message parameter on. Each
    pass starts from the message helpers plus the wrappers already found, so both hops are read
    and their call sites' literals enter the inventory; iteration stops when a pass adds nothing.
    """
    helpers = set(message_helpers(path))
    functions = record["functions"]
    found = set()
    while True:
        discovered = False
        for fact in record["token_facts"]:
            if fact["kind"] != "call" or fact["name"]["end"] <= fact["name"]["start"]:
                continue
            tail = source.collapsed(fact["name"]).rsplit(".", 1)[-1]
            if tail not in helpers:
                continue
            index = message_argument(tail)
            if index >= len(fact["arg_literals"]):
                continue
            run = fact["arg_literals"][index]
            if run["span"]["end"] > run["span"]["start"]:
                continue
            argument = source.collapsed(fact["parts"][index]) if index < len(fact["parts"]) else ""
            if not IDENTIFIER.fullmatch(argument):
                continue
            holder = innermost_function(functions, fact["span"]["start"])
            if holder is None or holder["name"] == tail or holder["name"] in helpers:
                continue
            if argument in string_parameters(source, holder):
                found.add(holder["name"])
                helpers.add(holder["name"])
                discovered = True
        if not discovered:
            return found


def guard_inventory(records, sources):
    """Return [(site, message)] and the derived forwarders, first site wins, sorted by message."""
    found: dict[str, str] = {}
    derived: dict[str, set[str]] = {}
    for path, record in records.items():
        source = sources[path]
        name = Path(path).name
        forwarders = forwarding_helpers(path, record, source)
        derived[name] = forwarders
        for fact in record["token_facts"]:
            if fact["kind"] != "call":
                continue
            if fact["name"]["end"] <= fact["name"]["start"]:
                continue
            callee = source.collapsed(fact["name"])
            tail = callee.rsplit(".", 1)[-1]
            known = (
                tail in MESSAGE_HELPERS
                or tail in forwarders
                or (name == LOWERING_FILE and tail in LOWERING_ONLY_HELPERS)
            )
            if not known:
                continue
            for run in fact["arg_literals"]:
                message = decoded(run, source)
                if message is None or not is_z_surface(message):
                    continue
                site = f"{path}:{source.line_of(run['span']['start'])}"
                found.setdefault(message, site)

    return sorted((site, message) for message, site in found.items()), derived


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
    lower_set = lowering_sources.load()
    lower_path = lower_set.record["path"]
    records[lower_path] = lower_set.record
    sources[lower_path] = lower_set.source
    inventory, derived = guard_inventory(records, sources)

    # The derived forwarders are the inventory's own answer to "which wrappers exist", so a
    # difference from the expected set is a failure rather than a quiet change of scope: a new
    # wrapper is a new hop the gate now follows (good, but it must be recorded), and a wrapper that
    # stopped forwarding is a message that just left the inventory (the failure this derivation
    # exists to make visible).
    expected = frozenset(EXPECTED_FORWARDING_HELPERS)
    actual = frozenset(name for names in derived.values() for name in names)
    for name in sorted(actual - expected):
        print(
            f"forwarding helper: FAIL -- `{name}` forwards a message onward and is not"
            f" in EXPECTED_FORWARDING_HELPERS; add it so the change is recorded",
            file=sys.stderr,
        )
        pin_failures += 1
    for name in sorted(expected - actual):
        print(
            f"forwarding helper: FAIL -- `{name}` no longer forwards a message; its guards are no"
            f" longer reachable through it, so drop it or restore the forwarding",
            file=sys.stderr,
        )
        pin_failures += 1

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
