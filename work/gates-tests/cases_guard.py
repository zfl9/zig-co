"""Gate tests that check a gate's own derivation, not just its command exit code."""

from __future__ import annotations

import importlib.util
import pathlib

from fixtures import Fixtures
from runner import ExpectCheck, ExpectOutput, ExpectRed, case

ANCHOR_ASTGEN = 'fn noteZYield(astgen: *AstGen, node: Ast.Node.Index) InnerError!void {'
WRAPPER_ASTGEN = (
    'fn gateTestScopeOrFail(astgen: *AstGen, node: Ast.Node.Index, comptime msg: []const u8) InnerError!*ZFnScope {\n'
    '    const top = astgen.zFnScopeTop() orelse return astgen.failNode(node, msg, .{});\n'
    '    return top;\n'
    '}\n\n'
)
ANCHOR_SEMA = 'pub fn errMsg('
HOP_WRAPPER = (
    'fn gateTestHopOne(sema: *Sema, block: *Block, src: LazySrcLoc, comptime msg: []const u8) CompileError!void {\n'
    '    return sema.failIfComptime(block, src, msg);\n'
    '}\n\n'
)
ERRMSG_GUARD = (
    'fn gateTestErrMsgGuard(sema: *Sema, src: LazySrcLoc) Allocator.Error!*Zcu.ErrorMsg {\n'
    '    return sema.errMsg(src, "zfn gates-tests guard", .{});\n'
    '}\n\n'
)


def _load_gate_module(path: pathlib.Path):
    spec = importlib.util.spec_from_file_location("gates_tests_guard_coverage", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _gate(path: pathlib.Path, tools: pathlib.Path):
    module = _load_gate_module(tools / "check-guard-coverage.py")
    record = module.load_files([path])[str(path)]
    source = module.SourceText(path, record)
    return module, record, source


@case
def guard_concat(ctx: Fixtures):
    return ExpectOutput(
        r"the allocation size in a u32 \(maximum \{d\}\)",
        ctx.gate("check-guard-coverage.py", "-v"),
    )


@case
def guard_pins(ctx: Fixtures):
    path = ctx.copy(ctx.tools / "allowlist-guard-coverage.txt", "allowlist.txt")
    text = path.read_text()
    old = "pin: tests-reject/rej-spawn-not-zfn.zig"
    if old not in text:
        raise RuntimeError(f"{path}: the allowlist lost its zfn-callee pin")
    path.write_text(text.replace(old, "pin: tests-reject/rej-spawn-absent.zig", 1))
    return ExpectRed("allowlist pin: FAIL",
                     ctx.gate("check-guard-coverage.py", "--allowlist", path))


@case(name="guard_forwarder")
def guard_forwarder(ctx: Fixtures):
    path = ctx.copy_repo("lib/std/zig/AstGen.zig")
    ctx.replace_once(path, ANCHOR_ASTGEN, WRAPPER_ASTGEN + ANCHOR_ASTGEN)

    def derived() -> bool:
        gate, record, source = _gate(path, ctx.tools)
        return "gateTestScopeOrFail" in gate.forwarding_helpers(str(path), record, source)

    return ExpectCheck("a message-forwarding wrapper is derived from its shape", derived)


@case
def guard_forwarder_chain(ctx: Fixtures):
    path = ctx.copy_repo("src/Sema.zig")
    ctx.replace_once(path, ANCHOR_SEMA, HOP_WRAPPER + ANCHOR_SEMA)

    def derived() -> bool:
        gate, record, source = _gate(path, ctx.tools)
        found = gate.forwarding_helpers(str(path), record, source)
        return {"failIfComptime", "gateTestHopOne"} <= set(found)

    return ExpectCheck("a wrapper above a discovered hop is derived", derived)


@case
def guard_errmsg(ctx: Fixtures):
    path = ctx.copy_repo("src/Sema.zig")
    ctx.replace_once(path, ANCHOR_SEMA, ERRMSG_GUARD + ANCHOR_SEMA)

    def inventoried() -> bool:
        gate, record, source = _gate(path, ctx.tools)
        inventory, _ = gate.guard_inventory({str(path): record}, {str(path): source})
        return any(message == "zfn gates-tests guard" for _, message in inventory)

    return ExpectCheck("a message built by errMsg enters the inventory", inventoried)


@case
def guard_stale(ctx: Fixtures):
    path = ctx.copy(ctx.tools / "allowlist-guard-coverage.txt", "allowlist.txt")
    ctx.append(path, "a guard message no source produces any more # stale on purpose\n")
    return ExpectRed("allowlist stale: FAIL",
                     ctx.gate("check-guard-coverage.py", "--allowlist", path))
