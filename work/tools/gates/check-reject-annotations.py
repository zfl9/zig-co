#!/usr/bin/env python3
"""Verify that every `// error:` and `// note:` annotation of a reject case is produced.

Usage: ./work/gates.sh invokes this with both reject transcripts; manual use is
  ./work/tools/gates/check-reject-annotations.py [-v|--verbose] [reject-dir [iterator-reject-dir]]
  The first directory defaults to work/log/run-reject (the symlink the main matrix keeps
  pointing at its newest run), the second to work/log/run-iterator-reject. Each falls back to
  the newest matching run-* directory. Passing one directory checks only that directory against
  tests-reject/, which keeps single-transcript callers (including the gate-teeth sweep) working.
  Iteration is driven by the per-case logs actually present, so a keyword-filtered matrix run
  checks exactly the subset it ran. -v also lists the error lines no annotation covers.

Corpora: tests-reject/ is the z acceptance corpus and run-reject/ is its transcript;
tests-probe/iterator-reject/ is the ordinary-for iterator corpus and run-iterator-reject/ is
its transcript. Both are expected rejections, and both annotate their pinned diagnostics in
the same grammar, so the gate reads both rather than leaving the second corpus's prose unchecked.

Annotation grammar: any number of column-0 lines `// error: <text>` (required) and
`// note: <text>` (optional), in any order -- the matrix prints the first error, files usually
document the first one, and a case with several meaningful messages documents all of them. Each
annotation must be matched by a *distinct* line of its own kind in that case's compile log: one
log line can never satisfy two annotations (duplicate-match guard against a single broad message
covering accidental duplicates). Notes are annotated where the note is the point: the wording the
diagnostic adds is as much a contract as the message, and nothing else would notice it going away.

Error lines that no annotation covers are reported as a count (and listed with -v) but are
not failures: several cases legitimately produce cascades after the first failure (a
diagnostic that follows from the first error). Those must not be pinned as if they were
guard messages. A cascade that is itself a bug indicator is guarded separately instead:
the backend z instruction backstop has its own gate (check-z-unlowered.sh).

Verdicts per case:
  OK        every annotation matched a distinct line of its kind (listed only with -v)
  MISMATCH  some annotation had no unused line to match (stale wording, or a subject the
            compiler no longer rejects); printed, exit status 1
  NOANN     the case carries no `// error:` annotation at all; printed, exit status 1
  NOFILE    a log exists but its case file is gone; printed, exit status 1 -- a transcript from
            before a rename, or a case removed without rerunning the matrix. Informational-only
            would let a stale transcript read as a clean sweep over zero cases, and the gate-teeth
            sweep would then be armed with a log whose case no longer exists.

Output: one line per failure plus a single closing line (matched/total per kind), so a caller
can tail the log and still see the matrix summary above it (the matrix prints its own summary
before this check runs). -v adds the header, the per-case OK lines and the uncovered error lines.

Why this is Python: the work is a set of comparisons and a per-case ledger -- which log line has
already been claimed, how many annotations of each kind matched, which log lines nothing claimed.
That is data, and shell is a poor place to hold it: the shell version carried parallel `M_*`
globals out of one function, an associative `used` array reset by index, and eleven counters
threaded through a loop. The matching rule below is deliberately the same one, down to a claimed
line never being offered twice.

Why: the reject cases are the guards' specification, and their rot class (wording drift,
argument counts changing, subjects another check now preempts) is invisible to the matrix,
which only reports the first error line.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

# (label, case directory, run directory suite name). The order is the one gates.sh passes.
CORPORA = (
    ("tests-reject", REPO_ROOT / "tests-reject", "reject"),
    ("tests-probe/iterator-reject", REPO_ROOT / "tests-probe" / "iterator-reject", "iterator-reject"),
)

# A diagnostic line starts with the `file:line:col: ` prefix, which is stripped; the `kind:` that
# follows stays in the message. The prefix is required, not just stripped: without it any column-0
# line that happens to contain the kind word counts as a diagnostic, and an echoed source line
# carrying a fixture's own `// error:` annotation would satisfy an annotation no diagnostic ever
# printed. Only the location is dropped, so the `error:` word is still what the candidate list shows
# and what the kind comparison reads.
DIAGNOSTIC = re.compile(r"^[^ ]+:[0-9]+:[0-9]+: ([a-z]+: .*)$")
ANNOTATION = re.compile(r"^// ([a-z]+): ?(.*)$")


def kind_lines_of(log: pathlib.Path, kind: str) -> list[str]:
    """Return the message part of a log's diagnostic lines of one kind, in file order."""
    out = []
    try:
        text = log.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return out
    for line in text.replace("\r", "").split("\n"):
        match = DIAGNOSTIC.match(line)
        if match and match.group(1).startswith(f"{kind}:"):
            out.append(match.group(1))
    return out


def kind_annotations_of(case: pathlib.Path) -> dict[str, list[tuple[int, str]]]:
    """Return this case's column-0 annotations, per kind, in file order."""
    found: dict[str, list[tuple[int, str]]] = {"error": [], "note": []}
    try:
        text = case.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return found
    for lineno, line in enumerate(text.split("\n"), start=1):
        match = ANNOTATION.match(line)
        if match and match.group(1) in found:
            found[match.group(1)].append((lineno, match.group(2)))
    return found


def match_kind(kind: str, name: str, annotations: list[tuple[int, str]], lines: list[str], verbose: bool):
    """Claim one still-unused log line per annotation; report what could not be claimed.

    Each annotation claims the first unused line of its kind containing it, so a repeated
    annotation cannot be satisfied by borrowing the same line twice. Returns
    (matched, uncovered, bad) with `bad` true when any annotation went unmatched; the failure
    lines are printed here, where the candidates are in hand.
    """
    used = [False] * len(lines)
    matched = 0
    bad = False
    for lineno, text in annotations:
        chosen = -1
        for index, line in enumerate(lines):
            if used[index]:
                continue
            if text in line:
                chosen = index
                break
        if chosen >= 0:
            used[chosen] = True
            matched += 1
            continue
        bad = True
        print(f"MISMATCH  {name}:{lineno}  {kind} annotation: {text}")
        if not lines:
            print(f"          candidate: (log has no {kind} line)")
        else:
            for index, line in enumerate(lines):
                if not used[index]:
                    print(f"          candidate: {line}")
    uncovered = 0
    for index, line in enumerate(lines):
        if used[index]:
            continue
        uncovered += 1
        if verbose and kind == "error":
            print(f"          uncovered: {line}")
    return matched, uncovered, bad


def resolve_log_dir(explicit: str | None, suite: str) -> pathlib.Path | None:
    """Return a reject corpus's run directory, preferring the newest when none is named."""
    if explicit:
        candidate = pathlib.Path(explicit)
        return candidate if candidate.is_dir() else None
    current = REPO_ROOT / "work" / "log" / f"run-{suite}"
    if current.is_dir():
        return current
    runs = sorted(
        (path for path in (REPO_ROOT / "work" / "log").glob(f"run-{suite}-*") if path.is_dir()),
        key=lambda path: path.stat().st_mtime,
        reverse=True,
    )
    return runs[0] if runs else None


# Sorted the way the shell glob that this replaced ordered the list. Two differences from a
# plain `sorted()`: the file name sorts, not the case name (`-` precedes `.`, so
# `rej-x.c.log` comes before `rej-x-quoted.c.log`), and the comparison is a locale collation,
# which ignores `-` and compares letters -- so `rej-zfn-recursive.c.log` precedes
# `rej-zfn-recursive-indirect.c.log`. A code-point sort would invert those pairs and shuffle the
# verbose listing, which makes an otherwise identical run look like it changed.
def case_order(path: pathlib.Path) -> tuple[str, str]:
    stem = path.name[: -len(".c.log")][len("t_") :]
    return (re.sub(r"[-_]", "", stem).casefold(), path.name)


def fresh_stats() -> dict[str, int]:
    return {
        "cases": 0,
        "errors": 0,
        "notes": 0,
        "matched_errors": 0,
        "matched_notes": 0,
        "uncovered": 0,
        "mismatch": 0,
        "noann": 0,
        "nofile": 0,
    }


def check_corpus(log_dir: pathlib.Path, case_dir: pathlib.Path, label: str, verbose: bool) -> dict[str, int]:
    """Check one reject corpus against its transcript and return this corpus's counters."""
    stats = fresh_stats()
    if verbose:
        print(f"--- {label} (logs: {log_dir}) ---")

    for log in sorted(log_dir.glob("t_*.c.log"), key=case_order):
        name = log.name[: -len(".c.log")][len("t_") :]
        qualified = f"{label}/{name}"
        case = case_dir / f"{name}.zig"
        if not case.is_file():
            print(
                f"NOFILE    {qualified} (no {case}; the transcript predates a rename -- "
                f"rerun the reject matrix)"
            )
            stats["nofile"] += 1
            continue
        annotations = kind_annotations_of(case)
        lines = {kind: kind_lines_of(log, kind) for kind in ("error", "note")}
        stats["cases"] += 1
        if not annotations["error"]:
            print(f"NOANN     {qualified} (no '// error:' annotation)")
            stats["noann"] += 1
            continue

        case_bad = False
        error_matched, error_uncovered, error_bad = match_kind(
            "error", qualified, annotations["error"], lines["error"], verbose
        )
        case_bad |= error_bad
        note_matched, _, note_bad = match_kind(
            "note", qualified, annotations["note"], lines["note"], verbose
        )
        case_bad |= note_bad

        stats["errors"] += len(annotations["error"])
        stats["notes"] += len(annotations["note"])
        stats["matched_errors"] += error_matched
        stats["matched_notes"] += note_matched
        stats["uncovered"] += error_uncovered

        if case_bad:
            stats["mismatch"] += 1
        elif verbose:
            note = f"  (uncovered error lines={error_uncovered})" if error_uncovered > 0 else ""
            print(
                f"OK        {qualified}  (errors={len(annotations['error'])},"
                f" notes={len(annotations['note'])}, log_errors={len(lines['error'])}){note}"
            )
    return stats


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("-v", "--verbose", action="store_true", help="list OK cases and uncovered lines")
    parser.add_argument("log_dirs", nargs="*", help="reject log dir, then optional iterator-reject log dir")
    args = parser.parse_args(argv)
    if len(args.log_dirs) > len(CORPORA):
        print("too many log directories; expected reject and optional iterator-reject", file=sys.stderr)
        return 2

    if args.log_dirs:
        specs = tuple(
            (label, case_dir, explicit)
            for (label, case_dir, _), explicit in zip(CORPORA, args.log_dirs)
        )
    else:
        specs = tuple(
            (label, case_dir, None)
            for label, case_dir, suite in CORPORA
        )

    resolved: list[tuple[str, pathlib.Path, pathlib.Path]] = []
    for (label, case_dir, explicit), (_, _, suite) in zip(specs, CORPORA):
        log_dir = resolve_log_dir(explicit, suite)
        if log_dir is None:
            runner = "./work/run-reject.sh" if suite == "reject" else "./work/suites/run-iterator-reject.sh"
            print(f"no {suite} log directory found; run {runner} first", file=sys.stderr)
            return 2
        resolved.append((label, case_dir, log_dir))

    if args.verbose:
        print(f"=== reject annotation check (corpora={len(resolved)}) ===")

    totals = fresh_stats()
    for label, case_dir, log_dir in resolved:
        stats = check_corpus(log_dir, case_dir, label, args.verbose)
        for key, value in stats.items():
            totals[key] += value

    failed = any(totals[key] for key in ("mismatch", "noann", "nofile"))
    verdict = "FAIL" if failed else "OK"
    labels = ",".join(label for label, _, _ in resolved)
    print(
        f"annotation check: {verdict}  corpora={len(resolved)} cases={totals['cases']}"
        f" errors={totals['matched_errors']}/{totals['errors']}"
        f" notes={totals['matched_notes']}/{totals['notes']}"
        f" uncovered={totals['uncovered']}"
        f" mismatch={totals['mismatch']} noann={totals['noann']} nofile={totals['nofile']}"
        f" ({labels})"
    )
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
