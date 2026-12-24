//! Storage placement and frame layout in the lowering pass.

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
const CallSites = @import("./CallSites.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const PointerFlow = @import("./PointerFlow.zig");
const Operands = @import("./Operands.zig");
const ParamFact = @import("./ParamFact.zig");
const Plan = @import("./Plan.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const TypeFacts = @import("./TypeFacts.zig");
const ValueRequests = @import("./ValueRequests.zig");
const FrameSlotSource = FrameLayout.FrameSlotSource;
const ReadOnlyWalker = Operands.ReadOnlyWalker;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;
const log = FailureChannel.log;

/// The frame the emitter addresses, in the group order it depends on (pc, params, locals, child),
/// plus the values that never need a frame slot at all: a call result whose reads all stay in the
/// segment that produces it becomes an entry-zone alloca (all call-result `.stack` sites share one),
/// and a yield resume value reads the driver's payload. A block parameter lives in its `z_label(T)`
/// definition directly; only a crossing read gives it a frame slot through the spill record. The
/// frame's reason to exist -- surviving a suspension -- does not apply to them. Deciding that and
/// laying the frame out happen together, since the decision is what asks for the slots.
///
/// The order `Builder.build` runs the decisions in is a dependency chain, not a sequence a caller
/// may pick from. Every step `build` calls appears here in the same order; the ones with a
/// precondition state what would go wrong if they ran earlier:
///
/// 1. `decideRetLocation`: analyze the function's `.ret_ptr` root through the shared
///    `PointerFlow` closure and record `.none`/`.direct`/`.frame`; must run before `placeRetSlot`
///    and `collectCallTails`.
/// 2. `collectCallResults`: choose each runtime-bit call result's delivery policy (caller-result
///    delegation or a caller-side slot request) from the emission order's users index; writes
///    policy tables only and must run before `collectCallTails` and `placeCallResults`.
/// 3. `collectCallTails`: the cancel-guard elision reads the finalized result policy (the
///    caller-result delegation table and the zero-width set), the caller ret-location decision,
///    and the body-tree continuation; it writes policy tables and appends no slot or AIR material.
/// 4. `placeZCallStackParams`: the shared entry-zone `StackParams` storage when any zcall site
///    has a non-empty stack tuple. The `params` argument itself is a block parameter of the
///    per-site merge label, so no pointer slot is allocated. It appends entry-zone AIR and no
///    frame slot, so it runs before the fixed prefix and leaves every frame-slot append
///    contiguous through `finishFrameType`.
/// 5. `appendPcSlot`: the program-counter slot as the frame's first field, named by the
///    dispatch-width type `LabelTables.pc_ty`. Every later frame slot depends on this prefix, so
///    no other slot may be appended before it.
/// 6. `appendFrameParamSlots`: one `frame.params` slot per `frame`-passed parameter in
///    declaration order; must follow `appendPcSlot` and precede any locals or child slot. `stack`
///    and `none` parameters own no `frame.params` slot.
/// 7. `promoteAllocs`: the alloc promotion loop, which fills `alloc_frame`.
/// 8. `placeCallResults`: the call-result stack/frame placement. A non-delegated site takes a frame
///    slot when a read crosses a suspension, and every other site joins the shared entry-zone stack
///    slot. A site with no laid-down reader still joins the stack slot so the callee always receives
///    a valid result pointer.
/// 9. `placeResumeValues`: each yield resume value reads either the driver's payload (`resume_value_direct`)
///    or a frame slot the resume value save fills (`resume_value_frame`). It has no ordering constraint on
///    the steps above, and the prologue reads both tables, so it runs before `build` returns.
/// 10. `placeSpilledValues`: one locals slot per spilled definition (block parameter or register
///     value), numbered in the analysis' order. The slot numbers are what a rebuild preserves, so
///     the iteration order is part of the rebuild proof (`FrameSignature`).
/// 11. `placeRetSlot`: the zfn's own `ret_ptr` result slot when the ret-location decision is
///     `.frame`; this is a `frame.locals` slot with source `ret_slot`. It follows the spilled
///     values so locals slots are appended in `FrameSlotSource` order (`alloc`, `call_result`,
///     `resume_value`, `block_param`/`register_value`, `ret_slot`).
/// 12. `appendChildSlot`: the single shared child-frame slot, sized by the call-site summary.
/// 13. `finishFrameType`: build the frame tuple over the final slot list and record `frame_ty`,
///     the type published to call sites and the one `FrameSignature` proves a rebuild still
///     asks for.
///
/// `spawn_stack_allocs` is filled by `Session.expandSpawn` after `init`, when spawn sites add
/// their per-site `StackParams` allocas; the flat emitter lays those allocas at their body
/// positions. LLVM's `buildAllocaInner` lifts every AIR `alloc` to the function entry block, so a
/// spawn inside a loop still owns one static stack slot, not one per iteration.
const Storage = @This();

// --- Frame shape ---
/// The frame layout being sized: slot order, group starts, and slot sources.
frame_layout: FrameLayout = .{},
/// The tuple type built over the final slot list; published to call sites and proved by FrameSignature.
frame_ty: Type = undefined,
// --- Local stack placement ---
/// Source `.alloc` locals that keep their native-stack storage; the complement of
/// `alloc_frame` inside `ValueRequests.alloc_insts`.
alloc_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Stack locals whose segment question starts at the initializing store that establishes their
/// live range instead of at the allocation itself. Only entries whose anchor differs from the
/// allocation are recorded; every other local keeps the allocation as its anchor.
alloc_anchor: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Frame slot a promoted `.alloc` was given. An instruction absent from both this map and
/// `alloc_stack` was never a promotion subject; see `ValueRequests.alloc_insts` for the boundary.
alloc_frame: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
// --- Call-result stack placement ---
/// Site -> pointer of the site's own result type into the shared entry-zone alloca. Every
/// `.stack` call-result site shares `call_result_stack_alloc`; this map keeps the type-correct
/// pointer each site hands to its callee and each reader loads through.
call_result_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// The one shared entry-zone alloca for all `.stack` call-result sites; null when no site took
/// the stack placement. The audit reports both the per-site delivered bytes and this physical slot
/// so union reuse stays visible.
call_result_stack_alloc: ?Air.Inst.Index = null,
/// Padded byte size of the shared stack call-result alloca; zero when absent.
call_result_stack_bytes: u64 = 0,
/// Strictest alignment among the `.stack` call-result result types; `.none` when absent.
call_result_stack_align: InternPool.Alignment = .none,
/// Frame slot a call result lands in when a read crosses a suspension; the callee writes it and
/// every reader reads it back through the shared load engine.
call_result_frame: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
// --- Stack-parameter storage ---
/// The per-drive zcall argument-passing slots; see `ZCallStackParams`.
zcall_stack_params: ?ZCallStackParams = null,
/// `.alloc` instructions a spawn expansion added for its per-site `StackParams` tuple. They are
/// per-drive stack storage the flat emitter lays at their body positions, distinct from source
/// allocs in `alloc_stack` whose placement is partitioned by `promoteAllocs`. LLVM emits every AIR
/// `alloc` in the function entry block, so a spawn site inside a loop keeps one static slot.
spawn_stack_allocs: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
// --- Resume-value placement ---
/// Yield resume values read straight out of the `.resuming` payload. The driver writes the argument
/// before dispatching, and every read of such a value happens in the segment that resumes past
/// the yield, so the payload is the slot: no frame space, no alloca, and no resume value save.
resume_value_direct: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Frame slot a yield's resume value lands in. Only a read that crosses a further suspension
/// needs one: the next resume overwrites the payload the driver wrote, so the resume value save
/// is what outlives it.
resume_value_frame: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
// --- Return result location ---
/// Decision for this zfn's `.ret_ptr`/`.ret_load` mechanism, final after `decideRetLocation` and
/// not rewritten after layout. `.direct` carries the resolved return value type, `.frame` carries
/// that type and reserves its slot in `ret_slot` (whose prologue-built pointer lives in
/// `FlatBody.ret_slot_ptr`), and `.none` carries nothing.
ret_location: RetLocation = .none,
/// Locals-group slot for the `.ret_ptr`/`.ret_load` mechanism when `ret_location` is `.frame`;
/// null when all `ret_ptr` uses redirect straight to the hidden result location (or the result has
/// no runtime bits).
ret_slot: ?u32 = null,

/// The function's own `.ret_ptr`/`.ret_load` ret-location decision:
///   * `.none` means the body has no runtime-bit composite `ret_ptr` placeholder to place;
///   * `.direct: Type` redirects every `ret_ptr` use to the caller-supplied hidden result location,
///     carrying the resolved return value type used for byte accounting;
///   * `.frame: Type` reserves one `frame.locals` slot of the payload's type through `ret_slot`
///     and copies it to the hidden location at terminal `.ret_load`; `rewriteStorage` builds the
///     slot pointer into `FlatBody.ret_slot_ptr` and the emitter loads through it in `emitRet`.
pub const RetLocation = union(enum) {
    none,
    direct: Type,
    frame: Type,

    /// The return value type carried by `.direct` and `.frame`; null for `.none`.
    pub fn valueType(self: RetLocation) ?Type {
        return switch (self) {
            .none => null,
            .direct => |ty| ty,
            .frame => |ty| ty,
        };
    }

    /// Compare two decisions by tag and value type.
    pub fn sameDecision(self: RetLocation, other: RetLocation) bool {
        return switch (self) {
            .none => switch (other) {
                .none => true,
                .direct, .frame => false,
            },
            .direct => |ty| switch (other) {
                .direct => |other_ty| ty.toIntern() == other_ty.toIntern(),
                .none, .frame => false,
            },
            .frame => |ty| switch (other) {
                .frame => |other_ty| ty.toIntern() == other_ty.toIntern(),
                .none, .direct => false,
            },
        };
    }
};

/// The per-drive zcall argument-passing storage, present only when at least one `zcall` site has
/// a non-empty `stack` tuple: one shared `StackParams` storage alloca sized/aligned to the widest
/// and strictest site tuple. It lives in the entry zone and is reissued by every drive. The
/// `?*const anyopaque` argument the call receives is the block parameter of the site's merge
/// `z_label(T)`, so no pointer slot is allocated.
pub const ZCallStackParams = struct {
    storage_alloc: Air.Inst.Index,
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
    pub fn init(pt: Zcu.PerThread, call_sites: *const CallSites) ChildSlot {
        const zcu = pt.zcu;
        var child: ChildSlot = .{};
        var site_it = call_sites.siteValues();
        while (site_it.next()) |site| {
            child.ty = widerChildFrameType(child.ty, site.frame_ty, zcu);
            child.alignment = child.alignment.max(site.frame_ty.abiAlignment(zcu));
        }
        return child;
    }
};

/// The inputs of `Storage.init`, named so the parameter list, the child summary and the two
/// output sinks cannot be passed in the wrong order. `pt` and `sema` stay positional: they are the
/// context every function in the file takes, not this storage placement's data.
const StorageInput = struct {
    plan: *Plan,
    call_sites: *CallSites,
    value_requests: *const ValueRequests,
    /// The body's parameter facts.
    param_fact: *const ParamFact,
    /// The resolved user return type the ret-location decision analyzes.
    result_ty: Type,
    child: ChildSlot,
    /// The instruction writer and the body list the entry-zone allocas are appended to.
    writer: *AirWriter,
    emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
};

/// The transient builder view the private storage placement phases share during one `Storage.init`
/// call. It exists so `init` stays a short phase script whose call order is the contract, while
/// each helper states the precondition it consumes; the frozen `Storage` is the product, owned by
/// the builder until `init` returns it by value, and this builder never escapes `init`. Every input
/// and output sink lives on the builder, so each phase method is argument-free and the call list
/// in `init` is the whole contract. Phase method definitions follow the same order as `build`
/// calls them, so the file reads top-to-bottom as the dependency chain. The list inputs are slices
/// here: `init` reads them but never owns or grows them.
const Builder = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    plan: *Plan,
    call_sites: *CallSites,
    value_requests: *const ValueRequests,
    param_fact: *const ParamFact,
    result_ty: Type,
    child: ChildSlot,
    writer: *AirWriter,
    emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
    storage: Storage = .{},

    /// Run the placement phases in dependency order. `Storage.init` constructs this builder,
    /// invokes this entry point, and reads `storage`; the phase order and preconditions live here
    /// and in the file header rather than in the caller.
    fn build(self: *Builder) Zcu.SemaError!void {
        try self.decideRetLocation();
        try self.collectCallResults();
        try self.collectCallTails();
        try self.placeZCallStackParams();
        try self.appendPcSlot();
        try self.appendFrameParamSlots();
        try self.promoteAllocs();
        try self.placeCallResults();
        try self.placeResumeValues();
        try self.placeSpilledValues();
        try self.placeRetSlot();
        try self.appendChildSlot();
        try self.finishFrameType();
    }

    /// Release every resource the builder holds after a refused phase. `storage` is the only
    /// heap-bearing field today; a field added later with owned storage registers its release here.
    fn deinit(self: *Builder) void {
        self.storage.deinit(self.sema.gpa);
    }

    /// Record the function's return-location decision: analyze the merged `.ret_ptr` root through
    /// `Storage.decideRetLocation` and store `.none`, `.direct`, or `.frame`. The analysis runs
    /// before `placeRetSlot` and before `rewriteStorage` mutates `ret_ptr` uses, over the raw Sema
    /// AIR: every access, observation, derivation, or pointer escape that can reach a suspension
    /// requires the callee's own frame result slot and terminal `.ret_load` copy. A body with no
    /// runtime-bit `ret_ptr` is `.none`; a runtime-bit body whose uses stay in the terminal segment
    /// with no escape is `.direct`.
    fn decideRetLocation(self: *Builder) Zcu.SemaError!void {
        self.storage.ret_location = try Storage.decideRetLocation(
            self.plan,
            self.value_requests.retPtrInsts(),
            self.result_ty,
        );
    }

    /// Choose each runtime-bit call result's delivery policy before layout consumes it: delegation
    /// to the caller's hidden result location or a caller-side slot request. It reads the emission
    /// order's users index and the resolved result type, writes policy tables only, and must run
    /// before `collectCallTails` and `placeCallResults`.
    fn collectCallResults(self: *Builder) Zcu.SemaError!void {
        try self.call_sites.collectCallResults(self.plan, self.result_ty);
    }

    /// Decide the cancel-guard elision once the call-result policy is final. The delegation table
    /// and zero-width set were filled by `collectCallResults`; the remaining question is the body-tree
    /// continuation, so it needs only the caller ret-location decision and runs before any slot
    /// placement.
    fn collectCallTails(self: *Builder) Zcu.SemaError!void {
        try self.call_sites.collectCallTails(self.sema, &self.plan.body_tree, self.storage.ret_location == .none);
    }

    /// Reserve the shared `StackParams` storage when any `zcall` site has a non-empty stack tuple.
    /// The storage's size and alignment are independent maxima over the site tuples: the largest
    /// tuple need not carry the strictest alignment. The alloca is entry-zone material and is
    /// reissued on every drive. The per-site `params` argument is the merge label's block parameter,
    /// not a memory slot.
    fn placeZCallStackParams(self: *Builder) Zcu.SemaError!void {
        const pt = self.pt;
        const gpa = self.sema.gpa;
        var max_size: u64 = 0;
        var max_align: InternPool.Alignment = .none;
        var found = false;
        var site_it = self.call_sites.siteValues();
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
        self.storage.zcall_stack_params = .{
            .storage_alloc = storage_alloc,
        };
    }

    /// Append the program-counter slot as the frame's first field. `LabelTables.pc_ty` is a `Type`;
    /// Storage's append family takes interned types, because a frame slot is storage and never a
    /// query. Every later frame slot depends on this prefix.
    fn appendPcSlot(self: *Builder) Zcu.SemaError!void {
        try self.storage.frame_layout.appendPcSlot(self.sema.gpa, self.plan.label_tables.pc_ty.toIntern());
    }

    /// Append one `frame.params` slot per `frame`-passed parameter in declaration order. Must run
    /// after `appendPcSlot` and before any locals or child slot; `stack` parameters travel in the
    /// per-drive tuple and `none` parameters have no path, so neither takes a slot.
    fn appendFrameParamSlots(self: *Builder) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const entries = self.param_fact.entries;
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
                try self.storage.frame_layout.appendParamSlot(gpa, AirView.typeOfIndex(self.sema, entry.arg_inst).toIntern());
                frame_slot += 1;
            },
        };
    }

    /// Promote each `alloc` whose accesses stay in one segment and reserve a frame slot for the rest.
    /// The `.alloc` root runs through the shared `PointerFlow` closure; this phase owns the alloc
    /// decision and all of its logging (`alloc-state-join`, `alloc-escape`, `alloc-promotion`) beside
    /// the frame-slot reservation they describe.
    fn promoteAllocs(self: *Builder) Zcu.SemaError!void {
        const zcu = self.pt.zcu;
        const gpa = self.sema.gpa;
        const frame_layout = &self.storage.frame_layout;
        // On-demand promotion: a local whose accesses stay in the segment that establishes it needs
        // no frame space, because no suspension outlives the access. The decision leans conservative
        // -- anything the visitor cannot see or classify puts the local back in the frame -- and the
        // count below is the measurement that judges it. The decision and its slot are recorded in the
        // same pass because the pointer flow reads the emission order and the graph, never the tables
        // this loop writes: no local's decision depends on an earlier local's slot.
        var spawn_first_calls = try self.plan.emission_order.collectSpawnFirstCalls();
        defer spawn_first_calls.deinit(gpa);
        var walker: ReadOnlyWalker = .{ .sema = self.sema };
        for (self.value_requests.allocInsts()) |inst| {
            const roots = [_]Air.Inst.Index{inst};
            var result = try PointerFlow.analyze(.{
                .sema = self.sema,
                .body_tree = &self.plan.body_tree,
                .block_params = &self.plan.block_params,
                .emission_order = &self.plan.emission_order,
                .graph = &self.plan.graph,
                .spawn_first_calls = &spawn_first_calls,
                .walker = &walker,
                .root_kind = .alloc,
                .roots = &roots,
            });
            defer result.deinit(gpa);
            for (result.events.items) |event| switch (event) {
                .state_join => |join| log.debug("alloc-state-join: func={d} inst={d} existing={s} incoming={s}", .{
                    @intFromEnum(self.plan.func_index), @intFromEnum(join.inst), @tagName(join.existing), @tagName(join.incoming),
                }),
                .escape => |escape| log.debug("alloc-escape: func={d} inst={d} use_inst={d} tag={s} state={s}", .{
                    @intFromEnum(self.plan.func_index),
                    @intFromEnum(escape.inst),
                    @intFromEnum(escape.use_inst),
                    @tagName(escape.tag),
                    @tagName(escape.state),
                }),
            };
            switch (result.placement) {
                .stack => {
                    if (result.anchor != inst) try self.storage.alloc_anchor.ensureUnusedCapacity(gpa, 1);
                    try self.storage.alloc_stack.ensureUnusedCapacity(gpa, 1);
                    if (result.anchor != inst) self.storage.alloc_anchor.putAssumeCapacityNoClobber(inst, result.anchor);
                    self.storage.alloc_stack.putAssumeCapacityNoClobber(inst, {});
                },
                .frame => |reason| {
                    log.debug("alloc-promotion: func={d} inst={d} reason={s}", .{
                        @intFromEnum(self.plan.func_index), @intFromEnum(inst), @tagName(reason),
                    });
                    var fired_it = result.fired_reasons.iterator();
                    while (fired_it.next()) |also_reason| {
                        if (also_reason == reason) continue;
                        log.debug("alloc-promotion: func={d} inst={d} also_reason={s}", .{
                            @intFromEnum(self.plan.func_index), @intFromEnum(inst), @tagName(also_reason),
                        });
                    }
                    const alloc_ty = InstView.dataAs(self.sema, inst, .ty);
                    const alloc_value_ty = alloc_ty.childType(zcu);
                    try self.storage.alloc_frame.ensureUnusedCapacity(gpa, 1);
                    // A zero-width local keeps its slot even though no value is ever written through it: the
                    // address is what the code asked for (`@intFromPtr(&x)` must stay stable across a
                    // suspend), and a field of a zero-width type has an offset without occupying bytes.
                    const slot = try frame_layout.appendLocalSlot(gpa, alloc_value_ty.toIntern(), .alloc);
                    // `var x: T align(N)` records N on the allocation's pointer type, and a stack slot
                    // would honor it. The frame is that storage now, so the declaration travels with the
                    // slot.
                    frame_layout.requireSlotAlign(slot, alloc_ty.ptrAlignment(zcu), alloc_value_ty.abiAlignment(zcu));
                    self.storage.alloc_frame.putAssumeCapacityNoClobber(inst, slot);
                },
            }
        }
    }

    /// Place call results in an entry-zone stack slot or the frame; caller-result delegation sites
    /// are not in the request list and own no storage here.
    fn placeCallResults(self: *Builder) Zcu.SemaError!void {
        const pt = self.pt;
        const gpa = self.sema.gpa;
        const frame_layout = &self.storage.frame_layout;
        var stack_sites: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer stack_sites.deinit(gpa);
        var max_size: u64 = 0;
        var max_align: InternPool.Alignment = .none;
        for (self.call_sites.callResultRequests()) |z_inst| {
            const site: CallSite = requirePresent(self.call_sites.siteOf(z_inst), "call-result request without a call-site record: inst={d}", .{@intFromEnum(z_inst)});
            switch (Placement.callResult(self.plan, z_inst)) {
                .direct => abortCompilation("a call result reported a direct placement", .{}),
                .stack => {
                    try stack_sites.append(gpa, z_inst);
                    const size = try site.callee_result_ty.abiSizeSema(pt);
                    max_size = @max(max_size, size);
                    max_align = max_align.max(site.callee_result_ty.abiAlignment(pt.zcu));
                },
                .frame => |source| {
                    try self.storage.call_result_frame.ensureUnusedCapacity(gpa, 1);
                    const slot = try frame_layout.appendLocalSlot(gpa, site.callee_result_ty.toIntern(), source);
                    self.storage.call_result_frame.putAssumeCapacityNoClobber(z_inst, slot);
                },
            }
        }
        if (stack_sites.items.len == 0) return;
        try self.storage.call_result_stack.ensureUnusedCapacity(gpa, @intCast(stack_sites.items.len));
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
        self.storage.call_result_stack_alloc = storage_alloc;
        self.storage.call_result_stack_bytes = max_size;
        self.storage.call_result_stack_align = storage_align;
        for (stack_sites.items) |z_inst| {
            const site: CallSite = requirePresent(self.call_sites.siteOf(z_inst), "call-result stack site without a call-site record: inst={d}", .{@intFromEnum(z_inst)});
            const ptr_ty_ref = try TypeFacts.naturalPtrRef(pt, site.callee_result_ty);
            const site_ptr = try self.writer.appendBitcast(ptr_ty_ref, storage_alloc.toRef());
            try self.emitted_body.append(gpa, site_ptr);
            self.storage.call_result_stack.putAssumeCapacityNoClobber(z_inst, site_ptr);
        }
    }

    /// Read a resume value straight from the `.resuming` payload when no further suspension stands
    /// between the driver's write and the read; reserve a save slot otherwise.
    fn placeResumeValues(self: *Builder) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const frame_layout = &self.storage.frame_layout;
        // A yield's resume value takes the same placements the call results and the spill slots
        // take. The driver writes the argument into the task's `.resuming` payload before
        // dispatching, so a read before the next suspension reads it in place and needs no slot at
        // all: there the payload is the slot. A read that crosses a further suspension reads a slot
        // in the frame that the resume value save fills, because only a save outlives the payload.
        for (self.value_requests.resumeValueRequests()) |inst| {
            const yield_ty = AirView.typeOfIndex(self.sema, inst);
            switch (Placement.resumeValue(self.plan, inst)) {
                .direct => try self.storage.resume_value_direct.put(gpa, inst, {}),
                .frame => |source| {
                    try self.storage.resume_value_frame.ensureUnusedCapacity(gpa, 1);
                    const slot = try frame_layout.appendLocalSlot(gpa, yield_ty.toIntern(), source);
                    self.storage.resume_value_frame.putAssumeCapacityNoClobber(inst, slot);
                },
                .stack => abortCompilation("a resume value reported a stack placement", .{}),
            }
        }
    }

    /// Reserve a frame slot for every spilled value the analysis named, carrying its recorded type.
    fn placeSpilledValues(self: *Builder) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const frame_layout = &self.storage.frame_layout;
        // The spill record's slots join the same group: a spilled register value is frame-resident
        // storage the same way a promoted local is, and nothing downstream can tell the two apart
        // once the frame is a tuple. The record still decides which values need one -- that analysis is
        // the whole reason the slot exists -- so this loop only records the answer.
        //
        // Every definition in the record has runtime bits and a type the frame can hold: `SpillAnalysis.analyze`
        // admits one only after proving both, so this loop reserves a slot for each and `emitSpills`
        // can read the slot back. A miss is the analysis and this reservation disagreeing.
        for (self.plan.spill_record.defs.items) |def| {
            const def_ty: Type = requirePresent(self.plan.spill_record.ty_of.get(def), "a spilled definition without a type: inst={d}", .{@intFromEnum(def)});
            const source: FrameSlotSource = if (AirView.tagOf(self.sema, def) == .z_label) .block_param else .register_value;
            try self.plan.spill_record.slot_of.ensureUnusedCapacity(gpa, 1);
            const slot = try frame_layout.appendLocalSlot(gpa, def_ty.toIntern(), source);
            self.plan.spill_record.slot_of.putAssumeCapacityNoClobber(def, slot);
        }
    }

    /// Reserve the frame slot for the `.ret_ptr`/`.ret_load` mechanism when the ret-location
    /// decision is `.frame`. The slot type is the resolved user result type; the prologue redirects
    /// `ret_ptr` uses at its field pointer and the emitter copies it at terminal `ret_load`. It is
    /// the last locals source so locals slots follow `FrameSlotSource` order.
    fn placeRetSlot(self: *Builder) Zcu.SemaError!void {
        const ret_ty = switch (self.storage.ret_location) {
            .frame => |ty| ty,
            .none, .direct => return,
        };
        const slot = try self.storage.frame_layout.appendLocalSlot(
            self.sema.gpa,
            ret_ty.toIntern(),
            .ret_slot,
        );
        self.storage.ret_slot = slot;
    }

    /// Reserve the single shared child-frame slot, sized by the call-site summary.
    fn appendChildSlot(self: *Builder) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const zcu = self.pt.zcu;
        const child = self.child;
        if (child.ty) |child_slot_ty| {
            const slot = try self.storage.frame_layout.appendChildSlot(gpa, child_slot_ty.toIntern());
            self.storage.frame_layout.requireSlotAlign(slot, child.alignment, child_slot_ty.abiAlignment(zcu));
        }
    }

    /// Build the frame tuple over the final slot list and record it as `frame_ty`, the type
    /// published to call sites and the one `FrameSignature` proves a rebuild still asks for.
    fn finishFrameType(self: *Builder) Zcu.SemaError!void {
        self.storage.frame_ty = try self.storage.frame_layout.tupleType(self.sema.gpa, self.pt);
    }

    /// Where a value path puts a value it has to place. The two value paths return it -- call result
    /// and resume value -- so "two maps, who contains whom" becomes one expression at the call site.
    /// An `alloc` instruction answers the same question through `PointerFlow.Placement`: that one also
    /// carries the reason a promotion happened, and is never `direct`, because an `alloc` has storage by
    /// definition.
    ///
    /// The three arms are the destination buckets of the placement audit's counts, each concrete
    /// answer carrying what its own question needs: a call-result or resume-value placement carries its
    /// frame-slot source. The concrete types stay distinct because the questions do: an `alloc` asks
    /// "where does this storage live", and its answer decides how every use of the address is
    /// rewritten; a value asks "which storage covers this live range", and its answer decides where
    /// one definition is read from. Each is private to its own owner and carries the bare name
    /// `Placement` there, so the namespace, not a prefix, says which question was answered.
    ///
    /// `direct` is the answer that says the value needs no storage of the pass's: the consumer reads
    /// what the producer already wrote. It is used only by resume values here; call-result delegation
    /// is decided in `CallSites` and those sites never enter the slot placement. The constructors
    /// below answer one path's question and write no table: they read the tables their question needs
    /// and return the answer, which `Builder` records where that path's tables live, because a
    /// call result and a resume value each keep their own stack alloca, their own frame slot map and
    /// their own direct marker. Their segment queries stay private here because the same
    /// "reads stay in one segment" answer means a different placement on each path: an entry-zone slot
    /// for a call result and the resume payload for a yield. Keeping the query path-agnostic is what
    /// lets call result and resume value share it.
    ///
    /// `block_param` and `register_value` get no constructor on purpose. A spilled definition (block
    /// parameter or register value) is the `SpillRecord`'s answer rather than a question asked here;
    /// giving either an empty constructor would say "this path decides" where it does not.
    const Placement = union(enum) {
        direct: ?Air.Inst.Index,
        stack,
        frame: FrameSlotSource,

        /// A non-delegated call result takes an entry-zone stack slot when every read stays in the
        /// segment that produces the result; a read crossing a suspension takes the frame slot.
        /// Caller-result delegation is already excluded from the request list, so this constructor
        /// never answers `.direct`. The callee's own ret-location contract guarantees its hidden
        /// result pointer is written only at the terminal return.
        fn callResult(
            plan: *Plan,
            z_inst: Air.Inst.Index,
        ) Placement {
            if (zInstResultStaysInSegment(&plan.emission_order, &plan.graph, z_inst)) {
                return .stack;
            }
            return .{ .frame = .call_result };
        }

        /// A resume value is written into the task's `.resuming` payload by the driver before it
        /// dispatches, so a read in that segment reads the payload in place and needs no storage of the
        /// pass's. Only a read that crosses a further suspension needs the slot the resume value save
        /// fills, because the next resume overwrites the payload.
        fn resumeValue(plan: *Plan, inst: Air.Inst.Index) Placement {
            if (zInstResultStaysInSegment(&plan.emission_order, &plan.graph, inst)) return .{ .direct = null };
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
            // Both callers hand in an instruction their own body-tree scans produced (`call_result_requests`
            // and `resume_value_requests`), and a successful recording covers every member of every body it
            // collects. A miss is therefore the collection and the recording disagreeing, not a shape: answering
            // `false` would put the value in a frame slot the correct answer may not need, and would leave the
            // inconsistency that produced it silently in place.
            if (!emission_order.hasNode(z_inst)) {
                abortCompilation("a z instruction carrying a placement request is outside the emission order: inst={d}", .{
                    @intFromEnum(z_inst),
                });
            }
            var users = emission_order.usersOf(z_inst);
            while (users.next()) |user| {
                if (user == z_inst) continue;
                // A record the emitter lays no instruction down for performs no runtime read, even when
                // the operand walk still visits it (`dbg_arg_inline`), so it cannot move the value out of
                // the segment that delivers it. Asking the same set here that `SpillAnalysis.analyze` and
                // `serveReads` ask keeps the placement sites agreeing on what a laid-down reader is: a
                // value held in the frame for a dropped record would take a slot no emitted instruction reads.
                if (TagSets.isDebugRecord(AirView.tagOf(emission_order.sema, user))) continue;
                // The result is delivered by the segment that resumes past the z instruction, and the reads
                // that share that segment never see a suspension between the two. A read a loop carries back
                // does, even though it is written down in this same segment: the z instruction's own earlier
                // execution is what wrote the slot the read finds.
                if (graph.liveAcrossSuspend(&emission_order.pos_of, .z_value, z_inst, user)) return false;
            }
            return true;
        }
    };
};

/// Construct the transient `Builder` for one function, run its placement phases, and return the
/// finished `Storage`. `Builder.build` is the phase script and its call order is the contract; the
/// phase checks that can fail silently live in the owning analysis (`CallSites`) rather than in
/// a comment here.
pub fn init(
    pt: Zcu.PerThread,
    sema: *Sema,
    input: StorageInput,
) Zcu.SemaError!Storage {
    var builder: Builder = .{
        .pt = pt,
        .sema = sema,
        .plan = input.plan,
        .call_sites = input.call_sites,
        .value_requests = input.value_requests,
        .param_fact = input.param_fact,
        .result_ty = input.result_ty,
        .child = input.child,
        .writer = input.writer,
        .emitted_body = input.emitted_body,
    };
    errdefer builder.deinit();
    try builder.build();
    return builder.storage;
}

/// Pure recomputation entry shared with `FrameSignature`: rerun the same `.ret_ptr` flow over a
/// rebuilt emission order and return the `ret_ptr`/`ret_load` ret-location it asks for. `null`
/// means the body carries no runtime-bit `ret_ptr` subject.
pub fn decideRetLocation(
    plan: *Plan,
    ret_ptr_insts: []const Air.Inst.Index,
    result_ty: ?Type,
) Zcu.SemaError!RetLocation {
    const pt = plan.pt;
    const sema = plan.sema;
    const ty = result_ty orelse return .none;
    if (!ty.hasRuntimeBits(pt.zcu) or ret_ptr_insts.len == 0) return .none;
    const gpa = sema.gpa;
    var spawn_first_calls = try plan.emission_order.collectSpawnFirstCalls();
    defer spawn_first_calls.deinit(gpa);
    var walker: Operands.ReadOnlyWalker = .{ .sema = sema };
    var result = try PointerFlow.analyze(.{
        .sema = sema,
        .body_tree = &plan.body_tree,
        .block_params = &plan.block_params,
        .emission_order = &plan.emission_order,
        .graph = &plan.graph,
        .spawn_first_calls = &spawn_first_calls,
        .walker = &walker,
        .root_kind = .ret_ptr,
        .roots = ret_ptr_insts,
    });
    defer result.deinit(gpa);
    return switch (result.placement) {
        .stack => .{ .direct = ty },
        .frame => .{ .frame = ty },
    };
}

pub fn deinit(self: *Storage, gpa: std.mem.Allocator) void {
    self.frame_layout.deinit(gpa);
    self.alloc_stack.deinit(gpa);
    self.alloc_anchor.deinit(gpa);
    self.alloc_frame.deinit(gpa);
    self.call_result_stack.deinit(gpa);
    self.call_result_frame.deinit(gpa);
    self.spawn_stack_allocs.deinit(gpa);
    self.resume_value_direct.deinit(gpa);
    self.resume_value_frame.deinit(gpa);
}

/// The instruction a stack local's segment question is compared against: the initializing store
/// that establishes its live range when the placement admitted that anchor, otherwise the
/// allocation itself. Consumers that replay or audit the placement ask this instead of assuming the
/// allocation is the anchor.
pub fn allocAnchor(self: *const Storage, alloc: Air.Inst.Index) Air.Inst.Index {
    return self.alloc_anchor.get(alloc) orelse alloc;
}

/// Whether a source `.alloc` keeps stack storage rather than a frame slot.
pub fn isAllocOnStack(self: *const Storage, inst: Air.Inst.Index) bool {
    return self.alloc_stack.contains(inst);
}

/// Number of source allocs that keep stack storage.
pub fn allocStackCount(self: *const Storage) usize {
    return self.alloc_stack.count();
}

/// Frame slot a promoted source `.alloc` was given, if it was promoted.
pub fn allocFrameSlot(self: *const Storage, inst: Air.Inst.Index) ?u32 {
    return self.alloc_frame.get(inst);
}

/// Whether a call-result site's result went to the shared entry-zone stack slot.
pub fn isCallResultOnStack(self: *const Storage, z_inst: Air.Inst.Index) bool {
    return self.call_result_stack.contains(z_inst);
}

/// Pointer of one site's typed result into the shared entry-zone stack slot.
pub fn callResultStackPtr(self: *const Storage, z_inst: Air.Inst.Index) ?Air.Inst.Index {
    return self.call_result_stack.get(z_inst);
}

/// Frame slot a call result landed in when a reader crosses a suspension.
pub fn callResultFrameSlot(self: *const Storage, z_inst: Air.Inst.Index) ?u32 {
    return self.call_result_frame.get(z_inst);
}

/// Whether a yield resume value reads the driver's payload directly.
pub fn isResumeValueDirect(self: *const Storage, inst: Air.Inst.Index) bool {
    return self.resume_value_direct.contains(inst);
}

/// Frame slot a yield resume value landed in when a later suspension needs it saved.
pub fn resumeValueFrameSlot(self: *const Storage, inst: Air.Inst.Index) ?u32 {
    return self.resume_value_frame.get(inst);
}

/// Whether a yield resume value has either placement (direct payload read or frame slot).
pub fn hasResumeValuePlacement(self: *const Storage, inst: Air.Inst.Index) bool {
    return self.resume_value_direct.contains(inst) or self.resume_value_frame.contains(inst);
}

/// Whether a spawn-added per-site `StackParams` alloc is registered.
pub fn isSpawnStackAlloc(self: *const Storage, inst: Air.Inst.Index) bool {
    return self.spawn_stack_allocs.contains(inst);
}

/// Register a spawn-added per-site `StackParams` alloc.
pub fn addSpawnStackAlloc(self: *Storage, gpa: std.mem.Allocator, inst: Air.Inst.Index) std.mem.Allocator.Error!void {
    try self.spawn_stack_allocs.put(gpa, inst, {});
}

/// Whether a value stays outside the frame (stack alloca, shared call-result slot, or direct
/// payload) and therefore needs no frame slot.
pub fn isOutsideFrame(self: *const Storage, inst: Air.Inst.Index) bool {
    return self.alloc_stack.contains(inst) or
        self.call_result_stack.contains(inst) or
        self.spawn_stack_allocs.contains(inst) or
        self.resume_value_direct.contains(inst);
}

/// Assert the frame layout's slot groups are internally consistent.
pub fn assertLayout(self: *const Storage) void {
    self.frame_layout.assertLayout();
}

/// Where the AIR `.alloc` definition is laid down. Frame locals own no `.alloc` instruction.
///
/// A stack local anchored at its initializing store is laid down in the prologue entry zone: the
/// flat body runs its prologue material before the entry pc dispatch, while a resumed drive
/// re-enters directly at a continuation label and skips the members earlier in the original body.
/// The anchor store may sit behind such a suspension (the case the establishment anchor admits),
/// so laying `.alloc` at its body member position would let a resume reach the store without
/// executing its definition; placing it before the dispatch makes it dominate every continuation,
/// later-segment read, and debug record (LLVM lifts every AIR alloc to the entry block anyway).
/// Every other stack local -- including spawn expansion's per-site `StackParams` alloc -- is laid
/// down at its body member position by the emitter, because its analysis proved every non-silent
/// use shares the allocation's segment.
const AllocEmission = enum {
    none,
    prologue,
    member,
};

/// Classify where an `.alloc` instruction's AIR definition is laid down. Both the prologue and the
/// emitter ask this one question, so a new entry-zone alloc shape is decided once instead of being
/// repeated at each emission site.
pub fn allocEmission(self: *const Storage, alloc: Air.Inst.Index) AllocEmission {
    if (self.alloc_anchor.contains(alloc)) return .prologue;
    if (self.alloc_stack.contains(alloc) or self.spawn_stack_allocs.contains(alloc)) return .member;
    return .none;
}
