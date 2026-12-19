//! The single tag -> `Air.Inst.Data` member table for the lowering pass.
//!
//! `Air.Inst` stores `tag` and `data` as separate fields and `Data` is an untagged union, so
//! nothing in the type system ties a tag to the member its writer filled. Every consumer that
//! decodes a payload would otherwise restate that mapping, and a consumer reading the wrong member
//! keeps compiling. This file states the mapping once: `rows` assigns every `Air.Inst.Tag` to
//! exactly one `DataForm`, the comptime audits below turn a missing or duplicate assignment into a
//! build error, and `dataForm` is the only query consumers use.
//!
//! `DataForm` members are named exactly after the `Air.Inst.Data` members: `InstView.Data`
//! spells each variant with `@FieldType(Air.Inst.Data, name)`, and the audit compares the two field
//! lists, so adding or renaming a `Data` member stops the build until this table follows. The table
//! covers the `Data` half of the payload plus the fixed extra records, trailing Ref/mask windows,
//! the simple body-index windows and the switch case tables the pass decodes. A `z_call` cleanup is
//! one of the simple body-index windows (`ty_pl_z_call`), so the same table serves it.
//!
//! This file is a leaf: it imports `Air.zig` and `TagSets.zig`, never `Sema`, `AirView` or
//! `InstView`. The typed decoder in `InstView.zig` consumes the table; keeping the table type-free
//! lets the gates audit it as data and keeps the raw AIR reader independent of the typed view.
//!
//! A row is one tag, not a group: the tags that share a form mean different things, and a shared
//! group would make the gate parse a nested array instead of two enum literals. The form sections
//! below are comments, not a second index. A skipped tag still has an active member, so it is
//! assigned here like any other; leaving it out would let a consumer read the wrong bytes just as
//! silently as a wrong arm. The assignments agree with `Air.zig`'s "Uses the `X` field." docs and
//! with the operand walk's first member read; `check-air-data-lockstep.py` compares all three. A tag
//! the upstream docs leave undocumented carries its writer-site citation on the row, because for
//! those tags the row is the only statement of which member is active.

const std = @import("std");
const Air = @import("../Air.zig");
const TagSets = @import("./TagSets.zig");

/// The active `Air.Inst.Data` member of one tag, named exactly as the union member so
/// `@FieldType(Air.Inst.Data, @tagName(form))` is the decode type.
pub const DataForm = enum {
    no_op,
    un_op,
    bin_op,
    ty,
    arg,
    ty_op,
    ty_pl,
    br,
    repeat,
    pl_op,
    dbg_stmt,
    atomic_load,
    prefetch,
    reduce,
    vector_store_elem,
    ty_nav,
    inferred_alloc_comptime,
    inferred_alloc,
};

/// The semantic payload shape of one tag. `data` means the `Data` member is the whole payload (the
/// normal case); the other members name a fixed extra record whose references, together with the
/// `Data` fields, form the payload. The call, spawn, aggregate, assembly and shuffle forms also
/// carry their trailing Ref/mask windows; the block/try/cond forms carry their body index
/// windows; the switch forms carry the case tables, their non-operand item/range refs and bodies
/// (`pl_op_z_switch` holds a label in place of each body); the z call form carries the site's
/// cancel-cleanup range, an index window that may be empty; and the label/jump records carry label
/// ids and prong hints. `ty_pl_z_label` and `pl_op_z_cond_br` add no reference beyond their `Data`
/// operand, while `pl_op_z_br` carries its branch argument as the `Data.pl_op.operand` reference
/// and reads the target label id from the payload word.
/// `payloadForm` is the only query consumers use; the comptime audit below ties each non-`data`
/// form to the `DataForm` that can carry it.
pub const PayloadForm = enum {
    data,
    ty_pl_bin,
    pl_op_bin,
    ty_pl_vector_cmp,
    ty_pl_struct_field,
    ty_pl_try_ptr,
    ty_pl_field_parent_ptr,
    ty_pl_cmpxchg,
    pl_op_atomic_rmw,
    ty_pl_union_init,
    vector_store_elem_bin,
    pl_op_call_args,
    ty_pl_z_spawn,
    ty_pl_z_call,
    ty_pl_z_label,
    pl_op_z_br,
    ty_pl_aggregate,
    ty_pl_asm,
    ty_pl_shuffle_one,
    ty_pl_shuffle_two,
    ty_pl_block,
    ty_pl_dbg_inline_block,
    pl_op_cond_br,
    pl_op_z_cond_br,
    pl_op_try,
    pl_op_switch,
    pl_op_z_switch,
};

comptime {
    if (@typeInfo(Air.Inst.Tag).@"enum".fields.len != TagSets.count) {
        @compileError("Air.Inst.Tag count and TagSets.count disagree");
    }
    // `data_entries` and `payload_entries` are indexed by enum value, so a sparse upstream enum
    // would index out of bounds. The field count above only pins the array length.
    for (@typeInfo(Air.Inst.Tag).@"enum".fields, 0..) |tag_field, i| {
        if (tag_field.value != i) {
            @compileError("Air.Inst.Tag is not dense: the schema tables index by enum value");
        }
    }
    const data_fields = @typeInfo(Air.Inst.Data).@"union".fields;
    const form_fields = @typeInfo(DataForm).@"enum".fields;
    if (data_fields.len != form_fields.len) {
        @compileError("DataForm does not cover every Air.Inst.Data member");
    }
    for (data_fields) |field| {
        if (!@hasField(DataForm, field.name)) {
            @compileError("DataForm is missing Air.Inst.Data member: " ++ field.name);
        }
    }
    for (form_fields) |field| {
        if (!@hasField(Air.Inst.Data, field.name)) {
            @compileError("DataForm member is not an Air.Inst.Data member: " ++ field.name);
        }
    }
}

const Row = struct {
    tag: Air.Inst.Tag,
    data_form: DataForm,
    payload_form: PayloadForm = .data,
};

/// Every `Air.Inst.Tag`, with the `Air.Inst.Data` member its writer fills. A tag `Air.zig` leaves
/// undocumented carries a `// writer:` citation on its row: the row is then the only statement of
/// which member is active, and for a member narrower than the payload a wrong row silently widens
/// the reference scans into the slot's leftovers.
const rows = [_]Row{
    // no_op
    .{ .tag = .trap, .data_form = .no_op }, // writer: addNoOp, Sema.zig
    .{ .tag = .breakpoint, .data_form = .no_op }, // writer: addNoOp, Sema.zig
    .{ .tag = .ret_addr, .data_form = .no_op },
    .{ .tag = .frame_addr, .data_form = .no_op },
    .{ .tag = .dbg_empty_stmt, .data_form = .no_op }, // writer: addNoOp, Sema.zig
    .{ .tag = .unreach, .data_form = .no_op }, // writer: addNoOp, Sema.zig

    // un_op
    .{ .tag = .sqrt, .data_form = .un_op },
    .{ .tag = .sin, .data_form = .un_op },
    .{ .tag = .cos, .data_form = .un_op },
    .{ .tag = .tan, .data_form = .un_op },
    .{ .tag = .exp, .data_form = .un_op },
    .{ .tag = .exp2, .data_form = .un_op },
    .{ .tag = .log, .data_form = .un_op },
    .{ .tag = .log2, .data_form = .un_op },
    .{ .tag = .log10, .data_form = .un_op },
    .{ .tag = .floor, .data_form = .un_op },
    .{ .tag = .ceil, .data_form = .un_op },
    .{ .tag = .round, .data_form = .un_op },
    .{ .tag = .trunc_float, .data_form = .un_op },
    .{ .tag = .neg, .data_form = .un_op },
    .{ .tag = .neg_optimized, .data_form = .un_op }, // writer: addUnOp shared with neg, Sema.zig
    .{ .tag = .is_null, .data_form = .un_op },
    .{ .tag = .is_non_null, .data_form = .un_op },
    .{ .tag = .is_null_ptr, .data_form = .un_op },
    .{ .tag = .is_non_null_ptr, .data_form = .un_op },
    .{ .tag = .is_err, .data_form = .un_op },
    .{ .tag = .is_non_err, .data_form = .un_op },
    .{ .tag = .is_err_ptr, .data_form = .un_op },
    .{ .tag = .is_non_err_ptr, .data_form = .un_op },
    .{ .tag = .ret, .data_form = .un_op },
    .{ .tag = .ret_safe, .data_form = .un_op }, // writer: addUnOp shared with ret, Sema.zig
    .{ .tag = .ret_load, .data_form = .un_op },
    .{ .tag = .is_named_enum_value, .data_form = .un_op },
    .{ .tag = .tag_name, .data_form = .un_op },
    .{ .tag = .error_name, .data_form = .un_op },
    .{ .tag = .cmp_lt_errors_len, .data_form = .un_op },
    .{ .tag = .set_err_return_trace, .data_form = .un_op }, // writer: addUnOp, Sema.zig
    .{ .tag = .c_va_end, .data_form = .un_op },

    // bin_op
    .{ .tag = .add, .data_form = .bin_op },
    .{ .tag = .add_safe, .data_form = .bin_op },
    .{ .tag = .add_optimized, .data_form = .bin_op },
    .{ .tag = .add_wrap, .data_form = .bin_op },
    .{ .tag = .add_sat, .data_form = .bin_op },
    .{ .tag = .sub, .data_form = .bin_op },
    .{ .tag = .sub_safe, .data_form = .bin_op },
    .{ .tag = .sub_optimized, .data_form = .bin_op },
    .{ .tag = .sub_wrap, .data_form = .bin_op },
    .{ .tag = .sub_sat, .data_form = .bin_op },
    .{ .tag = .mul, .data_form = .bin_op },
    .{ .tag = .mul_safe, .data_form = .bin_op },
    .{ .tag = .mul_optimized, .data_form = .bin_op },
    .{ .tag = .mul_wrap, .data_form = .bin_op },
    .{ .tag = .mul_sat, .data_form = .bin_op },
    .{ .tag = .div_float, .data_form = .bin_op },
    .{ .tag = .div_float_optimized, .data_form = .bin_op },
    .{ .tag = .div_trunc, .data_form = .bin_op },
    .{ .tag = .div_trunc_optimized, .data_form = .bin_op },
    .{ .tag = .div_floor, .data_form = .bin_op },
    .{ .tag = .div_floor_optimized, .data_form = .bin_op },
    .{ .tag = .div_exact, .data_form = .bin_op },
    .{ .tag = .div_exact_optimized, .data_form = .bin_op },
    .{ .tag = .rem, .data_form = .bin_op },
    .{ .tag = .rem_optimized, .data_form = .bin_op },
    .{ .tag = .mod, .data_form = .bin_op },
    .{ .tag = .mod_optimized, .data_form = .bin_op },
    .{ .tag = .max, .data_form = .bin_op },
    .{ .tag = .min, .data_form = .bin_op },
    .{ .tag = .bit_and, .data_form = .bin_op },
    .{ .tag = .bit_or, .data_form = .bin_op },
    .{ .tag = .shr, .data_form = .bin_op },
    .{ .tag = .shr_exact, .data_form = .bin_op },
    .{ .tag = .shl, .data_form = .bin_op },
    .{ .tag = .shl_exact, .data_form = .bin_op },
    .{ .tag = .shl_sat, .data_form = .bin_op },
    .{ .tag = .xor, .data_form = .bin_op },
    .{ .tag = .cmp_lt, .data_form = .bin_op },
    .{ .tag = .cmp_lt_optimized, .data_form = .bin_op },
    .{ .tag = .cmp_lte, .data_form = .bin_op },
    .{ .tag = .cmp_lte_optimized, .data_form = .bin_op },
    .{ .tag = .cmp_eq, .data_form = .bin_op },
    .{ .tag = .cmp_eq_optimized, .data_form = .bin_op },
    .{ .tag = .cmp_gte, .data_form = .bin_op },
    .{ .tag = .cmp_gte_optimized, .data_form = .bin_op },
    .{ .tag = .cmp_gt, .data_form = .bin_op },
    .{ .tag = .cmp_gt_optimized, .data_form = .bin_op },
    .{ .tag = .cmp_neq, .data_form = .bin_op },
    .{ .tag = .cmp_neq_optimized, .data_form = .bin_op },
    .{ .tag = .bool_and, .data_form = .bin_op },
    .{ .tag = .bool_or, .data_form = .bin_op },
    .{ .tag = .store, .data_form = .bin_op },
    .{ .tag = .store_safe, .data_form = .bin_op },
    .{ .tag = .set_union_tag, .data_form = .bin_op },
    .{ .tag = .array_elem_val, .data_form = .bin_op },
    .{ .tag = .slice_elem_val, .data_form = .bin_op },
    .{ .tag = .ptr_elem_val, .data_form = .bin_op },
    .{ .tag = .memset, .data_form = .bin_op },
    .{ .tag = .memset_safe, .data_form = .bin_op },
    .{ .tag = .memcpy, .data_form = .bin_op },
    .{ .tag = .memmove, .data_form = .bin_op },
    .{ .tag = .atomic_store_unordered, .data_form = .bin_op },
    .{ .tag = .atomic_store_monotonic, .data_form = .bin_op },
    .{ .tag = .atomic_store_release, .data_form = .bin_op },
    .{ .tag = .atomic_store_seq_cst, .data_form = .bin_op },

    // ty
    .{ .tag = .alloc, .data_form = .ty },
    .{ .tag = .ret_ptr, .data_form = .ty },
    .{ .tag = .err_return_trace, .data_form = .ty }, // writer: addTy, Sema.zig
    .{ .tag = .c_va_start, .data_form = .ty },

    // arg
    .{ .tag = .arg, .data_form = .arg },

    // ty_op
    .{ .tag = .not, .data_form = .ty_op },
    .{ .tag = .bitcast, .data_form = .ty_op },
    .{ .tag = .clz, .data_form = .ty_op },
    .{ .tag = .ctz, .data_form = .ty_op },
    .{ .tag = .popcount, .data_form = .ty_op },
    .{ .tag = .byte_swap, .data_form = .ty_op },
    .{ .tag = .bit_reverse, .data_form = .ty_op },
    .{ .tag = .abs, .data_form = .ty_op },
    .{ .tag = .load, .data_form = .ty_op },
    .{ .tag = .fptrunc, .data_form = .ty_op },
    .{ .tag = .fpext, .data_form = .ty_op },
    .{ .tag = .intcast, .data_form = .ty_op },
    .{ .tag = .intcast_safe, .data_form = .ty_op },
    .{ .tag = .trunc, .data_form = .ty_op },
    .{ .tag = .optional_payload, .data_form = .ty_op },
    .{ .tag = .optional_payload_ptr, .data_form = .ty_op },
    .{ .tag = .optional_payload_ptr_set, .data_form = .ty_op },
    .{ .tag = .wrap_optional, .data_form = .ty_op },
    .{ .tag = .unwrap_errunion_payload, .data_form = .ty_op },
    .{ .tag = .unwrap_errunion_err, .data_form = .ty_op },
    .{ .tag = .unwrap_errunion_payload_ptr, .data_form = .ty_op },
    .{ .tag = .unwrap_errunion_err_ptr, .data_form = .ty_op },
    .{ .tag = .errunion_payload_ptr_set, .data_form = .ty_op },
    .{ .tag = .wrap_errunion_payload, .data_form = .ty_op },
    .{ .tag = .wrap_errunion_err, .data_form = .ty_op },
    .{ .tag = .struct_field_ptr_index_0, .data_form = .ty_op },
    .{ .tag = .struct_field_ptr_index_1, .data_form = .ty_op },
    .{ .tag = .struct_field_ptr_index_2, .data_form = .ty_op },
    .{ .tag = .struct_field_ptr_index_3, .data_form = .ty_op },
    .{ .tag = .get_union_tag, .data_form = .ty_op },
    .{ .tag = .slice_len, .data_form = .ty_op },
    .{ .tag = .slice_ptr, .data_form = .ty_op },
    .{ .tag = .ptr_slice_len_ptr, .data_form = .ty_op },
    .{ .tag = .ptr_slice_ptr_ptr, .data_form = .ty_op },
    .{ .tag = .array_to_slice, .data_form = .ty_op },
    .{ .tag = .int_from_float, .data_form = .ty_op },
    .{ .tag = .int_from_float_optimized, .data_form = .ty_op },
    .{ .tag = .int_from_float_safe, .data_form = .ty_op },
    .{ .tag = .int_from_float_optimized_safe, .data_form = .ty_op },
    .{ .tag = .float_from_int, .data_form = .ty_op },
    .{ .tag = .splat, .data_form = .ty_op },
    .{ .tag = .error_set_has_value, .data_form = .ty_op },
    .{ .tag = .addrspace_cast, .data_form = .ty_op },
    .{ .tag = .c_va_arg, .data_form = .ty_op },
    .{ .tag = .c_va_copy, .data_form = .ty_op },
    .{ .tag = .z_yield, .data_form = .ty_op },
    .{ .tag = .z_task, .data_form = .ty_op },

    // ty_pl
    .{ .tag = .ptr_add, .data_form = .ty_pl, .payload_form = .ty_pl_bin },
    .{ .tag = .ptr_sub, .data_form = .ty_pl, .payload_form = .ty_pl_bin },
    .{ .tag = .add_with_overflow, .data_form = .ty_pl, .payload_form = .ty_pl_bin },
    .{ .tag = .sub_with_overflow, .data_form = .ty_pl, .payload_form = .ty_pl_bin },
    .{ .tag = .mul_with_overflow, .data_form = .ty_pl, .payload_form = .ty_pl_bin },
    .{ .tag = .shl_with_overflow, .data_form = .ty_pl, .payload_form = .ty_pl_bin },
    .{ .tag = .assembly, .data_form = .ty_pl, .payload_form = .ty_pl_asm },
    .{ .tag = .block, .data_form = .ty_pl, .payload_form = .ty_pl_block },
    .{ .tag = .loop, .data_form = .ty_pl, .payload_form = .ty_pl_block },
    .{ .tag = .cmp_vector, .data_form = .ty_pl, .payload_form = .ty_pl_vector_cmp },
    .{ .tag = .cmp_vector_optimized, .data_form = .ty_pl, .payload_form = .ty_pl_vector_cmp },
    .{ .tag = .try_ptr, .data_form = .ty_pl, .payload_form = .ty_pl_try_ptr },
    .{ .tag = .try_ptr_cold, .data_form = .ty_pl, .payload_form = .ty_pl_try_ptr },
    .{ .tag = .dbg_inline_block, .data_form = .ty_pl, .payload_form = .ty_pl_dbg_inline_block },
    .{ .tag = .struct_field_ptr, .data_form = .ty_pl, .payload_form = .ty_pl_struct_field },
    .{ .tag = .struct_field_val, .data_form = .ty_pl, .payload_form = .ty_pl_struct_field },
    .{ .tag = .slice, .data_form = .ty_pl, .payload_form = .ty_pl_bin },
    .{ .tag = .slice_elem_ptr, .data_form = .ty_pl, .payload_form = .ty_pl_bin },
    .{ .tag = .ptr_elem_ptr, .data_form = .ty_pl, .payload_form = .ty_pl_bin },
    .{ .tag = .shuffle_one, .data_form = .ty_pl, .payload_form = .ty_pl_shuffle_one },
    .{ .tag = .shuffle_two, .data_form = .ty_pl, .payload_form = .ty_pl_shuffle_two },
    .{ .tag = .cmpxchg_weak, .data_form = .ty_pl, .payload_form = .ty_pl_cmpxchg },
    .{ .tag = .cmpxchg_strong, .data_form = .ty_pl, .payload_form = .ty_pl_cmpxchg },
    .{ .tag = .aggregate_init, .data_form = .ty_pl, .payload_form = .ty_pl_aggregate },
    .{ .tag = .union_init, .data_form = .ty_pl, .payload_form = .ty_pl_union_init },
    .{ .tag = .field_parent_ptr, .data_form = .ty_pl, .payload_form = .ty_pl_field_parent_ptr },
    .{ .tag = .save_err_return_trace_index, .data_form = .ty_pl },
    .{ .tag = .z_call, .data_form = .ty_pl, .payload_form = .ty_pl_z_call },
    .{ .tag = .z_spawn, .data_form = .ty_pl, .payload_form = .ty_pl_z_spawn },
    .{ .tag = .z_resume, .data_form = .ty_pl, .payload_form = .ty_pl_bin },
    .{ .tag = .z_cancel, .data_form = .ty_pl, .payload_form = .ty_pl_bin },
    .{ .tag = .z_label, .data_form = .ty_pl, .payload_form = .ty_pl_z_label },
    .{ .tag = .z_br, .data_form = .pl_op, .payload_form = .pl_op_z_br },

    // br
    .{ .tag = .br, .data_form = .br },
    .{ .tag = .switch_dispatch, .data_form = .br },

    // repeat
    .{ .tag = .repeat, .data_form = .repeat },

    // pl_op
    .{ .tag = .call, .data_form = .pl_op, .payload_form = .pl_op_call_args },
    .{ .tag = .call_always_tail, .data_form = .pl_op, .payload_form = .pl_op_call_args },
    .{ .tag = .call_never_tail, .data_form = .pl_op, .payload_form = .pl_op_call_args },
    .{ .tag = .call_never_inline, .data_form = .pl_op, .payload_form = .pl_op_call_args },
    .{ .tag = .cond_br, .data_form = .pl_op, .payload_form = .pl_op_cond_br },
    .{ .tag = .switch_br, .data_form = .pl_op, .payload_form = .pl_op_switch },
    .{ .tag = .loop_switch_br, .data_form = .pl_op, .payload_form = .pl_op_switch },
    .{ .tag = .@"try", .data_form = .pl_op, .payload_form = .pl_op_try },
    .{ .tag = .try_cold, .data_form = .pl_op, .payload_form = .pl_op_try },
    .{ .tag = .dbg_var_ptr, .data_form = .pl_op },
    .{ .tag = .dbg_var_val, .data_form = .pl_op },
    .{ .tag = .dbg_arg_inline, .data_form = .pl_op },
    .{ .tag = .dbg_param_ptr, .data_form = .pl_op },
    .{ .tag = .select, .data_form = .pl_op, .payload_form = .pl_op_bin },
    .{ .tag = .atomic_rmw, .data_form = .pl_op, .payload_form = .pl_op_atomic_rmw },
    .{ .tag = .mul_add, .data_form = .pl_op, .payload_form = .pl_op_bin },
    .{ .tag = .wasm_memory_size, .data_form = .pl_op },
    .{ .tag = .wasm_memory_grow, .data_form = .pl_op },
    .{ .tag = .work_item_id, .data_form = .pl_op },
    .{ .tag = .work_group_size, .data_form = .pl_op },
    .{ .tag = .work_group_id, .data_form = .pl_op },
    .{ .tag = .z_cond_br, .data_form = .pl_op, .payload_form = .pl_op_z_cond_br },
    .{ .tag = .z_switch_br, .data_form = .pl_op, .payload_form = .pl_op_z_switch },

    // dbg_stmt
    .{ .tag = .dbg_stmt, .data_form = .dbg_stmt },

    // atomic_load
    .{ .tag = .atomic_load, .data_form = .atomic_load },

    // prefetch
    .{ .tag = .prefetch, .data_form = .prefetch },

    // reduce
    .{ .tag = .reduce, .data_form = .reduce },
    .{ .tag = .reduce_optimized, .data_form = .reduce },

    // vector_store_elem
    .{ .tag = .vector_store_elem, .data_form = .vector_store_elem, .payload_form = .vector_store_elem_bin },

    // ty_nav
    .{ .tag = .runtime_nav_ptr, .data_form = .ty_nav },

    // inferred_alloc_comptime
    .{ .tag = .inferred_alloc_comptime, .data_form = .inferred_alloc_comptime },

    // inferred_alloc
    .{ .tag = .inferred_alloc, .data_form = .inferred_alloc },
};

/// Tag-indexed data-form table. The fill below is the only construction site: each tag must be named by
/// exactly one row, and every form must own at least one row.
const data_entries: [TagSets.count]DataForm = blk: {
    var table: [TagSets.count]DataForm = @splat(.no_op);
    var assigned: [TagSets.count]bool = @splat(false);
    for (rows) |row| {
        const idx = @intFromEnum(row.tag);
        if (assigned[idx]) {
            @compileError("tag assigned to more than one DataForm: " ++ @tagName(row.tag));
        }
        assigned[idx] = true;
        table[idx] = row.data_form;
    }
    for (assigned, 0..) |is_assigned, idx| {
        if (!is_assigned) {
            @compileError("tag has no DataForm assignment: " ++
                @tagName(@as(Air.Inst.Tag, @enumFromInt(idx))));
        }
    }
    break :blk table;
};

comptime {
    var used: [@typeInfo(DataForm).@"enum".fields.len]bool = @splat(false);
    for (rows) |row| used[@intFromEnum(row.data_form)] = true;
    for (used, 0..) |is_used, idx| {
        if (!is_used) {
            @compileError("DataForm has no tag row: " ++
                @tagName(@as(DataForm, @enumFromInt(idx))));
        }
    }
}

/// Tag-indexed payload-form table, derived from the same rows as `data_entries`. A row's
/// `payload_form` defaults to `.data`, so a tag that only carries `Data` needs no third field; a
/// fixed extra record names its form explicitly.
const payload_entries: [TagSets.count]PayloadForm = blk: {
    var table: [TagSets.count]PayloadForm = @splat(.data);
    for (rows) |row| table[@intFromEnum(row.tag)] = row.payload_form;
    break :blk table;
};

comptime {
    for (rows) |row| {
        const expected: ?DataForm = switch (row.payload_form) {
            .data => null,
            .ty_pl_bin,
            .ty_pl_vector_cmp,
            .ty_pl_struct_field,
            .ty_pl_try_ptr,
            .ty_pl_field_parent_ptr,
            .ty_pl_cmpxchg,
            .ty_pl_union_init,
            => .ty_pl,
            .pl_op_bin, .pl_op_atomic_rmw, .pl_op_call_args => .pl_op,
            .vector_store_elem_bin => .vector_store_elem,
            .ty_pl_z_spawn,
            .ty_pl_z_call,
            .ty_pl_z_label,
            .ty_pl_aggregate,
            .ty_pl_asm,
            .ty_pl_shuffle_one,
            .ty_pl_shuffle_two,
            .ty_pl_block,
            .ty_pl_dbg_inline_block,
            => .ty_pl,
            .pl_op_cond_br, .pl_op_z_cond_br, .pl_op_z_br, .pl_op_z_switch, .pl_op_try, .pl_op_switch => .pl_op,
        };
        if (expected) |expected_data_form| {
            if (row.data_form != expected_data_form) {
                @compileError("payload form " ++ @tagName(row.payload_form) ++
                    " needs DataForm " ++ @tagName(expected_data_form) ++ ": " ++ @tagName(row.tag));
            }
        }
    }
    var used: [@typeInfo(PayloadForm).@"enum".fields.len]bool = @splat(false);
    for (rows) |row| used[@intFromEnum(row.payload_form)] = true;
    for (used, 0..) |is_used, idx| {
        if (!is_used) {
            @compileError("PayloadForm has no tag row: " ++
                @tagName(@as(PayloadForm, @enumFromInt(idx))));
        }
    }
}

/// The `Air.Inst.Data` member `tag` activates.
pub fn dataForm(tag: Air.Inst.Tag) DataForm {
    return data_entries[@intFromEnum(tag)];
}

/// The payload shape `tag` carries: the `Data` member alone, or that member plus a fixed extra
/// record, a trailing Ref/mask window, a body-index window, or a switch case table. The simple
/// body forms cover `block`/`loop`, `dbg_inline_block`, `cond_br`, `try` and `try_ptr`; the switch
/// form covers `switch_br`/`loop_switch_br` including their non-operand items/ranges.
pub fn payloadForm(tag: Air.Inst.Tag) PayloadForm {
    return payload_entries[@intFromEnum(tag)];
}

test "payload forms name the extra records and windows the walk decodes" {
    try std.testing.expectEqual(PayloadForm.ty_pl_try_ptr, payloadForm(.try_ptr));
    try std.testing.expectEqual(PayloadForm.ty_pl_struct_field, payloadForm(.struct_field_ptr));
    try std.testing.expectEqual(PayloadForm.ty_pl_struct_field, payloadForm(.struct_field_val));
    try std.testing.expectEqual(PayloadForm.ty_pl_field_parent_ptr, payloadForm(.field_parent_ptr));
    try std.testing.expectEqual(PayloadForm.ty_pl_cmpxchg, payloadForm(.cmpxchg_weak));
    try std.testing.expectEqual(PayloadForm.pl_op_atomic_rmw, payloadForm(.atomic_rmw));
    try std.testing.expectEqual(PayloadForm.ty_pl_union_init, payloadForm(.union_init));
    try std.testing.expectEqual(PayloadForm.ty_pl_bin, payloadForm(.slice));
    try std.testing.expectEqual(PayloadForm.pl_op_bin, payloadForm(.select));
    try std.testing.expectEqual(PayloadForm.vector_store_elem_bin, payloadForm(.vector_store_elem));
    try std.testing.expectEqual(PayloadForm.data, payloadForm(.add));
    try std.testing.expectEqual(PayloadForm.pl_op_call_args, payloadForm(.call));
    try std.testing.expectEqual(PayloadForm.ty_pl_z_spawn, payloadForm(.z_spawn));
    try std.testing.expectEqual(PayloadForm.ty_pl_z_call, payloadForm(.z_call));
    try std.testing.expectEqual(PayloadForm.ty_pl_z_label, payloadForm(.z_label));
    try std.testing.expectEqual(PayloadForm.pl_op_z_br, payloadForm(.z_br));
    try std.testing.expectEqual(PayloadForm.pl_op_z_cond_br, payloadForm(.z_cond_br));
    try std.testing.expectEqual(PayloadForm.pl_op_z_switch, payloadForm(.z_switch_br));
    try std.testing.expectEqual(PayloadForm.ty_pl_aggregate, payloadForm(.aggregate_init));
    try std.testing.expectEqual(PayloadForm.ty_pl_asm, payloadForm(.assembly));
    try std.testing.expectEqual(PayloadForm.ty_pl_shuffle_one, payloadForm(.shuffle_one));
    try std.testing.expectEqual(PayloadForm.ty_pl_shuffle_two, payloadForm(.shuffle_two));
    try std.testing.expectEqual(PayloadForm.ty_pl_block, payloadForm(.block));
    try std.testing.expectEqual(PayloadForm.ty_pl_block, payloadForm(.loop));
    try std.testing.expectEqual(PayloadForm.ty_pl_dbg_inline_block, payloadForm(.dbg_inline_block));
    try std.testing.expectEqual(PayloadForm.pl_op_cond_br, payloadForm(.cond_br));
    try std.testing.expectEqual(PayloadForm.pl_op_try, payloadForm(.@"try"));
    try std.testing.expectEqual(PayloadForm.pl_op_switch, payloadForm(.switch_br));
    try std.testing.expectEqual(PayloadForm.pl_op_switch, payloadForm(.loop_switch_br));
}

test "every tag has a data form and every form has a tag" {
    var seen: [@typeInfo(DataForm).@"enum".fields.len]bool = @splat(false);
    for (0..@typeInfo(Air.Inst.Tag).@"enum".fields.len) |idx| {
        const form = dataForm(@enumFromInt(idx));
        seen[@intFromEnum(form)] = true;
    }
    for (seen) |used| try std.testing.expect(used);
}

test "the schema names the members the walk decodes through a tag switch" {
    try std.testing.expectEqual(DataForm.ty_pl, dataForm(.try_ptr));
    try std.testing.expectEqual(DataForm.ty_pl, dataForm(.z_label));
    try std.testing.expectEqual(DataForm.pl_op, dataForm(.z_br));
    try std.testing.expectEqual(DataForm.pl_op, dataForm(.@"try"));
    try std.testing.expectEqual(DataForm.ty_op, dataForm(.struct_field_ptr_index_0));
    try std.testing.expectEqual(DataForm.bin_op, dataForm(.atomic_store_seq_cst));
    try std.testing.expectEqual(DataForm.dbg_stmt, dataForm(.dbg_stmt));
    try std.testing.expectEqual(DataForm.no_op, dataForm(.trap));
}
