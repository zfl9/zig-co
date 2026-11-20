//! Spill analysis in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Spill analysis
// ==== Spill analysis ====
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");

const AirView = @import("./AirView.zig");
const BodyTree = @import("./BodyTree.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const SpillRecord = @import("./SpillRecord.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const alwaysAssert = FailureChannel.alwaysAssert;

/// Analyze the emission order and derive the spill set. The reverse-edge index is already built
/// (`EmissionOrder.buildUsersIndex`): its walk and refusal checks run for every body, including one
/// with no suspend point, because the placement passes read the same table. A failure names a shape
/// the shared slot machinery cannot carry, so the caller reports it instead of laying down a body
/// that reads a value its resume edge does not define.
pub fn analyzeSpills(
    pt: Zcu.PerThread,
    sema: *Sema,
    emission_order: *EmissionOrder,
    graph: *SuspensionGraph,
    spill: *SpillRecord,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    const view = AirView.of(sema);
    const ip = &zcu.intern_pool;
    const suspend_point_count: u32 = @intCast(emission_order.suspend_points.items.len);
    if (suspend_point_count == 0) return;
    // Whether any use of this definition needs a slot. The per-definition walks below only ask
    // yes or no, so the flag is the whole of what placement consumes.
    var needs_slot = false;
    // The register-value placement event's denominator: the definitions the emission order offers
    // that have runtime bits, and the byte size of their types. What the reachability criterion
    // leaves in place is the remainder against the slots the layout records, so the two halves are
    // measured on different sides and the comparison is a reading rather than a restatement.
    var total_count: u32 = 0;
    var total_bytes: u64 = 0;
    for (emission_order.order.items) |def| {
        if (!TagSets.isRegisterValue(AirView.tagOf(sema, def))) continue;
        // `def` comes straight out of the order list, and the node table is what the walk built while
        // filling that list, so a definition without a node is two of the walk's own tables
        // disagreeing -- never a program shape.
        alwaysAssert(emission_order.pos_of.contains(def), "a definition in the order list has no node", .{});
        const def_ty = view.typeOfIndex(def, ip);
        // The placement event counts only definitions with runtime bits. Zero-width ones are counted
        // nowhere because they cannot take a slot at all: `Sema.resolveValue` answers the type's one
        // possible value for any ref whose type has one, so every runtime consumer of a zero-width
        // operand is folded away while the body is built and the definition reaches this walk with no
        // users. No user means `crossesSuspend` is never asked and `needs_slot` stays false, which is
        // the invariant the admission below checks. The answer is read once here and carried, so the
        // admission checks the same measurement instead of asking the type a second time.
        const has_bits = try def_ty.hasRuntimeBitsSema(pt);
        if (has_bits) {
            total_count += 1;
            total_bytes += try def_ty.abiSizeSema(pt);
        }
        needs_slot = false;
        var user_cursor: BodyTree.UsersCursor = emission_order.users.usersCursor(def);
        while (user_cursor.next()) |user| {
            if (user == def) continue;
            // The users index holds laid-down users only (it skips the rest), so a read outside the walk
            // is that index and the node table disagreeing. Skipping it would leave the value in a
            // register across the suspension the slot exists to survive.
            alwaysAssert(emission_order.pos_of.contains(user), "a read the users index reported has no node", .{});
            // A record the emitter lays no instruction down for is not a read the slot exists for:
            // the flattening erases it, so nothing would consume the load such a slot places.
            // `placeReads` skips the same set when it places loads, and skipping here keeps the slot
            // set derived from the reads the emitted body actually performs.
            if (TagSets.emitsNothing(AirView.tagOf(sema, user))) continue;
            needs_slot = needs_slot or graph.crossesSuspend(&emission_order.pos_of, def, user);
        }
        if (!needs_slot) continue;
        if (def_ty.toIntern() == .noreturn_type) return sink.refuse(FailureChannel.decodeAirFailure("spill-type"));
        // A definition with no runtime bits cannot need state across a suspension: `Sema.resolveValue`
        // answers the type's one possible value for any ref whose type has one, so every runtime
        // consumer of a zero-width operand is folded away while the body is built and the definition
        // reaches the walk above with no users at all. `needs_slot` therefore stays false for it, and
        // nothing that passes the gate below can be zero-width. Reaching this line means a zero-width
        // definition acquired a reader -- the frontend and the walk disagreeing about what a value is,
        // which is a failed read of the body Sema handed over. The check returns the same family as
        // the other spill refusals instead of panicking on the contradiction.
        if (!has_bits) {
            return sink.refuse(FailureChannel.decodeAirFailureFmt(
                "spill-zero-width",
                "inst={d} tag={s}",
                .{ @intFromEnum(def), @tagName(AirView.tagOf(sema, def)) },
            ));
        }
        switch (def_ty.zigTypeTag(zcu)) {
            .int,
            .float,
            .comptime_int,
            .comptime_float,
            .bool,
            .@"enum",
            .error_set,
            .pointer,
            .optional,
            .@"union",
            .@"struct",
            .array,
            .vector,
            // An error union is an ordinary aggregate as far as slots go: the frame slot takes the
            // value's own type (the emitter derives it from `ty_of`), so store and load need no
            // shape special-casing, and the two halves are just fields. Non-scalar values have to
            // cross suspends, so the family does not need to stay out; the graduated
            // siblings (optional / union / struct / array / vector) take the same path.
            .error_union,
            => {},
            else => return sink.refuse(FailureChannel.decodeAirFailure("spill-type")),
        }
        try spill.ty_of.put(gpa, def, def_ty);
        try spill.defs.append(gpa, def);
    }
    spill.total_count = total_count;
    spill.total_bytes = total_bytes;
}
