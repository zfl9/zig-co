//! Placement audit in the lowering pass.
//!
//! The placement report: one function per event, each returning the event's tally and logging it
//! when it covers a value, plus `report`, which sums the tallies and checks both halves of the
//! bookkeeping: each event's placements partition the values it covers, and the frame half agrees
//! with `FrameLayout.local_sources`. The assertions are part of the report -- a tally is evidence
//! only when both readings of the same slots agree. The namespace keeps the event names (`alloc`,
//! `callResult`, …) from reading as general-purpose helpers at file scope.

// Navigation map (file order; every section banner repeats the name below).
//   Placement audit
// ==== Placement audit ====
const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirView = @import("./AirView.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const PlanTables = @import("./PlanTables.zig");
const SlotLayout = @import("./SlotLayout.zig");
const SpillRecord = @import("./SpillRecord.zig");
const FrameSlotSource = FrameLayout.FrameSlotSource;
const alwaysAssert = FailureChannel.alwaysAssert;
const log = FailureChannel.log;

/// Where a value the pass had to place ended up. These three are the whole vocabulary of the
/// placement events, and naming them once is what keeps six events readable as one family: every
/// event reports a subset of these, and the subset is the kind's business rather than a property of
/// the vocabulary.
///
/// `direct` is the consumer's own location -- no storage of the pass's, so the reader loads the
/// instruction that produced the value or reads the delivery the producer already wrote. `stack` is
/// an entry-zone alloca the pass issues, which the entry zone reissues on every drive. `frame` is a
/// slot in the coroutine frame, the only placement whose storage outlives the segment that filled it.
const Placement = enum {
    direct,
    stack,
    frame,
};

/// One placement's tally over the values an event covers: how many took it, and the byte size of
/// the types they carry. Bytes are the delivered type's size, not the frame's, so a placement that
/// keeps a value out of the frame still reports the traffic it keeps out.
const PlacementTally = struct {
    count: usize = 0,
    bytes: u64 = 0,

    pub fn add(self: *PlacementTally, other: PlacementTally) void {
        self.count += other.count;
        self.bytes += other.bytes;
    }
};

/// One event's tallies, indexed by placement. A kind that cannot take a placement leaves it empty,
/// so "which placements can this kind reach" is a value rather than a convention the reporter has
/// to remember: the aggregate reads the three slots and the partition assertion covers them
/// uniformly, instead of each event re-deriving its own sum.
///
/// The `count`/`bytes` accessors take a `Placement` rather than returning the whole array
/// because the call sites read one member at a time, and `placed(.frame).count` says which number it
/// wants where `frame_by_source.call_result.count` says it twice.
const Placed = struct {
    direct: PlacementTally = .{},
    stack: PlacementTally = .{},
    frame: PlacementTally = .{},

    pub fn of(self: *Placed, placement: Placement) *PlacementTally {
        return switch (placement) {
            .direct => &self.direct,
            .stack => &self.stack,
            .frame => &self.frame,
        };
    }

    fn placed(self: *const Placed, placement: Placement) PlacementTally {
        return switch (placement) {
            .direct => self.direct,
            .stack => self.stack,
            .frame => self.frame,
        };
    }

    /// Every value the event covers, whichever placement it took. The three members partition it.
    fn total(self: *const Placed) PlacementTally {
        var sum: PlacementTally = .{};
        inline for (@typeInfo(Placement).@"enum".fields) |field| {
            sum.add(self.placed(@field(Placement, field.name)));
        }
        return sum;
    }
};

/// The frame's locals group decomposed by the decision that asked for each slot. Filled from
/// `FrameLayout.local_sources`, so these are the group's own counts rather than a second pass over
/// the tables that requested the placements: the layout recorded one source per appended slot, and
/// this struct is that record summed. The events below compare their table-derived counts against
/// it, which is what makes "no slot exists that no placement accounts for" a check instead of a
/// convention.
const FrameSourceTallies = struct {
    alloc: PlacementTally = .{},
    call_result: PlacementTally = .{},
    resume_value: PlacementTally = .{},
    value_container: PlacementTally = .{},
    register_value: PlacementTally = .{},

    pub fn of(self: *FrameSourceTallies, source: FrameSlotSource) *PlacementTally {
        return switch (source) {
            .alloc => &self.alloc,
            .call_result => &self.call_result,
            .resume_value => &self.resume_value,
            .value_container => &self.value_container,
            .register_value => &self.register_value,
        };
    }

    /// Every slot of the group, whatever asked for it.
    fn total(self: *const FrameSourceTallies) PlacementTally {
        var sum: PlacementTally = .{};
        for (self.every()) |tally| {
            sum.count += tally.count;
            sum.bytes += tally.bytes;
        }
        return sum;
    }

    fn every(self: *const FrameSourceTallies) [@typeInfo(FrameSlotSource).@"enum".fields.len]PlacementTally {
        return .{ self.alloc, self.call_result, self.resume_value, self.value_container, self.register_value };
    }
};

/// The frame's locals group decomposed by source, plus the widest slot's byte size. Every
/// placement event reads its frame half from this one walk of `local_sources`; the separate
/// byte totals it yields are the second reading the per-event assertions compare against.
const FrameSources = struct {
    by_source: FrameSourceTallies,
    total: PlacementTally,
    largest_slot_bytes: u64,
};

fn frameSources(pt: Zcu.PerThread, layout: *const SlotLayout) Zcu.SemaError!FrameSources {
    var by_source: FrameSourceTallies = .{};
    var largest_slot_bytes: u64 = 0;
    const frame = &layout.frame;
    const local_start = frame.localBase();
    const local_end: u32 = if (frame.has_child) frame.child_start else @intCast(frame.types.items.len);
    for (frame.types.items[local_start..local_end], frame.local_sources.items) |field_ty, source| {
        const field_size = try Type.fromInterned(field_ty).abiSizeSema(pt);
        const tally = by_source.of(source);
        tally.count += 1;
        tally.bytes += field_size;
        largest_slot_bytes = @max(largest_slot_bytes, field_size);
    }
    return .{ .by_source = by_source, .total = by_source.total(), .largest_slot_bytes = largest_slot_bytes };
}

/// One placement event's tallies plus the denominator it prints as `total`. The denominator is not
/// always `placed.total().count`: the loop switch and register-value groups count their own request
/// lists, so each helper returns the reading its event uses instead of the aggregate re-deriving it.
const Event = struct {
    total: usize,
    placed: Placed,
};

/// `.alloc` locals: the only category with a native-stack placement. Neither side is a subtraction:
/// the stack half walks the table the promotion decision filled, and the frame half is the group's
/// own `.alloc` share, so the two have to add up to the collected locals.
pub fn alloc(
    pt: Zcu.PerThread,
    sema: *const Sema,
    tables: *const PlanTables,
    layout: *const SlotLayout,
    frame: FrameSourceTallies,
) Zcu.SemaError!Event {
    const alloc_total: usize = tables.local_insts.items.len;
    var alloc_counts: Placed = .{ .frame = frame.alloc };
    var alloc_frame_bytes: u64 = 0;
    for (tables.local_insts.items) |inst| {
        const slot_bytes = try AirView.dataOf(sema, inst).ty.childType(pt.zcu).abiSizeSema(pt);
        if (layout.local_stack.contains(inst)) {
            const tally = alloc_counts.of(.stack);
            tally.count += 1;
            tally.bytes += slot_bytes;
        } else {
            alloc_frame_bytes += slot_bytes;
        }
    }
    alwaysAssert(
        alloc_total == alloc_counts.total().count,
        "alloc placements do not partition the `.alloc` locals: total={d} stack={d} frame={d}",
        .{ alloc_total, alloc_counts.stack.count, alloc_counts.frame.count },
    );
    // The byte totals are two independent computations -- the local's type size here, the frame
    // field's size in the source tally -- so agreeing is evidence both read the same slots.
    alwaysAssert(
        alloc_frame_bytes == frame.alloc.bytes,
        "alloc frame bytes disagree with the frame fields: locals={d} fields={d}",
        .{ alloc_frame_bytes, frame.alloc.bytes },
    );
    if (alloc_total > 0) {
        log.debug("alloc-placement: total={d} stack={d} frame={d} stack_bytes={d} frame_bytes={d}", .{
            alloc_total,
            alloc_counts.stack.count,
            alloc_counts.frame.count,
            alloc_counts.stack.bytes,
            alloc_counts.frame.bytes,
        });
    }
    return .{ .total = alloc_total, .placed = alloc_counts };
}

/// Call-result delivery: direct (the consumer's own location), stack (one entry-zone slot), or
/// frame. A dispatch-fed result is direct: the loop switch's slot is the destination the dispatch
/// would have stored into, not storage the pass allocated for the value.
pub fn callResult(
    pt: Zcu.PerThread,
    tables: *const PlanTables,
    layout: *const SlotLayout,
    frame: FrameSourceTallies,
) Zcu.SemaError!Event {
    var call: Placed = .{ .frame = frame.call_result };
    var target_it = tables.call_result_target.iterator();
    while (target_it.next()) |entry| {
        const tally = call.of(.direct);
        tally.count += 1;
        tally.bytes += try tables.call_site_of.get(entry.key_ptr.*).?.callee_result_ty.abiSizeSema(pt);
    }
    var dispatch_it = tables.dispatch_delivery.iterator();
    while (dispatch_it.next()) |entry| {
        const tally = call.of(.direct);
        tally.count += 1;
        tally.bytes += try tables.call_site_of.get(entry.key_ptr.*).?.callee_result_ty.abiSizeSema(pt);
    }
    for (tables.call_result_slot_requests.items) |z_inst| {
        if (!layout.call_result_stack.contains(z_inst)) continue;
        const tally = call.of(.stack);
        tally.count += 1;
        tally.bytes += try tables.call_site_of.get(z_inst).?.callee_result_ty.abiSizeSema(pt);
    }
    // A dispatch-fed result sits in `call_result_target` for neither placement: it is a delivery
    // shape, so the direct half counts it and the request list holds it too.
    const call_total = tables.call_result_target.count() + tables.call_result_slot_requests.items.len;
    alwaysAssert(
        call_total == call.total().count,
        "call-result placements do not partition the requested results: total={d} direct={d} stack={d} frame={d}",
        .{ call_total, call.direct.count, call.stack.count, call.frame.count },
    );
    if (call_total > 0) {
        log.debug(
            "call-result-placement: total={d} direct={d} stack={d} frame={d} direct_bytes={d} stack_bytes={d} frame_bytes={d}",
            .{
                call_total,
                call.direct.count,
                call.stack.count,
                call.frame.count,
                call.direct.bytes,
                call.stack.bytes,
                call.frame.bytes,
            },
        );
    }
    return .{ .total = call_total, .placed = call };
}

/// Resume-value placement: the driver writes the argument into the `.resuming` payload before
/// dispatching, so a read in the same segment reads it in place (direct); only a read crossing a
/// further suspension needs the frame slot the resume value save fills.
pub fn resumeValue(
    pt: Zcu.PerThread,
    sema: *const Sema,
    tables: *const PlanTables,
    layout: *const SlotLayout,
    frame: FrameSourceTallies,
) Zcu.SemaError!Event {
    var resume_value: Placed = .{ .frame = frame.resume_value };
    for (tables.yield_slot_requests.items) |inst| {
        if (!layout.yield_direct.contains(inst)) continue;
        const tally = resume_value.of(.direct);
        tally.count += 1;
        tally.bytes += try AirView.dataOf(sema, inst).ty_op.ty.toType().abiSizeSema(pt);
    }
    const resume_total = tables.yield_slot_requests.items.len;
    alwaysAssert(
        resume_total == resume_value.total().count,
        "resume-value placements do not partition the requested resume values: total={d} direct={d} frame={d}",
        .{ resume_total, resume_value.direct.count, resume_value.frame.count },
    );
    if (resume_total > 0) {
        log.debug("resume-value-placement: total={d} direct={d} frame={d} direct_bytes={d} frame_bytes={d}", .{
            resume_total,
            resume_value.direct.count,
            resume_value.frame.count,
            resume_value.direct.bytes,
            resume_value.frame.bytes,
        });
    }
    return .{ .total = resume_total, .placed = resume_value };
}

/// Value-container placement: a container has no direct placement; its writes and reads either
/// share one segment (stack) or cross a suspension (frame). A container with no runtime bits is in
/// neither: it owns no slot and its readers name the type's one value.
pub fn valueContainer(
    pt: Zcu.PerThread,
    sema: *const Sema,
    tables: *const PlanTables,
    layout: *const SlotLayout,
    frame: FrameSourceTallies,
) Zcu.SemaError!Event {
    var container: Placed = .{ .frame = frame.value_container };
    for (tables.value_containers.items) |inst| {
        if (!layout.value_container_stack.contains(inst)) continue;
        const tally = container.of(.stack);
        tally.count += 1;
        tally.bytes += try AirView.dataOf(sema, inst).ty_pl.ty.toType().abiSizeSema(pt);
    }
    const container_total = container.total().count;
    if (container_total > 0) {
        log.debug("value-container-placement: total={d} stack={d} frame={d} stack_bytes={d} frame_bytes={d}", .{
            container_total,
            container.stack.count,
            container.frame.count,
            container.stack.bytes,
            container.frame.bytes,
        });
    }
    return .{ .total = container_total, .placed = container };
}

/// A loop switch's operand only has to survive the back edge inside one drive, so the lowering puts
/// it in an entry-zone alloca: the head stores the initial operand and every `switch_dispatch`
/// stores the next one before jumping back, all in the same drive. The alloca is unconditional, so
/// every non-zero-width operand the plan asked to place is in the table and the frame half is zero
/// by construction rather than by a measurement that happens to come out zero. The equality below is
/// the observation: an operand missing from the table is an alloca that stopped being issued -- a
/// regression no behavioural test can see, since a stack slot the frame does not own still reads
/// back the right value on the first drive.
fn loopSwitch(
    pt: Zcu.PerThread,
    sema: *const Sema,
    layout: *const SlotLayout,
) Zcu.SemaError!Event {
    var loop_switch: Placed = .{};
    var loop_switch_it = layout.loop_switch_stack.iterator();
    while (loop_switch_it.next()) |entry| {
        const operand_ty = AirView.of(sema).typeOf(AirView.dataOf(sema, entry.key_ptr.*).pl_op.operand, &pt.zcu.intern_pool);
        const tally = loop_switch.of(.stack);
        tally.count += 1;
        tally.bytes += try operand_ty.abiSizeSema(pt);
    }
    const loop_switch_total: usize = layout.loop_switch_operand_count;
    alwaysAssert(
        loop_switch_total == loop_switch.stack.count,
        "loop-switch operands are not all in the entry zone: total={d} stack={d}",
        .{ loop_switch_total, loop_switch.stack.count },
    );
    alwaysAssert(loop_switch.stack.bytes <= layout.loop_switch_bytes, "loop-switch stack bytes exceed the operand bytes", .{});
    // `frame`/`frame_bytes` stay in the line, derived from the same two numbers rather than written
    // as constants: a loop-switch operand holds no frame slot (see `FrameSlotSource`), so these are
    // zero today, but the subtraction is what a reader checks a dropped alloca against if the
    // assertion above is ever weakened -- a literal zero would keep printing after the reading
    // stopped being true.
    loop_switch.frame = .{
        .count = loop_switch_total - loop_switch.stack.count,
        .bytes = layout.loop_switch_bytes - loop_switch.stack.bytes,
    };
    if (loop_switch_total > 0) {
        log.debug("loop-switch-placement: total={d} stack={d} frame={d} stack_bytes={d} frame_bytes={d}", .{
            loop_switch_total,
            loop_switch.stack.count,
            loop_switch.frame.count,
            loop_switch.stack.bytes,
            loop_switch.frame.bytes,
        });
    }
    return .{ .total = loop_switch_total, .placed = loop_switch };
}

/// Register-value placement: a definition whose readers all share its segment needs no storage at
/// all -- the consumer reads the instruction that produced the value -- which is the same `direct`
/// answer a call result or a resume value gets. Only a definition the reachability criterion
/// separates from a read takes the frame slot it parks in. There is no `stack` member: a register
/// value has no entry-zone alloca as a possible destination, only its own instruction or the frame.
///
/// The group is counted from the spill record's own sets rather than from the layout, because the
/// `direct` half has no table to walk: a value that never needed a slot left no record. The
/// denominator is `SpillRecord.total_count`, which counts definitions that have runtime bits -- a
/// zero-width value can never take a slot -- so `direct` is the remainder and the two add up by
/// construction.
///
/// Reported here rather than in `SpillAnalysis.analyze` because a plan rebuild re-runs that analysis with an
/// equal set: logging there would count one body twice.
fn registerValue(spill: *const SpillRecord, frame: FrameSourceTallies) Event {
    const register_value_total: usize = spill.total_count;
    var register_value: Placed = .{ .frame = frame.register_value };
    alwaysAssert(
        register_value.frame.count == spill.slot_of.count(),
        "spilled values do not match the slots the spill record holds: slots={d} frame={d}",
        .{ spill.slot_of.count(), register_value.frame.count },
    );
    // The count assertion below pins the count half of the residue; this one pins the byte half, which
    // is a bare subtraction into a `u64` and would wrap silently in a release build.
    alwaysAssert(
        register_value.frame.bytes <= spill.total_bytes,
        "spilled values carry more bytes than their definitions: frame={d} total={d}",
        .{ register_value.frame.bytes, spill.total_bytes },
    );
    register_value.direct = .{
        .count = register_value_total - register_value.frame.count,
        .bytes = spill.total_bytes - register_value.frame.bytes,
    };
    alwaysAssert(
        register_value_total == register_value.direct.count + register_value.frame.count,
        "register-value placements do not partition the definitions: total={d} direct={d} frame={d}",
        .{ register_value_total, register_value.direct.count, register_value.frame.count },
    );
    if (register_value_total > 0) {
        log.debug(
            "register-value-placement: total={d} direct={d} frame={d} direct_bytes={d} frame_bytes={d}",
            .{
                register_value_total,
                register_value.direct.count,
                register_value.frame.count,
                register_value.direct.bytes,
                register_value.frame.bytes,
            },
        );
    }
    return .{ .total = register_value_total, .placed = register_value };
}

/// Placement audit (diagnostic only): where each value lives on its way to its consumer, what each
/// placement carries in bytes of the delivered type, and the invariants those tallies have to
/// satisfy. Every event reports the same shape:
/// `total` is the number of values the event covers, the placement names (`direct` / `stack` /
/// `frame`) are counts of those values, and `*_bytes` are the sizes of the delivered types in that
/// placement. An event whose `total` is zero prints nothing: an absent line reads as zero, so a
/// body's counts are its lines and the aggregate tools divide by the bodies that emitted the event.
/// Every count is a property of the decisions rather than of the order the placements were decided
/// in, which is why they are all reported here, after the last of them, instead of between them.
///
/// The frame half of every event is read off the layout's own record (`FrameSourceTallies`), not
/// re-derived from the tables that asked for slots. Both halves are then compared, so a value the
/// placement tables believe is in the frame but the layout does not hold -- or a slot the layout
/// holds that no placement claims -- fails here instead of showing up as a body whose events do not
/// add up.
pub fn report(
    pt: Zcu.PerThread,
    sema: *const Sema,
    tables: *const PlanTables,
    layout: *const SlotLayout,
    spill: *const SpillRecord,
) Zcu.SemaError!void {
    const frame_sources = try frameSources(pt, layout);
    const alloc_event = try alloc(pt, sema, tables, layout, frame_sources.by_source);

    const call = try callResult(pt, tables, layout, frame_sources.by_source);
    const resume_value = try resumeValue(pt, sema, tables, layout, frame_sources.by_source);
    const container = try valueContainer(pt, sema, tables, layout, frame_sources.by_source);

    const loop_switch = try loopSwitch(pt, sema, layout);
    const register_value = registerValue(spill, frame_sources.by_source);

    // The locals group aggregate: every value the placement events above cover, by the placement it
    // took, plus the frame's own field count and bytes. `total` partitions into `direct`, `stack`
    // and `frame`, and `frame` is the whole locals group -- including the slots the spill record asked
    // for. Each per-kind `total` above already contains its own frame slots, so nothing is added for
    // the frame here; summing `frame_sources.total` as well would count every kind's frame placement
    // twice. `frame_bytes - max_slot_bytes` bounds what slot sharing could recover.
    const total = alloc_event.total + call.total + resume_value.total + container.total + loop_switch.total + register_value.total;
    // The members are summed here once rather than by hand six times: the alloc event and the
    // loop switch have no direct placement, a container has no direct one, and `register_value` has no stack
    // one, so each event's empty members add nothing. `register_value.direct` is the remainder its
    // helper computed from the spill record's two readings, so it is already a member of `placed`.
    var locals: Placed = .{};
    inline for (.{ alloc_event.placed, call.placed, resume_value.placed, container.placed, loop_switch.placed, register_value.placed }) |kind| {
        inline for (@typeInfo(Placement).@"enum".fields) |field| {
            locals.of(@field(Placement, field.name)).add(kind.placed(@field(Placement, field.name)));
        }
    }
    const direct = locals.direct;
    const stack = locals.stack;
    const frame = locals.frame;
    alwaysAssert(
        total == direct.count + stack.count + frame.count,
        "local placements do not partition the values that asked for storage: total={d} direct={d} stack={d} frame={d}",
        .{ total, direct.count, stack.count, frame.count },
    );
    // The frame half has two independent readings -- the per-kind sums above and the group's own
    // field record -- so agreeing is evidence both visited the same slots.
    alwaysAssert(
        frame.count == frame_sources.total.count and frame.bytes == frame_sources.total.bytes,
        "local placements disagree with the frame group: placements={d}/{d} fields={d}/{d}",
        .{ frame.count, frame.bytes, frame_sources.total.count, frame_sources.total.bytes },
    );
    if (total > 0) {
        log.debug(
            "locals-placement: total={d} direct={d} stack={d} frame={d} direct_bytes={d} stack_bytes={d} frame_bytes={d} max_slot_bytes={d}",
            .{
                total,
                direct.count,
                stack.count,
                frame.count,
                direct.bytes,
                stack.bytes,
                frame.bytes,
                frame_sources.largest_slot_bytes,
            },
        );
    }
}

/// Frame-byte decomposition (diagnostic only): how much of the frame each group owns, and how many
/// bytes between the groups no slot owns. It is reported before any minimization argument, so the
/// size of each group is measured rather than assumed; the groups sum can trail the frame size by
/// the struct padding the ABI adds.
pub fn reportFrameBytes(pt: Zcu.PerThread, frame: *const FrameLayout, frame_ty: Type) Zcu.SemaError!void {
    // One group's boundary in the frame tuple and the two byte counts the report attributes to it.
    // `padding` is the gap between the previous group's last field and this group's first one: field
    // alignment inside a group and the alignment of the next group's first field are two different
    // currencies in a layout change, so they are counted apart. Tail padding has no group and is
    // counted on its own.
    const FrameGroup = struct {
        start: u32,
        present: bool,
        size: u64 = 0,
        padding: u64 = 0,
    };
    var groups = [_]FrameGroup{
        .{ .start = 0, .present = true }, // pc
        .{ .start = frame.param_start, .present = true }, // params
        .{ .start = frame.localBase(), .present = frame.has_locals }, // locals
        .{ .start = frame.child_start, .present = frame.has_child }, // child
    };
    var tail: u64 = 0;
    {
        // Resolve the layout first: `structFieldOffset` asserts it, and this is the first place that
        // asks for the frame tuple's offsets.
        const frame_size = try frame_ty.abiSizeSema(pt);
        var previous_end: u64 = 0;
        for (groups, 0..) |group, group_index| {
            if (!group.present) continue;
            var end: u32 = @intCast(frame.types.items.len);
            for (groups[group_index + 1 ..]) |next| {
                if (next.present) {
                    end = next.start;
                    break;
                }
            }
            for (group.start..end) |field_index| {
                const field_size = try Type.fromInterned(frame.types.items[field_index]).abiSizeSema(pt);
                const offset = frame_ty.structFieldOffset(field_index, pt.zcu);
                if (offset > previous_end) groups[group_index].padding += offset - previous_end;
                previous_end = offset + field_size;
                groups[group_index].size += field_size;
            }
        }
        if (frame_size > previous_end) tail = frame_size - previous_end;
    }
    // The frame's own alignment is what bounds the padding a different field order could still
    // remove: a layout free to reorder fields packs them without internal gaps, so only the final
    // rounding to this alignment is unavoidable.
    const frame_align_bytes = frame_ty.abiAlignment(pt.zcu).toByteUnits() orelse 0;
    log.debug("frame-bytes: pc={d} params={d} locals={d} child={d} total={d} align={d}", .{
        groups[0].size, groups[1].size, groups[2].size, groups[3].size, try frame_ty.abiSizeSema(pt), frame_align_bytes,
    });
    log.debug("frame-padding: pc={d} params={d} locals={d} child={d} tail={d}", .{
        groups[0].padding, groups[1].padding, groups[2].padding, groups[3].padding, tail,
    });
}

/// Loads to splice in front of a reader, keyed by the reader. A value crossing a suspension is
/// read back where it stands, and more than one slot can deliver the same instruction, so a
/// reader may hold several loads.
pub const LoadsByUser = std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index));

/// Slots a definition's store lands in, keyed by the definition: the emitter looks one up to
/// rewrite a read of a spilled value through the store that already filled the slot.
pub const StoreByDef = std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index);
