"""Teeth with computed expectations, copied gate sources or richer fixtures."""

from __future__ import annotations

import re
import subprocess

from fixtures import Fixtures
from runner import ExpectCheck, ExpectGreen, ExpectRed, case, run_command


@case
def view_liveness(ctx: Fixtures):
    root = ctx.clone_pass()
    path = root / "z_lowering/AirView.zig"
    probe = """
fn view_liveness_probe(sema: *Sema) void {
    const view = airOf(sema);
    _ = sema.addExtra(Air.Block{ .body_len = 0 });
    _ = view.instructions;
}
"""
    text = path.read_text() + probe
    path.write_text(text)
    lines = text.splitlines()
    capture = next(
        index for index, line in enumerate(lines, 1)
        if line.strip() == "const view = airOf(sema);"
        and "view_liveness_probe" in "\n".join(lines[max(0, index - 3):index])
    )
    return ExpectRed(
        f"AirView.zig:{capture}: .*is read at line {capture + 2} ",
        ctx.gate("check-air-view-liveness.py", root / "z_lowering.zig"),
    )


@case
def borrow_slash(ctx: Fixtures):
    root = ctx.clone_pass()
    path = root / "z_lowering/PointerFlow.zig"
    text = path.read_text()
    anchor = "pub fn escapesByTagAlone(tag: Air.Inst.Tag) bool {"
    if text.count(anchor) != 1:
        raise RuntimeError(f"{path}: the escapesByTagAlone anchor moved")
    brace = text.index("{", text.index(")", text.index(anchor)))
    growth = '\n    log.debug("a // b", .{}); try self.writer.append(.nop, .{});\n'
    path.write_text(text[:brace + 1] + growth + text[brace + 1:])

    def impure_count(source: str) -> int | None:
        completed = subprocess.run(
            ["python3", str(ctx.tools / "check-borrow-lifetimes.py"), source],
            cwd=ctx.repo, capture_output=True, text=True, errors="replace",
        )
        match = re.search(r"\((\d+) impure scopes\)", completed.stdout + completed.stderr)
        return int(match.group(1)) if completed.returncode == 0 and match else None

    def counted() -> bool:
        base = impure_count(str(ctx.repo / "src/z_lowering.zig"))
        doctored = impure_count(str(root / "z_lowering.zig"))
        return base is not None and doctored == base + 1

    return ExpectCheck("the growth behind the string's // still marks the scope impure", counted)


@case
def source_set_rebase(ctx: Fixtures):
    for directory in ("lib", "gates"):
        (ctx.dir() / directory).mkdir(parents=True, exist_ok=True)
    ctx.copy(ctx.tools.parent / "lib/lowering_sources.py", "lib/lowering_sources.py")
    ctx.copy(ctx.tools / "check-source-set-rebase.py", "gates/check-source-set-rebase.py")
    old = """            items = [shift(item, start) for item in record[name]]
            rebase_identifiers(items, file_bases, name)
            if name == "containers":
                for item in items:
                    item["field_start"] += field_index
            elif name == "anonymous_containers":
                for item in items:
                    item["field_start"] += anonymous_field_index"""
    new = """            items = [{**item} for item in record[name]]
            rebase_identifiers(items, file_bases, name)
            for item in items:
                for key in ("span", "body_span", "return_type_span", "type_span", "condition_span", "else_span"):
                    if key in item:
                        item[key] = shift(item[key], start)
                if name == "switches":
                    item["cases"] = [shift(case, start) for case in item.get("cases", ())]
                if name == "containers":
                    item["field_start"] += field_index
                elif name == "anonymous_containers":
                    item["field_start"] += anonymous_field_index"""
    ctx.replace_once(ctx.path("lib/lowering_sources.py"), old, new)
    pythonpath = ":".join([
        str(ctx.path("lib")), str(ctx.tools.parent / "source-ast"), str(ctx.tools.parent / "lib"),
    ])
    return ExpectRed("first_param_type_span is .*expected",
                     ctx.command("python3", ctx.path("gates/check-source-set-rebase.py"),
                                 env={"PYTHONPATH": pythonpath}))


def _layout_tooth(ctx: Fixtures, gap: bool) -> object:
    root = ctx.clone_pass()
    fields = "".join(f"        field_{index}: u32 = {index},\n" for index in range(50))
    text = (
        "const StandIn = struct { marker: u8 = 0 };\n\n"
        "fn build(comptime T: type) type {\n"
        "    const read_only = T == void;\n"
        "    const SemaPtr = if (read_only) *const StandIn else *const StandIn;\n"
        + ("\n" if gap else "")
        + "    return struct {\n"
        + fields
        + "        const Child = struct {\n            value: u8 = 0,\n        };\n"
        + "    };\n}\n"
    )
    (root / "z_lowering/LayoutTooth.zig").write_text(text)
    return root


@case
def source_layout_tail(ctx: Fixtures):
    root = _layout_tooth(ctx, gap=False)
    return ExpectRed("line [0-9]+: one blank line before the returned container",
                     ctx.gate("tidy-zig-layout.py", "--check", "-v", "--root", root / "z_lowering"))


@case
def source_layout_tail_ok(ctx: Fixtures):
    root = _layout_tooth(ctx, gap=True)
    return ExpectGreen(ctx.gate("tidy-zig-layout.py", "--check", "-v", "--root", root / "z_lowering"))


NESTED_RETURN = """fn outer() type {
    const Inner = struct {
        fn build() type {
            const Deep = struct { x: u8 };
            return Deep;
        }
    };
    _ = Inner;
    const N = 4;
    return struct {
        slots: [N]u8,
    };
}
"""


@case
def source_layout_nested_return(ctx: Fixtures):
    path = ctx.write("probe.zig", NESTED_RETURN)
    return ExpectRed("before the returned container in outer",
                     ctx.gate("tidy-zig-layout.py", "--check", "-v", "--root", path))


@case
def source_layout_nested_return_helper(ctx: Fixtures):
    path = ctx.path("probe.zig")
    if not path.exists():
        path.write_text(NESTED_RETURN)
    return ExpectRed("before the returned container in build",
                     ctx.gate("tidy-zig-layout.py", "--check", "-v", "--root", path))


@case
def source_layout_nested_return_idempotent(ctx: Fixtures):
    if not ctx.path("probe.zig").exists():
        ctx.write("probe.zig", NESTED_RETURN)
    fixed = ctx.copy(ctx.path("probe.zig"), "fixed.zig")
    rc, output = run_command(ctx.gate("tidy-zig-layout.py", "--blank-lines", "--apply", "--root", fixed), ctx.repo)
    if rc != 0:
        raise RuntimeError(f"applying the layout plan failed: {output}")
    return ExpectGreen(ctx.gate("tidy-zig-layout.py", "--blank-lines", "--check", "-v", "--root", fixed))


@case
def source_layout_local_container_non_return(ctx: Fixtures):
    path = ctx.write("probe.zig", """fn explain() bool {
    const Evidence = struct { value: u8 };
    const flag = true;
    return flag;
}
""")
    return ExpectGreen(ctx.gate("tidy-zig-layout.py", "--check", "-v", "--root", path))


@case
def walk_vacant(ctx: Fixtures):
    root = ctx.clone_pass()
    source = (ctx.repo / "src/Sema.zig").read_text()
    start = source.index("fn zirWasmMemorySize(")
    end_marker = "fn zirWasmMemoryGroup" if "fn zirWasmMemoryGroup" in source[start:] else "fn zirWasmMemoryGrow"
    end = source.index(end_marker, start)
    body = source[start:end]
    if body.count(".operand = .none,") != 1:
        raise RuntimeError("the vacant-slot acknowledgement moved")
    path = ctx.write("Sema.zig", source[:start] + body.replace(".operand = .none,", ".operand = .none_but_filled,", 1) + source[end:])
    return ExpectRed("zirWasmMemorySize no longer leaves the operand slot",
                     ctx.gate("check-walk-lockstep.py", root / "z_lowering.zig",
                              ctx.repo / "src/Air.zig", ctx.repo / "src/Air/Liveness.zig", path))


@case
def failure_origins(ctx: Fixtures):
    root = ctx.clone_pass()
    old = (
        '        log.debug("failure: {s}", .{origin});\n'
        '        return .{ .internal = .{ .decode = .{ .air = origin } } };\n'
    )
    new = (
        '        log.debug("walk-origin: {s}", .{origin});\n'
        '        return .{ .internal = .{ .decode = .{ .air = origin } } };\n'
    )
    ctx.replace_once(root / "z_lowering/FailureChannel.zig", old, new)
    return ExpectRed("does not write a failure record",
                     ctx.gate("check-failure-origins.py", "--file", root / "z_lowering.zig"))


@case
def failure_origins_owner_collision(ctx: Fixtures):
    root = ctx.clone_pass()
    ctx.append(root / "z_lowering.zig", """
const HelperNameCollisionProbe = struct {
    fn emittedBody(self: *const HelperNameCollisionProbe) u32 {
        _ = self;
        return 0;
    }
};
""")
    return ExpectGreen(ctx.gate("check-failure-origins.py", "--file", root / "z_lowering.zig"))


@case
def failure_origins_wrong_owner(ctx: Fixtures):
    root = ctx.clone_pass()
    old = "pub fn emittedBody(self: *const FlatBody) []const Air.Inst.Index {\n    return self.emitted_body.items;\n}"
    new = (
        "pub fn emittedBody(self: *const FlatBody) []const Air.Inst.Index {\n"
        '    log.debug("failure: {s}", .{"probe"});\n'
        "    return self.emitted_body.items;\n"
        "}"
    )
    ctx.replace_once(root / "z_lowering/FlatBody.zig", old, new)
    return ExpectRed("writes a failure record but is not a failure helper",
                     ctx.gate("check-failure-origins.py", "--file", root / "z_lowering.zig"))


@case
def log_schema(ctx: Fixtures):
    root = ctx.clone_pass()
    old = 'log.debug("rollback: func={d}", .{@intFromEnum(self.func_index)});'
    new = 'log.debug("rollback failed: func={d}", .{@intFromEnum(self.func_index)});'
    ctx.replace_once(root / "z_lowering/Session.zig", old, new)
    return ExpectRed("unknown log event",
                     ctx.gate("check-log-schema.py", "--file", root / "z_lowering.zig"))


@case
def log_schema_fmt(ctx: Fixtures):
    root = ctx.clone_pass()
    ctx.replace_once(root / "z_lowering/AirChecks.zig",
                     '"payload_offset={d} body_len={d} air_len={d}"',
                     '"payload_offset={d} body_len_extra={d} air_len={d}"')
    return ExpectRed("unknown helper field key",
                     ctx.gate("check-log-schema.py", "--file", root / "z_lowering.zig"))


@case
def log_schema_owner_collision(ctx: Fixtures):
    root = ctx.clone_pass()
    ctx.append(root / "z_lowering.zig", """
const LogHelperNameCollisionProbe = struct {
    fn emittedBody(self: *const LogHelperNameCollisionProbe) u32 {
        _ = self;
        return 0;
    }
    fn probe(self: *const LogHelperNameCollisionProbe) u32 {
        return self.emittedBody();
    }
};
""")
    return ExpectGreen(ctx.gate("check-log-schema.py", "--file", root / "z_lowering.zig"))


@case
def log_schema_emitted_body_fmt(ctx: Fixtures):
    root = ctx.clone_pass()
    ctx.replace_once(root / "z_lowering/EmittedBody.zig",
                     '.emittedBody(.label_id_duplicate, "label_id={d}"',
                     '.emittedBody(.label_id_duplicate, "label_id_extra={d}"')
    return ExpectRed("unknown helper field key",
                     ctx.gate("check-log-schema.py", "--file", root / "z_lowering.zig"))


@case
def log_schema_doc(ctx: Fixtures):
    path = ctx.copy_repo("docs/failure-handling.md")
    ctx.replace_once(path, "`z-inst-counts: func=", "`z-inst-countz: func=")
    return ExpectRed("in EVENTS but not documented", ctx.gate("check-log-schema.py", "--doc", path))


@case
def log_schema_promotion(ctx: Fixtures):
    root = ctx.clone_pass()
    path = root / "z_lowering/PointerFlow.zig"
    text = path.read_text()
    start = text.index("const PromotionReason = enum {")
    end = text.index("\n};", start)
    old = "    crosses_suspend,\n"
    if text.count(old, start, end) != 1:
        raise RuntimeError(f"{path}: the promotion reason anchor moved")
    at = text.rindex(old, start, end)
    path.write_text(text[:at] + old + "    sweep_extra,\n" + text[at + len(old):])
    return ExpectRed("promotion reason .sweep_extra. is declared",
                     ctx.gate("check-log-schema.py", "--file", root / "z_lowering.zig"))


@case
def log_schema_operand_kind(ctx: Fixtures):
    root = ctx.clone_pass()
    ctx.replace_once(root / "z_lowering/BodyPrologue.zig",
                     "payload_kind={s} payload_offset={d}", "payload_region={s} payload_offset={d}")
    return ExpectRed("unknown helper field key `payload_region`",
                     ctx.gate("check-log-schema.py", "--file", root / "z_lowering.zig"))


@case
def source_ast_stock(ctx: Fixtures):
    script = ctx.write_script("zig", "#!/bin/sh\necho \"0.15.2\"\n")
    return ExpectRed("requires this fork's compiler",
                     ctx.command(ctx.tools.parent / "source-ast/run.sh", "version",
                                 env={"ZIG_CO_ZIG": str(script)}))


@case
def source_ast_fork(ctx: Fixtures):
    script = ctx.write_script("zig", "#!/bin/sh\necho \"0.15.2+co.deadbeef\"\n")
    return ExpectGreen(ctx.command(ctx.tools.parent / "source-ast/run.sh", "version",
                                   env={"ZIG_CO_ZIG": str(script)}))


@case
def source_ast_raw_anonymous_fields(ctx: Fixtures):
    script = ctx.write(
        "check_raw_anonymous_fields.py",
        "import json, pathlib, sys\n"
        "sys.path.insert(0, sys.argv[2])\n"
        "from zig_source_ast_client import anonymous_containers, containers_for_span_ownership, fields_for_container\n"
        "record = json.loads(pathlib.Path(sys.argv[1]).read_text())[\"files\"][0]\n"
        "raw = anonymous_containers(record)[0]\n"
        "assert [field[\"name\"] for field in fields_for_container(record, raw)] == [\"ready\"]\n"
        "shifted = containers_for_span_ownership(record)[-1]\n"
        "assert [field[\"name\"] for field in fields_for_container(record, shifted)] == [\"ready\"]\n",
    )
    return ExpectGreen(ctx.command(
        "python3",
        script,
        ctx.repo / "work/source-ast/testdata/zig-source-ast-baseline.json",
        ctx.tools.parent / "source-ast",
    ))


@case
def graph_arm_extra(ctx: Fixtures):
    root = ctx.clone_pass()
    ctx.replace_once(root / "z_lowering/SuspensionGraph.zig",
                     "            .ret, .ret_safe, .ret_load, .trap, .unreach => {},",
                     "            .ret, .ret_safe, .ret_load, .trap, .unreach, .slice => {},")
    return ExpectRed("edge arms for tags no derived set classifies: slice",
                     ctx.gate("check-suspension-graph-arms.py", "--file", root / "z_lowering.zig"))


@case
def graph_arm_missing(ctx: Fixtures):
    root = ctx.clone_pass()
    ctx.replace_once(root / "z_lowering/SuspensionGraph.zig",
                     "            .ret, .ret_safe, .ret_load, .trap, .unreach => {},",
                     "            .ret, .ret_safe, .ret_load => {},")
    return ExpectRed("control-flow tags with no edge arm: trap, unreach",
                     ctx.gate("check-suspension-graph-arms.py", "--file", root / "z_lowering.zig"))


@case
def graph_arm_dup(ctx: Fixtures):
    path = ctx.copy_repo("src/Air/Liveness.zig")
    ctx.replace_once(path, "        .br => return analyzeInstBr(a, pass, data, inst),",
                     "        .br, .breakpoint => return analyzeInstBr(a, pass, data, inst),")
    return ExpectRed("answered twice: breakpoint",
                     ctx.gate("check-suspension-graph-arms.py", "--liveness", path))


@case
def graph_arm_helper(ctx: Fixtures):
    path = ctx.copy_repo("src/Air/Liveness.zig")
    old = ("            const extra = a.air.extraData(Air.Bin, pl_op.payload).data;\n"
           "            return analyzeOperands(a, pass, data, inst, .{ pl_op.operand, extra.lhs, extra.rhs });\n"
           "        },\n        .shuffle_one => {")
    new = old.replace("analyzeOperands(a, pass, data, inst, .{ pl_op.operand, extra.lhs, extra.rhs })",
                      "analyzeInstFence(a, pass, data, inst)")
    ctx.replace_once(path, old, new)
    return ExpectRed("cannot classify: analyzeInstFence",
                     ctx.gate("check-suspension-graph-arms.py", "--liveness", path))


@case
def graph_arm_table(ctx: Fixtures):
    root = ctx.clone_pass()
    ctx.replace_once(root / "z_lowering/TagSets.zig",
                     "    .loop_switch_br, .dbg_inline_block,\n};",
                     "    .loop_switch_br,\n};")
    return ExpectRed("TagSets.body_container and upstream",
                     ctx.gate("check-suspension-graph-arms.py", "--file", root / "z_lowering.zig"))


@case
def role_missing(ctx: Fixtures):
    root = ctx.clone_pass()
    ctx.replace_once(root / "z_lowering/PointerFlow.zig",
                     "        .is_null_ptr, .is_non_null_ptr, .is_err_ptr, .is_non_err_ptr => .access,",
                     "        .is_non_null_ptr, .is_err_ptr, .is_non_err_ptr => .access,")
    return ExpectRed("no role and no allowlist line: is_null_ptr",
                     ctx.gate("check-role-coverage.py", "--file", root / "z_lowering.zig"))


@case
def role_stale(ctx: Fixtures):
    path = ctx.copy(ctx.tools / "role-coverage-allowlist.txt", "allowlist.txt")
    ctx.append(path, "is_null_ptr # value\n")
    return ExpectRed("allowlisted tags with no remaining gap: is_null_ptr",
                     ctx.gate("check-role-coverage.py", "--allowlist", path))


@case
def role_reason(ctx: Fixtures):
    path = ctx.copy(ctx.tools / "role-coverage-allowlist.txt", "allowlist.txt")
    ctx.append(path, "add # shrug\n")
    return ExpectRed("not one of", ctx.gate("check-role-coverage.py", "--allowlist", path))
