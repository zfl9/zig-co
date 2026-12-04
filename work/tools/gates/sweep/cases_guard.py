"""Teeth that check a gate's own derivation, not just its command exit code."""

from __future__ import annotations

import importlib.util
import pathlib

from fixtures import Fixtures
from runner import ExpectCheck, case

ANCHOR = 'fn noteZYield(astgen: *AstGen, node: Ast.Node.Index) InnerError!void {'
WRAPPER = (
    'fn sweepScopeOrFail(astgen: *AstGen, node: Ast.Node.Index, comptime msg: []const u8) InnerError!*ZFnScope {\n'
    '    const top = astgen.zFnScopeTop() orelse return astgen.failNode(node, msg, .{});\n'
    '    return top;\n'
    '}\n\n'
)


def _load_gate_module(path: pathlib.Path):
    spec = importlib.util.spec_from_file_location("sweep_guard_coverage", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _forwarder_derived(path: pathlib.Path, tools: pathlib.Path) -> bool:
    gate = _load_gate_module(tools / "check-guard-coverage.py")
    record = gate.load_files([path])[str(path)]
    source = gate.SourceText(path, record)
    return "sweepScopeOrFail" in gate.forwarding_helpers(str(path), record, source)


@case
def guard_forwarder(ctx: Fixtures):
    path = ctx.copy_repo("lib/std/zig/AstGen.zig")
    ctx.replace_once(path, ANCHOR, WRAPPER + ANCHOR)
    return ExpectCheck(
        "a message-forwarding wrapper is derived from its shape",
        lambda: _forwarder_derived(path, ctx.tools),
    )
