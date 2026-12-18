//! Slot layout in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const AirWriter = @import("./AirWriter.zig");
const CallSite = @import("./CallSite.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const PointerFlow = @import("./PointerFlow.zig");
const Operands = @import("./Operands.zig");
const ParamFact = @import("./ParamFact.zig");
const PlanSession = @import("./PlanSession.zig");
const PlanTables = @import("./PlanTables.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const TypeFacts = @import("./TypeFacts.zig");
const FrameSlotSource = FrameLayout.FrameSlotSource;
const ReadOnlyWalker = Operands.ReadOnlyWalker;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;
const log = FailureChannel.log;

/// The frame the emitter addresses, in the group order it depends on (pc, params, locals, child),
/// plus the values that never need a frame slot at all: a container result or a call result whose
/// reads all stay in the segment that produces it becomes an entry-zone alloca (all call-result
/// `.stack` sites share one), a loop-switch operand uses the entry-zone alloca that drive reissues,
/// and a yield resume value reads the driver's payload. The frame's reason to exist -- surviving a
/// suspension -- does not apply to them. Deciding that and laying the frame out happen together,
/// since the decision is what asks for the slots.
///
/// The order `init` runs the decisions in is a dependency chain, not a sequence a caller may pick
/// from. Every step `init` calls appears here in the same order; the ones with a precondition state
/// what would go wrong if they ran earlier:
///
/// 1. `appendPreambleSlots`: the pc slot and one parameter slot per `frame`-passed parameter. Every
///    later slot index is derived from this prefix, so nothing may precede it; `stack` and `none`
///    parameters own no `frame.params` slot.
/// 2. `placeLoopSwitchOperands`: an entry-zone alloca per non-zero-width loop-switch operand.
/// 3. `placeZcallStackParams`: the two entry-zone zcall passing slots (shared `StackParams`
///    storage and the `params` pointer slot) when any site has a non-empty stack tuple.
/// 4. `placeValueContainers`: a container's slot or entry-zone alloca, decided per container.
/// 5. `promoteLocals`: the alloc promotion loop, which fills `alloc_frame`.
/// 6. `placeRetSlot`: the zfn's own `ret_ptr` result slot when its uses cross a suspension
///    or escape; this is a `frame.locals` slot with source `ret_slot`.
/// 7. `collectCancelTails`: the cancel-guard elision reads the finalized result policy (the
///    caller-result delegation table and the zero-width set) and the body-tree continuation; it
///    runs before emission, and its tables are already final after `collectCallResults`.
/// 8. `placeCallResults`: the call-result stack/frame placement. A non-delegated site takes a frame
///    slot when a read crosses a suspension, and every other site joins the shared entry-zone stack
///    slot. A site with no laid-down reader still joins the stack slot so the callee always receives
///    a valid result pointer.
/// 9. `placeResumeValues`: each yield resume value reads either the driver's payload (`yield_direct`)
///    or a frame slot the resume value save fills (`yield_frame`). It has no ordering constraint on
///    the steps above, and the prologue reads both tables, so it runs before `init` returns.
/// 10. `placeSpilledValues`: one locals slot per spilled definition, numbered in the analysis' order.
///     The slot numbers are what a rebuild preserves, so the iteration order is part of the rebuild
///     proof (`FrameSignature`).
/// 11. `appendChildSlot`: the single shared child-frame slot, sized by the call-site summary.
///
/// `spawn_stack_allocs` is filled by `BodyPipeline.expand` after `init`, when spawn sites add
/// their per-site `StackParams` allocas; the flat emitter lays those allocas at their body
/// positions. LLVM's `buildAllocaInner` lifts every AIR `alloc` to the function entry block, so a
/// spawn inside a loop still owns one static stack slot, not one per iteration.
///
/// `frame_ty` is then the tuple over the resulting slot list; it is the value published to call
/// sites and the one `FrameSignature` proves a rebuild still asks for.
const SlotLayout = @This();

frame: FrameLayout = .{},
frame_ty: Type = undefined,
alloc_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Site -> pointer of the site's own result type into the shared entry-zone alloca. Every
/// `.stack` call-result site shares `call_result_stack_alloc`; this map keeps the type-correct
/// pointer each site hands to its callee and each reader loads through.
call_result_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// The one shared entry-zone alloca for all `.stack` call-result sites, its padded size,
/// strictest alignment and site count; null/0 when no site took the stack placement. The audit
/// reports both the per-site delivered bytes and this physical slot so union reuse stays visible.
call_result_stack_alloc: ?Air.Inst.Index = null,
call_result_stack_bytes: u64 = 0,
call_result_stack_align: InternPool.Alignment = .none,
value_container_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// The per-drive zcall argument-passing slots; see `ZcallStackParams`.
zcall_stack_params: ?ZcallStackParams = null,
/// `.alloc` instructions a spawn expansion added for its per-site `StackParams` tuple. They are
/// per-drive stack storage the flat emitter lays at their body positions, distinct from source
/// allocs in `alloc_stack` whose placement is partitioned by `promoteLocals`. LLVM emits every AIR
/// `alloc` in the function entry block, so a spawn site inside a loop keeps one static slot.
spawn_stack_allocs: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Entry-zone allocas holding a loop switch's operand. The head stores the initial operand and
/// every `switch_dispatch` stores the next one before jumping back, so the slot only has to
/// survive the back edge inside one drive; the entry zone reissues it at the start of each drive.
loop_switch_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Non-zero-width loop-switch operands the plan asked to place, and their total bytes. The
/// report's `frame` is `operands - stack` and `frame_bytes` is the byte remainder, so an operand
/// that stops getting its entry-zone slot is reported as a frame placement instead of a
/// hardcoded zero. The stack placement is unconditional today because the head's store, every
/// dispatch store and the head's load share one drive; the subtraction keeps a regression visible.
loop_switch_operand_count: usize = 0,
loop_switch_bytes: u64 = 0,
/// Yield resume values read straight out of the `.resuming` payload. The driver writes the argument
/// before dispatching, and every read of such a value happens in the segment that resumes past
/// the yield, so the payload is the slot: no frame space, no alloca, and no resume value save.
yield_direct: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Locals-group slot for the `.ret_ptr`/`ret_load` mechanism when `ret_ptr` accesses cross a
/// suspension or escape; null when all `ret_ptr` uses redirect straight to the hidden result
/// location (or the result has no runtime bits). Only the `.frame` arm fills it.
ret_slot: ?u32 = null,
/// Field pointer `BodyPrologue.rewriteStorage` builds for `ret_slot`; the emitter loads through
/// it at terminal `ret_load`. Null until the prologue builds it; kept beside the slot instead of
/// inside `PlanTables.RetLocation` so the layout decision stays immutable.
ret_slot_ptr: ?Air.Inst.Index = null,

/// The two per-drive zcall argument-passing slots, present only when at least one `zcall` site has
/// a non-empty `stack` tuple: one shared `StackParams` storage alloca sized/aligned to the widest
/// and strictest site tuple, and one `?*const anyopaque` pointer slot the sites store into. Both
/// live in the entry zone and are reissued by every drive.
pub const ZcallStackParams = struct {
    storage_alloc: Air.Inst.Index,
    params_slot_alloc: Air.Inst.Index,
};

/// Pick the type of the shared child slot: the wider child frame wins, and equal sizes keep the
/// incumbent so two same-size candidates cannot flip the chosen storage type mid-iteration. Alignment
/// is not decided here -- the slot declares the strictest alignment of its candidates, so a smaller
/// frame asking for more is served by where the slot sits, not by a different storage type.
fn widerChildFrameType(current: ?Type, candidate: Type, zcu: *const Zcu) Type {
    const ty = current orelse return candidate;
    if (candidate.abiSize(zcu) > ty.abiSize(zcu)) return candidate;
    return ty;
}

/// The shared child-frame slot: one child is done before its parent proceeds, so call sites never
/// overlap and a single slot serves them all. Its size is the largest child frame and its alignment
/// the strictest among them; a leaf has no call site, so the slot is absent rather than empty.
pub const ChildSlot = struct {
    ty: ?Type = null,
    alignment: InternPool.Alignment = .none,

    /// Size the shared slot from the call-site records; a leaf leaves both fields at their defaults.
    pub fn init(pt: Zcu.PerThread, call_site_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, CallSite)) ChildSlot {
        const zcu = pt.zcu;
        var child: ChildSlot = .{};
        var site_it = call_site_of.valueIterator();
        while (site_it.next()) |site| {
            child.ty = widerChildFrameType(child.ty, site.frame_ty, zcu);
            child.alignment = child.alignment.max(site.frame_ty.abiAlignment(zcu));
        }
        return child;
    }
};

/// The inputs of `SlotLayout.init`, named so the parameter list, the loop-switch list, the child
/// summary and the two output sinks cannot be passed in the wrong order. `pt` and `sema` stay
/// positional: they are the context every function in the file takes, not this layout's data.
const SlotLayoutInput = struct {
    session: *PlanSession,
    tables: *PlanTables,
    /// The body's parameter facts.
    param_fact: *const ParamFact,
    /// The loop switches whose operands take an entry-zone alloca (see `init`), in plan order.
    loop_switch_insts: []const Air.Inst.Index,
    child: ChildSlot,
    /// The instruction writer and the body list the entry-zone allocas are appended to.
    writer: *AirWriter,
    emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
};

/// The mutable view the private layout phases share. It exists so `init` stays a short phase script
/// whose call order is the contract, while each helper states the precondition it consumes. The
/// list inputs are slices here: `init` reads them but never owns or grows them.
const LayoutBuild = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    session: *PlanSession,
    tables: *PlanTables,
    writer: *AirWriter,
    emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
    layout: *SlotLayout,

    /// Establish the frame's fixed prefix: pc, then the `frame` parameters in declaration order.
    /// `stack` parameters travel in the per-drive tuple and `none` parameters have no path, so
    /// neither takes a `frame.params` slot.
    fn appendPreambleSlots(self: *LayoutBuild, entries: []const ParamFact.Entry) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        // `FlatPlan.pc_ty` is a `Type`; the layout's append family takes interned types, because a
        // layout slot is storage and never a query.
        try self.layout.frame.appendPcSlot(gpa, self.session.plan.pc_ty.toIntern());
        var frame_slot: u32 = 0;
        for (entries) |entry| switch (entry.passing_mode) {
            .none => abortCompilation("a single-valued parameter reached a passing entry", .{}),
            .stack => {},
            .frame => {
                const declared_slot = requirePresent(entry.frame_slot, "a frame parameter without a slot: inst={d}", .{
                    @intFromEnum(entry.arg_inst),
                });
                alwaysAssert(declared_slot == frame_slot, "frame parameter slot {d} arrived at cursor {d}", .{
                    declared_slot, frame_slot,
                });
                try self.layout.frame.appendParamSlot(gpa, InstView.dataAs(self.sema, entry.arg_inst, .arg).ty.toType().toIntern());
                frame_slot += 1;
            },
        };
    }

    /// Reserve the shared `StackParams` storage and `params` pointer slot when any `zcall` site has
    /// a non-empty stack tuple. The storage's size and alignment are independent maxima over the
    /// site tuples: the largest tuple need not carry the strictest alignment. Both allocas are
    /// entry-zone material and are reissued on every drive.
    fn placeZcallStackParams(self: *LayoutBuild) Zcu.SemaError!void {
        const pt = self.pt;
        const gpa = self.sema.gpa;
        var max_size: u64 = 0;
        var max_align: InternPool.Alignment = .none;
        var found = false;
        var site_it = self.tables.call_site_of.valueIterator();
        while (site_it.next()) |site| {
            if (!site.param_fact.hasStackParams()) continue;
            const tuple_ty = site.param_fact.stackParamsType();
            found = true;
            max_size = @max(max_size, try tuple_ty.abiSizeSema(pt));
            max_align = max_align.max(try tuple_ty.abiAlignmentSema(pt));
        }
        if (!found) return;
        const storage_align = if (max_align == .none) InternPool.Alignment.@"1" else max_align;
        const array_ty = try pt.arrayType(.{ .len = max_size, .child = .u8_type });
        const storage_ptr_ty = try pt.ptrType(.{
            .child = array_ty.toIntern(),
            .flags = .{ .alignment = storage_align },
        });
        const storage_alloc = try self.writer.appendAlloc(storage_ptr_ty);
        try self.emitted_body.append(gpa, storage_alloc);
        const const_anyopaque_ptr_ty = try TypeFacts.naturalConstPtrType(pt, Type.fromInterned(.anyopaque_type));
        const opt_const_anyopaque_ty = try pt.optionalType(const_anyopaque_ptr_ty.toIntern());
        const params_slot_ptr_ty = try TypeFacts.naturalPtrType(pt, opt_const_anyopaque_ty);
        const params_slot_alloc = try self.writer.appendAlloc(params_slot_ptr_ty);
        try self.emitted_body.append(gpa, params_slot_alloc);
        self.layout.zcall_stack_params = .{
            .storage_alloc = storage_alloc,
            .params_slot_alloc = params_slot_alloc,
        };
    }

    /// Issue each loop switch's entry-zone alloca and record the byte total the placement audit
    /// compares against. Runs before the entry dispatch so a later drive reissues the slot it reads.
    fn placeLoopSwitchOperands(self: *LayoutBuild, loop_switch_insts: []const Air.Inst.Index) Zcu.SemaError!void {
        const pt = self.pt;
        const zcu = pt.zcu;
        const gpa = self.sema.gpa;
        // A loop switch's operand is the switch's re-dispatch state: the head stores the initial
        // operand and every `switch_dispatch` stores the next one before jumping back to the head.
        // Both stores and the head's load execute in the same drive -- a resume enters the
        // continuation after the yield, never the head -- so an entry-zone alloca is enough and the
        // slot never has to outlive the segment. The alloca is issued here, before the entry dispatch;
        // a continuation resumed in a later drive writes and reads the alloca that drive reissued,
        // not a previous drive's stack address. A zero-width operand (`switch (@as(void, {}))`) has
        // nothing to carry across the back edge: it gets no slot, so the head emits neither a store
        // nor a load and a re-dispatch only branches back. `hasRuntimeBits` is the same predicate
        // `emitSwitch` folds the case list with, so an operand that gets no slot here is exactly
        // one whose dispatch has no value to compare.
        for (loop_switch_insts) |inst| {
            const operand_ty = AirView.of(self.sema).typeOf(InstView.dataAs(self.sema, inst, .pl_op).operand, &zcu.intern_pool);
            if (!operand_ty.hasRuntimeBits(zcu)) continue;
            self.layout.loop_switch_operand_count += 1;
            self.layout.loop_switch_bytes += try operand_ty.abiSizeSema(pt);
            const alloc_inst = try self.writer.appendAlloc(try TypeFacts.naturalPtrType(pt, operand_ty));
            try self.emitted_body.append(gpa, alloc_inst);
            try self.layout.loop_switch_stack.put(gpa, inst, alloc_inst);
        }
    }

    /// Give each value container the smallest storage whose scope covers its deliveries and reads.
    fn placeValueContainers(self: *LayoutBuild) Zcu.SemaError!void {
        const pt = self.pt;
        const zcu = pt.zcu;
        const gpa = self.sema.gpa;
        const frame = &self.layout.frame;
        // A value container takes the same placements a call result does: writes and reads that
        // share one segment need no frame space, so the slot becomes an entry-zone alloca instead.
        // The alloca is issued here and appended once, and the reader below takes it as it is.
        for (self.tables.value_containers.items) |inst| {
            const container_ty = InstView.dataAs(self.sema, inst, .ty_pl).ty.toType();
            // A container whose value has no runtime bits stores and delivers nothing: its
            // readers name the type's one value (see `serveValueContainerReads`), so it owns no slot
            // here -- and `valueContainerPtr` then reports a missed reader by name instead of
            // handing it zero-width storage.
            if (!container_ty.hasRuntimeBits(zcu)) continue;
            switch (try Placement.valueContainer(self.sema, self.session, inst)) {
                .stack => {
                    const alloc_inst = try self.writer.appendAlloc(try TypeFacts.naturalPtrType(pt, container_ty));
                    try self.emitted_body.append(gpa, alloc_inst);
                    try self.layout.value_container_stack.put(gpa, inst, alloc_inst);
                },
                .frame => |source| {
                    const slot = try frame.appendLocalSlot(gpa, container_ty.toIntern(), source);
                    try self.tables.value_container_frame.put(gpa, inst, slot);
                },
                .direct => abortCompilation("a container reported a direct placement", .{}),
            }
        }
    }

    /// Promote each `alloc` whose accesses stay in one segment and reserve a frame slot for the rest.
    /// The `.alloc` root runs through the shared `PointerFlow` closure; this phase owns the alloc
    /// decision and all of its logging (`alloc-state-join`, `alloc-escape`, `alloc-promotion`) beside
    /// the frame-slot reservation they describe.
    fn promoteLocals(self: *LayoutBuild) Zcu.SemaError!void {
        const zcu = self.pt.zcu;
        const gpa = self.sema.gpa;
        const frame = &self.layout.frame;
        // On-demand promotion: a local whose accesses stay in the segment that establishes it needs
        // no frame space, because no suspension outlives the access. The decision leans conservative
        // -- anything the visitor cannot see or classify puts the local back in the frame -- and the
        // count below is the measurement that judges it. The decision and its slot are recorded in the
        // same pass because the pointer flow reads the emission order and the graph, never the tables
        // this loop writes: no local's decision depends on an earlier local's slot.
        var spawn_first_calls = try self.session.emission_order.collectSpawnFirstCalls();
        defer spawn_first_calls.deinit(gpa);
        var walker: ReadOnlyWalker = .{ .sema = self.sema };
        for (self.tables.alloc_insts.items) |inst| {
            const roots = [_]Air.Inst.Index{inst};
            var result = try PointerFlow.analyze(.{
                .sema = self.sema,
                .emission_order = &self.session.emission_order,
                .graph = &self.session.graph,
                .spawn_first_calls = &spawn_first_calls,
                .walker = &walker,
                .root_kind = .alloc,
                .roots = &roots,
            });
            defer result.deinit(gpa);
            for (result.events.items) |event| switch (event) {
                .state_join => |join| log.debug("alloc-state-join: func={d} inst={d} existing={s} incoming={s}", .{
                    @intFromEnum(self.session.func_index), @intFromEnum(join.inst), @tagName(join.existing), @tagName(join.incoming),
                }),
                .escape => |escape| log.debug("alloc-escape: func={d} inst={d} use_inst={d} tag={s} state={s}", .{
                    @intFromEnum(self.session.func_index),
                    @intFromEnum(escape.inst),
                    @intFromEnum(escape.use_inst),
                    @tagName(escape.tag),
                    @tagName(escape.state),
                }),
            };
            switch (result.placement) {
                .stack => try self.layout.alloc_stack.put(gpa, inst, {}),
                .frame => |reason| {
                    log.debug("alloc-promotion: func={d} inst={d} reason={s}", .{
                        @intFromEnum(self.session.func_index), @intFromEnum(inst), @tagName(reason),
                    });
                    var fired_it = result.fired_reasons.iterator();
                    while (fired_it.next()) |also_reason| {
                        if (also_reason == reason) continue;
                        log.debug("alloc-promotion: func={d} inst={d} also_reason={s}", .{
                            @intFromEnum(self.session.func_index), @intFromEnum(inst), @tagName(also_reason),
                        });
                    }
                    const alloc_ty = InstView.dataAs(self.sema, inst, .ty);
                    const alloc_value_ty = alloc_ty.childType(zcu);
                    // A zero-width local keeps its slot even though no value is ever written through it: the
                    // address is what the code asked for (`@intFromPtr(&x)` must stay stable across a
                    // suspend), and a field of a zero-width type has an offset without occupying bytes.
                    const slot = try frame.appendLocalSlot(gpa, alloc_value_ty.toIntern(), .alloc);
                    // `var x: T align(N)` records N on the allocation's pointer type, and a stack slot
                    // would honor it. The frame is that storage now, so the declaration travels with the
                    // slot.
                    frame.requireSlotAlign(slot, alloc_ty.ptrAlignment(zcu), alloc_value_ty.abiAlignment(zcu));
                    try self.tables.alloc_frame.put(gpa, inst, slot);
                },
            }
        }
    }

    /// Reserve the frame slot for the `.ret_ptr`/`ret_load` mechanism when the pre-layout
    /// `ret_ptr` analysis found a crossing access or escape. The slot type is the resolved user
    /// result type; the prologue redirects `ret_ptr` uses at its field pointer and the emitter
    /// copies it at terminal `ret_load`.
    fn placeRetSlot(self: *LayoutBuild) Zcu.SemaError!void {
        const ret_ty = switch (self.tables.ret_location) {
            .frame => |ty| ty,
            else => return,
        };
        const slot = try self.layout.frame.appendLocalSlot(
            self.sema.gpa,
            ret_ty.toIntern(),
            .ret_slot,
        );
        self.layout.ret_slot = slot;
    }

    /// Decide the cancel-guard elision once the call-result policy is final. The delegation table
    /// and zero-width set were filled by `collectCallResults`; the remaining question is the body-tree
    /// continuation, so no placement step has to run first.
    fn collectCancelTails(self: *LayoutBuild) Zcu.SemaError!void {
        try self.tables.collectCallTails(self.sema, &self.session.body_tree);
    }

    /// Place call results in an entry-zone stack slot or the frame; caller-result delegation sites
    /// are not in the request list and own no storage here.
    fn placeCallResults(self: *LayoutBuild) Zcu.SemaError!void {
        const pt = self.pt;
        const gpa = self.sema.gpa;
        const frame = &self.layout.frame;
        var stack_sites: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer stack_sites.deinit(gpa);
        var max_size: u64 = 0;
        var max_align: InternPool.Alignment = .none;
        for (self.tables.call_result_frame_requests.items) |z_inst| {
            const site: CallSite = requirePresent(self.tables.call_site_of.get(z_inst), "call-result request without a call-site record: inst={d}", .{@intFromEnum(z_inst)});
            switch (Placement.callResult(self.session, z_inst)) {
                .stack => {
                    try stack_sites.append(gpa, z_inst);
                    const size = try site.callee_result_ty.abiSizeSema(pt);
                    max_size = @max(max_size, size);
                    max_align = max_align.max(site.callee_result_ty.abiAlignment(pt.zcu));
                },
                .frame => |source| {
                    const slot = try frame.appendLocalSlot(gpa, site.callee_result_ty.toIntern(), source);
                    try self.tables.call_result_frame.put(gpa, z_inst, slot);
                },
            }
        }
        if (stack_sites.items.len == 0) return;
        // One entry-zone alloca serves every stack site: the sites' live ranges cannot overlap
        // because a `.stack` result has no reader across a suspension and every other zcall is a
        // suspension point (a reader behind it would have made the site `.frame`). Size and
        // alignment take independent maxima over the sites; each site's typed pointer bitcast is
        // derived once in the entry zone and reused by its callee handoff and reader loads.
        const storage_align = if (max_align == .none) InternPool.Alignment.@"1" else max_align;
        const array_ty = try pt.arrayType(.{ .len = max_size, .child = .u8_type });
        const storage_ptr_ty = try pt.ptrType(.{
            .child = array_ty.toIntern(),
            .flags = .{ .alignment = storage_align },
        });
        const storage_alloc = try self.writer.appendAlloc(storage_ptr_ty);
        try self.emitted_body.append(gpa, storage_alloc);
        self.layout.call_result_stack_alloc = storage_alloc;
        self.layout.call_result_stack_bytes = max_size;
        self.layout.call_result_stack_align = storage_align;
        for (stack_sites.items) |z_inst| {
            const site: CallSite = requirePresent(self.tables.call_site_of.get(z_inst), "call-result stack site without a call-site record: inst={d}", .{@intFromEnum(z_inst)});
            const ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(pt, site.callee_result_ty)).toIntern());
            const site_ptr = try self.writer.appendBitcast(ptr_ty_ref, storage_alloc.toRef());
            try self.emitted_body.append(gpa, site_ptr);
            try self.layout.call_result_stack.put(gpa, z_inst, site_ptr);
        }
    }

    /// Read a resume value straight from the `.resuming` payload when no further suspension stands
    /// between the driver's write and the read; reserve a save slot otherwise.
    fn placeResumeValues(self: *LayoutBuild) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const frame = &self.layout.frame;
        // A yield's resume value takes the same placements the call results and the container slots
        // take. The driver writes the argument into the task's `.resuming` payload before
        // dispatching, so a read before the next suspension reads it in place and needs no slot at
        // all: there the payload is the slot. A read that crosses a further suspension reads a slot
        // in the frame that the resume value save fills, because only a save outlives the payload.
        for (self.tables.yield_frame_requests.items) |inst| {
            const yield_ty = InstView.dataAs(self.sema, inst, .ty_op).ty.toType();
            switch (Placement.resumeValue(self.session, inst)) {
                .direct => try self.layout.yield_direct.put(gpa, inst, {}),
                .frame => |source| {
                    const slot = try frame.appendLocalSlot(gpa, yield_ty.toIntern(), source);
                    try self.tables.yield_frame.put(gpa, inst, slot);
                },
                .stack => abortCompilation("a resume value reported a stack placement", .{}),
            }
        }
    }

    /// Reserve a frame slot for every spilled value the analysis named, carrying its recorded type.
    fn placeSpilledValues(self: *LayoutBuild) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const frame = &self.layout.frame;
        // The spill record's slots join the same group: a spilled register value is frame-resident
        // storage the same way a promoted local is, and nothing downstream can tell the two apart
        // once the frame is a tuple. The record still decides which values need one -- that analysis is
        // the whole reason the slot exists -- so this loop only records the answer.
        //
        // Every definition in the record has runtime bits and a type the frame can hold: `SpillAnalysis.analyze`
        // admits one only after proving both, so this loop reserves a slot for each and `emitSpills`
        // can read the slot back. A miss is the analysis and this reservation disagreeing.
        for (self.session.spill.defs.items) |def| {
            const def_ty: Type = requirePresent(self.session.spill.ty_of.get(def), "a spilled definition without a type: inst={d}", .{@intFromEnum(def)});
            const slot = try frame.appendLocalSlot(gpa, def_ty.toIntern(), .register_value);
            try self.session.spill.slot_of.put(gpa, def, slot);
        }
    }

    /// Reserve the single shared child-frame slot, sized by the call-site summary.
    fn appendChildSlot(self: *LayoutBuild, child: ChildSlot) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const zcu = self.pt.zcu;
        if (child.ty) |child_slot_ty| {
            const slot = try self.layout.frame.appendChildSlot(gpa, child_slot_ty.toIntern());
            self.layout.frame.requireSlotAlign(slot, child.alignment, child_slot_ty.abiAlignment(zcu));
        }
    }
};

/// Run the layout decisions in dependency order. The helpers are private so this call list stays the
/// contract; each helper states the precondition it consumes, and the phase checks that can fail
/// silently live in the owning analysis (`PlanTables`) rather than in a comment here.
pub fn init(
    pt: Zcu.PerThread,
    sema: *Sema,
    input: SlotLayoutInput,
) Zcu.SemaError!SlotLayout {
    const gpa = sema.gpa;
    var layout: SlotLayout = .{};
    errdefer layout.deinit(gpa);
    var build: LayoutBuild = .{
        .pt = pt,
        .sema = sema,
        .session = input.session,
        .tables = input.tables,
        .writer = input.writer,
        .emitted_body = input.emitted_body,
        .layout = &layout,
    };
    try build.appendPreambleSlots(input.param_fact.entries);
    try build.placeLoopSwitchOperands(input.loop_switch_insts);
    try build.placeZcallStackParams();
    try build.placeValueContainers();
    try build.promoteLocals();
    try build.placeRetSlot();
    try build.collectCancelTails();
    try build.placeCallResults();
    try build.placeResumeValues();
    try build.placeSpilledValues();
    try build.appendChildSlot(input.child);
    layout.frame_ty = try build.layout.frame.tupleType(gpa, pt);
    return layout;
}

pub fn deinit(self: *SlotLayout, gpa: std.mem.Allocator) void {
    self.frame.deinit(gpa);
    self.alloc_stack.deinit(gpa);
    self.call_result_stack.deinit(gpa);
    self.value_container_stack.deinit(gpa);
    self.spawn_stack_allocs.deinit(gpa);
    self.loop_switch_stack.deinit(gpa);
    self.yield_direct.deinit(gpa);
}

/// Where a value path puts a value it has to place. The three value paths return it -- call result,
/// value container and resume value -- so "two maps, who contains whom" becomes one expression at
/// the call site. An `alloc` instruction answers the same question through `PointerFlow.Placement`:
/// that one also carries the reason a promotion happened, and is never `direct`, because an `alloc`
/// has storage by definition.
///
/// The three arms are the buckets every placement tally is indexed by (`PlacementAudit.Placement`),
/// and each concrete answer carries what its own question needs -- an `alloc` the reason, a value
/// the path's frame-slot source. The concrete types stay distinct because the questions do: an
/// `alloc` asks "where does this storage live", and its answer decides how every use of the address
/// is rewritten; a value asks "which storage covers this live range", and its answer decides where
/// one definition is read from. Each is private to its own file and carries the bare name
/// `Placement` there, so the file, not a prefix, says which question was answered.
///
/// `direct` is the answer that says the value needs no storage of the pass's: the consumer reads
/// what the producer already wrote. It is used only by resume values here; call-result delegation
/// is decided in `PlanTables` and those sites never enter the slot placement. The constructors
/// below answer one path's question and write no table: they read the tables their question needs
/// and return the answer, which `SlotLayout.init` records where that path's tables live, because a
/// call result, a container and a resume value each keep their own stack alloca, their own frame
/// slot map and their own direct marker. Their segment queries stay private here because the same
/// "reads stay in one segment" answer means a different placement on each path: an entry-zone slot
/// for a call result, the resume payload for a yield, and a different frame-slot source on every
/// path. Keeping the query path-agnostic is what lets call result and resume value share it.
///
/// `loop_switch` and `register_value` get no constructor on purpose. A loop switch's operand is
/// unconditionally stack-placed (see `loop-switch-placement`), and a spilled definition is the
/// `SpillRecord`'s answer rather than a question asked here; giving either an empty constructor
/// would say "this path decides" where it does not.
const Placement = union(enum) {
    direct: ?Air.Inst.Index,
    stack,
    frame: FrameSlotSource,

    /// The two storage gears a non-delegated call result can take. Caller-result delegation is
    /// decided in `PlanTables` and never reaches the slot layout, so this question has no direct
    /// arm.
    const CallResultPlacement = union(enum) {
        stack,
        frame: FrameSlotSource,
    };

    /// A non-delegated call result takes an entry-zone stack slot when every read stays in the
    /// segment that produces the result; a read crossing a suspension takes the frame slot.
    /// Caller-result delegation is already excluded from the request list, so this question has
    /// only the two storage gears. The callee's own ret-location contract guarantees its hidden
    /// result pointer is written only at the terminal return.
    fn callResult(
        session: *PlanSession,
        z_inst: Air.Inst.Index,
    ) CallResultPlacement {
        if (zInstResultStaysInSegment(&session.emission_order, &session.graph, z_inst)) {
            return .stack;
        }
        return .{ .frame = .call_result };
    }

    /// A value container's slot is written by its delivery and read by its consumers, so it takes the
    /// entry zone when the two share a segment and the frame when a suspension separates them.
    /// It has no direct placement at all: the `br` that delivers into the container writes the slot
    /// itself, so there is always storage of the pass's involved.
    fn valueContainer(
        sema: *Sema,
        session: *PlanSession,
        container_inst: Air.Inst.Index,
    ) Zcu.SemaError!Placement {
        if (try valueContainerStaysInSegment(
            sema,
            &session.emission_order,
            &session.graph,
            container_inst,
        )) return .stack;
        return .{ .frame = .value_container };
    }

    /// A resume value is written into the task's `.resuming` payload by the driver before it
    /// dispatches, so a read in that segment reads the payload in place and needs no storage of the
    /// pass's. Only a read that crosses a further suspension needs the slot the resume value save
    /// fills, because the next resume overwrites the payload.
    fn resumeValue(session: *PlanSession, inst: Air.Inst.Index) Placement {
        if (zInstResultStaysInSegment(&session.emission_order, &session.graph, inst)) return .{ .direct = null };
        return .{ .frame = .resume_value };
    }

    /// Whether every read of a z instruction's result stays in the segment that produces it, so that
    /// no suspension ever stands between the value and a read of it. `callResult` and `resumeValue`
    /// ask it: a call site's callee writes the result in the segment that resumes past the z
    /// instruction, and a yield's resume value save stores the `.resuming` payload's value into its
    /// slot in that same segment, so in both cases the reads are the caller's own uses and no later
    /// write reaches the slot.
    ///
    /// The z instruction is a suspend point, so its live range starts at the continuation; the graph
    /// query knows that, and it also knows about the read a loop carries back, which the read's
    /// emission position alone cannot show. Only a read the users index recorded counts: the index
    /// holds the laid-down instructions and their operand edges, so a superseded Sema index and a
    /// reader the walk cannot enumerate have no edge and cannot move the value into the frame.
    fn zInstResultStaysInSegment(
        emission_order: *const EmissionOrder,
        graph: *SuspensionGraph,
        z_inst: Air.Inst.Index,
    ) bool {
        // Both callers hand in an instruction their own body-tree scans produced (`call_result_frame_requests`
        // and `yield_frame_requests`), and a successful recording covers every member of every body it
        // collects. A miss is therefore the collection and the recording disagreeing, not a shape: answering
        // `false` would put the value in a frame slot the correct answer may not need, and would leave the
        // inconsistency that produced it silently in place.
        if (!emission_order.pos_of.contains(z_inst)) {
            abortCompilation("a z instruction carrying a placement request is outside the emission order: inst={d}", .{
                @intFromEnum(z_inst),
            });
        }
        var users = emission_order.users.cursor(z_inst);
        while (users.next()) |user| {
            if (user == z_inst) continue;
            // A record the emitter lays no instruction down for performs no runtime read, even when
            // the operand walk still visits it (`dbg_arg_inline`), so it cannot move the value out of
            // the segment that delivers it. Asking the same set here that `SpillAnalysis.analyze` and
            // `serveReads` ask keeps the five placement sites agreeing on what a laid-down reader is:
            // a value held in the frame for a dropped record would take a slot no emitted instruction reads.
            if (TagSets.isDebugRecord(AirView.tagOf(emission_order.sema, user))) continue;
            // The result is delivered by the segment that resumes past the z instruction, and the reads
            // that share that segment never see a suspension between the two. A read a loop carries back
            // does, even though it is written down in this same segment: the z instruction's own earlier
            // execution is what wrote the slot the read finds.
            if (SuspensionGraph.liveAcrossSuspend(graph, &emission_order.pos_of, .z_value, z_inst, user)) return false;
        }
        return true;
    }

    /// The comparison core, split from the Sema accessor so a unit test can pin the rule on its own: the
    /// check is an exact comparison rather than a scan of the instruction words, because an unrelated
    /// instruction holding the same integer would otherwise cost the container its stack placement.
    fn brNamesValueContainer(
        br_data: @FieldType(Air.Inst.Data, "br"),
        block_inst: Air.Inst.Index,
    ) bool {
        if (br_data.block_inst == block_inst) return true;
        const operand_inst = br_data.operand.toIndexAllowNone() orelse return false;
        return operand_inst == block_inst;
    }

    /// Whether a value container's slot can live on the native stack instead of in the frame. The slot
    /// is written by the `br` that delivers into the container and read by the container's consumers.
    /// A read a suspension separates from a delivery reads storage that no longer exists, so every read
    /// has to share one segment with every delivery. The deliveries are not compared with each other:
    /// they sit in arms that exclude one another, only one of them executes, and a read only has to
    /// share a segment with the one that did.
    ///
    /// Anchoring the query on the deliveries is what makes its answer the right one. A delivery that runs
    /// again writes the slot again, so a path that comes back around through it delivers the value the
    /// read is after; a *read* that runs again establishes nothing, so anchoring on one would hide the
    /// crossing a loop creates. The container instruction is not an anchor either: it is the header
    /// standing before the body that breaks out of it, and it never writes the slot.
    fn valueContainerStaysInSegment(
        sema: *Sema,
        emission_order: *const EmissionOrder,
        graph: *SuspensionGraph,
        container_inst: Air.Inst.Index,
    ) Zcu.SemaError!bool {
        const gpa = sema.gpa;
        var deliveries: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer deliveries.deinit(gpa);
        var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer readers.deinit(gpa);
        // The operand index is the read side: every laid-down instruction whose operand walk names the
        // container. A lowered-try stand-in is counted like a member; a superseded Sema index has no edge.
        var users = emission_order.users.cursor(container_inst);
        while (users.next()) |user| {
            if (user == container_inst) continue;
            // Same filter, same reason as `zInstResultStaysInSegment`: a dropped record is no
            // laid-down reader the slot exists for.
            if (TagSets.isDebugRecord(AirView.tagOf(sema, user))) continue;
            try readers.append(gpa, user);
        }
        // The target index is the delivery side: writing the container's slot by branching to it is not
        // an operand read, so the users index cannot report it.
        if (emission_order.branches_of.get(container_inst)) |brs| {
            for (brs.items) |br| {
                // A branch that also carries the container's value is a read the index above already
                // holds; only the target-only shape is a delivery.
                const br_data = InstView.dataAs(sema, br, .br);
                if (br_data.operand.toIndexAllowNone()) |operand_inst| {
                    if (operand_inst == container_inst) continue;
                }
                alwaysAssert(
                    brNamesValueContainer(br_data, container_inst),
                    "value container target index entry does not name the value container",
                    .{},
                );
                try deliveries.append(gpa, br);
            }
        }
        for (deliveries.items) |delivery| {
            for (readers.items) |reader| {
                if (SuspensionGraph.liveAcrossSuspend(graph, &emission_order.pos_of, .value_container, delivery, reader)) return false;
            }
        }
        // A container no delivery writes has no segment this pass can anchor on, so its readers are compared
        // with each other: the segment a read executes in has to be the segment the value exists in,
        // whoever wrote it. Only that shape takes this arm. A container that does have deliveries has had
        // every delivery/read pair answered above, which is the whole question -- running this comparison
        // as well would re-anchor on `readers.items[0]`, an arbitrary read with no claim to represent the
        // segment the value lives in, and its answer would then overrule the one the deliveries gave.
        //
        // The arm is a guard rather than an observation: every container collected into
        // `PlanTables.value_containers` is a `block`, a `loop` or a `dbg_inline_block` with a value, and
        // such a value is produced only by the `br` that breaks out of the container, which is a
        // delivery. A collection rule that grew past those three tags would be the first shape to
        // reach it.
        if (deliveries.items.len == 0 and readers.items.len > 1) {
            for (readers.items[1..]) |reader| {
                if (!graph.isSameSegment(&emission_order.pos_of, readers.items[0], reader)) return false;
            }
        }
        return true;
    }
};

test "a br names a value container through its target or its operand, and nothing else does" {
    const container: Air.Inst.Index = @enumFromInt(7);
    const other: Air.Inst.Index = @enumFromInt(9);
    // The delivery: the branch targets the container, so it writes the container's slot.
    try std.testing.expect(Placement.brNamesValueContainer(
        .{ .block_inst = container, .operand = other.toRef() },
        container,
    ));
    // A branch carrying the container's value reads it.
    try std.testing.expect(Placement.brNamesValueContainer(
        .{ .block_inst = other, .operand = container.toRef() },
        container,
    ));
    // An unrelated branch must not count: counting it would promote the slot into the frame.
    try std.testing.expect(!Placement.brNamesValueContainer(
        .{ .block_inst = other, .operand = other.toRef() },
        container,
    ));
    // A comptime operand carries no index to compare.
    try std.testing.expect(!Placement.brNamesValueContainer(
        .{ .block_inst = other, .operand = .none },
        container,
    ));
}
