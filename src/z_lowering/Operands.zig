//! Operand traversal and replacement in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstTable = @import("./InstTable.zig");
const TagSets = @import("./TagSets.zig");
const log = FailureChannel.log;

/// What one walk is asked. `check` and `collect` are one pass over the instruction's whole operand
/// list; `find` and `replace` ask about one target.
const VisitContext = union(enum) {
    find: Air.Inst.Index,
    replace: struct { old: Air.Inst.Index, new: Air.Inst.Ref },
    // self-check assertion: verify operand reference integrity (visibility miss =
    // dangling -> ok=false; infallible: the scope is read-only, diagnostics go to log).
    check: CheckScope,
    // Enumeration: append every operand field to the list instead of answering about one
    // target, so one walk yields the instruction's whole operand list. `found` has no target to
    // answer about here and stays false.
    collect: *std.ArrayListUnmanaged(Air.Inst.Index),
};

/// One walk's answer. `ok` is the walk's verdict: in `.check`, every operand reference is
/// inside the visible set; in `.replace`, every operand was modeled and a write was
/// permitted; `.find` and `.collect` answer true because they have no integrity question.
/// `found` alone says whether the target was seen, and therefore whether a replace wrote.
const VisitResult = struct {
    ok: bool,
    found: bool,

    /// The identity of `merge`: a walk that has refused nothing and seen nothing yet.
    const clean: VisitResult = .{ .ok = true, .found = false };

    /// The verdict of two walks of the same instruction. Both halves have to hold, and
    /// either walk may have seen the target, so the combination is spelled once here: a
    /// new arm cannot invert half of it while the other arms keep the old conjunction.
    fn merge(lhs: VisitResult, rhs: VisitResult) VisitResult {
        return .{ .ok = lhs.ok and rhs.ok, .found = lhs.found or rhs.found };
    }
};

/// Operand-integrity scope of a `.check` walk. The emit-order audit walks containers in the
/// order they are laid down, so it fills a set as it goes; the emitted body answers the same
/// question from its own structure, because a set holding every definition visible in a block
/// costs one entry per block and per instruction.
const CheckScope = union(enum) {
    set: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    visibility: *const DefinitionVisibility,

    /// `sema` answers the one AIR fact the visibility scope needs: whether the definition's own
    /// tag is a label. The set scope ignores it.
    fn contains(scope: CheckScope, sema: *const Sema, idx: Air.Inst.Index) bool {
        return switch (scope) {
            .set => |set| set.contains(idx),
            .visibility => |visibility| visibility.contains(AirView.tagOf(sema, idx), idx),
        };
    }
};

/// Operand visitor over `Air.Inst.Ref` (rewrite uses, collect them, answer cross-block checks).
/// Design: layer-1 walks a tag's declared `Air.Inst.Data` member and enumerates that member's
/// `Ref` fields by reflection, so an operand field cannot be skipped or invented; layer-2
/// handles per-tag extras containing Refs; anything unknown returns ok=false (callers skip
/// the function, preserving the baseline). `ok=false` is a verdict about the program's shape and
/// nothing else: the one failure here that is not a shape -- an allocation while collecting
/// operands -- leaves on the error channel as `error.OutOfMemory`, so a caller worded for "this tag
/// is unmodeled" never reports a memory failure as a construct it cannot read.
/// Constraints: no AIR-table appends inside visit (slice-stability assumption); Ref comparison
/// always passes the toIndex guard (interned refs of types/consts auto-excluded,
/// preventing crosstalk).
/// The declared member is the one hand-maintained link: its `Ref` fields are the operand
/// fields, `Index` fields name containers (`br.block_inst`, `repeat.loop_inst`), and plain
/// integers are payloads (extra-array offsets, lengths, widths).
/// The walker is parameterized by `access` so one arm list serves both instances. The read-only
/// instance never *offers* a writable address: `writableRef` and `writableExtra` prune to null at
/// comptime, and a `.replace` ctx arriving with null fails loudly in `visitOperand` instead of
/// silently skipping the write. That is a gate this file keeps, not type safety:
/// `MultiArrayList.items` takes the header by value and `ArrayListUnmanaged.items` is a `[]T`
/// field, so a `*const Sema` still hands out mutable slices of both AIR tables. Every operand write
/// must therefore be taken from those two suppliers; an arm that indexes `air_extra` itself writes
/// unchecked.
fn OperandWalker(comptime access: enum { read_only, writable }) type {
    const read_only = access == .read_only;
    const SemaPtr = if (read_only) *const Sema else *Sema;

    return struct {
        sema: SemaPtr,

        /// Mutable-address supplier for replace writes (const side prunes to null).
        fn writableRef(_: *@This(), ptr: anytype) ?*Air.Inst.Ref {
            if (read_only) return null;
            return ptr;
        }

        fn writableExtra(_: *@This(), ptr: anytype) ?*Air.Inst.Ref {
            if (read_only) return null;
            return @ptrCast(ptr);
        }

        fn visitOperand(
            walker: *@This(),
            value_ref: Air.Inst.Ref,
            ptr: ?*Air.Inst.Ref,
            ctx: VisitContext,
        ) Zcu.SemaError!VisitResult {
            // `.none` is a legal operand value (see the `.z_spawn` arm): it names no instruction, so
            // every visit mode treats it as nothing to read. `toIndex` asserts instead.
            const operand_inst = value_ref.toIndexAllowNone() orelse return .{ .ok = true, .found = false };
            switch (ctx) {
                .find => |target| return .{ .ok = true, .found = operand_inst == target },
                .check => |scope| {
                    if (scope.contains(walker.sema, operand_inst)) return .{ .ok = true, .found = false };
                    // Index only: the index is what the caller follows up on. `scope.contains`
                    // reads this operand's tag (the visibility scope has no Sema, so the caller
                    // supplies it to separate a label from a value in the use's own block), and
                    // that read is in bounds because every operand index names an AIR
                    // instruction; it is not evidence that the definition is visible, so the log
                    // line does not name it.
                    log.debug("self-check: dangling-operand inst=%{d}", .{operand_inst});
                    return .{ .ok = false, .found = false };
                },
                .collect => |list| {
                    // A failed allocation is the environment's, not the program's: it goes up the error
                    // channel so the caller reports out-of-memory. Folding it into `ok = false` would
                    // hand it to wording that says this construct cannot be read, and the two callers
                    // that answer an unreadable instruction by aborting would turn a malloc failure
                    // into an ICE. A fixed operand buffer is not the alternative: it would bound the
                    // walk's reach and start dropping operands silently.
                    try list.append(walker.sema.gpa, operand_inst);
                    return .{ .ok = true, .found = false };
                },
                .replace => |replacement| {
                    if (operand_inst != replacement.old) return .{ .ok = true, .found = false };
                    const dest_ptr = ptr orelse {
                        log.debug("self-check: replace-on-read-only-walker inst=%{d}", .{operand_inst});
                        return .{ .ok = false, .found = false };
                    };
                    dest_ptr.* = replacement.new;
                    return .{ .ok = true, .found = true };
                },
            }
        }

        /// Visit `count` consecutive `air_extra` words beginning at `start` as `Ref`s: the single
        /// place a ref window is indexed, so the writable-pointer convention stays with
        /// `writableExtra` and every window has the same `(start, count)` shape. Every caller proves
        /// the window (`AirView.assertExtraWindowFits`) before it hands the pair over; this helper
        /// only walks the words it was given. The lockstep gate reads that shape, so a new arm must
        /// hand its window over here rather than index the table itself.
        fn visitRefs(
            walker: *@This(),
            start: usize,
            count: usize,
            ctx: VisitContext,
        ) Zcu.SemaError!VisitResult {
            var outcome = VisitResult.clean;
            for (0..count) |k| {
                const ref_ptr = &walker.sema.air_extra.items[start + k];
                outcome = outcome.merge(try walker.visitOperand(
                    @as(Air.Inst.Ref, @enumFromInt(ref_ptr.*)),
                    walker.writableExtra(ref_ptr),
                    ctx,
                ));
            }
            return outcome;
        }

        /// Visit a fixed extra record's operands: `Header` is the `Air` struct the tag's payload
        /// activates, so both the window this proves and the number of words it walks come from that
        /// declaration instead of from a literal at the arm. The run is the record's *leading* `Ref`
        /// fields (`leadingRefCount`), which is where these records keep every operand; a record
        /// that interleaves a payload word (`Air.UnionInit`) spells its own arm.
        fn visitFixedRefs(
            walker: *@This(),
            inst: Air.Inst.Index,
            payload: u32,
            comptime Header: type,
            ctx: VisitContext,
        ) Zcu.SemaError!VisitResult {
            AirView.assertExtraWindowFits(walker.sema, inst, payload, AirView.headerWordCount(Header));
            return walker.visitRefs(payload, leadingRefCount(Header), ctx);
        }

        /// Walk the value operands of a `Data` member: the member's `Ref` fields are its operand
        /// slots and nothing else. `Index` fields name containers, plain integers are payloads
        /// (extra-array offsets, lengths, widths), and type-typed Refs decode to null in `visitOperand`,
        /// so enumerating the fields reflectively cannot skip an operand or invent one. Members
        /// without operand fields (void, `Type`, InternPool indexes) answer themselves.
        fn visitMemberOperands(walker: *@This(), member_ptr: anytype, ctx: VisitContext) Zcu.SemaError!VisitResult {
            const Member = @TypeOf(member_ptr.*);
            if (Member == Air.Inst.Ref) {
                return walker.visitOperand(member_ptr.*, walker.writableRef(member_ptr), ctx);
            }
            var outcome = VisitResult.clean;
            switch (@typeInfo(Member)) {
                .@"struct" => |struct_info| {
                    inline for (struct_info.fields) |field| {
                        if (field.type != Air.Inst.Ref) continue;
                        const field_ptr = &@field(member_ptr.*, field.name);
                        outcome = outcome.merge(try walker.visitOperand(field_ptr.*, walker.writableRef(field_ptr), ctx));
                    }
                },
                else => {},
            }
            return outcome;
        }

        fn visitExtra(walker: *@This(), inst: Air.Inst.Index, tag: Air.Inst.Tag, payload: u32, ctx: VisitContext) Zcu.SemaError!VisitResult {
            const items = walker.sema.air_extra.items;
            const start: usize = payload;
            switch (tag) {
                // Bin shape {lhs, rhs} (ty_pl family is the TyPlBin group; pl_op family is
                // select/mul_add). vector_store_elem's payload is the same Bin (its vector_ptr
                // rides the member).
                .slice,
                .slice_elem_ptr,
                .ptr_elem_ptr,
                .ptr_add,
                .ptr_sub,
                .add_with_overflow,
                .sub_with_overflow,
                .mul_with_overflow,
                .shl_with_overflow,
                .select,
                .mul_add,
                .z_resume,
                .z_cancel,
                .vector_store_elem,
                => return walker.visitFixedRefs(inst, payload, Air.Bin, ctx),
                // cmp_vector's payload is VectorCmp {lhs, rhs, op}: the two operands are its
                // leading fields, and the scalar tail belongs to the record, so the window this
                // proves is the whole record instead of a two-word prefix shared with Bin.
                .cmp_vector,
                .cmp_vector_optimized,
                => return walker.visitFixedRefs(inst, payload, Air.VectorCmp, ctx),
                // UnionInit spells {field_index: u32, init: Ref}: its reference is the second
                // word, so this record's operand is not a leading field.
                .union_init => {
                    AirView.assertExtraWindowFits(walker.sema, inst, start, AirView.headerWordCount(Air.UnionInit));
                    const extra_ptr = &items[payload + 1];
                    return walker.visitOperand(@as(Air.Inst.Ref, @enumFromInt(extra_ptr.*)), walker.writableExtra(extra_ptr), ctx);
                },
                // TryPtr extra (try_ptr): the operand is the leading ptr field; the trailing
                // body is an index table, skipped.
                .try_ptr, .try_ptr_cold => return walker.visitFixedRefs(inst, payload, Air.TryPtr, ctx),
                .struct_field_ptr, .struct_field_val => return walker.visitFixedRefs(inst, payload, Air.StructField, ctx),
                .field_parent_ptr => return walker.visitFixedRefs(inst, payload, Air.FieldParentPtr, ctx),
                // ptr, expected and new are the leading references; `flags` closes the record.
                .cmpxchg_weak, .cmpxchg_strong => return walker.visitFixedRefs(inst, payload, Air.Cmpxchg, ctx),
                .atomic_rmw => return walker.visitFixedRefs(inst, payload, Air.AtomicRmw, ctx),
                .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                    const call_extra = AirView.headerOf(walker.sema, Air.Call, inst, payload);
                    const args_len: usize = call_extra.data.args_len;
                    AirView.assertExtraWindowFits(walker.sema, inst, call_extra.end, args_len);
                    return walker.visitRefs(call_extra.end, args_len, ctx);
                },
                // z_spawn = ZSpawn{allocator, first_call, allocation, ctx_value, init_fn, init_args_len}
                // plus the init arguments trailing the struct: the record's five Refs are its leading
                // fields, so `visitFixedRefs` walks them and proves the window from the declaration;
                // the init table is counted by the word behind them. `init_fn` is a function value,
                // which `visitOperand` reads as nothing to read, and `ctx_value` is `.none` whenever
                // the context declares `init` (the pass builds the field by calling `init_fn`, not
                // from a value), so `.none` must stay a legal input here. The trailing init arguments
                // are references as well, and the layout walk runs before the spawn expansion: a
                // local or a call result handed to a child that way has to be visible to the
                // promotion and spill analyses, or a value read across a suspension would be left in
                // stack storage that does not survive it.
                .z_spawn => {
                    const spawn_extra = AirView.headerOf(walker.sema, Air.ZSpawn, inst, payload);
                    const init_args_len: usize = spawn_extra.data.init_args_len;
                    AirView.assertExtraWindowFits(walker.sema, inst, spawn_extra.end, init_args_len);
                    var outcome = try walker.visitFixedRefs(inst, payload, Air.ZSpawn, ctx);
                    outcome = outcome.merge(try walker.visitRefs(
                        spawn_extra.end,
                        init_args_len,
                        ctx,
                    ));
                    return outcome;
                },
                // No Ref extra (bodies are index lists/u32/strings/types, safely ignored).
                .block,
                .dbg_inline_block,
                .loop,
                .cond_br,
                .@"try",
                .try_cold,
                .dbg_var_ptr,
                .dbg_var_val,
                .dbg_arg_inline,
                => return .{ .ok = true, .found = false },
                // Uncovered (with Ref extra or unknown): conservatively skip the function.
                else => return .{ .ok = false, .found = false },
            }
        }

        /// Visit the argument table of the call a `zcall` z instruction owns. The inner call is cut
        /// out of the block flow, so it is not a body member and has no node of its own: no body scan
        /// reaches its arguments, and the z instruction stands in for it without duplicating a ref
        /// (the args stay in the inner table). Kept out of `visit`, which answers for one instruction's
        /// own payload: the z instruction's payload holds an index, not the operands, so a scan that has to
        /// see the call site's arguments asks for them here (`walk`).
        ///
        /// The inner call's callee is deliberately not visited: `CallSite.decode` resolves it with
        /// `resolveValue` and refuses anything that is not a function value, so the callee is an
        /// interned ref, which `visitOperand` reads as nothing to read in all four modes.
        fn visitCallArgs(walker: *@This(), z_inst: Air.Inst.Index, ctx: VisitContext) Zcu.SemaError!VisitResult {
            const tags = walker.sema.air_instructions.items(.tag);
            if (tags[@intFromEnum(z_inst)] != .z_call) return .{ .ok = true, .found = false };
            const payload = walker.sema.air_instructions.items(.data)[@intFromEnum(z_inst)].ty_pl.payload;
            const inner_call_inst = AirView.headerOf(walker.sema, Air.ZCall, z_inst, payload).data.inner_call;
            const inner_tag = tags[@intFromEnum(inner_call_inst)];
            switch (inner_tag) {
                .call, .call_always_tail, .call_never_tail, .call_never_inline => {},
                else => return .{ .ok = true, .found = false },
            }
            const inner_payload = walker.sema.air_instructions.items(.data)[@intFromEnum(inner_call_inst)].pl_op.payload;
            return walker.visitExtra(inner_call_inst, inner_tag, inner_payload, ctx);
        }

        /// Walk one instruction's own payload. Most callers need `walk`, which also reaches the
        /// argument table a `z_call` keeps on its inner call. This entry stays private so that the
        /// public payload-only spelling below is the one external callers have to choose by name.
        fn visit(walker: *@This(), idx: Air.Inst.Index, ctx: VisitContext) Zcu.SemaError!VisitResult {
            const sema = walker.sema;
            const tags = sema.air_instructions.items(.tag);
            const datas = sema.air_instructions.items(.data);
            const tag = tags[@intFromEnum(idx)];
            // tag switch: variant membership follows print.zig grouping (miscategorization =
            // bad decoding; better to leak into else and skip).
            switch (tag) {
                // un_op (print writeUnOp group): single value operand.
                .is_null,
                .is_non_null,
                .is_null_ptr,
                .is_non_null_ptr,
                .is_err,
                .is_non_err,
                .is_err_ptr,
                .is_non_err_ptr,
                .ret,
                .ret_safe,
                .ret_load,
                .is_named_enum_value,
                .tag_name,
                .error_name,
                .sqrt,
                .sin,
                .cos,
                .tan,
                .exp,
                .exp2,
                .log,
                .log2,
                .log10,
                .floor,
                .ceil,
                .round,
                .trunc_float,
                .neg,
                .neg_optimized,
                .cmp_lt_errors_len,
                .set_err_return_trace,
                .c_va_end,
                => return walker.visitMemberOperands(&datas[@intFromEnum(idx)].un_op, ctx),
                // bin_op (print writeBinOp group): dual value operands.
                .add,
                .add_optimized,
                .add_safe,
                .add_wrap,
                .add_sat,
                .sub,
                .sub_optimized,
                .sub_safe,
                .sub_wrap,
                .sub_sat,
                .mul,
                .mul_optimized,
                .mul_safe,
                .mul_wrap,
                .mul_sat,
                .div_float,
                .div_trunc,
                .div_floor,
                .div_exact,
                .rem,
                .mod,
                .bit_and,
                .bit_or,
                .xor,
                .cmp_lt,
                .cmp_lte,
                .cmp_eq,
                .cmp_gte,
                .cmp_gt,
                .cmp_neq,
                .bool_and,
                .bool_or,
                .store,
                .store_safe,
                .array_elem_val,
                // Atomic stores share the bin shape (Sema's storePtr2 calls addBinOp for every
                // store tag: lhs = pointer, rhs = value). Missing them left the operands unmodeled
                // (ok = false), and the leaf's crossing scan treats that as a refusal, so a zfn
                // holding one atomic store kept its z instruction and only the codegen backstop fired
                // (as in the yield-family case `atomic-store-cross`).
                .atomic_store_unordered,
                .atomic_store_monotonic,
                .atomic_store_release,
                .atomic_store_seq_cst,
                .slice_elem_val,
                .ptr_elem_val,
                .shl,
                .shl_exact,
                .shl_sat,
                .shr,
                .shr_exact,
                .set_union_tag,
                .min,
                .max,
                .div_float_optimized,
                .div_trunc_optimized,
                .div_floor_optimized,
                .div_exact_optimized,
                .rem_optimized,
                .mod_optimized,
                .cmp_lt_optimized,
                .cmp_lte_optimized,
                .cmp_eq_optimized,
                .cmp_gte_optimized,
                .cmp_gt_optimized,
                .cmp_neq_optimized,
                .memcpy,
                .memmove,
                .memset,
                .memset_safe,
                => return walker.visitMemberOperands(&datas[@intFromEnum(idx)].bin_op, ctx),
                // ty_pl + Ref array (aggregate_init): the elements are the extra table, one Ref
                // each, counted by the aggregate type (struct fields / array / vector len; see
                // InternPool.aggregateTypeLen). Struct literals land here, so leaving it to the
                // unknown-tag fall-through would reject every function that builds an aggregate.
                .aggregate_init => {
                    const ty_pl = datas[@intFromEnum(idx)].ty_pl;
                    const agg_ty = ty_pl.ty.toType();
                    const elem_count: usize = @intCast(agg_ty.arrayLen(sema.pt.zcu));
                    AirView.assertExtraWindowFits(sema, idx, ty_pl.payload, elem_count);
                    return walker.visitRefs(ty_pl.payload, elem_count, ctx);
                },
                // ty_op (print writeTyOp group + z_yield family): swap only the operand (type
                // crosstalk on ty handled by the toIndex guard).
                .not,
                .bitcast,
                .load,
                .fptrunc,
                .fpext,
                .intcast,
                .intcast_safe,
                .trunc,
                .optional_payload,
                .optional_payload_ptr,
                .optional_payload_ptr_set,
                .errunion_payload_ptr_set,
                .wrap_optional,
                .unwrap_errunion_payload,
                .unwrap_errunion_err,
                .unwrap_errunion_payload_ptr,
                .unwrap_errunion_err_ptr,
                .wrap_errunion_payload,
                .wrap_errunion_err,
                .slice_ptr,
                .slice_len,
                .ptr_slice_len_ptr,
                .ptr_slice_ptr_ptr,
                .struct_field_ptr_index_0,
                .struct_field_ptr_index_1,
                .struct_field_ptr_index_2,
                .struct_field_ptr_index_3,
                .array_to_slice,
                .float_from_int,
                .splat,
                .int_from_float,
                .int_from_float_optimized,
                .int_from_float_safe,
                .int_from_float_optimized_safe,
                .get_union_tag,
                .clz,
                .ctz,
                .popcount,
                .byte_swap,
                .bit_reverse,
                .abs,
                .error_set_has_value,
                .addrspace_cast,
                .c_va_arg,
                .c_va_copy,
                .z_yield,
                .z_task,
                => return walker.visitMemberOperands(&datas[@intFromEnum(idx)].ty_op, ctx),
                // Members with no value operand (no_op, ty, arg, dbg_stmt, repeat, ty_nav,
                // inferred_alloc*): the type slots decode to null and the rest are indexes or
                // payloads (arg.zir_param_index, repeat.loop_inst, dbg_stmt.line/column).
                .trap,
                .breakpoint,
                .dbg_empty_stmt,
                .unreach,
                .ret_addr,
                .frame_addr,
                .save_err_return_trace_index,
                .alloc,
                .ret_ptr,
                .err_return_trace,
                .c_va_start,
                .arg,
                .dbg_stmt,
                .repeat,
                .inferred_alloc,
                .inferred_alloc_comptime,
                .runtime_nav_ptr,
                .z_label,
                // z_br payload is a pure id (ZLabel alias), no value references.
                .z_br,
                => return .{ .ok = true, .found = false },
                // br and switch_dispatch: swap only the operand. `block_inst` names a container by
                // index (a branch target, or the switch a dispatch returns to), so the walk reads
                // exactly the operand member; `visitMemberOperands` skips that field because only
                // `Air.Inst.Ref` members are visited and `block_inst` is an `Air.Inst.Index`.
                .br, .switch_dispatch => return walker.visitMemberOperands(&datas[@intFromEnum(idx)].br, ctx),
                // pl_op + no Ref extra: the operand member holds only the value reference.
                .cond_br,
                .@"try",
                .try_cold,
                .dbg_var_ptr,
                .dbg_var_val,
                .dbg_arg_inline,
                .wasm_memory_grow,
                // z_cond_br's ZCondBr payload holds two label numbers and the prong hints of
                // the branch it replaces, so the operand is still its only reference.
                .z_cond_br,
                => return walker.visitMemberOperands(&datas[@intFromEnum(idx)].pl_op, ctx),
                // ty_pl + TryPtr extra (try_ptr): the member holds no Refs (type + payload
                // index); the operand lives in extra (TryPtr.ptr). The trailing body is an
                // index table, skipped - see visitExtra.
                .try_ptr, .try_ptr_cold => return walker.visitExtra(idx, tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
                // pl_op + switch extra: swap only the operand (the tested value is the true
                // reference); skip all of extra - hints are u32 bags, items/ranges are
                // comptime constants (toIndex always null, swapping harmless but pointless),
                // bodies are index tables (flat scan covers each). Swapping the match table by
                // mistake = silent miscompile, so explicitly skipped.
                .switch_br, .loop_switch_br => return walker.visitMemberOperands(&datas[@intFromEnum(idx)].pl_op, ctx),
                // pl_op + Bin extra: operand + lhs/rhs.
                .select, .mul_add => {
                    const member_result = try walker.visitMemberOperands(&datas[@intFromEnum(idx)].pl_op, ctx);
                    const extra_result = try walker.visitExtra(idx, tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                    return member_result.merge(extra_result);
                },
                // asm: the Ref operands live in the extra record (output pointers first, then input
                // values), so the generic "no Ref extra" arm would leave the operands unmodeled and
                // the callers read that as a refusal (the same class of gap as the atomic store
                // above). Walk the Ref table by hand: the clobber value is an interned constant and
                // the source strings follow the Refs, so only the leading outputs_len + inputs_len
                // entries are references.
                .assembly => {
                    const ty_pl = datas[@intFromEnum(idx)].ty_pl;
                    const asm_extra = AirView.headerOf(sema, Air.Asm, idx, ty_pl.payload);
                    const ref_count: usize = @as(usize, asm_extra.data.flags.outputs_len) +
                        asm_extra.data.inputs_len;
                    AirView.assertExtraWindowFits(sema, idx, asm_extra.end, ref_count);
                    return walker.visitRefs(asm_extra.end, ref_count, ctx);
                },
                // pl_op+AtomicRmw extra: member operand + extra.operand.
                .atomic_rmw => {
                    const member_result = try walker.visitMemberOperands(&datas[@intFromEnum(idx)].pl_op, ctx);
                    const extra_result = try walker.visitExtra(idx, tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                    return member_result.merge(extra_result);
                },
                // pl_op + Call extra: func (member operand) + args table.
                .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                    const member_result = try walker.visitMemberOperands(&datas[@intFromEnum(idx)].pl_op, ctx);
                    const extra_result = try walker.visitExtra(idx, tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                    return member_result.merge(extra_result);
                },
                // ty_pl + no Ref extra (index bodies/u32): safely ignored.
                .block,
                .dbg_inline_block,
                .loop,
                => return .{ .ok = true, .found = false },
                // ty_pl + z z instruction:
                // zcall = ZCall{args_len, inner_call, cleanup_off, cleanup_len}, where `inner_call`
                // is the inner `.call`'s instruction index (an `Index`, not a `Ref`): Sema cuts that
                // call out of the block flow, so no body owns it and callee + args stay in its own
                // argument table, walked by `visitCallArgs` right after this arm returns. The z
                // instruction owns no operand of its own here; the cleanup words name an
                // `air_extra` body that the site's cancel arm enters.
                .z_call => return .{ .ok = true, .found = false },
                // z_spawn = ZSpawn{allocator, first_call, allocation, ctx_value, init_fn, init_args_len} plus
                // the init arguments trailing that struct: the decode lives in `visitExtra`, where the
                // walk lockstep gate pins its five Ref offsets against the declaration, and this arm
                // only hands the payload over. A field reorder or an argument-count change now fails that gate
                // instead of silently dropping an operand.
                .z_spawn => return walker.visitExtra(idx, tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
                // ty_pl + Bin extra (TyPlBin group + z dual channel): lhs/rhs.
                .slice,
                .slice_elem_ptr,
                .ptr_elem_ptr,
                .ptr_add,
                .ptr_sub,
                .add_with_overflow,
                .sub_with_overflow,
                .mul_with_overflow,
                .shl_with_overflow,
                .z_resume,
                .z_cancel,
                => return walker.visitExtra(idx, tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
                // ty_pl + misc Ref extra (1-3 slots each, see visitExtra): handle per tag.
                .struct_field_ptr,
                .struct_field_val,
                .union_init,
                .field_parent_ptr,
                .cmpxchg_weak,
                .cmpxchg_strong,
                .cmp_vector,
                .cmp_vector_optimized,
                => return walker.visitExtra(idx, tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
                // Independent variants: atomic_load/prefetch/reduce/vector_store_elem.
                .atomic_load => return walker.visitMemberOperands(&datas[@intFromEnum(idx)].atomic_load, ctx),
                .prefetch => return walker.visitMemberOperands(&datas[@intFromEnum(idx)].prefetch, ctx),
                .reduce, .reduce_optimized => return walker.visitMemberOperands(&datas[@intFromEnum(idx)].reduce, ctx),
                .vector_store_elem => {
                    const member_result = try walker.visitMemberOperands(&datas[@intFromEnum(idx)].vector_store_elem, ctx);
                    const extra_result = try walker.visitExtra(idx, tag, datas[@intFromEnum(idx)].vector_store_elem.payload, ctx);
                    return member_result.merge(extra_result);
                },
                // shuffle_one / shuffle_two: the mask is a plain u32 table (ShuffleOneMask /
                // ShuffleTwoMask), never Refs, and the runtime operands follow it right after; the mask
                // length is the result vector's element count. The payload and the length are u32, so
                // widen before adding them: the addition that locates the operands must not wrap before
                // the window check sees it. Skipping these two tags made every body that shuffles a
                // runtime vector refused at alloc-rewrite, because `visit` answers for every instruction
                // it is handed, not only for the ones holding the searched ref.
                .shuffle_one => {
                    const ty_pl = datas[@intFromEnum(idx)].ty_pl;
                    const mask_len: usize = @as(usize, ty_pl.ty.toType().vectorLen(sema.pt.zcu));
                    const start: usize = ty_pl.payload;
                    AirView.assertExtraWindowFits(sema, idx, start, mask_len);
                    AirView.assertExtraWindowFits(sema, idx, start + mask_len, 1);
                    const operand_ptr = &sema.air_extra.items[start + mask_len];
                    return walker.visitOperand(@enumFromInt(operand_ptr.*), walker.writableExtra(operand_ptr), ctx);
                },
                .shuffle_two => {
                    const ty_pl = datas[@intFromEnum(idx)].ty_pl;
                    const mask_len: usize = @as(usize, ty_pl.ty.toType().vectorLen(sema.pt.zcu));
                    const start: usize = ty_pl.payload;
                    AirView.assertExtraWindowFits(sema, idx, start, mask_len);
                    AirView.assertExtraWindowFits(sema, idx, start + mask_len, 2);
                    const a_ptr = &sema.air_extra.items[start + mask_len];
                    const b_ptr = &sema.air_extra.items[start + mask_len + 1];
                    const a_result = try walker.visitOperand(@enumFromInt(a_ptr.*), walker.writableExtra(a_ptr), ctx);
                    const b_result = try walker.visitOperand(@enumFromInt(b_ptr.*), walker.writableExtra(b_ptr), ctx);
                    return a_result.merge(b_result);
                },
                // The fault happens at the shuffle itself on its first execution, not after a
                // suspend, so the shape stays rejected; a matching body without a shuffle runs fine.
                // Uncovered: no arm claims this tag, so the walk cannot say which of its words are
                // references. The rewrite walks read that as "cannot rewrite" and refuse the
                // function, recording the tag as a shape failure whose wording `walkUnsupportedWording`
                // owns; the walk lockstep gate keeps this set equal to the acknowledged unsupported
                // set, so a tag that arrives here without a wording fails loudly there.
                // Skipping the function is the baseline-safe direction; coverage grows with probes.
                else => return .{ .ok = false, .found = false },
            }
        }

        /// Public spelling of the payload-only walk. Use it only when the caller already sweeps
        /// every AIR instruction (and therefore visits a `z_call`'s inner call itself) or when the
        /// body cannot hold a frontend z instruction; otherwise use `walk`.
        pub fn visitOwnPayload(walker: *@This(), idx: Air.Inst.Index, ctx: VisitContext) Zcu.SemaError!VisitResult {
            return walker.visit(idx, ctx);
        }
    };
}

/// How many `Air.Inst.Ref` fields an extra record declares before its first payload word. The
/// records the walk hands to `visitFixedRefs` (`Air.Bin`, `Air.Cmpxchg`, `Air.StructField`,
/// `Air.ZSpawn`, ...) declare every reference first, so their operands are a prefix and no arm has to
/// restate a count next to the declaration that already fixes it. A record that interleaves a scalar
/// stops the count at that field, and its arm spells the offsets out (as `union_init` does).
fn leadingRefCount(comptime Header: type) usize {
    var count: usize = 0;
    inline for (@typeInfo(Header).@"struct".fields) |field| {
        if (field.type != Air.Inst.Ref) break;
        count += 1;
    }
    return count;
}

/// The rewrite instance: `.replace` may write an operand, through the addresses the suppliers hand
/// `visitOperand`. The other three contexts behave exactly as they do for `ReadOnlyWalker`.
pub const WritableWalker = OperandWalker(.writable);

/// The read-only instance: find, collect and check all answer about operand fields without writing
/// one, so they take the walker whose writable-address suppliers prune to null at comptime. A
/// replace added to one of them fails loudly in `visitOperand` (it arrives with no address) rather
/// than skipping the write.
pub const ReadOnlyWalker = OperandWalker(.read_only);

/// The `Air.Inst.Data` fields the operand reflection in `visitMemberOperands` cannot reach, named as
/// "member.field". The list exists to be reported by the build-time check below.
const UnenumeratedFieldReport = struct {
    items: [16][]const u8 = undefined,
    len: usize = 0,

    fn add(self: *UnenumeratedFieldReport, path: []const u8) void {
        // `add` only runs at comptime (the caller is a `comptime` block), so overflow can fail the
        // build. Returning instead would turn the capacity into a silent cap: a field past it would
        // simply stop being reported, and a check that covers less would read as complete.
        if (self.len >= self.items.len) {
            @compileError("UnenumeratedFieldReport is full: raise the capacity");
        }
        self.items[self.len] = path;
        self.len += 1;
    }
};

/// `Air.Inst.Index` fields name containers instead of operands, so `visitMemberOperands` skips them on
/// purpose. Each one is listed in `entries` with the code that reads it: a field the rules cannot
/// reach is the same missed operand problem, and listing a new one is the moment to decide how it is
/// read.
const BodyContainerFields = struct {
    const entries = [_]struct { member: []const u8, field: []const u8, reader: []const u8 }{
        .{ .member = "br", .field = "block_inst", .reader = "EmissionOrder.record, checkEmitOrder" },
        .{ .member = "repeat", .field = "loop_inst", .reader = "checkEmitOrder" },
    };

    fn isNamed(comptime member: []const u8, comptime field: []const u8) bool {
        inline for (entries) |named| {
            if (comptime std.mem.eql(u8, named.member, member) and std.mem.eql(u8, named.field, field)) {
                return true;
            }
        }
        return false;
    }
};

/// Whether `T` holds `Needle` anywhere inside it. The kind list is exhaustive on purpose: a kind
/// this version does not know stops the build, where the decision belongs, instead of being walked
/// past as "holds nothing".
fn typeMentions(comptime T: type, comptime Needle: type) bool {
    if (T == Needle) return true;
    return switch (@typeInfo(T)) {
        .@"struct" => |info| blk: {
            inline for (info.fields) |field| {
                if (typeMentions(field.type, Needle)) break :blk true;
            }
            break :blk false;
        },
        .@"union" => |info| blk: {
            inline for (info.fields) |field| {
                if (typeMentions(field.type, Needle)) break :blk true;
            }
            break :blk false;
        },
        .array => |info| typeMentions(info.child, Needle),
        .vector => |info| typeMentions(info.child, Needle),
        .optional => |info| typeMentions(info.child, Needle),
        .pointer => |info| typeMentions(info.child, Needle),
        .error_union => |info| typeMentions(info.error_set, Needle) or typeMentions(info.payload, Needle),
        .int, .float, .bool, .void, .noreturn, .null, .undefined, .comptime_int, .comptime_float, .@"enum", .@"fn", .enum_literal, .error_set, .type, .@"opaque", .frame, .@"anyframe" => false,
    };
}

/// Collect the fields of one `Air.Inst.Data` member that the operand walk cannot reach. The walk
/// reaches a member that is a `Ref` itself and, for a member that is a struct, the fields whose
/// type is exactly `Air.Inst.Ref`; everything else holding a reference is invisible to it, and the
/// walk's answer is what the promotion and liveness rules decide on. A reference nested below a
/// struct field is the case that would otherwise slip through silently: no rule would see the
/// operand and the local would keep its stack placement across a suspension.
fn collectUnenumerated(
    comptime member: []const u8,
    comptime Member: type,
    report: *UnenumeratedFieldReport,
) void {
    if (Member == Air.Inst.Ref) return;
    switch (@typeInfo(Member)) {
        .@"struct" => |info| {
            inline for (info.fields) |field| {
                if (field.type == Air.Inst.Ref) continue;
                const path = comptime std.fmt.comptimePrint("{s}.{s}", .{ member, field.name });
                if (typeMentions(field.type, Air.Inst.Ref)) {
                    report.add(path);
                    continue;
                }
                if (field.type == Air.Inst.Index) {
                    if (!BodyContainerFields.isNamed(member, field.name)) report.add(path);
                    continue;
                }
                if (typeMentions(field.type, Air.Inst.Index)) report.add(path);
            }
        },
        else => {
            if (typeMentions(Member, Air.Inst.Ref) or typeMentions(Member, Air.Inst.Index)) {
                report.add(comptime std.fmt.comptimePrint("{s}", .{member}));
            }
        },
    }
}

comptime {
    var report: UnenumeratedFieldReport = .{};
    for (@typeInfo(Air.Inst.Data).@"union".fields) |member| {
        collectUnenumerated(member.name, member.type, &report);
    }
    if (report.len != 0) {
        @compileError("Air.Inst.Data field the operand walk cannot reach: " ++ report.items[0]);
    }
}

/// Byte count of an `Air.Inst.Data` payload. Every member of that union fits in these bytes, which the
/// comptime check below pins; in safety builds the compiler appends a secret tag after the payload, so
/// a scan bounded only by the value's size would reach bytes no member uses. Those bytes are the tag's,
/// they hold values that have nothing to do with the instruction, and they exist only in safety builds
/// -- which is why the cross-check below is bounded by the payload rather than by the value's size.
/// Payloads longer than the union live in `air_extra`, where the visitor's own paths are the only
/// reader. Being inside the payload is not enough on its own: a tag activates one member of the
/// union, and the bytes outside that member belong to whatever instruction used this slot before, so
/// the reference scans read the window `PayloadWindow.of` returns rather than these bytes.
/// The table is indexed by tag value, and `Air.Inst.Tag` must stay dense for that (checked below).
const PayloadWindow = struct {
    /// The full payload every tag's member fits inside. The `Air.Inst.Data` union stores no member
    /// wider than this, asserted by the comptime block below.
    const bytes: usize = 8;

    /// Tags whose `Air.Inst.Data` member is narrower than the payload window. A scan that reads the whole
    /// payload instead reaches bytes the instruction never wrote - the reused instruction array still
    /// holds another instruction's payload there, and a leftover can decode as a live reference, which
    /// is indistinguishable from a member the operand walk does not enumerate. The member is the tag's
    /// own statement in `Air.zig` ("Uses the `X` field."), and `work/tools/gates/check-air-data-lockstep.py`
    /// re-derives this list from that file, compares it with the member the operand walk consults, and
    /// fails when either drifts. A tag missing here keeps the full window, so an upstream tag this table
    /// has not been taught cannot narrow a scan. Undocumented tags adjudicated by reading the
    /// writer live in `code_cited` below.
    const narrow = [_]struct { tag: Air.Inst.Tag, member: []const u8 }{
        .{ .tag = .repeat, .member = "repeat" },
        .{ .tag = .ret_addr, .member = "no_op" },
        .{ .tag = .frame_addr, .member = "no_op" },
        .{ .tag = .alloc, .member = "ty" },
        .{ .tag = .ret_ptr, .member = "ty" },
        .{ .tag = .c_va_start, .member = "ty" },
        .{ .tag = .sqrt, .member = "un_op" },
        .{ .tag = .sin, .member = "un_op" },
        .{ .tag = .cos, .member = "un_op" },
        .{ .tag = .tan, .member = "un_op" },
        .{ .tag = .exp, .member = "un_op" },
        .{ .tag = .exp2, .member = "un_op" },
        .{ .tag = .log, .member = "un_op" },
        .{ .tag = .log2, .member = "un_op" },
        .{ .tag = .log10, .member = "un_op" },
        .{ .tag = .floor, .member = "un_op" },
        .{ .tag = .ceil, .member = "un_op" },
        .{ .tag = .round, .member = "un_op" },
        .{ .tag = .trunc_float, .member = "un_op" },
        .{ .tag = .neg, .member = "un_op" },
        .{ .tag = .is_null, .member = "un_op" },
        .{ .tag = .is_non_null, .member = "un_op" },
        .{ .tag = .is_null_ptr, .member = "un_op" },
        .{ .tag = .is_non_null_ptr, .member = "un_op" },
        .{ .tag = .is_err, .member = "un_op" },
        .{ .tag = .is_non_err, .member = "un_op" },
        .{ .tag = .is_err_ptr, .member = "un_op" },
        .{ .tag = .is_non_err_ptr, .member = "un_op" },
        .{ .tag = .ret, .member = "un_op" },
        .{ .tag = .ret_load, .member = "un_op" },
        .{ .tag = .is_named_enum_value, .member = "un_op" },
        .{ .tag = .tag_name, .member = "un_op" },
        .{ .tag = .error_name, .member = "un_op" },
        .{ .tag = .cmp_lt_errors_len, .member = "un_op" },
        .{ .tag = .c_va_end, .member = "un_op" },
    };

    /// Tags Air.zig leaves undocumented, adjudicated by reading the writer instead of the docs
    /// (all 44 undocumented tags read 2026-09-23; 8 narrow, 36 exactly the full payload and
    /// needing no row). Each row cites its construction site; the gate pins the rows (narrow
    /// member, still undocumented, writer-site comment present, present walker arm agrees).
    /// A writer change needs a re-audit of the cited site.
    const code_cited = [_]struct { tag: Air.Inst.Tag, member: []const u8 }{
        .{ .tag = .breakpoint, .member = "no_op" }, // writer: addNoOp, Sema.zig
        .{ .tag = .trap, .member = "no_op" }, // writer: addNoOp, Sema.zig
        .{ .tag = .unreach, .member = "no_op" }, // writer: addNoOp, Sema.zig
        .{ .tag = .dbg_empty_stmt, .member = "no_op" }, // writer: addNoOp, Sema.zig
        .{ .tag = .neg_optimized, .member = "un_op" }, // writer: addUnOp shared with neg, Sema.zig
        .{ .tag = .ret_safe, .member = "un_op" }, // writer: addUnOp shared with ret, Sema.zig
        .{ .tag = .set_err_return_trace, .member = "un_op" }, // writer: addUnOp, Sema.zig
        .{ .tag = .err_return_trace, .member = "ty" }, // writer: addTy, Sema.zig
    };

    /// Payload window the reference scans may read per tag: the size of the member the tag activates,
    /// taken from reflection rather than from a copied number, and the full payload for every tag the
    /// narrow list does not name. The two lists must stay disjoint (a tag in both would have its
    /// window silently overwritten here); `work/tools/gates/check-air-data-lockstep.py` rejects that
    /// case, so this table does not re-check it.
    const table = blk: {
        var windows: [TagSets.count]u8 = @splat(@intCast(bytes));
        for (narrow) |narrow_row| {
            windows[@intFromEnum(narrow_row.tag)] = @intCast(@sizeOf(@FieldType(Air.Inst.Data, narrow_row.member)));
        }
        for (code_cited) |cited| {
            windows[@intFromEnum(cited.tag)] = @intCast(@sizeOf(@FieldType(Air.Inst.Data, cited.member)));
        }
        break :blk windows;
    };

    /// Payload bytes the reference scans may read for `tag`, clamped to the bytes the union stores.
    fn of(tag: Air.Inst.Tag, available: usize) usize {
        return @min(available, table[@intFromEnum(tag)]);
    }
};

comptime {
    // The window table is indexed by tag value, so a sparse upstream enum would index out of bounds.
    // The member count itself is pinned by the tag-set audit above, which stops the build on a tag
    // `Air.Inst.Tag` gains upstream.
    for (@typeInfo(Air.Inst.Tag).@"enum".fields, 0..) |tag_field, i| {
        if (tag_field.value != i) {
            @compileError("Air.Inst.Tag is not dense: the payload window table indexes by tag value");
        }
    }
}

comptime {
    for (@typeInfo(Air.Inst.Data).@"union".fields) |field| {
        if (@sizeOf(field.type) > PayloadWindow.bytes) {
            @compileError("an Air.Inst.Data member is larger than the reference cross-check's bound");
        }
    }
}

/// One naturally aligned word that decodes as a live instruction reference. Both the
/// target-specific probes and the whole-body scan read through one location vocabulary, so the
/// Data window and the schema's extra windows cannot disagree about what `payload_offset` means.
const PayloadRef = struct {
    location: InstView.PayloadLocation,
    target: Air.Inst.Index,
};

const PayloadRefIterator = struct {
    bytes: []const u8,
    live_count: u32,
    offset: usize = 0,

    fn next(iterator: *PayloadRefIterator) ?PayloadRef {
        // A `Ref` field sits at a multiple of its own alignment: every `Air.Inst.Data` member is an
        // ordinary struct or scalar, and none is packed or declared `align(1)`. Walking every byte
        // would accept a match stitched from the tail of one field and the head of the next, which
        // is what a loop with many locals produced once its AIR was built for ReleaseFast.
        while (iterator.offset + @sizeOf(Air.Inst.Ref) <= iterator.bytes.len) {
            const at = iterator.offset;
            iterator.offset += @alignOf(Air.Inst.Ref);
            const raw = std.mem.bytesToValue(u32, iterator.bytes[at..][0..@sizeOf(Air.Inst.Ref)]);
            const target = @as(Air.Inst.Ref, @enumFromInt(raw)).toIndexAllowNone() orelse continue;
            if (@intFromEnum(target) >= iterator.live_count) continue;
            return .{
                .location = .{ .source = .data, .offset = @intCast(at / @sizeOf(u32)) },
                .target = target,
            };
        }
        return null;
    }
};

/// Words of `user`'s Data member that decode as references to live instructions. The window is the
/// one `PayloadWindow.of` allows for the tag, so the scan never reaches padding, a safety tag or a
/// byte the active member does not write. The extra half is `InstView.forEachExtraOperandRef`.
fn payloadRefs(sema: *const Sema, user: Air.Inst.Index, live_count: u32) PayloadRefIterator {
    const data = &sema.air_instructions.items(.data)[@intFromEnum(user)];
    const bytes: []const u8 = std.mem.asBytes(data);
    return .{
        .bytes = bytes[0..PayloadWindow.of(AirView.tagOf(sema, user), bytes.len)],
        .live_count = live_count,
    };
}

/// Locate the payload word whose `Ref` encoding names `target`, and answer its source and word
/// offset (the values `reportMissedRef` prints), or null when the payload names no live instruction
/// equal to `target`. A hit means the word decodes as such a reference; it does not prove that the
/// word is an operand field the walk enumerates. Callers therefore use it only after a walk miss and
/// take their conservative action there (keep the local in the frame, refuse the body), so a hit
/// never admits a placement.
///
/// Reachability: the whole-body counterpart is `scanMissedRefs`, which records flags and refuses
/// every flagged instruction inside a walked body. Callers check the flag first because this probe
/// is target-specific and can reach flagged material outside the walked bodies.
pub fn findRefPayloadOffset(
    sema: *const Sema,
    user: Air.Inst.Index,
    target: Air.Inst.Index,
) !?InstView.PayloadLocation {
    const live_count: u32 = @intCast(sema.air_instructions.len);
    var refs = payloadRefs(sema, user, live_count);
    while (refs.next()) |candidate| {
        if (candidate.target == target) return candidate.location;
    }
    var finder: FindRefContext = .{ .target = target };
    try InstView.forEachExtraOperandRef(sema, user, live_count, &finder, FindRefContext.record);
    return finder.found;
}

const FindRefContext = struct {
    target: Air.Inst.Index,
    found: ?InstView.PayloadLocation = null,

    fn record(self: *FindRefContext, target: Air.Inst.Index, location: InstView.PayloadLocation) !void {
        if (self.found == null and target == self.target) self.found = location;
    }
};

/// One payload word that names a target from a caller's set. Private because every caller takes it
/// from `findPayloadRefIn`'s return value and reads the fields; naming the type adds an export
/// with no external user.
const PayloadHit = struct {
    target: Air.Inst.Index,
    /// Source and word offset from the start of that source, as `reportMissedRef` prints them.
    location: InstView.PayloadLocation,
};

fn FindPayloadRefInContext(comptime Targets: type) type {
    return struct {
        targets: Targets,
        reported: []const Air.Inst.Index,
        found: ?PayloadHit = null,

        fn record(
            self: *@This(),
            target: Air.Inst.Index,
            location: InstView.PayloadLocation,
        ) !void {
            if (self.found != null) return;
            if (!self.targets.contains(target)) return;
            if (std.mem.indexOfScalar(Air.Inst.Index, self.reported, target) != null) return;
            self.found = .{ .target = target, .location = location };
        }
    };
}

/// The first payload word of `user` that decodes as a reference to a live instruction in `targets`.
/// One scan answers the whole set, which is what a rewrite over several replaced instructions needs:
/// probing per target re-scans the same windows once per target. `findRefPayloadOffset` is the
/// single-target form and `scanMissedRefs` the whole-body one. `targets` is anything that answers
/// `contains(Air.Inst.Index) bool` for the sets the pass already keeps (a hash map keyed by target).
///
/// A hit says the word decodes as such a reference, not that the walk enumerates it as an operand:
/// the caller compares it against the walk's answer and refuses on the difference, exactly as the
/// single-target probe's callers do.
///
/// `reported` names the targets the caller's walk already answered for at this instruction. A word
/// naming one of them is a reference the rewrite reached, not a blind spot, so it is skipped -- and
/// the filter has to live here rather than at the first hit: a payload naming two targets, one the
/// walk reports and one it does not, would otherwise answer the reported one and hide the other.
pub fn findPayloadRefIn(
    sema: *const Sema,
    user: Air.Inst.Index,
    targets: anytype,
    reported: []const Air.Inst.Index,
) !?PayloadHit {
    const live_count: u32 = @intCast(sema.air_instructions.len);
    var refs = payloadRefs(sema, user, live_count);
    while (refs.next()) |candidate| {
        if (!targets.contains(candidate.target)) continue;
        if (std.mem.indexOfScalar(Air.Inst.Index, reported, candidate.target) != null) continue;
        return .{ .target = candidate.target, .location = candidate.location };
    }
    const Context = FindPayloadRefInContext(@TypeOf(targets));
    var finder: Context = .{ .targets = targets, .reported = reported };
    try InstView.forEachExtraOperandRef(sema, user, live_count, &finder, Context.record);
    return finder.found;
}

/// Report a reference the operand walk did not enumerate. The walk's answer is what the promotion,
/// liveness and spill rules decide on, so a hit is an internal invariant break: the caller takes its
/// conservative action on the same hit, and this reports it. The level is `err` rather than `warn`
/// because the compiler's own log level is `.err` in a ReleaseSmall build, where a warning is
/// dropped; staying quiet about a break is the one outcome this family of checks exists to prevent.
pub fn reportMissedRef(
    sema: *const Sema,
    user: Air.Inst.Index,
    target: Air.Inst.Index,
    location: InstView.PayloadLocation,
) void {
    log.err("operand-walk-miss: use_inst={d} use_tag={s} target_inst={d} payload_kind={s} payload_offset={d}", .{
        @intFromEnum(user),
        @tagName(AirView.tagOf(sema, user)),
        @intFromEnum(target),
        @tagName(location.source),
        location.offset,
    });
}

const MissedRefScan = struct {
    sema: *const Sema,
    user: Air.Inst.Index,
    walker: *ReadOnlyWalker,
    flags: []bool,
    inst_idx: usize,

    fn record(
        self: *MissedRefScan,
        user: Air.Inst.Index,
        target: Air.Inst.Index,
        location: InstView.PayloadLocation,
    ) Zcu.SemaError!void {
        const found = try walk(self.walker, user, .{ .find = target });
        if (!found.ok or found.found) return;
        self.flags[self.inst_idx] = true;
        reportMissedRef(self.sema, user, target, location);
    }

    fn recordExtra(
        self: *MissedRefScan,
        target: Air.Inst.Index,
        location: InstView.PayloadLocation,
    ) Zcu.SemaError!void {
        try self.record(self.user, target, location);
    }
};

/// One read-only pass over the instructions, flagging the ones whose payload names a reference the
/// operand walk does not report. The Data member and the schema's extra operand windows supply only
/// words that decode as live instruction references; asking the walk about each candidate is what
/// marks a real miss, since an interned type, a switch item or a body index never reaches the
/// candidate filter. The two checking families read the walk's answer as a check, so a flagged
/// instruction makes that check unsound and they refuse instead of trusting it.
pub fn scanMissedRefs(sema: *const Sema, gpa: std.mem.Allocator) Zcu.SemaError![]bool {
    const live_count: u32 = @intCast(sema.air_instructions.len);
    const missed_ref_flags = try gpa.alloc(bool, live_count);
    errdefer gpa.free(missed_ref_flags);
    @memset(missed_ref_flags, false);
    var walker: ReadOnlyWalker = .{ .sema = sema };
    for (0..live_count) |inst_idx| {
        const user: Air.Inst.Index = @enumFromInt(inst_idx);
        var scan: MissedRefScan = .{
            .sema = sema,
            .user = user,
            .walker = &walker,
            .flags = missed_ref_flags,
            .inst_idx = inst_idx,
        };
        var refs = payloadRefs(sema, user, live_count);
        while (refs.next()) |candidate| {
            try scan.record(user, candidate.target, candidate.location);
        }
        try InstView.forEachExtraOperandRef(sema, user, live_count, &scan, MissedRefScan.recordExtra);
    }
    return missed_ref_flags;
}

/// Walk `user`'s operands under `ctx` (find, replace, check, collect), the argument table of the
/// call a `z_call` owns included. The flat path reads a call site's operands from the call its z
/// instruction owns, so a value that reaches one has to be visible here; `visitOwnPayload` stops
/// at the z instruction because it answers for that instruction's own payload (see
/// `visitCallArgs`), so this walk asks twice.
/// Choosing between the two is a correctness decision: two checks over the same body have to ask
/// the same question. Use `visitOwnPayload` only when the caller already sweeps every AIR
/// instruction (the inner call is then visited on its own) or when the body cannot hold a frontend
/// z instruction; otherwise a `z_call` argument is a use that only `walk` reports.
/// The find, check and collect call sites hand this the read-only instance: they answer about
/// operand fields and never rewrite one.
pub fn walk(walker: anytype, user: Air.Inst.Index, ctx: VisitContext) Zcu.SemaError!VisitResult {
    const direct = try walker.visit(user, ctx);
    if (!direct.ok) return direct;
    const args = try walker.visitCallArgs(user, ctx);
    return direct.merge(args);
}

/// Answers "is the definition this operand names visible at this use" for one laid-down body. A
/// definition is visible when its block dominates the use's block, or when it sits earlier in the
/// use's own block; labels are values only across blocks, so an earlier label in the same block
/// names no definition. A use in a block no path from the entry reaches answers `true` for every
/// definition outside its own block: such a block falls out of the entry's paths either way.
/// The answer is a pure function of the tables below plus the definition's own tag, which the caller
/// supplies: the tag is the only fact that has to be read out of the AIR, and passing it keeps this
/// structure testable without a `Sema`.
/// The caller owns the tables and their shared shape: `block_of_pos`, `enter`, `exit` and
/// `reachable` are indexed by block and all `block_count` long, and every position `pos_of` answers
/// lies below `block_of_pos.len`. `contains` indexes them directly, so a table of the wrong length
/// is an out-of-bounds read rather than a wrong verdict; nothing here can check it.
pub const DefinitionVisibility = struct {
    /// Laid-down position of every body instruction; anything else reads as absent.
    pos_of: *const InstTable,
    block_of_pos: []const u32,
    /// Dominator-tree preorder intervals (`dominatorIntervals`); an unreachable block keeps the
    /// sentinel, so no interval test can match it.
    enter: []const u32,
    exit: []const u32,
    reachable: *const std.DynamicBitSetUnmanaged,
    /// The use being checked. The caller moves these per instruction, which is why they are fields
    /// rather than arguments to `contains`.
    at_block: u32,
    at_pos: u32,

    /// Whether definition `inst` (whose tag is `def_tag`) is visible at the current use.
    pub fn contains(visibility: DefinitionVisibility, def_tag: Air.Inst.Tag, inst: Air.Inst.Index) bool {
        const pos = visibility.pos_of.get(inst) orelse return false;
        const def_block = visibility.block_of_pos[pos];
        if (def_block == visibility.at_block) {
            if (pos >= visibility.at_pos) return false;
            return def_tag != .z_label;
        }
        if (!visibility.reachable.isSet(visibility.at_block)) return true;
        if (!visibility.reachable.isSet(def_block)) return false;
        return visibility.enter[def_block] <= visibility.enter[visibility.at_block] and
            visibility.exit[visibility.at_block] <= visibility.exit[def_block];
    }
};

test "the operand walk reports a reference nested below a struct field" {
    const Nested = struct { inner: struct { operand: Air.Inst.Ref } };
    const violations = comptime count: {
        var report: UnenumeratedFieldReport = .{};
        collectUnenumerated("nested", Nested, &report);
        break :count report.len;
    };
    try std.testing.expectEqual(@as(usize, 1), violations);
}

test "the reference scan window follows the tag's own payload member" {
    // `repeat` writes four bytes (`loop_inst`), so a scan reading the whole payload reads four bytes
    // this instruction never wrote, and a leftover there can decode as a live reference. The window
    // has to come from the tag; the lockstep gate in `work/tools/gates/check-air-data-lockstep.py`
    // re-derives the narrow list from `Air.zig` and fails when it drifts.
    try std.testing.expectEqual(@as(usize, 4), PayloadWindow.of(.repeat, PayloadWindow.bytes));
    try std.testing.expectEqual(@as(usize, 0), PayloadWindow.of(.ret_addr, PayloadWindow.bytes));
    try std.testing.expectEqual(@as(usize, 4), PayloadWindow.of(.sqrt, PayloadWindow.bytes));
    try std.testing.expectEqual(@as(usize, 8), PayloadWindow.of(.br, PayloadWindow.bytes));
    try std.testing.expectEqual(@as(usize, 8), PayloadWindow.of(.add, PayloadWindow.bytes));
}

test "the reference probe reads schema extra windows" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    const target: Air.Inst.Index = @enumFromInt(0);
    const encoded_ref: u32 = (1 << 31) | @intFromEnum(target);
    // TryPtr { ptr = target, body_len = 0 }: the only reference is in extra, so a Data-only
    // probe would answer null and the caller would miss the leftover.
    try sema.air_extra.appendSlice(gpa, &.{ encoded_ref, 0 });
    try sema.air_instructions.append(gpa, .{ .tag = .try_ptr, .data = .{ .ty_pl = .{
        .ty = @enumFromInt(5),
        .payload = 0,
    } } });

    try std.testing.expectEqual(
        InstView.PayloadLocation{ .source = .extra, .offset = 0 },
        (try findRefPayloadOffset(&sema, target, target)).?,
    );

    var targets: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer targets.deinit(gpa);
    try targets.put(gpa, target, {});
    const hit = (try findPayloadRefIn(&sema, target, &targets, &.{})).?;
    try std.testing.expectEqual(target, hit.target);
    try std.testing.expectEqual(InstView.PayloadLocation{ .source = .extra, .offset = 0 }, hit.location);
}

test "the extra audit skips uninitialized body slots" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // Sema reserves an unlabeled block before its payload exists. `scanMissedRefs` walks the slot,
    // and the typed extra decode must not read the uninitialized Data union merely to discover the
    // block has no operand windows.
    try sema.air_instructions.append(gpa, .{ .tag = .block, .data = undefined });
    const flags = try scanMissedRefs(&sema, gpa);
    defer gpa.free(flags);
    try std.testing.expectEqual(@as(usize, 1), flags.len);
    try std.testing.expect(!flags[0]);
}

test "the narrow window table names each tag once and stays inside the payload" {
    var seen: [TagSets.count]bool = @splat(false);
    for (PayloadWindow.narrow) |narrow| {
        try std.testing.expect(!seen[@intFromEnum(narrow.tag)]);
        seen[@intFromEnum(narrow.tag)] = true;
        const window = PayloadWindow.of(narrow.tag, PayloadWindow.bytes);
        try std.testing.expect(window < PayloadWindow.bytes);
    }
}

test "definition visibility answers dominance, block order and the label exception" {
    const gpa = std.testing.allocator;
    // Two positions in each of four blocks: 0 and 1 in block 0, 2 and 3 in block 1, 4 and 5 in
    // block 2, 6 and 7 in block 3. Blocks 0..2 are reachable and form a dominator chain (0 -> 1 ->
    // 2, so each block dominates the ones behind it); block 3 is unreachable, and it keeps the
    // sentinel intervals an unreachable block gets, which `contains` must never compare.
    var pos_of: InstTable = .{};
    defer pos_of.deinit(gpa);
    const position_count = 8;
    try pos_of.reset(gpa, position_count);
    for (0..position_count) |position| pos_of.set(@enumFromInt(position), @intCast(position), "test-visibility-pos");
    const block_of_pos = [_]u32{ 0, 0, 1, 1, 2, 2, 3, 3 };
    const no_interval = std.math.maxInt(u32);
    const enter = [_]u32{ 0, 1, 2, no_interval };
    const exit = [_]u32{ 2, 2, 2, no_interval };
    var reachable = try std.DynamicBitSetUnmanaged.initEmpty(gpa, 4);
    defer reachable.deinit(gpa);
    reachable.set(0);
    reachable.set(1);
    reachable.set(2);

    var visibility: DefinitionVisibility = .{
        .pos_of = &pos_of,
        .block_of_pos = &block_of_pos,
        .enter = &enter,
        .exit = &exit,
        .reachable = &reachable,
        .at_block = 1,
        .at_pos = 3,
    };

    // A dominating definition is visible wherever it sits in its own block; a definition in a block
    // that does not dominate the use is not, however early it was laid down.
    try std.testing.expect(visibility.contains(.add, @enumFromInt(0)));
    try std.testing.expect(visibility.contains(.add, @enumFromInt(2)));
    try std.testing.expect(!visibility.contains(.add, @enumFromInt(4)));
    // Same block: earlier is visible, its own position and anything later are not, and an earlier
    // label names a position rather than a value.
    try std.testing.expect(visibility.contains(.z_label, @enumFromInt(0)));
    try std.testing.expect(!visibility.contains(.add, @enumFromInt(3)));
    try std.testing.expect(!visibility.contains(.z_label, @enumFromInt(2)));
    // The chain answers transitively: block 1 dominates block 2, so a definition there reaches a use
    // two blocks away and one in block 2 does not reach back.
    var deeper = visibility;
    deeper.at_block = 2;
    deeper.at_pos = 4;
    try std.testing.expect(deeper.contains(.add, @enumFromInt(3)));
    try std.testing.expect(!deeper.contains(.add, @enumFromInt(5)));
    // A use in the unreachable block accepts every definition outside itself -- and it answers that
    // from `reachable`, before the interval test, whose sentinel would reject block 0's exit.
    var unreachable_use = deeper;
    unreachable_use.at_block = 3;
    unreachable_use.at_pos = 6;
    try std.testing.expect(unreachable_use.contains(.add, @enumFromInt(0)));
    try std.testing.expect(!unreachable_use.contains(.add, @enumFromInt(7)));
    // A definition the caller never laid down (an index past the table) is invisible everywhere.
    try std.testing.expect(!visibility.contains(.add, @enumFromInt(position_count)));
}
