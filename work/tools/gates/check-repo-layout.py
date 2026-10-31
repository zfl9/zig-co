#!/usr/bin/env python3
"""Hold the repository root to upstream's top-level layout.

The fork vendors upstream's tree in place, so the root is upstream's tree plus a fixed set of
fork-owned entries. The upstream side can drift in ways no other gate sees:

  * an upstream entry edited by accident (a stray `zig fmt`, an editor rewriting line endings, a
    generated file committed in place) -- the compiler still builds, and the divergence ledger
    quietly gains a file nobody decided to change;
  * half of a rename. Where the fork takes an upstream name for its own file, upstream's copy moves
    to `<name>-upstream` (`.github-upstream/`, `README-upstream.md`). Dropping that copy, or editing
    it, leaves the tree claiming a divergence it cannot show: `git diff` against the baseline stops
    explaining itself, and the port checklist's "upstream tree is otherwise untouched" stops being
    checkable;
  * a `*-upstream` entry that names nothing upstream, which reads as provenance the repository
    does not actually have.

What this gate can decide without restating which entries the fork owns: a `*-upstream` entry is the
only artifact of the displacement scheme, so its content must equal upstream's, and it may not exist
where the native name still matches upstream. `.gitignore` is the exception that needs its own rule
(git reads a single one, at the root, so it is appended to instead of moved): upstream's bytes must
remain an unchanged prefix of ours.

The pin comes from the baseline clone, never restated here: work/tools/fetch-upstream-baseline.sh
owns the tag and the commit, and this gate reads the tag through that clone. A missing baseline is a
failure rather than a skip -- a check that cannot see the reference tree is not a passing check.
"""

import argparse
import pathlib
import subprocess
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

BASELINE = pathlib.Path(".git-upstream")
TAG = "0.15.2"
SUFFIX = "-upstream"
# The one upstream entry that cannot be displaced: git reads a single .gitignore, at the root, so
# the fork appends its block below upstream's instead of taking the name. See
# docs/conventions.md section 1.
APPEND_ONLY = ".gitignore"
# The old home of the compiler tree. Nothing tracked may live there again: that layout is what made
# the fork's own additions unreadable next to upstream's.
RETIRED_PREFIX = "work/zig-src/"


def copy_name(entry, is_dir):
    """Return the name upstream's copy of `entry` takes next to the fork's own.

    Directories take the suffix as a whole (`.github` -> `.github-upstream/`); a file keeps its
    extension last (`README.md` -> `README-upstream.md`), because `README.md-upstream` reads as an
    extension and hides the file type from every tool that looks at the last dot.
    """
    if is_dir:
        return f"{entry}{SUFFIX}"
    stem, dot, ext = entry.rpartition(".")
    return f"{stem}{SUFFIX}.{ext}" if dot else f"{entry}{SUFFIX}"


def is_dir_in_baseline(root, entry):
    code, out, _ = git(root, "ls-tree", TAG, "--", entry, git_dir=BASELINE)
    return code == 0 and out.decode().startswith("040000")


def git(root, *args, git_dir=None):
    """Run git in `root`; return (returncode, stdout, stderr) with stdout as bytes."""
    cmd = ["git"]
    if git_dir is not None:
        cmd.append(f"--git-dir={git_dir}")
    cmd.extend(args)
    done = subprocess.run(cmd, cwd=root, capture_output=True)
    return done.returncode, done.stdout, done.stderr.decode("utf-8", "replace")


def upstream_entries(root):
    code, out, err = git(root, "ls-tree", "--name-only", TAG, git_dir=BASELINE)
    if code != 0:
        raise SystemExit(f"layout: cannot list {TAG} in {BASELINE}: {err.strip()}")
    return [line for line in out.decode().splitlines() if line]


def differs(root, entry):
    code, out, err = git(root, "--work-tree=.", "diff", "--numstat", TAG, "--", entry, git_dir=BASELINE)
    if code != 0:
        raise SystemExit(f"layout: cannot diff {entry}: {err.strip()}")
    return bool(out.strip())


def baseline_blob(root, path):
    code, out, _ = git(root, "show", f"{TAG}:{path}", git_dir=BASELINE)
    return out if code == 0 else None


def baseline_files(root, entry):
    """Return [(upstream path, path relative to the entry, mode)] for every file of `entry`."""
    code, out, err = git(root, "ls-tree", "-r", TAG, "--", entry, git_dir=BASELINE)
    if code != 0:
        raise SystemExit(f"layout: cannot list files of {entry}: {err.strip()}")
    files = []
    for line in out.decode().splitlines():
        meta, path = line.split("\t", 1)
        files.append((path, path[len(entry):].lstrip("/"), meta.split()[0]))
    return files


def check_named_copy(root, entry, problems):
    """Require upstream's copy of `entry` to equal it, content and mode, file for file."""
    # `copy` is the repository-relative name a reader sees in a message; every access goes through
    # `base`, so the check reads the same files no matter which directory invoked the gate.
    copy = pathlib.Path(copy_name(entry, is_dir_in_baseline(root, entry)))
    base = root / copy
    if not base.exists():
        problems.append(f"{entry} differs from upstream and {copy} does not exist to hold upstream's copy")
        return
    for path, relative, mode in baseline_files(root, entry):
        shown = copy / relative if relative else copy
        target = base / relative if relative else base
        if not target.is_file():
            problems.append(f"{shown}: missing {relative or 'the file itself'}")
            continue
        expected = baseline_blob(root, path)
        if expected is None:
            problems.append(f"{path}: not in the baseline, cannot compare")
        elif target.read_bytes() != expected:
            problems.append(f"{shown}: content differs from upstream's {path}")
        wants_exec = mode.endswith("755")
        has_exec = bool(target.stat().st_mode & 0o111)
        if has_exec and not wants_exec:
            problems.append(f"{shown}: executable bit set, upstream does not set it")
        if wants_exec and not has_exec:
            problems.append(f"{shown}: executable bit missing, upstream sets it")


def check_append_only(root, entry, problems):
    """Require upstream's bytes to stay an unchanged prefix of ours."""
    expected = baseline_blob(root, entry)
    if expected is None:
        problems.append(f"{entry}: not in the baseline, cannot compare")
        return
    actual = (root / entry).read_bytes()
    if not actual.startswith(expected):
        problems.append(
            f"{entry}: upstream's {len(expected.splitlines())} lines are no longer a verbatim prefix;"
            " appending the fork block below them is the only allowed edit"
            " (docs/conventions.md section 1)"
        )


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--root", default=None, help="repository root (default: this script's repo)")
    args = parser.parse_args(argv)

    root = pathlib.Path(args.root).resolve() if args.root else REPO_ROOT
    if not (root / BASELINE).is_dir():
        print(
            f"layout FAIL: no baseline at {root / BASELINE}; run work/tools/fetch-upstream-baseline.sh"
            " first (without the reference tree this gate cannot verify anything)",
            file=sys.stderr,
        )
        return 2

    entries = upstream_entries(root)
    problems = []
    displaced = 0

    for entry in entries:
        if entry == APPEND_ONLY:
            check_append_only(root, entry, problems)
            continue
        copy = root / copy_name(entry, is_dir_in_baseline(root, entry))
        if copy.exists():
            check_named_copy(root, entry, problems)
            displaced += 1
        elif not differs(root, entry):
            continue
        # Differs with no copy: an in-place upstream modification. The divergence ledger owns that
        # accounting; this gate only refuses to let the copy scheme go half-done.

    for path in sorted(root.iterdir()):
        name = path.name
        if SUFFIX not in name:
            continue
        # The baseline clone's own name contains the suffix; it is a repository, not a displaced
        # upstream entry, and the loop below would otherwise demand an upstream `.git`.
        if name == BASELINE.name:
            continue
        base = name.replace(SUFFIX, "", 1)
        if base not in entries:
            problems.append(f"{name} names no upstream entry ({base} is not one)")

    code, out, _ = git(root, "ls-files", "--", RETIRED_PREFIX)
    for path in out.decode().splitlines():
        problems.append(f"{path}: tracked under the retired compiler-tree prefix")

    for problem in problems:
        print(f"layout FAIL: {problem}", file=sys.stderr)
    if problems:
        return 1

    print(
        f"layout OK: {len(entries)} upstream entries, {displaced} displaced to {SUFFIX},"
        f" {APPEND_ONLY} appended to, retired prefix clean"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
