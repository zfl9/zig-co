"""Teeth for the work/log, work/tmp and work/cache layout contract."""

from __future__ import annotations

from fixtures import Fixtures
from runner import ExpectRed, case


@case(name="hyg-pyc")
def hyg_pyc(ctx: Fixtures):
    root = ctx.dir()
    for directory in ("log", "tmp", "cache", "tools/lib/__pycache__"):
        (root / directory).mkdir(parents=True, exist_ok=True)
    (root / "tools/lib/__pycache__/repo.cpython-312.pyc").write_text("x")
    return ExpectRed(
        "bytecode in the source tree",
        ctx.gate("check-work-tree-hygiene.sh", root),
    )
