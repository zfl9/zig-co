#!/usr/bin/env python3
"""Pin one mistake to one error line in the rejection transcripts.

A propagated `error.AnalysisFail` means the failure was already reported, so a caller must not
render the same message again. When a validation is re-derived instead of reading its result, the
symptom is one file, line, column and text printed twice in a single log. The annotation gate
tolerates unclaimed error lines after a cascade, so only a duplicate scan can see this shape.

Only `error:` lines count. Repeated `note:` lines and repeated `referenced by` frames are normal:
two paths can point at the same declaration. The same message at two locations is two mistakes,
not one repeated diagnostic.
"""

import pathlib
import re
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

ERROR_LINE = re.compile(r"^[^ ].*:\d+:\d+: error: ")
DEFAULT_DIRS = ("work/log/run-reject", "work/log/run-iterator-reject")


def display(path: pathlib.Path) -> str:
    """Spell a path the way the gate's failure messages have always spelled it."""
    text = str(path)
    prefix = str(REPO_ROOT) + "/"
    return text[len(prefix):] if text.startswith(prefix) else text


def main(argv: list[str]) -> int:
    verbose = bool(argv) and argv[0] in ("-v", "--verbose")
    if verbose:
        argv = argv[1:]
    directories = (
        [REPO_ROOT / name for name in DEFAULT_DIRS]
        if not argv
        else [pathlib.Path(name) for name in argv]
    )

    for directory in directories:
        if not directory.is_dir():
            print(
                f"no log directory at {directory}; run ./work/run-reject.sh or "
                "./work/suites/run-iterator-reject.sh first",
                file=sys.stderr,
            )
            return 2

    logs = []
    for directory in directories:
        found = sorted(path for path in directory.glob("t_*.log") if path.is_file())
        if not found:
            print(
                "duplicate diagnostics check: FAIL -- no t_*.log under "
                f"{display(directory)}",
                file=sys.stderr,
            )
            return 1
        logs.extend(found)

    counts: dict[tuple[str, str], int] = {}
    total_errors = 0
    for path in logs:
        for line in path.read_text().splitlines():
            if not ERROR_LINE.match(line):
                continue
            total_errors += 1
            key = (str(path), line)
            counts[key] = counts.get(key, 0) + 1

    report = sorted(
        f"{path}\t{number}\t{line}"
        for (path, line), number in counts.items()
        if number >= 2
    )

    if verbose:
        print(f"corpora={len(directories)} logs={len(logs)} error_lines={total_errors}")
        # Failure detail goes to stderr; flush first so a combined capture keeps the count line first.
        sys.stdout.flush()
    if total_errors == 0:
        print(
            f"duplicate diagnostics check: FAIL -- {len(logs)} log(s) but no error line; "
            "wrong directory?",
            file=sys.stderr,
        )
        return 1

    if report:
        for entry in report:
            log_file, times, message = entry.split("\t", 2)
            print(f"DUPLICATE {display(pathlib.Path(log_file))} x{times}: {message}", file=sys.stderr)
        print(
            f"duplicate diagnostics check: FAIL  duplicate(s)={len(report)} over "
            f"{len(logs)} log(s)",
            file=sys.stderr,
        )
        return 1

    print(
        "duplicate diagnostics check: OK  "
        f"corpora={len(directories)} logs={len(logs)} error_lines={total_errors} duplicates=0"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
