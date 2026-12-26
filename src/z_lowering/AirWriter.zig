//! AirWriter and emission helpers in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const FailureChannel = @import("./FailureChannel.zig");
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;

/// AIR append writer (hook points have no Block context; operate on sema arrays
/// directly).
const AirWriter = @This();

sema: *Sema,

/// Reject a slice that points into the live `air_extra` store. Every payload writer below
/// reserves space before it reads a caller's list; a list borrowed from the same store would move
/// with the reservation and be read as freed memory (debug fills it with 0xAA, an instruction
/// index that names nothing). The test compares byte ranges, because the list element widths
/// differ (`Ref`, `Index`, a range pair).
fn overlapsExtra(comptime T: type, sema: *const Sema, values: []const T) bool {
    if (values.len == 0) return false;
    const items = sema.air_extra.items;
    if (items.len == 0) return false;
    const extra_start = @intFromPtr(items.ptr);
    const extra_end = extra_start + items.len * @sizeOf(u32);
    const start = @intFromPtr(values.ptr);
    const end = start +| values.len * @sizeOf(T);
    return start < extra_end and end > extra_start;
}

fn assertOwned(comptime T: type, sema: *const Sema, values: []const T) void {
    if (overlapsExtra(T, sema, values))
        abortCompilation("payload slice borrowed from air_extra (len={d} live={d})", .{
            values.len, sema.air_extra.items.len,
        });
}

pub fn appendInst(writer: *AirWriter, inst: Air.Inst) Zcu.SemaError!Air.Inst.Index {
    const sema = writer.sema;
    try sema.air_instructions.ensureUnusedCapacity(sema.gpa, 1);
    const idx: Air.Inst.Index = @enumFromInt(sema.air_instructions.len);
    sema.air_instructions.appendAssumeCapacity(inst);
    return idx;
}

pub fn appendStructFieldPtr(
    writer: *AirWriter,
    ty: Air.Inst.Ref,
    base: Air.Inst.Ref,
    field: usize,
) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = ty,
        .payload = try writer.sema.addExtra(Air.StructField{
            .struct_operand = base,
            .field_index = @intCast(field),
        }),
    } } });
}

/// `ptr_add`: `ty` is the result pointer, `base` the pointer operand and `index` the element
/// count. `Air.Bin` is the payload's pair. Byte arithmetic goes through a `.many` pointer:
/// `.one` makes the backend emit the dual-index GEP it reserves for arrays, so the caller
/// passes the type it computed rather than this helper widening one.
pub fn appendPtrAdd(
    writer: *AirWriter,
    ty: Air.Inst.Ref,
    base: Air.Inst.Ref,
    index: Air.Inst.Ref,
) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .ptr_add, .data = .{ .ty_pl = .{
        .ty = ty,
        .payload = try writer.sema.addExtra(Air.Bin{ .lhs = base, .rhs = index }),
    } } });
}

/// `slice_elem_ptr`: `ty` is the element pointer, `base` the slice operand itself (the tag
/// reads its `.ptr`) and `index` the element index. `Air.Bin` is the payload's pair.
pub fn appendSliceElemPtr(
    writer: *AirWriter,
    ty: Air.Inst.Ref,
    base: Air.Inst.Ref,
    index: Air.Inst.Ref,
) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .slice_elem_ptr, .data = .{ .ty_pl = .{
        .ty = ty,
        .payload = try writer.sema.addExtra(Air.Bin{ .lhs = base, .rhs = index }),
    } } });
}

/// Write a value through a pointer the pass built. A store always writes bytes: the frontend
/// never emits one whose pointee has a single possible value (`Sema.storePtr2` drops those), so
/// a zero-width pointee here means the pass skipped one of its own guards. Its LLVM lowering is
/// `intType(0)` for the integer-shaped zero-width types, and even where a store would be legal
/// (an empty struct) the matching read is not, so this fails where the offending site is on the
/// stack instead of inside the backend.
pub fn appendStore(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    return writer.appendStoreTagged(lhs, rhs, .store);
}

/// The result delivery of a source return that ran under runtime safety. The tag is the whole
/// difference from `appendStore`: for a statically `undefined` value the backend fills the
/// destination with `0xaa` (and marks it under `-fvalgrind`) instead of leaving the bytes
/// unconstrained, and every other value lowers to the same store. The safety decision belongs to
/// the source tag this call is chosen from, never to a mode lookup here: the returned block may
/// sit under `@setRuntimeSafety`, which a function-level mode query cannot see.
pub fn appendStoreSafe(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    return writer.appendStoreTagged(lhs, rhs, .store_safe);
}

fn appendStoreTagged(
    writer: *AirWriter,
    lhs: Air.Inst.Ref,
    rhs: Air.Inst.Ref,
    comptime tag: Air.Inst.Tag,
) Zcu.SemaError!Air.Inst.Index {
    switch (tag) {
        .store, .store_safe => {},
        else => @compileError("appendStoreTagged takes a store tag"),
    }
    const zcu = writer.sema.pt.zcu;
    const pointee = AirView.typeOf(writer.sema, lhs).childType(zcu);
    if (!try pointee.hasRuntimeBitsSema(writer.sema.pt)) {
        abortCompilation("z lowering pass built a store through a zero-width pointee: lhs={d} pointee={d}", .{
            @intFromEnum(lhs), @intFromEnum(pointee.toIntern()),
        });
    }
    return writer.appendInst(.{ .tag = tag, .data = .{ .bin_op = .{
        .lhs = lhs,
        .rhs = rhs,
    } } });
}

/// A call to an already-typed function value. The pass only assembles here: Sema resolved
/// the callee and coerced every argument before the payload reached the emitter, so this
/// deliberately re-derives nothing (an `init` hook on the task's ctx is the first
/// caller). `Air.Call` keeps the count in extra with the arguments trailing it, matching
/// what `Air` decodes.
pub fn appendCall(
    writer: *AirWriter,
    callee: Air.Inst.Ref,
    args: []const Air.Inst.Ref,
) Zcu.SemaError!Air.Inst.Index {
    const sema = writer.sema;
    // Reserve the header and its trailing refs together: a second growth would move any slice a
    // caller took from `air_extra` before this call.
    assertOwned(Air.Inst.Ref, sema, args);
    const payload_words = @typeInfo(Air.Call).@"struct".fields.len + args.len;
    try sema.air_extra.ensureUnusedCapacity(sema.gpa, payload_words);
    const call_payload = sema.addExtraAssumeCapacity(Air.Call{ .args_len = @intCast(args.len) });
    for (args) |arg| sema.air_extra.appendAssumeCapacity(@intFromEnum(arg));
    return writer.appendInst(.{ .tag = .call, .data = .{ .pl_op = .{
        .operand = callee,
        .payload = call_payload,
    } } });
}

pub fn appendBitcast(writer: *AirWriter, ty: Air.Inst.Ref, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = ty,
        .operand = operand,
    } } });
}

pub fn appendLoad(writer: *AirWriter, ty: Air.Inst.Ref, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = ty,
        .operand = operand,
    } } });
}

/// A stack slot. `.alloc` carries the pointer type in the bare `ty` field (`Air.zig`), and the
/// backend takes the alignment from that type, so this matches what Sema emits for an allocation.
pub fn appendAlloc(writer: *AirWriter, ptr_ty: Type) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .alloc, .data = .{ .ty = ptr_ty } });
}

pub fn appendRet(writer: *AirWriter, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .ret, .data = .{ .un_op = operand } });
}

/// Append `unreach` as the explicit no-successor terminator of a flat block. The tag carries no
/// payload; `InstSchema` maps it to the empty `no_op` member.
pub fn appendUnreach(writer: *AirWriter) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .unreach, .data = .{ .no_op = {} } });
}

pub fn appendBr(writer: *AirWriter, block: Air.Inst.Index, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = block,
        .operand = operand,
    } } });
}

pub fn appendCmpEq(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
        .lhs = lhs,
        .rhs = rhs,
    } } });
}

pub fn appendBoolOr(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .bool_or, .data = .{ .bin_op = .{
        .lhs = lhs,
        .rhs = rhs,
    } } });
}

pub fn appendSub(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .sub, .data = .{ .bin_op = .{
        .lhs = lhs,
        .rhs = rhs,
    } } });
}

pub fn appendBitOr(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .bit_or, .data = .{ .bin_op = .{
        .lhs = lhs,
        .rhs = rhs,
    } } });
}

pub fn appendAdd(writer: *AirWriter, lhs: Air.Inst.Ref, rhs: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .add, .data = .{ .bin_op = .{
        .lhs = lhs,
        .rhs = rhs,
    } } });
}

pub fn appendSetUnionTag(
    writer: *AirWriter,
    lhs: Air.Inst.Ref,
    rhs: Air.Inst.Ref,
) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = lhs,
        .rhs = rhs,
    } } });
}

pub fn appendWrapOptional(
    writer: *AirWriter,
    ty: Air.Inst.Ref,
    operand: Air.Inst.Ref,
) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
        .ty = ty,
        .operand = operand,
    } } });
}

pub fn appendIntcast(writer: *AirWriter, ty: Air.Inst.Ref, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .intcast, .data = .{ .ty_op = .{
        .ty = ty,
        .operand = operand,
    } } });
}

pub fn appendOptionalPayload(
    writer: *AirWriter,
    ty: Air.Inst.Ref,
    operand: Air.Inst.Ref,
) Zcu.SemaError!Air.Inst.Index {
    return writer.appendInst(.{ .tag = .optional_payload, .data = .{ .ty_op = .{
        .ty = ty,
        .operand = operand,
    } } });
}

// z-dialect: `z_label(T)` opens a flat basic block and defines its block parameter value; `ty` is
// that parameter's type `T` (including void and zero-width types), and the instruction index is the
// value ref. The label number lives in the ZLabel payload.
pub fn appendZLabel(writer: *AirWriter, label: u32, ty: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    const payload = try writer.sema.addExtra(Air.ZLabel{ .id = label });
    return writer.appendInst(.{ .tag = .z_label, .data = .{ .ty_pl = .{
        .ty = ty,
        .payload = payload,
    } } });
}

/// One case of a `switch_br`: the values that select it, the arm's member list, and the source
/// prong's hint. A newly built dispatch passes a one-jump body (the caller builds the jump first);
/// a rewritten arm passes the replacement body, which may be longer.
pub const SwitchCasePlan = struct {
    items: []const Air.Inst.Ref,
    ranges: []const [2]Air.Inst.Ref,
    body: []const Air.Inst.Index,
    hint: std.builtin.BranchHint,
};

/// One case of a `z_switch_br`: the values that select it, the label its arm starts at, and the
/// source prong's hint. No body list: the label names an already-built body.
pub const ZSwitchCasePlan = struct {
    items: []const Air.Inst.Ref,
    ranges: []const [2]Air.Inst.Ref,
    label: u32,
    hint: std.builtin.BranchHint,
};

/// The extra items of a switch case header, in field order. The struct has no guaranteed
/// in-memory layout, so the fields are widened one at a time instead of reinterpreted.
fn caseHeaderWords(comptime Case: type, case: Case) [@typeInfo(Case).@"struct".fields.len]u32 {
    const fields = @typeInfo(Case).@"struct".fields;
    var items: [fields.len]u32 = undefined;
    inline for (fields, 0..) |field, index| items[index] = @field(case, field.name);
    return items;
}

/// Count every word the one-reservation switch payload writes. A lost range word would shift
/// every later case, so the reservation and the writer share this one count.
fn switchPayloadWordCount(cases: []const SwitchCasePlan, else_body_len: usize) usize {
    const case_header_len = caseHeaderWords(Air.SwitchBr.Case, .{ .items_len = 0, .ranges_len = 0, .body_len = 0 }).len;
    const hint_bags: usize = Air.SwitchBr.hintBagCount(@intCast(cases.len));
    var words: usize = @typeInfo(Air.SwitchBr).@"struct".fields.len + hint_bags + else_body_len;
    for (cases) |case| {
        words += case_header_len + case.items.len + case.ranges.len * 2 + case.body.len;
    }
    return words;
}

/// Count every word the one-reservation z switch payload writes: two header words, the hint bags,
/// and per case its three-word header plus items and ranges. The label lives in the header, so
/// there is no else table behind the cases.
fn zSwitchPayloadWordCount(cases: []const ZSwitchCasePlan) usize {
    const case_header_len = caseHeaderWords(Air.ZSwitchBr.Case, .{
        .items_len = 0,
        .ranges_len = 0,
        .label = 0,
    }).len;
    const hint_bags: usize = Air.ZSwitchBr.hintBagCount(@intCast(cases.len));
    var words: usize = @typeInfo(Air.ZSwitchBr).@"struct".fields.len + hint_bags;
    for (cases) |case| {
        words += case_header_len + case.items.len + case.ranges.len * 2;
    }
    return words;
}

/// Bit position of one prong hint inside its `u32` bag. The else prong follows the cases, so its
/// index can start a new bag when the case count is an exact multiple of the bag size.
fn switchHintShift(index: usize) u5 {
    return @intCast(Air.SwitchBr.hint_bits * (index % Air.SwitchBr.hints_per_bag));
}

/// Pack one prong hint into the ten-per-word bags `Air.SwitchBr.getHint` reads: three bits per
/// prong, first prong in the low bits.
fn setSwitchHint(words: []u32, index: usize, hint: std.builtin.BranchHint) void {
    const shift = switchHintShift(index);
    words[index / Air.SwitchBr.hints_per_bag] |= @as(u32, @intCast(@intFromEnum(hint))) << shift;
}

// z-dialect only: append an upstream `switch_br` with inline case bodies. The z emitter no
// longer calls this -- a user/loop switch and the entry dispatch go through `appendZSwitchBr`
// over labels -- but `InstWriter.replaceSwitchArm`'s unit test uses it to build a source switch
// whose arms can be rewritten; both paths share `appendSwitchPayload`, so the case header cannot
// drift between the producer and the rewriter.
//
// The caller builds every body before this call: emitting one appends to `air_extra`, and a
// growing append inside the stretch below would land in the middle of this switch's cases
// (reserve once, then write with `Assume` calls only).
pub fn appendSwitchBr(
    writer: *AirWriter,
    operand: Air.Inst.Ref,
    cases: []const SwitchCasePlan,
    else_body: []const Air.Inst.Index,
    else_hint: std.builtin.BranchHint,
) Zcu.SemaError!Air.Inst.Index {
    const payload = try writer.appendSwitchPayload(cases, else_body, else_hint);
    return writer.appendInst(.{ .tag = .switch_br, .data = .{ .pl_op = .{
        .operand = operand,
        .payload = payload,
    } } });
}

/// Write one complete `Air.SwitchBr` payload and return its offset. The test fixture
/// (`appendSwitchBr`) and `InstWriter.replaceSwitchArm` share this encoder, so a case header
/// cannot be laid out by one caller and read by the other with a different width. Every list is
/// caller-owned; the reservation below must not move the words it later copies.
pub fn appendSwitchPayload(
    writer: *AirWriter,
    cases: []const SwitchCasePlan,
    else_body: []const Air.Inst.Index,
    else_hint: std.builtin.BranchHint,
) Zcu.SemaError!u32 {
    const sema = writer.sema;
    for (cases) |case| {
        assertOwned(Air.Inst.Ref, sema, case.items);
        assertOwned([2]Air.Inst.Ref, sema, case.ranges);
        assertOwned(Air.Inst.Index, sema, case.body);
    }
    assertOwned(Air.Inst.Index, sema, else_body);
    const payload_words = switchPayloadWordCount(cases, else_body.len);
    const hint_bags: usize = Air.SwitchBr.hintBagCount(@intCast(cases.len));
    const first_word = sema.air_extra.items.len;
    try sema.air_extra.ensureUnusedCapacity(sema.gpa, payload_words);
    const payload = sema.addExtraAssumeCapacity(Air.SwitchBr{
        .cases_len = @intCast(cases.len),
        .else_body_len = @intCast(else_body.len),
    });
    sema.air_extra.appendNTimesAssumeCapacity(0, hint_bags);
    const hint_words = sema.air_extra.items[sema.air_extra.items.len - hint_bags ..];
    for (cases, 0..) |case, index| setSwitchHint(hint_words, index, case.hint);
    setSwitchHint(hint_words, cases.len, else_hint);
    for (cases) |case| {
        sema.air_extra.appendSliceAssumeCapacity(&caseHeaderWords(Air.SwitchBr.Case, .{
            .items_len = @intCast(case.items.len),
            .ranges_len = @intCast(case.ranges.len),
            .body_len = @intCast(case.body.len),
        }));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(case.items));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(case.ranges));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(case.body));
    }
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_body));
    // A payload is read back as consecutive words, so a gap in the middle of one is worse than
    // a wrong value: it silently hands the reader whatever the other writer parked there. The
    // existing nets check capacity and trailing bounds, neither of which sees a gap, so the
    // stretch is measured here instead.
    alwaysAssert(sema.air_extra.items.len == first_word + payload_words, "switch payload got a gap", .{});
    return payload;
}

// z-dialect only: append a `z_switch_br` whose cases name labels the emitter already opened. The
// source's items, ranges and hints are copied unchanged, so the backend lays down the same dispatch
// an ordinary function gets. `cases` must be non-empty: an empty case list is a `z_br` to the else
// label, which the emitter builds directly.
pub fn appendZSwitchBr(
    writer: *AirWriter,
    operand: Air.Inst.Ref,
    cases: []const ZSwitchCasePlan,
    else_label: u32,
    else_hint: std.builtin.BranchHint,
) Zcu.SemaError!Air.Inst.Index {
    alwaysAssert(cases.len != 0, "z switch needs at least one case", .{});
    const payload = try writer.appendZSwitchPayload(cases, else_label, else_hint);
    return writer.appendInst(.{ .tag = .z_switch_br, .data = .{ .pl_op = .{
        .operand = operand,
        .payload = payload,
    } } });
}

/// Write one complete `Air.ZSwitchBr` payload and return its offset. Every list is caller-owned;
/// the reservation happens before any such list is read, so a growing `air_extra` cannot move the
/// words being copied. Only `Assume` appends run after the reservation.
fn appendZSwitchPayload(
    writer: *AirWriter,
    cases: []const ZSwitchCasePlan,
    else_label: u32,
    else_hint: std.builtin.BranchHint,
) Zcu.SemaError!u32 {
    const sema = writer.sema;
    for (cases) |case| {
        assertOwned(Air.Inst.Ref, sema, case.items);
        assertOwned([2]Air.Inst.Ref, sema, case.ranges);
    }
    const payload_words = zSwitchPayloadWordCount(cases);
    const hint_bags: usize = Air.ZSwitchBr.hintBagCount(@intCast(cases.len));
    const first_word = sema.air_extra.items.len;
    try sema.air_extra.ensureUnusedCapacity(sema.gpa, payload_words);
    const payload = sema.addExtraAssumeCapacity(Air.ZSwitchBr{
        .cases_len = @intCast(cases.len),
        .else_label = else_label,
    });
    sema.air_extra.appendNTimesAssumeCapacity(0, hint_bags);
    const hint_words = sema.air_extra.items[sema.air_extra.items.len - hint_bags ..];
    for (cases, 0..) |case, index| setSwitchHint(hint_words, index, case.hint);
    setSwitchHint(hint_words, cases.len, else_hint);
    for (cases) |case| {
        sema.air_extra.appendSliceAssumeCapacity(&caseHeaderWords(Air.ZSwitchBr.Case, .{
            .items_len = @intCast(case.items.len),
            .ranges_len = @intCast(case.ranges.len),
            .label = case.label,
        }));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(case.items));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(case.ranges));
    }
    alwaysAssert(sema.air_extra.items.len == first_word + payload_words, "z switch payload got a gap", .{});
    return payload;
}

// z-dialect: append `z_br(label, operand)` (static direct jump; operand is the branch argument and
// must have the target label's exact type T; the label number lives in the ZBr payload).
pub fn appendZBr(writer: *AirWriter, label: u32, operand: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
    const payload = try writer.sema.addExtra(Air.ZBr{ .id = label });
    return writer.appendInst(.{ .tag = .z_br, .data = .{ .pl_op = .{
        .operand = operand,
        .payload = payload,
    } } });
}

// z-dialect: append z_cond_br (static conditional direct jump; operand = cond;
// targets and prong hints carried by the ZCondBr payload). A jump that rewrites a source
// branch passes that branch's hints; a synthesized edit states its own.
pub fn appendZCondBr(
    writer: *AirWriter,
    cond: Air.Inst.Ref,
    then_label: u32,
    else_label: u32,
    hints: Air.ZCondBr.BranchHints,
) Zcu.SemaError!Air.Inst.Index {
    const payload = try writer.sema.addExtra(Air.ZCondBr{
        .then_label = then_label,
        .else_label = else_label,
        .branch_hints = hints,
    });
    return writer.appendInst(.{ .tag = .z_cond_br, .data = .{ .pl_op = .{
        .operand = cond,
        .payload = payload,
    } } });
}

/// Append cond_br (branch bodies need exclusive extra; re-entry arms always end
/// with br to converge, a structural requirement).
///
/// `branch_hints` travels to the payload unchanged. A cold arm passes `.cold`: the backend marks
/// the cold destination's block, either directly (an ordinary `cond_br` creates the arm block) or
/// by recording the target label for `airZLabel` (a flattened `z_cond_br`); only per-occurrence
/// child bodies get `.cold`, so the marker never lands on a shared label (`Emitter.emitCondBrArm`).
pub fn appendCondBr(
    writer: *AirWriter,
    cond: Air.Inst.Ref,
    then_body: []const Air.Inst.Index,
    else_body: []const Air.Inst.Index,
    branch_hints: Air.CondBr.BranchHints,
) Zcu.SemaError!Air.Inst.Index {
    const payload = try writer.appendCondPayload(then_body, else_body, branch_hints);
    return writer.appendInst(.{ .tag = .cond_br, .data = .{ .pl_op = .{
        .operand = cond,
        .payload = payload,
    } } });
}

/// Write one complete `Air.CondBr` payload and return its offset. `appendCondBr` and
/// `InstWriter.replaceCondArm` share this encoding; both body lists must be caller-owned so the
/// reservation cannot move the words the second append copies.
pub fn appendCondPayload(
    writer: *AirWriter,
    then_body: []const Air.Inst.Index,
    else_body: []const Air.Inst.Index,
    branch_hints: Air.CondBr.BranchHints,
) Zcu.SemaError!u32 {
    const sema = writer.sema;
    assertOwned(Air.Inst.Index, sema, then_body);
    assertOwned(Air.Inst.Index, sema, else_body);
    const payload_words = @typeInfo(Air.CondBr).@"struct".fields.len + then_body.len + else_body.len;
    try sema.air_extra.ensureUnusedCapacity(sema.gpa, payload_words);
    const payload = sema.addExtraAssumeCapacity(Air.CondBr{
        .then_body_len = @intCast(then_body.len),
        .else_body_len = @intCast(else_body.len),
        .branch_hints = branch_hints,
    });
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_body));
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_body));
    return payload;
}

/// Mutable handle to one instruction's data payload (write counterpart of the typed view's member
/// read, `InstView.rawData`; take it fresh per write - appends may reallocate the backing store).
pub fn dataPtrOf(sema: *Sema, inst: Air.Inst.Index) *Air.Inst.Data {
    return &sema.air_instructions.items(.data)[@intFromEnum(inst)];
}

/// Store one instruction tag (write counterpart of `AirView.tagOf`; same fresh-per-write rule).
pub fn setTag(sema: *Sema, inst: Air.Inst.Index, tag: Air.Inst.Tag) void {
    sema.air_instructions.items(.tag)[@intFromEnum(inst)] = tag;
}

/// Overwrite one `air_extra` word in place, for a slot a decode proved and the pass fills after the
/// fact: the front end reserves the placeholder, the expansion writes the value it measured. `off`
/// is a field position inside a window the decode proved, never a guess; the write goes by index
/// because an append would move every offset the caller still holds. The bound is checked here
/// rather than left to the slice, because a safety-off build indexes without one.
pub fn setExtraWord(sema: *Sema, off: u32, word: u32) void {
    if (off >= sema.air_extra.items.len)
        abortCompilation("extra word outside the table: off={d} live={d}", .{ off, sema.air_extra.items.len });
    sema.air_extra.items[off] = word;
}

/// Store a fresh extra payload offset into a container inst. The payload field depends on the
/// tag (ty_pl for block/loop/inlined bodies, pl_op for the operand/body tags) - one place encoding
/// that mapping, so a container cannot be rewritable in one walk and unhandled in another. The
/// switch is the set of containers this pass rewrites, not every tag that owns an extra payload;
/// adding a rewrite site is what adds a row here.
pub fn setPayload(sema: *Sema, inst: Air.Inst.Index, payload: u32) void {
    const data_ptr = dataPtrOf(sema, inst);
    const tag = AirView.tagOf(sema, inst);
    switch (tag) {
        .block, .loop, .dbg_inline_block, .try_ptr, .try_ptr_cold => data_ptr.ty_pl.payload = payload,
        .cond_br, .@"try", .try_cold, .switch_br, .loop_switch_br => data_ptr.pl_op.payload = payload,
        else => abortCompilation("setPayload on non-rewritable container tag: {s}", .{@tagName(tag)}),
    }
}

/// Append one `Air.Block`-shaped body to `air_extra` and return the payload offset its header took.
/// The declared length and the appended words are the same list here, so a caller cannot write a
/// header for one member list and append another. `setBlockBody` and `setMainBody` are the two
/// owners that point an instruction (or the main-block entry) at the result.
///
/// `members` must not point into `air_extra`: the header append may move that store before the
/// slice is read. Every caller passes an owned list (a caller-built body or a stack literal).
fn appendBodyWords(sema: *Sema, members: []const Air.Inst.Index) Zcu.SemaError!u32 {
    const gpa = sema.gpa;
    assertOwned(Air.Inst.Index, sema, members);
    // Reserve the header and its members together: a second growth would move a slice a caller
    // took from `air_extra` before this call.
    const payload_words = @typeInfo(Air.Block).@"struct".fields.len + members.len;
    try sema.air_extra.ensureUnusedCapacity(gpa, payload_words);
    const payload = sema.addExtraAssumeCapacity(Air.Block{ .body_len = @intCast(members.len) });
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(members));
    return payload;
}

/// Point `owner`'s body payload at a freshly appended member list (see `appendBodyWords`). One
/// statement for the block bodies the drive, cancel and terminal sequences open, so their header
/// lengths cannot drift from the members they name.
pub fn setBlockBody(sema: *Sema, owner: Air.Inst.Index, members: []const Air.Inst.Index) Zcu.SemaError!void {
    setPayload(sema, owner, try appendBodyWords(sema, members));
}

pub fn setInlineBlockBody(
    writer: *AirWriter,
    owner: Air.Inst.Index,
    func: @FieldType(Air.DbgInlineBlock, "func"),
    members: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const sema = writer.sema;
    assertOwned(Air.Inst.Index, sema, members);
    const payload_words = AirView.headerWordCount(Air.DbgInlineBlock) + members.len;
    try sema.air_extra.ensureUnusedCapacity(sema.gpa, payload_words);
    const payload = sema.addExtraAssumeCapacity(Air.DbgInlineBlock{
        .func = func,
        .body_len = @intCast(members.len),
    });
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(members));
    setPayload(sema, owner, payload);
}

/// Re-point a value `try`'s error body at freshly appended members. The header and body travel
/// together so the declared length cannot disagree with the words behind it; the operand lives in
/// the instruction's `pl_op` word and is untouched.
pub fn setTryBody(writer: *AirWriter, owner: Air.Inst.Index, members: []const Air.Inst.Index) Zcu.SemaError!void {
    const sema = writer.sema;
    assertOwned(Air.Inst.Index, sema, members);
    const payload_words = AirView.headerWordCount(Air.Try) + members.len;
    try sema.air_extra.ensureUnusedCapacity(sema.gpa, payload_words);
    const payload = sema.addExtraAssumeCapacity(Air.Try{ .body_len = @intCast(members.len) });
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(members));
    setPayload(sema, owner, payload);
}

/// Re-point a `try_ptr`'s error body at freshly appended members, carrying its pointer operand into
/// the new header; the result type lives in `ty_pl.ty` and is untouched.
pub fn setTryPtrBody(
    writer: *AirWriter,
    owner: Air.Inst.Index,
    ptr: Air.Inst.Ref,
    members: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const sema = writer.sema;
    assertOwned(Air.Inst.Index, sema, members);
    const payload_words = AirView.headerWordCount(Air.TryPtr) + members.len;
    try sema.air_extra.ensureUnusedCapacity(sema.gpa, payload_words);
    const payload = sema.addExtraAssumeCapacity(Air.TryPtr{
        .ptr = ptr,
        .body_len = @intCast(members.len),
    });
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(members));
    setPayload(sema, owner, payload);
}

/// Write the list codegen walks as the function's main body. This is the window
/// `Air.getMainBody` returns and the one the backend's z terminator-continuation rule keys on, so
/// for a zfn the pass has to be its last writer: re-pointing the slot after `Air.Legalize` would
/// change the identity that rule tests without changing the rule.
pub fn setMainBody(writer: *AirWriter, body: []const Air.Inst.Index) Zcu.SemaError!void {
    const sema = writer.sema;
    const main_index = @intFromEnum(Air.ExtraIndex.main_block);
    if (main_index >= sema.air_extra.items.len)
        abortCompilation("main block slot absent: live={d}", .{sema.air_extra.items.len});
    const payload = try appendBodyWords(sema, body);
    sema.air_extra.items[main_index] = payload;
}

/// Re-point a `z_call`'s cleanup range after appending its replacement members. The caller proves
/// the site's header (an `Air.ZCall` at `payload`) before this call; the range pair is written in
/// place so a snapshot prefix restores it. The replacement must be caller-owned.
pub fn setZCallCleanup(
    writer: *AirWriter,
    payload: u32,
    replacement: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const sema = writer.sema;
    assertOwned(Air.Inst.Index, sema, replacement);
    const off: u32 = @intCast(sema.air_extra.items.len);
    try sema.air_extra.ensureUnusedCapacity(sema.gpa, replacement.len);
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(replacement));
    Air.setZCallCleanupRange(&sema.air_extra, payload, .{ .off = off, .len = @intCast(replacement.len) });
}

test "switch payload word count pins each case span" {
    const one_range = [_][2]Air.Inst.Ref{.{ .none, .none }};
    const two_ranges = [_][2]Air.Inst.Ref{ .{ .none, .none }, .{ .none, .none } };
    const body = [_]Air.Inst.Index{@enumFromInt(0)};
    const cases = [_]SwitchCasePlan{
        .{ .items = &.{}, .ranges = &.{}, .body = &body, .hint = .none },
        .{ .items = &.{.none}, .ranges = &one_range, .body = &body, .hint = .none },
        .{ .items = &.{ .none, .none }, .ranges = &two_ranges, .body = &body, .hint = .none },
    };
    // Header (2) + one hint bag + else body (1) + case words (4 + 7 + 10).
    try std.testing.expectEqual(@as(usize, 25), switchPayloadWordCount(&cases, 1));
}

test "z switch payload word count pins header, bags and case spans" {
    const one_range = [_][2]Air.Inst.Ref{.{ .none, .none }};
    const cases = [_]ZSwitchCasePlan{
        .{ .items = &.{}, .ranges = &.{}, .label = 1, .hint = .none },
        .{ .items = &.{.none}, .ranges = &one_range, .label = 2, .hint = .none },
    };
    // Header (2) + one hint bag + case words (3 + 5).
    try std.testing.expectEqual(@as(usize, 12), zSwitchPayloadWordCount(&cases));

    var bag_cases: [10]ZSwitchCasePlan = undefined;
    for (&bag_cases) |*case| case.* = .{ .items = &.{}, .ranges = &.{}, .label = 0, .hint = .none };
    // Nine cases plus the else prong fit one bag; the tenth case starts a second.
    try std.testing.expectEqual(@as(usize, 30), zSwitchPayloadWordCount(bag_cases[0..9]));
    try std.testing.expectEqual(@as(usize, 34), zSwitchPayloadWordCount(bag_cases[0..10]));
}

test "z switch payload round-trips labels, windows and hints" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.gpa = gpa;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);
    var writer: AirWriter = .{ .sema = &sema };

    const item = [_]Air.Inst.Ref{@enumFromInt(3)};
    const range = [_][2]Air.Inst.Ref{.{ @enumFromInt(4), @enumFromInt(5) }};
    const cases = [_]ZSwitchCasePlan{
        .{ .items = &item, .ranges = &range, .label = 6, .hint = .likely },
        .{ .items = &.{}, .ranges = &.{}, .label = 8, .hint = .unlikely },
    };
    const inst = try writer.appendZSwitchBr(@enumFromInt(9), &cases, 10, .cold);

    // 2 header + 1 bag + (3 + 1 + 2) + 3 = 12 words. The bag packs likely (1), unlikely (2)
    // and the else cold (3).
    try std.testing.expectEqualSlices(u32, &.{
        2, 10, 209,
        1, 1,  6,
        3, 4,  5,
        0, 0,  8,
    }, sema.air_extra.items);
    try std.testing.expectEqual(Air.Inst.Tag.z_switch_br, sema.air_instructions.items(.tag)[@intFromEnum(inst)]);
}

test "switch hint bags include the else prong" {
    try std.testing.expectEqual(@as(u5, 0), switchHintShift(0));
    try std.testing.expectEqual(@as(u5, 27), switchHintShift(9));
    try std.testing.expectEqual(@as(u5, 0), switchHintShift(10));
    try std.testing.expectEqual(@as(u5, 0), switchHintShift(20));
    var cases: [20]SwitchCasePlan = undefined;
    const body = [_]Air.Inst.Index{@enumFromInt(0)};
    for (&cases) |*case| case.* = .{ .items = &.{}, .ranges = &.{}, .body = &body, .hint = .none };
    try std.testing.expectEqual(@as(usize, 40), switchPayloadWordCount(cases[0..9], 1));
    try std.testing.expectEqual(@as(usize, 45), switchPayloadWordCount(cases[0..10], 1));
    try std.testing.expectEqual(@as(usize, 86), switchPayloadWordCount(cases[0..20], 1));
}

// The hint bags are one layout rule shared by this writer, `Air.UnwrappedSwitch` and the front
// end's writer: a wrong count moves every word that follows it, so the point where a second bag
// starts has to be a stated number. The corpus's widest switch does not reach it;
// `tests/zfn-branch-hint.zig` carries the end-to-end pin on the packed bits themselves.
test "AIR switch hint bags hold ten prongs and cover the else prong" {
    try std.testing.expectEqual(@as(u32, 1), Air.SwitchBr.hintBagCount(0));
    try std.testing.expectEqual(@as(u32, 1), Air.SwitchBr.hintBagCount(9));
    try std.testing.expectEqual(@as(u32, 2), Air.SwitchBr.hintBagCount(10));
    try std.testing.expectEqual(@as(u32, 2), Air.SwitchBr.hintBagCount(19));
    try std.testing.expectEqual(@as(u32, 3), Air.SwitchBr.hintBagCount(20));
}

test "the owned-slice guard sees air_extra and only air_extra" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_extra = .empty;
    defer sema.air_extra.deinit(gpa);
    try sema.air_extra.appendSlice(gpa, &.{ 1, 2, 3, 4 });

    const borrowed: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[1..3]);
    try std.testing.expect(overlapsExtra(Air.Inst.Index, &sema, borrowed));

    const owned = [_]Air.Inst.Index{ @enumFromInt(1), @enumFromInt(2) };
    try std.testing.expect(!overlapsExtra(Air.Inst.Index, &sema, &owned));
    try std.testing.expect(!overlapsExtra(Air.Inst.Index, &sema, &.{}));
}

test "the in-place extra write lands on the named word" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_extra = .empty;
    defer sema.air_extra.deinit(gpa);
    try sema.air_extra.appendSlice(gpa, &.{ 1, 2, 3 });

    setExtraWord(&sema, 1, 9);
    try std.testing.expectEqualSlices(u32, &.{ 1, 9, 3 }, sema.air_extra.items);
    setExtraWord(&sema, 2, 7);
    try std.testing.expectEqualSlices(u32, &.{ 1, 9, 7 }, sema.air_extra.items);
}
