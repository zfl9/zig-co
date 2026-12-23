//! Spill analysis in the lowering pass.

const std = @import("std");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const BlockParams = @import("./BlockParams.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const SpillRecord = @import("./SpillRecord.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const UsersIndex = @import("./UsersIndex.zig");
const alwaysAssert = FailureChannel.alwaysAssert;

/// Runtime type IDs a frame slot can carry. Scalars and aggregates take the same path: the slot
/// holds the value's own type, so store and load need no shape special-casing. An error union is
/// one of those aggregates; the graduated siblings (optional / union / struct / array / vector)
/// take the same path.
const frame_slot_type_ids = [_]std.builtin.TypeId{
    .int,
    .float,
    .bool,
    .@"enum",
    .error_set,
    .pointer,
    .optional,
    .@"union",
    .@"struct",
    .array,
    .vector,
    .error_union,
};

/// Type IDs deliberately refused at the spill gate:
///
///   * the comptime-only and one-valued IDs are folded away before a body reaches this pass;
///   * `opaque` has no layout a slot can hold;
///   * `anyframe` is the upstream legacy async type this fork does not support;
///   * `frame` is not produced by `Zcu.intern_pool.zigTypeTag`, but naming it keeps the audit
///     total, so a new upstream ID cannot land here without a decision.
const refused_type_ids = [_]std.builtin.TypeId{
    .type,
    .void,
    .noreturn,
    .comptime_int,
    .comptime_float,
    .undefined,
    .null,
    .enum_literal,
    .@"fn",
    .@"opaque",
    .frame,
    .@"anyframe",
};

fn containsTypeId(set: []const std.builtin.TypeId, tag: std.builtin.TypeId) bool {
    for (set) |member| {
        if (member == tag) return true;
    }
    return false;
}

/// True for a runtime type ID a frame slot can carry. The audit below pairs this set with the
/// explicit refusals, so a new upstream `TypeId` cannot silently become a runtime `spill-type`
/// refusal.
fn isFrameSlotType(tag: std.builtin.TypeId) bool {
    return containsTypeId(&frame_slot_type_ids, tag);
}

comptime {
    for (@typeInfo(std.builtin.TypeId).@"enum".fields) |field| {
        const tag: std.builtin.TypeId = @enumFromInt(field.value);
        const accepted = containsTypeId(&frame_slot_type_ids, tag);
        const refused = containsTypeId(&refused_type_ids, tag);
        if (accepted and refused) {
            @compileError("spill slot type is both accepted and refused: " ++ field.name);
        }
        if (!accepted and !refused) {
            @compileError("std.builtin.TypeId." ++ field.name ++ " needs a spill slot decision");
        }
    }
}

/// Derive the spill set from the emission order and the suspension graph. The caller has built
/// both: `users` and `pos_of` are complete, and the graph answers crossings over that same order.
/// This step resets the record's derived fields and preserves the slot numbers the published frame
/// reserved; it never assigns `slot_of` (`Storage.init` owns that). A refusal names a definition
/// the frame slot cannot carry and is recorded in `sink` for the body boundary to report.
pub fn analyze(
    pt: Zcu.PerThread,
    sema: *const Sema,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    block_params: *const BlockParams,
    spill_record: *SpillRecord,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    // A rebuild runs over a frame that already reserved slots. Reset only what this step derives;
    // `slot_of` stays with that frame until the rebuild proves the same set of definitions.
    spill_record.resetPreservingSlots(gpa);
    // The block-parameter placement denominator covers every materialized `z_label(T)` with
    // runtime bits, whether a source container join or a synthetic loop-switch/stack-merge
    // label. Count it first so a suspension-free body still reports its placements. Synthetic
    // labels have no source readers, so only laid-down source labels reach the spill loop below.
    var block_param_count: u32 = 0;
    var block_param_bytes: u64 = 0;
    for (0..block_params.entryCount()) |index| {
        const label_ty = AirView.typeOfIndex(sema, block_params.labelAt(index));
        if (!try label_ty.hasRuntimeBitsSema(pt)) continue;
        block_param_count += 1;
        block_param_bytes += try label_ty.abiSizeSema(pt);
    }
    spill_record.block_param_count = block_param_count;
    spill_record.block_param_bytes = block_param_bytes;
    if (emission_order.suspendPoints().len == 0) return;
    // Whether any use of this definition needs a slot. The per-definition walks below only ask
    // yes or no, so the flag is the whole of what placement consumes.
    var needs_slot = false;
    // The register-value placement event's denominator: the definitions the emission order offers
    // that have runtime bits, and the byte size of their types. What the reachability criterion
    // leaves in place is the remainder against the slots the layout records, so the two halves are
    // measured on different sides and the comparison is a reading rather than a restatement.
    var register_count: u32 = 0;
    var register_bytes: u64 = 0;
    for (emission_order.orderedInsts()) |def| {
        const tag = AirView.tagOf(sema, def);
        const is_block_param = tag == .z_label;
        if (!is_block_param and !TagSets.isRegisterValue(tag)) continue;
        if (is_block_param) alwaysAssert(
            block_params.isLabel(def),
            "a laid-down z_label is not a materialized block parameter: inst={d}",
            .{@intFromEnum(def)},
        );
        // `def` comes straight out of the order list, and the node table is what the walk built while
        // filling that list, so a definition without a node is two of the walk's own tables
        // disagreeing -- never a program shape.
        alwaysAssert(emission_order.hasNode(def), "a definition in the order list has no node", .{});
        const def_ty = AirView.typeOfIndex(sema, def);
        // The placement event's denominator covers every runtime-bit candidate, including the ones
        // that stay direct. Carry the answer to the zero-width admission below so both readings use
        // one type query.
        const has_bits = try def_ty.hasRuntimeBitsSema(pt);
        // A zero-width/void block parameter has no bits to park and its readers resolve through
        // `Air.value`'s one-possible-value path; it is outside both placement denominators.
        if (is_block_param and !has_bits) continue;
        if (has_bits and !is_block_param) {
            register_count += 1;
            register_bytes += try def_ty.abiSizeSema(pt);
        }
        needs_slot = false;
        var user_cursor: UsersIndex.Cursor = emission_order.usersOf(def);
        while (user_cursor.next()) |user| {
            if (user == def) continue;
            // The users index holds laid-down users only (it skips the rest), so a read outside the walk
            // is that index and the node table disagreeing. Skipping it would leave the value in a
            // register across the suspension the slot exists to survive.
            alwaysAssert(emission_order.hasNode(user), "a read the users index reported has no node", .{});
            // A record the emitter lays no instruction down for is not a read the slot exists for:
            // the flattening erases it, so nothing would consume the load such a slot places.
            // `serveReads` skips the same set when it places loads, and skipping here keeps the slot
            // set derived from the reads the emitted body actually performs.
            if (TagSets.isDebugRecord(AirView.tagOf(sema, user))) continue;
            needs_slot = needs_slot or graph.crossesSuspend(&emission_order.pos_of, def, user);
        }
        if (!needs_slot) continue;
        // `noreturn` never yields a value to hand a reader: there is no one-valued shape to redirect
        // to, so it stays in the `spill-type` family instead of the zero-width one below.
        if (def_ty.toIntern() == .noreturn_type) return sink.fail(.decodeAir("spill-type"));
        // One-valued types have no bits to park: `Sema.resolveValue` answers the type's one possible
        // value for any ref whose type has one, so every runtime consumer of a zero-width operand is
        // folded away before the pass sees it and the definition reaches this walk without users.
        // `needs_slot` therefore stays false for them. A definition that reaches this line with no
        // bits has acquired a reader -- the frontend and the walk disagreeing about what a value is,
        // which is a failed read of the body Sema handed over. This is a recorded refusal, not a
        // panic, so the body boundary can roll back and report the construct.
        if (!has_bits) {
            return sink.fail(.decodeAirFmt(
                "spill-zero-width",
                "inst={d} tag={s}",
                .{ @intFromEnum(def), @tagName(tag) },
            ));
        }
        if (!isFrameSlotType(def_ty.zigTypeTag(zcu))) {
            return sink.fail(.decodeAir("spill-type"));
        }
        // Reserve every destination before publishing this definition, so an allocation failure
        // cannot leave defs, the type map, and the class lists disagreeing about a member.
        try spill_record.ty_of.ensureUnusedCapacity(gpa, 1);
        try spill_record.defs.ensureUnusedCapacity(gpa, 1);
        if (is_block_param) {
            try spill_record.block_param_defs.ensureUnusedCapacity(gpa, 1);
        } else {
            try spill_record.register_defs.ensureUnusedCapacity(gpa, 1);
        }
        spill_record.ty_of.putAssumeCapacityNoClobber(def, def_ty);
        spill_record.defs.appendAssumeCapacity(def);
        if (is_block_param) {
            spill_record.block_param_defs.appendAssumeCapacity(def);
        } else {
            spill_record.register_defs.appendAssumeCapacity(def);
        }
    }
    spill_record.register_count = register_count;
    spill_record.register_bytes = register_bytes;
}
