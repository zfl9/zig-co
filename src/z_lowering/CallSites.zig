//! Call sites and call-site policies in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const BodyTree = @import("./BodyTree.zig");
const CallSite = @import("./CallSite.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const abortCompilation = FailureChannel.abortCompilation;
const requirePresent = FailureChannel.requirePresent;
const Plan = @import("./Plan.zig");
const TagSets = @import("./TagSets.zig");
const TypeFacts = @import("./TypeFacts.zig");

/// Decoded z_call sites for one zfn body and the policies derived from them: stack-parameter merge
/// sites, zero-width calls, caller-result delegation, caller-side result requests, elided cancel
/// guards, the shared child-frame and StackParams summaries, and the call-result frame slot table.
/// `build` decodes the sites in the scope gate; the post-emission policy phase's `settle` entry
/// runs `collectCallResults` and then `collectCallTails`; the emitter and placement audit read
/// the final policy.
///
/// The object survives a plan rebuild because its call sites do. The phase finality is:
///
/// | phase | owner | fields it makes final | still open afterwards |
/// |---|---|---|---|
/// | `build` | `CallSites.build` | `call_site_of`, `stack_param_merge_sites`, `call_result_zero_width`, `child_slot_summary`, `stack_params_summary` | result and cancel policy |
/// | `settle` | `CallSites` (post-emission policy phase) | `call_result_delegated`, `call_result_requests`, `call_result_stack_sites`, `call_result_frame_requests`, `call_result_stack_summary`, `cancel_guard_elided` | the frame slot assignment and emitted entry storage (in `CallSites`/`BodyPrologue`) |
///
/// The checkable invariants:
///   * `call_result_zero_width` and `call_result_requests` are disjoint: a result with no runtime
///     bits takes the value path and never asks for a slot.
///   * `call_result_delegated` and `call_result_requests` are disjoint: a delegated result
///     writes the caller's hidden result location and owns no caller-side slot; every other
///     runtime-bit site is in the request list, even one with no laid-down reader.
///   * `call_result_stack_sites` and `call_result_frame_requests` partition
///     `call_result_requests` in order: each request takes either the shared stack alloca or a
///     `call_result_frame_slots` slot.
///   * `call_result_stack_summary` is present exactly when `call_result_stack_sites` is non-empty
///     and carries the independent maxima of its sites' result `abiSize` and alignment.
const CallSites = @This();

/// Decoded call site per `z_call` instruction; the emitter reads parameter metadata, frame type,
/// result type and delivery policy from it, while the live inner `.call` owns the operand refs
/// (`CallSite.loadLiveOperands`).
call_site_of: std.AutoHashMapUnmanaged(Air.Inst.Index, CallSite) = .empty,
/// `z_call` sites whose callee takes a non-empty stack-parameter tuple, in body-member order.
/// Each site has one synthetic merge block parameter materialized by `BlockParams`; its type is
/// the hidden `?*const anyopaque` `params` argument.
stack_param_merge_sites: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Call sites whose unique laid-down reader is a `.ret`/`.ret_safe` naming the site immediately
/// and whose resolved result type matches the caller's resolved result type: the callee writes
/// the caller's hidden result location directly and the caller lays down no slot, load or store.
/// The marker is the `direct` source of the call-result policy; every other runtime-bit site
/// is in `call_result_requests`.
call_result_delegated: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Runtime-bit call sites that still own a caller-side result slot (the shared `.stack` alloca
/// when the site is in `call_result_stack_sites`, otherwise in `call_result_frame_requests`).
/// No-reader sites are included so the callee always receives a valid result pointer.
call_result_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Runtime-bit request sites whose result stays in the producing segment and therefore takes a
/// typed pointer into the shared entry-zone call-result alloca. A subset of
/// `call_result_requests`.
call_result_stack_sites: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Runtime-bit request sites that need a frame slot, in decision order. Layout appends one
/// `call_result` frame slot per entry and records it in `call_result_frame_slots`; stack-placed sites
/// are not in this list.
call_result_frame_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Frame slot a non-stack call-result request lands in. Layout assigns the slot; the emitter
/// addresses it and the prologue serves its readers through the slot load engine.
call_result_frame_slots: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Shared entry-zone call-result alloca shape summarized over `call_result_stack_sites`: the
/// widest result size and strictest alignment as independent maxima; null when no request took
/// the stack path. `BodyPrologue.emitEntryStorage` turns this summary into the shared alloca.
call_result_stack_summary: ?CallResultStackSummary = null,
/// Call sites whose done path is a pure return and whose cleanup has no runtime effect. The
/// cancel guard's two jobs are running that cleanup and cutting an observable tail; with neither
/// present, its taken and skipped arms both reach the shared done exit and the drive tail still
/// translates a set flag to `.canceled`. See `collectCallTails`.
cancel_guard_elided: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
// --- Zero-width call results ---
/// Call sites whose result has no runtime bits; the callee receives a typed null result pointer
/// and every reader names the type's one value.
call_result_zero_width: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
// --- Call-site derived summaries ---
/// The shared child-frame slot requirements summarized over all call sites in `build`; null
/// when the body has no call sites.
child_slot_summary: ?ChildSlotSummary = null,
/// The shared entry-zone `StackParams` storage shape summarized over all call sites in `build`;
/// null when no site passes a stack tuple.
stack_params_summary: ?StackParamsSummary = null,

/// Shared child-frame slot requirements summarized from all call sites: the widest child frame
/// type and strictest alignment among them. The child-slot phase of `Storage.build` turns this summary
/// into the actual frame slot.
const ChildSlotSummary = struct {
    /// Widest child frame type; equal sizes keep the incumbent type so it cannot flip
    /// mid-iteration.
    ty: Type,
    /// Strictest alignment across all call sites.
    alignment: InternPool.Alignment,
};

/// Shared entry-zone `StackParams` storage shape summarized from the call sites: the widest
/// non-empty stack tuple size and strictest alignment among them, both independent maxima.
/// `BodyPrologue.emitEntryStorage` turns this summary into the entry-zone alloca.
const StackParamsSummary = struct {
    /// Widest tuple size across the stack-parameter sites.
    size: u64,
    /// Strictest tuple alignment across those sites, floored to 1 for pointer flags.
    alignment: InternPool.Alignment,
};

/// Shared entry-zone call-result alloca shape summarized from the `.stack` request sites: the
/// widest result size and strictest alignment among them, both independent maxima.
/// `BodyPrologue.emitEntryStorage` turns this summary into the shared alloca.
const CallResultStackSummary = struct {
    /// Widest callee result size across the stack call-result sites.
    size: u64,
    /// Strictest result alignment across those sites, floored to 1 for pointer flags.
    alignment: InternPool.Alignment,
};

pub fn deinit(self: *CallSites, gpa: std.mem.Allocator) void {
    var site_it = self.call_site_of.valueIterator();
    while (site_it.next()) |site| {
        site.deinit(gpa);
    }
    self.call_site_of.deinit(gpa);
    self.stack_param_merge_sites.deinit(gpa);
    self.call_result_delegated.deinit(gpa);
    self.call_result_requests.deinit(gpa);
    self.call_result_stack_sites.deinit(gpa);
    self.call_result_frame_requests.deinit(gpa);
    self.call_result_frame_slots.deinit(gpa);
    self.cancel_guard_elided.deinit(gpa);
    self.call_result_zero_width.deinit(gpa);
}

/// The decoded site for one `z_call` instruction, or null before the collector admitted it.
pub fn siteOf(self: *const CallSites, z_inst: Air.Inst.Index) ?CallSite {
    return self.call_site_of.get(z_inst);
}

/// Mutable access to a decoded site for the emitter's live-operand load.
pub fn sitePtrOf(self: *const CallSites, z_inst: Air.Inst.Index) ?*CallSite {
    return self.call_site_of.getPtr(z_inst);
}

/// Whether the collector admitted a site for this `z_call` instruction.
pub fn hasSite(self: *const CallSites, z_inst: Air.Inst.Index) bool {
    return self.call_site_of.contains(z_inst);
}

/// Every admitted site's record; the map owns the records.
fn siteValues(self: *const CallSites) std.AutoHashMapUnmanaged(Air.Inst.Index, CallSite).ValueIterator {
    return self.call_site_of.valueIterator();
}

/// Decoded `z_call` sites whose callee takes a non-empty stack-parameter tuple.
pub fn stackParamMergeSites(self: *const CallSites) []const Air.Inst.Index {
    return self.stack_param_merge_sites.items;
}

/// The shared child-frame slot requirements summarized from all call sites.
pub fn childSlotSummary(self: *const CallSites) ?ChildSlotSummary {
    return self.child_slot_summary;
}

/// The shared entry-zone `StackParams` storage shape, or null when no site has stack parameters.
pub fn stackParamsSummary(self: *const CallSites) ?StackParamsSummary {
    return self.stack_params_summary;
}

/// Runtime-bit sites that still own a caller-side result slot.
pub fn callResultRequests(self: *const CallSites) []const Air.Inst.Index {
    return self.call_result_requests.items;
}

/// Whether this call-result request takes the shared entry-zone `.stack` alloca.
pub fn isCallResultOnStack(self: *const CallSites, z_inst: Air.Inst.Index) bool {
    return self.call_result_stack_sites.contains(z_inst);
}

/// Runtime-bit call-result request sites that need a frame slot, in slot-assignment order.
pub fn callResultFrameRequests(self: *const CallSites) []const Air.Inst.Index {
    return self.call_result_frame_requests.items;
}

/// Frame slot a non-stack call-result request landed in, if layout assigned one.
pub fn callResultFrameSlot(self: *const CallSites, z_inst: Air.Inst.Index) ?u32 {
    return self.call_result_frame_slots.get(z_inst);
}

/// Record a frame-placed call-result request's slot after classification reserved the map
/// capacity.
pub fn putCallResultFrameSlot(self: *CallSites, z_inst: Air.Inst.Index, slot: u32) void {
    self.call_result_frame_slots.putAssumeCapacityNoClobber(z_inst, slot);
}

/// The shared entry-zone call-result alloca shape, or null when no request stays in segment.
pub fn callResultStackSummary(self: *const CallSites) ?CallResultStackSummary {
    return self.call_result_stack_summary;
}

/// Number of sites whose delivery is delegated to the caller's hidden result location.
pub fn callResultDelegatedCount(self: *const CallSites) usize {
    return self.call_result_delegated.count();
}

/// Delegated call sites; the map is a set and owns no values.
pub fn callResultDelegatedKeys(self: *const CallSites) std.AutoHashMapUnmanaged(Air.Inst.Index, void).KeyIterator {
    return self.call_result_delegated.keyIterator();
}

/// Call sites whose callee result has no runtime bits.
pub fn callResultZeroWidthKeys(self: *const CallSites) std.AutoHashMapUnmanaged(Air.Inst.Index, void).KeyIterator {
    return self.call_result_zero_width.keyIterator();
}

/// Whether this call site's delivery is delegated to the caller's hidden result location.
pub fn isCallResultDelegated(self: *const CallSites, z_inst: Air.Inst.Index) bool {
    return self.call_result_delegated.contains(z_inst);
}

/// Whether this call site's done path is a pure return, so its cancel guard is elided.
pub fn isCancelGuardElided(self: *const CallSites, z_inst: Air.Inst.Index) bool {
    return self.cancel_guard_elided.contains(z_inst);
}

/// Mark the call sites whose result has no runtime bits. They stay suspend points, but nothing
/// lays their value down: the emitter hands the child no result pointer and every reader names
/// the type's one value. The question is about the decoded site only, so it stays separate from
/// the body-member scan that collects containers.
fn collectCallResultZeroWidth(self: *CallSites, pt: Zcu.PerThread, sema: *const Sema) Zcu.SemaError!void {
    const gpa = sema.gpa;
    // Reserve the whole site count before publishing any classification, so a failed allocation
    // leaves the map exactly as it was instead of half-filled.
    try self.call_result_zero_width.ensureUnusedCapacity(gpa, @intCast(self.call_site_of.count()));
    var call_site_it = self.call_site_of.iterator();
    while (call_site_it.next()) |entry| {
        if (entry.value_ptr.callee_result_ty.hasRuntimeBits(pt.zcu)) continue;
        self.call_result_zero_width.putAssumeCapacityNoClobber(entry.key_ptr.*, {});
    }
}

/// Collect the `z_call` sites whose callee takes a non-empty stack tuple, in body-member order.
/// The call-site table is final before this runs; reserve the exact site count first so no
/// allocation failure can leave a partially built list.
fn collectStackParamMergeSites(
    self: *CallSites,
    sema: *const Sema,
    body_tree: *const BodyTree,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var merge_count: usize = 0;
    var site_it = self.siteValues();
    while (site_it.next()) |site| {
        if (site.param_fact.hasStackParams()) merge_count += 1;
    }
    if (merge_count == 0) return;
    try self.stack_param_merge_sites.ensureUnusedCapacity(gpa, merge_count);
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = BodyTree.tabledBodyRef(sema, body_tree, @intCast(body_id));
        var member_cursor = members.cursor();
        while (member_cursor.next()) |inst| {
            if (AirView.tagOf(sema, inst) != .z_call) continue;
            const site = requirePresent(self.call_site_of.get(inst), "call-site key without a record: inst={d}", .{@intFromEnum(inst)});
            if (!site.param_fact.hasStackParams()) continue;
            self.stack_param_merge_sites.appendAssumeCapacity(inst);
        }
    }
}

/// Summarize the shared child-frame slot requirements over all call sites: the widest child
/// frame type wins (equal sizes keep the incumbent) and alignment takes the strictest candidate
/// independently.
fn collectChildSlotSummary(self: *CallSites, pt: Zcu.PerThread) Zcu.SemaError!void {
    var child_ty: ?Type = null;
    var alignment: InternPool.Alignment = .none;
    var site_it = self.siteValues();
    while (site_it.next()) |site| {
        const frame_ty = site.frame_ty;
        if (child_ty) |current| {
            const frame_size = try frame_ty.abiSizeSema(pt);
            const current_size = try current.abiSizeSema(pt);
            if (frame_size > current_size) child_ty = frame_ty;
        } else {
            child_ty = frame_ty;
        }
        alignment = alignment.max(try frame_ty.abiAlignmentSema(pt));
    }
    self.child_slot_summary = if (child_ty) |ty| .{ .ty = ty, .alignment = alignment } else null;
}

/// Summarize the shared entry-zone `StackParams` storage shape over all non-empty stack-tuple
/// sites: tuple size and alignment are independent maxima; alignment is floored to 1 for pointer
/// flags, and `null` records that no site needs storage.
fn collectStackParamsSummary(self: *CallSites, pt: Zcu.PerThread) Zcu.SemaError!void {
    var summary: ?StackParamsSummary = null;
    var site_it = self.siteValues();
    while (site_it.next()) |site| {
        if (!site.param_fact.hasStackParams()) continue;
        const tuple_ty = site.param_fact.stackParamsType();
        const size = try tuple_ty.abiSizeSema(pt);
        const alignment = try tuple_ty.abiAlignmentSema(pt);
        if (summary) |*current| {
            current.size = @max(current.size, size);
            current.alignment = current.alignment.max(alignment);
        } else {
            summary = .{ .size = size, .alignment = alignment };
        }
    }
    self.stack_params_summary = if (summary) |current| .{
        .size = current.size,
        .alignment = if (current.alignment == .none) InternPool.Alignment.@"1" else current.alignment,
    } else null;
}

/// Decode every `z_call` body member into the call-site table. Stack-parameter merge sites,
/// zero-width results, and the shared storage summaries are collected by their own passes over
/// the finished table; runtime-bit results are settled later by `collectCallResults` once the
/// emission order's users index exists.
fn collectSites(
    self: *CallSites,
    pt: Zcu.PerThread,
    sema: *Sema,
    body_tree: *const BodyTree,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const gpa = sema.gpa;
    // Decode every call site up front: the emitter needs the parameter metadata, child frame type
    // and result type, and the decode itself can fail. The callee result type is the z instruction's own, not
    // the function's -- a `zcall` may deliver a type the caller's result does not carry
    // (`tests/zcall-callee-result-type-free.zig`) -- so the delivery material decides where the
    // value lands rather than assuming one location for every call site.
    for (body_tree.bodies.items, 0..) |_, body_id| {
        // `checkPlan` already read every tabled body's members before this collector ran, so a miss
        // here is its own audit disagreeing with its consumer, not a program shape to report.
        const members = BodyTree.tabledBodyRef(sema, body_tree, @intCast(body_id));
        var member_cursor = members.cursor();
        while (member_cursor.next()) |inst| {
            if (AirView.tagOf(sema, inst) != .z_call) continue;
            // A body member belongs to one body only, so insertion must never replace a site: that
            // would orphan the previous decoded argument list and leave one body without a record.
            // Capacity is reserved before the decode, so no fallible step remains after the map
            // takes ownership of the site.
            if (self.call_site_of.contains(inst)) abortCompilation(
                "a z_call belongs to more than one body: inst={d}",
                .{@intFromEnum(inst)},
            );
            try self.call_site_of.ensureUnusedCapacity(gpa, 1);
            const site = try CallSite.decode(pt, sema, inst, sink);
            self.call_site_of.putAssumeCapacityNoClobber(inst, site);
        }
    }
}

/// One runtime-bit site's admitted delivery choice, staged before the policy tables publish.
const CallResultDecision = union(enum) {
    delegated: Air.Inst.Index,
    stack: Air.Inst.Index,
    frame: Air.Inst.Index,
};

/// Settle this owner's post-emission policies: call-result delivery and frame requests first,
/// then cancel-guard elision, which consumes the finalized delegation/zero-width tables and the
/// caller ret-location decision.
pub fn settle(
    self: *CallSites,
    plan: *Plan,
    result_ty: Type,
    caller_ret_location_is_none: bool,
) Zcu.SemaError!void {
    try self.collectCallResults(plan, result_ty);
    try self.collectCallTails(plan.sema, &plan.body_tree, caller_ret_location_is_none);
}

/// Settle each call result's delivery policy: only a `.ret`/`.ret_safe` that reads the site
/// immediately in the same body and names the same resolved result type delegates delivery to the
/// caller's hidden result location (the `direct` source). Every other runtime-bit site asks for a
/// caller-side slot; the runtime readers are `EmissionOrder.readersOf(z_inst)` (debug records do
/// not compete), and `SuspensionGraph.zInstResultStaysInSegment` splits each request into the
/// shared `.stack` alloca or a `call_result_frame_slots` slot. The question is about laid-down reads,
/// so the post-emission policy phase runs it after `prepareEmission` and reads its readers
/// index; the result tables are empty until this point. `collectCallTails` follows it, and
/// layout assigns the frame slots afterwards.
///
/// The execution-point requirement is what keeps the callee's terminal write and the skipped caller
/// store in the same instance at the same time. A single-read count only says no other reader
/// exists; a reader in a conditional child body, or one after other caller instructions, would
/// observe the write on a path that never reaches it. The next laid-down runtime instruction after
/// the site must therefore be the reader itself; records that lay no runtime instruction down
/// (`.arg`, `.ret_ptr`, debug records) are skipped, and any other instruction rejects delegation.
///
/// The resolved-type check mirrors the AIR type rule: if the return needed a coercion or cast,
/// Sema emitted an instruction that is itself a reader, so the site is already rejected. Comparing
/// the types after `resolveInferredErrorSetUnion` keeps a resolved inferred error set equal to the
/// caller's concrete one. A callee's own `ret_ptr` slot and terminal copy keep the hidden result
/// pointer written only at the terminal return, so call-site placement no longer asks whether the
/// callee writes early.
fn collectCallResults(
    self: *CallSites,
    plan: *Plan,
    result_ty: Type,
) Zcu.SemaError!void {
    const pt = plan.pt;
    const sema = plan.sema;
    const emission_order = &plan.emission_order;
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    const caller_resolved: ?Type = try TypeFacts.resolveInferredErrorSetUnion(pt, result_ty);
    const caller_has_result = if (caller_resolved) |ty| ty.hasRuntimeBits(zcu) else false;
    // Decide every site and compute the shared-alloca summary first: all fallible classification
    // (callee type resolution, size measurement) and capacity reservation happen before the policy
    // tables publish anything, so an error leaves CallSites in its prior stable state.
    var decisions: std.ArrayListUnmanaged(CallResultDecision) = .empty;
    defer decisions.deinit(gpa);
    var stack_summary: ?CallResultStackSummary = null;
    var delegated_count: usize = 0;
    var stack_count: usize = 0;
    var frame_count: usize = 0;
    try decisions.ensureTotalCapacity(gpa, self.call_site_of.count());
    var call_site_it = self.call_site_of.iterator();
    while (call_site_it.next()) |entry| {
        const z_inst = entry.key_ptr.*;
        const site_ptr = entry.value_ptr;
        // A result with no runtime bits took the value path and was marked by the zero-width
        // pass; it has no location to deliver and no slot to ask for.
        if (!site_ptr.callee_result_ty.hasRuntimeBits(zcu)) continue;
        var reader_count: u32 = 0;
        var last_reader: ?Air.Inst.Index = null;
        var single_reader_is_ret = false;
        var readers = emission_order.readersOf(z_inst);
        while (readers.next()) |user| {
            reader_count += 1;
            last_reader = user;
            const tag = AirView.tagOf(sema, user);
            single_reader_is_ret = (tag == .ret or tag == .ret_safe) and blk: {
                const operand = InstView.dataAs(sema, user, .un_op);
                const operand_inst = operand.toIndexAllowNone() orelse break :blk false;
                break :blk operand_inst == z_inst;
            };
        }
        if (reader_count == 1 and single_reader_is_ret and caller_has_result) {
            const reader = requirePresent(last_reader, "a delivery use without a reader: inst={d}", .{@intFromEnum(z_inst)});
            if (readerFollowsCallInBody(sema, emission_order, z_inst, reader)) {
                if (caller_resolved) |caller_ty| {
                    const callee_resolved: ?Type = try TypeFacts.resolveInferredErrorSetUnion(pt, site_ptr.callee_result_ty);
                    if (callee_resolved) |callee_ty| {
                        if (caller_ty.toIntern() == callee_ty.toIntern()) {
                            decisions.appendAssumeCapacity(.{ .delegated = z_inst });
                            delegated_count += 1;
                            continue;
                        }
                    }
                }
            }
        }
        if (plan.graph.zInstResultStaysInSegment(&plan.emission_order, z_inst)) {
            const size = try site_ptr.callee_result_ty.abiSizeSema(pt);
            const alignment = try site_ptr.callee_result_ty.abiAlignmentSema(pt);
            if (stack_summary) |*current| {
                current.size = @max(current.size, size);
                current.alignment = current.alignment.max(alignment);
            } else {
                stack_summary = .{ .size = size, .alignment = alignment };
            }
            decisions.appendAssumeCapacity(.{ .stack = z_inst });
            stack_count += 1;
        } else {
            decisions.appendAssumeCapacity(.{ .frame = z_inst });
            frame_count += 1;
        }
    }
    try self.call_result_delegated.ensureUnusedCapacity(gpa, @intCast(delegated_count));
    try self.call_result_requests.ensureUnusedCapacity(gpa, @intCast(stack_count + frame_count));
    try self.call_result_stack_sites.ensureUnusedCapacity(gpa, @intCast(stack_count));
    try self.call_result_frame_requests.ensureUnusedCapacity(gpa, @intCast(frame_count));
    try self.call_result_frame_slots.ensureUnusedCapacity(gpa, @intCast(frame_count));
    for (decisions.items) |decision| switch (decision) {
        .delegated => |z_inst| self.call_result_delegated.putAssumeCapacityNoClobber(z_inst, {}),
        .stack => |z_inst| {
            self.call_result_requests.appendAssumeCapacity(z_inst);
            self.call_result_stack_sites.putAssumeCapacityNoClobber(z_inst, {});
        },
        .frame => |z_inst| {
            self.call_result_requests.appendAssumeCapacity(z_inst);
            self.call_result_frame_requests.appendAssumeCapacity(z_inst);
        },
    };
    self.call_result_stack_summary = if (stack_summary) |current| .{
        .size = current.size,
        .alignment = if (current.alignment == .none) InternPool.Alignment.@"1" else current.alignment,
    } else null;
}

/// Whether `reader` is the next laid-down runtime instruction after `z_inst` in the same body. The
/// member chain is the emission order's own body chain (which already follows lowered-try
/// stand-ins); records that lay no runtime instruction down are skipped by the shared tag
/// predicate so the walk agrees with the emitter about what separates two runtime instructions.
/// Reaching another runtime instruction, or the body's end, answers false: a reader in a child
/// body or behind caller code would observe a callee write that the skipped path never performs.
fn readerFollowsCallInBody(
    sema: *const Sema,
    emission_order: *const EmissionOrder,
    z_inst: Air.Inst.Index,
    reader: Air.Inst.Index,
) bool {
    var next_node = emission_order.next_in_body.get(z_inst);
    while (next_node) |node| {
        const member = emission_order.instAt(node);
        if (member == reader) return true;
        if (!TagSets.laysNoRuntimeInstruction(AirView.tagOf(sema, member))) return false;
        next_node = emission_order.next_in_body.get(member);
    }
    return false;
}

/// The continuation shape that makes a call site's cancel guard redundant.
const CallTailShape = union(enum) {
    /// A `ret`/`.ret_safe` names the call site directly and the caller-result delegation lets the
    /// callee write the caller's hidden result location. The continuation runs no caller code and
    /// reads no caller-side result.
    delegated_direct_return,
    /// A zero-width result whose continuation reaches a return that stores nothing. `emitRet`
    /// lays down no store for a no-runtime-bit value; a trailing `ret_load` is the emitter's
    /// nothing-to-do arm only when the caller's own ret location is `.none`.
    zero_width_direct_return,
};

/// The way a call site's result reaches the function exit without the caller running any code,
/// or null when the site is not one of the admitted pure-return shapes. The zero-width case owns
/// no result pointer to deliver, so it is named by its own table; a runtime-bit site has a pure
/// tail only when `call_result_delegated` admitted the caller-result delegation.
fn callTailShape(sites: *const CallSites, z_inst: Air.Inst.Index) ?CallTailShape {
    if (sites.call_result_zero_width.contains(z_inst)) return .zero_width_direct_return;
    if (sites.call_result_delegated.contains(z_inst)) return .delegated_direct_return;
    return null;
}

/// Whether the members after a call site, in the body that holds it, reach the function exit
/// without running anything the caller would have to cut on a cancel. The scan skips every tag
/// `TagSets.laysNoRuntimeInstruction` names and accepts exactly the forms `CallTailShape` names.
/// Anything else -- a store, an alloc, a call, arithmetic, a container, a suspend point, a native
/// trap, or running off the body's end into a join -- is not a pure return and keeps the guard.
///
/// A runtime-bit site delegates only through a `.ret`/`.ret_safe` naming the site itself. A
/// zero-width site may also return any no-runtime-bit value (the emitter stores nothing for it),
/// and may end in `.ret_load` only when the caller's own ret location is `.none`: a runtime-bit
/// caller with a framed ret slot would execute its terminal copy on the cancel path.
fn callContinuationIsPureReturn(
    sema: *const Sema,
    body_tree: *const BodyTree,
    z_inst: Air.Inst.Index,
    shape: CallTailShape,
    caller_ret_location_is_none: bool,
) bool {
    const body_id = body_tree.body_of.get(z_inst) orelse return false;
    const body = BodyTree.bodyRefById(sema, body_tree, body_id) orelse return false;
    var cursor = body.cursor();
    var found = false;
    while (cursor.next()) |member| {
        if (member == z_inst) {
            found = true;
            break;
        }
    }
    if (!found) return false;
    var rest = body.range(cursor.pos, body.len);
    while (rest.next()) |member| {
        const tag = AirView.tagOf(sema, member);
        // Records the emitter carries but lays no code down for, plus the storage markers it
        // never reads as values. They neither observe nor change anything on this path.
        if (TagSets.laysNoRuntimeInstruction(tag)) continue;
        switch (tag) {
            .ret, .ret_safe => {
                const operand = InstView.dataAs(sema, member, .un_op);
                if (operand.toIndexAllowNone()) |operand_inst| {
                    if (operand_inst == z_inst) return true;
                }
                return shape == .zero_width_direct_return and
                    !AirView.typeOf(sema, operand).hasRuntimeBits(sema.pt.zcu);
            },
            .ret_load => return switch (shape) {
                .delegated_direct_return => false,
                .zero_width_direct_return => caller_ret_location_is_none,
            },
            else => return false,
        }
    }
    return false;
}

/// Whether a cleanup child would emit any runtime instruction. A cleanup built from a live
/// plain defer whose body left only no-runtime records (debug markers) has nothing to run on
/// cancel, so it cannot require a guard; anything else stays on the conservative side.
fn cleanupBodyHasRuntimeEffect(
    sema: *const Sema,
    body_tree: *const BodyTree,
    body_id: u32,
) bool {
    const body = BodyTree.bodyRefById(sema, body_tree, body_id) orelse return true;
    var cursor = body.cursor();
    while (cursor.next()) |member| {
        if (!TagSets.laysNoRuntimeInstruction(AirView.tagOf(sema, member))) return true;
    }
    return false;
}

/// Mark the call sites whose cancel guard is redundant. The decision reads the finalized
/// call-result policy (caller-result delegation and the zero-width set), the caller ret-location
/// decision, the site's cleanup table, and the body tree continuation. The result tables are
/// already final when this runs; the remaining question is the source shape of the continuation.
///
/// The admitted shapes are deliberately narrow. A guard is skipped only when a delegated site's
/// continuation runs no caller code at all, or when a zero-width result reaches a return that
/// stores nothing and the only remaining terminator is `ret`/`ret_load` (the latter only when
/// the caller's ret location is `.none`). A cleanup child whose body carries runtime instructions
/// keeps the guard (it owes the cleanup); a cleanup with only no-runtime records has nothing to
/// run. Any effectful tail, any result read, any store, any container, and a body that falls
/// through into a join also keep it. The drive tail remains the one place that turns a `.done`
/// return with `canceling` set into `.canceled`, so the skipped check changes no terminal state.
fn collectCallTails(
    self: *CallSites,
    sema: *const Sema,
    body_tree: *const BodyTree,
    caller_ret_location_is_none: bool,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    // Reserve the worst case before publishing; the eligibility checks themselves are pure.
    try self.cancel_guard_elided.ensureUnusedCapacity(gpa, @intCast(self.call_site_of.count()));
    var z_inst_it = self.call_site_of.keyIterator();
    while (z_inst_it.next()) |z_inst_ptr| {
        const z_inst = z_inst_ptr.*;
        if (body_tree.childBodyId(z_inst, .cleanup_body, .none)) |cleanup_id| {
            if (cleanupBodyHasRuntimeEffect(sema, body_tree, cleanup_id)) continue;
        }
        const shape = callTailShape(self, z_inst) orelse continue;
        if (!callContinuationIsPureReturn(sema, body_tree, z_inst, shape, caller_ret_location_is_none)) continue;
        self.cancel_guard_elided.putAssumeCapacityNoClobber(z_inst, {});
    }
}

/// Build the call-site table by decoding every `z_call` body member, then collect the
/// stack-parameter merge sites, zero-width results, and the shared child-slot and StackParams
/// summaries. A refusing collector records in the plan's sink and returns
/// `error.ZLoweringFail`, so the `errdefer` below releases the partial sites on that path as well
/// as on an allocation error.
pub fn build(plan: *Plan) FailureChannel.Error!CallSites {
    const pt = plan.pt;
    const sema = plan.sema;
    const body_tree = &plan.body_tree;
    const gpa = sema.gpa;
    var sites: CallSites = .{};
    errdefer sites.deinit(gpa);
    try sites.collectSites(pt, sema, body_tree, plan.failure_sink);
    try sites.collectStackParamMergeSites(sema, body_tree);
    try sites.collectCallResultZeroWidth(pt, sema);
    try sites.collectChildSlotSummary(pt);
    try sites.collectStackParamsSummary(pt);
    return sites;
}

test "call tail shape follows the delegation and zero-width markers" {
    const gpa = std.testing.allocator;
    var sites: CallSites = .{};
    defer sites.deinit(gpa);
    const z_inst: Air.Inst.Index = @enumFromInt(7);

    try std.testing.expect(callTailShape(&sites, z_inst) == null);

    try sites.call_result_delegated.put(gpa, z_inst, {});
    const direct = callTailShape(&sites, z_inst).?;
    try std.testing.expectEqual(CallTailShape.delegated_direct_return, std.meta.activeTag(direct));

    const zero_width_inst: Air.Inst.Index = @enumFromInt(13);
    try sites.call_result_zero_width.put(gpa, zero_width_inst, {});
    const zero_width = callTailShape(&sites, zero_width_inst).?;
    try std.testing.expectEqual(CallTailShape.zero_width_direct_return, std.meta.activeTag(zero_width));

    // A runtime-bit site that was not delegated owns a slot and is not a pure tail, even when
    // its only source reader is a `.ret`; the guard stays.
    const requested_inst: Air.Inst.Index = @enumFromInt(9);
    try sites.call_result_requests.append(gpa, requested_inst);
    try std.testing.expect(callTailShape(&sites, requested_inst) == null);
}
