//! Placement audit in the lowering pass.
//!
//! `report` is the single diagnostic entry: it logs one line per placement value family and
//! cross-checks their frame counters against the layout's `FrameSlotSource` record, then reports
//! frame group bytes and padding. The placement and frame-byte reports live in their own private
//! namespace structs, and the entry keeps that order for the documented per-body log tail.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const CallSites = @import("./CallSites.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FlatBody = @import("./FlatBody.zig");
const FrameLayout = @import("./FrameLayout.zig");
const SpillRecord = @import("./SpillRecord.zig");
const ValueRequests = @import("./ValueRequests.zig");
const FrameSlotSource = FrameLayout.FrameSlotSource;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;
const log = FailureChannel.log;

/// The inputs of one placement audit: the lowering context plus each independent source the audit
/// reconciles. The owners are borrowed directly instead of through `Storage`: the audit compares
/// decision tables, frame layout slots, and emitted handles against one another, so routing a side
/// through a composed facade would make the comparison trust the thing it is checking.
const ReportInput = struct {
    pt: Zcu.PerThread,
    sema: *const Sema,
    func_index: InternPool.Index,
    frame_layout: *const FrameLayout,
    value_requests: *const ValueRequests,
    call_sites: *const CallSites,
    spill_record: *const SpillRecord,
    flat_body: *const FlatBody,
};

/// Report the six placement value families after the final plan rebuild, cross-check them against
/// the frame layout's locals-group record, then report each frame group's bytes and cross-group
/// padding. The entry owns the documented per-body log order (`locals-placement:` -> `frame-bytes:`
/// -> `frame-padding:`) instead of leaving callers to preserve two calls. The frame layout is fixed
/// by `Storage.build` and proved unchanged by `FrameSignature`; the placement denominators come from
/// the spill record after `Plan.rebuild`. `ReportInput` keeps the decision, layout, and emission
/// sources separate so the cross-checks compare independent readings.
pub fn report(input: ReportInput) Zcu.SemaError!void {
    try Placements.report(input);
    try FrameBytes.report(input);
}

/// The placement report's private namespace. Six value-family constructors compute their counts
/// from the decisions that placed the values; the layout side is read once from
/// `FrameLayout.localSources()` and compared against each family's `frame` counter by source.
const Placements = struct {
    /// One destination's count over the values a family covers: how many took it, and the byte
    /// size of the types they carry. Bytes are the delivered type's size, not the frame's, so a
    /// destination that keeps a value out of the frame still reports the traffic it keeps out.
    const Counter = struct {
        count: usize = 0,
        bytes: u64 = 0,

        fn add(self: *Counter, other: Counter) void {
            self.count += other.count;
            self.bytes += other.bytes;
        }
    };

    /// One value family's counts by destination. A kind that cannot take a destination leaves its counter
    /// empty, so "which destinations can this kind reach" is a value rather than a convention the
    /// reporter has to remember: the aggregate reads the three slots and the partition assertion
    /// covers them uniformly, instead of each family re-deriving its own sum.
    ///
    /// `total` is the family's independent source-table count. The three destination counters
    /// partition it, and `report` sums `total` for the aggregate partition check.
    ///
    /// `direct` is the consumer's own location -- no storage of the pass's, so the reader loads the
    /// instruction that produced the value or reads the delivery the producer already wrote. For a
    /// call result it means the caller-result delegation: the callee writes the caller's hidden result
    /// location and the caller lays down no slot, load or store. `stack` is an entry-zone alloca the
    /// pass issues, which the entry zone reissues on every drive; all `.stack` call-result sites share
    /// one such alloca. `frame` is a slot in the coroutine frame, the only placement whose storage
    /// outlives the segment that filled it.
    ///
    /// The six value-family constructors (`alloc`, `callResult`, `retLocation`, `resumeValue`, `blockParam`,
    /// `registerValue`) each read one decision source and return the family's placement counts.
    const PlacementCounts = struct {
        total: usize = 0,
        direct: Counter = .{},
        stack: Counter = .{},
        frame: Counter = .{},

        fn add(self: *PlacementCounts, other: PlacementCounts) void {
            self.total += other.total;
            self.direct.add(other.direct);
            self.stack.add(other.stack);
            self.frame.add(other.frame);
        }

        /// `.alloc` locals: the only category with a native-stack destination. The stack counter walks
        /// the table the promotion decision filled, and every other collected local takes `frame`;
        /// `report` then checks that frame counter against the layout's `.alloc` slots.
        fn alloc(
            pt: Zcu.PerThread,
            sema: *const Sema,
            func_index: InternPool.Index,
            value_requests: *const ValueRequests,
        ) Zcu.SemaError!PlacementCounts {
            const total: usize = value_requests.allocInsts().len;
            var counts: PlacementCounts = .{ .total = total };
            for (value_requests.allocInsts()) |inst| {
                const slot_bytes = try InstView.dataAs(sema, inst, .ty).childType(pt.zcu).abiSizeSema(pt);
                if (value_requests.isAllocOnStack(inst)) {
                    counts.stack.count += 1;
                    counts.stack.bytes += slot_bytes;
                } else {
                    counts.frame.count += 1;
                    counts.frame.bytes += slot_bytes;
                }
            }
            alwaysAssert(
                counts.total == counts.direct.count + counts.stack.count + counts.frame.count,
                "alloc stack/frame counts do not sum to total: total={d} stack={d} frame={d}",
                .{ total, counts.stack.count, counts.frame.count },
            );
            if (total > 0) {
                log.debug("alloc-placement: func={d} total={d} stack={d} frame={d} stack_bytes={d} frame_bytes={d}", .{
                    @intFromEnum(func_index),
                    total,
                    counts.stack.count,
                    counts.frame.count,
                    counts.stack.bytes,
                    counts.frame.bytes,
                });
            }
            return counts;
        }

        /// Verify an emitted entry-zone byte storage alloca against the summary that sized it: tag,
        /// pointer child array length, and pointer alignment are all part of the emission contract.
        fn assertByteStorageAlloca(
            sema: *const Sema,
            alloc_inst: Air.Inst.Index,
            expected_size: u64,
            expected_alignment: InternPool.Alignment,
            alloca_name: []const u8,
        ) void {
            const zcu = sema.pt.zcu;
            alwaysAssert(AirView.tagOf(sema, alloc_inst) == .alloc, "{s} is not an alloc: inst={d}", .{
                alloca_name, @intFromEnum(alloc_inst),
            });
            const ptr_ty = InstView.dataAs(sema, alloc_inst, .ty);
            alwaysAssert(ptr_ty.zigTypeTag(zcu) == .pointer, "{s} is not a pointer allocation: inst={d}", .{
                alloca_name, @intFromEnum(alloc_inst),
            });
            const pointee = ptr_ty.childType(zcu);
            alwaysAssert(pointee.zigTypeTag(zcu) == .array, "{s} pointee is not a byte array: inst={d}", .{
                alloca_name, @intFromEnum(alloc_inst),
            });
            const actual_len = pointee.arrayLen(zcu);
            const actual_align = ptr_ty.ptrAlignment(zcu);
            alwaysAssert(
                actual_len == expected_size and actual_align == expected_alignment,
                "{s} shape disagrees with summary: inst={d} len={d} align={d} expected_len={d} expected_align={d}",
                .{
                    alloca_name,
                    @intFromEnum(alloc_inst),
                    actual_len,
                    actual_align.toByteUnits() orelse 0,
                    expected_size,
                    expected_alignment.toByteUnits() orelse 0,
                },
            );
        }

        /// Call-result placement: `direct` is caller-result delegation (the callee writes the caller's
        /// hidden result location), `stack` is a typed pointer into the single shared entry-zone alloca,
        /// and `frame` is a locals slot. The per-site `stack_bytes`/`frame_bytes` count delivered result
        /// bytes; the trailing `alloca_*` fields count the one physical shared stack slot so union
        /// reuse is observable and distinguishable from the per-site byte sum. The emitted alloca and
        /// its typed-site pointer count are read from `FlatBody`, not re-derived from the summary.
        fn callResult(
            pt: Zcu.PerThread,
            sema: *const Sema,
            func_index: InternPool.Index,
            call_sites: *const CallSites,
            flat_body: *const FlatBody,
        ) Zcu.SemaError!PlacementCounts {
            // Verify the shared StackParams entry-zone storage emitted by the prologue against the
            // call-site summary that sized it, beside the call-result stack alloca checks below.
            const stack_params_summary = call_sites.stackParamsSummary();
            const stack_params_alloc = flat_body.zcallStackParamsAlloc();
            alwaysAssert(
                (stack_params_summary != null) == (stack_params_alloc != null),
                "StackParams summary and emitted alloca disagree: summary={d} alloca={d}",
                .{ @intFromBool(stack_params_summary != null), @intFromBool(stack_params_alloc != null) },
            );
            if (stack_params_alloc) |alloc_inst| {
                const shared = requirePresent(stack_params_summary, "StackParams alloca emitted without a summary", .{});
                assertByteStorageAlloca(sema, alloc_inst, shared.size, shared.alignment, "StackParams storage alloca");
            }
            const total: usize = call_sites.callResultDelegatedCount() + call_sites.callResultRequests().len;
            var call: PlacementCounts = .{ .total = total };
            var requested_bytes: u64 = 0;
            var delegated_it = call_sites.callResultDelegatedSites();
            while (delegated_it.next()) |z_inst| {
                // Both tables are keyed by collected `z_call` sites, so a miss is the collection and this
                // reading disagreeing; the size is the site's own delivered type.
                const site = requirePresent(call_sites.siteOf(z_inst), "call-result delegated site without a call-site record: inst={d}", .{@intFromEnum(z_inst)});
                const result_bytes = try site.callee_result_ty.abiSizeSema(pt);
                requested_bytes += result_bytes;
                call.direct.count += 1;
                call.direct.bytes += result_bytes;
            }
            var stack_max_bytes: u64 = 0;
            var stack_max_align: InternPool.Alignment = .none;
            for (call_sites.callResultRequests()) |z_inst| {
                const site = requirePresent(call_sites.siteOf(z_inst), "call-result request without a call-site record: inst={d}", .{@intFromEnum(z_inst)});
                const result_bytes = try site.callee_result_ty.abiSizeSema(pt);
                requested_bytes += result_bytes;
                if (call_sites.isCallResultOnStack(z_inst)) {
                    stack_max_bytes = @max(stack_max_bytes, result_bytes);
                    stack_max_align = stack_max_align.max(try site.callee_result_ty.abiAlignmentSema(pt));
                    call.stack.count += 1;
                    call.stack.bytes += result_bytes;
                } else {
                    call.frame.count += 1;
                    call.frame.bytes += result_bytes;
                }
            }
            alwaysAssert(
                call.total == call.direct.count + call.stack.count + call.frame.count,
                "call-result placement counts do not sum to total: total={d} direct={d} stack={d} frame={d}",
                .{ total, call.direct.count, call.stack.count, call.frame.count },
            );
            alwaysAssert(
                requested_bytes == call.direct.bytes + call.stack.bytes + call.frame.bytes,
                "call-result placed bytes do not match requested bytes: requested={d} placed={d}",
                .{ requested_bytes, call.direct.bytes + call.stack.bytes + call.frame.bytes },
            );
            const summary = call_sites.callResultStackSummary();
            const stack_alloca = flat_body.callResultStackAlloc();
            const alloca_count: usize = if (stack_alloca == null) 0 else 1;
            alwaysAssert(
                (summary != null) == (stack_alloca != null),
                "call-result stack summary and emitted alloca disagree: summary={d} alloca={d}",
                .{ @intFromBool(summary != null), @intFromBool(stack_alloca != null) },
            );
            alwaysAssert(
                alloca_count == @intFromBool(call.stack.count != 0),
                "call-result stack alloca presence disagrees with stack sites: allocas={d} stack_sites={d}",
                .{ alloca_count, call.stack.count },
            );
            alwaysAssert(
                flat_body.callResultStackPtrCount() == call.stack.count,
                "call-result stack pointer count disagrees with stack sites: ptrs={d} stack_sites={d}",
                .{ flat_body.callResultStackPtrCount(), call.stack.count },
            );
            if (summary) |shared| {
                const expected_align: InternPool.Alignment = if (stack_max_align == .none) InternPool.Alignment.@"1" else stack_max_align;
                alwaysAssert(
                    shared.size == stack_max_bytes and shared.alignment == expected_align,
                    "call-result shared alloca size/align disagrees with stack sites: summary_bytes={d} max_bytes={d} summary_align={d} max_align={d}",
                    .{
                        shared.size,
                        stack_max_bytes,
                        shared.alignment.toByteUnits() orelse 0,
                        expected_align.toByteUnits() orelse 0,
                    },
                );
            }
            if (stack_alloca) |alloc_inst| {
                const shared = requirePresent(summary, "call-result stack alloca emitted without a summary", .{});
                assertByteStorageAlloca(sema, alloc_inst, shared.size, shared.alignment, "call-result stack alloca");
            }
            if (total > 0) {
                const alloca_bytes: u64 = if (summary) |shared| shared.size else 0;
                const alloca_align: u64 = if (summary) |shared| shared.alignment.toByteUnits() orelse 0 else 0;
                log.debug(
                    "call-result-placement: func={d} total={d} direct={d} stack={d} frame={d} direct_bytes={d} stack_bytes={d} frame_bytes={d} alloca={d} alloca_bytes={d} alloca_align={d}",
                    .{
                        @intFromEnum(func_index),
                        total,
                        call.direct.count,
                        call.stack.count,
                        call.frame.count,
                        call.direct.bytes,
                        call.stack.bytes,
                        call.frame.bytes,
                        alloca_count,
                        alloca_bytes,
                        alloca_align,
                    },
                );
            }
            return call;
        }

        /// Ret-location placement for the `.ret_ptr`/`.ret_load` mechanism: a zfn with a runtime-bit
        /// composite return placeholder either writes the caller's hidden result location directly
        /// (`direct`, no slot, no copy) or owns one `frame.locals` slot (`frame`) whose contents are copied
        /// at terminal `ret_load`. The family covers that one function-level decision per body; a scalar
        /// body has no `ret_ptr` subject and reports zero.
        fn retLocation(
            pt: Zcu.PerThread,
            func_index: InternPool.Index,
            value_requests: *const ValueRequests,
        ) Zcu.SemaError!PlacementCounts {
            var counts: PlacementCounts = .{};
            const total: usize = switch (value_requests.retLocation()) {
                .none => 0,
                .direct => |ty| blk: {
                    counts.direct = .{ .count = 1, .bytes = try ty.abiSizeSema(pt) };
                    break :blk 1;
                },
                .frame => |ty| blk: {
                    counts.frame = .{ .count = 1, .bytes = try ty.abiSizeSema(pt) };
                    break :blk 1;
                },
            };
            counts.total = total;
            alwaysAssert(
                counts.total == counts.direct.count + counts.stack.count + counts.frame.count,
                "ret-location direct/frame counts do not sum to total: total={d} direct={d} frame={d}",
                .{ total, counts.direct.count, counts.frame.count },
            );
            if (total > 0) {
                log.debug("ret-location-placement: func={d} total={d} direct={d} frame={d} direct_bytes={d} frame_bytes={d}", .{
                    @intFromEnum(func_index),
                    total,
                    counts.direct.count,
                    counts.frame.count,
                    counts.direct.bytes,
                    counts.frame.bytes,
                });
            }
            return counts;
        }

        /// Resume-value placement: the driver writes the argument into the `.resuming` payload before
        /// dispatching, so a read in the same segment reads it in place (direct); only a read crossing a
        /// further suspension needs the frame slot the resume value save fills.
        fn resumeValue(
            pt: Zcu.PerThread,
            sema: *const Sema,
            func_index: InternPool.Index,
            value_requests: *const ValueRequests,
        ) Zcu.SemaError!PlacementCounts {
            const total: usize = value_requests.resumeValueRequests().len;
            var counts: PlacementCounts = .{ .total = total };
            var requested_bytes: u64 = 0;
            for (value_requests.resumeValueRequests()) |inst| {
                const value_bytes = try AirView.typeOfIndex(sema, inst).abiSizeSema(pt);
                requested_bytes += value_bytes;
                if (value_requests.isResumeValueDirect(inst)) {
                    counts.direct.count += 1;
                    counts.direct.bytes += value_bytes;
                } else {
                    counts.frame.count += 1;
                    counts.frame.bytes += value_bytes;
                }
            }
            alwaysAssert(
                counts.total == counts.direct.count + counts.stack.count + counts.frame.count,
                "resume-value direct/frame counts do not sum to total: total={d} direct={d} frame={d}",
                .{ total, counts.direct.count, counts.frame.count },
            );
            alwaysAssert(
                requested_bytes == counts.direct.bytes + counts.frame.bytes,
                "resume-value placed bytes do not match requested bytes: requested={d} placed={d}",
                .{ requested_bytes, counts.direct.bytes + counts.frame.bytes },
            );
            if (total > 0) {
                log.debug("resume-value-placement: func={d} total={d} direct={d} frame={d} direct_bytes={d} frame_bytes={d}", .{
                    @intFromEnum(func_index),
                    total,
                    counts.direct.count,
                    counts.frame.count,
                    counts.direct.bytes,
                    counts.frame.bytes,
                });
            }
            return counts;
        }

        /// Block-parameter placement: a materialized `z_label(T)` with runtime bits is either used
        /// directly by its readers (`direct`, no slot) or parked in a frame slot when a read crosses a
        /// suspension (`frame`, source `FrameSlotSource.block_param`). The denominator is every
        /// materialized entry in `BlockParams` with runtime bits -- source container joins, loop-switch
        /// heads and stack-parameter merges -- on a body that has at least one suspend point (a
        /// suspension-free body leaves both spill-placement denominators at zero); the frame half is
        /// derived from `blockParamDefs()`, with `direct` as the remainder, and `report` checks that
        /// frame counter against the layout's `FrameSlotSource.block_param` record.
        fn blockParam(
            pt: Zcu.PerThread,
            func_index: InternPool.Index,
            spill_record: *const SpillRecord,
        ) Zcu.SemaError!PlacementCounts {
            const total: usize = spill_record.blockParamCount();
            var counts: PlacementCounts = .{ .total = total };
            counts.frame.count = spill_record.blockParamDefs().len;
            var frame_bytes: u64 = 0;
            for (spill_record.blockParamDefs()) |def| {
                const def_ty = spill_record.typeOf(def) orelse abortCompilation("block parameter spill has no type", .{});
                frame_bytes += try def_ty.abiSizeSema(pt);
            }
            counts.frame.bytes = frame_bytes;
            alwaysAssert(
                counts.frame.bytes <= spill_record.blockParamBytes(),
                "block-param frame bytes exceed definition bytes: frame={d} definitions={d}",
                .{ counts.frame.bytes, spill_record.blockParamBytes() },
            );
            counts.direct = .{
                .count = total - counts.frame.count,
                .bytes = spill_record.blockParamBytes() - counts.frame.bytes,
            };
            alwaysAssert(
                counts.total == counts.direct.count + counts.stack.count + counts.frame.count,
                "block-param direct/frame counts do not sum to total: total={d} direct={d} frame={d}",
                .{ total, counts.direct.count, counts.frame.count },
            );
            if (total > 0) {
                log.debug(
                    "block-param-placement: func={d} total={d} direct={d} frame={d} direct_bytes={d} frame_bytes={d}",
                    .{
                        @intFromEnum(func_index),
                        total,
                        counts.direct.count,
                        counts.frame.count,
                        counts.direct.bytes,
                        counts.frame.bytes,
                    },
                );
            }
            return counts;
        }

        /// Register-value placement: a definition whose readers all share its segment needs no storage at
        /// all -- the consumer reads the instruction that produced the value -- which is the same `direct`
        /// answer a call result or a resume value gets. Only a definition the reachability criterion
        /// separates from a read takes the frame slot it parks in. There is no `stack` member: a register
        /// value has no entry-zone alloca as a possible destination, only its own instruction or the frame.
        ///
        /// The group is counted from the spill record's own sets rather than from the layout: the `direct`
        /// half has no table to walk, because a value that never needed a slot left no record. The
        /// denominator is `SpillRecord.registerCount()`, which counts definitions that have runtime bits on
        /// a body with at least one suspend point -- a zero-width value can never take a slot, and a
        /// suspension-free body leaves both spill-placement denominators at zero -- so `direct` is the
        /// remainder. The `frame` half is derived from `registerDefs()` and `SpillRecord.typeOf`, and
        /// `report` checks that counter against the layout's `FrameSlotSource.register_value` record.
        ///
        /// Reported here rather than in `SpillAnalysis.analyze` because a plan rebuild re-runs that analysis with an
        /// equal set: logging there would count one body twice.
        fn registerValue(
            pt: Zcu.PerThread,
            func_index: InternPool.Index,
            spill_record: *const SpillRecord,
        ) Zcu.SemaError!PlacementCounts {
            const total: usize = spill_record.registerCount();
            var counts: PlacementCounts = .{ .total = total };
            counts.frame.count = spill_record.registerDefs().len;
            alwaysAssert(
                spill_record.assignedSlotCount() == spill_record.registerDefs().len + spill_record.blockParamDefs().len,
                "spill slot count does not match spilled definitions: slots={d} register_defs={d} block_param_defs={d}",
                .{
                    spill_record.assignedSlotCount(),
                    spill_record.registerDefs().len,
                    spill_record.blockParamDefs().len,
                },
            );
            var frame_bytes: u64 = 0;
            for (spill_record.registerDefs()) |def| {
                const def_ty = spill_record.typeOf(def) orelse
                    abortCompilation("spill definition has no type", .{});
                frame_bytes += try def_ty.abiSizeSema(pt);
            }
            counts.frame.bytes = frame_bytes;
            // The count assertion below pins the count half of the residue; the upper bound pins the byte
            // half, which is a bare subtraction into a `u64` and would wrap silently in a release build.
            alwaysAssert(
                counts.frame.bytes <= spill_record.registerBytes(),
                "register-value frame bytes exceed definition bytes: frame={d} definitions={d}",
                .{ counts.frame.bytes, spill_record.registerBytes() },
            );
            counts.direct = .{
                .count = total - counts.frame.count,
                .bytes = spill_record.registerBytes() - counts.frame.bytes,
            };
            alwaysAssert(
                counts.total == counts.direct.count + counts.stack.count + counts.frame.count,
                "register-value direct/frame counts do not sum to total: total={d} direct={d} frame={d}",
                .{ total, counts.direct.count, counts.frame.count },
            );
            if (total > 0) {
                log.debug(
                    "register-value-placement: func={d} total={d} direct={d} frame={d} direct_bytes={d} frame_bytes={d}",
                    .{
                        @intFromEnum(func_index),
                        total,
                        counts.direct.count,
                        counts.frame.count,
                        counts.direct.bytes,
                        counts.frame.bytes,
                    },
                );
            }
            return counts;
        }
    };

    /// One walk of the frame's locals group: actual slots by `FrameSlotSource` (one counter per
    /// source, filled from `FrameLayout.localSources()` and the locals-group slot types) plus the
    /// widest slot's byte size. `report` compares each value family's `frame` counter against
    /// `bySource`; the slots are the frame layout's own record, so agreement proves both sides saw
    /// the same slots instead of trusting the decision tables twice.
    const FrameSlotCounts = struct {
        by_source: [@typeInfo(FrameSlotSource).@"enum".fields.len]Counter = @splat(.{}),
        max_slot_bytes: u64 = 0,

        fn init(pt: Zcu.PerThread, frame_layout: *const FrameLayout) Zcu.SemaError!FrameSlotCounts {
            var self: FrameSlotCounts = .{};
            const sources = frame_layout.localSources();
            const locals = frame_layout.window(.locals);
            alwaysAssert(
                sources.len == @as(usize, locals.len()),
                "frame slot sources do not match locals group fields: sources={d} fields={d}",
                .{ sources.len, locals.len() },
            );
            var source_index: usize = 0;
            while (source_index < sources.len) : (source_index += 1) {
                const field_index: usize = @as(usize, locals.start) + source_index;
                const field_size = try frame_layout.slotType(field_index).abiSizeSema(pt);
                const counter = &self.by_source[@intFromEnum(sources[source_index])];
                counter.count += 1;
                counter.bytes += field_size;
                self.max_slot_bytes = @max(self.max_slot_bytes, field_size);
            }
            return self;
        }

        fn bySource(self: *const FrameSlotCounts, source: FrameSlotSource) Counter {
            return self.by_source[@intFromEnum(source)];
        }

        fn allSources(self: *const FrameSlotCounts) Counter {
            var sum: Counter = .{};
            for (self.by_source) |counter| sum.add(counter);
            return sum;
        }
    };

    /// Placement audit (diagnostic only): where each value lives on its way to its consumer, what
    /// each destination carries in bytes of the delivered type, and the invariants those counters
    /// have to satisfy. Each value family reports one log line:
    /// the total value count, the destination names (`direct` / `stack` / `frame`) as counts, and
    /// `*_bytes` as the sizes of the delivered types in that destination. A family whose total
    /// count is zero prints nothing: an absent line reads as zero, so a body's counts are its lines
    /// and the aggregate tools divide by the bodies that emitted the line. Every count is a
    /// property of the decisions rather than of the order the placements were decided in, which is
    /// why they are all reported here, after the last of them, instead of between them.
    ///
    /// Each value family computes its counts from the decisions that placed the values; its frame
    /// counter is then compared against the frame layout's own record (`FrameSlotCounts`). A value the
    /// placement decisions put in the frame but the owner holds no slot for -- or a slot no placement
    /// claims -- fails here instead of showing up as a body whose value families do
    /// not add up.
    ///
    /// Call after the final plan rebuild following spawn expansion. The frame maps are fixed during
    /// layout and proved unchanged by `FrameSignature`; the register-value denominator is re-derived in
    /// that rebuild, so auditing at layout time would describe the body before expansion rather than
    /// the one codegen sees.
    fn report(input: ReportInput) Zcu.SemaError!void {
        const frame_slot_counts = try FrameSlotCounts.init(input.pt, input.frame_layout);

        const value_table = [_]struct {
            name: []const u8,
            source: FrameSlotSource,
            placement: PlacementCounts,
        }{
            .{ .name = "alloc", .source = .alloc, .placement = try PlacementCounts.alloc(input.pt, input.sema, input.func_index, input.value_requests) },
            .{ .name = "call-result", .source = .call_result, .placement = try PlacementCounts.callResult(input.pt, input.sema, input.func_index, input.call_sites, input.flat_body) },
            .{ .name = "ret-location", .source = .ret_slot, .placement = try PlacementCounts.retLocation(input.pt, input.func_index, input.value_requests) },
            .{ .name = "resume-value", .source = .resume_value, .placement = try PlacementCounts.resumeValue(input.pt, input.sema, input.func_index, input.value_requests) },
            .{ .name = "block-param", .source = .block_param, .placement = try PlacementCounts.blockParam(input.pt, input.func_index, input.spill_record) },
            .{ .name = "register-value", .source = .register_value, .placement = try PlacementCounts.registerValue(input.pt, input.func_index, input.spill_record) },
        };

        var locals_placement: PlacementCounts = .{};
        for (value_table) |value| {
            const placed = value.placement.frame;
            const fields = frame_slot_counts.bySource(value.source);
            alwaysAssert(
                placed.count == fields.count and placed.bytes == fields.bytes,
                "placement value frame counts disagree with layout source: value={s} placed_count={d} placed_bytes={d} field_count={d} field_bytes={d}",
                .{ value.name, placed.count, placed.bytes, fields.count, fields.bytes },
            );
            locals_placement.add(value.placement);
        }

        alwaysAssert(
            locals_placement.total == locals_placement.direct.count + locals_placement.stack.count + locals_placement.frame.count,
            "locals-placement destination counts do not sum to total: total={d} direct={d} stack={d} frame={d}",
            .{ locals_placement.total, locals_placement.direct.count, locals_placement.stack.count, locals_placement.frame.count },
        );

        const frame_fields = frame_slot_counts.allSources();
        alwaysAssert(
            locals_placement.frame.count == frame_fields.count and locals_placement.frame.bytes == frame_fields.bytes,
            "locals-placement frame counts disagree with the frame group: placed_count={d} placed_bytes={d} field_count={d} field_bytes={d}",
            .{ locals_placement.frame.count, locals_placement.frame.bytes, frame_fields.count, frame_fields.bytes },
        );

        if (locals_placement.total > 0) {
            log.debug(
                "locals-placement: func={d} total={d} direct={d} stack={d} frame={d} direct_bytes={d} stack_bytes={d} frame_bytes={d} max_slot_bytes={d}",
                .{
                    @intFromEnum(input.func_index),
                    locals_placement.total,
                    locals_placement.direct.count,
                    locals_placement.stack.count,
                    locals_placement.frame.count,
                    locals_placement.direct.bytes,
                    locals_placement.stack.bytes,
                    locals_placement.frame.bytes,
                    frame_slot_counts.max_slot_bytes,
                },
            );
        }
    }
};

/// The frame-byte report's private namespace. It measures the laid-out frame tuple against the
/// `FrameLayout.Group` windows; it does not read or depend on placement decisions.
const FrameBytes = struct {
    /// One group's boundary in the frame tuple and the two byte counts the report attributes to it.
    /// `padding` is the gap between the previous group's last field and this group's first one: field
    /// alignment inside a group and the alignment of the next group's first field are two different
    /// currencies in a layout change, so they are counted apart. Tail padding has no group and is
    /// counted on its own.
    const Group = struct {
        window: FrameLayout.GroupWindow,
        size: u64 = 0,
        padding: u64 = 0,
    };

    /// The frame's fixed prefix plus one reported field per `FrameLayout.Group`, in rank order. The
    /// compile-time comparison keeps the log vocabulary and the layout enum on one list: adding a group
    /// without adding its field here fails at compile time instead of turning its bytes into padding in
    /// the instrument.
    const Groups = struct {
        pc: Group,
        params: Group,
        locals: Group,
        child: Group,

        comptime {
            const reported = @typeInfo(@This()).@"struct".fields;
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
    /// Reading the frame type and slot columns from the same `FrameLayout` keeps the two readings
    /// paired: `frame_ty` comes from `FrameLayout.finish` over that slot list, and a frame with an
    /// equal field count but a different tuple would give `structFieldOffset` a plausible index
    /// while the group bytes silently described a layout that does not exist.
    fn report(input: ReportInput) Zcu.SemaError!void {
        const pt = input.pt;
        const func_index = input.func_index;
        const frame_layout = input.frame_layout;
        const frame_ty = frame_layout.frameType();
        const param_base = FrameLayout.paramSlotFieldAt(0);
        var reported: Groups = .{
            .pc = .{ .window = .{ .start = FrameLayout.pc, .end = param_base } },
            .params = .{ .window = .{ .start = param_base, .end = FrameLayout.paramSlotFieldAt(frame_layout.paramCount()) } },
            .locals = .{ .window = frame_layout.window(.locals) },
            .child = .{ .window = frame_layout.window(.child) },
        };
        // Resolve the frame tuple first: `structFieldOffset` asserts it, and this is the first
        // place that asks for the frame tuple's offsets.
        const frame_size = try frame_ty.abiSizeSema(pt);
        var previous_end: u64 = 0;
        inline for (@typeInfo(Groups).@"struct".fields) |field| {
            const group = &@field(reported, field.name);
            if (group.window.len() != 0) {
                for (group.window.start..group.window.end) |field_index| {
                    const field_size = try frame_layout.slotType(field_index).abiSizeSema(pt);
                    const offset = frame_ty.structFieldOffset(field_index, pt.zcu);
                    if (offset > previous_end) group.padding += offset - previous_end;
                    previous_end = offset + field_size;
                    group.size += field_size;
                }
            }
        }
        const tail = if (frame_size > previous_end) frame_size - previous_end else 0;
        // The frame's own alignment is what bounds the padding a different field order could still
        // remove: a frame layout free to reorder fields packs them without internal gaps, so only the final
        // rounding to this alignment is unavoidable. The assertion owns the invariant; `abortCompilation`
        // only supplies the value-position arm that a void `alwaysAssert` cannot.
        const frame_alignment = try frame_ty.abiAlignmentSema(pt);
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
};
