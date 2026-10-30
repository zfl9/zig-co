"""Locate the repository root without counting directory levels.

A tool that spells its depth as `Path(__file__).resolve().parents[2]` keeps working right up until
the file moves one directory, at which point it silently points somewhere else -- the failure mode
that turns a layout change into a wrong-path hunt. Every tool lives one level below `work/tools/`
(the layout contract in docs/conventions.md section 1), but how deep `work/tools/` sits may change;
the repository root is identifiable by its own marker, `.git`, so ask for that instead.
"""

from __future__ import annotations

import pathlib


def find_repo_root(start: pathlib.Path | None = None) -> pathlib.Path:
    here = (start or pathlib.Path(__file__)).resolve()
    for candidate in (here, *here.parents):
        if (candidate / ".git").exists():
            return candidate
    raise RuntimeError(f"no .git above {here}: run this from inside the repository")


REPO_ROOT = find_repo_root()
