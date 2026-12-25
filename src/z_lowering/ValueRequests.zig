//! Body-derived placement requests and decisions in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const BodyTree = @import("./BodyTree.zig");
const FailureChannel = @import("./FailureChannel.zig");
const Plan = @import("./Plan.zig");
const PointerFlow = @import("./PointerFlow.zig");
const log = FailureChannel.log;

/// Body-derived placement subjects and the decisions that settle them. `build` scans the planned
/// body members before the first AIR growth and collects source `.alloc` locals, the function's
/// `.ret_ptr` placeholders, valued yield resume requests, and the zero-width yield classification.
/// The post-emission `settle` entry runs after `Plan.prepareEmission` has built the emission
/// order and suspension graph and dispatches the ret-location, alloc, and resume-value decisions
/// over those tables. Spawn
/// expansion adds allocs after layout; those belong to `SpawnAllocs`, not to
/// `alloc_insts`, so the source-alloc partition stays exact.
///
/// This object owns the placement answers for its value families as well as the requests: the
/// alloc stack/frame partition and establishment anchors, the resume direct/frame partition and
/// frame slots, and the return-location decision and slot. Each family records its frame side in
/// an explicit ordered request list (`alloc_frame_requests`, `resume_value_frame_requests`), so
/// `Storage.build` only coordinates frame slot append order and never infers a placement from a
/// complement set. Layout assigns the slot numbers that the request lists consume.
const ValueRequests = @This();

/// Yield sites whose resume value has no runtime bits; no payload load, save slot, or state
/// access is emitted and every reader names the type's one value.
resume_value_zero_width: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Yield sites whose resume value has runtime bits: the source-order denominator for
/// `resume-value-placement`. `classifyResumeValues` marks the direct side in
/// `resume_value_direct` and records the frame side in `resume_value_frame_requests`.
resume_value_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Valued yield sites whose reads all stay in the segment that resumes past the yield. The driver
/// writes the `.resuming` payload before dispatching, so every such read reads the payload directly
/// and needs no frame slot or save.
resume_value_direct: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Valued yield sites whose reads cross a further suspension, in `resume_value_requests` order.
/// Layout appends one `resume_value` frame slot per entry and records it in `resume_value_frame_slots`;
/// direct payload readers are not in this list.
resume_value_frame_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Frame slot a valued yield's resume value landed in. Only a read that crosses a further
/// suspension needs one: the next resume overwrites the payload the driver wrote, so the resume
/// value save is what outlives it.
resume_value_frame_slots: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// The `.alloc` instructions the body tree holds, i.e. the ones Sema wrote inside a body: this
/// list is collected from the body member tables before the frame is laid out. Two kinds of
/// `.alloc` are never here, both because they belong to no body.
///
/// The first is the one this pass appends (`AirWriter.appendAlloc`). It is issued after the body
/// scan runs, and the shared entry-zone storage material is emitted by `BodyPrologue.emitEntryStorage`
/// under `FlatBody`: a call-result stack alloca and its typed site pointers (`FlatBody.call_result_stack`),
/// and the shared `StackParams` alloca (`FlatBody.zcall_stack_params_alloc`).
/// Loop-switch heads and stack-params merges use synthetic block parameters and own no slot. The
/// `ret_ptr` scratch the prologue issues when the result has no runtime bits is recorded in no map
/// at all: its only reference is the redirect that sends the `ret_ptr`'s uses at the scratch
/// (`BodyPrologue.rewriteStorage`).
///
/// The second is Sema's placeholder for a generic call's runtime argument
/// (`instantiateGenericCall`): when a parameter is neither comptime nor inlined, Sema appends a
/// `.alloc` carrying the argument's type so that later parameters can refer to it, and that
/// instruction sits in no block at all. A body's members are a slice borrowed from its owner's
/// `air_extra` range, so neither kind is reached by the tables walked here. `classifyAllocs`
/// through `PointerFlow.Flow.init` asserts as much: an instruction outside the emission order aborts
/// rather than being framed.
///
/// The argument is a runtime one. A comptime-only argument (a `type`, say) takes the other
/// branch: `param_is_comptime` covers it and it goes into the generic instantiation map directly,
/// so no placeholder is appended and this case does not arise.
///
/// The `alloc_*` spelling in `TaskSpawn` is a different subject and is not this family: there it
/// names the task's own heap allocation (`alloc_ref`, `alloc_align`, `alloc_size`), which the ABI
/// spells that way. A spawn with a non-empty stack tuple appends a per-site `.alloc` for that
/// tuple, but it is registered in `SpawnAllocs` rather than this list, so the
/// source-alloc promotion and placement audit still partition exactly the source allocs.
///
/// `classifyAllocs` decides which source `.alloc` keeps its native-stack storage
/// (`alloc_stack` plus an optional `alloc_anchor`) and which needs a frame slot
/// (`alloc_frame_requests`, in `alloc_insts` order; layout assigns `alloc_frame_slots`).
alloc_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Source `.alloc` locals that keep their native-stack storage.
alloc_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Source `.alloc` locals that `classifyAllocs` placed in the frame, in `alloc_insts` order.
/// Layout appends one `alloc` frame slot per entry and records it in `alloc_frame_slots`.
alloc_frame_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Stack locals whose segment question starts at the initializing store that establishes their
/// live range instead of at the allocation itself. Only entries whose anchor differs from the
/// allocation are recorded; every other local keeps the allocation as its anchor.
alloc_anchor: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Frame slot a promoted `.alloc` was given. An instruction absent from both `alloc_stack` and
/// `alloc_frame_requests`, or still absent from this map before layout, has not been through
/// both classification and layout yet.
alloc_frame_slots: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// The `.ret_ptr` AIR placeholders whose uses belong to this zfn's own `ret_ptr`/`ret_load`
/// return-result mechanism; `decideRetLocation` analyzes them before `rewriteStorage` redirects
/// their uses.
ret_ptr_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Decision for this zfn's `.ret_ptr`/`.ret_load` mechanism, final after `decideRetLocation` and
/// not rewritten after layout. `.direct` carries the resolved return value type, `.frame` carries
/// that type and reserves its slot in `ret_frame_slot` (whose prologue-built pointer lives in
/// `FlatBody.ret_frame_slot_ptr`), and `.none` carries nothing.
ret_location: RetLocation = .none,
/// Locals-group slot for the `.ret_ptr`/`.ret_load` mechanism when `ret_location` is `.frame`;
/// null when all `ret_ptr` uses redirect straight to the hidden result location (or the result has
/// no runtime bits).
ret_frame_slot: ?u32 = null,

/// The function's own `.ret_ptr`/`.ret_load` ret-location decision:
///   * `.none` means the body has no runtime-bit composite `ret_ptr` placeholder to place;
///   * `.direct: Type` redirects every `ret_ptr` use to the caller-supplied hidden result location,
///     carrying the resolved return value type used for byte accounting;
///   * `.frame: Type` reserves one `frame.locals` slot of the payload's type through `ret_frame_slot`
///     and copies it to the hidden location at terminal `.ret_load`; `rewriteStorage` builds the
///     slot pointer into `FlatBody.ret_frame_slot_ptr` and the emitter loads through it in `emitRet`.
pub const RetLocation = union(enum) {
    none,
    direct: Type,
    frame: Type,

    /// Decide the function's merged `.ret_ptr` ret-location from the shared `PointerFlow` closure
    /// and the resolved user return type: `.none` when no runtime-bit `ret_ptr` subject exists,
    /// `.direct` when every use stays in the terminal segment with no escape, `.frame` otherwise.
    /// Shared with `FrameSignature` for the spawn-rebuild proof.
    pub fn decide(
        plan: *Plan,
        ret_ptr_insts: []const Air.Inst.Index,
        result_ty: Type,
    ) Zcu.SemaError!RetLocation {
        const pt = plan.pt;
        const sema = plan.sema;
        if (!result_ty.hasRuntimeBits(pt.zcu) or ret_ptr_insts.len == 0) return .none;
        const gpa = sema.gpa;
        var result = try PointerFlow.analyze(.{
            .sema = sema,
            .body_tree = &plan.body_tree,
            .block_params = &plan.block_params,
            .emission_order = &plan.emission_order,
            .graph = &plan.graph,
            .root_kind = .ret_ptr,
            .roots = ret_ptr_insts,
        });
        defer result.deinit(gpa);
        return switch (result.placement) {
            .stack => .{ .direct = result_ty },
            .frame => .{ .frame = result_ty },
        };
    }

    /// Whether two ret-location decisions have the same tag and value type.
    pub fn eql(a: RetLocation, b: RetLocation) bool {
        return std.meta.activeTag(a) == std.meta.activeTag(b) and
            a.payloadTypeIndex() == b.payloadTypeIndex();
    }

    /// Interned payload type of the active arm; `.none` for the tagless `.none` arm.
    fn payloadTypeIndex(self: RetLocation) InternPool.Index {
        return switch (self) {
            .none => .none,
            .direct, .frame => |ty| ty.toIntern(),
        };
    }
};

pub fn deinit(self: *ValueRequests, gpa: std.mem.Allocator) void {
    self.resume_value_zero_width.deinit(gpa);
    self.resume_value_requests.deinit(gpa);
    self.resume_value_direct.deinit(gpa);
    self.resume_value_frame_requests.deinit(gpa);
    self.resume_value_frame_slots.deinit(gpa);
    self.alloc_insts.deinit(gpa);
    self.alloc_stack.deinit(gpa);
    self.alloc_frame_requests.deinit(gpa);
    self.alloc_anchor.deinit(gpa);
    self.alloc_frame_slots.deinit(gpa);
    self.ret_ptr_insts.deinit(gpa);
}

/// The `.alloc` instructions the body tree held before the first AIR growth.
pub fn allocInsts(self: *const ValueRequests) []const Air.Inst.Index {
    return self.alloc_insts.items;
}

/// The `.ret_ptr` placeholders the source body carried.
pub fn retPtrInsts(self: *const ValueRequests) []const Air.Inst.Index {
    return self.ret_ptr_insts.items;
}

/// Valued yield sites whose resume value has runtime bits and needs a direct or frame placement.
pub fn resumeValueRequests(self: *const ValueRequests) []const Air.Inst.Index {
    return self.resume_value_requests.items;
}

/// Valued yield sites whose resume value needs a frame slot, in request order.
pub fn resumeValueFrameRequests(self: *const ValueRequests) []const Air.Inst.Index {
    return self.resume_value_frame_requests.items;
}

/// Source `.alloc` locals that need a frame slot, in source order.
pub fn allocFrameRequests(self: *const ValueRequests) []const Air.Inst.Index {
    return self.alloc_frame_requests.items;
}

/// Whether this yield's resume value has no runtime bits.
pub fn isResumeValueZeroWidth(self: *const ValueRequests, inst: Air.Inst.Index) bool {
    return self.resume_value_zero_width.contains(inst);
}

/// Every zero-width yield site; the map is a set and owns no values.
pub fn resumeValueZeroWidthKeys(self: *const ValueRequests) std.AutoHashMapUnmanaged(Air.Inst.Index, void).KeyIterator {
    return self.resume_value_zero_width.keyIterator();
}

/// The instruction a stack local's segment question is compared against: the initializing store
/// that establishes its live range when classification admitted that anchor, otherwise the
/// allocation itself.
pub fn allocAnchor(self: *const ValueRequests, alloc: Air.Inst.Index) Air.Inst.Index {
    return self.alloc_anchor.get(alloc) orelse alloc;
}

/// Whether this stack local recorded an establishment anchor distinct from its allocation.
pub fn hasAllocAnchor(self: *const ValueRequests, alloc: Air.Inst.Index) bool {
    return self.alloc_anchor.contains(alloc);
}

/// Whether a source `.alloc` keeps stack storage rather than a frame slot.
pub fn isAllocOnStack(self: *const ValueRequests, inst: Air.Inst.Index) bool {
    return self.alloc_stack.contains(inst);
}

/// Number of source allocs that keep stack storage.
pub fn allocStackCount(self: *const ValueRequests) usize {
    return self.alloc_stack.count();
}

/// Frame slot a promoted source `.alloc` was given, if it was promoted.
pub fn allocFrameSlot(self: *const ValueRequests, inst: Air.Inst.Index) ?u32 {
    return self.alloc_frame_slots.get(inst);
}

/// Record a promoted alloc's frame slot after classification reserved the map capacity.
pub fn putAllocFrameSlot(self: *ValueRequests, inst: Air.Inst.Index, slot: u32) void {
    self.alloc_frame_slots.putAssumeCapacityNoClobber(inst, slot);
}

/// Whether a yield resume value reads the driver's payload directly.
pub fn isResumeValueDirect(self: *const ValueRequests, inst: Air.Inst.Index) bool {
    return self.resume_value_direct.contains(inst);
}

/// Frame slot a yield resume value landed in when a later suspension needs it saved.
pub fn resumeValueFrameSlot(self: *const ValueRequests, inst: Air.Inst.Index) ?u32 {
    return self.resume_value_frame_slots.get(inst);
}

/// Whether a yield resume value has either placement (direct payload read or frame slot).
pub fn hasResumeValuePlacement(self: *const ValueRequests, inst: Air.Inst.Index) bool {
    return self.resume_value_direct.contains(inst) or self.resume_value_frame_slots.contains(inst);
}

/// Record a framed resume value's slot after classification reserved the map capacity.
pub fn putResumeValueFrameSlot(self: *ValueRequests, inst: Air.Inst.Index, slot: u32) void {
    self.resume_value_frame_slots.putAssumeCapacityNoClobber(inst, slot);
}

/// The return-location decision for this body.
pub fn retLocation(self: *const ValueRequests) RetLocation {
    return self.ret_location;
}

/// The resolved result type when the ret-location decision asks for a frame slot, or null when
/// `.none`/`.direct` needs no slot.
pub fn retFrameSlotRequest(self: *const ValueRequests) ?Type {
    return switch (self.ret_location) {
        .frame => |ty| ty,
        .none, .direct => null,
    };
}

/// The frame slot reserved for `.frame` return delivery, or null in the other arms.
pub fn retFrameSlot(self: *const ValueRequests) ?u32 {
    return self.ret_frame_slot;
}

/// Record the frame slot layout reserved for `.frame` return delivery.
pub fn setRetFrameSlot(self: *ValueRequests, slot: u32) void {
    self.ret_frame_slot = slot;
}

/// Settle this owner's placement decisions: ret-location first, then alloc promotion and
/// resume-value crossing. Runs after the emission order and graph exist and before `CallSites`
/// consumes the finalized ret-location decision.
pub fn settle(self: *ValueRequests, plan: *Plan, result_ty: Type) Zcu.SemaError!void {
    try self.decideRetLocation(plan, result_ty);
    try self.classifyAllocs(plan);
    try self.classifyResumeValues(plan);
}

/// Settle the function's ret-location decision from the collected `.ret_ptr` roots and the
/// resolved user return type. Runs after the emission order and graph exist and before
/// `CallSites.settle` consumes the `.none` answer.
fn decideRetLocation(self: *ValueRequests, plan: *Plan, result_ty: Type) Zcu.SemaError!void {
    self.ret_location = try RetLocation.decide(plan, self.ret_ptr_insts.items, result_ty);
}

/// Classify each source resume-value request by the segment that produces it: a read that stays
/// in the resuming segment reads the `.resuming` payload directly, while a read a further
/// suspension separates is recorded in `resume_value_frame_requests` for layout to assign a save
/// slot. Runs after the emission order and graph exist.
fn classifyResumeValues(self: *ValueRequests, plan: *Plan) Zcu.SemaError!void {
    const gpa = plan.sema.gpa;
    try self.resume_value_direct.ensureUnusedCapacity(gpa, @intCast(self.resume_value_requests.items.len));
    try self.resume_value_frame_requests.ensureUnusedCapacity(gpa, self.resume_value_requests.items.len);
    for (self.resume_value_requests.items) |inst| {
        if (plan.graph.zInstResultStaysInSegment(&plan.emission_order, inst)) {
            self.resume_value_direct.putAssumeCapacityNoClobber(inst, {});
        } else {
            self.resume_value_frame_requests.appendAssumeCapacity(inst);
        }
    }
    try self.resume_value_frame_slots.ensureUnusedCapacity(gpa, @intCast(self.resume_value_frame_requests.items.len));
}

/// Decide each source `.alloc`'s placement through the shared `PointerFlow` closure and publish
/// the stack side (set plus establishment anchor) and the explicit frame request list. Iterating
/// `alloc_insts` in source order keeps the slot order identical; this phase emits the alloc
/// events in source order before layout writes any slot.
fn classifyAllocs(self: *ValueRequests, plan: *Plan) Zcu.SemaError!void {
    const sema = plan.sema;
    const gpa = sema.gpa;
    try self.alloc_frame_requests.ensureUnusedCapacity(gpa, self.alloc_insts.items.len);
    for (self.alloc_insts.items) |inst| {
        var result = try PointerFlow.analyze(.{
            .sema = sema,
            .body_tree = &plan.body_tree,
            .block_params = &plan.block_params,
            .emission_order = &plan.emission_order,
            .graph = &plan.graph,
            .root_kind = .alloc,
            .roots = &.{inst},
        });
        defer result.deinit(gpa);
        for (result.events.items) |event| switch (event) {
            .state_join => |join| log.debug("alloc-state-join: func={d} inst={d} existing={s} incoming={s}", .{
                @intFromEnum(plan.func_index), @intFromEnum(join.inst), @tagName(join.existing), @tagName(join.incoming),
            }),
            .escape => |escape| log.debug("alloc-escape: func={d} inst={d} use_inst={d} tag={s} state={s}", .{
                @intFromEnum(plan.func_index),
                @intFromEnum(escape.inst),
                @intFromEnum(escape.use_inst),
                @tagName(escape.tag),
                @tagName(escape.state),
            }),
        };
        switch (result.placement) {
            .stack => {
                if (result.anchor != inst) try self.alloc_anchor.ensureUnusedCapacity(gpa, 1);
                try self.alloc_stack.ensureUnusedCapacity(gpa, 1);
                if (result.anchor != inst) self.alloc_anchor.putAssumeCapacityNoClobber(inst, result.anchor);
                self.alloc_stack.putAssumeCapacityNoClobber(inst, {});
            },
            .frame => |reason| {
                self.alloc_frame_requests.appendAssumeCapacity(inst);
                log.debug("alloc-promotion: func={d} inst={d} reason={s}", .{
                    @intFromEnum(plan.func_index), @intFromEnum(inst), @tagName(reason),
                });
                var fired_it = result.fired_reasons.iterator();
                while (fired_it.next()) |also_reason| {
                    if (also_reason == reason) continue;
                    log.debug("alloc-promotion: func={d} inst={d} also_reason={s}", .{
                        @intFromEnum(plan.func_index), @intFromEnum(inst), @tagName(also_reason),
                    });
                }
            },
        }
    }
    try self.alloc_frame_slots.ensureUnusedCapacity(gpa, @intCast(self.alloc_frame_requests.items.len));
}

/// What the prologue has to rewire: locals and the return pointer are function-level storage, so
/// every `alloc` takes a frame slot or keeps its stack slot and `ret_ptr` becomes the caller's
/// result location. A yield whose resume value has runtime bits is a value like any other; the
/// Task head layout its save and reads rely on is proved once by the scope gate.
fn collect(
    self: *ValueRequests,
    pt: Zcu.PerThread,
    sema: *const Sema,
    body_tree: *const BodyTree,
) FailureChannel.Error!void {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = BodyTree.tabledBodyRef(sema, body_tree, @intCast(body_id));
        var member_cursor = members.cursor();
        while (member_cursor.next()) |inst| {
            switch (AirView.tagOf(sema, inst)) {
                .alloc => try self.alloc_insts.append(gpa, inst),
                .ret_ptr => try self.ret_ptr_insts.append(gpa, inst),
                .z_yield => {
                    if (AirView.typeOfIndex(sema, inst).hasRuntimeBits(zcu)) {
                        try self.resume_value_requests.append(gpa, inst);
                    } else {
                        try self.resume_value_zero_width.put(gpa, inst, {});
                    }
                },
                else => {},
            }
        }
    }
}

/// Build the body-derived request lists from the planned bodies. The collector only allocates;
/// the `errdefer` below releases partial tables on an allocation error.
pub fn build(plan: *Plan) FailureChannel.Error!ValueRequests {
    const pt = plan.pt;
    const sema = plan.sema;
    const body_tree = &plan.body_tree;
    const gpa = sema.gpa;
    var requests: ValueRequests = .{};
    errdefer requests.deinit(gpa);
    try requests.collect(pt, sema, body_tree);
    return requests;
}
