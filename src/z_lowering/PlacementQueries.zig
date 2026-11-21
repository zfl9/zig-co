//! Placement segment queries in the lowering pass.
//!
//! Each public function answers whether a value's readers stay in the segment that produces or
//! delivers it. `SlotLayout` turns that answer into a placement; this module only reads the
//! emission order's user/delivery index and the suspension graph. The guards on those inputs are
//! preconditions, not a check of the placement decision.

// Navigation map (file order; every section banner repeats the name below).
//   Placement segment queries
// ==== Placement segment queries ====
const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");

const AirView = @import("./AirView.zig");
const Delivery = @import("./Delivery.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const CallResultTarget = Delivery.CallResultTarget;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;

/// Whether every read of a z instruction's result stays in the segment that produces it, so that no
/// suspension ever stands between the value and a read of it. Both kinds of z instruction that carry
/// a result use it: a call site's callee writes the result in the segment that resumes past the z
/// instruction, and a yield's resume value save stores the `.resuming` payload's value into its slot in that
/// same segment, so in both cases the reads are the caller's own uses and no later write reaches the
/// slot.
///
/// The z instruction is a suspend point, so its live range starts at the continuation; the graph query
/// knows that, and it also knows about the read a loop carries back, which the read's emission position
/// alone cannot show. Only a read the users index recorded counts: the index holds the laid-down
/// instructions and their operand edges, so a superseded Sema index and a reader the walk cannot
/// enumerate have no edge and cannot move the value into the frame.
pub fn zInstResultStaysInSegment(
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    z_inst: Air.Inst.Index,
) bool {
    // Both callers hand in an instruction their own body-tree scans produced (`call_result_slot_requests`
    // and `yield_slot_requests`), and a successful recording covers every member of every body it
    // collects. A miss is therefore the collection and the recording disagreeing, not a shape: answering
    // `false` would put the value in a frame slot the correct answer may not need, and would leave the
    // inconsistency that produced it silently in place.
    if (!emission_order.pos_of.contains(z_inst)) {
        abortCompilation("a z instruction carrying a placement request is outside the emission order: inst={d}", .{
            @intFromEnum(z_inst),
        });
    }
    var users = emission_order.users.usersCursor(z_inst);
    while (users.next()) |user| {
        if (user == z_inst) continue;
        // A record the emitter lays no instruction down for reads nothing, so it cannot move the
        // value out of the segment that delivers it. Asking the same set here that `SpillAnalysis.analyze`
        // and `placeReads` ask keeps the five placement sites agreeing on what a reader is: a value
        // held in the frame for a dropped record would take a slot no emitted instruction reads.
        if (TagSets.emitsNothing(AirView.tagOf(emission_order.sema, user))) continue;
        // The result is delivered by the segment that resumes past the z instruction, and the reads
        // that share that segment never see a suspension between the two. A read a loop carries back
        // does, even though it is written down in this same segment: the z instruction's own earlier
        // execution is what wrote the slot the read finds.
        const live_kind: SuspensionGraph.LiveAcrossSuspendKind = .z_inst;
        if (SuspensionGraph.liveAcrossSuspend(graph, &emission_order.pos_of, live_kind, z_inst, user)) return false;
    }
    return true;
}

/// The comparison core, split from the Sema accessor so a unit test can pin the rule on its own: the
/// check is an exact comparison rather than a scan of the instruction words, because an unrelated
/// instruction holding the same integer would otherwise cost the container its stack placement.
fn brNamesContainer(tag: Air.Inst.Tag, data: Air.Inst.Data, block_inst: Air.Inst.Index) bool {
    if (tag != .br) return false;
    const br_data = data.br;
    if (br_data.block_inst == block_inst) return true;
    const operand_inst = br_data.operand.toIndexAllowNone() orelse return false;
    return operand_inst == block_inst;
}

/// Whether a value container's slot can live on the native stack instead of in the frame. The slot
/// is written by the delivery -- the `br` that breaks out of the container, or a call site that hands
/// the callee the container's pointer and so writes it in the segment that resumes the body past the
/// z instruction -- and read by the container's consumers. A read a suspension separates from a
/// delivery reads storage that no longer exists, so every read has to share one segment with every
/// delivery. The deliveries are not compared with each other: they sit in arms that exclude one
/// another, only one of them executes, and a read only has to share a segment with the one that did.
///
/// Anchoring the query on the deliveries is what makes its answer the right one. A delivery that runs
/// again writes the slot again, so a path that comes back around through it delivers the value the
/// read is after; a *read* that runs again establishes nothing, so anchoring on one would hide the
/// crossing a loop creates. The container instruction is not an anchor either: it is the header
/// standing before the body that breaks out of it, and it never writes the slot.
pub fn valueContainerStaysInSegment(
    sema: *Sema,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    call_result_target: *const std.AutoHashMapUnmanaged(Air.Inst.Index, CallResultTarget),
    container_inst: Air.Inst.Index,
) Zcu.SemaError!bool {
    const gpa = sema.gpa;
    var deliveries: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer deliveries.deinit(gpa);
    var reads: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer reads.deinit(gpa);
    // The operand index is the read side: every laid-down instruction whose operand walk names the
    // container. A lowered-try stand-in reads like a member; a superseded Sema index has no edge.
    var users = emission_order.users.usersCursor(container_inst);
    while (users.next()) |user| {
        if (user == container_inst) continue;
        // Same filter, same reason as `zInstResultStaysInSegment`: a dropped record is not a
        // reader the slot exists for.
        if (TagSets.emitsNothing(AirView.tagOf(sema, user))) continue;
        try reads.append(gpa, user);
    }
    // The target index is the delivery side: writing the container's slot by branching to it is not
    // an operand read, so the users index cannot report it.
    if (emission_order.branches_of.get(container_inst)) |brs| {
        for (brs.items) |br| {
            // A branch that also carries the container's value is a read the index above already
            // holds; only the target-only shape is a delivery.
            if (AirView.dataOf(sema, br).br.operand.toIndexAllowNone()) |operand_inst| {
                if (operand_inst == container_inst) continue;
            }
            alwaysAssert(
                brNamesContainer(.br, AirView.dataOf(sema, br), container_inst),
                "container target index entry does not name the container",
                .{},
            );
            try deliveries.append(gpa, br);
        }
    }
    var call_result_target_it = call_result_target.iterator();
    while (call_result_target_it.next()) |entry| {
        const targets_container = switch (entry.value_ptr.*) {
            .container => |container| container == container_inst,
            else => false,
        };
        if (!targets_container) continue;
        try deliveries.append(gpa, entry.key_ptr.*);
    }
    for (deliveries.items) |delivery| {
        for (reads.items) |read| {
            if (SuspensionGraph.liveAcrossSuspend(graph, &emission_order.pos_of, .container, delivery, read)) return false;
        }
    }
    // A container no delivery writes has no segment this pass can anchor on, so its reads are compared
    // with each other: the segment a read executes in has to be the segment the value exists in,
    // whoever wrote it. Only that shape takes this arm. A container that does have deliveries has had
    // every delivery/read pair answered above, which is the whole question -- running this comparison
    // as well would re-anchor on `reads.items[0]`, an arbitrary read with no claim to represent the
    // segment the value lives in, and its answer would then overrule the one the deliveries gave.
    //
    // The arm is a guard rather than an observation: every container collected into
    // `PlanTables.value_containers` is a `block`, a `loop` or a `dbg_inline_block` with a value, and
    // such a value is produced only by the `br` that breaks out of the container, which is a delivery
    // (or by a call site that hands the callee the container's pointer, which is one too). A
    // collection rule that grew past those three tags would be the first shape to reach it.
    if (deliveries.items.len == 0 and reads.items.len > 1) {
        for (reads.items[1..]) |read| {
            if (!graph.isSameSegment(&emission_order.pos_of, reads.items[0], read)) return false;
        }
    }
    return true;
}

test "a br names a container through its target or its operand, and nothing else does" {
    const container: Air.Inst.Index = @enumFromInt(7);
    const other: Air.Inst.Index = @enumFromInt(9);
    // The delivery: the branch targets the container, so it writes the container's slot.
    try std.testing.expect(brNamesContainer(
        .br,
        .{ .br = .{ .block_inst = container, .operand = other.toRef() } },
        container,
    ));
    // A branch carrying the container's value reads it.
    try std.testing.expect(brNamesContainer(
        .br,
        .{ .br = .{ .block_inst = other, .operand = container.toRef() } },
        container,
    ));
    // An unrelated branch must not count: counting it would promote the slot into the frame.
    try std.testing.expect(!brNamesContainer(
        .br,
        .{ .br = .{ .block_inst = other, .operand = other.toRef() } },
        container,
    ));
    // A comptime operand carries no index to compare.
    try std.testing.expect(!brNamesContainer(
        .br,
        .{ .br = .{ .block_inst = other, .operand = .none } },
        container,
    ));
    // Only branches are considered at all.
    try std.testing.expect(!brNamesContainer(
        .block,
        .{ .br = .{ .block_inst = container, .operand = .none } },
        container,
    ));
}
