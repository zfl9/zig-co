//! Operand traversal and replacement in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstSchema = @import("./InstSchema.zig");
const InstView = @import("./InstView.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstTable = @import("./InstTable.zig");
const log = FailureChannel.log;

/// What one walk is asked of an instruction's operand list. The mode is a compile-time parameter
/// so every entry point carries only the answer its caller consumes: `find` and `replace` answer
/// whether the target was seen; `check` answers whether every operand is visible in the check
/// scope; `collect` appends the operand list and answers nothing, leaving allocation failure on
/// the error channel. Only `WritableWalker` exposes `replace`, so a read-only walk cannot ask for
/// a write.
const Mode = enum { find, replace, check, collect };

const ReplaceRequest = struct { old: Air.Inst.Index, new: Air.Inst.Ref };

fn Context(comptime mode: Mode) type {
    return switch (mode) {
        .find => Air.Inst.Index,
        .replace => ReplaceRequest,
        .check => CheckScope,
        .collect => *std.ArrayListUnmanaged(Air.Inst.Index),
    };
}

/// Collect has no verdict to combine; its accumulator is an empty record so the traversal stays
/// one generic arm list without exposing a bool to callers.
const CollectDone = struct {};

fn Result(comptime mode: Mode) type {
    return switch (mode) {
        .collect => CollectDone,
        .find, .replace, .check => bool,
    };
}

/// The identity of `merge` for one mode: a check has refused nothing yet; a find/replace has not
/// seen the target; collect has nothing to combine. `check` combines with `and`, `find`/`replace`
/// with `or`, so a new traversal arm cannot invert one half while the other arms keep the old
/// conjunction.
fn identity(comptime mode: Mode) Result(mode) {
    return switch (mode) {
        .check => true,
        .find, .replace => false,
        .collect => CollectDone{},
    };
}

fn merge(comptime mode: Mode, lhs: Result(mode), rhs: Result(mode)) Result(mode) {
    return switch (mode) {
        .check => lhs and rhs,
        .find, .replace => lhs or rhs,
        .collect => CollectDone{},
    };
}

/// Operand-integrity scope of a check walk. The emit-order audit walks containers in the
/// order they are laid down, so it fills a set as it goes; the emitted body answers the same
/// question from its own structure, because a set holding every definition visible in a block
/// costs one entry per block and per instruction.
const CheckScope = union(enum) {
    set: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    visibility: *const DefinitionVisibility,

    fn contains(scope: CheckScope, idx: Air.Inst.Index) bool {
        return switch (scope) {
            .set => |set| set.contains(idx),
            .visibility => |visibility| visibility.contains(idx),
        };
    }
};

/// Operand visitor over `Air.Inst.Ref` (rewrite uses, collect them, answer cross-block checks).
/// Design: layer-1 walks the `Air.Inst.Data` member the schema names and enumerates that member's
/// `Ref` fields by reflection, so an operand field cannot be skipped or invented; layer-2 walks the
/// extra words the schema's payload form names, each arm proving its window against the declaration
/// it decodes. Both halves key on the schema, so no tag is refused: a builtin whose writer leaves
/// the operand slot `.none` reads as nothing to visit (an over-read would only keep a value live
/// longer), and a tag that reuses a form adds no arm here. The only mode that can answer false is
/// a check walk finding an operand outside its visibility scope; a failed allocation while
/// collecting operands belongs to the environment, so it leaves on the error channel as
/// `error.OutOfMemory` instead of being reported as the program's shape.
/// Constraints: no AIR-table appends inside visit (slice-stability assumption); Ref comparison
/// always passes the toIndex guard (interned refs of types/consts auto-excluded,
/// preventing crosstalk).
/// The declared member's `Ref` fields are the operand fields, `Index` fields name containers
/// (`br.block_inst`, `repeat.loop_inst`), and plain integers are payloads (extra-array offsets,
/// lengths, widths). Which member is active, and which extra shape follows it, comes from
/// `InstSchema`; the walk keeps no tag directory of its own, so a new tag that reuses a form is a
/// schema row and nothing here changes.
/// The walker is parameterized by `access` so one arm list serves both instances. The rewrite
/// entry points are exposed only on `WritableWalker`; `ReadOnlyWalker` has no replace method, so
/// a write cannot be requested through the read-only instance. Every operand write goes through
/// `visitExtraOperand`/`visitRefOperand`, the two places that hand out a slot address.
fn OperandWalker(comptime access: enum { read_only, writable }) type {
    const read_only = access == .read_only;
    const SemaPtr = if (read_only) *const Sema else *Sema;

    return struct {
        sema: SemaPtr,

        /// Visit one operand slot. `ptr` is the address of the slot and is read only by replace;
        /// the other modes pass an empty tuple and never touch it.
        fn visitOperand(
            walker: *@This(),
            value_ref: Air.Inst.Ref,
            ptr: anytype,
            comptime mode: Mode,
            ctx: Context(mode),
        ) Zcu.SemaError!Result(mode) {
            // `.none` is a legal operand value (see the `.z_spawn` arm): it names no instruction, so
            // every visit mode treats it as nothing to read. `toIndex` asserts instead.
            const operand_inst = value_ref.toIndexAllowNone() orelse return identity(mode);
            switch (mode) {
                .find => return operand_inst == ctx,
                .check => {
                    if (ctx.contains(operand_inst)) return true;
                    // Index only: the index is what the caller follows up on. It is in bounds
                    // because every operand index names an AIR instruction; it is not evidence
                    // that the definition is visible, so the log line does not name it.
                    log.debug("operand-walk: dangling-operand inst=%{d}", .{operand_inst});
                    return false;
                },
                .collect => {
                    // A failed allocation is the environment's, not the program's: it goes up the error
                    // channel so the caller reports out-of-memory instead of an unreadable instruction.
                    try ctx.append(walker.sema.gpa, operand_inst);
                    return CollectDone{};
                },
                .replace => {
                    if (read_only) @compileError("read-only walker cannot replace operands");
                    if (operand_inst != ctx.old) return false;
                    const dest_ptr: *Air.Inst.Ref = ptr;
                    dest_ptr.* = ctx.new;
                    return true;
                },
            }
        }

        /// Visit one operand stored in a `Data` member field. Only replace hands its address to
        /// `visitOperand`; the other modes pass an empty tuple so the read-only side never exposes
        /// a writable slot.
        fn visitRefOperand(
            walker: *@This(),
            value_ref: Air.Inst.Ref,
            ptr: anytype,
            comptime mode: Mode,
            ctx: Context(mode),
        ) Zcu.SemaError!Result(mode) {
            if (mode == .replace) {
                if (read_only) @compileError("read-only walker cannot replace operands");
                return walker.visitOperand(value_ref, @as(*Air.Inst.Ref, ptr), mode, ctx);
            }
            return walker.visitOperand(value_ref, {}, mode, ctx);
        }

        /// Visit one operand stored as a raw u32 word in `air_extra`. The word is always read as a
        /// `Ref`; only replace casts its address to a writable slot.
        fn visitExtraOperand(
            walker: *@This(),
            extra_ptr: *u32,
            comptime mode: Mode,
            ctx: Context(mode),
        ) Zcu.SemaError!Result(mode) {
            const value_ref: Air.Inst.Ref = @enumFromInt(extra_ptr.*);
            if (mode == .replace) {
                if (read_only) @compileError("read-only walker cannot replace operands");
                const dest_ptr: *Air.Inst.Ref = @ptrCast(extra_ptr);
                return walker.visitOperand(value_ref, dest_ptr, mode, ctx);
            }
            return walker.visitOperand(value_ref, {}, mode, ctx);
        }

        /// Visit `count` consecutive `air_extra` words beginning at `start` as `Ref`s: the single
        /// place a ref window is indexed, so every window has the same `(start, count)` shape.
        /// Every caller proves the window (`AirView.assertExtraWindowFits`) before it hands the
        /// pair over; this helper only walks the words it was given. The lockstep gate reads that
        /// shape, so a new arm must hand its window over here rather than index the table itself.
        fn visitRefs(
            walker: *@This(),
            start: usize,
            count: usize,
            comptime mode: Mode,
            ctx: Context(mode),
        ) Zcu.SemaError!Result(mode) {
            var outcome = identity(mode);
            for (0..count) |k| {
                const ref_ptr = &walker.sema.air_extra.items[start + k];
                outcome = merge(mode, outcome, try walker.visitExtraOperand(ref_ptr, mode, ctx));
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
            comptime mode: Mode,
            ctx: Context(mode),
        ) Zcu.SemaError!Result(mode) {
            AirView.assertExtraWindowFits(walker.sema, inst, payload, AirView.headerWordCount(Header));
            return walker.visitRefs(payload, leadingRefCount(Header), mode, ctx);
        }

        /// Walk the value operands of a `Data` member: the member's `Ref` fields are its operand
        /// slots and nothing else. `Index` fields name containers, plain integers are payloads
        /// (extra-array offsets, lengths, widths), and type-typed Refs decode to null in `visitOperand`,
        /// so enumerating the fields reflectively cannot skip an operand or invent one. Members
        /// without operand fields (void, `Type`, InternPool indexes) answer themselves.
        fn visitMemberOperands(
            walker: *@This(),
            member_ptr: anytype,
            comptime mode: Mode,
            ctx: Context(mode),
        ) Zcu.SemaError!Result(mode) {
            const Member = @TypeOf(member_ptr.*);
            if (Member == Air.Inst.Ref) {
                return walker.visitRefOperand(member_ptr.*, member_ptr, mode, ctx);
            }
            var outcome = identity(mode);
            switch (@typeInfo(Member)) {
                .@"struct" => |struct_info| {
                    inline for (struct_info.fields) |field| {
                        if (field.type != Air.Inst.Ref) continue;
                        const field_ptr = &@field(member_ptr.*, field.name);
                        outcome = merge(mode, outcome, try walker.visitRefOperand(field_ptr.*, field_ptr, mode, ctx));
                    }
                },
                else => {},
            }
            return outcome;
        }

        /// The extra half of a payload: the words the schema's payload form says follow the
        /// member. The switch keys on the form, never on the tag, so a tag that reuses a form adds
        /// no arm here; each arm proves its window against the declaration it names and walks
        /// exactly that window, which keeps `visitFixedRefs`/`visitRefs` the only indexing sites.
        fn visitExtraHalf(
            walker: *@This(),
            idx: Air.Inst.Index,
            form: InstSchema.PayloadForm,
            comptime mode: Mode,
            ctx: Context(mode),
        ) Zcu.SemaError!Result(mode) {
            switch (form) {
                // The whole payload is the member; `visitDataHalf` answered for it.
                .data => return identity(mode),
                // Bin shape {lhs, rhs}. The ty_pl family is the TyPlBin group, pl_op the
                // select/mul_add pair, and vector_store_elem's trailing record is the same Bin
                // (its vector pointer rides the member).
                .ty_pl_bin => return walker.visitFixedRefs(idx, walker.tyPl(idx).payload, Air.Bin, mode, ctx),
                .pl_op_bin => return walker.visitFixedRefs(idx, walker.plOp(idx).payload, Air.Bin, mode, ctx),
                .vector_store_elem_bin => return walker.visitFixedRefs(
                    idx,
                    walker.vectorStoreElem(idx).payload,
                    Air.Bin,
                    mode,
                    ctx,
                ),
                // VectorCmp {lhs, rhs, op}: the two operands are its leading fields, and the
                // scalar tail belongs to the record, so the window this proves is the whole
                // record instead of a two-word prefix shared with Bin.
                .ty_pl_vector_cmp => return walker.visitFixedRefs(idx, walker.tyPl(idx).payload, Air.VectorCmp, mode, ctx),
                .ty_pl_struct_field => return walker.visitFixedRefs(idx, walker.tyPl(idx).payload, Air.StructField, mode, ctx),
                .ty_pl_field_parent_ptr => return walker.visitFixedRefs(idx, walker.tyPl(idx).payload, Air.FieldParentPtr, mode, ctx),
                // ptr, expected and new are the leading references; `flags` closes the record.
                .ty_pl_cmpxchg => return walker.visitFixedRefs(idx, walker.tyPl(idx).payload, Air.Cmpxchg, mode, ctx),
                .pl_op_atomic_rmw => return walker.visitFixedRefs(idx, walker.plOp(idx).payload, Air.AtomicRmw, mode, ctx),
                // TryPtr: the operand is the leading ptr field; the trailing body is an index
                // table, skipped.
                .ty_pl_try_ptr => return walker.visitFixedRefs(idx, walker.tyPl(idx).payload, Air.TryPtr, mode, ctx),
                // UnionInit spells {field_index: u32, init: Ref}: its reference is the second
                // word, so this record's operand is not a leading field.
                .ty_pl_union_init => {
                    const items = walker.sema.air_extra.items;
                    const payload = walker.tyPl(idx).payload;
                    AirView.assertExtraWindowFits(walker.sema, idx, payload, AirView.headerWordCount(Air.UnionInit));
                    const extra_ptr = &items[payload + 1];
                    return walker.visitExtraOperand(extra_ptr, mode, ctx);
                },
                // ZSpawn{allocator, first_call, allocation, ctx_value, init_fn, init_args_len}
                // plus the init arguments trailing the record: its five Refs are leading fields,
                // so `visitFixedRefs` walks them and proves the window from the declaration; the
                // init table is counted by the word behind them. `init_fn` is a function value,
                // which `visitOperand` reads as nothing to read, and `ctx_value` is `.none`
                // whenever the context declares `init` (the pass builds the field by calling
                // `init_fn`, not from a value), so `.none` must stay a legal input here. The
                // trailing init arguments are references as well, and the layout walk runs before
                // the spawn expansion: a local or a call result handed to a child that way has to
                // be visible to the promotion and spill analyses, or a value read across a
                // suspension would be left in stack storage that does not survive it.
                .ty_pl_z_spawn => {
                    const payload = walker.tyPl(idx).payload;
                    const spawn_extra = AirView.headerOf(walker.sema, Air.ZSpawn, idx, payload);
                    const init_args_len: usize = spawn_extra.data.init_args_len;
                    AirView.assertExtraWindowFits(walker.sema, idx, spawn_extra.end, init_args_len);
                    var outcome = try walker.visitFixedRefs(idx, payload, Air.ZSpawn, mode, ctx);
                    outcome = merge(mode, outcome, try walker.visitRefs(spawn_extra.end, init_args_len, mode, ctx));
                    return outcome;
                },
                // ZCall{args_len, inner_call, cleanup_off, cleanup_len}: the record carries an
                // instruction index, two range words and a count, but no reference, so its
                // fields are not operand words. The inner call's argument table is walked by
                // `visitCallArgs`, which the caller runs after this arm (the site owns no operand
                // of its own: both the callee and its arguments live in that inner table).
                .ty_pl_z_call => return identity(mode),
                // The elements are one Ref each, counted by the aggregate type (struct fields /
                // array / vector len; see InternPool.aggregateTypeLen). Struct literals land
                // here, so leaving this form to the skip group would reject every function that
                // builds an aggregate.
                .ty_pl_aggregate => {
                    const ty_pl = walker.tyPl(idx);
                    const elem_count: usize = @intCast(ty_pl.ty.toType().arrayLen(walker.sema.pt.zcu));
                    AirView.assertExtraWindowFits(walker.sema, idx, ty_pl.payload, elem_count);
                    return walker.visitRefs(ty_pl.payload, elem_count, mode, ctx);
                },
                // The Ref operands live in the extra record (output pointers first, then input
                // values). The clobber value is an interned constant and the source strings
                // follow the Refs, so only the leading outputs_len + inputs_len entries are
                // references.
                .ty_pl_asm => {
                    const asm_extra = AirView.headerOf(walker.sema, Air.Asm, idx, walker.tyPl(idx).payload);
                    const ref_count: usize = @as(usize, asm_extra.data.flags.outputs_len) +
                        asm_extra.data.inputs_len;
                    AirView.assertExtraWindowFits(walker.sema, idx, asm_extra.end, ref_count);
                    return walker.visitRefs(asm_extra.end, ref_count, mode, ctx);
                },
                // The mask is a plain u32 table (ShuffleOneMask / ShuffleTwoMask), never Refs,
                // and the runtime operands follow it right after; the mask length is the result
                // vector's element count. The payload and the length are u32, so widen before
                // adding them: the addition that locates the operands must not wrap before the
                // window check sees it. Skipping these forms made every body that shuffles a
                // runtime vector refused at alloc-rewrite.
                .ty_pl_shuffle_one => {
                    const ty_pl = walker.tyPl(idx);
                    const mask_len: usize = @intCast(ty_pl.ty.toType().vectorLen(walker.sema.pt.zcu));
                    const start: usize = ty_pl.payload;
                    AirView.assertExtraWindowFits(walker.sema, idx, start, mask_len);
                    AirView.assertExtraWindowFits(walker.sema, idx, start + mask_len, 1);
                    const operand_ptr = &walker.sema.air_extra.items[start + mask_len];
                    return walker.visitExtraOperand(operand_ptr, mode, ctx);
                },
                .ty_pl_shuffle_two => {
                    const ty_pl = walker.tyPl(idx);
                    const mask_len: usize = @intCast(ty_pl.ty.toType().vectorLen(walker.sema.pt.zcu));
                    const start: usize = ty_pl.payload;
                    AirView.assertExtraWindowFits(walker.sema, idx, start, mask_len);
                    AirView.assertExtraWindowFits(walker.sema, idx, start + mask_len, 2);
                    const a_ptr = &walker.sema.air_extra.items[start + mask_len];
                    const b_ptr = &walker.sema.air_extra.items[start + mask_len + 1];
                    const a_result = try walker.visitExtraOperand(a_ptr, mode, ctx);
                    const b_result = try walker.visitExtraOperand(b_ptr, mode, ctx);
                    return merge(mode, a_result, b_result);
                },
                // The func rides the member; this walks the args table the call's record counts.
                .pl_op_call_args => {
                    const pl_op = walker.plOp(idx);
                    const call_extra = AirView.headerOf(walker.sema, Air.Call, idx, pl_op.payload);
                    const args_len: usize = call_extra.data.args_len;
                    AirView.assertExtraWindowFits(walker.sema, idx, call_extra.end, args_len);
                    return walker.visitRefs(call_extra.end, args_len, mode, ctx);
                },
                // Containers, conditional arms, try bodies and switch case tables hold index
                // lists, u32 bags and comptime case items, never operand slots; the consumers
                // that need the bodies read them through `InstView.payload`. Walking a case
                // table as refs would rewrite a comptime item.
                .ty_pl_block,
                .ty_pl_dbg_inline_block,
                .pl_op_cond_br,
                .pl_op_try,
                .pl_op_switch,
                .pl_op_z_switch,
                // z label/jump records carry only label ids and prong hints; the conditional's
                // and jump's operand rides the `pl_op` member, which `visitDataHalf` walks.
                .ty_pl_z_label,
                .pl_op_z_br,
                .pl_op_z_cond_br,
                => return identity(mode),
            }
        }

        /// The `Data` member an extra form rides on. The form names the member, so the vacated
        /// per-tag arms read it through one of these instead of spelling the member again.
        fn tyPl(walker: *@This(), idx: Air.Inst.Index) @FieldType(Air.Inst.Data, "ty_pl") {
            return walker.sema.air_instructions.items(.data)[@intFromEnum(idx)].ty_pl;
        }

        fn plOp(walker: *@This(), idx: Air.Inst.Index) @FieldType(Air.Inst.Data, "pl_op") {
            return walker.sema.air_instructions.items(.data)[@intFromEnum(idx)].pl_op;
        }

        fn vectorStoreElem(walker: *@This(), idx: Air.Inst.Index) @FieldType(Air.Inst.Data, "vector_store_elem") {
            return walker.sema.air_instructions.items(.data)[@intFromEnum(idx)].vector_store_elem;
        }

        /// Walk the operand slots of the `Data` member the schema names. The members that hold
        /// operand slots are `visitMemberOperands`' structs; the rest are a type, a count, a
        /// container index or void, and the walk deliberately does not read them. `ty_pl` is in
        /// the second group even though it names a payload: its `ty` slot is a type (which
        /// `visitOperand` reads as nothing) and a slot Sema reserved for an unlabeled block still
        /// carries `data = undefined`, so reading the union there would decode whatever occupied
        /// the slot before as a reference.
        fn visitDataHalf(
            walker: *@This(),
            idx: Air.Inst.Index,
            form: InstSchema.DataForm,
            comptime mode: Mode,
            ctx: Context(mode),
        ) Zcu.SemaError!Result(mode) {
            const data = &walker.sema.air_instructions.items(.data)[@intFromEnum(idx)];
            return switch (form) {
                .un_op => walker.visitMemberOperands(&data.un_op, mode, ctx),
                .bin_op => walker.visitMemberOperands(&data.bin_op, mode, ctx),
                .ty_op => walker.visitMemberOperands(&data.ty_op, mode, ctx),
                .br => walker.visitMemberOperands(&data.br, mode, ctx),
                .pl_op => walker.visitMemberOperands(&data.pl_op, mode, ctx),
                .atomic_load => walker.visitMemberOperands(&data.atomic_load, mode, ctx),
                .prefetch => walker.visitMemberOperands(&data.prefetch, mode, ctx),
                .reduce => walker.visitMemberOperands(&data.reduce, mode, ctx),
                .vector_store_elem => walker.visitMemberOperands(&data.vector_store_elem, mode, ctx),
                .no_op,
                .ty,
                .arg,
                .ty_pl,
                .repeat,
                .dbg_stmt,
                .ty_nav,
                .inferred_alloc,
                .inferred_alloc_comptime,
                => identity(mode),
            };
        }

        /// Visit the argument table of the call a `zcall` z instruction owns. The inner call is cut
        /// out of the block flow, so it is not a body member and has no node of its own: no body scan
        /// reaches its arguments, and the z instruction stands in for it without duplicating a ref
        /// (the args stay in the inner table). Kept out of `visit`, which answers for one instruction's
        /// own payload: the z instruction's payload holds an index, not the operands, so a scan that has to
        /// see the call site's arguments asks for them here (`find`/`collect`/`check`/`replace`).
        ///
        /// The inner call's callee is deliberately not visited: `CallSite.decode` resolves it with
        /// `resolveValue` and refuses anything that is not a function value, so the callee is an
        /// interned ref, which `visitOperand` reads as nothing to read in all four modes.
        fn visitCallArgs(
            walker: *@This(),
            z_inst: Air.Inst.Index,
            comptime mode: Mode,
            ctx: Context(mode),
        ) Zcu.SemaError!Result(mode) {
            const tags = walker.sema.air_instructions.items(.tag);
            if (tags[@intFromEnum(z_inst)] != .z_call) return identity(mode);
            const inner_call_inst = InstView.payloadAs(walker.sema, z_inst, .ty_pl_z_call).inner_call;
            const inner_tag = tags[@intFromEnum(inner_call_inst)];
            switch (inner_tag) {
                .call, .call_always_tail, .call_never_tail, .call_never_inline => {},
                else => return identity(mode),
            }
            return walker.visitExtraHalf(inner_call_inst, .pl_op_call_args, mode, ctx);
        }

        /// Walk one instruction's own payload: the `Data` member the schema names, then the extra
        /// words the same row's payload form names. The tag is read for the two schema lookups
        /// only; no arm keys on it, so a tag that reuses a form is a schema row, not an
        /// operand-walk edit, and no tag is refused.
        fn visit(
            walker: *@This(),
            idx: Air.Inst.Index,
            comptime mode: Mode,
            ctx: Context(mode),
        ) Zcu.SemaError!Result(mode) {
            const tag = AirView.tagOf(walker.sema, idx);
            const member = try walker.visitDataHalf(idx, InstSchema.dataForm(tag), mode, ctx);
            const extra = try walker.visitExtraHalf(idx, InstSchema.payloadForm(tag), mode, ctx);
            return merge(mode, member, extra);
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

/// The rewrite instance: `Operands.replace` and `Operands.replaceOwnPayload` accept this walker
/// and may write an operand. The find, collect and check entries accept either instance.
pub const WritableWalker = OperandWalker(.writable);

/// The read-only instance: find, collect and check answer about operand fields without writing
/// one, and the replace entry points do not accept this type.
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

/// Words of `user`'s `Air.Inst.Data` member that decode as references to live instructions, and no
/// word past it. The window is the member the schema's row names (`InstView.dataMemberBytes`), so
/// the scan never reaches the union's other bytes: those belong to whatever occupied the slot
/// before, and a leftover there decodes as a live reference the walk cannot explain. The extra half
/// is `InstView.forEachExtraOperandRef`.
fn payloadRefs(sema: *const Sema, user: Air.Inst.Index, live_count: u32) PayloadRefIterator {
    const data = &sema.air_instructions.items(.data)[@intFromEnum(user)];
    const bytes: []const u8 = std.mem.asBytes(data);
    return .{
        .bytes = bytes[0..InstView.dataMemberBytes(sema, user)],
        .live_count = live_count,
    };
}

/// Locate the payload word whose `Ref` encoding names `target`, and answer its source and word
/// offset (the values the missed-ref failure records), or null when the payload names no live
/// instruction equal to `target`. A hit means the word decodes as such a reference; it does not
/// prove that the word is an operand field the walk enumerates. Callers therefore use it only after
/// a walk miss and take their conservative action there (keep the local in the frame, refuse the
/// body), so a hit never admits a placement.
///
/// Reachability: the whole-body counterpart is `scanMissedRefs`, which records the missed refs and
/// refuses every recorded instruction inside a walked body. Callers check the record first because
/// this probe is target-specific and can reach recorded material outside the walked bodies.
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
    /// Source and word offset from the start of that source, as the missed-ref failure records them.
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
    const FinderContext = FindPayloadRefInContext(@TypeOf(targets));
    var finder: FinderContext = .{ .targets = targets, .reported = reported };
    try InstView.forEachExtraOperandRef(sema, user, live_count, &finder, FinderContext.record);
    return finder.found;
}

/// One payload reference the operand walk did not enumerate: the target instruction and the
/// decoded word's location, kept so the refusal can name both halves.
pub const MissedRef = struct {
    target: Air.Inst.Index,
    location: InstView.PayloadLocation,
};

const MissedRefScan = struct {
    sema: *const Sema,
    user: Air.Inst.Index,
    walker: *ReadOnlyWalker,
    missed_refs: []?MissedRef,
    inst_idx: usize,

    fn record(
        self: *MissedRefScan,
        user: Air.Inst.Index,
        target: Air.Inst.Index,
        location: InstView.PayloadLocation,
    ) Zcu.SemaError!void {
        if (try find(self.walker, user, target)) return;
        if (self.missed_refs[self.inst_idx] == null) {
            self.missed_refs[self.inst_idx] = .{ .target = target, .location = location };
        }
    }

    fn recordExtra(
        self: *MissedRefScan,
        target: Air.Inst.Index,
        location: InstView.PayloadLocation,
    ) Zcu.SemaError!void {
        try self.record(self.user, target, location);
    }
};

/// One read-only pass over the instructions, recording the first missed-ref payload per
/// instruction: its payload names a reference the operand walk does not report. The Data member and
/// the schema's extra operand windows supply only words that decode as live instruction references;
/// asking the walk about each candidate is what marks a real miss, since an interned type, a switch
/// item or a body index never reaches the candidate filter. The two checking families read the
/// walk's answer as a check, so a recorded instruction makes that check unsound and they refuse
/// instead of trusting it.
pub fn scanMissedRefs(sema: *const Sema, gpa: std.mem.Allocator) Zcu.SemaError![]?MissedRef {
    const live_count: u32 = @intCast(sema.air_instructions.len);
    const missed_refs = try gpa.alloc(?MissedRef, live_count);
    errdefer gpa.free(missed_refs);
    @memset(missed_refs, null);
    var walker: ReadOnlyWalker = .{ .sema = sema };
    for (0..live_count) |inst_idx| {
        const user: Air.Inst.Index = @enumFromInt(inst_idx);
        var scan: MissedRefScan = .{
            .sema = sema,
            .user = user,
            .walker = &walker,
            .missed_refs = missed_refs,
            .inst_idx = inst_idx,
        };
        var refs = payloadRefs(sema, user, live_count);
        while (refs.next()) |candidate| {
            try scan.record(user, candidate.target, candidate.location);
        }
        try InstView.forEachExtraOperandRef(sema, user, live_count, &scan, MissedRefScan.recordExtra);
    }
    return missed_refs;
}

/// Walks `user`'s operands, the argument table of the call a `z_call` owns included. The flat
/// path reads a call site's operands from the call its z instruction owns, so a value that
/// reaches one has to be visible here; the own-payload entries stop at the z instruction because
/// they answer for that instruction's own payload (see `visitCallArgs`), so the call-aware entries
/// ask twice.
/// Choosing between the two is a correctness decision: two checks over the same body have to ask
/// the same question. Use `checkOwnPayload`/`replaceOwnPayload` only when the caller already
/// sweeps every AIR instruction (the inner call is then visited on its own) or when the body
/// cannot hold a frontend z instruction; otherwise a `z_call` argument is a use only the
/// call-aware entries report.
/// Whether any operand of `user` (including the `z_call` argument table) names `target`.
pub fn find(walker: *ReadOnlyWalker, user: Air.Inst.Index, target: Air.Inst.Index) Zcu.SemaError!bool {
    const direct = try walker.visit(user, .find, target);
    const args = try walker.visitCallArgs(user, .find, target);
    return merge(.find, direct, args);
}

/// Append every operand of `user` (including the `z_call` argument table) to `list`; only an
/// allocation failure leaves through the error channel.
pub fn collect(
    walker: *ReadOnlyWalker,
    user: Air.Inst.Index,
    list: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!void {
    _ = try walker.visit(user, .collect, list);
    _ = try walker.visitCallArgs(user, .collect, list);
}

/// Whether every operand of `user` (including the `z_call` argument table) is visible in `scope`.
pub fn check(walker: *ReadOnlyWalker, user: Air.Inst.Index, scope: CheckScope) Zcu.SemaError!bool {
    if (!try walker.visit(user, .check, scope)) return false;
    return walker.visitCallArgs(user, .check, scope);
}

/// Rewrite every occurrence of `old` to `new` in `user`'s operands (including the `z_call`
/// argument table); answers whether at least one operand matched.
pub fn replace(
    walker: *WritableWalker,
    user: Air.Inst.Index,
    old: Air.Inst.Index,
    new: Air.Inst.Ref,
) Zcu.SemaError!bool {
    const ctx: ReplaceRequest = .{ .old = old, .new = new };
    const direct = try walker.visit(user, .replace, ctx);
    const args = try walker.visitCallArgs(user, .replace, ctx);
    return merge(.replace, direct, args);
}

/// Whether every operand in `inst`'s own payload (not its `z_call` argument table) is visible in
/// `scope`.
pub fn checkOwnPayload(walker: *ReadOnlyWalker, inst: Air.Inst.Index, scope: CheckScope) Zcu.SemaError!bool {
    return walker.visit(inst, .check, scope);
}

/// Rewrite every occurrence of `old` in `inst`'s own payload (not its `z_call` argument table) to
/// `new`; answers whether at least one operand matched.
pub fn replaceOwnPayload(
    walker: *WritableWalker,
    inst: Air.Inst.Index,
    old: Air.Inst.Index,
    new: Air.Inst.Ref,
) Zcu.SemaError!bool {
    return walker.visit(inst, .replace, .{ .old = old, .new = new });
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
    /// The use being checked; advance with `setUse` as the checker walks positions.
    at_block: u32,
    at_pos: u32,

    const InitInput = struct {
        pos_of: *const InstTable,
        block_of_pos: []const u32,
        enter: []const u32,
        exit: []const u32,
        reachable: *const std.DynamicBitSetUnmanaged,
        at_block: u32,
        at_pos: u32,
    };

    /// Build the visibility view over the caller's tables at its first use position. The caller
    /// owns the borrowed tables; it advances the use cursor through `setUse` instead of writing
    /// the view's fields.
    pub fn init(input: InitInput) DefinitionVisibility {
        return .{
            .pos_of = input.pos_of,
            .block_of_pos = input.block_of_pos,
            .enter = input.enter,
            .exit = input.exit,
            .reachable = input.reachable,
            .at_block = input.at_block,
            .at_pos = input.at_pos,
        };
    }

    /// Move the view to the use position whose visibility `contains` answers.
    pub fn setUse(self: *DefinitionVisibility, block: u32, pos: u32) void {
        self.at_block = block;
        self.at_pos = pos;
    }

    /// Whether definition `inst` is visible at the current use. A block parameter defined by a
    /// `z_label(T)` is an ordinary value definition at the block entry, so an earlier label in the
    /// same block is visible like any earlier definition.
    pub fn contains(visibility: *const DefinitionVisibility, inst: Air.Inst.Index) bool {
        const pos = visibility.pos_of.get(inst) orelse return false;
        const def_block = visibility.block_of_pos[pos];
        if (def_block == visibility.at_block) {
            return pos < visibility.at_pos;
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

test "a builtin with a vacant operand slot walks as modeled" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.gpa = gpa;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // Sema writes `operand = .none` for `wasm_memory_size` and the work-group builtins, so the
    // `pl_op` slot the schema names holds no reference. The walk still answers that the tag is
    // modeled: its verdict is what the rewrite walks decide on, and a refusal here rejects the
    // whole zfn body.
    try sema.air_instructions.append(gpa, .{ .tag = .wasm_memory_size, .data = .{ .pl_op = .{
        .operand = .none,
        .payload = 0,
    } } });
    var walker: ReadOnlyWalker = .{ .sema = &sema };
    var operands: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer operands.deinit(gpa);
    try collect(&walker, @enumFromInt(0), &operands);
    try std.testing.expectEqual(@as(usize, 0), operands.items.len);

    // A live reference in the same slot is reported: the walk reads the member the schema names,
    // so a writer that starts filling the slot cannot smuggle a use past the analyses.
    const live_ref: u32 = (1 << 31) | 1;
    try sema.air_instructions.append(gpa, .{ .tag = .work_item_id, .data = .{ .pl_op = .{
        .operand = @enumFromInt(live_ref),
        .payload = 0,
    } } });
    try collect(&walker, @enumFromInt(1), &operands);
    try std.testing.expectEqualSlices(
        Air.Inst.Index,
        &.{@as(Air.Inst.Index, @enumFromInt(1))},
        operands.items,
    );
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
    try std.testing.expect(flags[0] == null);
}

test "the missed-ref audit flags a payload reference the walk skips" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    // `try_ptr` carries its `ty` in `Data.ty_pl`, and the walk skips that whole half: a reserved
    // block slot may not have written its `Data` yet, so the walk cannot read the member. A `ty`
    // that lands in the live index range is therefore exactly the reference the audit exists to
    // catch; the extra record names a different instruction, so only `ty` can set the flag.
    const target: Air.Inst.Index = @enumFromInt(0);
    const self_ref: u32 = (1 << 31) | 1;
    try sema.air_instructions.append(gpa, .{ .tag = .trap, .data = .{ .no_op = {} } });
    try sema.air_extra.appendSlice(gpa, &.{ self_ref, 0 }); // TryPtr { ptr = inst 1, body_len = 0 }
    try sema.air_instructions.append(gpa, .{ .tag = .try_ptr, .data = .{ .ty_pl = .{
        .ty = @enumFromInt((1 << 31) | @as(u32, @intFromEnum(target))),
        .payload = 0,
    } } });

    const flags = try scanMissedRefs(&sema, gpa);
    defer gpa.free(flags);
    try std.testing.expectEqual(@as(usize, 2), flags.len);
    try std.testing.expect(flags[0] == null);
    try std.testing.expect(flags[1] != null);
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

    var visibility = DefinitionVisibility.init(.{
        .pos_of = &pos_of,
        .block_of_pos = &block_of_pos,
        .enter = &enter,
        .exit = &exit,
        .reachable = &reachable,
        .at_block = 1,
        .at_pos = 3,
    });

    // A dominating definition is visible wherever it sits in its own block; a definition in a block
    // that does not dominate the use is not, however early it was laid down.
    try std.testing.expect(visibility.contains(@enumFromInt(0)));
    try std.testing.expect(visibility.contains(@enumFromInt(2)));
    try std.testing.expect(!visibility.contains(@enumFromInt(4)));
    // Same block: earlier is visible, its own position and anything later are not; a block
    // parameter defined by an earlier z_label is an ordinary value definition in that block.
    try std.testing.expect(visibility.contains(@enumFromInt(0)));
    try std.testing.expect(!visibility.contains(@enumFromInt(3)));
    try std.testing.expect(visibility.contains(@enumFromInt(2)));
    // The chain answers transitively: block 1 dominates block 2, so a definition there reaches a use
    // two blocks away and one in block 2 does not reach back.
    var deeper = visibility;
    deeper.setUse(2, 4);
    try std.testing.expect(deeper.contains(@enumFromInt(3)));
    try std.testing.expect(!deeper.contains(@enumFromInt(5)));
    // A use in the unreachable block accepts every definition outside itself -- and it answers that
    // from `reachable`, before the interval test, whose sentinel would reject block 0's exit.
    var unreachable_use = deeper;
    unreachable_use.setUse(3, 6);
    try std.testing.expect(unreachable_use.contains(@enumFromInt(0)));
    try std.testing.expect(!unreachable_use.contains(@enumFromInt(7)));
    // A definition the caller never laid down (an index past the table) is invisible everywhere.
    try std.testing.expect(!visibility.contains(@enumFromInt(position_count)));
}
