//! Placement segment checks in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Placement segment checks
// ==== Placement segment checks ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const CallResultTarget = @import("./plan_build.zig").CallResultTarget;
const EmissionOrder = @import("./plans.zig").EmissionOrder;
const RefReader = @import("./operand_walk.zig").RefReader;
const SuspensionGraph = @import("./SuspensionGraph.zig").SuspensionGraph;
const TagSets = @import("./plans.zig").TagSets;
const abortCompilation = @import("./common.zig").abortCompilation;
const alwaysAssert = @import("./common.zig").alwaysAssert;
const dataOf = @import("./air_view.zig").dataOf;
const emitsNothing = @import("./plans.zig").emitsNothing;
const liveAcrossSuspend = @import("./SuspensionGraph.zig").liveAcrossSuspend;
const log = @import("./common.zig").log;
const tagOf = @import("./air_view.zig").tagOf;
const walkInstruction = @import("./plan_build.zig").walkInstruction;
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
pub fn zInstResultReadsStayInSegment(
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
        // value out of the segment that delivers it. Asking the same set here that `analyzeSpills`
        // and `placeReads` ask keeps the five placement sites agreeing on what a reader is: a value
        // held in the frame for a dropped record would take a slot no emitted instruction reads.
        if (emitsNothing(tagOf(emission_order.sema, user))) continue;
        // The result is delivered by the segment that resumes past the z instruction, and the reads
        // that share that segment never see a suspension between the two. A read a loop carries back
        // does, even though it is written down in this same segment: the z instruction's own earlier
        // execution is what wrote the slot the read finds.
        if (liveAcrossSuspend(graph, &emission_order.pos_of, .z_inst, z_inst, user)) return false;
    }
    return true;
}
/// The comparison core, split from the Sema accessor so a unit test can pin the rule on its own: the
/// check is an exact comparison rather than a scan of the instruction words, because an unrelated
/// instruction holding the same integer would otherwise cost the container its stack placement.
pub fn brNamesContainer(tag: Air.Inst.Tag, data: Air.Inst.Data, block_inst: Air.Inst.Index) bool {
    if (tag != .br) return false;
    const br_data = data.br;
    if (br_data.block_inst == block_inst) return true;
    const operand_inst = br_data.operand.toIndexAllowNone() orelse return false;
    return operand_inst == block_inst;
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
pub fn valueContainerReadsStayInSegment(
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
        // Same filter, same reason as `zInstResultReadsStayInSegment`: a dropped record is not a
        // reader the slot exists for.
        if (emitsNothing(tagOf(sema, user))) continue;
        try reads.append(gpa, user);
    }
    // The target index is the delivery side: writing the container's slot by branching to it is not
    // an operand read, so the users index cannot report it.
    if (emission_order.branches_of.get(container_inst)) |brs| {
        for (brs.items) |br| {
            // A branch that also carries the container's value is a read the index above already
            // holds; only the target-only shape is a delivery.
            if (dataOf(sema, br).br.operand.toIndexAllowNone()) |operand_inst| {
                if (operand_inst == container_inst) continue;
            }
            alwaysAssert(
                brNamesContainer(.br, dataOf(sema, br), container_inst),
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
            if (liveAcrossSuspend(graph, &emission_order.pos_of, .container, delivery, read)) return false;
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
pub const PayloadWindow = struct {
    /// The full payload every tag's member fits inside. The `Air.Inst.Data` union stores no member
    /// wider than this, asserted by the comptime block below.
    pub const bytes: usize = 8;

    /// Tags whose `Air.Inst.Data` member is narrower than the payload window. A scan that reads the whole
    /// payload instead reaches bytes the instruction never wrote - the reused instruction array still
    /// holds another instruction's payload there, and a leftover can decode as a live reference, which
    /// is indistinguishable from a member the operand walk does not enumerate. The member is the tag's
    /// own statement in `Air.zig` ("Uses the `X` field."), and `work/tools/gates/check-air-data-lockstep.py`
    /// re-derives this list from that file, compares it with the member the operand walk consults, and
    /// fails when either drifts. A tag missing here keeps the full window, so an upstream tag this table
    /// has not been taught cannot narrow a scan. Undocumented tags adjudicated by reading the
    /// writer live in `code_cited` below.
    pub const narrow = [_]struct { tag: Air.Inst.Tag, member: []const u8 }{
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
    pub const code_cited = [_]struct { tag: Air.Inst.Tag, member: []const u8 }{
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
    /// narrow list does not name.
    pub const table = blk: {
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
    pub fn of(tag: Air.Inst.Tag, available: usize) usize {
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
/// Cross-check for the visitor's table: the needle is the exact encoding of a reference
/// (`Air.Inst.Ref.toRef`, bit 31 set), so a real reference always matches and a coincidence never
/// does. A hit names the instruction whose reference the visitor does not enumerate, which is the one
/// question a scan for a bare index cannot answer. Every caller treats a hit as an internal
/// invariant break: it reports it and takes the conservative action for its own rule (keep the local
/// in the frame, refuse the body), so a hit never admits a placement. The step is the alignment of
/// a `Ref`, because a match stitched from the tail of one field and the head of the next is what a
/// ReleaseFast-shaped body produced once.
///
/// Reachability: a hit means the payload holds a reference the operand walk does not report, which
/// is exactly what `scanMissedRefs` records, and building the users index refuses on every
/// flagged instruction inside a walked body. Callers therefore check the instruction's flag first:
/// what reaches the probe is flagged material outside the walked bodies (never emitted) at most,
/// and the probe stays target-specific there instead of trusting the coarser flag.
pub fn dataHoldsRef(sema: *const Sema, user: Air.Inst.Index, target: Air.Inst.Index) ?u8 {
    const data = &sema.air_instructions.items(.data)[@intFromEnum(user)];
    const bytes = std.mem.asBytes(data);
    const payload_len = PayloadWindow.of(tagOf(sema, user), bytes.len);
    const needle: [4]u8 = @bitCast(@as(u32, @intFromEnum(target.toRef())));
    if (payload_len < needle.len) return null;
    var offset: usize = 0;
    // Only the naturally aligned offsets can hold a `Ref`: every member of `Air.Inst.Data` is an
    // ordinary struct or scalar, so a `Ref` field sits at a multiple of its own alignment, and no
    // member is packed or declared `align(1)`. Scanning every byte offset would instead accept a
    // match stitched from the tail of one field and the head of the next, which is what a loop with
    // many locals produced once its AIR was built for ReleaseFast.
    while (offset + needle.len <= payload_len) : (offset += @alignOf(Air.Inst.Ref)) {
        if (std.mem.eql(u8, bytes[offset..][0..needle.len], &needle)) return @intCast(offset);
    }
    return null;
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
    payload_offset: u8,
) void {
    log.err("operand-walk-miss: use_inst={d} use_tag={s} target_inst={d} payload_offset={d}", .{
        @intFromEnum(user), @tagName(tagOf(sema, user)), @intFromEnum(target), payload_offset,
    });
}
/// One read-only pass over the instructions, flagging the ones whose payload names a reference the
/// operand walk does not report. The scan reads the window `PayloadWindow.of` allows, so every
/// word it asks about lies inside the member the tag activates; each naturally aligned word of that
/// window is decoded with Air's own ref encoding, and asking the walk about that candidate is what
/// separates a real miss from a coincidence: an interned type or constant fails the decoding, and a
/// word no member writes is not read at all. The two checking families read the walk's answer as a
/// check, so a flagged instruction makes that check unsound and they refuse instead of trusting it.
pub fn scanMissedRefs(sema: *Sema, gpa: std.mem.Allocator) Zcu.SemaError![]bool {
    const live_count: u32 = @intCast(sema.air_instructions.len);
    const missed_ref_flags = try gpa.alloc(bool, live_count);
    errdefer gpa.free(missed_ref_flags);
    @memset(missed_ref_flags, false);
    const datas = sema.air_instructions.items(.data);
    var walker = RefReader{ .sema = sema };
    for (0..live_count) |inst_idx| {
        const user: Air.Inst.Index = @enumFromInt(inst_idx);
        const bytes = std.mem.asBytes(&datas[inst_idx]);
        const payload_len = PayloadWindow.of(tagOf(sema, user), bytes.len);
        var offset: usize = 0;
        while (offset + @sizeOf(Air.Inst.Ref) <= payload_len) : (offset += @alignOf(Air.Inst.Ref)) {
            const raw = std.mem.bytesToValue(u32, bytes[offset..][0..@sizeOf(Air.Inst.Ref)]);
            const target = @as(Air.Inst.Ref, @enumFromInt(raw)).toIndexAllowNone() orelse continue;
            if (@intFromEnum(target) >= live_count) continue;
            const found = try walkInstruction(&walker, user, .{ .find = target });
            if (!found.ok or found.found) continue;
            missed_ref_flags[inst_idx] = true;
            reportMissedRef(sema, user, target, @intCast(offset));
        }
    }
    return missed_ref_flags;
}
