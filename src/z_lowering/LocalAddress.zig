//! Local address decisions in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Local address decisions
// ==== Local address decisions ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirWriter = @import("./AirWriter.zig").AirWriter;
const BodyTree = @import("./BodyTree.zig").BodyTree;
const EmissionOrder = @import("./plans.zig").EmissionOrder;
const FailureOr = @import("./common.zig").FailureOr;
const PlanSession = @import("./PlanSession.zig").PlanSession;
const RefReader = @import("./operand_walk.zig").RefReader;
const RefRewriter = @import("./operand_walk.zig").RefRewriter;
const SpillPlan = @import("./plans.zig").SpillPlan;
const SuspensionGraph = @import("./SuspensionGraph.zig").SuspensionGraph;
const UsersIndex = @import("./BodyTree.zig").UsersIndex;
const abortCompilation = @import("./common.zig").abortCompilation;
const airViewOf = @import("./air_view.zig").airViewOf;
const alwaysAssert = @import("./common.zig").alwaysAssert;
const bodyEntry = @import("./SuspensionGraph.zig").bodyEntry;
const bodyRefById = @import("./plan_build.zig").bodyRefById;
const dataHoldsRef = @import("./placement_checks.zig").dataHoldsRef;
const dataOf = @import("./air_view.zig").dataOf;
const decodeAirFailure = @import("./common.zig").decodeAirFailure;
const decodeAirFailureFmt = @import("./common.zig").decodeAirFailureFmt;
const emitsNothing = @import("./plans.zig").emitsNothing;
const emittedBodyFailure = @import("./common.zig").emittedBodyFailure;
const fallOffBody = @import("./SuspensionGraph.zig").fallOffBody;
const instructionFailure = @import("./common.zig").instructionFailure;
const isRegisterValue = @import("./plans.zig").isRegisterValue;
const liveAcrossSuspend = @import("./SuspensionGraph.zig").liveAcrossSuspend;
const log = @import("./common.zig").log;
const no_node = @import("./plans.zig").no_node;
const reportMissedRef = @import("./placement_checks.zig").reportMissedRef;
const tagOf = @import("./air_view.zig").tagOf;
const walkInstruction = @import("./plan_build.zig").walkInstruction;
test "a body entry or continuation the tables never recorded is a read failure" {
    const gpa = std.testing.allocator;
    var order = EmissionOrder{
        .sema = undefined,
        .body_tree = undefined,
        .gpa = gpa,
        .lowered_try_of = undefined,
    };
    defer order.deinit();
    try order.first_of.appendSlice(gpa, &.{ 0, no_node });
    try order.recorded_bodies.appendSlice(gpa, &.{ true, false });
    try std.testing.expectEqual(@as(?u32, 0), bodyEntry(&order, 0));
    try std.testing.expectEqual(@as(?u32, null), bodyEntry(&order, 1));
    try std.testing.expectEqual(@as(?u32, null), bodyEntry(&order, 2));
    var body_tree: BodyTree = .{};
    defer body_tree.deinit(gpa);
    try body_tree.bodies.append(gpa, .{ .owner = null, .body_kind = .block_body, .key = .none });
    try std.testing.expectEqual(@as(?u32, null), fallOffBody(undefined, &body_tree, &order, 0));
    try std.testing.expectEqual(@as(?u32, no_node), fallOffBody(undefined, &body_tree, &order, no_node));
}
/// Which rewrite handed an `alloc` address to a store. The set is closed so a new context is
/// declared here instead of appearing as a free string in one log line.
pub const StoreContext = enum {
    call_param,
    block_value,
    ret_store,
    spill_def,

    pub fn token(self: StoreContext) []const u8 {
        return switch (self) {
            .call_param => "call-param",
            .block_value => "block-value",
            .ret_store => "ret-store",
            .spill_def => "spill-def",
        };
    }
};
/// Name the context when a store the pass inserts hands an `alloc` address to a slot. A local's
/// address is frame storage in its own right, so the redirect never touches the `alloc` itself;
/// storing that address again would keep an operand the body never lays down.
pub fn logAllocStore(sema: *Sema, rhs: Air.Inst.Ref, context: StoreContext) void {
    const idx = rhs.toIndex() orelse return;
    if (tagOf(sema, idx) != .alloc) return;
    log.debug("store-of-alloc: context={s} inst={d} air_len={d}", .{
        context.token(), @intFromEnum(idx), sema.air_instructions.len,
    });
}
/// Put a flag and a payload read in the place of every try in the walked bodies. Air defines a
/// try as a payload value plus an error path that always returns; the backend would lay that
/// path down itself, with a plain AIR `ret` the zfn ABI has to rewrite, so the flat path takes
/// the instruction apart instead. Each consumer is re-pointed at the payload read, which makes
/// the value an ordinary register value the cross-suspend analysis can carry. The instruction
/// itself keeps its shape, so the body tree still finds the error path it owns, and the emitter
/// lays the path down with the rest of the body.
pub fn lowerTries(session: *PlanSession) Zcu.SemaError!FailureOr(void) {
    const pt = session.pt;
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const plan = &session.plan;
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    const ip = &zcu.intern_pool;
    // No appends while a body slice is borrowed, so the tries are collected first.
    var tries: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer tries.deinit(gpa);
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = bodyRefById(sema, body_tree, @intCast(body_id)) orelse
            return .{ .failure = decodeAirFailure("try-lower") };
        var cursor = members.cursor();
        while (cursor.next()) |inst| {
            switch (tagOf(sema, inst)) {
                .@"try", .try_cold, .try_ptr, .try_ptr_cold => try tries.append(gpa, inst),
                else => {},
            }
        }
    }
    if (tries.items.len == 0) return .{ .ok = {} };
    var writer = AirWriter{ .sema = sema };
    for (tries.items) |inst| {
        const pointer_operand = switch (tagOf(sema, inst)) {
            .try_ptr, .try_ptr_cold => true,
            else => false,
        };
        // The appends below move the AIR arrays, so the instruction and its type are read
        // through a view taken for this try. A view captured before the loop would still point
        // at the old arrays once the first pair of stand-ins grew them (use_after_growth).
        const data = dataOf(sema, inst);
        const operand: Air.Inst.Ref = if (pointer_operand)
            airViewOf(sema).extraData(Air.TryPtr, data.ty_pl.payload).data.ptr
        else
            data.pl_op.operand;
        const result_ty = airViewOf(sema).typeOfIndex(inst, ip);
        const flag = try writer.appendInst(.{
            // Pointer operands read through is_non_err_ptr (same boolean contract as
            // is_non_err; the plain tag would hand codegen a pointer type it rejects).
            .tag = if (pointer_operand) .is_non_err_ptr else .is_non_err,
            .data = .{ .un_op = operand },
        });
        const payload = try writer.appendInst(.{
            .tag = if (pointer_operand) .unwrap_errunion_payload_ptr else .unwrap_errunion_payload,
            .data = .{ .ty_op = .{ .ty = Air.internedToRef(result_ty.toIntern()), .operand = operand } },
        });
        try plan.lowered_try_of.put(gpa, inst, .{ .flag = flag, .payload = payload });
    }
    // The stand-ins are not body members, so the shared walker is handed each candidate user
    // explicitly. A user outside every body is never emitted, and its operand is left alone.
    var walker = RefRewriter{ .sema = sema };
    const live_count: u32 = @intCast(sema.air_instructions.len);
    for (tries.items) |inst| {
        const payload = plan.lowered_try_of.get(inst).?.payload;
        for (0..live_count) |user_idx| {
            const user: Air.Inst.Index = @enumFromInt(user_idx);
            if (user == inst) continue;
            // One walk answers both questions: the replacement reports whether it found the
            // instruction, so a hit rewrites the operand and a miss leaves it alone. The
            // membership pre-walk this replaced only repeated the traversal.
            const outcome = try walkInstruction(&walker, user, .{
                .replace = .{ .old = inst, .new = payload.toRef() },
            });
            if (!outcome.ok) {
                return .{ .failure = instructionFailure("operand-walk", tagOf(sema, user)) };
            }
            if (!outcome.found) {
                if (dataHoldsRef(sema, user, inst)) |word| {
                    reportMissedRef(sema, user, inst, word);
                    return .{ .failure = decodeAirFailure("try-lower") };
                }
            }
        }
    }
    return .{ .ok = {} };
}
/// Build the reverse-edge index (`UsersIndex`) with the operand walk, one walk per instruction.
/// Every placement consumer reads it -- the spill analysis, the address-flow closure, the delivery
/// placements, the parameter prologue and `emitSpills` -- so no consumer scans the body per
/// definition before this index exists.
///
/// Two checks keep that substitution honest. The walk's own unmodeled result (`ok = false`) fails: an
/// instruction whose operands the walk cannot enumerate has no edges here, and a missing edge is a
/// value that does not get its slot. The other is `missed_refs`, the per-instruction flags
/// `scanMissedRefs` recorded at plan audit: a flagged instruction names a reference its payload holds
/// and the walk does not report, so its edges are short for the same reason. That flag already
/// refuses the function there, which is what makes this check unreachable; keeping it is what keeps
/// it that way. A failed allocation is neither: `walkInstruction` carries it out as
/// `error.OutOfMemory` before `ok` is read, so it never reaches the wording above.
pub fn buildUsersIndex(
    sema: *Sema,
    emission_order: *const EmissionOrder,
    missed_refs: []const bool,
    index: *UsersIndex,
    gpa: std.mem.Allocator,
) Zcu.SemaError!FailureOr(void) {
    const live_count: u32 = @intCast(sema.air_instructions.len);
    try index.reset(gpa, live_count);
    var collected: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer collected.deinit(gpa);
    var walker = RefReader{ .sema = sema };
    for (0..live_count) |inst_idx| {
        const user: Air.Inst.Index = @enumFromInt(inst_idx);
        // An instruction outside the walked bodies is never emitted, so its edges cannot dangle.
        if (!emission_order.pos_of.contains(user)) continue;
        if (inst_idx < missed_refs.len and missed_refs[inst_idx]) {
            return .{ .failure = emittedBodyFailure(.missed_ref, "use_tag={s} use_inst={d}", .{
                @tagName(tagOf(sema, user)), inst_idx,
            }) };
        }
        collected.clearRetainingCapacity();
        const outcome = try walkInstruction(&walker, user, .{ .collect = &collected });
        if (!outcome.ok) {
            log.debug("walk-unmodeled: use_inst={d}", .{inst_idx});
            return .{ .failure = instructionFailure("operand-walk", tagOf(sema, user)) };
        }
        // A user reads a definition once whatever its operand list says: the placement passes below
        // lay down one load per user, not per mention, so a repeated operand must not become a
        // repeated edge.
        for (collected.items, 0..) |def, k| {
            if (std.mem.indexOfScalar(Air.Inst.Index, collected.items[0..k], def) != null) continue;
            try index.add(gpa, def, user);
        }
    }
    return .{ .ok = {} };
}
/// Analyze the emission order and derive the spill set. A failure names a shape the shared slot
/// machinery cannot carry, so the caller reports it instead of laying down a body that reads a
/// value its resume edge does not define.
pub fn analyzeSpills(
    pt: Zcu.PerThread,
    sema: *Sema,
    emission_order: *EmissionOrder,
    graph: *SuspensionGraph,
    missed_refs: []const bool,
    spill: *SpillPlan,
) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    const view = airViewOf(sema);
    const ip = &zcu.intern_pool;
    const suspend_point_count: u32 = @intCast(emission_order.suspend_points.items.len);
    // The placement passes run for containers and suspend points even when nothing spills, so the index is
    // built (and its walk checked) before the early answer below.
    if ((try buildUsersIndex(sema, emission_order, missed_refs, &emission_order.users, gpa)).failureOrNull()) |failure|
        return .{ .failure = failure };
    if (suspend_point_count == 0) return .{ .ok = {} };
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
        if (!isRegisterValue(tagOf(sema, def))) continue;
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
        var user_cursor = emission_order.users.usersCursor(def);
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
            if (emitsNothing(tagOf(sema, user))) continue;
            needs_slot = needs_slot or graph.crossesSuspend(&emission_order.pos_of, def, user);
        }
        if (!needs_slot) continue;
        if (def_ty.toIntern() == .noreturn_type) return .{ .failure = decodeAirFailure("spill-type") };
        // A definition with no runtime bits cannot need state across a suspension: `Sema.resolveValue`
        // answers the type's one possible value for any ref whose type has one, so every runtime
        // consumer of a zero-width operand is folded away while the body is built and the definition
        // reaches the walk above with no users at all. `needs_slot` therefore stays false for it, and
        // nothing that passes the gate below can be zero-width. Reaching this line means a zero-width
        // definition acquired a reader -- the frontend and the walk disagreeing about what a value is,
        // which is a failed read of the body Sema handed over. The check returns the same family as
        // the other spill refusals instead of panicking on the contradiction.
        if (!has_bits) {
            return .{ .failure = decodeAirFailureFmt(
                "spill-zero-width",
                "inst={d} tag={s}",
                .{ @intFromEnum(def), @tagName(tagOf(sema, def)) },
            ) };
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
            else => return .{ .failure = decodeAirFailure("spill-type") },
        }
        try spill.ty_of.put(gpa, def, def_ty);
        try spill.defs.append(gpa, def);
    }
    spill.total_count = total_count;
    spill.total_bytes = total_bytes;
    return .{ .ok = {} };
}
/// The layout analysis of one `.alloc` local: whether its storage may stay on the native stack or
/// has to move into the coroutine frame, and why. Everything that answers that question lives in
/// this namespace, because the pieces are one argument, not independent topics: a value carries an
/// address in one of a few `State`s, one use does one thing to it (`UseRole`), and the `Flow` walks
/// the derivation closure merging states and recording the first reason a promotion is needed.
/// `Placement` is the answer, `PromotionReason` the closed vocabulary the counts report.
pub const LocalAddress = @This();
/// Why a local is promoted into the coroutine frame. The reason travels with the decision so the
/// counts can say which rule costs what: a rule that blocks nothing is free, and a rule that
/// blocks most locals is the one whose necessity is worth proving.
pub const PromotionReason = enum {
    /// A suspension runs between the storage the local establishes and an access to it, so the
    /// frame is the only storage that outlives the access. The question is asked of the emitted
    /// control-flow graph, which sees both shapes: a suspension in emission order between the
    /// two, and one the loop brings around to execute between two executions of the same access.
    crosses_suspend,
    /// The address reaches a holder the closure cannot follow: a plain call or `zcall` argument,
    /// a return, a store into memory the analysis does not model, an opaque assembly block, an
    /// atomic operation, or an integer operation that loses provenance. The storage has to be
    /// where the holder looks, wherever the address went. A drive argument is not in this set: it
    /// is checked against the drive's own segment, and a later-segment use is UB under spec 6.7.
    address_escape,
    /// A cell a store delivery reads back after the continuation label. Its single write makes
    /// the read stable, but the bytes still have to outlive the suspension, and only the frame
    /// does: the stack alloca is issued once, on the drive that reached it.
    delivery_cell,
};

/// Where a local's storage lives, with the reason a frame placement carries. The union makes the
/// two invalid shapes -- stack with a reason, frame without one -- unrepresentable.
pub const Placement = union(enum) {
    stack,
    frame: PromotionReason,
};

/// The shape a tracked value carries. An address is a pointer the analysis can still name; a
/// carrier holds an address inside a by-value aggregate, optional, union or slice. The carrier is
/// deliberately one bit wide: a field mask buys precision only for aggregates that carry several
/// pointers, while a false positive costs frame bytes and a false negative would be a missed
/// access.
pub const State = enum {
    address,
    carrier,
    /// A local memory cell holding an address. The slice and pointer materializations Sema emits
    /// store a derived pointer into a temporary local before reading it back; following the cell
    /// keeps that load a derivation instead of turning the store into an escape.
    cell_address,
    /// The same, for a cell holding a by-value carrier.
    cell_carrier,
};

/// What one use does with a tracked address. Exactly one member holds per use, because that is
/// the fact the decision reads: the flow asks the segment question for the four read roles,
/// records an escape, and follows a derivation. Modelling it as a union rather than as a set of
/// flags makes the impossible combinations -- a use that both escapes and observes, a store that
/// both derives and is silent -- unrepresentable, and gives the tag table one answer per tag
/// instead of a row of booleans to read.
pub const UseRole = union(enum) {
    /// The emitter lays no instruction down for the record (a dropped debug annotation), so no
    /// emitted instruction reads the local's value. Nothing can cross here and the placement
    /// rule has nothing to ask.
    silent,
    /// The use reads or writes the storage the address names, so it has to hit the storage the
    /// declaring segment produced. The pointer predicates (`*?T`/`*E!T` => bool) are members:
    /// their operand is a pointer and the backend loads through it, which makes them an access
    /// exactly like `load`, not an observation of the value form.
    access,
    /// The use lends the address for one synchronous step and keeps no copy afterwards, so a
    /// read through the holder cannot outlive that step: the `@spawn`/`@resume`/`@cancel` user
    /// operands today, and any later primitive with the same contract (spec 6.7 item 8). Only
    /// the borrow site is asked the segment question, which is why a same-segment argument keeps
    /// its stack home instead of escaping like an ordinary call argument.
    borrow,
    /// The address is read as a value -- compared, tested, prefetched -- and no storage it names
    /// is touched. The width is zero, but the *bits* are the local's identity, so the value has
    /// to be the same one the declaring segment produced: a pointer compare in a later segment
    /// reads the stack slot the first segment left behind. The crossing therefore needs a frame
    /// home exactly like an access does.
    observe,
    /// The use reads a field of a carrier value that is not the address: a slice's length, a
    /// union's tag. The carrier travels inside the aggregate, so the read names the local's value
    /// and has to find the one the declaring segment produced -- but it reads neither the address
    /// bits nor any storage behind them, which is the fact that keeps it apart from `observe` and
    /// `access`. It answers the segment question for the same reason either of them does.
    carrier_field,
    /// The use hands the address to a holder the closure cannot follow: a call argument, a
    /// return, an opaque assembly block, an atomic operation, a switch operand this pass does not
    /// model, a try pointer left in place. A read through the holder can happen in any later
    /// segment, so the storage has to be where the holder looks, wherever the address went.
    escape,
    /// The result still carries the address (or a cell of it), so the flow keeps following it
    /// with this state.
    derive: Derive,

    pub const Derive = struct {
        state: State,
        /// The instruction that receives `state`; a store into a tracked memory cell derives the
        /// cell, not the store instruction.
        target: ?Air.Inst.Index = null,
    };
};

/// A pointer derived from a tracked value. A cell address stays a cell address: loading through
/// it reads the cell's contents, so collapsing it to `address` would lose the load edge.
pub fn derivedPointer(state: State) State {
    return switch (state) {
        .address => .address,
        .carrier => .address,
        .cell_address, .cell_carrier => state,
    };
}

/// The contents state a cell receives when `state` is stored into it. A pointer to a cell is not
/// the cell's contents, so that shape is left to escape rather than propagated as another level.
pub fn cellContent(state: State) ?State {
    return switch (state) {
        .address => .cell_address,
        .carrier => .cell_carrier,
        else => null,
    };
}

/// Join two states a value can carry on different control-flow paths. The lattice is deliberately
/// shallow: a cell state joined with anything else is a conflict, because the value may or may
/// not be the cell of the tracked address and guessing either way would lose the cell edge; a
/// bare address joined with a carrier is the carrier, whose uses fail closed on a load and keep
/// the address tracked otherwise. `null` is a conflict, and the caller turns it into
/// `address_escape`.
pub fn joinState(a: State, b: State) ?State {
    if (a == b) return a;
    return switch (a) {
        .address => switch (b) {
            .carrier => .carrier,
            else => null,
        },
        .carrier => switch (b) {
            .address => .carrier,
            else => null,
        },
        .cell_address, .cell_carrier => null,
    };
}

/// The verdict a tag's use takes with no knowledge of the tracked value's `State`. `null` means
/// the verdict depends on that state, and `Flow.classify`'s per-tag table answers it; every other
/// answer is complete here. The table is the whole classification contract in one place, so a
/// tag is taught its role exactly once.
///
/// The call family is `escape` here because a table that sees only the tag has no site to read,
/// and the fail-closed answer is the safe one: an ordinary call hands the address to a holder the
/// closure cannot follow. The one call that is not an escape -- a `@spawn`'s first drive, which
/// borrows its arguments for that synchronous drive -- is decided by `Flow.classify` from
/// `SpawnFirstCalls` *before* this table is consulted, because the fact that makes it a borrow is
/// the site, not the spelling.
///
/// The value forms of the pointer predicates (`is_null`, `is_non_null`, `is_err`, `is_non_err`)
/// take the tag in a register and are `observe`; their pointer forms belong to `access`, as above.
///
/// A tag this table has not been taught falls through to `escape`.
pub fn useRole(tag: Air.Inst.Tag) ?UseRole {
    return switch (tag) {
        // Pointer predicates: the operand is a pointer, and the tag is read through it.
        .is_null_ptr, .is_non_null_ptr, .is_err_ptr, .is_non_err_ptr => .access,

        // Drive primitives: the address is borrowed for the synchronous execution of this
        // drive and no later segment (spec 6.7 item 8).
        .z_spawn, .z_resume, .z_cancel => .borrow,

        // The address is observed as a value: a compare, a pointer predicate in its register
        // form, a cache hint. The storage the address names is not touched, but the bits are
        // read, so a later-segment observation has to find the same one the declaring segment
        // produced. The `_optimized` spellings are separate AIR tags (`Air.Inst.Tag.fromCmpOp`
        // picks one from the float mode, whatever the operand type), so they belong here beside
        // the strict ones.
        .is_null,
        .is_non_null,
        .is_err,
        .is_non_err,
        .cmp_eq,
        .cmp_neq,
        .cmp_lt,
        .cmp_lte,
        .cmp_gt,
        .cmp_gte,
        .cmp_eq_optimized,
        .cmp_neq_optimized,
        .cmp_lt_optimized,
        .cmp_lte_optimized,
        .cmp_gt_optimized,
        .cmp_gte_optimized,
        .cmp_vector,
        .cmp_vector_optimized,
        .prefetch,
        => .observe,

        // A field of the carrier that is not the address itself. `slice_len` reads the length and
        // `get_union_tag` the tag out of the aggregate that carries the address, so neither the
        // bits nor any storage behind them is read -- the reason this is not `observe`. The value
        // still has to be the declaring segment's, so the segment question applies all the same.
        .get_union_tag,
        .slice_len,
        => .carrier_field,

        // Debug records name a value the flattening drops: the emitter lays no instruction down
        // for them (`emits_nothing`), so no read of the local survives.
        .dbg_var_ptr,
        .dbg_var_val,
        .dbg_arg_inline,
        => .silent,

        // The verdict depends on the tracked state, so the per-tag table below answers it: a cell
        // read derives the cell's contents, a cell store derives the cell, a payload-pointer
        // setter writes the tag and derives, and a byte copy or a published address escapes. The
        // call family is listed here for its own reason -- see the doc comment.
        .br,
        .load,
        .ptr_elem_val,
        .slice_elem_val,
        .store,
        .store_safe,
        .memset,
        .memset_safe,
        .memcpy,
        .memmove,
        .vector_store_elem,
        .set_union_tag,
        .ptr_add,
        .ptr_sub,
        .ptr_elem_ptr,
        .slice_elem_ptr,
        .slice,
        .struct_field_ptr,
        .struct_field_val,
        .struct_field_ptr_index_0,
        .struct_field_ptr_index_1,
        .struct_field_ptr_index_2,
        .struct_field_ptr_index_3,
        .field_parent_ptr,
        .optional_payload_ptr,
        .unwrap_errunion_payload_ptr,
        .unwrap_errunion_err_ptr,
        .optional_payload_ptr_set,
        .errunion_payload_ptr_set,
        .optional_payload,
        .unwrap_errunion_payload,
        .unwrap_errunion_err,
        .ptr_slice_ptr_ptr,
        .ptr_slice_len_ptr,
        .slice_ptr,
        .wrap_optional,
        .wrap_errunion_payload,
        .wrap_errunion_err,
        .array_to_slice,
        .bitcast,
        .addrspace_cast,
        .aggregate_init,
        .union_init,
        .array_elem_val,
        .select,
        => null,

        // Holders the closure cannot follow: a call (whose one borrow-shaped site `Flow.classify`
        // answers before this table is read), a return, an opaque asm block, the atomic family, a
        // switch whose operand this pass does not model, and a try pointer lowering left in place.
        // A reader with no site information -- the post-emission assertion -- therefore reads the
        // family's fail-closed answer straight out of this table, without a second predicate.
        .call,
        .call_always_tail,
        .call_never_tail,
        .call_never_inline,
        .z_call,
        .ret,
        .ret_safe,
        .ret_load,
        .assembly,
        .atomic_load,
        .atomic_store_unordered,
        .atomic_store_monotonic,
        .atomic_store_release,
        .atomic_store_seq_cst,
        .atomic_rmw,
        .cmpxchg_weak,
        .cmpxchg_strong,
        .switch_br,
        .switch_dispatch,
        .loop_switch_br,
        .try_ptr,
        .try_ptr_cold,
        => .escape,

        // A tag this table has not been taught: fail closed.
        else => .escape,
    };
}

/// Whether a tag's use escapes the closure when there is no site to read. The post-emission
/// assertion asks exactly this: the expansion has already replaced every spawn first drive, so a
/// call left in the emitted body is an ordinary one, and the table's own answer is the whole
/// verdict. A tag whose verdict needs the tracked state answers `null` here and is not an escape.
pub fn escapesByTag(tag: Air.Inst.Tag) bool {
    const role = useRole(tag) orelse return false;
    return role == .escape;
}

/// The first-drive call of every `z_spawn` in the emission order. A spawn site's user arguments
/// are operands of the `.call` Sema emitted as the first drive, and that call is a body member
/// until `expandSpawn` replaces it (which happens after the placement), so the users index already
/// reports them. This set is what lets `classify` tell a drive argument -- valid for the synchronous
/// drive, so only the segment test applies -- from an ordinary call argument, which escapes.
pub const SpawnFirstCalls = struct {
    calls: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,

    pub fn collect(self: *SpawnFirstCalls, sema: *Sema, emission_order: *const EmissionOrder) Zcu.SemaError!void {
        const gpa = sema.gpa;
        const tags = sema.air_instructions.items(.tag);
        const datas = sema.air_instructions.items(.data);
        for (emission_order.order.items) |inst| {
            if (tags[@intFromEnum(inst)] != .z_spawn) continue;
            const spawn = airViewOf(sema).extraData(
                Air.ZSpawn,
                datas[@intFromEnum(inst)].ty_pl.payload,
            ).data;
            const first_call = spawn.first_call.toIndexAllowNone() orelse continue;
            try self.calls.put(gpa, first_call, {});
        }
    }

    pub fn deinit(self: *SpawnFirstCalls, gpa: std.mem.Allocator) void {
        self.calls.deinit(gpa);
    }

    pub fn contains(self: *const SpawnFirstCalls, inst: Air.Inst.Index) bool {
        return self.calls.contains(inst);
    }
};

/// Walk the address derivations of one local and decide whether every storage access stays in the
/// local's segment. The closure is a worklist over the reverse-edge index; a value is queued when it
/// first becomes tracked, and a use is classified against the tracked operand that reached it. The
/// spawn first-call set is decoded once and shared by every local's flow.
/// Unknown shapes and every role the table cannot name fall back to `escape`: this analysis can only
/// cost frame bytes, never leave a stack address a later segment can read.
pub const Flow = struct {
    sema: *Sema,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    spawn_first_calls: *const SpawnFirstCalls,
    walker: *RefReader,
    local_inst: Air.Inst.Index,
    states: std.AutoHashMapUnmanaged(Air.Inst.Index, State) = .empty,
    worklist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    collected: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    fired: std.EnumSet(PromotionReason) = .initEmpty(),
    first_reason: ?PromotionReason = null,
    first_use: ?u32 = null,

    pub fn init(
        sema: *Sema,
        emission_order: *const EmissionOrder,
        graph: *SuspensionGraph,
        spawn_first_calls: *const SpawnFirstCalls,
        walker: *RefReader,
        local_inst: Air.Inst.Index,
    ) Zcu.SemaError!Flow {
        var flow = Flow{
            .sema = sema,
            .emission_order = emission_order,
            .graph = graph,
            .spawn_first_calls = spawn_first_calls,
            .walker = walker,
            .local_inst = local_inst,
        };
        try flow.states.put(sema.gpa, local_inst, .address);
        try flow.worklist.append(sema.gpa, local_inst);
        return flow;
    }

    pub fn deinit(self: *Flow) void {
        self.states.deinit(self.sema.gpa);
        self.worklist.deinit(self.sema.gpa);
        self.collected.deinit(self.sema.gpa);
    }

    /// Record one rule hit. The reported reason is the first use by instruction index; an escape
    /// wins a tie because it moves the local into the frame without any crossing question.
    pub fn note(self: *Flow, reason: PromotionReason, use_inst: Air.Inst.Index) void {
        self.fired.insert(reason);
        const use_index: u32 = @intFromEnum(use_inst);
        const replace = if (self.first_use) |first| blk: {
            if (use_index < first) break :blk true;
            if (use_index > first) break :blk false;
            break :blk self.first_reason != .address_escape and reason == .address_escape;
        } else true;
        if (replace) {
            self.first_reason = reason;
            self.first_use = use_index;
        }
    }

    /// Note the `crosses_suspend` verdict for one storage access, when the graph separates the use
    /// from the allocation. The local's storage is established where the allocation runs, and an
    /// allocation that runs again -- a loop body re-executing it -- gives its own fresh storage,
    /// which is why the graph query starts there and cuts every path that comes back through it.
    pub fn noteCrossesSuspend(self: *Flow, use_inst: Air.Inst.Index) void {
        // Every caller hands in an instruction the recording laid down: the order list itself, or a
        // reader the users index reported (that index only holds laid-down users). A miss means the
        // body collection and the recording disagree, which is an internal invariant break, not a shape
        // whose storage should be promoted.
        if (!self.emission_order.pos_of.contains(use_inst)) {
            abortCompilation("local address flow saw a use outside the emission order: inst={d}", .{
                @intFromEnum(use_inst),
            });
        }
        if (liveAcrossSuspend(self.graph, &self.emission_order.pos_of, .local, self.local_inst, use_inst))
            self.note(.crosses_suspend, use_inst);
    }

    pub fn merge(self: *Flow, result: Air.Inst.Index, state: State) Zcu.SemaError!void {
        if (self.states.get(result)) |existing| {
            const joined = joinState(existing, state) orelse {
                // The paths disagree in a way the lattice cannot represent, so the value may be read
                // as either shape and the local has to be where every holder looks. The placement
                // reason stays `address_escape` (the log schema's closed vocabulary); this event
                // names the actual cause, so a real publication and a join that fell back are
                // distinguishable in the transcript.
                log.debug("local-state-join: inst={d} existing={s} incoming={s}", .{
                    @intFromEnum(result), @tagName(existing), @tagName(state),
                });
                self.note(.address_escape, result);
                return;
            };
            if (joined == existing) return;
            try self.states.put(self.sema.gpa, result, joined);
            // A refinement changes what the users see, so replay them. The lattice is finite and the
            // only refinement is `address` -> `carrier`, so this happens at most once per value.
            try self.worklist.append(self.sema.gpa, result);
            return;
        }
        try self.states.put(self.sema.gpa, result, state);
        try self.worklist.append(self.sema.gpa, result);
    }

    pub fn trackedOperandState(self: *Flow, user: Air.Inst.Index) Zcu.SemaError!?State {
        self.collected.clearRetainingCapacity();
        const outcome = try walkInstruction(self.walker, user, .{ .collect = &self.collected });
        // `buildUsersIndex` refuses the whole body when this walk cannot read an instruction, so a
        // reader the index reported cannot fail here. Degrading to a bare address would claim the
        // local's isolation is unproven in a direction the analysis cannot justify; the invariant
        // break is loud instead.
        if (!outcome.ok) {
            abortCompilation("operand walk refused a reader the users index reported: tag={s}", .{
                @tagName(tagOf(self.sema, user)),
            });
        }
        var found: ?State = null;
        for (self.collected.items) |operand| {
            const state = self.states.get(operand) orelse continue;
            const existing = found orelse {
                found = state;
                continue;
            };
            // Two aggregands carrying different shapes are a conflict; the caller turns `null` into
            // `escape`, the same answer `merge` gives to the same disagreement.
            found = joinState(existing, state) orelse return null;
        }
        return found;
    }

    pub fn refIs(ref: Air.Inst.Ref, inst: Air.Inst.Index) bool {
        const index = ref.toIndexAllowNone() orelse return false;
        return index == inst;
    }

    /// Classify one use of a tracked address. The first-drive set answers the call family, because
    /// the fact that makes a spawn's own call a borrow is the site and not the spelling; every
    /// other tag is answered by `useRole`, which leaves `null` exactly for the tags whose verdict
    /// depends on the tracked state. That per-tag table owns the state, the target operand and the
    /// state-specific escapes; a tag `useRole` returned non-null for never reaches it.
    ///
    /// A new arm needs a same-segment pin and a cross-segment pin: an arm that reads the wrong
    /// operand can invert the direction while both the corpus and the counts stay green.
    pub fn classify(self: *Flow, tracked: Air.Inst.Index, user: Air.Inst.Index) Zcu.SemaError!UseRole {
        const tag = tagOf(self.sema, user);
        // `tracked` comes from the worklist, and every worklist entry is put there by `init` or `merge`
        // after its state was recorded, so a miss means this analysis lost its own table. The old
        // fallback answered "this use neither accesses nor escapes" -- and an unrecorded address read
        // was then left on the stack, which a resume reads as the previous segment's storage.
        const tracked_state = self.states.get(tracked) orelse abortCompilation(
            "local address flow lost the state of a tracked use: inst={d} use_inst={d}",
            .{ @intFromEnum(tracked), @intFromEnum(user) },
        );
        // The site before the tag: a spawn's first drive borrows the addresses its user arguments
        // hold for exactly that drive, and `SpawnFirstCalls` holds the call instructions that are
        // one. Every other call keeps the table's `escape`.
        if (self.spawn_first_calls.contains(user)) return .borrow;
        if (useRole(tag)) |role| return role;
        switch (tag) {
            // A branch hands its operand to the block, and the block's result is what every later
            // consumer names: the address travels through a value the analysis still follows, and the
            // reads of that result are classified like any other. Writing the block's result slot is
            // not a memory access here -- the slot is how the value moves, not where the local lives.
            .br => {
                const branch = dataOf(self.sema, user).br;
                if (!refIs(branch.operand, tracked)) return .silent;
                return .{ .derive = .{ .state = tracked_state, .target = branch.block_inst } };
            },

            .load => {
                return switch (tracked_state) {
                    .address => .access,
                    .carrier => .escape,
                    .cell_address => .{ .derive = .{ .state = .address } },
                    .cell_carrier => .{ .derive = .{ .state = .carrier } },
                };
            },
            .ptr_elem_val, .slice_elem_val => {
                const bin = dataOf(self.sema, user).bin_op;
                if (refIs(bin.lhs, tracked)) {
                    return switch (tracked_state) {
                        .cell_address => .{ .derive = .{ .state = .address } },
                        .cell_carrier => .{ .derive = .{ .state = .carrier } },
                        else => .access,
                    };
                }
                if (refIs(bin.rhs, tracked)) return .escape;
                return .silent;
            },
            .store, .store_safe => {
                const bin = dataOf(self.sema, user).bin_op;
                if (refIs(bin.lhs, tracked)) return .access;
                if (!refIs(bin.rhs, tracked)) return .silent;
                const dest = bin.lhs.toIndexAllowNone() orelse return .escape;
                if (dest == self.local_inst) return .escape;
                if (tagOf(self.sema, dest) != .alloc) return .escape;
                const content = cellContent(tracked_state) orelse return .escape;
                return .{ .derive = .{ .state = content, .target = dest } };
            },
            .memset, .memset_safe, .memcpy, .memmove => {
                const bin = dataOf(self.sema, user).bin_op;
                if (refIs(bin.lhs, tracked) or refIs(bin.rhs, tracked)) {
                    // `classify` runs once per tracked instruction, so when both operands are tracked
                    // the lhs answer below does not hide the rhs: the source value's own flow
                    // classifies this instruction again with the source as `tracked`, and that call
                    // is the one that can report the byte copy's escape.
                    //
                    // The destination is an access. `memset`'s rhs is a value, and a pointer
                    // hidden in that value is being written into memory, which is an escape.
                    if (tag == .memset or tag == .memset_safe) {
                        if (refIs(bin.rhs, tracked)) return .escape;
                        return .access;
                    }
                    // A memory cell's contents are not modeled across a byte copy: moving them
                    // could put the address in a holder the closure never sees.
                    if (tracked_state == .cell_address or tracked_state == .cell_carrier) {
                        return .escape;
                    }
                    return .access;
                }
                return .silent;
            },
            .vector_store_elem => {
                const vector_ptr = dataOf(self.sema, user).vector_store_elem.vector_ptr;
                if (refIs(vector_ptr, tracked)) return .access;
                return .escape;
            },
            .set_union_tag => {
                const bin = dataOf(self.sema, user).bin_op;
                if (refIs(bin.lhs, tracked)) return .access;
                if (refIs(bin.rhs, tracked)) return .escape;
                return .silent;
            },

            .ptr_add, .ptr_sub, .ptr_elem_ptr, .slice_elem_ptr, .slice => {
                const bin = airViewOf(self.sema).extraData(Air.Bin, dataOf(self.sema, user).ty_pl.payload).data;
                if (refIs(bin.lhs, tracked)) {
                    if (tag == .slice) {
                        if (tracked_state == .cell_address or tracked_state == .cell_carrier) {
                            return .escape;
                        }
                        return .{ .derive = .{ .state = .carrier } };
                    }
                    return .{ .derive = .{ .state = derivedPointer(tracked_state) } };
                }
                if (refIs(bin.rhs, tracked)) return .escape;
                return .silent;
            },
            .struct_field_ptr, .struct_field_val => {
                const field = airViewOf(self.sema).extraData(
                    Air.StructField,
                    dataOf(self.sema, user).ty_pl.payload,
                ).data;
                if (refIs(field.struct_operand, tracked)) {
                    return .{ .derive = .{ .state = derivedPointer(tracked_state) } };
                }
                return .silent;
            },
            .struct_field_ptr_index_0,
            .struct_field_ptr_index_1,
            .struct_field_ptr_index_2,
            .struct_field_ptr_index_3,
            => {
                if (!refIs(dataOf(self.sema, user).ty_op.operand, tracked)) return .silent;
                return .{ .derive = .{ .state = derivedPointer(tracked_state) } };
            },
            .field_parent_ptr => {
                const field = airViewOf(self.sema).extraData(
                    Air.FieldParentPtr,
                    dataOf(self.sema, user).ty_pl.payload,
                ).data;
                if (refIs(field.field_ptr, tracked)) {
                    return .{ .derive = .{ .state = derivedPointer(tracked_state) } };
                }
                return .silent;
            },
            .optional_payload_ptr,
            .unwrap_errunion_payload_ptr,
            .unwrap_errunion_err_ptr,
            .optional_payload_ptr_set,
            .errunion_payload_ptr_set,
            .optional_payload,
            .unwrap_errunion_payload,
            .unwrap_errunion_err,
            .ptr_slice_ptr_ptr,
            .ptr_slice_len_ptr,
            .slice_ptr,
            => {
                if (!refIs(dataOf(self.sema, user).ty_op.operand, tracked)) return .silent;
                // The two payload setters also write the tag, which is a storage access; the
                // segment question is the one an access asks, and a derivation asks it too, so the
                // single `derive` verdict covers both and the write needs no second answer.
                return .{ .derive = .{ .state = derivedPointer(tracked_state) } };
            },
            .wrap_optional, .wrap_errunion_payload, .wrap_errunion_err => {
                if (!refIs(dataOf(self.sema, user).ty_op.operand, tracked)) return .silent;
                if (tracked_state == .cell_address or tracked_state == .cell_carrier) return .escape;
                return .{ .derive = .{ .state = .carrier } };
            },
            .array_to_slice => {
                if (!refIs(dataOf(self.sema, user).ty_op.operand, tracked)) return .silent;
                if (tracked_state == .cell_address or tracked_state == .cell_carrier) return .escape;
                return .{ .derive = .{ .state = .carrier } };
            },
            .bitcast, .addrspace_cast => {
                if (!refIs(dataOf(self.sema, user).ty_op.operand, tracked)) return .silent;
                return .{ .derive = .{ .state = tracked_state } };
            },
            .aggregate_init, .union_init => {
                const state = try self.trackedOperandState(user) orelse return .escape;
                if (state == .cell_address or state == .cell_carrier) return .escape;
                return .{ .derive = .{ .state = .carrier } };
            },
            .array_elem_val => {
                const bin = dataOf(self.sema, user).bin_op;
                if (refIs(bin.lhs, tracked)) return .{ .derive = .{ .state = .address } };
                if (refIs(bin.rhs, tracked)) return .escape;
                return .silent;
            },
            .select => {
                const state = try self.trackedOperandState(user) orelse return .escape;
                if (state == .cell_address or state == .cell_carrier) return .escape;
                return .{ .derive = .{ .state = .address } };
            },

            // `useRole` returned `null` for this tag, so the per-tag table owes it an answer: a
            // miss means the two tables disagree, which is an internal break, not a shape. A tag
            // `useRole` has not been taught is `escape` there and never gets here.
            else => abortCompilation("local address flow has no detail for a derived tag: tag={s}", .{
                @tagName(tag),
            }),
        }
    }

    pub fn solve(self: *Flow) Zcu.SemaError!void {
        var cursor: usize = 0;
        while (cursor < self.worklist.items.len) : (cursor += 1) {
            const tracked = self.worklist.items[cursor];
            var users = self.emission_order.users.usersCursor(tracked);
            while (users.next()) |user| {
                // The verdict is exhaustive by construction: one union member per use, so the four
                // read roles are one arm instead of four flags that could disagree.
                switch (try self.classify(tracked, user)) {
                    // A dropped record lays no instruction down: nothing can cross it.
                    .silent => {},
                    // A holder the closure cannot follow frames the local without asking the
                    // segment question: the address is where the holder will look for it.
                    .escape => self.note(.address_escape, user),
                    // These four read something the declaring segment produced -- the storage
                    // behind the address, the address bits, or a sibling field of the aggregate
                    // that carries it -- so all four ask the segment question. A borrow asks it
                    // too: it ends with the synchronous step that lent the address.
                    .access, .borrow, .observe, .carrier_field => self.noteCrossesSuspend(user),
                    // A derivation in a later segment observes the local's address after the
                    // segment that declared it ended. That is the zero-width address-stability
                    // case (`@intFromPtr(&e)` after a yield) as well as an ordinary pointer
                    // derivation; a derivation in the same segment only propagates state.
                    .derive => |derive| {
                        self.noteCrossesSuspend(user);
                        try self.merge(derive.target orelse user, derive.state);
                    },
                }
            }
        }
    }

    /// Return the placement the closure reached: `.stack` when no rule held, `.frame` with the first
    /// reported reason otherwise. The reason is the first use by instruction index; an escape wins a
    /// tie because it moves the local into the frame without any crossing question (see `note`).
    pub fn decide(self: *Flow) LocalAddress.Placement {
        const reason = self.first_reason orelse return .stack;
        var fired_it = self.fired.iterator();
        while (fired_it.next()) |hidden| {
            if (hidden == reason) continue;
            log.debug("local-promotion-also: inst={d} reason={s} also_reason={s}", .{
                @intFromEnum(self.local_inst), @tagName(reason), @tagName(hidden),
            });
        }
        return .{ .frame = reason };
    }
};

/// Place a local: `.stack` when the address-flow closure finds no reason to promote it, `.frame`
/// with the reason otherwise.
///
/// The decision is the address-flow closure above: every storage access reached from the local has to
/// share one segment with the storage the allocation establishes, and every other role either derives
/// another address/carrier or escapes to a holder the analysis cannot follow. A missed promotion
/// leaves a stack address a resumed segment can read, so the classification table fails closed.
pub fn decidePlacement(
    sema: *Sema,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    spawn_first_calls: *const SpawnFirstCalls,
    walker: *RefReader,
    local_inst: Air.Inst.Index,
    delivery_cell: bool,
) Zcu.SemaError!LocalAddress.Placement {
    // `local_insts` is collected from the body tree, and a successful recording covers every member of
    // every body it collects: main, each cleanup body, and each container child. A miss means the
    // collection and the recording disagree, so fail loudly instead of framing the local for a
    // reason the analysis cannot name.
    if (!emission_order.pos_of.contains(local_inst)) {
        abortCompilation("an alloc collected from a body is outside the emission order: inst={d}", .{
            @intFromEnum(local_inst),
        });
    }
    var flow = try Flow.init(sema, emission_order, graph, spawn_first_calls, walker, local_inst);
    defer flow.deinit();
    // The delivery re-reads this cell after the continuation label, which is an access the
    // source does not have: a suspended read that a resumed segment performs, exactly the shape
    // the crossing rule exists for. Noting it at the allocation makes it the first reason, and
    // that is right -- without the delivery there would be no reason at all.
    if (delivery_cell) flow.note(.delivery_cell, local_inst);
    try flow.solve();
    return flow.decide();
}
test "the local use role table separates pointer predicates from value predicates" {
    // `*?T => bool` and `*E!T => bool` read the tag through the operand, so they are accesses.
    // The value forms take the tag in a register and observe no storage. Lumping the two lists
    // together is the classification mistake that leaves a later-segment tag read on the stack,
    // and it is invisible to the corpus whenever a sibling payload-pointer derivation happens to
    // cover the same crossing.
    for ([_]Air.Inst.Tag{ .is_null_ptr, .is_non_null_ptr, .is_err_ptr, .is_non_err_ptr }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, .access), LocalAddress.useRole(tag));
    }
    // The borrow contract is what lets a same-segment spawn argument keep its stack home.
    for ([_]Air.Inst.Tag{ .z_spawn, .z_resume, .z_cancel }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, .borrow), LocalAddress.useRole(tag));
    }
    // An observation reads the address value with no instruction for the storage. It still asks the
    // segment question: a compare in a later segment reads whatever the slot holds then, which is
    // the previous segment's storage. The `_optimized` spellings are distinct AIR tags, and
    // `fromCmpOp` picks one from the float mode whatever the operand type, so a pointer compare in
    // an optimized float scope lands on them; leaving them to the `else` arm would file a crossing
    // as an escape and hide it in the reason counts.
    for ([_]Air.Inst.Tag{
        .is_null,          .is_non_null,
        .is_err,           .is_non_err,
        .cmp_eq,           .cmp_neq,
        .cmp_lt,           .cmp_lte,
        .cmp_gt,           .cmp_gte,
        .cmp_eq_optimized, .cmp_neq_optimized,
        .cmp_lt_optimized, .cmp_lte_optimized,
        .cmp_gt_optimized, .cmp_gte_optimized,
        .cmp_vector,       .cmp_vector_optimized,
        .prefetch,
    }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, .observe), LocalAddress.useRole(tag));
    }
    // A carrier field that is not the address is not an observation: `slice_len` reads the length
    // and `get_union_tag` the tag out of the aggregate the address travels in. Neither reads the
    // bits, so neither belongs with the compares -- but the value must still be the declaring
    // segment's, so the role asks the same segment question.
    for ([_]Air.Inst.Tag{ .slice_len, .get_union_tag }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, .carrier_field), LocalAddress.useRole(tag));
    }
    // A dropped debug record reads nothing: the emitter lays no instruction down for it.
    for ([_]Air.Inst.Tag{ .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, .silent), LocalAddress.useRole(tag));
    }
    // The table is total over the enum; a tag added upstream lands on the `else` (escape) branch
    // instead of being silently unclassified.
    for (std.enums.values(Air.Inst.Tag)) |tag| _ = LocalAddress.useRole(tag);
}
test "the call family is an escape in the table and a borrow only at a spawn's first drive" {
    // The verdict for a call is a property of its *site*: an ordinary call hands the address to a
    // holder the closure cannot follow, while a `@spawn`'s first drive borrows it for that drive.
    // The table therefore answers `escape` for the whole family -- the fail-closed answer, and the
    // one the post-emission assertion reads without needing a site -- and `Flow.classify` answers
    // `borrow` for a call `SpawnFirstCalls` names before the table is consulted.
    //
    // Two failure modes are worth naming. A call spelling added upstream and filed nowhere lands on
    // the `else` arm, which is also `escape`, so the assertion stays sound but the borrow site would
    // be lost for that spelling; a spelling filed as `null` would reach the per-tag table, which has
    // no call arm, and abort. Both are why the family is one list in the escape group.
    for ([_]Air.Inst.Tag{ .call, .call_always_tail, .call_never_tail, .call_never_inline }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, .escape), LocalAddress.useRole(tag));
    }
    // The neighbor that is easy to confuse with this family: `z_call` is the caller-side suspension
    // and escapes on its own, with no borrow-shaped site at all.
    try std.testing.expectEqual(@as(?LocalAddress.UseRole, .escape), LocalAddress.useRole(.z_call));
    // Every tag whose verdict depends on the tracked state answers `null` here; the per-tag table
    // owns those. This is the one shape the two halves share, so it is pinned.
    for ([_]Air.Inst.Tag{ .load, .store, .br, .ptr_add, .aggregate_init, .select }) |tag| {
        try std.testing.expectEqual(@as(?LocalAddress.UseRole, null), LocalAddress.useRole(tag));
    }
}
