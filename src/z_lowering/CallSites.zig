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
/// guards, and the shared child-frame and StackParams summaries. `build` decodes the sites in the
/// scope gate; `Storage.init` runs `collectCallResults` and then `collectCallTails`; the emitter
/// and placement audit read the final policy.
///
/// The object survives a plan rebuild because its call sites do. The phase finality is:
///
/// | phase | owner | fields it makes final | still open afterwards |
/// |---|---|---|---|
/// | `build` | `CallSites.build` | `call_site_of`, `stack_param_merge_sites`, `zero_width_calls`, `child_slot_summary`, `stack_params_summary` | result and cancel policy |
/// | `collectCallResults` | `Storage.init` (`Storage.Builder.build`) | `call_result_delegated`, `call_result_requests` | the stack/frame slot choice (in `Storage`) |
/// | `collectCallTails` | `Storage.init` (`Storage.Builder.build`) | `cancel_guard_elided` | none of the call-site policies |
///
/// The checkable invariants:
///   * `zero_width_calls` and `call_result_requests` are disjoint: a result with no runtime
///     bits takes the value path and never asks for a slot.
///   * `call_result_delegated` and `call_result_requests` are disjoint: a delegated result
///     writes the caller's hidden result location and owns no caller-side slot; every other
///     runtime-bit site is in the request list, even one with no laid-down reader.
///   * `call_result_requests` is a request log, not a final placement: each entry ends in
///     `Storage.call_result_stack` or `Storage.call_result_frame`.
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
/// Runtime-bit call sites that still own a caller-side result slot (`.stack` in Storage or
/// `Storage.call_result_frame`). No-reader sites are included so the callee always receives a valid
/// result pointer.
call_result_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Call sites whose done path is a pure return and whose cleanup has no runtime effect. The
/// cancel guard's two jobs are running that cleanup and cutting an observable tail; with neither
/// present, its taken and skipped arms both reach the shared done exit and the drive tail still
/// translates a set flag to `.canceled`. See `collectCallTails`.
cancel_guard_elided: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
// --- Zero-width call results ---
/// Call sites whose result has no runtime bits; the callee receives a typed null result pointer
/// and every reader names the type's one value.
zero_width_calls: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
// --- Call-site derived summaries ---
/// The shared child-frame slot requirements summarized over all call sites in `build`.
child_slot_summary: ChildSlotSummary = .{},
/// The shared entry-zone `StackParams` storage shape summarized over all call sites in `build`;
/// null when no site passes a stack tuple.
stack_params_summary: ?StackParamsSummary = null,

/// Pick the type of the shared child slot: the wider child frame wins, and equal sizes keep the
/// incumbent so two same-size candidates cannot flip the chosen storage type mid-iteration. Alignment
/// is not decided here -- the slot declares the strictest alignment of its candidates, so a smaller
/// frame asking for more is served by where the slot sits, not by a different storage type.
fn widerChildFrameType(current: ?Type, candidate: Type, zcu: *const Zcu) Type {
    const ty = current orelse return candidate;
    if (candidate.abiSize(zcu) > ty.abiSize(zcu)) return candidate;
    return ty;
}

/// The shared child-frame slot summary: one child is done before its parent proceeds, so call
/// sites never overlap and a single slot serves them all. Its size is the largest child frame and
/// its alignment the strictest among them; a leaf has no call site, so the slot is absent rather
/// than empty. `Storage.Builder.appendChildSlot` turns this summary into the actual frame slot.
pub const ChildSlotSummary = struct {
    ty: ?Type = null,
    alignment: InternPool.Alignment = .none,

    /// Size the shared slot from the call-site records; a leaf leaves both fields at their defaults.
    fn init(pt: Zcu.PerThread, call_sites: *const CallSites) ChildSlotSummary {
        const zcu = pt.zcu;
        var child: ChildSlotSummary = .{};
        var site_it = call_sites.siteValues();
        while (site_it.next()) |site| {
            child.ty = widerChildFrameType(child.ty, site.frame_ty, zcu);
            child.alignment = child.alignment.max(site.frame_ty.abiAlignment(zcu));
        }
        return child;
    }
};

/// The shared entry-zone `StackParams` storage shape summarized from the call sites: the widest
/// non-empty stack tuple by `abiSize` and the strictest alignment by `abiAlignment`, taken as
/// independent maxima. `null` means no site has stack parameters, so `Storage` allocates no
/// shared storage. `Storage.placeZCallStackParams` turns this summary into the entry-zone alloca.
const StackParamsSummary = struct {
    /// Widest tuple size across the stack-parameter sites.
    size: u64,
    /// Strictest tuple alignment across those sites, floored to 1 for pointer flags.
    alignment: InternPool.Alignment,

    fn init(pt: Zcu.PerThread, call_sites: *const CallSites) Zcu.SemaError!?StackParamsSummary {
        var max_size: u64 = 0;
        var max_align: InternPool.Alignment = .none;
        var found = false;
        var site_it = call_sites.siteValues();
        while (site_it.next()) |site| {
            if (!site.param_fact.hasStackParams()) continue;
            const tuple_ty = site.param_fact.stackParamsType();
            found = true;
            max_size = @max(max_size, try tuple_ty.abiSizeSema(pt));
            max_align = max_align.max(try tuple_ty.abiAlignmentSema(pt));
        }
        if (!found) return null;
        return .{
            .size = max_size,
            .alignment = if (max_align == .none) InternPool.Alignment.@"1" else max_align,
        };
    }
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
    self.cancel_guard_elided.deinit(gpa);
    self.zero_width_calls.deinit(gpa);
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
pub fn childSlotSummary(self: *const CallSites) ChildSlotSummary {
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

/// Number of sites whose delivery is delegated to the caller's hidden result location.
pub fn callResultDelegatedCount(self: *const CallSites) usize {
    return self.call_result_delegated.count();
}

/// Delegated call sites; the map is a set and owns no values.
pub fn callResultDelegatedKeys(self: *const CallSites) std.AutoHashMapUnmanaged(Air.Inst.Index, void).KeyIterator {
    return self.call_result_delegated.keyIterator();
}

/// Call sites whose callee result has no runtime bits.
pub fn zeroWidthCallKeys(self: *const CallSites) std.AutoHashMapUnmanaged(Air.Inst.Index, void).KeyIterator {
    return self.zero_width_calls.keyIterator();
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
fn collectZeroWidthCalls(self: *CallSites, pt: Zcu.PerThread, sema: *const Sema) Zcu.SemaError!void {
    var call_site_it = self.call_site_of.iterator();
    while (call_site_it.next()) |entry| {
        if (entry.value_ptr.callee_result_ty.hasRuntimeBits(pt.zcu)) continue;
        try self.zero_width_calls.put(sema.gpa, entry.key_ptr.*, {});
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

/// Settle each call result's delivery policy: only a `.ret`/`.ret_safe` that reads the site
/// immediately in the same body and names the same resolved result type delegates delivery to the
/// caller's hidden result location (the `direct` source). Every other runtime-bit site asks for a
/// caller-side slot -- an entry-zone stack slot when every read stays in the segment that produces
/// it, a frame slot when a read crosses a suspension. The question is about laid-down reads, so it
/// runs inside `Storage.init` after `prepareEmission` and reads its users index; the result
/// tables are empty until this point. `Storage.Builder.build` calls it before `collectCallTails`
/// and `placeCallResults`.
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
pub fn collectCallResults(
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
        var user_cursor = emission_order.usersOf(z_inst);
        while (user_cursor.next()) |user| {
            // A record the emitter drops is not a laid-down read (`readsNothing`); every other
            // user the index reports counts once, whatever its operand list repeats.
            if (TagSets.readsNothing(AirView.tagOf(sema, user))) continue;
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
                            try self.call_result_delegated.put(gpa, z_inst, {});
                            continue;
                        }
                    }
                }
            }
        }
        try self.call_result_requests.append(gpa, z_inst);
    }
}

/// Whether `reader` is the next laid-down runtime instruction after `site` in the same body. The
/// member chain is the emission order's own body chain (which already follows lowered-try
/// stand-ins); records that lay no runtime instruction down are skipped by the shared tag
/// predicate so the walk agrees with the emitter about what separates two runtime instructions.
/// Reaching another runtime instruction, or the body's end, answers false: a reader in a child
/// body or behind caller code would observe a callee write that the skipped path never performs.
fn readerFollowsCallInBody(
    sema: *const Sema,
    emission_order: *const EmissionOrder,
    site: Air.Inst.Index,
    reader: Air.Inst.Index,
) bool {
    var next_node = emission_order.next_in_body.get(site);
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
fn callTailShape(sites: *const CallSites, site: Air.Inst.Index) ?CallTailShape {
    if (sites.zero_width_calls.contains(site)) return .zero_width_direct_return;
    if (sites.call_result_delegated.contains(site)) return .delegated_direct_return;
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
    site: Air.Inst.Index,
    shape: CallTailShape,
    caller_ret_location_is_none: bool,
) bool {
    const body_id = body_tree.body_of.get(site) orelse return false;
    const body = BodyTree.bodyRefById(sema, body_tree, body_id) orelse return false;
    var cursor = body.cursor();
    var found = false;
    while (cursor.next()) |member| {
        if (member == site) {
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
                    if (operand_inst == site) return true;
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
pub fn collectCallTails(
    self: *CallSites,
    sema: *const Sema,
    body_tree: *const BodyTree,
    caller_ret_location_is_none: bool,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var site_it = self.call_site_of.keyIterator();
    while (site_it.next()) |site_ptr| {
        const site = site_ptr.*;
        if (body_tree.childBodyId(site, .cleanup_body, .none)) |cleanup_id| {
            if (cleanupBodyHasRuntimeEffect(sema, body_tree, cleanup_id)) continue;
        }
        const shape = callTailShape(self, site) orelse continue;
        if (!callContinuationIsPureReturn(sema, body_tree, site, shape, caller_ret_location_is_none)) continue;
        try self.cancel_guard_elided.put(gpa, site, {});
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
    try sites.collectZeroWidthCalls(pt, sema);
    sites.child_slot_summary = ChildSlotSummary.init(pt, &sites);
    sites.stack_params_summary = try StackParamsSummary.init(pt, &sites);
    return sites;
}

test "call tail shape follows the delegation and zero-width markers" {
    const gpa = std.testing.allocator;
    var sites: CallSites = .{};
    defer sites.deinit(gpa);
    const site: Air.Inst.Index = @enumFromInt(7);

    try std.testing.expect(callTailShape(&sites, site) == null);

    try sites.call_result_delegated.put(gpa, site, {});
    const direct = callTailShape(&sites, site).?;
    try std.testing.expectEqual(CallTailShape.delegated_direct_return, std.meta.activeTag(direct));

    const zero_width_site: Air.Inst.Index = @enumFromInt(13);
    try sites.zero_width_calls.put(gpa, zero_width_site, {});
    const zero_width = callTailShape(&sites, zero_width_site).?;
    try std.testing.expectEqual(CallTailShape.zero_width_direct_return, std.meta.activeTag(zero_width));

    // A runtime-bit site that was not delegated owns a slot and is not a pure tail, even when
    // its only source reader is a `.ret`; the guard stays.
    const requested_site: Air.Inst.Index = @enumFromInt(9);
    try sites.call_result_requests.append(gpa, requested_site);
    try std.testing.expect(callTailShape(&sites, requested_site) == null);
}
