//! AIR view and body reader in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstSchema = @import("./InstSchema.zig");
const TypeFacts = @import("./TypeFacts.zig");
const abortCompilation = FailureChannel.abortCompilation;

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

pub fn fieldPtrOf(sema: *const Sema, inst: Air.Inst.Index) ?FieldPtr {
    const view = instView(sema, inst);
    const tag = view.tag();
    return switch (tag) {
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
            const field_idx: u32 = switch (tag) {
                .struct_field_ptr_index_0 => 0,
                .struct_field_ptr_index_1 => 1,
                .struct_field_ptr_index_2 => 2,
                .struct_field_ptr_index_3 => 3,
                else => abortCompilation("field index tag expected, found {s}", .{@tagName(tag)}),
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

/// Read-only AIR view over the live Sema tables. Views rebuild on every call: appends may
/// reallocate, never hold one across appends.
pub fn of(sema: *const Sema) Air {
    return .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
}

/// Live-fetch one instruction tag (single bounds point for the per-inst read).
pub fn tagOf(sema: *const Sema, inst: Air.Inst.Index) Air.Inst.Tag {
    return sema.air_instructions.items(.tag)[@intFromEnum(inst)];
}

/// Live-fetch one instruction data payload (see tagOf).
pub fn dataOf(sema: *const Sema, inst: Air.Inst.Index) Air.Inst.Data {
    return sema.air_instructions.items(.data)[@intFromEnum(inst)];
}

/// Typed projection of the `Air.Inst.Data` member a tag activates. `InstSchema` owns the tag ->
/// member table; this union spells each member with its declared type, so a consumer that enters a
/// variant can read only that member's fields. `dataViewOf` switches on the form, never on the tag:
/// adding a tag that reuses an existing form is a schema-row change, while adding a form stops the
/// build until its decode arm exists.
const DataView = union(InstSchema.DataForm) {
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
    const view_fields = @typeInfo(DataView).@"union".fields;
    if (data_fields.len != view_fields.len) {
        @compileError("DataView does not cover every Air.Inst.Data member");
    }
    for (data_fields) |field| {
        if (!@hasField(DataView, field.name)) {
            @compileError("DataView is missing Air.Inst.Data member: " ++ field.name);
        }
        if (@FieldType(DataView, field.name) != field.type) {
            @compileError("DataView member type differs from Air.Inst.Data: " ++ field.name);
        }
    }
}

/// Decode one instruction's data union through the schema. The switch is exhaustive over
/// `DataForm`: a new form fails the build here, and a new tag that reuses a form needs only its
/// schema row.
fn dataViewOf(tag: Air.Inst.Tag, data: Air.Inst.Data) DataView {
    return switch (InstSchema.dataForm(tag)) {
        .no_op => .{ .no_op = data.no_op },
        .un_op => .{ .un_op = data.un_op },
        .bin_op => .{ .bin_op = data.bin_op },
        .ty => .{ .ty = data.ty },
        .arg => .{ .arg = data.arg },
        .ty_op => .{ .ty_op = data.ty_op },
        .ty_pl => .{ .ty_pl = data.ty_pl },
        .br => .{ .br = data.br },
        .repeat => .{ .repeat = data.repeat },
        .pl_op => .{ .pl_op = data.pl_op },
        .dbg_stmt => .{ .dbg_stmt = data.dbg_stmt },
        .atomic_load => .{ .atomic_load = data.atomic_load },
        .prefetch => .{ .prefetch = data.prefetch },
        .reduce => .{ .reduce = data.reduce },
        .vector_store_elem => .{ .vector_store_elem = data.vector_store_elem },
        .ty_nav => .{ .ty_nav = data.ty_nav },
        .inferred_alloc_comptime => .{ .inferred_alloc_comptime = data.inferred_alloc_comptime },
        .inferred_alloc => .{ .inferred_alloc = data.inferred_alloc },
    };
}

/// One instruction's read-only view. Every field is re-read from the live tables, so a view is a
/// pair of small values rather than a borrowed slice: appends between two reads cannot make it
/// dangle. Write paths stay with `Operands`' transient field pointers; this type never hands out an
/// address.
const InstView = struct {
    sema: *const Sema,
    inst: Air.Inst.Index,

    fn tag(self: InstView) Air.Inst.Tag {
        return tagOf(self.sema, self.inst);
    }

    fn rawData(self: InstView) Air.Inst.Data {
        return dataOf(self.sema, self.inst);
    }

    fn data(self: InstView) DataView {
        return dataViewOf(self.tag(), self.rawData());
    }

    /// The merged read-only payload: the `Data` member alone for tags without a modeled extra
    /// record, or the `Data` fields plus the fixed record/trailing window's references. Body
    /// windows stay with their existing readers (`childrenOf`, `CallSite`, ...) until the body
    /// table lands. `payload()` switches on the schema's payload form, so a new form stops the
    /// build here.
    fn payload(self: InstView) Payload {
        return switch (InstSchema.payloadForm(self.tag())) {
            .data => .{ .data = self.data() },
            .ty_pl_bin => blk: {
                const ty_pl = self.tyPl();
                const bin = headerOf(self.sema, Air.Bin, self.inst, ty_pl.payload).data;
                break :blk .{ .ty_pl_bin = .{ .ty = ty_pl.ty, .lhs = bin.lhs, .rhs = bin.rhs } };
            },
            .pl_op_bin => blk: {
                const pl_op = self.plOp();
                const bin = headerOf(self.sema, Air.Bin, self.inst, pl_op.payload).data;
                break :blk .{ .pl_op_bin = .{ .operand = pl_op.operand, .lhs = bin.lhs, .rhs = bin.rhs } };
            },
            .ty_pl_vector_cmp => blk: {
                const ty_pl = self.tyPl();
                const vector_cmp = headerOf(self.sema, Air.VectorCmp, self.inst, ty_pl.payload).data;
                break :blk .{ .ty_pl_vector_cmp = .{
                    .ty = ty_pl.ty,
                    .lhs = vector_cmp.lhs,
                    .rhs = vector_cmp.rhs,
                    .op = vector_cmp.op,
                } };
            },
            .ty_pl_struct_field => blk: {
                const ty_pl = self.tyPl();
                const field = headerOf(self.sema, Air.StructField, self.inst, ty_pl.payload).data;
                break :blk .{ .ty_pl_struct_field = .{
                    .ty = ty_pl.ty,
                    .struct_operand = field.struct_operand,
                    .field_index = field.field_index,
                } };
            },
            .ty_pl_try_ptr => blk: {
                const ty_pl = self.tyPl();
                const try_ptr = headerOf(self.sema, Air.TryPtr, self.inst, ty_pl.payload);
                assertExtraWindowFits(self.sema, self.inst, try_ptr.end, try_ptr.data.body_len);
                const body = borrowBody(self.sema, try_ptr.end, try_ptr.data.body_len);
                break :blk .{ .ty_pl_try_ptr = .{
                    .ty = ty_pl.ty,
                    .ptr = try_ptr.data.ptr,
                    .body = body,
                } };
            },
            .ty_pl_field_parent_ptr => blk: {
                const ty_pl = self.tyPl();
                const field = headerOf(self.sema, Air.FieldParentPtr, self.inst, ty_pl.payload).data;
                break :blk .{ .ty_pl_field_parent_ptr = .{
                    .ty = ty_pl.ty,
                    .field_ptr = field.field_ptr,
                    .field_index = field.field_index,
                } };
            },
            .ty_pl_cmpxchg => blk: {
                const ty_pl = self.tyPl();
                const cmpxchg = headerOf(self.sema, Air.Cmpxchg, self.inst, ty_pl.payload).data;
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
                const atomic_rmw = headerOf(self.sema, Air.AtomicRmw, self.inst, pl_op.payload).data;
                break :blk .{ .pl_op_atomic_rmw = .{
                    .ptr = pl_op.operand,
                    .operand = atomic_rmw.operand,
                    .flags = atomic_rmw.flags,
                } };
            },
            .ty_pl_union_init => blk: {
                const ty_pl = self.tyPl();
                const union_init = headerOf(self.sema, Air.UnionInit, self.inst, ty_pl.payload).data;
                break :blk .{ .ty_pl_union_init = .{
                    .ty = ty_pl.ty,
                    .field_index = union_init.field_index,
                    .init = union_init.init,
                } };
            },
            .vector_store_elem_bin => blk: {
                const member = self.vectorStoreElem();
                const bin = headerOf(self.sema, Air.Bin, self.inst, member.payload).data;
                break :blk .{ .vector_store_elem_bin = .{
                    .vector_ptr = member.vector_ptr,
                    .lhs = bin.lhs,
                    .rhs = bin.rhs,
                } };
            },
            .ty_pl_block => blk: {
                const ty_pl = self.tyPl();
                const block = headerOf(self.sema, Air.Block, self.inst, ty_pl.payload);
                assertExtraWindowFits(self.sema, self.inst, block.end, block.data.body_len);
                const body = borrowBody(self.sema, block.end, block.data.body_len);
                break :blk .{ .ty_pl_block = .{ .ty = ty_pl.ty, .body = body } };
            },
            .ty_pl_dbg_inline_block => blk: {
                const ty_pl = self.tyPl();
                const inline_block = headerOf(self.sema, Air.DbgInlineBlock, self.inst, ty_pl.payload);
                assertExtraWindowFits(self.sema, self.inst, inline_block.end, inline_block.data.body_len);
                const body = borrowBody(self.sema, inline_block.end, inline_block.data.body_len);
                break :blk .{ .ty_pl_dbg_inline_block = .{
                    .ty = ty_pl.ty,
                    .func = inline_block.data.func,
                    .body = body,
                } };
            },
            .pl_op_cond_br => blk: {
                const pl_op = self.plOp();
                const cond = headerOf(self.sema, Air.CondBr, self.inst, pl_op.payload);
                const then_len: usize = cond.data.then_body_len;
                assertExtraWindowFits(self.sema, self.inst, cond.end, cond.data.then_body_len);
                assertExtraWindowFits(self.sema, self.inst, cond.end + then_len, cond.data.else_body_len);
                const then_body = borrowBody(self.sema, cond.end, cond.data.then_body_len);
                const else_body = borrowBody(self.sema, cond.end + then_len, cond.data.else_body_len);
                break :blk .{ .pl_op_cond_br = .{
                    .operand = pl_op.operand,
                    .then_body = then_body,
                    .else_body = else_body,
                    .branch_hints = cond.data.branch_hints,
                } };
            },
            .pl_op_try => blk: {
                const pl_op = self.plOp();
                const try_extra = headerOf(self.sema, Air.Try, self.inst, pl_op.payload);
                assertExtraWindowFits(self.sema, self.inst, try_extra.end, try_extra.data.body_len);
                const body = borrowBody(self.sema, try_extra.end, try_extra.data.body_len);
                break :blk .{ .pl_op_try = .{ .operand = pl_op.operand, .body = body } };
            },
            .pl_op_switch => blk: {
                const pl_op = self.plOp();
                assertSwitchPayloadFits(self.sema, self.inst);
                const switch_extra = headerOf(self.sema, Air.SwitchBr, self.inst, pl_op.payload);
                break :blk .{ .pl_op_switch = .{
                    .operand = pl_op.operand,
                    .cases = .{
                        .sema = self.sema,
                        .inst = self.inst,
                        .off = pl_op.payload,
                        .cases_len = switch_extra.data.cases_len,
                        .else_body_len = switch_extra.data.else_body_len,
                        .extra_len = self.sema.air_extra.items.len,
                    },
                } };
            },
            .pl_op_call_args => blk: {
                const pl_op = self.plOp();
                const call = headerOf(self.sema, Air.Call, self.inst, pl_op.payload);
                const args = borrowWindow(Air.Inst.Ref, self.sema, self.inst, call.end, call.data.args_len);
                break :blk .{ .pl_op_call_args = .{ .operand = pl_op.operand, .args = args } };
            },
            .ty_pl_z_spawn => blk: {
                const ty_pl = self.tyPl();
                const spawn = headerOf(self.sema, Air.ZSpawn, self.inst, ty_pl.payload);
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
            .ty_pl_aggregate => blk: {
                const ty_pl = self.tyPl();
                const elem_count: usize = @intCast(ty_pl.ty.toType().arrayLen(self.sema.pt.zcu));
                const elements = borrowWindow(Air.Inst.Ref, self.sema, self.inst, ty_pl.payload, elem_count);
                break :blk .{ .ty_pl_aggregate = .{ .ty = ty_pl.ty, .elements = elements } };
            },
            .ty_pl_asm => blk: {
                const ty_pl = self.tyPl();
                const asm_extra = headerOf(self.sema, Air.Asm, self.inst, ty_pl.payload);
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
        return switch (self.data()) {
            .ty_pl => |ty_pl| ty_pl,
            else => abortCompilation("tag {s} expects ty_pl data: inst={d}", .{
                @tagName(self.tag()), @intFromEnum(self.inst),
            }),
        };
    }

    fn plOp(self: InstView) @FieldType(Air.Inst.Data, "pl_op") {
        return switch (self.data()) {
            .pl_op => |pl_op| pl_op,
            else => abortCompilation("tag {s} expects pl_op data: inst={d}", .{
                @tagName(self.tag()), @intFromEnum(self.inst),
            }),
        };
    }

    fn vectorStoreElem(self: InstView) @FieldType(Air.Inst.Data, "vector_store_elem") {
        return switch (self.data()) {
            .vector_store_elem => |member| member,
            else => abortCompilation("tag {s} expects vector_store_elem data: inst={d}", .{
                @tagName(self.tag()), @intFromEnum(self.inst),
            }),
        };
    }
};

/// The merged payload view. A tag with a fixed extra record, a trailing Ref/mask window, a simple
/// body-index window or a switch case table gets a variant that names the references and the
/// windows together, so a consumer cannot read the header and forget the table. The cancellation
/// cleanup still remains `.data`; its reader keeps its own decoder.
const Payload = union(enum) {
    data: DataView,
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
    pl_op_try: struct {
        operand: Air.Inst.Ref,
        body: IndexWindow,
    },
    pl_op_switch: struct {
        operand: Air.Inst.Ref,
        cases: SwitchView,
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
};

/// One switch case's payload windows. `items` holds the comptime case items and `ranges` holds
/// `(lo, hi)` pairs; both are `non_operand_ref` tables (the switch never reports them as operand
/// uses), while `body` is an index window. Keeping them typed prevents a later audit from treating
/// the case table as a flat Ref list.
const SwitchCase = struct {
    items: RefWindow,
    ranges: RefWindow,
    body: IndexWindow,
};

/// A switch payload decoded from its header. `caseAt` re-parses the case table from the live
/// `air_extra`; the whole payload was checked by `switchPayloadFits` when this handle was made, and
/// `assertLive` trips if a rollback shortened the table afterwards. This is a handle, not a
/// snapshot: do not bind slices from it across an append.
const SwitchView = struct {
    sema: *const Sema,
    inst: Air.Inst.Index,
    off: u32,
    cases_len: u32,
    else_body_len: u32,
    extra_len: usize,

    fn assertLive(self: SwitchView) void {
        const live = self.sema.air_extra.items.len;
        if (live < self.extra_len)
            abortCompilation("stale switch view (off={d} cases={d} taken={d} live={d})", .{
                self.off, self.cases_len, self.extra_len, live,
            });
    }

    fn caseStart(self: SwitchView) usize {
        return @as(usize, self.off) + headerWordCount(Air.SwitchBr) +
            Air.SwitchBr.hintBagCount(self.cases_len);
    }

    fn rangesWordCount(ranges_len: u32) usize {
        if (ranges_len > std.math.maxInt(usize) / 2)
            abortCompilation("switch range count outside address space: {d}", .{ranges_len});
        return @as(usize, ranges_len) * 2;
    }

    fn readCase(self: SwitchView, cursor: usize) SwitchCaseRecord {
        const case_words = headerWordCount(Air.SwitchBr.Case);
        assertExtraWindowFits(self.sema, self.inst, cursor, case_words);
        const case_extra = of(self.sema).extraData(Air.SwitchBr.Case, cursor);
        return .{
            .end = case_extra.end,
            .items_len = case_extra.data.items_len,
            .ranges_len = case_extra.data.ranges_len,
            .body_len = case_extra.data.body_len,
        };
    }

    fn advanceCase(self: SwitchView, cursor: usize) usize {
        const case = self.readCase(cursor);
        return case.end + @as(usize, case.items_len) +
            rangesWordCount(case.ranges_len) + @as(usize, case.body_len);
    }

    /// The selected case's windows. `caseAt` re-reads the header and each shifted case before it
    /// builds the handles, so a table that no longer holds the saved offsets fails loud.
    fn caseAt(self: SwitchView, index: u32) SwitchCase {
        self.assertLive();
        if (index >= self.cases_len)
            abortCompilation("switch case index outside payload: index={d} cases={d}", .{ index, self.cases_len });
        var cursor = self.caseStart();
        var case_idx: u32 = 0;
        while (case_idx < index) : (case_idx += 1) cursor = self.advanceCase(cursor);
        const case = self.readCase(cursor);
        const items_start = case.end;
        const items = borrowWindow(Air.Inst.Ref, self.sema, self.inst, items_start, case.items_len);
        const ranges_start = items_start + @as(usize, case.items_len);
        const ranges_words = rangesWordCount(case.ranges_len);
        const ranges = borrowWindow(Air.Inst.Ref, self.sema, self.inst, ranges_start, ranges_words);
        const body_start = ranges_start + ranges_words;
        const body = borrowBody(self.sema, body_start, case.body_len);
        return .{ .items = items, .ranges = ranges, .body = body };
    }

    fn elseBody(self: SwitchView) IndexWindow {
        self.assertLive();
        var cursor = self.caseStart();
        var case_idx: u32 = 0;
        while (case_idx < self.cases_len) : (case_idx += 1) cursor = self.advanceCase(cursor);
        return borrowBody(self.sema, cursor, self.else_body_len);
    }
};

const SwitchCaseRecord = struct {
    end: usize,
    items_len: u32,
    ranges_len: u32,
    body_len: u32,
};

fn instView(sema: *const Sema, inst: Air.Inst.Index) InstView {
    return .{ .sema = sema, .inst = inst };
}

/// Check a window against a live table length without overflowing the addition.
///
/// The one bounds guard for `air_extra` windows: a payload range is arithmetic on the `u32` an
/// instruction names, and the addition that reaches its end is done in `usize` so a bad offset
/// cannot wrap into a valid-looking range in a safety-off build. `BodyTree.walkBody` audits the
/// bodies it registers with it, `childrenOf` and `bodyRefFromSlice` check before they borrow,
/// `headerOf` checks a payload header before it is decoded, `assertExtraWindowFits` checks the
/// trailing array a header length names, and `switchPayloadFits` checks a whole switch payload
/// before `unwrapSwitch`/`CaseIterator` walk it.
pub fn windowFits(total: usize, start: usize, len: usize) bool {
    return start <= total and len <= total - start;
}

/// The header word count of one extra payload, checked before the header is decoded. A header is
/// read before any `BodyRef` exists to guard it (that handle checks the members it borrows, not
/// the words they are found through), so this is where a payload whose offset runs past the live
/// table is caught instead of decoding the neighbouring bytes as a length. A mismatch is not a
/// program shape: Sema wrote the offset, so it means the two layers disagree about words, which
/// `abortCompilation` reports with the instruction that named it.
pub fn assertHeaderFits(
    sema: *const Sema,
    inst: Air.Inst.Index,
    offset: u32,
    words: usize,
) void {
    const live = sema.air_extra.items.len;
    if (!windowFits(live, offset, words))
        abortCompilation("payload header outside extra: inst={d} tag={s} off={d} words={d} live={d}", .{
            @intFromEnum(inst), @tagName(tagOf(sema, inst)), offset, words, live,
        });
}

/// Assert one window of extra words lies inside the live table. `headerOf` checks the fixed
/// prefix; this checks the trailing array a length in that prefix names (call arguments, a
/// spawn's init arguments, an asm Ref table, a shuffle mask). `windowFits` does the addition in
/// `usize`, so the window's end cannot wrap into a valid-looking range.
pub fn assertExtraWindowFits(sema: *const Sema, inst: Air.Inst.Index, start: usize, count: usize) void {
    const live = sema.air_extra.items.len;
    if (!windowFits(live, start, count))
        abortCompilation("payload window outside extra: inst={d} tag={s} start={d} count={d} live={d}", .{
            @intFromEnum(inst), @tagName(tagOf(sema, inst)), start, count, live,
        });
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
        off: u32,
        len: u32,
        extra_len: usize,

        fn get(self: @This()) []const T {
            const items = self.sema.air_extra.items;
            const end: usize = @as(usize, self.off) + self.len;
            if (end > items.len or items.len < self.extra_len)
                abortCompilation("stale extra window (off={d} len={d} taken={d} live={d})", .{
                    self.off, self.len, self.extra_len, items.len,
                });
            return @ptrCast(items[self.off..][0..self.len]);
        }

        fn cursor(self: @This()) WindowCursor(T) {
            return self.range(0, self.len);
        }

        fn range(self: @This(), lo: usize, hi: usize) WindowCursor(T) {
            const live_len = self.get().len;
            if (hi > live_len or lo > hi)
                abortCompilation("extra window range [{d},{d}) over len {d}", .{ lo, hi, live_len });
            return .{ .window = self, .pos = @intCast(lo), .end = @intCast(hi) };
        }
    };
}

/// Per-iteration offset cursor over a `Window`; the loop form of one, matching `BodyCursor`.
fn WindowCursor(comptime T: type) type {
    return struct {
        window: Window(T),
        pos: u32,
        end: u32,

        fn next(self: *@This()) ?T {
            if (self.pos >= self.end) return null;
            const member = self.window.get()[self.pos];
            self.pos += 1;
            return member;
        }
    };
}

const RefWindow = Window(Air.Inst.Ref);

/// A body-index window is the existing `BodyRef` handle: it already carries the offset, length and
/// rollback tripwire, and body readers already iterate it with `BodyCursor`. The alias names the
/// role in `Payload` without introducing a second body-handle implementation.
const IndexWindow = BodyRef;

const ShuffleOneMaskWindow = Window(Air.ShuffleOneMask);

const ShuffleTwoMaskWindow = Window(Air.ShuffleTwoMask);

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
            @intFromEnum(inst), @tagName(tagOf(sema, inst)), off, len,
        });
    assertExtraWindowFits(sema, inst, off, len);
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
    assertExtraWindowFits(sema, inst, off, 1);
    return @enumFromInt(sema.air_extra.items[off]);
}

/// The word count one extra payload header occupies. `Air.SwitchBr` counts its two header words
/// here; the hint bags and case records behind them are sized by `switchPayloadFits`.
pub fn headerWordCount(comptime T: type) usize {
    return @typeInfo(T).@"struct".fields.len;
}

/// Decode one extra header, checked against the live table first. A caller with no downgrade to
/// spend uses this instead of `extraData`: a header past the table would decode the neighbouring
/// payload as a length, whose body then points anywhere. The return type is `Air.extraData`'s own
/// anonymous struct rather than a hand-written twin: Zig does not treat two structurally equal
/// anonymous structs as the same type.
pub fn headerOf(
    sema: *const Sema,
    comptime T: type,
    inst: Air.Inst.Index,
    payload: u32,
) @TypeOf(Air.extraData(undefined, T, payload)) {
    assertHeaderFits(sema, inst, payload, headerWordCount(T));
    return of(sema).extraData(T, payload);
}

/// Whether one switch payload's header, hint bags, every case record (header, items, ranges,
/// body) and the else body all lie inside `air.extra`.
///
/// `Air.unwrapSwitch` and `Air.UnwrappedSwitch.CaseIterator` decode this layout without window
/// checks, so a caller validates the whole payload here before it lets either read. The walk
/// follows `Air.SwitchBr`'s stated layout: two header words, `hintBagCount` bag words, one
/// `Air.SwitchBr.Case` plus its trailing words per case, then the else body.
pub fn switchPayloadFits(air: Air, payload: u32) bool {
    const live = air.extra.items.len;
    if (!windowFits(live, payload, headerWordCount(Air.SwitchBr))) return false;
    const switch_br = air.extraData(Air.SwitchBr, payload);
    const cases_len: usize = switch_br.data.cases_len;
    const bag_count: usize = Air.SwitchBr.hintBagCount(switch_br.data.cases_len);
    var cursor: usize = switch_br.end;
    if (!windowFits(live, cursor, bag_count)) return false;
    cursor += bag_count;
    const case_header_len = headerWordCount(Air.SwitchBr.Case);
    for (0..cases_len) |_| {
        if (!windowFits(live, cursor, case_header_len)) return false;
        const case_header = air.extraData(Air.SwitchBr.Case, cursor);
        cursor = case_header.end;
        const items_len: usize = case_header.data.items_len;
        if (!windowFits(live, cursor, items_len)) return false;
        cursor += items_len;
        // Divide before multiplying: on a 32-bit host a `ranges_len` near 2^31 would wrap the
        // `usize` product back into a window that looks valid.
        const ranges_len: usize = case_header.data.ranges_len;
        if (ranges_len > (live - cursor) / 2) return false;
        const ranges_word_count = ranges_len * 2;
        cursor += ranges_word_count;
        const body_len: usize = case_header.data.body_len;
        if (!windowFits(live, cursor, body_len)) return false;
        cursor += body_len;
    }
    return windowFits(live, cursor, switch_br.data.else_body_len);
}

/// Prove a complete switch payload fits before `unwrapSwitch`/`CaseIterator` read it. The tag is
/// checked first: `pl_op` is the switch's own union member, and `unwrapSwitch`'s guard against a
/// foreign tag is `unreachable`, which a release build removes.
///
/// Returns nothing on purpose: `Air.UnwrappedSwitch` stores a pointer to the `Air` it was called
/// on, so callers keep the view in a local and call `view.unwrapSwitch` themselves.
pub fn assertSwitchPayloadFits(sema: *const Sema, inst: Air.Inst.Index) void {
    const tag = tagOf(sema, inst);
    if (tag != .switch_br and tag != .loop_switch_br)
        abortCompilation("switch payload expected, found {s}: inst={d}", .{ @tagName(tag), @intFromEnum(inst) });
    const payload = dataOf(sema, inst).pl_op.payload;
    if (!switchPayloadFits(of(sema), payload))
        abortCompilation("switch payload outside extra: inst={d} tag={s} off={d} live={d}", .{
            @intFromEnum(inst), @tagName(tag), payload, sema.air_extra.items.len,
        });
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

/// The fold `SwitchFold` describes. `inst` must be a `switch_br` or `loop_switch_br`; the
/// payload is proven to fit first, so a truncated case list is an ICE here rather than a slice past
/// the extra table.
pub fn switchFold(sema: *Sema, inst: Air.Inst.Index) Zcu.SemaError!SwitchFold {
    assertSwitchPayloadFits(sema, inst);
    const view = of(sema);
    const unwrapped = view.unwrapSwitch(inst);
    const operand_ty = view.typeOf(unwrapped.operand, &sema.pt.zcu.intern_pool);
    // A runtime operand with bits is a dispatch like any other; the fold is about the operand type,
    // not about the case list.
    if (operand_ty.hasRuntimeBits(sema.pt.zcu)) return .none;
    var first_carrying: ?u32 = null;
    var case_iter = unwrapped.iterateCases();
    while (case_iter.next()) |switch_case| {
        if (switch_case.items.len == 0 and switch_case.ranges.len == 0) continue;
        if (first_carrying == null) first_carrying = switch_case.idx;
    }
    if ((try TypeFacts.singleValueRef(sema, operand_ty)) != null) {
        return if (first_carrying) |case_idx| .{ .case_idx = case_idx } else .none;
    }
    return if (first_carrying != null) .refuse_valueless else .none;
}

/// Offset-based body handle: the only sanctioned way to hold a body across statements.
///
/// Lowering both reads and grows air_extra, and Zig has no borrow checking, so a native
/// slice taken before a growth quietly becomes a pointer into freed memory (in a release
/// build the slots then hold whatever the allocator left there - the silent-miscompile
/// class, the worst outcome: debug builds at least fill freed memory with 0xAA). The
/// lowering tables are append-only within one lowering attempt (existing elements never move
/// logically, only the backing store moves), so an (offset, len) pair stays valid across any
/// growth: the base is re-derived from sema on every read, and the handle carries no stale
/// state. Orphaned payloads are never freed either (rollback only trims the length), so even
/// a logically stale offset reads old-but-mapped memory, never freed garbage.
///
/// Load-bearing invariants, stated once here:
/// 1. Append-only: nothing compacts or removes air_extra entries during lowering (the only
///    length shrink in the pass is AirSnapshot.restore, i.e. rollback itself).
/// 2. No cross-rollback use: a handle must not outlive the lowering attempt that created it
///    (all handles are function-local; restore truncates the length, tripping the check).
/// Both violations fail loud in get, with runtime safety on or off.
///
/// Consumption rules (the whole point of the type - a native slice bakes in the base
/// pointer and dangles on the next growth, so):
/// bound_get. A get() result is never bound to a name; every consumption point calls get() itself,
///     re-deriving the base live. A bound slice is a future dangling read.
/// cursorless_loop. Iteration always goes through BodyCursor (per-iteration get inside next()); never a
///     for over a get() slice when the loop body can append to the same table - the for
///     captures its slice once, up front, and appends mid-loop corrupt it. Appends to the
///     *other* table never move this backing store (separate ArrayLists), so cross-table
///     loops stay exact either way.
/// live_rewrite. Loops that rewrite the iterated body itself snapshot to an owned buffer first (live
///     re-reads would observe partial writes); the handle stays valid, the copy detaches.
/// held_slice. Single-statement whole-slice consumption (owned copies, length checks) uses get()
///     directly: no statement intervenes, so no growth can land in between.
/// Handles cover sema-backed bodies only. Owned side buffers are stable by ownership; the gate
/// checks a named slab slice and a `for (list.items)` range input against same-list growth, so the
/// remaining hazard is an alias it cannot tie back to the list. Mixed-provenance iterations in
/// append-free functions stay raw slices by necessity.
pub const BodyRef = struct {
    sema: *const Sema, // borrow source: base re-derived live on every read (OperandWalker precedent)
    off: u32,
    len: u32,
    extra_len: usize, // air_extra length at creation; shrink-only movement means rollback

    pub fn get(self: BodyRef) []const Air.Inst.Index {
        const items = self.sema.air_extra.items;
        const end: usize = @as(usize, self.off) + self.len;
        if (end > items.len or items.len < self.extra_len)
            abortCompilation("stale body handle (off={d} len={d} taken={d} live={d})", .{
                self.off, self.len, self.extra_len, items.len,
            });
        return @ptrCast(items[self.off..][0..self.len]);
    }

    /// Whole-body iteration cursor (validates the handle eagerly, so a bad handle fails at
    /// the loop head, never mid-loop).
    pub fn cursor(self: BodyRef) BodyCursor {
        return self.range(0, self.len);
    }

    /// Sub-range iteration cursor [lo, hi); bounds checked eagerly against the live body.
    pub fn range(self: BodyRef, lo: usize, hi: usize) BodyCursor {
        const live_len = self.get().len;
        if (hi > live_len or lo > hi)
            abortCompilation("body cursor range [{d},{d}) over len {d}", .{ lo, hi, live_len });
        return .{ .body = self, .pos = @intCast(lo), .end = @intCast(hi) };
    }
};

/// Offset-based iteration cursor: the loop form of BodyRef (see cursorless_loop). Each next() re-derives
/// the base from the live tables, so appends inside the loop body - to either table - cannot
/// corrupt the iteration. The cursor itself is pure offsets (no heap, no lifetimes); sema
/// threads explicitly per call. pos reads the upcoming index (last yielded = pos - 1), so
/// enumerate-style loops need no separate counter.
pub const BodyCursor = struct {
    body: BodyRef,
    /// Next member to read: `next` hands out `body[pos]` and advances, so after it returns a member
    /// that member's index is `pos - 1`. Callers that need the index of the member they are looking
    /// at (`InstLoc.spliceAtLoc`) read it that way rather than re-scanning the body.
    pos: u32,
    end: u32,

    pub fn next(self: *BodyCursor) ?Air.Inst.Index {
        if (self.pos >= self.end) return null;
        const member = self.body.get()[self.pos];
        self.pos += 1;
        return member;
    }
};

/// Borrow a body as an offset handle (see BodyRef). end/len are values, immune to realloc.
pub fn borrowBody(sema: *const Sema, end: usize, len: u32) BodyRef {
    if (end > std.math.maxInt(u32))
        abortCompilation("body offset outside u32 range: end={d}", .{end});
    return .{ .sema = sema, .off = @intCast(end), .len = len, .extra_len = sema.air_extra.items.len };
}

/// Convert a just-borrowed body slice into an offset handle (see BodyRef). The slice must lie
/// within the live backing store (true when no append happened since the borrow); otherwise
/// fail loud instead of creating a handle to freed memory. Empty bodies carry no pointer, so
/// they convert trivially (the rollback tripwire still applies on read).
pub fn bodyRefFromSlice(sema: *const Sema, body: []const Air.Inst.Index) BodyRef {
    const items = sema.air_extra.items;
    if (body.len == 0) return .{ .sema = sema, .off = 0, .len = 0, .extra_len = items.len };
    const base = @intFromPtr(items.ptr);
    const start = @intFromPtr(body.ptr);
    // Saturating: underflow must reach the abortCompilation below, not trap here.
    const byte_off = start -| base;
    const off = byte_off / @sizeOf(u32);
    if (start < base or byte_off % @sizeOf(u32) != 0 or !windowFits(items.len, off, body.len))
        abortCompilation("body slice outside live extra (len={d} live={d})", .{ body.len, items.len });
    if (off > std.math.maxInt(u32) or body.len > std.math.maxInt(u32))
        abortCompilation("body slice outside u32 range: off={d} len={d}", .{ off, body.len });
    return .{
        .sema = sema,
        .off = @intCast(off),
        .len = @intCast(body.len),
        .extra_len = items.len,
    };
}

/// The function body as an offset handle, checked against the live table first. The main body has
/// no instruction to name it: the reserved `main_block` word holds the `Air.Block` payload offset.
/// An absent or out-of-range header is the same layer disagreement as a container header, so it
/// aborts here instead of letting `Air.getMainBody` slice from it.
pub fn mainBodyRef(sema: *const Sema) BodyRef {
    const air = of(sema);
    const items = air.extra.items;
    const header_index = @intFromEnum(Air.ExtraIndex.main_block);
    if (header_index >= items.len)
        abortCompilation("main block header absent: live={d}", .{items.len});
    const payload = items[header_index];
    if (!windowFits(items.len, payload, headerWordCount(Air.Block)))
        abortCompilation("main block payload outside extra: off={d} live={d}", .{ payload, items.len });
    const block = air.extraData(Air.Block, payload);
    if (!windowFits(items.len, block.end, block.data.body_len))
        abortCompilation("main body outside extra: off={d} len={d} live={d}", .{
            block.end, block.data.body_len, items.len,
        });
    return borrowBody(sema, block.end, block.data.body_len);
}

/// Nested-body decoding (read-only, zero mutation; null = out-of-bounds / bad shape). Only the
/// container tags listed below have children here: a switch's case and else bodies are expanded by
/// the callers, which walk each prong body and ask this function about the instructions inside it.
///
/// Each slot holds the pass's offset handle (`BodyRef`) instead of a count beside a fixed slice
/// array: a block owns one body and a `cond_br` two, and an absent arm is `null` rather than a slot
/// no reader may look at. Callers walk the pair, skip the absent side, and consume through `get()`
/// at the walk, so the handle re-derives the live base instead of pinning a slice. `borrowBody`
/// records only the offset and length; the ranges were bounds-checked above.
///
/// Payload arithmetic is done in `usize` before any `extra` read. The offset stored in an AIR
/// instruction is `u32`, but the additions that locate a trailing body are not: doing them in
/// `u32` could wrap in a safety-off build and turn a bad shape into a valid-looking window.
const ChildBodies = struct { bodies: [2]?BodyRef = .{ null, null } };

pub fn childrenOf(sema: *const Sema, inst: Air.Inst.Index) ?ChildBodies {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const extra_items = sema.air_extra.items;
    const extra_len = extra_items.len;
    const inst_idx = @intFromEnum(inst);
    var children: ChildBodies = .{};
    switch (tags[inst_idx]) {
        .block, .loop => {
            const payload: usize = datas[inst_idx].ty_pl.payload;
            if (!windowFits(extra_len, payload, 1)) return null;
            const body_len: u32 = extra_items[payload];
            const body_start = payload + 1;
            if (!windowFits(extra_len, body_start, body_len)) return null;
            children.bodies[0] = borrowBody(sema, body_start, body_len);
        },
        .dbg_inline_block => {
            const payload: usize = datas[inst_idx].ty_pl.payload;
            if (!windowFits(extra_len, payload, 2)) return null;
            const body_len: u32 = extra_items[payload + 1]; // {func, body_len}
            const body_start = payload + 2;
            if (!windowFits(extra_len, body_start, body_len)) return null;
            children.bodies[0] = borrowBody(sema, body_start, body_len);
        },
        .cond_br => {
            const payload: usize = datas[inst_idx].pl_op.payload;
            const header_len: usize = @typeInfo(Air.CondBr).@"struct".fields.len;
            if (!windowFits(extra_len, payload, header_len)) return null;
            const cond_extra = of(sema).extraData(Air.CondBr, payload);
            const then_len: usize = cond_extra.data.then_body_len;
            const else_len: usize = cond_extra.data.else_body_len;
            const body_start = cond_extra.end;
            if (!windowFits(extra_len, body_start, then_len)) return null;
            if (!windowFits(extra_len, body_start + then_len, else_len)) return null;
            children.bodies[0] = borrowBody(sema, body_start, @intCast(then_len));
            children.bodies[1] = borrowBody(sema, body_start + then_len, @intCast(else_len));
        },
        .@"try", .try_cold => {
            const payload: usize = datas[inst_idx].pl_op.payload;
            if (!windowFits(extra_len, payload, 1)) return null;
            const body_len: u32 = extra_items[payload]; // Try{body_len}
            const body_start = payload + 1;
            if (!windowFits(extra_len, body_start, body_len)) return null;
            children.bodies[0] = borrowBody(sema, body_start, body_len);
        },
        .try_ptr, .try_ptr_cold => {
            const payload: usize = datas[inst_idx].ty_pl.payload;
            if (!windowFits(extra_len, payload, 2)) return null;
            const body_len: u32 = extra_items[payload + 1]; // TryPtr{ptr, body_len}
            const body_start = payload + 2;
            if (!windowFits(extra_len, body_start, body_len)) return null;
            children.bodies[0] = borrowBody(sema, body_start, body_len);
        },
        else => {},
    }
    return children;
}

test "data view decodes the member the schema names" {
    const bin_data: Air.Inst.Data = .{ .bin_op = .{
        .lhs = @enumFromInt(3),
        .rhs = @enumFromInt(4),
    } };
    switch (dataViewOf(.add, bin_data)) {
        .bin_op => |bin| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(3)), bin.lhs);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(4)), bin.rhs);
        },
        else => return error.TestUnexpectedResult,
    }

    const try_ptr_data: Air.Inst.Data = .{ .ty_pl = .{
        .ty = @enumFromInt(5),
        .payload = 9,
    } };
    switch (dataViewOf(.try_ptr, try_ptr_data)) {
        .ty_pl => |ty_pl| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(5)), ty_pl.ty);
            try std.testing.expectEqual(@as(u32, 9), ty_pl.payload);
        },
        else => return error.TestUnexpectedResult,
    }

    const switch_data: Air.Inst.Data = .{ .pl_op = .{
        .operand = @enumFromInt(6),
        .payload = 11,
    } };
    switch (dataViewOf(.switch_br, switch_data)) {
        .pl_op => |pl_op| {
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(6)), pl_op.operand);
            try std.testing.expectEqual(@as(u32, 11), pl_op.payload);
        },
        else => return error.TestUnexpectedResult,
    }

    switch (dataViewOf(.trap, .{ .no_op = {} })) {
        .no_op => {},
        else => return error.TestUnexpectedResult,
    }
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
            try std.testing.expectEqual(@as(u32, 0), try_ptr.body.len);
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
            try std.testing.expectEqual(@as(u32, 2), block.body.len);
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
            try std.testing.expectEqual(@as(u32, 1), inline_block.body.len);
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
            try std.testing.expectEqual(@as(u32, 2), cond.then_body.len);
            try std.testing.expectEqual(@as(u32, 1), cond.else_body.len);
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
            try std.testing.expectEqual(@as(u32, 2), try_inst.body.len);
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
            try std.testing.expectEqual(@as(u32, 2), try_ptr.body.len);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(15)), try_ptr.body.get()[0]);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(16)), try_ptr.body.get()[1]);
        },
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
        0, // hint bag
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

            const first = switch_inst.cases.caseAt(0);
            try std.testing.expectEqual(@as(u32, 1), first.items.len);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(3)), first.items.get()[0]);
            try std.testing.expectEqual(@as(u32, 2), first.ranges.len);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(4)), first.ranges.get()[0]);
            try std.testing.expectEqual(@as(Air.Inst.Ref, @enumFromInt(5)), first.ranges.get()[1]);
            try std.testing.expectEqual(@as(u32, 2), first.body.len);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(6)), first.body.get()[0]);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(7)), first.body.get()[1]);

            const second = switch_inst.cases.caseAt(1);
            try std.testing.expectEqual(@as(u32, 0), second.items.len);
            try std.testing.expectEqual(@as(u32, 0), second.ranges.len);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(8)), second.body.get()[0]);

            const else_body = switch_inst.cases.elseBody();
            try std.testing.expectEqual(@as(u32, 1), else_body.len);
            try std.testing.expectEqual(@as(Air.Inst.Index, @enumFromInt(9)), else_body.get()[0]);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "switch payload validation covers the header, hint bags, cases, and else body" {
    const gpa = std.testing.allocator;
    var extra: std.ArrayListUnmanaged(u32) = .empty;
    defer extra.deinit(gpa);
    // cases_len=2, else_body_len=1, one hint bag, then two case records and the else body.
    try extra.appendSlice(gpa, &.{
        2, 1, // SwitchBr
        0, // hint bag for cases_len=2
        1, 1, 2, 0, 0, 0, 0, 0, // case 0: items_len=1, ranges_len=1, body_len=2
        0, 0, 1, 0, // case 1: items_len=0, ranges_len=0, body_len=1
        0, // else body
    });
    const valid: Air = .{ .instructions = undefined, .extra = extra };
    try std.testing.expect(switchPayloadFits(valid, 0));

    // Every proper prefix cuts a window the payload declares, so none may pass.
    var cut: usize = 0;
    while (cut < extra.items.len) : (cut += 1) {
        const shorter: Air = .{ .instructions = undefined, .extra = .{ .items = extra.items[0..cut] } };
        try std.testing.expect(!switchPayloadFits(shorter, 0));
    }

    var header_only: std.ArrayListUnmanaged(u32) = .empty;
    defer header_only.deinit(gpa);
    try header_only.appendSlice(gpa, &.{ std.math.maxInt(u32), 0 });
    const huge: Air = .{ .instructions = undefined, .extra = header_only };
    try std.testing.expect(!switchPayloadFits(huge, 0));
}
