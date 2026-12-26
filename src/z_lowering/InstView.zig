//! Typed AIR instruction and payload views.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstSchema = @import("./InstSchema.zig");
const AirView = @import("./AirView.zig");
const TagSets = @import("./TagSets.zig");
const TypeFacts = @import("./TypeFacts.zig");
const abortCompilation = FailureChannel.abortCompilation;
/// A body-index window is the existing `BodyRef` handle: it already carries the offset, length and
/// rollback tripwire, and body readers already iterate it with `BodyCursor`. The alias names the
/// role in `Payload` without introducing a second body-handle implementation.
const IndexWindow = AirView.BodyRef;

/// One instruction's read-only view. Every field is re-read from the live tables, so a view is a
/// pair of small values rather than a borrowed slice: appends between two reads cannot make it
/// dangle. Write paths stay with `Operands`' transient field pointers; this type never hands out an
/// address.
const InstView = @This();

sema: *const Sema,
inst: Air.Inst.Index,

// AIR word layout pin: `air_extra` stores u32 words, and the pass reinterprets slices of those
// words as `Air.Inst.Index` / `Air.Inst.Ref` at its cast sites. Both enums are u32-tagged
// (4 bytes, align 4) and the `[2]` checks pin the two-element payload shapes; a backing-type
// change must fail the build here instead of silently corrupting extra traffic.
comptime {
    if (@sizeOf(Air.Inst.Index) != @sizeOf(u32) or
        @alignOf(Air.Inst.Index) != @alignOf(u32) or
        @sizeOf([2]Air.Inst.Index) != @sizeOf([2]u32))
    {
        @compileError("Air.Inst.Index must match a u32 word and a two-element payload shape");
    }
    if (@sizeOf(Air.Inst.Ref) != @sizeOf(u32) or
        @alignOf(Air.Inst.Ref) != @alignOf(u32) or
        @sizeOf([2]Air.Inst.Ref) != @sizeOf([2]u32))
    {
        @compileError("Air.Inst.Ref must match a u32 word and a two-element payload shape");
    }
}

fn instView(sema: *const Sema, inst: Air.Inst.Index) InstView {
    return .{ .sema = sema, .inst = inst };
}

fn tag(self: InstView) Air.Inst.Tag {
    return AirView.tagOf(self.sema, self.inst);
}

fn rawData(self: InstView) Air.Inst.Data {
    // The one raw member read: the union is untagged, so it is meaningful only next to the form the
    // schema derives from the tag, which `data()` switches on immediately. Keeping the take here
    // rather than on `AirView` means the untyped member cannot be named above this file.
    return self.sema.air_instructions.items(.data)[@intFromEnum(self.inst)];
}

fn data(self: InstView) Data {
    const inst_tag = self.tag();
    const data_value = self.rawData();
    return switch (InstSchema.dataForm(inst_tag)) {
        .no_op => .{ .no_op = data_value.no_op },
        .un_op => .{ .un_op = data_value.un_op },
        .bin_op => .{ .bin_op = data_value.bin_op },
        .ty => .{ .ty = data_value.ty },
        .arg => .{ .arg = data_value.arg },
        .ty_op => .{ .ty_op = data_value.ty_op },
        .ty_pl => .{ .ty_pl = data_value.ty_pl },
        .br => .{ .br = data_value.br },
        .repeat => .{ .repeat = data_value.repeat },
        .pl_op => .{ .pl_op = data_value.pl_op },
        .dbg_stmt => .{ .dbg_stmt = data_value.dbg_stmt },
        .atomic_load => .{ .atomic_load = data_value.atomic_load },
        .prefetch => .{ .prefetch = data_value.prefetch },
        .reduce => .{ .reduce = data_value.reduce },
        .vector_store_elem => .{ .vector_store_elem = data_value.vector_store_elem },
        .ty_nav => .{ .ty_nav = data_value.ty_nav },
        .inferred_alloc_comptime => .{ .inferred_alloc_comptime = data_value.inferred_alloc_comptime },
        .inferred_alloc => .{ .inferred_alloc = data_value.inferred_alloc },
    };
}

/// The merged read-only payload: the `Data` member alone for tags without a modeled extra,
/// trailing, body or switch shape, or the `Data` fields together with that shape's references
/// and windows. Tags with no modeled shape keep the `.data` variant; `payload()` switches on the
/// schema's payload form, so a new form stops the build here.
fn payload(self: InstView) Payload {
    return switch (InstSchema.payloadForm(self.tag())) {
        .data => .{ .data = self.data() },
        .ty_pl_bin => blk: {
            const ty_pl = self.tyPl();
            const bin = AirView.headerOf(self.sema, Air.Bin, self.inst, ty_pl.payload).data;
            break :blk .{ .ty_pl_bin = .{ .ty = ty_pl.ty, .lhs = bin.lhs, .rhs = bin.rhs } };
        },
        .pl_op_bin => blk: {
            const pl_op = self.plOp();
            const bin = AirView.headerOf(self.sema, Air.Bin, self.inst, pl_op.payload).data;
            break :blk .{ .pl_op_bin = .{ .operand = pl_op.operand, .lhs = bin.lhs, .rhs = bin.rhs } };
        },
        .ty_pl_vector_cmp => blk: {
            const ty_pl = self.tyPl();
            const vector_cmp = AirView.headerOf(self.sema, Air.VectorCmp, self.inst, ty_pl.payload).data;
            break :blk .{ .ty_pl_vector_cmp = .{
                .ty = ty_pl.ty,
                .lhs = vector_cmp.lhs,
                .rhs = vector_cmp.rhs,
                .op = vector_cmp.op,
            } };
        },
        .ty_pl_struct_field => blk: {
            const ty_pl = self.tyPl();
            const field = AirView.headerOf(self.sema, Air.StructField, self.inst, ty_pl.payload).data;
            break :blk .{ .ty_pl_struct_field = .{
                .ty = ty_pl.ty,
                .struct_operand = field.struct_operand,
                .field_index = field.field_index,
            } };
        },
        .ty_pl_try_ptr => blk: {
            const ty_pl = self.tyPl();
            const try_ptr = AirView.headerOf(self.sema, Air.TryPtr, self.inst, ty_pl.payload);
            AirView.assertExtraWindowFits(self.sema, self.inst, try_ptr.end, try_ptr.data.body_len);
            const body = AirView.borrowBody(self.sema, try_ptr.end, try_ptr.data.body_len);
            break :blk .{ .ty_pl_try_ptr = .{
                .ty = ty_pl.ty,
                .ptr = try_ptr.data.ptr,
                .body = body,
            } };
        },
        .ty_pl_field_parent_ptr => blk: {
            const ty_pl = self.tyPl();
            const field = AirView.headerOf(self.sema, Air.FieldParentPtr, self.inst, ty_pl.payload).data;
            break :blk .{ .ty_pl_field_parent_ptr = .{
                .ty = ty_pl.ty,
                .field_ptr = field.field_ptr,
                .field_index = field.field_index,
            } };
        },
        .ty_pl_cmpxchg => blk: {
            const ty_pl = self.tyPl();
            const cmpxchg = AirView.headerOf(self.sema, Air.Cmpxchg, self.inst, ty_pl.payload).data;
            break :blk .{ .ty_pl_cmpxchg = .{
                .ty = ty_pl.ty,
                .ptr = cmpxchg.ptr,
                .expected_value = cmpxchg.expected_value,
                .new_value = cmpxchg.new_value,
                .flags = cmpxchg.flags,
            } };
        },
        .pl_op_atomic_rmw => blk: {
            const pl_op = self.plOp();
            const atomic_rmw = AirView.headerOf(self.sema, Air.AtomicRmw, self.inst, pl_op.payload).data;
            break :blk .{ .pl_op_atomic_rmw = .{
                .ptr = pl_op.operand,
                .operand = atomic_rmw.operand,
                .flags = atomic_rmw.flags,
            } };
        },
        .ty_pl_union_init => blk: {
            const ty_pl = self.tyPl();
            const union_init = AirView.headerOf(self.sema, Air.UnionInit, self.inst, ty_pl.payload).data;
            break :blk .{ .ty_pl_union_init = .{
                .ty = ty_pl.ty,
                .field_index = union_init.field_index,
                .init = union_init.init,
            } };
        },
        .vector_store_elem_bin => blk: {
            const member = self.vectorStoreElem();
            const bin = AirView.headerOf(self.sema, Air.Bin, self.inst, member.payload).data;
            break :blk .{ .vector_store_elem_bin = .{
                .vector_ptr = member.vector_ptr,
                .lhs = bin.lhs,
                .rhs = bin.rhs,
            } };
        },
        .ty_pl_block => blk: {
            const ty_pl = self.tyPl();
            const block = AirView.headerOf(self.sema, Air.Block, self.inst, ty_pl.payload);
            AirView.assertExtraWindowFits(self.sema, self.inst, block.end, block.data.body_len);
            const body = AirView.borrowBody(self.sema, block.end, block.data.body_len);
            break :blk .{ .ty_pl_block = .{ .ty = ty_pl.ty, .body = body } };
        },
        .ty_pl_dbg_inline_block => blk: {
            const ty_pl = self.tyPl();
            const inline_block = AirView.headerOf(self.sema, Air.DbgInlineBlock, self.inst, ty_pl.payload);
            AirView.assertExtraWindowFits(self.sema, self.inst, inline_block.end, inline_block.data.body_len);
            const body = AirView.borrowBody(self.sema, inline_block.end, inline_block.data.body_len);
            break :blk .{ .ty_pl_dbg_inline_block = .{
                .ty = ty_pl.ty,
                .func = inline_block.data.func,
                .body = body,
            } };
        },
        .pl_op_cond_br => blk: {
            const pl_op = self.plOp();
            const cond = AirView.headerOf(self.sema, Air.CondBr, self.inst, pl_op.payload);
            const then_len: usize = cond.data.then_body_len;
            AirView.assertExtraWindowFits(self.sema, self.inst, cond.end, cond.data.then_body_len);
            AirView.assertExtraWindowFits(self.sema, self.inst, cond.end + then_len, cond.data.else_body_len);
            const then_body = AirView.borrowBody(self.sema, cond.end, cond.data.then_body_len);
            const else_body = AirView.borrowBody(self.sema, cond.end + then_len, cond.data.else_body_len);
            break :blk .{ .pl_op_cond_br = .{
                .operand = pl_op.operand,
                .then_body = then_body,
                .else_body = else_body,
                .branch_hints = cond.data.branch_hints,
            } };
        },
        .pl_op_try => blk: {
            const pl_op = self.plOp();
            const try_extra = AirView.headerOf(self.sema, Air.Try, self.inst, pl_op.payload);
            AirView.assertExtraWindowFits(self.sema, self.inst, try_extra.end, try_extra.data.body_len);
            const body = AirView.borrowBody(self.sema, try_extra.end, try_extra.data.body_len);
            break :blk .{ .pl_op_try = .{ .operand = pl_op.operand, .body = body } };
        },
        .pl_op_switch => blk: {
            const pl_op = self.plOp();
            assertSwitchPayloadFits(self.sema, self.inst);
            const switch_extra = AirView.headerOf(self.sema, Air.SwitchBr, self.inst, pl_op.payload);
            break :blk .{ .pl_op_switch = .{
                .operand = pl_op.operand,
                .cases = .{
                    .sema = self.sema,
                    .inst = self.inst,
                    .off = pl_op.payload,
                    .cases_len = switch_extra.data.cases_len,
                    .else_body_len = switch_extra.data.else_body_len,
                    .else_label = 0,
                    .extra_len = self.sema.air_extra.items.len,
                    .kind = .body,
                },
            } };
        },
        .pl_op_z_switch => blk: {
            const pl_op = self.plOp();
            assertZSwitchPayloadFits(self.sema, self.inst);
            const switch_extra = AirView.headerOf(self.sema, Air.ZSwitchBr, self.inst, pl_op.payload);
            break :blk .{ .pl_op_z_switch = .{
                .operand = pl_op.operand,
                .cases = .{
                    .sema = self.sema,
                    .inst = self.inst,
                    .off = pl_op.payload,
                    .cases_len = switch_extra.data.cases_len,
                    .else_body_len = 0,
                    .else_label = switch_extra.data.else_label,
                    .extra_len = self.sema.air_extra.items.len,
                    .kind = .label,
                },
            } };
        },
        .pl_op_call_args => blk: {
            const pl_op = self.plOp();
            const call = AirView.headerOf(self.sema, Air.Call, self.inst, pl_op.payload);
            const args = borrowWindow(Air.Inst.Ref, self.sema, self.inst, call.end, call.data.args_len);
            break :blk .{ .pl_op_call_args = .{ .operand = pl_op.operand, .args = args } };
        },
        .ty_pl_z_spawn => blk: {
            const ty_pl = self.tyPl();
            const spawn = AirView.headerOf(self.sema, Air.ZSpawn, self.inst, ty_pl.payload);
            const init_args = borrowWindow(Air.Inst.Ref, self.sema, self.inst, spawn.end, spawn.data.init_args_len);
            break :blk .{ .ty_pl_z_spawn = .{
                .ty = ty_pl.ty,
                .allocator = spawn.data.allocator,
                .first_call = spawn.data.first_call,
                .allocation = spawn.data.allocation,
                .ctx_value = spawn.data.ctx_value,
                .init_fn = spawn.data.init_fn,
                .init_args = init_args,
            } };
        },
        .ty_pl_z_label => blk: {
            const ty_pl = self.tyPl();
            const label = AirView.headerOf(self.sema, Air.ZLabel, self.inst, ty_pl.payload).data;
            break :blk .{ .ty_pl_z_label = .{ .id = label.id } };
        },
        .pl_op_z_br => blk: {
            const pl_op = self.plOp();
            const jump = AirView.headerOf(self.sema, Air.ZBr, self.inst, pl_op.payload).data;
            break :blk .{ .pl_op_z_br = .{ .operand = pl_op.operand, .id = jump.id } };
        },
        .ty_pl_z_call => blk: {
            const ty_pl = self.tyPl();
            const z_call = AirView.headerOf(self.sema, Air.ZCall, self.inst, ty_pl.payload).data;
            // An empty range means the site had no live defer (plain or errdefer), and the
            // recorded offset is then meaningless; a null window keeps that contract instead of
            // handing out a body handle into words the site never owned.
            const cleanup = if (z_call.cleanup_len == 0) null else AirView.borrowBody(
                self.sema,
                z_call.cleanup_off,
                z_call.cleanup_len,
            );
            break :blk .{ .ty_pl_z_call = .{
                .ty = ty_pl.ty,
                .args_len = z_call.args_len,
                .inner_call = z_call.inner_call,
                .cleanup = cleanup,
            } };
        },
        .pl_op_z_cond_br => blk: {
            const pl_op = self.plOp();
            const cond = AirView.headerOf(self.sema, Air.ZCondBr, self.inst, pl_op.payload).data;
            break :blk .{ .pl_op_z_cond_br = .{
                .operand = pl_op.operand,
                .then_label = cond.then_label,
                .else_label = cond.else_label,
                .branch_hints = cond.branch_hints,
            } };
        },
        .ty_pl_aggregate => blk: {
            const ty_pl = self.tyPl();
            const elem_count: usize = @intCast(ty_pl.ty.toType().arrayLen(self.sema.pt.zcu));
            const elements = borrowWindow(Air.Inst.Ref, self.sema, self.inst, ty_pl.payload, elem_count);
            break :blk .{ .ty_pl_aggregate = .{ .ty = ty_pl.ty, .elements = elements } };
        },
        .ty_pl_asm => blk: {
            const ty_pl = self.tyPl();
            const asm_extra = AirView.headerOf(self.sema, Air.Asm, self.inst, ty_pl.payload);
            const ref_count: usize = @as(usize, asm_extra.data.flags.outputs_len) + asm_extra.data.inputs_len;
            const refs = borrowWindow(Air.Inst.Ref, self.sema, self.inst, asm_extra.end, ref_count);
            break :blk .{ .ty_pl_asm = .{
                .ty = ty_pl.ty,
                .source_len = asm_extra.data.source_len,
                .inputs_len = asm_extra.data.inputs_len,
                .outputs_len = asm_extra.data.flags.outputs_len,
                .clobbers = asm_extra.data.clobbers,
                .flags = asm_extra.data.flags,
                .refs = refs,
            } };
        },
        .ty_pl_shuffle_one => blk: {
            const ty_pl = self.tyPl();
            const mask_len: usize = @intCast(ty_pl.ty.toType().vectorLen(self.sema.pt.zcu));
            const mask = borrowWindow(Air.ShuffleOneMask, self.sema, self.inst, ty_pl.payload, mask_len);
            const operand = extraRef(self.sema, self.inst, @as(usize, ty_pl.payload) + mask_len);
            break :blk .{ .ty_pl_shuffle_one = .{ .ty = ty_pl.ty, .operand = operand, .mask = mask } };
        },
        .ty_pl_shuffle_two => blk: {
            const ty_pl = self.tyPl();
            const mask_len: usize = @intCast(ty_pl.ty.toType().vectorLen(self.sema.pt.zcu));
            const mask = borrowWindow(Air.ShuffleTwoMask, self.sema, self.inst, ty_pl.payload, mask_len);
            const start = @as(usize, ty_pl.payload) + mask_len;
            const a = extraRef(self.sema, self.inst, start);
            const b = extraRef(self.sema, self.inst, start + 1);
            break :blk .{ .ty_pl_shuffle_two = .{ .ty = ty_pl.ty, .a = a, .b = b, .mask = mask } };
        },
    };
}

fn tyPl(self: InstView) @FieldType(Air.Inst.Data, "ty_pl") {
    return dataAs(self.sema, self.inst, .ty_pl);
}

fn plOp(self: InstView) @FieldType(Air.Inst.Data, "pl_op") {
    return dataAs(self.sema, self.inst, .pl_op);
}

fn vectorStoreElem(self: InstView) @FieldType(Air.Inst.Data, "vector_store_elem") {
    return dataAs(self.sema, self.inst, .vector_store_elem);
}

/// The active `Air.Inst.Data` member's word count, which is the unit `AuditWindow.len` uses. The
/// reference scan reads `dataMemberBytes` bytes instead: rounding a member narrower than a word up
/// to whole words would read padding that can decode as a live reference.
fn dataWordCount(self: InstView) u32 {
    const member_bytes = dataMemberBytes(self.sema, self.inst);
    return (member_bytes + @sizeOf(u32) - 1) / @sizeOf(u32);
}

/// A fixed extra header is a candidate only when it contains at least one `Air.Inst.Ref`; headers
/// made only of counts, flags and interned indices are not ref windows.
fn fixedHeader(self: InstView) ?AuditWindow {
    return switch (InstSchema.payloadForm(self.tag())) {
        .data,
        .pl_op_call_args,
        .ty_pl_z_call,
        .ty_pl_z_label,
        .pl_op_z_br,
        .pl_op_z_cond_br,
        .ty_pl_aggregate,
        .ty_pl_asm,
        .ty_pl_shuffle_one,
        .ty_pl_shuffle_two,
        .ty_pl_block,
        .ty_pl_dbg_inline_block,
        .pl_op_cond_br,
        .pl_op_try,
        .pl_op_switch,
        .pl_op_z_switch,
        => null,
        .ty_pl_bin => headerWindow(self.tyPl().payload, Air.Bin),
        .pl_op_bin => headerWindow(self.plOp().payload, Air.Bin),
        .ty_pl_vector_cmp => headerWindow(self.tyPl().payload, Air.VectorCmp),
        .ty_pl_struct_field => headerWindow(self.tyPl().payload, Air.StructField),
        .ty_pl_try_ptr => headerWindow(self.tyPl().payload, Air.TryPtr),
        .ty_pl_field_parent_ptr => headerWindow(self.tyPl().payload, Air.FieldParentPtr),
        .ty_pl_cmpxchg => headerWindow(self.tyPl().payload, Air.Cmpxchg),
        .pl_op_atomic_rmw => headerWindow(self.plOp().payload, Air.AtomicRmw),
        .ty_pl_union_init => headerWindow(self.tyPl().payload, Air.UnionInit),
        .vector_store_elem_bin => headerWindow(self.vectorStoreElem().payload, Air.Bin),
        .ty_pl_z_spawn => headerWindow(self.tyPl().payload, Air.ZSpawn),
    };
}

/// Enumerate the windows the schema declares for one instruction: the active Data member, the fixed
/// extra header when it contains refs, the trailing Ref/mask/body tables, and a switch's per-case
/// item/range/body regions. The walk stops at these windows; it never scans the whole shared extra
/// pool. A callback keeps the enumeration allocation-free and lets the audit stop on its own error.
fn forEachAuditWindow(self: InstView, ctx: anytype, comptime visit: anytype) !void {
    // Decode first: `payload()` validates every extra window before the callback may read one.
    const decoded_payload = self.payload();
    const data_len = self.dataWordCount();
    if (data_len != 0) try visit(ctx, .{
        .source = .data,
        .off = 0,
        .len = data_len,
        .role = .operand_ref,
    });
    if (self.fixedHeader()) |header| try visit(ctx, header);
    switch (decoded_payload) {
        .data,
        .ty_pl_bin,
        .pl_op_bin,
        .ty_pl_vector_cmp,
        .ty_pl_struct_field,
        .ty_pl_field_parent_ptr,
        .ty_pl_cmpxchg,
        .pl_op_atomic_rmw,
        .ty_pl_union_init,
        .vector_store_elem_bin,
        .ty_pl_z_label,
        .pl_op_z_br,
        .pl_op_z_cond_br,
        => {},
        .ty_pl_try_ptr => |decoded| try visit(ctx, indexWindow(decoded.body)),
        .ty_pl_z_call => |decoded| {
            if (decoded.cleanup) |cleanup| try visit(ctx, indexWindow(cleanup));
        },
        .ty_pl_block => |decoded| try visit(ctx, indexWindow(decoded.body)),
        .ty_pl_dbg_inline_block => |decoded| try visit(ctx, indexWindow(decoded.body)),
        .pl_op_cond_br => |decoded| {
            try visit(ctx, indexWindow(decoded.then_body));
            try visit(ctx, indexWindow(decoded.else_body));
        },
        .pl_op_try => |decoded| try visit(ctx, indexWindow(decoded.body)),
        .pl_op_switch => |decoded| {
            var cases = decoded.cases.caseCursor();
            while (cases.next()) |case| {
                try visit(ctx, refWindow(case.items, .non_operand_ref));
                try visit(ctx, refWindow(case.ranges, .non_operand_ref));
                try visit(ctx, indexWindow(case.body));
            }
            try visit(ctx, indexWindow(decoded.cases.elseBody()));
        },
        .pl_op_z_switch => |decoded| {
            var cases = decoded.cases.caseCursor();
            while (cases.next()) |case| {
                try visit(ctx, refWindow(case.items, .non_operand_ref));
                try visit(ctx, refWindow(case.ranges, .non_operand_ref));
            }
        },
        .pl_op_call_args => |decoded| try visit(ctx, refWindow(decoded.args, .operand_ref)),
        .ty_pl_z_spawn => |decoded| try visit(ctx, refWindow(decoded.init_args, .operand_ref)),
        .ty_pl_aggregate => |decoded| try visit(ctx, refWindow(decoded.elements, .operand_ref)),
        .ty_pl_asm => |decoded| try visit(ctx, refWindow(decoded.refs, .operand_ref)),
        .ty_pl_shuffle_one => |decoded| {
            try visit(ctx, maskWindow(decoded.mask));
            try visit(ctx, .{
                .source = .extra,
                .off = @intCast(@as(usize, decoded.mask.off) + decoded.mask.len),
                .len = 1,
                .role = .operand_ref,
            });
        },
        .ty_pl_shuffle_two => |decoded| {
            try visit(ctx, maskWindow(decoded.mask));
            try visit(ctx, .{
                .source = .extra,
                .off = @intCast(@as(usize, decoded.mask.off) + decoded.mask.len),
                .len = 2,
                .role = .operand_ref,
            });
        },
    }
}

/// The `Air.Inst.Data` member the schema names for `inst`, without reading the member itself.
/// Consumers that must prove a tag's shape before writing it (the writer's `setData`) use this
/// instead of a `dataAs` read, which would decode a slot the writer is about to fill.
pub fn dataForm(sema: *const Sema, inst: Air.Inst.Index) InstSchema.DataForm {
    return InstSchema.dataForm(AirView.tagOf(sema, inst));
}

/// Read the `Data` member the schema names for `inst`, asserted to be `form`'s member. A consumer
/// that already knows the tag's shape names the form instead of restating the member; a tag whose
/// row names another member is our own decode bug, so the mismatch fails loud here rather than
/// reading a neighbouring member. This is the only Data-member read path above the raw layer: the
/// member is selected by the schema, not by a tag arm, so a new tag cannot silently choose a wrong
/// member.
pub fn dataAs(
    sema: *const Sema,
    inst: Air.Inst.Index,
    comptime form: InstSchema.DataForm,
) @FieldType(Air.Inst.Data, @tagName(form)) {
    // Check the row before `data()` touches the member: a caller that names the wrong form must
    // fail on its own bug, not decode whatever member the tag happens to activate.
    const actual = dataForm(sema, inst);
    if (actual != form) {
        abortCompilation("tag {s} decodes data {s}, expected {s}: inst={d}", .{
            AirView.tagNameOf(sema, inst), @tagName(actual), @tagName(form),
            @intFromEnum(inst),
        });
    }
    const decoded = instView(sema, inst).data();
    return @field(decoded, @tagName(form));
}

/// Whether a source container instruction declares its result as `noreturn`. Such a container
/// has no block-parameter value: `BlockParams` materializes no label for it, and any fallthrough
/// out of its child body ends the enclosing flow rather than continuing after the container.
pub fn containerIsNoreturn(sema: *const Sema, inst: Air.Inst.Index) bool {
    return dataAs(sema, inst, .ty_pl).ty.toType().toIntern() == .noreturn_type;
}

/// Whether `user` reads `def` in the emitted body. Debug records emit no instruction and are not
/// readers; a `br` whose target *is* the definition is that container's delivery rather than a
/// read of its result.
pub fn isEmittedRead(
    sema: *const Sema,
    def: Air.Inst.Index,
    user: Air.Inst.Index,
) bool {
    const use_tag = AirView.tagOf(sema, user);
    if (TagSets.isDebugRecord(use_tag)) return false;
    if (use_tag == .br and dataAs(sema, user, .br).block_inst == def) return false;
    return true;
}

/// Decode the merged payload of one instruction, asserted to be `form`'s variant. A consumer that
/// already knows the tag's shape names the form instead of restating the `Data` member and the
/// extra record: the payload form carries both, so the record and its windows cannot be decoded
/// from the wrong member. A tag whose row names another form is our own decode bug, so the
/// mismatch fails loud here rather than reading a neighbouring record.
pub fn payloadAs(
    sema: *const Sema,
    inst: Air.Inst.Index,
    comptime form: InstSchema.PayloadForm,
) @FieldType(Payload, @tagName(form)) {
    const decoded = instView(sema, inst).payload();
    const actual = std.meta.activeTag(decoded);
    if (actual != form) {
        abortCompilation("tag {s} decodes payload {s}, expected {s}: inst={d}", .{
            AirView.tagNameOf(sema, inst), @tagName(actual), @tagName(form),
            @intFromEnum(inst),
        });
    }
    return @field(decoded, @tagName(form));
}

/// The fold `SwitchFold` describes. `inst` must be a `switch_br` or `loop_switch_br`; the typed
/// decode proves the whole payload before it hands out the case cursor, so a truncated case list is
/// an ICE here rather than a slice past the extra table.
pub fn switchFold(sema: *Sema, inst: Air.Inst.Index) Zcu.SemaError!SwitchFold {
    const switch_payload = payloadAs(sema, inst, .pl_op_switch);
    const operand_ty = AirView.typeOf(sema, switch_payload.operand);
    // A runtime operand with bits is a dispatch like any other; the fold is about the operand type,
    // not about the case list.
    if (try operand_ty.hasRuntimeBitsSema(sema.pt)) return .none;
    var first_carrying: ?u32 = null;
    var case_iter = switch_payload.cases.caseCursor();
    while (case_iter.next()) |switch_case| {
        if (switch_case.items.len == 0 and switch_case.ranges.len == 0) continue;
        if (first_carrying == null) first_carrying = switch_case.index;
    }
    if ((try TypeFacts.singleValueRef(sema, operand_ty)) != null) {
        return if (first_carrying) |case_idx| .{ .case_idx = case_idx } else .none;
    }
    return if (first_carrying != null) .refuse_valueless else .none;
}

/// The two payload layouts a switch case walk serves: an upstream `SwitchBr` whose cases carry
/// inline bodies, and a `ZSwitchBr` whose cases name labels.
const SwitchKind = enum { body, label };

/// Whether one switch payload's header, hint bags, every case record (header, items, ranges,
/// body) and the else body all lie inside `air_extra`.
///
/// The typed `Switch` re-parses the case table from the live store, so the complete payload is
/// proven here before the handle is made. The walk follows the declared layout: two header words,
/// `hintBagCount` bag words, one case header plus its trailing words per case, then the else body
/// for a body payload. A label payload has no else body: its else target is a header word, and
/// each case's target is a header word too.
pub fn switchPayloadFits(sema: *const Sema, payload_off: u32) bool {
    return switchPayloadFitsKind(sema, payload_off, .body);
}

/// The `z_switch_br` counterpart of `switchPayloadFits`; the walk is the same, with a label in
/// each case header and no else body behind the table.
fn zSwitchPayloadFits(sema: *const Sema, payload_off: u32) bool {
    return switchPayloadFitsKind(sema, payload_off, .label);
}

fn switchPayloadFitsKind(sema: *const Sema, payload_off: u32, kind: SwitchKind) bool {
    const live = sema.air_extra.items.len;
    const header_words = switch (kind) {
        .body => AirView.headerWordCount(Air.SwitchBr),
        .label => AirView.headerWordCount(Air.ZSwitchBr),
    };
    if (!AirView.windowFits(live, payload_off, header_words)) return false;
    const cases_len: usize = switch (kind) {
        .body => AirView.extraData(sema, Air.SwitchBr, payload_off).data.cases_len,
        .label => AirView.extraData(sema, Air.ZSwitchBr, payload_off).data.cases_len,
    };
    const bag_count: usize = Air.SwitchBr.hintBagCount(@intCast(cases_len));
    var cursor: usize = payload_off + header_words;
    if (!AirView.windowFits(live, cursor, bag_count)) return false;
    cursor += bag_count;
    const case_header_len = switch (kind) {
        .body => AirView.headerWordCount(Air.SwitchBr.Case),
        .label => AirView.headerWordCount(Air.ZSwitchBr.Case),
    };
    const Header = struct {
        end: usize,
        items_len: u32,
        ranges_len: u32,
        body_len: u32,
    };
    for (0..cases_len) |_| {
        if (!AirView.windowFits(live, cursor, case_header_len)) return false;
        const header: Header = switch (kind) {
            .body => blk: {
                const case_header = AirView.extraData(sema, Air.SwitchBr.Case, cursor);
                break :blk .{
                    .end = case_header.end,
                    .items_len = case_header.data.items_len,
                    .ranges_len = case_header.data.ranges_len,
                    .body_len = case_header.data.body_len,
                };
            },
            .label => blk: {
                const case_header = AirView.extraData(sema, Air.ZSwitchBr.Case, cursor);
                break :blk .{
                    .end = case_header.end,
                    .items_len = case_header.data.items_len,
                    .ranges_len = case_header.data.ranges_len,
                    .body_len = 0,
                };
            },
        };
        cursor = header.end;
        const items_len: usize = header.items_len;
        if (!AirView.windowFits(live, cursor, items_len)) return false;
        cursor += items_len;
        // Divide before multiplying: on a 32-bit host a `ranges_len` near 2^31 would wrap the
        // `usize` product back into a window that looks valid.
        const ranges_len: usize = header.ranges_len;
        if (ranges_len > (live - cursor) / 2) return false;
        const ranges_word_count = ranges_len * 2;
        cursor += ranges_word_count;
        const body_len: usize = header.body_len;
        if (!AirView.windowFits(live, cursor, body_len)) return false;
        cursor += body_len;
    }
    return switch (kind) {
        .body => blk: {
            const else_body_len: usize = AirView.extraData(sema, Air.SwitchBr, payload_off).data.else_body_len;
            break :blk AirView.windowFits(live, cursor, else_body_len);
        },
        .label => true,
    };
}

/// Decode one fixed container's child bodies without aborting on a bad window. The header is
/// bounds-checked before `headerOf`, and each trailing body before `borrowBody`; the caller maps
/// `malformed` to its audit, so a payload Sema wrote wrong stays a named downgrade.
pub fn childBodies(sema: *const Sema, inst: Air.Inst.Index) ChildBodies {
    const inst_tag = AirView.tagOf(sema, inst);
    const extra_len = sema.air_extra.items.len;
    return switch (inst_tag) {
        .block, .loop => blk: {
            const payload_off = dataAs(sema, inst, .ty_pl).payload;
            if (!AirView.windowFits(extra_len, payload_off, AirView.headerWordCount(Air.Block)))
                break :blk .{ .malformed = inst_tag };
            const header = AirView.headerOf(sema, Air.Block, inst, payload_off);
            if (!AirView.windowFits(extra_len, header.end, header.data.body_len))
                break :blk .{ .malformed = inst_tag };
            break :blk .{ .decoded = .{
                .shape = if (inst_tag == .loop) .loop else .block,
                .bodies = .{ AirView.borrowBody(sema, header.end, header.data.body_len), null },
            } };
        },
        .cond_br => blk: {
            const payload_off = dataAs(sema, inst, .pl_op).payload;
            if (!AirView.windowFits(extra_len, payload_off, AirView.headerWordCount(Air.CondBr)))
                break :blk .{ .malformed = inst_tag };
            const header = AirView.headerOf(sema, Air.CondBr, inst, payload_off);
            const then_len: usize = header.data.then_body_len;
            const else_len: usize = header.data.else_body_len;
            if (!AirView.windowFits(extra_len, header.end, then_len) or
                !AirView.windowFits(extra_len, header.end + then_len, else_len))
                break :blk .{ .malformed = inst_tag };
            break :blk .{ .decoded = .{
                .shape = .cond_br,
                .bodies = .{
                    AirView.borrowBody(sema, header.end, header.data.then_body_len),
                    AirView.borrowBody(sema, header.end + then_len, header.data.else_body_len),
                },
            } };
        },
        .@"try", .try_cold => blk: {
            const payload_off = dataAs(sema, inst, .pl_op).payload;
            if (!AirView.windowFits(extra_len, payload_off, AirView.headerWordCount(Air.Try)))
                break :blk .{ .malformed = inst_tag };
            const header = AirView.headerOf(sema, Air.Try, inst, payload_off);
            if (!AirView.windowFits(extra_len, header.end, header.data.body_len))
                break :blk .{ .malformed = inst_tag };
            break :blk .{ .decoded = .{
                .shape = .try_body,
                .bodies = .{ AirView.borrowBody(sema, header.end, header.data.body_len), null },
            } };
        },
        .try_ptr, .try_ptr_cold => blk: {
            const payload_off = dataAs(sema, inst, .ty_pl).payload;
            if (!AirView.windowFits(extra_len, payload_off, AirView.headerWordCount(Air.TryPtr)))
                break :blk .{ .malformed = inst_tag };
            const header = AirView.headerOf(sema, Air.TryPtr, inst, payload_off);
            if (!AirView.windowFits(extra_len, header.end, header.data.body_len))
                break :blk .{ .malformed = inst_tag };
            break :blk .{ .decoded = .{
                .shape = .try_ptr,
                .bodies = .{ AirView.borrowBody(sema, header.end, header.data.body_len), null },
            } };
        },
        .dbg_inline_block => blk: {
            const payload_off = dataAs(sema, inst, .ty_pl).payload;
            if (!AirView.windowFits(extra_len, payload_off, AirView.headerWordCount(Air.DbgInlineBlock)))
                break :blk .{ .malformed = inst_tag };
            const header = AirView.headerOf(sema, Air.DbgInlineBlock, inst, payload_off);
            if (!AirView.windowFits(extra_len, header.end, header.data.body_len))
                break :blk .{ .malformed = inst_tag };
            break :blk .{ .decoded = .{
                .shape = .inline_block,
                .bodies = .{ AirView.borrowBody(sema, header.end, header.data.body_len), null },
            } };
        },
        // A `z_call` hosts its cancel cleanup as a terminal child body. An empty range is the
        // site with no live defer (plain or errdefer): it hosts no body at all, so the walk has
        // nothing to register and answers `none`. A range that does not fit the live table is the
        // same named-audit downgrade as every other fixed container.
        .z_call => blk: {
            const payload_off = dataAs(sema, inst, .ty_pl).payload;
            if (!AirView.windowFits(extra_len, payload_off, AirView.headerWordCount(Air.ZCall)))
                break :blk .{ .malformed = inst_tag };
            const header = AirView.headerOf(sema, Air.ZCall, inst, payload_off);
            if (header.data.cleanup_len == 0) break :blk .none;
            if (!AirView.windowFits(extra_len, header.data.cleanup_off, header.data.cleanup_len))
                break :blk .{ .malformed = inst_tag };
            break :blk .{ .decoded = .{
                .shape = .z_call,
                .bodies = .{ AirView.borrowBody(sema, header.data.cleanup_off, header.data.cleanup_len), null },
            } };
        },
        else => .none,
    };
}

/// Call `visit(ctx, target, location)` for every live instruction reference in the schema-declared
/// extra operand windows, and for no other word. This is the extra-table half of the missed-ref
/// audit; the Data half is `Operands.payloadRefs`, which bounds itself with `dataMemberBytes`. The
/// two halves roll in separately because a reserved body slot has no `Data` to decode.
/// Switch case items/ranges, body indexes and shuffle masks are not operand references and are
/// skipped by role.
pub fn forEachExtraOperandRef(
    sema: *const Sema,
    user: Air.Inst.Index,
    live_count: u32,
    ctx: anytype,
    comptime visit: anytype,
) !void {
    if (!hasExtraOperandRef(InstSchema.payloadForm(AirView.tagOf(sema, user)))) return;
    var visitor: ExtraRefVisitor(@TypeOf(ctx), visit) = .{
        .sema = sema,
        .live_count = live_count,
        .ctx = ctx,
    };
    try instView(sema, user).forEachAuditWindow(&visitor, @TypeOf(visitor).onWindow);
}

/// Bytes of the `Air.Inst.Data` member the schema names for `inst`. The member's own size, not the
/// union's: the bytes past it belong to whatever occupied the slot before, and a leftover there can
/// decode as a live reference. Tag-only, so it answers for a slot whose `Data` union is still
/// unwritten (Sema reserves an unlabeled block that way) and the reference scans can bound their
/// window without reading the member.
pub fn dataMemberBytes(sema: *const Sema, inst: Air.Inst.Index) u32 {
    return switch (dataForm(sema, inst)) {
        inline else => |form| @intCast(@sizeOf(@FieldType(Air.Inst.Data, @tagName(form)))),
    };
}

pub fn fieldPtrOf(sema: *const Sema, inst: Air.Inst.Index) ?FieldPtr {
    const view = instView(sema, inst);
    const inst_tag = view.tag();
    return switch (inst_tag) {
        .struct_field_ptr => switch (view.payload()) {
            .ty_pl_struct_field => |field| .{
                .base = field.struct_operand,
                .field_idx = field.field_index,
                .ptr_ty = field.ty,
            },
            else => null,
        },
        .struct_field_ptr_index_0,
        .struct_field_ptr_index_1,
        .struct_field_ptr_index_2,
        .struct_field_ptr_index_3,
        => blk: {
            const field_idx: u32 = switch (inst_tag) {
                .struct_field_ptr_index_0 => 0,
                .struct_field_ptr_index_1 => 1,
                .struct_field_ptr_index_2 => 2,
                .struct_field_ptr_index_3 => 3,
                else => abortCompilation("field index tag expected, found {s}", .{@tagName(inst_tag)}),
            };
            const ty_op = switch (view.data()) {
                .ty_op => |ty_op| ty_op,
                else => break :blk null,
            };
            break :blk .{ .base = ty_op.operand, .field_idx = field_idx, .ptr_ty = ty_op.ty };
        },
        else => null,
    };
}

/// One word of a decoded payload window by position. Payload tables are read positionally at every
/// consumer, so this names the read without handing out a slice to hold across an append.
pub fn windowAt(comptime T: type, window: Window(T), pos: u32) T {
    if (pos >= window.len)
        abortCompilation("window position {d} outside {d} words at off={d}", .{ pos, window.len, window.off });
    return window.get()[pos];
}

/// Which case a zero-width switch takes, or why its case list cannot be folded.
///
/// A zero-width operand leaves the dispatch nothing to compare, and a type with one possible value
/// needs no comparison anyway: every item and range endpoint is coerced to the operand's type, so all
/// of them equal the operand and the first case carrying one is the case the switch takes. A plain
/// switch on a one-valued operand never reaches the pass (Sema resolves it itself); the loop switch
/// survives because it re-enters its own dispatch.
///
/// Two consumers read this answer and must not decide it separately: `Emitter.emitSwitch` lays one
/// branch to `case_idx` instead of a dispatch, and `SuspensionGraph` derives that one edge instead of
/// one edge per prong. A graph that keeps the other prongs describes control flow no drive performs,
/// and the emitted-body edge check (`EmittedBody.assertGraphEdges`) reports it under the modes whose
/// AIR elides the else body (`else_body_len == 0` when runtime safety is off).
///
/// `refuse_valueless` names the shape Sema rejects: a valueless operand (`noreturn`, an empty enum)
/// has no value to fold onto, so a case list that carries an item anyway means the front end changed.
/// The graph keeps its normal edges for this answer because the emitter refuses the shape before any
/// emitted body is checked.
const SwitchFold = union(enum) {
    none,
    case_idx: u32,
    refuse_valueless,
};

/// The fixed child-body shapes `childBodies` decodes. A switch is not one: its case count is
/// variable and it decodes through `payloadAs(.pl_op_switch)`.
const ChildShape = enum { block, loop, cond_br, try_body, try_ptr, inline_block, z_call };

/// One fixed container's child bodies. `malformed` names the tag whose window failed, so the
/// audit can downgrade to its own reason instead of aborting inside the view; `none` is the
/// non-container answer. Slots are the shape's roles: block/loop/try/try_ptr/inline use the
/// first, `cond_br` uses both (then, else).
const ChildBodies = union(enum) {
    none,
    decoded: struct {
        shape: ChildShape,
        bodies: [2]?IndexWindow,
    },
    malformed: Air.Inst.Tag,
};

/// One field pointer decoded: the base the field belongs to, the field index the instruction names,
/// and the pointer type it claims for the field. The first four source indices are tags of their own
/// (the base rides in the operand, the index is implied), while `struct_field_ptr` carries both in an
/// `Air.StructField` extra. Decoding the two shapes here is what keeps the spawn prologue check, the
/// field-pointer type read and the no-task-access audit from disagreeing about which word is which.
pub const FieldPtr = struct {
    base: Air.Inst.Ref,
    field_idx: u32,
    ptr_ty: Air.Inst.Ref,
};

/// Typed projection of the `Air.Inst.Data` member a tag activates. `InstSchema` owns the tag ->
/// member table; this union spells each member with its declared type, so a consumer that enters a
/// variant can read only that member's fields. `data` switches on the form, never on the tag:
/// adding a tag that reuses an existing form is a schema-row change, while adding a form stops the
/// build until its decode arm exists. The tag is the named `InstSchema.DataForm` rather than an
/// inferred `union(enum)` tag: the schema is a leaf and cannot import this file, yet its rows must
/// name the same key; sharing the enum keeps the table and the decoder on one tag identity.
const Data = union(InstSchema.DataForm) {
    no_op: @FieldType(Air.Inst.Data, "no_op"),
    un_op: @FieldType(Air.Inst.Data, "un_op"),
    bin_op: @FieldType(Air.Inst.Data, "bin_op"),
    ty: @FieldType(Air.Inst.Data, "ty"),
    arg: @FieldType(Air.Inst.Data, "arg"),
    ty_op: @FieldType(Air.Inst.Data, "ty_op"),
    ty_pl: @FieldType(Air.Inst.Data, "ty_pl"),
    br: @FieldType(Air.Inst.Data, "br"),
    repeat: @FieldType(Air.Inst.Data, "repeat"),
    pl_op: @FieldType(Air.Inst.Data, "pl_op"),
    dbg_stmt: @FieldType(Air.Inst.Data, "dbg_stmt"),
    atomic_load: @FieldType(Air.Inst.Data, "atomic_load"),
    prefetch: @FieldType(Air.Inst.Data, "prefetch"),
    reduce: @FieldType(Air.Inst.Data, "reduce"),
    vector_store_elem: @FieldType(Air.Inst.Data, "vector_store_elem"),
    ty_nav: @FieldType(Air.Inst.Data, "ty_nav"),
    inferred_alloc_comptime: @FieldType(Air.Inst.Data, "inferred_alloc_comptime"),
    inferred_alloc: @FieldType(Air.Inst.Data, "inferred_alloc"),
};

comptime {
    const data_fields = @typeInfo(Air.Inst.Data).@"union".fields;
    const view_fields = @typeInfo(Data).@"union".fields;
    if (data_fields.len != view_fields.len) {
        @compileError("Data does not cover every Air.Inst.Data member");
    }
    for (data_fields) |field| {
        if (!@hasField(Data, field.name)) {
            @compileError("Data is missing Air.Inst.Data member: " ++ field.name);
        }
        if (@FieldType(Data, field.name) != field.type) {
            @compileError("Data member type differs from Air.Inst.Data: " ++ field.name);
        }
    }
}

/// One typed window into `air_extra`: an offset and length, never a slice. Appends may move the
/// backing store, so a window re-derives its base on every `get()`; the `extra_len` tripwire makes a
/// read after a rollback fail loud, exactly as `BodyRef` does. The element type is restricted to a
/// `u32`-sized word so the view can reinterpret the shared table without a second encoding.
fn Window(comptime T: type) type {
    comptime {
        if (@sizeOf(T) != @sizeOf(u32) or @alignOf(T) > @alignOf(u32))
            @compileError("Window element must fit one aligned u32 word");
    }
    return struct {
        sema: *const Sema,
        off: u32, // handle state; read through extraOffset
        len: u32, // handle state; read through length
        extra_len: usize,

        /// The window's words, borrowed from the live `air_extra`: use the slice in the statement
        /// that asked for it, because an append reallocates the table under it.
        pub fn get(self: @This()) []const T {
            const items = self.sema.air_extra.items;
            const end: usize = @as(usize, self.off) + self.len;
            if (end > items.len or items.len < self.extra_len)
                abortCompilation("stale extra window (off={d} len={d} taken={d} live={d})", .{
                    self.off, self.len, self.extra_len, items.len,
                });
            return @ptrCast(items[self.off..][0..self.len]);
        }

        /// Number of `u32` words in this window.
        pub fn length(self: @This()) u32 {
            return self.len;
        }

        /// Offset of this window in `air_extra`, for audit locations and in-place
        /// write-back through the typed writer.
        pub fn extraOffset(self: @This()) u32 {
            return self.off;
        }
    };
}

const RefWindow = Window(Air.Inst.Ref);

const ShuffleOneMaskWindow = Window(Air.ShuffleOneMask);

const ShuffleTwoMaskWindow = Window(Air.ShuffleTwoMask);

/// One switch case's payload windows. `items` holds the comptime case items and `ranges` holds
/// `(lo, hi)` pairs; both are `non_operand_ref` tables (the switch never reports them as operand
/// uses), while `body` is an index window. Keeping them typed prevents a later audit from treating
/// the case table as a flat Ref list. `index` is the case's position in table order, which is the
/// key every body reader names an arm by (`BodyKey.case_idx`).
const SwitchCase = struct {
    index: u32,
    items: RefWindow,
    ranges: RefWindow,
    body: IndexWindow,
    /// The case's `z_label` id for a label payload; 0 for a body payload.
    label: u32,
};

/// A switch payload decoded from its header. `caseCursor` re-parses the case table from the live
/// `air_extra`; the whole payload was checked by `switchPayloadFits` or `zSwitchPayloadFits` when
/// this handle was made, and `assertLive` trips if a rollback shortened the table afterwards. This
/// is a handle, not a snapshot: do not bind slices from it across an append.
const Switch = struct {
    sema: *const Sema,
    inst: Air.Inst.Index,
    off: u32,
    cases_len: u32,
    else_body_len: u32,
    /// The `else` target for a label payload; 0 for a body payload.
    else_label: u32,
    extra_len: usize,
    kind: SwitchKind,

    /// One case's windows in table order. `next` re-reads the case header, so a shortened table
    /// fails loud, and the shared prefix is walked once instead of once per case.
    const CaseCursor = struct {
        cases: Switch,
        cursor: usize,
        index: u32,

        pub fn next(self: *@This()) ?SwitchCase {
            if (self.index >= self.cases.cases_len) return null;
            const case = self.cases.readCase(self.cursor);
            const windows = self.cases.caseWindows(case, self.index);
            self.cursor = Switch.nextCaseStart(case);
            self.index += 1;
            return windows;
        }
    };

    fn assertLive(self: Switch) void {
        const live = self.sema.air_extra.items.len;
        if (live < self.extra_len)
            abortCompilation("stale switch view (off={d} cases={d} taken={d} live={d})", .{
                self.off, self.cases_len, self.extra_len, live,
            });
    }

    fn headerWordCount(self: Switch) usize {
        return switch (self.kind) {
            .body => AirView.headerWordCount(Air.SwitchBr),
            .label => AirView.headerWordCount(Air.ZSwitchBr),
        };
    }

    fn hintsStart(self: Switch) usize {
        return @as(usize, self.off) + self.headerWordCount();
    }

    fn caseStart(self: Switch) usize {
        return self.hintsStart() + Air.SwitchBr.hintBagCount(self.cases_len);
    }

    fn rangesWordCount(ranges_len: u32) usize {
        if (ranges_len > std.math.maxInt(usize) / 2)
            abortCompilation("switch range count outside address space: {d}", .{ranges_len});
        return @as(usize, ranges_len) * 2;
    }

    fn readCase(self: Switch, cursor: usize) SwitchCaseRecord {
        return switch (self.kind) {
            .body => blk: {
                const case_words = AirView.headerWordCount(Air.SwitchBr.Case);
                AirView.assertExtraWindowFits(self.sema, self.inst, cursor, case_words);
                const case_extra = AirView.extraData(self.sema, Air.SwitchBr.Case, cursor);
                break :blk .{
                    .end = case_extra.end,
                    .items_len = case_extra.data.items_len,
                    .ranges_len = case_extra.data.ranges_len,
                    .body_len = case_extra.data.body_len,
                    .label = 0,
                };
            },
            .label => blk: {
                const case_words = AirView.headerWordCount(Air.ZSwitchBr.Case);
                AirView.assertExtraWindowFits(self.sema, self.inst, cursor, case_words);
                const case_extra = AirView.extraData(self.sema, Air.ZSwitchBr.Case, cursor);
                break :blk .{
                    .end = case_extra.end,
                    .items_len = case_extra.data.items_len,
                    .ranges_len = case_extra.data.ranges_len,
                    .body_len = 0,
                    .label = case_extra.data.label,
                };
            },
        };
    }

    /// The windows of one case whose header is in hand. The header was re-read from the live table,
    /// so a shortened table fails loud instead of handing out handles into another payload.
    fn caseWindows(self: Switch, case: SwitchCaseRecord, index: u32) SwitchCase {
        const items_start = case.end;
        const items = borrowWindow(Air.Inst.Ref, self.sema, self.inst, items_start, case.items_len);
        const ranges_start = items_start + @as(usize, case.items_len);
        const ranges_words = rangesWordCount(case.ranges_len);
        const ranges = borrowWindow(Air.Inst.Ref, self.sema, self.inst, ranges_start, ranges_words);
        const body_start = ranges_start + ranges_words;
        const body = AirView.borrowBody(self.sema, body_start, case.body_len);
        return .{ .index = index, .items = items, .ranges = ranges, .body = body, .label = case.label };
    }

    /// Start of the next case record, from the header the caller already read.
    fn nextCaseStart(case: SwitchCaseRecord) usize {
        return case.end + @as(usize, case.items_len) +
            rangesWordCount(case.ranges_len) + @as(usize, case.body_len);
    }

    /// The source prong's branch hint, in table order; `cases_len` is the else prong.
    pub fn hint(self: Switch, case_idx: u32) std.builtin.BranchHint {
        if (case_idx >= self.cases_len)
            abortCompilation("switch hint {d} outside {d} cases at off={d}", .{
                case_idx, self.cases_len, self.off,
            });
        return self.hintInner(case_idx);
    }

    pub fn elseHint(self: Switch) std.builtin.BranchHint {
        return self.hintInner(self.cases_len);
    }

    fn hintInner(self: Switch, idx: u32) std.builtin.BranchHint {
        self.assertLive();
        const bag_off = self.hintsStart() + idx / Air.SwitchBr.hints_per_bag;
        AirView.assertExtraWindowFits(self.sema, self.inst, bag_off, 1);
        const bag = self.sema.air_extra.items[bag_off];
        const shift: u5 = @intCast(Air.SwitchBr.hint_bits * (idx % Air.SwitchBr.hints_per_bag));
        const bits: u3 = @truncate(bag >> shift);
        return @enumFromInt(bits);
    }

    /// Number of case records in this payload, without exposing the header fields.
    pub fn casesLen(self: Switch) u32 {
        self.assertLive();
        return self.cases_len;
    }

    pub fn caseCursor(self: Switch) CaseCursor {
        self.assertLive();
        return .{ .cases = self, .cursor = self.caseStart(), .index = 0 };
    }

    pub fn elseBody(self: Switch) IndexWindow {
        self.assertLive();
        if (self.kind != .body)
            abortCompilation("switch else body requested from a label payload (off={d})", .{self.off});
        var cursor = self.caseStart();
        var case_idx: u32 = 0;
        while (case_idx < self.cases_len) : (case_idx += 1)
            cursor = nextCaseStart(self.readCase(cursor));
        return AirView.borrowBody(self.sema, cursor, self.else_body_len);
    }

    /// The `else` target of a label payload. A body payload has no label.
    pub fn elseLabel(self: Switch) u32 {
        self.assertLive();
        if (self.kind != .label)
            abortCompilation("switch else label requested from a body payload (off={d})", .{self.off});
        return self.else_label;
    }
};

const SwitchCaseRecord = struct {
    end: usize,
    items_len: u32,
    ranges_len: u32,
    body_len: u32,
    label: u32,
};

/// The merged payload view. A tag with a fixed extra record, a trailing Ref/mask window, a simple
/// body-index window or a switch case table gets a variant that names the references and the
/// windows together, so a consumer cannot read the header and forget the table. Tags without a
/// modeled shape keep `.data`. The tag is the named
/// `InstSchema.PayloadForm`, so `payloadAs` can demand one variant by the same key the schema rows
/// use, and the union is checked against that enum at compile time.
const Payload = union(InstSchema.PayloadForm) {
    data: Data,
    ty_pl_bin: struct {
        ty: Air.Inst.Ref,
        lhs: Air.Inst.Ref,
        rhs: Air.Inst.Ref,
    },
    pl_op_bin: struct {
        operand: Air.Inst.Ref,
        lhs: Air.Inst.Ref,
        rhs: Air.Inst.Ref,
    },
    ty_pl_vector_cmp: struct {
        ty: Air.Inst.Ref,
        lhs: Air.Inst.Ref,
        rhs: Air.Inst.Ref,
        op: u32,
    },
    ty_pl_struct_field: struct {
        ty: Air.Inst.Ref,
        struct_operand: Air.Inst.Ref,
        field_index: u32,
    },
    ty_pl_try_ptr: struct {
        ty: Air.Inst.Ref,
        ptr: Air.Inst.Ref,
        body: IndexWindow,
    },
    ty_pl_field_parent_ptr: struct {
        ty: Air.Inst.Ref,
        field_ptr: Air.Inst.Ref,
        field_index: u32,
    },
    ty_pl_cmpxchg: struct {
        ty: Air.Inst.Ref,
        ptr: Air.Inst.Ref,
        expected_value: Air.Inst.Ref,
        new_value: Air.Inst.Ref,
        flags: u32,
    },
    pl_op_atomic_rmw: struct {
        ptr: Air.Inst.Ref,
        operand: Air.Inst.Ref,
        flags: u32,
    },
    ty_pl_union_init: struct {
        ty: Air.Inst.Ref,
        field_index: u32,
        init: Air.Inst.Ref,
    },
    vector_store_elem_bin: struct {
        vector_ptr: Air.Inst.Ref,
        lhs: Air.Inst.Ref,
        rhs: Air.Inst.Ref,
    },
    pl_op_call_args: struct {
        operand: Air.Inst.Ref,
        args: RefWindow,
    },
    ty_pl_z_spawn: struct {
        ty: Air.Inst.Ref,
        allocator: Air.Inst.Ref,
        first_call: Air.Inst.Ref,
        allocation: Air.Inst.Ref,
        ctx_value: Air.Inst.Ref,
        init_fn: Air.Inst.Ref,
        init_args: RefWindow,
    },
    ty_pl_z_call: struct {
        ty: Air.Inst.Ref,
        args_len: u32,
        inner_call: Air.Inst.Index,
        cleanup: ?IndexWindow,
    },
    ty_pl_z_label: struct {
        id: u32,
    },
    pl_op_z_br: struct {
        operand: Air.Inst.Ref,
        id: u32,
    },
    ty_pl_aggregate: struct {
        ty: Air.Inst.Ref,
        elements: RefWindow,
    },
    ty_pl_asm: struct {
        ty: Air.Inst.Ref,
        source_len: u32,
        inputs_len: u32,
        outputs_len: u31,
        clobbers: @FieldType(Air.Asm, "clobbers"),
        flags: Air.Asm.Flags,
        refs: RefWindow,
    },
    ty_pl_shuffle_one: struct {
        ty: Air.Inst.Ref,
        operand: Air.Inst.Ref,
        mask: ShuffleOneMaskWindow,
    },
    ty_pl_shuffle_two: struct {
        ty: Air.Inst.Ref,
        a: Air.Inst.Ref,
        b: Air.Inst.Ref,
        mask: ShuffleTwoMaskWindow,
    },
    ty_pl_block: struct {
        ty: Air.Inst.Ref,
        body: IndexWindow,
    },
    ty_pl_dbg_inline_block: struct {
        ty: Air.Inst.Ref,
        func: @FieldType(Air.DbgInlineBlock, "func"),
        body: IndexWindow,
    },
    pl_op_cond_br: struct {
        operand: Air.Inst.Ref,
        then_body: IndexWindow,
        else_body: IndexWindow,
        branch_hints: @FieldType(Air.CondBr, "branch_hints"),
    },
    pl_op_z_cond_br: struct {
        operand: Air.Inst.Ref,
        then_label: u32,
        else_label: u32,
        branch_hints: @FieldType(Air.ZCondBr, "branch_hints"),
    },
    pl_op_try: struct {
        operand: Air.Inst.Ref,
        body: IndexWindow,
    },
    pl_op_switch: struct {
        operand: Air.Inst.Ref,
        cases: Switch,
    },
    pl_op_z_switch: struct {
        operand: Air.Inst.Ref,
        cases: Switch,
    },
};

/// The two tables a decoded payload word can come from: the active `Air.Inst.Data` member or the
/// shared `air_extra` table. A location always names its source, because a word index is only
/// meaningful against the table it was measured in. Not exported: `PayloadLocation` is the
/// contract, and a consumer reads the field through it without naming the enum, so a `pub` here
/// would only widen the module surface.
const PayloadSource = enum { data, extra };

/// Where one decoded payload reference sits. `offset` is a `u32` word index from the start of the
/// named source, not a byte offset: `air_extra` is a `[]u32`, and using one unit keeps the Data
/// member and the shared extra table comparable in the missed-ref failure records.
pub const PayloadLocation = struct {
    source: PayloadSource,
    offset: u32,

    /// The log token for the source (`data` or `extra`).
    pub fn sourceToken(self: PayloadLocation) []const u8 {
        return @tagName(self.source);
    }
};

const AuditWindowRole = enum { operand_ref, non_operand_ref, index, mask };

/// One schema-declared region the missed-ref audit may scan. Offsets and lengths are `u32` words
/// from the start of the named source, so the Data member and the shared extra table use one unit;
/// the source tag keeps a reader from treating an extra word index as a Data byte offset.
const AuditWindow = struct {
    source: PayloadSource,
    off: u32,
    len: u32,
    role: AuditWindowRole,
};

const AuditCollect = struct {
    gpa: std.mem.Allocator,
    windows: *std.ArrayListUnmanaged(AuditWindow),

    fn add(self: *AuditCollect, window: AuditWindow) !void {
        try self.windows.append(self.gpa, window);
    }
};

/// Prove a complete switch payload fits before the typed `Switch` reads it. The tag is checked
/// first: `pl_op` is the switch's own union member, and a foreign tag is a decode bug.
fn assertSwitchPayloadFits(sema: *const Sema, inst: Air.Inst.Index) void {
    const inst_tag = AirView.tagOf(sema, inst);
    if (!TagSets.isSwitchTag(inst_tag))
        abortCompilation("switch payload expected, found {s}: inst={d}", .{ @tagName(inst_tag), @intFromEnum(inst) });
    const payload_off = dataAs(sema, inst, .pl_op).payload;
    if (!switchPayloadFits(sema, payload_off))
        abortCompilation("switch payload outside extra: inst={d} tag={s} off={d} live={d}", .{
            @intFromEnum(inst), @tagName(inst_tag), payload_off, sema.air_extra.items.len,
        });
}

/// Prove a complete `z_switch_br` payload fits before the typed `Switch` reads it.
fn assertZSwitchPayloadFits(sema: *const Sema, inst: Air.Inst.Index) void {
    const inst_tag = AirView.tagOf(sema, inst);
    if (inst_tag != .z_switch_br)
        abortCompilation("z switch payload expected, found {s}: inst={d}", .{ @tagName(inst_tag), @intFromEnum(inst) });
    const payload_off = dataAs(sema, inst, .pl_op).payload;
    if (!zSwitchPayloadFits(sema, payload_off))
        abortCompilation("z switch payload outside extra: inst={d} off={d} live={d}", .{
            @intFromEnum(inst), payload_off, sema.air_extra.items.len,
        });
}

/// Forms whose extra windows hold operand references. Body/switch forms are excluded before the
/// typed decode: Sema reserves an unlabeled block's slot with `tag = .block` and `data = undefined`
/// before the block is filled, and `scanMissedRefs` walks every slot, so decoding those forms would
/// read an uninitialized `Data` union. Their extra windows are index/non-operand regions the audit
/// does not scan anyway.
fn hasExtraOperandRef(form: InstSchema.PayloadForm) bool {
    return switch (form) {
        .data,
        .ty_pl_z_call,
        .ty_pl_z_label,
        .pl_op_z_br,
        .pl_op_z_cond_br,
        .ty_pl_block,
        .ty_pl_dbg_inline_block,
        .pl_op_cond_br,
        .pl_op_try,
        .pl_op_switch,
        .pl_op_z_switch,
        => false,
        .ty_pl_bin,
        .pl_op_bin,
        .ty_pl_vector_cmp,
        .ty_pl_struct_field,
        .ty_pl_try_ptr,
        .ty_pl_field_parent_ptr,
        .ty_pl_cmpxchg,
        .pl_op_atomic_rmw,
        .ty_pl_union_init,
        .vector_store_elem_bin,
        .pl_op_call_args,
        .ty_pl_z_spawn,
        .ty_pl_aggregate,
        .ty_pl_asm,
        .ty_pl_shuffle_one,
        .ty_pl_shuffle_two,
        => true,
    };
}

fn ExtraRefVisitor(comptime Ctx: type, comptime visit: anytype) type {
    return struct {
        sema: *const Sema,
        live_count: u32,
        ctx: Ctx,

        fn onWindow(self: *@This(), audit_window: AuditWindow) !void {
            if (audit_window.source != .extra or audit_window.role != .operand_ref) return;
            var word_idx: u32 = 0;
            while (word_idx < audit_window.len) : (word_idx += 1) {
                const raw = self.sema.air_extra.items[@as(usize, audit_window.off) + word_idx];
                const candidate = @as(Air.Inst.Ref, @enumFromInt(raw));
                const target = candidate.toIndexAllowNone() orelse continue;
                if (@intFromEnum(target) >= self.live_count) continue;
                try visit(self.ctx, target, .{
                    .source = .extra,
                    .offset = audit_window.off + word_idx,
                });
            }
        }
    };
}

/// Prove a trailing window and return its offset handle. The `u32` conversion is checked before
/// the bounds check so a table longer than the AIR offset space cannot silently truncate the
/// window start; the handle's rollback tripwire is taken at this same moment.
fn borrowWindow(
    comptime T: type,
    sema: *const Sema,
    inst: Air.Inst.Index,
    off: usize,
    len: usize,
) Window(T) {
    if (off > std.math.maxInt(u32) or len > std.math.maxInt(u32))
        abortCompilation("extra window outside u32 range: inst={d} tag={s} off={d} len={d}", .{
            @intFromEnum(inst), AirView.tagNameOf(sema, inst), off, len,
        });
    AirView.assertExtraWindowFits(sema, inst, off, len);
    return .{
        .sema = sema,
        .off = @intCast(off),
        .len = @intCast(len),
        .extra_len = sema.air_extra.items.len,
    };
}

/// Read one `Ref` word from a window. The caller has already proven the window; this is the
/// single-word spelling so shuffle operands do not each spell the enum conversion.
fn extraRef(sema: *const Sema, inst: Air.Inst.Index, off: usize) Air.Inst.Ref {
    AirView.assertExtraWindowFits(sema, inst, off, 1);
    return @enumFromInt(sema.air_extra.items[off]);
}

fn headerWindow(off: u32, comptime Header: type) ?AuditWindow {
    if (comptime !headerHasRef(Header)) return null;
    return .{
        .source = .extra,
        .off = off,
        .len = @intCast(AirView.headerWordCount(Header)),
        .role = .operand_ref,
    };
}

fn headerHasRef(comptime Header: type) bool {
    for (@typeInfo(Header).@"struct".fields) |field| {
        if (field.type == Air.Inst.Ref) return true;
    }
    return false;
}

fn refWindow(window: anytype, comptime role: AuditWindowRole) AuditWindow {
    return .{ .source = .extra, .off = window.off, .len = window.len, .role = role };
}

fn indexWindow(window: IndexWindow) AuditWindow {
    return .{ .source = .extra, .off = window.extraOffset(), .len = window.length(), .role = .index };
}

fn maskWindow(window: anytype) AuditWindow {
    return .{ .source = .extra, .off = window.off, .len = window.len, .role = .mask };
}

test "data decodes the member the schema names" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    try sema.air_instructions.append(gpa, .{ .tag = .add, .data = .{ .bin_op = .{
        .lhs = @enumFromInt(3),
        .rhs = @enumFromInt(4),
    } } });
    switch (instView(&sema, @enumFromInt(0)).data()) {
        .bin_op => |bin| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(3)), bin.lhs);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(4)), bin.rhs);
        },
        else => return error.TestUnexpectedResult,
    }

    try sema.air_instructions.append(gpa, .{ .tag = .try_ptr, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(5),
        .payload = 9,
    } } });
    switch (instView(&sema, @enumFromInt(1)).data()) {
        .ty_pl => |ty_pl| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(5)), ty_pl.ty);
            try std.testing.expectEqual(@as(u32, 9), ty_pl.payload);
        },
        else => return error.TestUnexpectedResult,
    }

    try sema.air_instructions.append(gpa, .{ .tag = .switch_br, .data = .{ .pl_op = .{
        .operand = @enumFromInt(6),
        .payload = 11,
    } } });
    switch (instView(&sema, @enumFromInt(2)).data()) {
        .pl_op => |pl_op| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(6)), pl_op.operand);
            try std.testing.expectEqual(@as(u32, 11), pl_op.payload);
        },
        else => return error.TestUnexpectedResult,
    }

    try sema.air_instructions.append(gpa, .{ .tag = .trap, .data = .{ .no_op = {} } });
    switch (instView(&sema, @enumFromInt(3)).data()) {
        .no_op => {},
        else => return error.TestUnexpectedResult,
    }
}

test "dataAs returns the member the schema names" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    try sema.air_instructions.append(gpa, .{ .tag = .add, .data = .{ .bin_op = .{
        .lhs = @enumFromInt(3),
        .rhs = @enumFromInt(4),
    } } });
    const bin = dataAs(&sema, @enumFromInt(0), .bin_op);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(3)), bin.lhs);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(4)), bin.rhs);

    try sema.air_instructions.append(gpa, .{ .tag = .try_ptr, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(5),
        .payload = 9,
    } } });
    const ty_pl = dataAs(&sema, @enumFromInt(1), .ty_pl);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(5)), ty_pl.ty);
    try std.testing.expectEqual(@as(u32, 9), ty_pl.payload);
}

test "the data payload window is the member the schema names" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // The width comes from the schema row, so the scan reads the member and never the union: a
    // tag the table has not taught cannot widen its window, and a narrow member stays narrow.
    const expected = [_]struct { tag: Air.Inst.Tag, bytes: u32 }{
        .{ .tag = .repeat, .bytes = 4 },
        .{ .tag = .ret_addr, .bytes = 0 },
        .{ .tag = .sqrt, .bytes = 4 },
        .{ .tag = .br, .bytes = 8 },
        .{ .tag = .add, .bytes = 8 },
        // `InferredAlloc` is two bytes wide. A scan that rounded it up to one word would decode the
        // slot's leftover bytes, which can read as a live reference.
        .{ .tag = .inferred_alloc, .bytes = 2 },
    };
    for (expected, 0..) |row, idx| {
        try sema.air_instructions.append(gpa, .{ .tag = row.tag, .data = undefined });
        try std.testing.expectEqual(row.bytes, dataMemberBytes(&sema, @enumFromInt(idx)));
    }
}

test "audit windows cover data, fixed records and bodies" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // TryPtr { ptr=7, body_len=1 } followed by one body member.
    try sema.air_extra.appendSlice(gpa, &.{ 7, 1, 0 });
    try sema.air_instructions.append(gpa, .{ .tag = .try_ptr, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(5),
        .payload = 0,
    } } });

    var windows: std.ArrayListUnmanaged(AuditWindow) = .empty;
    defer windows.deinit(gpa);
    var collect: AuditCollect = .{ .gpa = gpa, .windows = &windows };
    try instView(&sema, @enumFromInt(0)).forEachAuditWindow(&collect, AuditCollect.add);

    try std.testing.expectEqualSlices(AuditWindow, &.{
        .{ .source = .data, .off = 0, .len = 2, .role = .operand_ref },
        .{ .source = .extra, .off = 0, .len = 2, .role = .operand_ref },
        .{ .source = .extra, .off = 2, .len = 1, .role = .index },
    }, windows.items);
}

test "audit windows cover trailing reference tables" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // Call { args_len=2 } followed by two argument refs.
    try sema.air_extra.appendSlice(gpa, &.{ 2, 10, 11 });
    try sema.air_instructions.append(gpa, .{ .tag = .call, .data = .{ .pl_op = .{
        .operand = @enumFromInt(12),
        .payload = 0,
    } } });

    var windows: std.ArrayListUnmanaged(AuditWindow) = .empty;
    defer windows.deinit(gpa);
    var collect: AuditCollect = .{ .gpa = gpa, .windows = &windows };
    try instView(&sema, @enumFromInt(0)).forEachAuditWindow(&collect, AuditCollect.add);

    try std.testing.expectEqualSlices(AuditWindow, &.{
        .{ .source = .data, .off = 0, .len = 2, .role = .operand_ref },
        .{ .source = .extra, .off = 1, .len = 2, .role = .operand_ref },
    }, windows.items);
}

test "audit windows cover switch prongs" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // Same layout as the switch payload test: two cases and an else body.
    try sema.air_extra.appendSlice(gpa, &.{
        2, 1, // SwitchBr {cases_len=2, else_body_len=1}
        0, // hint bag
        1, 1, 2, // case 0 header
        3, // item
        4, 5, // range
        6, 7, // body
        0, 0, 1, // case 1 header
        8, // body
        9, // else body
    });
    try sema.air_instructions.append(gpa, .{ .tag = .switch_br, .data = .{ .pl_op = .{
        .operand = @enumFromInt(10),
        .payload = 0,
    } } });

    var windows: std.ArrayListUnmanaged(AuditWindow) = .empty;
    defer windows.deinit(gpa);
    var collect: AuditCollect = .{ .gpa = gpa, .windows = &windows };
    try instView(&sema, @enumFromInt(0)).forEachAuditWindow(&collect, AuditCollect.add);

    try std.testing.expectEqualSlices(AuditWindow, &.{
        .{ .source = .data, .off = 0, .len = 2, .role = .operand_ref },
        .{ .source = .extra, .off = 6, .len = 1, .role = .non_operand_ref },
        .{ .source = .extra, .off = 7, .len = 2, .role = .non_operand_ref },
        .{ .source = .extra, .off = 9, .len = 2, .role = .index },
        .{ .source = .extra, .off = 14, .len = 0, .role = .non_operand_ref },
        .{ .source = .extra, .off = 14, .len = 0, .role = .non_operand_ref },
        .{ .source = .extra, .off = 14, .len = 1, .role = .index },
        .{ .source = .extra, .off = 15, .len = 1, .role = .index },
    }, windows.items);
}

test "payload decodes fixed extra records" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // try_ptr: ty_pl {ty, payload=0} + TryPtr {ptr, body_len}.
    try sema.air_extra.appendSlice(gpa, &.{ 7, 0 });
    try sema.air_instructions.append(gpa, .{ .tag = .try_ptr, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(5),
        .payload = 0,
    } } });
    switch (instView(&sema, @enumFromInt(0)).payload()) {
        .ty_pl_try_ptr => |try_ptr| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(5)), try_ptr.ty);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(7)), try_ptr.ptr);
            try std.testing.expectEqual(@as(u32, 0), try_ptr.body.length());
        },
        else => return error.TestUnexpectedResult,
    }

    // struct_field_ptr/struct_field_val: ty_pl {ty, payload=2} + StructField.
    try sema.air_extra.appendSlice(gpa, &.{ 8, 3 });
    try sema.air_instructions.append(gpa, .{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(9),
        .payload = 2,
    } } });
    try sema.air_instructions.append(gpa, .{ .tag = .struct_field_val, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(9),
        .payload = 2,
    } } });
    const field_ptr = fieldPtrOf(&sema, @enumFromInt(1)) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(8)), field_ptr.base);
    try std.testing.expectEqual(@as(u32, 3), field_ptr.field_idx);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(9)), field_ptr.ptr_ty);
    try std.testing.expect(fieldPtrOf(&sema, @enumFromInt(2)) == null);

    // select: pl_op {operand, payload=4} + Bin {lhs, rhs}.
    try sema.air_extra.appendSlice(gpa, &.{ 11, 12 });
    try sema.air_instructions.append(gpa, .{ .tag = .select, .data = .{ .pl_op = .{
        .operand = @enumFromInt(10),
        .payload = 4,
    } } });
    switch (instView(&sema, @enumFromInt(3)).payload()) {
        .pl_op_bin => |bin| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(10)), bin.operand);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(11)), bin.lhs);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(12)), bin.rhs);
        },
        else => return error.TestUnexpectedResult,
    }

    // atomic_rmw: pl_op {ptr, payload=6} + AtomicRmw {operand, flags}.
    try sema.air_extra.appendSlice(gpa, &.{ 13, 0 });
    try sema.air_instructions.append(gpa, .{ .tag = .atomic_rmw, .data = .{ .pl_op = .{
        .operand = @enumFromInt(14),
        .payload = 6,
    } } });
    switch (instView(&sema, @enumFromInt(4)).payload()) {
        .pl_op_atomic_rmw => |atomic_rmw| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(14)), atomic_rmw.ptr);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(13)), atomic_rmw.operand);
            try std.testing.expectEqual(@as(u32, 0), atomic_rmw.flags);
        },
        else => return error.TestUnexpectedResult,
    }

    // vector_store_elem: member {vector_ptr, payload=8} + Bin {lhs, rhs}.
    try sema.air_extra.appendSlice(gpa, &.{ 15, 16 });
    try sema.air_instructions.append(gpa, .{ .tag = .vector_store_elem, .data = .{
        .vector_store_elem = .{ .vector_ptr = @enumFromInt(17), .payload = 8 },
    } });
    switch (instView(&sema, @enumFromInt(5)).payload()) {
        .vector_store_elem_bin => |bin| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(17)), bin.vector_ptr);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(15)), bin.lhs);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(16)), bin.rhs);
        },
        else => return error.TestUnexpectedResult,
    }

    // union_init: ty_pl {ty, payload=10} + UnionInit {field_index, init}.
    try sema.air_extra.appendSlice(gpa, &.{ 2, 18 });
    try sema.air_instructions.append(gpa, .{ .tag = .union_init, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(19),
        .payload = 10,
    } } });
    switch (instView(&sema, @enumFromInt(6)).payload()) {
        .ty_pl_union_init => |union_init| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(19)), union_init.ty);
            try std.testing.expectEqual(@as(u32, 2), union_init.field_index);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(18)), union_init.init);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "payload decodes trailing Ref windows" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // call: pl_op {callee, payload=0} + Call {args_len=2} + [arg, arg].
    try sema.air_extra.appendSlice(gpa, &.{ 2, 7, 8 });
    try sema.air_instructions.append(gpa, .{ .tag = .call, .data = .{ .pl_op = .{
        .operand = @enumFromInt(6),
        .payload = 0,
    } } });
    switch (instView(&sema, @enumFromInt(0)).payload()) {
        .pl_op_call_args => |call| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(6)), call.operand);
            try std.testing.expectEqual(@as(u32, 2), call.args.len);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(7)), call.args.get()[0]);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(8)), call.args.get()[1]);
        },
        else => return error.TestUnexpectedResult,
    }

    // z_spawn: ty_pl {ty, payload=3} + ZSpawn{5 Refs, init_args_len=2} + [arg, arg].
    try sema.air_extra.appendSlice(gpa, &.{ 9, 10, 11, 12, 13, 2, 14, 15 });
    try sema.air_instructions.append(gpa, .{ .tag = .z_spawn, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(16),
        .payload = 3,
    } } });
    switch (instView(&sema, @enumFromInt(1)).payload()) {
        .ty_pl_z_spawn => |spawn| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(16)), spawn.ty);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(9)), spawn.allocator);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(13)), spawn.init_fn);
            try std.testing.expectEqual(@as(u32, 2), spawn.init_args.len);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(14)), spawn.init_args.get()[0]);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(15)), spawn.init_args.get()[1]);
        },
        else => return error.TestUnexpectedResult,
    }

    // assembly: ty_pl {ty, payload=11} + Asm{source_len, inputs_len, clobbers, flags} + refs.
    const asm_flags = @as(u32, @bitCast(Air.Asm.Flags{ .outputs_len = 2, .is_volatile = true }));
    try sema.air_extra.appendSlice(gpa, &.{ 4, 2, 17, asm_flags, 18, 19, 20, 21 });
    try sema.air_instructions.append(gpa, .{ .tag = .assembly, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(22),
        .payload = 11,
    } } });
    switch (instView(&sema, @enumFromInt(2)).payload()) {
        .ty_pl_asm => |assembly| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(22)), assembly.ty);
            try std.testing.expectEqual(@as(u32, 2), assembly.inputs_len);
            try std.testing.expectEqual(@as(u31, 2), assembly.outputs_len);
            try std.testing.expectEqual(@as(u32, 4), assembly.source_len);
            try std.testing.expectEqual(@as(u32, 4), assembly.refs.len);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(21)), assembly.refs.get()[3]);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "payload decodes body index windows" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // block: ty_pl {ty, payload=0} + Block {body_len=2} + [inst, inst].
    try sema.air_extra.appendSlice(gpa, &.{ 2, 1, 2 });
    try sema.air_instructions.append(gpa, .{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(3),
        .payload = 0,
    } } });
    switch (instView(&sema, @enumFromInt(0)).payload()) {
        .ty_pl_block => |block| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(3)), block.ty);
            try std.testing.expectEqual(@as(u32, 2), block.body.length());
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(1)), block.body.get()[0]);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(2)), block.body.get()[1]);
        },
        else => return error.TestUnexpectedResult,
    }

    // dbg_inline_block: ty_pl {ty, payload=3} + DbgInlineBlock {func, body_len=1} + [inst].
    try sema.air_extra.appendSlice(gpa, &.{ 4, 1, 5 });
    try sema.air_instructions.append(gpa, .{ .tag = .dbg_inline_block, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(6),
        .payload = 3,
    } } });
    switch (instView(&sema, @enumFromInt(1)).payload()) {
        .ty_pl_dbg_inline_block => |inline_block| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(6)), inline_block.ty);
            try std.testing.expectEqual(@as(u32, 4), @intFromEnum(inline_block.func));
            try std.testing.expectEqual(@as(u32, 1), inline_block.body.length());
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(5)), inline_block.body.get()[0]);
        },
        else => return error.TestUnexpectedResult,
    }

    // cond_br: pl_op {operand, payload=6} + CondBr {then=2, else=1, hints} + [2, 1] + [inst].
    try sema.air_extra.appendSlice(gpa, &.{ 2, 1, 0, 7, 8, 9 });
    try sema.air_instructions.append(gpa, .{ .tag = .cond_br, .data = .{ .pl_op = .{
        .operand = @enumFromInt(10),
        .payload = 6,
    } } });
    switch (instView(&sema, @enumFromInt(2)).payload()) {
        .pl_op_cond_br => |cond| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(10)), cond.operand);
            try std.testing.expectEqual(@as(u32, 2), cond.then_body.length());
            try std.testing.expectEqual(@as(u32, 1), cond.else_body.length());
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(7)), cond.then_body.get()[0]);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(8)), cond.then_body.get()[1]);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(9)), cond.else_body.get()[0]);
        },
        else => return error.TestUnexpectedResult,
    }

    // try: pl_op {operand, payload=12} + Try {body_len=2} + [inst, inst].
    try sema.air_extra.appendSlice(gpa, &.{ 2, 11, 12 });
    try sema.air_instructions.append(gpa, .{ .tag = .@"try", .data = .{ .pl_op = .{
        .operand = @enumFromInt(13),
        .payload = 12,
    } } });
    switch (instView(&sema, @enumFromInt(3)).payload()) {
        .pl_op_try => |try_inst| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(13)), try_inst.operand);
            try std.testing.expectEqual(@as(u32, 2), try_inst.body.length());
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(11)), try_inst.body.get()[0]);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(12)), try_inst.body.get()[1]);
        },
        else => return error.TestUnexpectedResult,
    }

    // try_ptr: ty_pl {ty, payload=15} + TryPtr {ptr, body_len=2} + [inst, inst].
    try sema.air_extra.appendSlice(gpa, &.{ 14, 2, 15, 16 });
    try sema.air_instructions.append(gpa, .{ .tag = .try_ptr, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(17),
        .payload = 15,
    } } });
    switch (instView(&sema, @enumFromInt(4)).payload()) {
        .ty_pl_try_ptr => |try_ptr| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(17)), try_ptr.ty);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(14)), try_ptr.ptr);
            try std.testing.expectEqual(@as(u32, 2), try_ptr.body.length());
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(15)), try_ptr.body.get()[0]);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(16)), try_ptr.body.get()[1]);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "the z call payload carries the call index and an optional cleanup body" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // z_call: ty_pl {ty, payload=0} + ZCall {args_len, inner_call, cleanup_off, cleanup_len}.
    // An empty range is the site with no live defer (plain or errdefer), and the recorded offset
    // is then
    // meaningless: the decode must answer null rather than hand out a body handle.
    try sema.air_extra.appendSlice(gpa, &.{ 2, 9, 0, 0 });
    try sema.air_instructions.append(gpa, .{ .tag = .z_call, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(4),
        .payload = 0,
    } } });
    switch (instView(&sema, @enumFromInt(0)).payload()) {
        .ty_pl_z_call => |z_call| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(4)), z_call.ty);
            try std.testing.expectEqual(@as(u32, 2), z_call.args_len);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(9)), z_call.inner_call);
            try std.testing.expect(z_call.cleanup == null);
        },
        else => return error.TestUnexpectedResult,
    }

    // The same header with a recorded range: the cleanup is an index window into the members the
    // range names, read through the handle so a later growth cannot dangle it.
    try sema.air_extra.appendSlice(gpa, &.{ 1, 3, 8, 1, 11 });
    try sema.air_instructions.append(gpa, .{ .tag = .z_call, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(4),
        .payload = 4,
    } } });
    const cleanup = payloadAs(&sema, @enumFromInt(1), .ty_pl_z_call).cleanup orelse
        return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 1), cleanup.len);
    try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(11)), cleanup.get()[0]);
}

test "the child body walk decodes or downgrades the z call cleanup" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    try sema.air_extra.appendSlice(gpa, &.{ 2, 9, 0, 0 });
    try sema.air_instructions.append(gpa, .{ .tag = .z_call, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(4),
        .payload = 0,
    } } });
    // An empty range means the site hosts no cleanup body: the walk registers nothing.
    try std.testing.expectEqual(ChildBodies.none, childBodies(&sema, @enumFromInt(0)));

    try sema.air_extra.appendSlice(gpa, &.{ 1, 3, 8, 1, 11 });
    try sema.air_instructions.append(gpa, .{ .tag = .z_call, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(4),
        .payload = 4,
    } } });
    switch (childBodies(&sema, @enumFromInt(1))) {
        .decoded => |decoded| {
            try std.testing.expectEqual(ChildShape.z_call, decoded.shape);
            const cleanup = decoded.bodies[0] orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(@as(u32, 1), cleanup.len);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(11)), cleanup.get()[0]);
        },
        else => return error.TestUnexpectedResult,
    }

    // A range past the live table is Sema's payload error, not an instruction the view may ICE
    // on; the caller turns it into its own audit reason.
    try sema.air_extra.appendSlice(gpa, &.{ 1, 3, 99, 2 });
    try sema.air_instructions.append(gpa, .{ .tag = .z_call, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(4),
        .payload = 9,
    } } });
    switch (childBodies(&sema, @enumFromInt(2))) {
        .malformed => |bad_tag| try std.testing.expectEqual(Air.Inst.Tag.z_call, bad_tag),
        else => return error.TestUnexpectedResult,
    }

    try sema.air_instructions.append(gpa, .{ .tag = .z_call, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(4),
        .payload = 999,
    } } });
    switch (childBodies(&sema, @enumFromInt(3))) {
        .malformed => |bad_tag| try std.testing.expectEqual(Air.Inst.Tag.z_call, bad_tag),
        else => return error.TestUnexpectedResult,
    }
}

test "payload decodes switch cases and the else body" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // cases_len=2, else_body_len=1, one hint bag, two cases, then the else body.
    try sema.air_extra.appendSlice(gpa, &.{
        2, 1, // SwitchBr
        81, // hint bag: case 0 likely (1), case 1 unlikely (2), else likely (1)
        1, 1, 2, // case 0: one item, one range, two body members
        3, // item
        4, 5, // range
        6, 7, // body
        0, 0, 1, // case 1: no items/ranges, one body member
        8, // body
        9, // else body
    });
    try sema.air_instructions.append(gpa, .{ .tag = .switch_br, .data = .{ .pl_op = .{
        .operand = @enumFromInt(10),
        .payload = 0,
    } } });
    switch (instView(&sema, @enumFromInt(0)).payload()) {
        .pl_op_switch => |switch_inst| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(10)), switch_inst.operand);
            try std.testing.expectEqual(@as(u32, 2), switch_inst.cases.cases_len);
            try std.testing.expectEqual(std.builtin.BranchHint.likely, switch_inst.cases.hint(0));
            try std.testing.expectEqual(std.builtin.BranchHint.unlikely, switch_inst.cases.hint(1));
            try std.testing.expectEqual(std.builtin.BranchHint.likely, switch_inst.cases.elseHint());
            // The two payload kinds share this view, so the kind word is the only thing that makes
            // the unused half of each case meaningful: a body payload is `.body` and its cases
            // carry no label. A decoder that reports the wrong kind turns every `elseLabel()` call
            // into an abort instead of a decode, which is why the mapping is pinned here.
            try std.testing.expectEqual(SwitchKind.body, switch_inst.cases.kind);

            var cases = switch_inst.cases.caseCursor();
            const first = cases.next() orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(@as(u32, 1), first.items.len);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(3)), first.items.get()[0]);
            try std.testing.expectEqual(@as(u32, 2), first.ranges.len);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(4)), first.ranges.get()[0]);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(5)), first.ranges.get()[1]);
            try std.testing.expectEqual(@as(u32, 2), first.body.length());
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(6)), first.body.get()[0]);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(7)), first.body.get()[1]);
            try std.testing.expectEqual(@as(u32, 0), first.label);

            const second = cases.next() orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(@as(u32, 0), second.items.len);
            try std.testing.expectEqual(@as(u32, 0), second.ranges.len);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(8)), second.body.get()[0]);
            try std.testing.expectEqual(@as(u32, 0), second.label);
            try std.testing.expect(cases.next() == null);

            const else_body = switch_inst.cases.elseBody();
            try std.testing.expectEqual(@as(u32, 1), else_body.length());
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(9)), else_body.get()[0]);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "switch payload validation covers the header, hint bags, cases, and else body" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_extra.deinit(gpa);
    // cases_len=2, else_body_len=1, one hint bag, then two case records and the else body.
    try sema.air_extra.appendSlice(gpa, &.{
        2, 1, // SwitchBr
        0, // hint bag for cases_len=2
        1, 1, 2, 0, 0, 0, 0, 0, // case 0: items_len=1, ranges_len=1, body_len=2
        0, 0, 1, 0, // case 1: items_len=0, ranges_len=0, body_len=1
        0, // else body
    });
    try std.testing.expect(switchPayloadFits(&sema, 0));

    // Every proper prefix cuts a window the payload declares, so none may pass.
    var cut: usize = 0;
    while (cut < sema.air_extra.items.len) : (cut += 1) {
        var shorter: Sema = undefined;
        shorter.air_instructions = sema.air_instructions;
        shorter.air_extra = .{ .items = sema.air_extra.items[0..cut] };
        try std.testing.expect(!switchPayloadFits(&shorter, 0));
    }

    var header_only: std.ArrayListUnmanaged(u32) = .empty;
    defer header_only.deinit(gpa);
    try header_only.appendSlice(gpa, &.{ std.math.maxInt(u32), 0 });
    var huge: Sema = undefined;
    huge.air_instructions = sema.air_instructions;
    huge.air_extra = header_only;
    try std.testing.expect(!switchPayloadFits(&huge, 0));
}

test "payload decodes z switch cases and labels" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // cases_len=2, else_label=9, one hint bag: likely, unlikely, cold. Case 0 carries one item
    // and one range with label 4; case 1 carries one range with label 8.
    try sema.air_extra.appendSlice(gpa, &.{
        2, 9, // ZSwitchBr
        209, // hints: case 0 likely (1), case 1 unlikely (2), else cold (3)
        1, 1, 4, // case 0: one item, one range, label 4
        7, // item
        5, 6, // range
        0, 1, 8, // case 1: no items, one range, label 8
        10, 11, // range
    });
    try sema.air_instructions.append(gpa, .{ .tag = .z_switch_br, .data = .{ .pl_op = .{
        .operand = @enumFromInt(12),
        .payload = 0,
    } } });
    try std.testing.expect(zSwitchPayloadFits(&sema, 0));

    const z_switch = payloadAs(&sema, @enumFromInt(0), .pl_op_z_switch);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(12)), z_switch.operand);
    try std.testing.expectEqual(@as(u32, 2), z_switch.cases.casesLen());
    try std.testing.expectEqual(std.builtin.BranchHint.likely, z_switch.cases.hint(0));
    try std.testing.expectEqual(std.builtin.BranchHint.unlikely, z_switch.cases.hint(1));
    try std.testing.expectEqual(std.builtin.BranchHint.cold, z_switch.cases.elseHint());
    try std.testing.expectEqual(@as(u32, 9), z_switch.cases.elseLabel());
    // The body payload's mirror: this kind is `.label`, and its cases carry no body.
    try std.testing.expectEqual(SwitchKind.label, z_switch.cases.kind);

    var cases = z_switch.cases.caseCursor();
    const first = cases.next() orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 1), first.items.len);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(7)), first.items.get()[0]);
    try std.testing.expectEqual(@as(u32, 2), first.ranges.len);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(5)), first.ranges.get()[0]);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(6)), first.ranges.get()[1]);
    try std.testing.expectEqual(@as(u32, 0), first.body.length());
    try std.testing.expectEqual(@as(u32, 4), first.label);

    const second = cases.next() orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 0), second.items.len);
    try std.testing.expectEqual(@as(u32, 2), second.ranges.len);
    try std.testing.expectEqual(@as(u32, 8), second.label);
    try std.testing.expect(cases.next() == null);

    // Every proper prefix cuts a declared window, so none may pass.
    var cut: usize = 0;
    while (cut < sema.air_extra.items.len) : (cut += 1) {
        var shorter: Sema = undefined;
        shorter.air_instructions = sema.air_instructions;
        shorter.air_extra = .{ .items = sema.air_extra.items[0..cut] };
        try std.testing.expect(!zSwitchPayloadFits(&shorter, 0));
    }
}

test "payload decodes z label and jump records" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    try sema.air_extra.append(gpa, 7);
    try sema.air_instructions.append(gpa, .{ .tag = .z_label, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(0),
        .payload = 0,
    } } });
    try std.testing.expectEqual(@as(u32, 7), payloadAs(&sema, @enumFromInt(0), .ty_pl_z_label).id);

    try sema.air_extra.append(gpa, 9);
    try sema.air_instructions.append(gpa, .{ .tag = .z_br, .data = .{ .pl_op = .{
        .operand = .void_value,
        .payload = 1,
    } } });
    const decoded_jump = payloadAs(&sema, @enumFromInt(1), .pl_op_z_br);
    try std.testing.expectEqual(@as(u32, 9), decoded_jump.id);
    try std.testing.expectEqual(Air.Inst.Ref.void_value, decoded_jump.operand);

    const hints: Air.ZCondBr.BranchHints = .{
        .then_prong = .likely,
        .else_prong = .unlikely,
        .then_cov = .poi,
        .else_cov = .none,
    };
    try sema.air_extra.appendSlice(gpa, &.{ 3, 4, @as(u32, @bitCast(hints)) });
    try sema.air_instructions.append(gpa, .{ .tag = .z_cond_br, .data = .{ .pl_op = .{
        .operand = @enumFromInt(5),
        .payload = 2,
    } } });
    const cond = payloadAs(&sema, @enumFromInt(2), .pl_op_z_cond_br);
    try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(5)), cond.operand);
    try std.testing.expectEqual(@as(u32, 3), cond.then_label);
    try std.testing.expectEqual(@as(u32, 4), cond.else_label);
    try std.testing.expectEqual(hints.then_prong, cond.branch_hints.then_prong);
    try std.testing.expectEqual(hints.else_prong, cond.branch_hints.else_prong);
    try std.testing.expectEqual(hints.then_cov, cond.branch_hints.then_cov);
    try std.testing.expectEqual(hints.else_cov, cond.branch_hints.else_cov);
}
