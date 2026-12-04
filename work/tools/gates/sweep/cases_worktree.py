"""Teeth for the work/log, work/tmp and work/cache layout contract."""

from __future__ import annotations

from fixtures import Fixtures
from runner import ExpectRed, case


def _hygiene(ctx: Fixtures, pattern: str, env: dict[str, str] | None = None):
    return ExpectRed(pattern, ctx.gate("check-work-tree-hygiene.sh", ctx.dir(), env=env))


def _empty_tree(ctx: Fixtures) -> None:
    for directory in ("log", "tmp", "cache"):
        (ctx.dir() / directory).mkdir(parents=True, exist_ok=True)


@case(name="hyg")
def hyg(ctx: Fixtures):
    _empty_tree(ctx)
    run = ctx.path("log/run-tests-0101-000000")
    run.mkdir(parents=True)
    (run / "matrix.log").write_text("PASS x\n")
    ctx.write("log/stray.txt", "")
    return _hygiene(ctx, "loose file")


@case(name="hyg-suite")
def hyg_suite(ctx: Fixtures):
    _empty_tree(ctx)
    run = ctx.path("log/run-retired-0101-000000")
    run.mkdir(parents=True)
    (run / "matrix.log").write_text("PASS x\n")
    return _hygiene(ctx, "no entry point runs a suite named")


@case(name="hyg-tmp")
def hyg_tmp(ctx: Fixtures):
    _empty_tree(ctx)
    ctx.write("tmp/leftover.txt", "")
    return _hygiene(ctx, "work/tmp/leftover.txt: a loose file")


@case(name="hyg-tmp-dir")
def hyg_tmp_dir(ctx: Fixtures):
    _empty_tree(ctx)
    (ctx.dir() / "tmp/cache").mkdir(parents=True)
    return _hygiene(ctx, "work/tmp/cache: compiler caches live in work/cache")


@case(name="hyg-cache-role")
def hyg_cache_role(ctx: Fixtures):
    _empty_tree(ctx)
    ctx.write("tools/rogue.sh", "#!/bin/bash\nzig_co_use_cache " + "local\n")
    return _hygiene(ctx, "a script must name its cache role")


@case(name="hyg-mode")
def hyg_mode(ctx: Fixtures):
    _empty_tree(ctx)
    script = ctx.write("tools/gate.sh", "#!/bin/bash\nzig_co_cache tests/local\n")
    script.chmod(0o644)
    return _hygiene(ctx, "has a shebang but is not executable")


@case(name="hyg-log-dir")
def hyg_log_dir(ctx: Fixtures):
    _empty_tree(ctx)
    (ctx.dir() / "log/notes").mkdir(parents=True)
    return _hygiene(ctx, "work/log/notes: a directory that is not run-<suite>-<stamp>")


@case(name="hyg-cache")
def hyg_cache(ctx: Fixtures):
    _empty_tree(ctx)
    (ctx.dir() / "cache/tests").mkdir(parents=True)
    ctx.path("cache/tests/blob").write_bytes(bytes(2 * 1024 * 1024))
    return _hygiene(ctx, "over its .* budget", env={"ZIG_CO_TESTS_CACHE_MB": "1"})


@case(name="hyg-cache-file")
def hyg_cache_file(ctx: Fixtures):
    _empty_tree(ctx)
    ctx.write("cache/stray.txt", "")
    return _hygiene(ctx, "work/cache/stray.txt: a loose file at the top level")


@case(name="hyg-cache-group")
def hyg_cache_group(ctx: Fixtures):
    _empty_tree(ctx)
    (ctx.dir() / "cache/unknown").mkdir(parents=True)
    return _hygiene(ctx, "work/cache/unknown: not a cache group")


@case(name="hyg-link")
def hyg_link(ctx: Fixtures):
    _empty_tree(ctx)
    run = ctx.path("log/run-tests-0101-000000")
    run.mkdir(parents=True)
    (run / "matrix.log").write_text("PASS x\n")
    (ctx.dir() / "log/run-reject").symlink_to("run-tests-0101-000000")
    return _hygiene(ctx, "not a run of this suite")


@case(name="hyg-pyc")
def hyg_pyc(ctx: Fixtures):
    _empty_tree(ctx)
    ctx.write("tools/lib/__pycache__/repo.cpython-312.pyc", "x")
    return _hygiene(ctx, "bytecode in the source tree")
