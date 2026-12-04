"""Where the repository is, and where under it a tool may write.

A tool that spells its depth as `Path(__file__).resolve().parents[2]` keeps working right up until
the file moves one directory, at which point it silently points somewhere else -- the failure mode
that turns a layout change into a wrong-path hunt. The repository root is identifiable by its own
marker, `.git`, so ask for that instead; lib/dir.sh uses the same rule, so the shell and the Python
tools cannot disagree about where the root is.

The directory constants below are read-only. A Python tool does not create directories, trim caches
or prune runs -- lib/dir.sh owns that -- it *names* a path so the tool never depends on the caller's
working directory. `anchor`, `display` and `newest_run_dir` are the conversions a tool may use:
they only name paths, for input resolution, messages and read-only evidence lookup. Creating,
trimming and locking still belong to lib/dir.sh.
"""

from __future__ import annotations

import pathlib
import sys

# The tools that import this tree set this flag before their first import, because a hand run has
# no work script to export PYTHONDONTWRITEBYTECODE and the work-tree gate refuses bytecode in the
# source tree. This line cannot cover its own module -- the .pyc is written before the body runs --
# it covers everything imported after it.
sys.dont_write_bytecode = True


def find_repo_root(start: pathlib.Path | None = None) -> pathlib.Path:
    here = (start or pathlib.Path(__file__)).resolve()
    for candidate in (here, *here.parents):
        if (candidate / ".git").exists():
            return candidate
    raise RuntimeError(f"no .git above {here}: run this from inside the repository")


REPO_ROOT = find_repo_root()
WORK_DIR = REPO_ROOT / "work"
CACHE_ROOT = WORK_DIR / "cache"
LOG_ROOT = WORK_DIR / "log"
TMP_ROOT = WORK_DIR / "tmp"


def anchor(path: str | pathlib.Path) -> pathlib.Path:
    """Resolve a repository-relative path against the root, never against the current directory."""
    resolved = pathlib.Path(path)
    return resolved if resolved.is_absolute() else REPO_ROOT / resolved


def display(path: str | pathlib.Path) -> str:
    """Spell a path relative to the repository in a message, without depending on the cwd."""
    resolved = pathlib.Path(path).resolve()
    try:
        return resolved.relative_to(REPO_ROOT).as_posix()
    except ValueError:
        return str(path)


def newest_run_dir(
    pattern: str = "run-*",
    *,
    root: pathlib.Path | None = None,
    by: str = "name",
) -> pathlib.Path:
    """Pick the newest matching run directory under a log root.

    Stamped names sort chronologically, so `by="name"` is the default. Callers that also accept
    unstamped directories use `by="mtime"` instead; both spell the rule in one place.
    """
    base = pathlib.Path(root) if root is not None else LOG_ROOT
    directories = [path for path in base.glob(pattern) if path.is_dir()]
    if not directories:
        raise RuntimeError(f"no {pattern} directory under {base}")
    if by == "mtime":
        return max(directories, key=lambda path: path.stat().st_mtime)
    if by == "name":
        return max(directories)
    raise ValueError(f"unknown newest-run ordering: {by}")
