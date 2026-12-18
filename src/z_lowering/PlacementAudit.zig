//! Placement audit in the lowering pass.
//!
//! The placement report: one function per event, each returning the event's tally and logging it
//! when it covers a value, plus `report`, which sums the tallies and checks both halves of the
//! bookkeeping: each event's placements partition the values it covers, and the frame half agrees
//! with `FrameLayout.local_sources`. The assertions are part of the report -- a tally is evidence
//! only when both readings of the same slots agree. The namespace keeps the event names (`alloc`,
//! `callResult`, …) from reading as general-purpose helpers at file scope.

const std = @import("std");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const CallSite = @import("./CallSite.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const PlanTables = @import("./PlanTables.zig");
const SlotLayout = @import("./SlotLayout.zig");
const SpillRecord = @import("./SpillRecord.zig");
const FrameSlotSource = FrameLayout.FrameSlotSource;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;
const log = FailureChannel.log;

/// Where a value the pass had to place ended up. These three are the whole vocabulary of the
/// placement events, and naming them once is what keeps seven events readable as one family: every
/// event reports a subset of these, and the subset is the kind's business rather than a property of
/// the vocabulary.
///
/// `direct` is the consumer's own location -- no storage of the pass's, so the reader loads the
/// instruction that produced the value or reads the delivery the producer already wrote. For a
/// call result it means the caller-result delegation: the callee writes the caller's hidden result
/// location and the caller lays down no slot, load or store. `stack` is an entry-zone alloca the
/// pass issues, which the entry zone reissues on every drive; all `.stack` call-result sites share
/// one such alloca. `frame` is a slot in the coroutine frame, the only placement whose storage
/// outlives the segment that filled it.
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

    fn add(self: *PlacementTally, other: PlacementTally) void {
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

    fn tallyPtr(self: *Placed, placement: Placement) *PlacementTally {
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
    block_param: PlacementTally = .{},
    /// Frame slots owned by the `.ret_ptr`/`ret_load` mechanism (`FrameSlotSource.ret_slot`).
    ret_slot: PlacementTally = .{},
    register_value: PlacementTally = .{},

    fn tallyPtr(self: *FrameSourceTallies, source: FrameSlotSource) *PlacementTally {
        return switch (source) {
            .alloc => &self.alloc,
            .call_result => &self.call_result,
            .resume_value => &self.resume_value,
            .block_param => &self.block_param,
            .ret_slot => &self.ret_slot,
            .register_value => &self.register_value,
        };
    }

    /// Every slot of the group, whatever asked for it. The fields mirror `FrameSlotSource` by name,
    /// so the enum is the single list of sources: a new source cannot be summed here without a
    /// matching field.
    fn total(self: *const FrameSourceTallies) PlacementTally {
        var sum: PlacementTally = .{};
        inline for (@typeInfo(FrameSlotSource).@"enum".fields) |field| {
            sum.add(@field(self, field.name));
        }
        return sum;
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
    const locals = frame.window(.locals);
    alwaysAssert(
        frame.local_sources.items.len == @as(usize, locals.len()),
        "placement audit frame sources do not match the locals group: sources={d} fields={d}",
        .{ frame.local_sources.items.len, locals.len() },
    );
    for (frame.types.items[locals.start..locals.end], frame.local_sources.items) |field_ty, source| {
        const field_size = try Type.fromInterned(field_ty).abiSizeSema(pt);
        const tally = by_source.tallyPtr(source);
        tally.count += 1;
        tally.bytes += field_size;
        largest_slot_bytes = @max(largest_slot_bytes, field_size);
    }
    return .{ .by_source = by_source, .total = by_source.total(), .largest_slot_bytes = largest_slot_bytes };
}

/// One placement event's tallies plus the number of values it covers, printed as `total`. `covered`
/// is read from the event's own request list rather than derived from `placed.total().count`: the
/// loop switch and register-value groups need that independent denominator to prove their
/// partition, so the helper returns the reading its event prints.
const Event = struct {
    covered: usize,
    placed: Placed,
};

/// `.alloc` locals: the only category with a native-stack placement. Neither side is a subtraction:
/// the stack half walks the table the promotion decision filled, and the frame half is the group's
/// own `.alloc` share, so the two have to add up to the collected locals.
fn alloc(
    pt: Zcu.PerThread,
    sema: *const Sema,
    tables: *const PlanTables,
    layout: *const SlotLayout,
    frame: FrameSourceTallies,
    func_index: InternPool.Index,
) Zcu.SemaError!Event {
    const alloc_total: usize = tables.alloc_insts.items.len;
    var alloc_counts: Placed = .{ .frame = frame.alloc };
    var alloc_frame_bytes: u64 = 0;
    for (tables.alloc_insts.items) |inst| {
        const slot_bytes = try InstView.dataAs(sema, inst, .ty).childType(pt.zcu).abiSizeSema(pt);
        if (layout.alloc_stack.contains(inst)) {
            const tally = alloc_counts.tallyPtr(.stack);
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
        log.debug("alloc-placement: func={d} total={d} stack={d} frame={d} stack_bytes={d} frame_bytes={d}", .{
            @intFromEnum(func_index),
            alloc_total,
            alloc_counts.stack.count,
            alloc_counts.frame.count,
            alloc_counts.stack.bytes,
            alloc_counts.frame.bytes,
        });
    }
    return .{ .covered = alloc_total, .placed = alloc_counts };
}

/// Call-result placement: `direct` is caller-result delegation (the callee writes the caller's
/// hidden result location), `stack` is a typed pointer into the single shared entry-zone alloca,
/// and `frame` is a locals slot. The per-site `stack_bytes`/`frame_bytes` count delivered result
/// bytes; the trailing `stack_alloca_*` fields count the one physical shared stack slot so union
/// reuse is observable and distinguishable from the per-site byte sum.
fn callResult(
    pt: Zcu.PerThread,
    tables: *const PlanTables,
    layout: *const SlotLayout,
    frame: FrameSourceTallies,
    func_index: InternPool.Index,
) Zcu.SemaError!Event {
    var call: Placed = .{ .frame = frame.call_result };
    var requested_bytes: u64 = 0;
    var delegated_it = tables.call_result_delegated.keyIterator();
    while (delegated_it.next()) |z_inst| {
        // Both tables are keyed by collected `z_call` sites, so a miss is the collection and this
        // reading disagreeing; the size is the site's own delivered type.
        const site: CallSite = requirePresent(tables.call_site_of.get(z_inst.*), "call-result delegated site without a call-site record: inst={d}", .{@intFromEnum(z_inst.*)});
        const result_bytes = try site.callee_result_ty.abiSizeSema(pt);
        requested_bytes += result_bytes;
        const tally = call.tallyPtr(.direct);
        tally.count += 1;
        tally.bytes += result_bytes;
    }
    var stack_max_bytes: u64 = 0;
    var stack_max_align: InternPool.Alignment = .none;
    for (tables.call_result_requests.items) |z_inst| {
        const site: CallSite = requirePresent(tables.call_site_of.get(z_inst), "call-result request without a call-site record: inst={d}", .{@intFromEnum(z_inst)});
        const result_bytes = try site.callee_result_ty.abiSizeSema(pt);
        requested_bytes += result_bytes;
        if (layout.call_result_stack.contains(z_inst)) {
            stack_max_bytes = @max(stack_max_bytes, result_bytes);
            stack_max_align = stack_max_align.max(site.callee_result_ty.abiAlignment(pt.zcu));
            const tally = call.tallyPtr(.stack);
            tally.count += 1;
            tally.bytes += result_bytes;
        }
    }
    const call_total = tables.call_result_delegated.count() + tables.call_result_requests.items.len;
    alwaysAssert(
        call_total == call.total().count,
        "call-result placements do not partition the requested results: total={d} direct={d} stack={d} frame={d}",
        .{ call_total, call.direct.count, call.stack.count, call.frame.count },
    );
    alwaysAssert(
        requested_bytes == call.direct.bytes + call.stack.bytes + call.frame.bytes,
        "call-result bytes disagree with the requested results: requested={d} placed={d}",
        .{ requested_bytes, call.direct.bytes + call.stack.bytes + call.frame.bytes },
    );
    const stack_alloca_count: usize = if (layout.call_result_stack_alloc == null) 0 else 1;
    alwaysAssert(
        stack_alloca_count == @intFromBool(call.stack.count != 0),
        "call-result stack alloca presence disagrees with stack sites: allocas={d} sites={d}",
        .{ stack_alloca_count, call.stack.count },
    );
    alwaysAssert(
        layout.call_result_stack_bytes == stack_max_bytes and
            layout.call_result_stack_align == stack_max_align,
        "call-result shared alloca size/align disagrees with stack sites: bytes={d}/{d} align={d}/{d}",
        .{
            layout.call_result_stack_bytes,
            stack_max_bytes,
            layout.call_result_stack_align.toByteUnits() orelse 0,
            stack_max_align.toByteUnits() orelse 0,
        },
    );
    if (call_total > 0) {
        log.debug(
            "call-result-placement: func={d} total={d} direct={d} stack={d} frame={d} direct_bytes={d} stack_bytes={d} frame_bytes={d} stack_alloca_count={d} stack_alloca_bytes={d} stack_alloca_align={d}",
            .{
                @intFromEnum(func_index),
                call_total,
                call.direct.count,
                call.stack.count,
                call.frame.count,
                call.direct.bytes,
                call.stack.bytes,
                call.frame.bytes,
                stack_alloca_count,
                layout.call_result_stack_bytes,
                layout.call_result_stack_align.toByteUnits() orelse 0,
            },
        );
    }
    return .{ .covered = call_total, .placed = call };
}

/// Ret-location placement for the `.ret_ptr`/`.ret_load` mechanism: a zfn with a runtime-bit
/// composite return placeholder either writes the caller's hidden result location directly
/// (`direct`, no slot, no copy) or owns one `frame.locals` slot (`frame`) whose contents are copied
/// at terminal `ret_load`. The event covers that one function-level decision per body; a scalar
/// body has no `ret_ptr` subject and reports zero.
fn retLocation(
    pt: Zcu.PerThread,
    tables: *const PlanTables,
    frame: FrameSourceTallies,
    func_index: InternPool.Index,
) Zcu.SemaError!Event {
    var ret_location: Placed = .{ .frame = frame.ret_slot };
    const ty = tables.ret_location.valueType() orelse {
        alwaysAssert(
            frame.ret_slot.count == 0 and frame.ret_slot.bytes == 0,
            "ret-location frame slot exists without a decision: count={d} bytes={d}",
            .{ frame.ret_slot.count, frame.ret_slot.bytes },
        );
        return .{ .covered = 0, .placed = ret_location };
    };
    const bytes = try ty.abiSizeSema(pt);
    const total: usize = 1;
    const expected_frame: usize = switch (tables.ret_location) {
        .none => abortCompilation("a ret-location value type exists without a placement decision", .{}),
        .direct => blk: {
            const tally = ret_location.tallyPtr(.direct);
            tally.count += 1;
            tally.bytes += bytes;
            break :blk 0;
        },
        .frame => 1,
    };
    alwaysAssert(
        ret_location.frame.count == expected_frame and
            ret_location.frame.bytes == if (expected_frame == 1) bytes else 0,
        "ret-location frame tally disagrees with the decision: count={d}/{d} bytes={d}/{d}",
        .{
            ret_location.frame.count,
            expected_frame,
            ret_location.frame.bytes,
            if (expected_frame == 1) bytes else 0,
        },
    );
    alwaysAssert(
        total == ret_location.total().count,
        "ret-location placements do not partition the decision: total={d} direct={d} frame={d}",
        .{ total, ret_location.direct.count, ret_location.frame.count },
    );
    alwaysAssert(
        ret_location.direct.bytes + ret_location.frame.bytes == bytes,
        "ret-location bytes disagree with the result type: placed={d} type={d}",
        .{ ret_location.direct.bytes + ret_location.frame.bytes, bytes },
    );
    log.debug("ret-location-placement: func={d} total={d} direct={d} frame={d} direct_bytes={d} frame_bytes={d}", .{
        @intFromEnum(func_index),
        total,
        ret_location.direct.count,
        ret_location.frame.count,
        ret_location.direct.bytes,
        ret_location.frame.bytes,
    });
    return .{ .covered = total, .placed = ret_location };
}

/// Resume-value placement: the driver writes the argument into the `.resuming` payload before
/// dispatching, so a read in the same segment reads it in place (direct); only a read crossing a
/// further suspension needs the frame slot the resume value save fills.
fn resumeValue(
    pt: Zcu.PerThread,
    sema: *const Sema,
    tables: *const PlanTables,
    layout: *const SlotLayout,
    frame: FrameSourceTallies,
    func_index: InternPool.Index,
) Zcu.SemaError!Event {
    var resume_value: Placed = .{ .frame = frame.resume_value };
    var requested_bytes: u64 = 0;
    for (tables.resume_value_requests.items) |inst| {
        const value_bytes = try InstView.dataAs(sema, inst, .ty_op).ty.toType().abiSizeSema(pt);
        requested_bytes += value_bytes;
        if (!layout.yield_direct.contains(inst)) continue;
        const tally = resume_value.tallyPtr(.direct);
        tally.count += 1;
        tally.bytes += value_bytes;
    }
    const resume_total = tables.resume_value_requests.items.len;
    alwaysAssert(
        resume_total == resume_value.total().count,
        "resume-value placements do not partition the requested resume values: total={d} direct={d} frame={d}",
        .{ resume_total, resume_value.direct.count, resume_value.frame.count },
    );
    alwaysAssert(
        requested_bytes == resume_value.direct.bytes + resume_value.frame.bytes,
        "resume-value bytes disagree with the requested resume values: requested={d} placed={d}",
        .{ requested_bytes, resume_value.direct.bytes + resume_value.frame.bytes },
    );
    if (resume_total > 0) {
        log.debug("resume-value-placement: func={d} total={d} direct={d} frame={d} direct_bytes={d} frame_bytes={d}", .{
            @intFromEnum(func_index),
            resume_total,
            resume_value.direct.count,
            resume_value.frame.count,
            resume_value.direct.bytes,
            resume_value.frame.bytes,
        });
    }
    return .{ .covered = resume_total, .placed = resume_value };
}

/// Block-parameter placement: a materialized `z_label(T)` with runtime bits is either used
/// directly by its readers (`direct`, no slot) or parked in a frame slot when a read crosses a
/// suspension (`frame`, source `FrameSlotSource.block_param`). The denominator is the block-param
/// count the spill analysis recorded over the emission order; the frame half is read from the
/// layout's own source tally, and the byte readings are compared for both halves.
fn blockParam(
    pt: Zcu.PerThread,
    spill: *const SpillRecord,
    frame: FrameSourceTallies,
    func_index: InternPool.Index,
) Zcu.SemaError!Event {
    const block_param_total: usize = spill.block_param_count;
    var block_param: Placed = .{ .frame = frame.block_param };
    alwaysAssert(
        block_param.frame.count == spill.block_param_defs.items.len,
        "spilled block parameters do not match the frame slots: defs={d} frame={d}",
        .{ spill.block_param_defs.items.len, block_param.frame.count },
    );
    var frame_bytes: u64 = 0;
    for (spill.block_param_defs.items) |def| {
        const def_ty = spill.ty_of.get(def) orelse abortCompilation("block parameter spill has no type", .{});
        frame_bytes += try def_ty.abiSizeSema(pt);
    }
    alwaysAssert(
        block_param.frame.bytes == frame_bytes,
        "spilled block-parameter bytes disagree with the frame fields: defs={d} fields={d}",
        .{ frame_bytes, block_param.frame.bytes },
    );
    alwaysAssert(
        block_param.frame.bytes <= spill.block_param_bytes,
        "spilled block parameters carry more bytes than their definitions: frame={d} total={d}",
        .{ block_param.frame.bytes, spill.block_param_bytes },
    );
    block_param.direct = .{
        .count = block_param_total - block_param.frame.count,
        .bytes = spill.block_param_bytes - block_param.frame.bytes,
    };
    alwaysAssert(
        block_param_total == block_param.direct.count + block_param.frame.count,
        "block-param placements do not partition the definitions: total={d} direct={d} frame={d}",
        .{ block_param_total, block_param.direct.count, block_param.frame.count },
    );
    if (block_param_total > 0) {
        log.debug(
            "block-param-placement: func={d} total={d} direct={d} frame={d} direct_bytes={d} frame_bytes={d}",
            .{
                @intFromEnum(func_index),
                block_param_total,
                block_param.direct.count,
                block_param.frame.count,
                block_param.direct.bytes,
                block_param.frame.bytes,
            },
        );
    }
    return .{ .covered = block_param_total, .placed = block_param };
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
    func_index: InternPool.Index,
) Zcu.SemaError!Event {
    var loop_switch: Placed = .{};
    var loop_switch_it = layout.loop_switch_stack.iterator();
    while (loop_switch_it.next()) |entry| {
        const operand_ty = AirView.of(sema).typeOf(InstView.dataAs(sema, entry.key_ptr.*, .pl_op).operand, &pt.zcu.intern_pool);
        const tally = loop_switch.tallyPtr(.stack);
        tally.count += 1;
        tally.bytes += try operand_ty.abiSizeSema(pt);
    }
    const loop_switch_total: usize = layout.loop_switch_operand_count;
    alwaysAssert(
        loop_switch_total == loop_switch.stack.count,
        "loop-switch operands are not all in the entry zone: total={d} stack={d}",
        .{ loop_switch_total, loop_switch.stack.count },
    );
    alwaysAssert(
        loop_switch.stack.bytes == layout.loop_switch_bytes,
        "loop-switch stack bytes disagree with the requested operands: stack={d} requested={d}",
        .{ loop_switch.stack.bytes, layout.loop_switch_bytes },
    );
    // `frame`/`frame_bytes` stay in the line, derived from the same two numbers rather than written
    // as constants: a loop-switch operand holds no frame slot (see `FrameSlotSource`), so these are
    // zero today. The subtraction keeps the aggregate assertion below meaningful if the equality
    // above is ever weakened: a dropped alloca would then surface as a frame count the locals group
    // cannot account for instead of being hidden behind a literal zero.
    loop_switch.frame = .{
        .count = loop_switch_total - loop_switch.stack.count,
        .bytes = layout.loop_switch_bytes - loop_switch.stack.bytes,
    };
    if (loop_switch_total > 0) {
        log.debug("loop-switch-placement: func={d} total={d} stack={d} frame={d} stack_bytes={d} frame_bytes={d}", .{
            @intFromEnum(func_index),
            loop_switch_total,
            loop_switch.stack.count,
            loop_switch.frame.count,
            loop_switch.stack.bytes,
            loop_switch.frame.bytes,
        });
    }
    return .{ .covered = loop_switch_total, .placed = loop_switch };
}

/// Register-value placement: a definition whose readers all share its segment needs no storage at
/// all -- the consumer reads the instruction that produced the value -- which is the same `direct`
/// answer a call result or a resume value gets. Only a definition the reachability criterion
/// separates from a read takes the frame slot it parks in. There is no `stack` member: a register
/// value has no entry-zone alloca as a possible destination, only its own instruction or the frame.
///
/// The group is counted from the spill record's own sets rather than from the layout: the `direct`
/// half has no table to walk, because a value that never needed a slot left no record. The
/// denominator is `SpillRecord.total_count`, which counts definitions that have runtime bits -- a
/// zero-width value can never take a slot -- so `direct` is the remainder. The `frame` half still has
/// an independent reading in `spill.ty_of`, which the byte assertion pins against the frame fields.
///
/// Reported here rather than in `SpillAnalysis.analyze` because a plan rebuild re-runs that analysis with an
/// equal set: logging there would count one body twice.
fn registerValue(
    pt: Zcu.PerThread,
    spill: *const SpillRecord,
    frame: FrameSourceTallies,
    func_index: InternPool.Index,
) Zcu.SemaError!Event {
    const register_value_total: usize = spill.total_count;
    var register_value: Placed = .{ .frame = frame.register_value };
    alwaysAssert(
        register_value.frame.count == spill.register_defs.items.len,
        "spilled values do not match the frame slots: defs={d} frame={d}",
        .{ spill.register_defs.items.len, register_value.frame.count },
    );
    alwaysAssert(
        spill.slot_of.count() == spill.register_defs.items.len + spill.block_param_defs.items.len,
        "spill slots do not cover every spilled definition: slots={d} register={d} block_param={d}",
        .{ spill.slot_of.count(), spill.register_defs.items.len, spill.block_param_defs.items.len },
    );
    var frame_bytes: u64 = 0;
    for (spill.register_defs.items) |def| {
        const def_ty = spill.ty_of.get(def) orelse
            abortCompilation("spill definition has no type", .{});
        frame_bytes += try def_ty.abiSizeSema(pt);
    }
    alwaysAssert(
        register_value.frame.bytes == frame_bytes,
        "spilled value bytes disagree with the frame fields: defs={d} fields={d}",
        .{ frame_bytes, register_value.frame.bytes },
    );
    // The count assertion below pins the count half of the residue; the upper bound pins the byte
    // half, which is a bare subtraction into a `u64` and would wrap silently in a release build.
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
            "register-value-placement: func={d} total={d} direct={d} frame={d} direct_bytes={d} frame_bytes={d}",
            .{
                @intFromEnum(func_index),
                register_value_total,
                register_value.direct.count,
                register_value.frame.count,
                register_value.direct.bytes,
                register_value.frame.bytes,
            },
        );
    }
    return .{ .covered = register_value_total, .placed = register_value };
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
///
/// Call after the final plan rebuild following spawn expansion. The frame maps are fixed during
/// layout and proved unchanged by `FrameSignature`; the register-value denominator is re-derived in
/// that rebuild, so auditing at layout time would describe the body before expansion rather than
/// the one codegen sees.
pub fn report(
    pt: Zcu.PerThread,
    sema: *const Sema,
    tables: *const PlanTables,
    layout: *const SlotLayout,
    spill: *const SpillRecord,
    func_index: InternPool.Index,
) Zcu.SemaError!void {
    const frame_sources = try frameSources(pt, layout);
    const alloc_event = try alloc(pt, sema, tables, layout, frame_sources.by_source, func_index);

    const call_event = try callResult(pt, tables, layout, frame_sources.by_source, func_index);
    const ret_location_event = try retLocation(pt, tables, frame_sources.by_source, func_index);
    const resume_value_event = try resumeValue(pt, sema, tables, layout, frame_sources.by_source, func_index);
    const block_param_event = try blockParam(pt, spill, frame_sources.by_source, func_index);

    const loop_switch_event = try loopSwitch(pt, sema, layout, func_index);
    const register_value_event = try registerValue(pt, spill, frame_sources.by_source, func_index);

    // The locals group aggregate: every value the placement events above cover, by the placement it
    // took, plus the frame's own field count and bytes. `total` partitions into `direct`, `stack`
    // and `frame`, and `frame` is the whole locals group -- including the slots the spill record asked
    // for. Each per-kind `total` above already contains its own frame slots, so nothing is added for
    // the frame here; summing `frame_sources.total` as well would count every kind's frame placement
    // twice. `frame_bytes - max_slot_bytes` bounds what slot sharing could recover.
    const total = alloc_event.covered + call_event.covered + ret_location_event.covered + resume_value_event.covered + block_param_event.covered + loop_switch_event.covered + register_value_event.covered;
    // The members are summed here once rather than by hand: the alloc event, the loop switch and
    // block parameters have no stack placement, and `register_value_event` has no stack one, so
    // each event's empty members add nothing. `block_param_event.direct` and
    // `register_value_event.direct` are the remainders their helpers computed from the spill
    // record's two readings, so both are already members of `placed`.
    var locals: Placed = .{};
    inline for (.{ alloc_event.placed, call_event.placed, ret_location_event.placed, resume_value_event.placed, block_param_event.placed, loop_switch_event.placed, register_value_event.placed }) |kind| {
        inline for (@typeInfo(Placement).@"enum".fields) |field| {
            locals.tallyPtr(@field(Placement, field.name)).add(kind.placed(@field(Placement, field.name)));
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
            "locals-placement: func={d} total={d} direct={d} stack={d} frame={d} direct_bytes={d} stack_bytes={d} frame_bytes={d} max_slot_bytes={d}",
            .{
                @intFromEnum(func_index),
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

/// One group's boundary in the frame tuple and the two byte counts the report attributes to it.
/// `padding` is the gap between the previous group's last field and this group's first one: field
/// alignment inside a group and the alignment of the next group's first field are two different
/// currencies in a layout change, so they are counted apart. Tail padding has no group and is
/// counted on its own.
const FrameGroup = struct {
    window: FrameLayout.GroupWindow,
    size: u64 = 0,
    padding: u64 = 0,
};

/// The frame's fixed prefix plus one reported field per `FrameLayout.Group`, in rank order. The
/// compile-time comparison keeps the log vocabulary and the layout enum on one list: adding a group
/// without adding its field here fails at compile time instead of turning its bytes into padding in
/// the instrument.
const ReportedFrameGroups = struct {
    pc: FrameGroup,
    params: FrameGroup,
    locals: FrameGroup,
    child: FrameGroup,

    comptime {
        const reported = @typeInfo(ReportedFrameGroups).@"struct".fields;
        const groups = @typeInfo(FrameLayout.Group).@"enum".fields;
        if (reported.len != groups.len + 2) {
            @compileError("frame-bytes report must name pc, params and every FrameLayout group");
        }
        for (groups, 0..) |group, group_index| {
            if (!std.mem.eql(u8, reported[group_index + 2].name, group.name)) {
                @compileError("frame-bytes report group order drifted from FrameLayout.Group");
            }
        }
    }
};

/// Frame-byte decomposition (diagnostic only): how much of the frame each group owns, and how many
/// bytes between the groups no slot owns. It is reported before any minimization argument, so the
/// size of each group is measured rather than assumed; the groups sum can trail the frame size by
/// the struct padding the ABI adds.
///
/// Taking the layout rather than its frame and tuple type as separate arguments keeps the two
/// readings paired: `frame_ty` comes from `FrameLayout.tupleType` over the same slot list, and a
/// frame with an equal field count but a different tuple would give `structFieldOffset` a plausible
/// index while the group bytes silently described a layout that does not exist.
pub fn reportFrameBytes(
    pt: Zcu.PerThread,
    layout: *const SlotLayout,
    func_index: InternPool.Index,
) Zcu.SemaError!void {
    const frame = &layout.frame;
    const frame_ty = layout.frame_ty;
    const param_base = FrameLayout.paramSlotFieldAt(0);
    var reported: ReportedFrameGroups = .{
        .pc = .{ .window = .{ .start = FrameLayout.pc, .end = param_base } },
        .params = .{ .window = .{ .start = param_base, .end = FrameLayout.paramSlotFieldAt(frame.param_count) } },
        .locals = .{ .window = frame.window(.locals) },
        .child = .{ .window = frame.window(.child) },
    };
    // Resolve the layout first: `structFieldOffset` asserts it, and this is the first place that
    // asks for the frame tuple's offsets.
    const frame_size = try frame_ty.abiSizeSema(pt);
    var previous_end: u64 = 0;
    inline for (@typeInfo(ReportedFrameGroups).@"struct".fields) |field| {
        const group = &@field(reported, field.name);
        if (group.window.len() != 0) {
            for (group.window.start..group.window.end) |field_index| {
                const field_size = try Type.fromInterned(frame.types.items[field_index]).abiSizeSema(pt);
                const offset = frame_ty.structFieldOffset(field_index, pt.zcu);
                if (offset > previous_end) group.padding += offset - previous_end;
                previous_end = offset + field_size;
                group.size += field_size;
            }
        }
    }
    const tail = if (frame_size > previous_end) frame_size - previous_end else 0;
    // The frame's own alignment is what bounds the padding a different field order could still
    // remove: a layout free to reorder fields packs them without internal gaps, so only the final
    // rounding to this alignment is unavoidable. The assertion owns the invariant; `abortCompilation`
    // only supplies the value-position arm that a void `alwaysAssert` cannot.
    const frame_alignment = frame_ty.abiAlignment(pt.zcu);
    alwaysAssert(frame_alignment != .none, "frame tuple has no ABI alignment", .{});
    const frame_align_bytes = frame_alignment.toByteUnits() orelse
        abortCompilation("frame tuple has no ABI alignment", .{});
    log.debug("frame-bytes: func={d} pc={d} params={d} locals={d} child={d} total={d} align={d}", .{
        @intFromEnum(func_index), reported.pc.size, reported.params.size, reported.locals.size, reported.child.size, frame_size, frame_align_bytes,
    });
    log.debug("frame-padding: func={d} pc={d} params={d} locals={d} child={d} tail={d}", .{
        @intFromEnum(func_index), reported.pc.padding, reported.params.padding, reported.locals.padding, reported.child.padding, tail,
    });
}
