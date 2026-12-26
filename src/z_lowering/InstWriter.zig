//! Typed AIR write-back in the lowering pass.
//!
//! `InstWriter` is the write counterpart of `InstView`: a caller first decodes the old payload
//! through the typed view, then asks this file to replace one part of it. The replacement is
//! appended through `AirWriter`, which owns every `air_extra` reservation and every in-place tag
//! or payload write; this file owns only the decision of which old shape is being rebuilt and how
//! its untouched parts are carried over.
//!
//! The split matters at a body rewrite: a switch arm is inline in front of every case that follows
//! it, so changing one arm's length means re-serializing the whole case table. Rebuilding that
//! table from `Air.UnwrappedSwitch` would restate the layout beside `InstView.Switch`; rebuilding
//! it from the typed payload keeps the encoder (`AirWriter.appendSwitchPayload`) and the decoder
//! (`InstView.payloadAs`) on the same words.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirWriter = @import("./AirWriter.zig");
const InstSchema = @import("./InstSchema.zig");
const InstView = @import("./InstView.zig");
const FailureChannel = @import("./FailureChannel.zig");
const abortCompilation = FailureChannel.abortCompilation;

/// Store one instruction tag. Paired with `setData` when a tag and its active member both
/// change; the pair is the typed spelling of `AirWriter.setTag` plus a `Data` write.
pub fn setTag(sema: *Sema, inst: Air.Inst.Index, new_tag: Air.Inst.Tag) void {
    AirWriter.setTag(sema, inst, new_tag);
}

/// Refresh the label id stored in a materialized `z_label(T)` payload. The payload is the
/// single-word `Air.ZLabel` record at `ty_pl.payload`; the type word is untouched.
pub fn setZLabelId(sema: *Sema, inst: Air.Inst.Index, id: u32) void {
    _ = InstView.payloadAs(sema, inst, .ty_pl_z_label);
    const payload = InstView.dataAs(sema, inst, .ty_pl).payload;
    AirWriter.setExtraWord(sema, payload, id);
}

/// Store one `Air.Inst.Data` member, asserted to be the member the current tag's schema row
/// names. The form is checked without reading the old member: a caller may fill a slot whose
/// previous contents were never decoded.
pub fn setData(
    sema: *Sema,
    inst: Air.Inst.Index,
    comptime form: InstSchema.DataForm,
    value: @FieldType(Air.Inst.Data, @tagName(form)),
) void {
    const actual = InstView.dataForm(sema, inst);
    if (actual != form) {
        abortCompilation("writes data {s}, tag's schema form is {s}: inst={d}", .{
            @tagName(form), @tagName(actual), @intFromEnum(inst),
        });
    }
    const data_ptr = AirWriter.dataPtrOf(sema, inst);
    // Write the whole union: a member assignment needs an initialized active field for a
    // zero-sized member, and the caller is replacing the tag's payload anyway.
    data_ptr.* = @unionInit(Air.Inst.Data, @tagName(form), value);
}

/// Re-point an inline body after appending its replacement members. The function the inlined
/// body came from is part of the payload and is carried over unchanged.
pub fn replaceInlineBody(
    sema: *Sema,
    owner: Air.Inst.Index,
    replacement: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const inline_block = InstView.payloadAs(sema, owner, .ty_pl_dbg_inline_block);
    var writer: AirWriter = .{ .sema = sema };
    try writer.setInlineBlockBody(owner, inline_block.func, replacement);
}

/// Re-point a `try`/`try_ptr` instruction's error body after appending its replacement members.
/// The instruction's own `Data` word holds the result type and the `pl_op` operand (or the
/// `try_ptr` pointer operand); only the payload header and trailing body are re-appended.
pub fn replaceTryBody(
    sema: *Sema,
    owner: Air.Inst.Index,
    replacement: []const Air.Inst.Index,
) Zcu.SemaError!void {
    var writer: AirWriter = .{ .sema = sema };
    switch (InstView.dataForm(sema, owner)) {
        .pl_op => {
            _ = InstView.payloadAs(sema, owner, .pl_op_try);
            try writer.setTryBody(owner, replacement);
        },
        .ty_pl => {
            const try_ptr = InstView.payloadAs(sema, owner, .ty_pl_try_ptr);
            try writer.setTryPtrBody(owner, try_ptr.ptr, replacement);
        },
        else => abortCompilation("try payload expected, found data form {s}: owner={d}", .{
            @tagName(InstView.dataForm(sema, owner)), @intFromEnum(owner),
        }),
    }
}

/// Re-point one cond arm after appending its replacement members. Both arms are re-serialized
/// because the replaced arm sits inline in front of the other; the untouched arm is copied out of
/// the old payload before the reservation can move it.
pub fn replaceCondArm(
    sema: *Sema,
    owner: Air.Inst.Index,
    then_arm: bool,
    replacement: []const Air.Inst.Index,
) Zcu.SemaError!void {
    var arena = std.heap.ArenaAllocator.init(sema.gpa);
    defer arena.deinit();
    const alloc = arena.allocator();
    const cond = InstView.payloadAs(sema, owner, .pl_op_cond_br);
    const other = if (then_arm) cond.else_body else cond.then_body;
    const other_copy = try alloc.dupe(Air.Inst.Index, other.get());
    const then_body = if (then_arm) replacement else other_copy;
    const else_body = if (then_arm) other_copy else replacement;
    var writer: AirWriter = .{ .sema = sema };
    const payload = try writer.appendCondPayload(then_body, else_body, cond.branch_hints);
    AirWriter.setPayload(sema, owner, payload);
}

/// Re-point one switch arm after appending its replacement members. The whole case table is
/// re-serialized: a body is inline in front of every case that follows it, so a changed body
/// length cannot be patched in place. The untouched items, ranges, bodies and hints are copied
/// from the typed payload first, then the shared encoder writes the new table.
pub fn replaceSwitchArm(
    sema: *Sema,
    owner: Air.Inst.Index,
    case_idx: ?u32,
    replacement: []const Air.Inst.Index,
) Zcu.SemaError!void {
    var arena = std.heap.ArenaAllocator.init(sema.gpa);
    defer arena.deinit();
    const alloc = arena.allocator();
    const switch_payload = InstView.payloadAs(sema, owner, .pl_op_switch);
    const cases = switch_payload.cases;
    if (case_idx) |idx| {
        if (idx >= cases.casesLen())
            abortCompilation("switch arm {d} outside {d} cases: owner={d}", .{ idx, cases.casesLen(), @intFromEnum(owner) });
    }
    const plan = try alloc.alloc(AirWriter.SwitchCasePlan, cases.casesLen());
    var cursor = cases.caseCursor();
    var plan_idx: usize = 0;
    var replaced_arm = false;
    while (cursor.next()) |case| : (plan_idx += 1) {
        const items = try alloc.dupe(Air.Inst.Ref, case.items.get());
        const range_count = case.ranges.length() / 2;
        const ranges = try alloc.alloc([2]Air.Inst.Ref, range_count);
        for (ranges, 0..) |*pair, range_idx| pair.* = .{
            InstView.windowAt(Air.Inst.Ref, case.ranges, @intCast(2 * range_idx)),
            InstView.windowAt(Air.Inst.Ref, case.ranges, @intCast(2 * range_idx + 1)),
        };
        const replaced = if (case_idx) |idx| idx == case.index else false;
        if (replaced) replaced_arm = true;
        const body_src = if (replaced) replacement else case.body.get();
        const body = try alloc.dupe(Air.Inst.Index, body_src);
        plan[plan_idx] = .{
            .items = items,
            .ranges = ranges,
            .body = body,
            .hint = cases.hint(case.index),
        };
    }
    if (plan_idx != cases.casesLen())
        abortCompilation("switch case table ended after {d} of {d} cases: owner={d}", .{
            plan_idx, cases.casesLen(), @intFromEnum(owner),
        });
    if (case_idx) |idx| {
        if (!replaced_arm)
            abortCompilation("the arm to rewrite is not an arm of its switch: owner={d} case_idx={d}", .{
                @intFromEnum(owner), idx,
            });
    }
    const else_src = if (case_idx == null) replacement else cases.elseBody().get();
    const else_body = try alloc.dupe(Air.Inst.Index, else_src);
    var writer: AirWriter = .{ .sema = sema };
    const payload = try writer.appendSwitchPayload(plan, else_body, cases.elseHint());
    AirWriter.setPayload(sema, owner, payload);
}

/// Re-point a `z_call`'s cancel cleanup at a replacement member list. The old range is read from
/// the typed payload only to prove the site's header; the new range is appended and written back
/// through `AirWriter`.
pub fn setZCallCleanup(
    sema: *Sema,
    owner: Air.Inst.Index,
    replacement: []const Air.Inst.Index,
) Zcu.SemaError!void {
    _ = InstView.payloadAs(sema, owner, .ty_pl_z_call);
    const payload = InstView.dataAs(sema, owner, .ty_pl).payload;
    var writer: AirWriter = .{ .sema = sema };
    try writer.setZCallCleanup(payload, replacement);
}

test "replaceSwitchArm rewrites one arm and decodes the rest unchanged" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.gpa = gpa;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    const item = [_]Air.Inst.Ref{@enumFromInt(3)};
    const range = [_][2]Air.Inst.Ref{.{ @enumFromInt(4), @enumFromInt(5) }};
    const first_body = [_]Air.Inst.Index{@enumFromInt(6)};
    const second_body = [_]Air.Inst.Index{@enumFromInt(7)};
    const else_body = [_]Air.Inst.Index{@enumFromInt(8)};
    const cases = [_]AirWriter.SwitchCasePlan{
        .{ .items = &item, .ranges = &range, .body = &first_body, .hint = .likely },
        .{ .items = &.{}, .ranges = &.{}, .body = &second_body, .hint = .none },
    };
    var writer: AirWriter = .{ .sema = &sema };
    const owner = try writer.appendSwitchBr(@enumFromInt(10), &cases, &else_body, .unlikely);

    const replacement = [_]Air.Inst.Index{ @enumFromInt(9), @enumFromInt(10) };
    try replaceSwitchArm(&sema, owner, 1, &replacement);

    const decoded = InstView.payloadAs(&sema, owner, .pl_op_switch);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(10)), decoded.operand);
    try std.testing.expectEqual(@as(u32, 2), decoded.cases.casesLen());
    var cursor = decoded.cases.caseCursor();
    const first = cursor.next() orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 0), first.index);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(3)), first.items.get()[0]);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(4)), first.ranges.get()[0]);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(5)), first.ranges.get()[1]);
    try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(6)), first.body.get()[0]);
    try std.testing.expectEqual(std.builtin.BranchHint.likely, decoded.cases.hint(first.index));
    const second = cursor.next() orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 1), second.index);
    try std.testing.expectEqual(@as(usize, 0), second.items.length());
    try std.testing.expectEqual(@as(usize, 0), second.ranges.length());
    try std.testing.expectEqual(@as(usize, 2), second.body.length());
    try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(9)), second.body.get()[0]);
    try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(10)), second.body.get()[1]);
    try std.testing.expectEqual(std.builtin.BranchHint.none, decoded.cases.hint(second.index));
    try std.testing.expect(cursor.next() == null);
    try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(8)), decoded.cases.elseBody().get()[0]);
    try std.testing.expectEqual(std.builtin.BranchHint.unlikely, decoded.cases.elseHint());
}
