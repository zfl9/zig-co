//! Session tables in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const BlockParams = @import("./BlockParams.zig");
const BodyTree = @import("./BodyTree.zig");
const CallSite = @import("./CallSite.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const abortCompilation = FailureChannel.abortCompilation;
const requirePresent = FailureChannel.requirePresent;
const Plan = @import("./Plan.zig");
const TagSets = @import("./TagSets.zig");
const TaskAbi = @import("./TaskAbi.zig");
const TypeFacts = @import("./TypeFacts.zig");
const Operands = @import("./Operands.zig");
const PointerFlow = @import("./PointerFlow.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");

/// Tables the storage placement and the emitter read back while a zfn body is lowered: decoded call sites,
/// the values that need a delivery slot, and the function-level storage the prologue rewires.
///
/// They fill in four steps: `build` collects sites and storage from the planned bodies,
/// `decideRetLocation` analyzes the function's `ret_ptr` ret-location root before the frame
/// is laid out, `collectCallResults` asks the emission order's users index who reads each result
/// and records the caller-result delegation, and `Storage.init` turns the remaining requests
/// into slots and decides the cancel tails. The tables are allocated before the frame because the
/// frame sizes what they ask for, and they outlive the frame because the emitter reads them again
/// when it places the reads.
///
/// Phase finality, in the order the pass runs:
///
/// | phase | owner | tables it makes final | still open afterwards |
/// |---|---|---|---|
/// | `build` | `SessionTables.build` | `call_site_of`, `task_ty`, `alloc_insts`, `ret_ptr_insts`, `resume_value_requests`, `zero_width_yields`, `zero_width_calls` | every placement table |
/// | `decideRetLocation` | `SessionTables` / `Session` | `ret_location` (payload carries the value type; final and not rewritten after layout) | the frame slot index in `Storage.ret_slot` and its prologue-built pointer in `Storage.ret_slot_ptr` |
/// | `collectCallResults` | `SessionTables` / `Session` | `call_result_delegated`, `call_result_requests` | the stack/frame slot choice |
/// | `Storage.init` | `Storage` | `alloc_frame`, `ret_slot`, `call_result_stack`, `call_result_frame`, `resume_value_frame`, `cancel_guard_elided` | none of the placement tables |
/// | prologue phases | `BodyPrologue` | `param_frame_field_ptr`, `spill_slot_ptr`, `Storage.ret_slot_ptr`, `alloc_forwarded_loads`, `resume_value_save_readers`, `debug_dropped` | emission |
/// | emission | `Emitter` | read-only, except the call-site argument relink | none |
///
/// The invariants that make the phase split checkable:
///   * `zero_width_calls` and `call_result_requests` are disjoint: a result with no runtime
///     bits takes the value path and never asks for a slot.
///   * `call_result_delegated` and `call_result_requests` are disjoint: a delegated result
///     writes the caller's hidden result location and owns no caller-side slot; every other
///     runtime-bit site is in the request list, even one with no laid-down reader.
///   * `call_result_requests` is a request log, not a final placement: each entry ends in
///     `Storage.call_result_stack` or `SessionTables.call_result_frame`.
///   * `alloc_frame` plus `alloc_stack` partitions `alloc_insts`; `resume_value_frame` plus
///     `resume_value_direct` partitions `resume_value_requests`. Block parameters traverse the spill
///     record in `Plan` rather than a container-slot table here.
const SessionTables = @This();

// --- Shared function context ---
/// Real Task layout of this zfn, read by any lowered body that addresses the task head: call-site
/// invocation and cancel guards, framed or payload-backed yield resume values, and the hidden-region
/// verifier. Bodies with none of those never read it; the collectors that need it refuse a miss.
task_ty: ?Type = null,
// --- Call sites and per-site policies ---
/// Decoded call site per `z_call` instruction; the emitter reads callee, arguments, and frame type from it.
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
/// `call_result_frame` here). No-reader sites are included so the callee always receives a valid
/// result pointer.
call_result_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Frame slot a call result lands in when a read crosses a suspension; the callee writes it and
/// every reader reads it back through the shared load engine.
call_result_frame: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Call sites whose done path is a pure return and whose cleanup has no runtime effect. The
/// cancel guard's two jobs are running that cleanup and cutting an observable tail; with neither
/// present, its taken and skipped arms both reach the shared done exit and the drive tail still
/// translates a set flag to `.canceled`. See `collectCallTails`.
cancel_guard_elided: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
// --- Zero-width suspension results ---
/// Call sites whose result has no runtime bits; the callee receives a typed null result pointer
/// and every reader names the type's one value.
zero_width_calls: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Yield sites whose resume value has no runtime bits; no payload load, save slot, or state
/// access is emitted and every reader names the type's one value.
zero_width_yields: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
// --- Resume values ---
/// Yield sites whose resume value has runtime bits and therefore needs either the direct payload
/// read or a frame slot.
resume_value_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Frame slot a yield's resume value lands in. Only a read that crosses a further suspension
/// needs one: the next resume overwrites the payload the driver wrote, so the resume value save
/// is what outlives it.
resume_value_frame: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Readers of a framed resume value that the save's own payload load serves directly. The save
/// runs at the yield's continuation, so a reader laid down after it without another suspension
/// finds this drive's value still in `.resuming`; the emitter points these readers at the save's
/// payload load when it lays the save. Every other reader stays in the slot-load groups.
resume_value_save_readers: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
// --- Local storage promotion ---
/// The `.alloc` instructions the body tree holds, i.e. the ones Sema wrote inside a body: this
/// list is collected from the body member tables before the frame is laid out. Two kinds of
/// `.alloc` are never here, both because they belong to no body.
///
/// The first is the one this pass appends (`AirWriter.appendAlloc`). It is issued after
/// `collectStorage` runs, and two of those appends are recorded under `Storage`'s per-path
/// stack maps, keyed by the instruction that asked for them: a call-result slot under
/// `call_result_stack`. Loop-switch heads and stack-params merges use synthetic block parameters
/// and own no slot. The `ret_ptr` scratch the
/// prologue issues when the result has no runtime bits is recorded in no map at all: its only
/// reference is the redirect that sends the `ret_ptr`'s uses at the scratch
/// (`BodyPrologue.rewriteStorage`).
///
/// The second is Sema's placeholder for a generic call's runtime argument
/// (`instantiateGenericCall`): when a parameter is neither comptime nor inlined, Sema appends a
/// `.alloc` carrying the argument's type so that later parameters can refer to it, and that
/// instruction sits in no block at all. A body's members are a slice borrowed from its owner's
/// `air_extra` range, so neither kind is reached by the tables walked here. `Storage.promoteAllocs`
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
/// tuple, but it is registered in `Storage.spawn_stack_allocs` rather than this list, so the
/// source-alloc promotion and placement audit still partition exactly the source allocs.
///
/// The promotion decision partitions exactly this list: `alloc_stack` keeps the ones that stay on
/// the stack, `alloc_frame` the ones promoted into the frame. A `contains` answering false here
/// therefore means "this decision does not cover it" rather than "it stayed on the stack".
alloc_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Frame slot a promoted `.alloc` was given. An instruction absent from both this map and
/// `alloc_stack` was never a promotion subject; see `alloc_insts` for the boundary.
alloc_frame: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// User loads the prologue forwarded to the first load of the same `alloc`: the emitter skips each
/// one, because every former reader already names that surviving load. The prologue adds an entry
/// only after the all-uses rewrite has replaced every reference, so a dropped load can never remain
/// an operand.
alloc_forwarded_loads: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
// --- Return result location ---
/// The `.ret_ptr` AIR placeholders whose uses belong to this zfn's own `ret_ptr`/`ret_load`
/// return-result mechanism; `decideRetLocation` analyzes them before `rewriteStorage` redirects
/// their uses.
ret_ptr_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// The `.ret_ptr`/`.ret_load` mechanism's decision for this zfn. `.direct` carries the resolved
/// return value type, `.frame` carries that type and reserves its slot in `Storage.ret_slot`
/// (whose prologue-built pointer lives in `Storage.ret_slot_ptr`), and `.none` carries nothing.
ret_location: RetLocation = .none,
// --- Prologue-built parameter, spill, and debug homes ---
/// The field pointer `rewriteParamReaders` built for a frame parameter's slot, keyed by its `.arg`
/// instruction. A parameter with no emitted reader has no entry: the debug pass does not create a
/// pointer just to name it, so its formal parameter record is skipped.
param_frame_field_ptr: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Every non-absorbed reader group's first-drive field load for a `stack` parameter, in group
/// order. The debug pass registers one value record per site so every first-drive path that loads
/// the field can see the parameter; no anchor here is resume-reachable.
param_stack_load_sites: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(StackParamLoadSite)) = .empty,
/// The prologue slot pointer `emitSpills` built for a spilled definition. A debug value record
/// whose definition is parked across a suspension names this pointer instead of the value.
spill_slot_ptr: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Debug records `emitDebugInfo` decided not to lay down. The emitter skips them; the set is the
/// reason the record is absent, not a second placement decision.
debug_dropped: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,

/// The function's own `.ret_ptr`/`.ret_load` ret-location decision:
///   * `.none` means the body has no runtime-bit composite `ret_ptr` placeholder to place;
///   * `.direct: Type` redirects every `ret_ptr` use to the caller-supplied hidden result location,
///     carrying the resolved return value type used for byte accounting;
///   * `.frame: Type` reserves one `frame.locals` slot of the payload's type through
///     `Storage.ret_slot` and copies it to the hidden location at terminal `.ret_load`;
///     `rewriteStorage` builds the slot pointer into `Storage.ret_slot_ptr` and the emitter
///     loads through it in `emitRet`.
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
                else => false,
            },
            .direct => |ty| switch (other) {
                .direct => |other_ty| ty.toIntern() == other_ty.toIntern(),
                else => false,
            },
            .frame => |ty| switch (other) {
                .frame => |other_ty| ty.toIntern() == other_ty.toIntern(),
                else => false,
            },
        };
    }
};

/// One first-drive load of a stack parameter's tuple field: where it is laid down and the load
/// instruction itself.
pub const StackParamLoadSite = struct {
    anchor: Air.Inst.Index,
    load: Air.Inst.Index,
};

pub fn deinit(self: *SessionTables, gpa: std.mem.Allocator) void {
    var site_it = self.call_site_of.valueIterator();
    while (site_it.next()) |site| {
        site.deinit(gpa);
    }
    self.call_site_of.deinit(gpa);
    self.stack_param_merge_sites.deinit(gpa);
    self.call_result_delegated.deinit(gpa);
    self.call_result_requests.deinit(gpa);
    self.call_result_frame.deinit(gpa);
    self.cancel_guard_elided.deinit(gpa);
    self.zero_width_calls.deinit(gpa);
    self.zero_width_yields.deinit(gpa);
    self.resume_value_requests.deinit(gpa);
    self.resume_value_frame.deinit(gpa);
    var save_readers_it = self.resume_value_save_readers.valueIterator();
    while (save_readers_it.next()) |readers| readers.deinit(gpa);
    self.resume_value_save_readers.deinit(gpa);
    self.alloc_insts.deinit(gpa);
    self.alloc_frame.deinit(gpa);
    self.alloc_forwarded_loads.deinit(gpa);
    self.ret_ptr_insts.deinit(gpa);
    self.param_frame_field_ptr.deinit(gpa);
    var stack_sites_it = self.param_stack_load_sites.valueIterator();
    while (stack_sites_it.next()) |sites| sites.deinit(gpa);
    self.param_stack_load_sites.deinit(gpa);
    self.spill_slot_ptr.deinit(gpa);
    self.debug_dropped.deinit(gpa);
}

/// Mark the call sites whose result has no runtime bits. They stay suspend points, but nothing
/// lays their value down: the emitter hands the child no result pointer and every reader names
/// the type's one value. The question is about the decoded site only, so it stays separate from
/// the body-member scan that collects containers.
fn collectZeroWidthCalls(self: *SessionTables, pt: Zcu.PerThread, sema: *const Sema) Zcu.SemaError!void {
    var call_site_it = self.call_site_of.keyIterator();
    while (call_site_it.next()) |z_inst| {
        // The iterator walks this table's own keys, so a miss is iteration and storage disagreeing.
        const site: CallSite = requirePresent(self.call_site_of.get(z_inst.*), "call-site key without a record: inst={d}", .{@intFromEnum(z_inst.*)});
        if (site.callee_result_ty.hasRuntimeBits(pt.zcu)) continue;
        try self.zero_width_calls.put(sema.gpa, z_inst.*, {});
    }
}

/// What the body holds: every call site (decoded once, because the decode can fail), the
/// stack-parameter merge sites that need a synthetic block parameter, and the task layout their
/// cancel guards read. The delivery policy itself is settled separately, once the emission order's
/// users index exists (`collectCallResults`).
fn collectSites(
    self: *SessionTables,
    pt: Zcu.PerThread,
    sema: *Sema,
    body_tree: *const BodyTree,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    // Decode every call site up front: the emitter needs the callee and the argument types, and
    // the decode itself can fail. The callee result type is the z instruction's own, not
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
            // A body member belongs to one body only, so `put` must never replace a site: that
            // would orphan the previous decoded argument list and leave one body without a record.
            // `put` takes ownership on success, and the inner scope keeps the `errdefer` from
            // firing on a later refusal after a successful insert.
            {
                if (self.call_site_of.contains(inst)) abortCompilation(
                    "a z_call belongs to more than one body: inst={d}",
                    .{@intFromEnum(inst)},
                );
                var site = try CallSite.decode(pt, sema, inst, sink);
                errdefer site.deinit(gpa);
                const has_stack_params = site.param_fact.hasStackParams();
                try self.call_site_of.put(gpa, inst, site);
                if (has_stack_params) try self.stack_param_merge_sites.append(gpa, inst);
            }
        }
    }
    // A call site's done path checks the task's cancel flag, so the flat body needs the real Task
    // layout: without the published head there is no field to read, and an unguarded call site
    // would run the caller's effectful tail after a cancel request.
    self.task_ty = TaskAbi.publishedType(zcu);
    // The lowered bodies below read the task head directly (cancel flag, state union, frame
    // offset). A root zfn reaches no spawn site that would have proved the head against the
    // layout constants, so every lowered body is proved at the one entrance the flat emitter has:
    // the resolve call is the check, and it panics on a head that drifted.
    if (self.task_ty) |task_ty| {
        // A root zfn never passes a spawn site, so this is the body's one head proof.
        // `resolve` resolves the declaration itself before reading field names and types.
        _ = try TaskAbi.Head.resolve(pt, task_ty);
    }
    if (self.call_site_of.count() != 0 and self.task_ty == null) {
        return sink.fail(.decodeAir("task-ty"));
    }
    // The sites with runtime bits are settled later, when the emission order can answer who
    // reads them (`collectCallResults`); the ones without bits take the value path here.
    try self.collectZeroWidthCalls(pt, sema);
}

/// Re-point the call-site copies of every materialized block-parameter value. The AIR walk in
/// `BlockParams.materialize` already rewrote the live instructions; a copied `user_args` entry or
/// `callee_ref` keeps the source container index until this runs.
pub fn relinkBlockParams(self: *SessionTables, block_params: *const BlockParams) void {
    for (0..block_params.entryCount()) |index| {
        if (block_params.kindAt(index) != .container) continue;
        const container = block_params.ownerAt(index);
        const label = block_params.labelAt(index);
        var site_it = self.call_site_of.valueIterator();
        while (site_it.next()) |site| site.relinkValue(container, label.toRef());
    }
}

/// Settle each call result's placement: only a `.ret`/`.ret_safe` that reads the site immediately
/// in the same body and names the same resolved result type delegates delivery to the caller's
/// hidden result location (the `direct` source). Every other runtime-bit site asks for a
/// caller-side slot -- an entry-zone stack slot when every read stays in the segment that produces
/// it, a frame slot when a read crosses a suspension. The question is about laid-down reads, so it
/// runs after `buildEmissionTables` and reads its users index; the result tables are empty until
/// this point.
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
    self: *SessionTables,
    pt: Zcu.PerThread,
    sema: *Sema,
    emission_order: *const EmissionOrder,
    result_ty: Type,
) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    const caller_resolved: ?Type = try TypeFacts.resolveInferredErrorSetUnion(pt, result_ty);
    const caller_has_result = if (caller_resolved) |ty| ty.hasRuntimeBits(zcu) else false;
    var call_site_it = self.call_site_of.keyIterator();
    while (call_site_it.next()) |z_inst| {
        const site: CallSite = requirePresent(self.call_site_of.get(z_inst.*), "call-site key without a record: inst={d}", .{@intFromEnum(z_inst.*)});
        // A result with no runtime bits took the value path in `collectSites`; it has no
        // location to deliver and no slot to ask for.
        if (!site.callee_result_ty.hasRuntimeBits(zcu)) continue;
        var reader_count: u32 = 0;
        var last_reader: ?Air.Inst.Index = null;
        var single_reader_is_ret = false;
        var user_cursor = emission_order.users.cursor(z_inst.*);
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
                break :blk operand_inst == z_inst.*;
            };
        }
        if (reader_count == 1 and single_reader_is_ret and caller_has_result) {
            const reader = requirePresent(last_reader, "a delivery use without a reader: inst={d}", .{@intFromEnum(z_inst.*)});
            if (readerFollowsCallInBody(sema, emission_order, z_inst.*, reader)) {
                if (caller_resolved) |caller_ty| {
                    const callee_resolved: ?Type = try TypeFacts.resolveInferredErrorSetUnion(pt, site.callee_result_ty);
                    if (callee_resolved) |callee_ty| {
                        if (caller_ty.toIntern() == callee_ty.toIntern()) {
                            try self.call_result_delegated.put(gpa, z_inst.*, {});
                            continue;
                        }
                    }
                }
            }
        }
        try self.call_result_requests.append(gpa, z_inst.*);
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
    /// A `ret`/`ret_safe` names the call site directly and the caller-result delegation lets the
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
fn callTailShape(tables: *const SessionTables, site: Air.Inst.Index) ?CallTailShape {
    if (tables.zero_width_calls.contains(site)) return .zero_width_direct_return;
    if (tables.call_result_delegated.contains(site)) return .delegated_direct_return;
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
    tables: *const SessionTables,
    site: Air.Inst.Index,
    shape: CallTailShape,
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
                    !AirView.of(sema).typeOf(operand, &sema.pt.zcu.intern_pool).hasRuntimeBits(sema.pt.zcu);
            },
            .ret_load => return switch (shape) {
                .delegated_direct_return => false,
                .zero_width_direct_return => tables.ret_location == .none,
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
    self: *SessionTables,
    sema: *const Sema,
    body_tree: *const BodyTree,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var site_it = self.call_site_of.keyIterator();
    while (site_it.next()) |site_ptr| {
        const site = site_ptr.*;
        if (body_tree.childBodyId(site, .cleanup_body, .none)) |cleanup_id| {
            if (cleanupBodyHasRuntimeEffect(sema, body_tree, cleanup_id)) continue;
        }
        const shape = callTailShape(self, site) orelse continue;
        if (!callContinuationIsPureReturn(sema, body_tree, self, site, shape)) continue;
        try self.cancel_guard_elided.put(gpa, site, {});
    }
}

/// What the prologue has to rewire: locals and the return pointer are function-level storage,
/// so every `alloc` takes a frame slot and `ret_ptr` becomes the caller's result location. A
/// yield whose resume value has runtime bits is a value like any other, and its body needs the
/// same task layout the cancel guard reads.
fn collectStorage(
    self: *SessionTables,
    pt: Zcu.PerThread,
    sema: *Sema,
    body_tree: *const BodyTree,
    sink: *FailureChannel.FailureSink,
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
                    if (InstView.dataAs(sema, inst, .ty_op).ty.toType().hasRuntimeBits(zcu)) {
                        try self.resume_value_requests.append(gpa, inst);
                    } else {
                        try self.zero_width_yields.put(gpa, inst, {});
                    }
                },
                else => {},
            }
        }
    }
    // A valued yield reads the `.resuming` payload out of the task state, so its body needs the
    // same real Task layout the cancel guard reads; without the registry entry there is no field
    // to read.
    if (self.resume_value_requests.items.len != 0 and self.task_ty == null) {
        return sink.fail(.decodeAir("yield-task-ty"));
    }
}

/// Analyze the function's merged `.ret_ptr` ret-location root for the `ret_ptr`/`ret_load`
/// mechanism. The analysis runs before `Storage.init` and before `rewriteStorage` mutates
/// `ret_ptr` uses, over the raw Sema AIR: every access/observe/derive that can reach a suspension,
/// and every pointer escape, requires the callee's own frame result slot and terminal `.ret_load`
/// copy. A body with no runtime-bit `ret_ptr` returns `.none`; a runtime-bit body whose uses stay
/// in the terminal segment with no escape is `.direct`.
pub fn decideRetLocation(
    self: *SessionTables,
    pt: Zcu.PerThread,
    sema: *Sema,
    body_tree: *const BodyTree,
    block_params: *const BlockParams,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    result_ty: Type,
) Zcu.SemaError!void {
    const subject = result_ty.hasRuntimeBits(pt.zcu) and self.ret_ptr_insts.items.len != 0;
    if (!subject) {
        self.ret_location = .none;
        return;
    }
    self.ret_location = try retLocationDecision(
        pt,
        sema,
        body_tree,
        block_params,
        emission_order,
        graph,
        self.ret_ptr_insts.items,
        result_ty,
    );
}

/// Pure recomputation entry shared with `FrameSignature`: rerun the same `.ret_ptr` flow over a
/// rebuilt emission order and return the `ret_ptr`/`ret_load` ret-location it asks for. `null`
/// means the body carries no runtime-bit `ret_ptr` subject.
pub fn retLocationDecision(
    pt: Zcu.PerThread,
    sema: *Sema,
    body_tree: *const BodyTree,
    block_params: *const BlockParams,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    ret_ptr_insts: []const Air.Inst.Index,
    result_ty: ?Type,
) Zcu.SemaError!RetLocation {
    const ty = result_ty orelse return .none;
    if (!ty.hasRuntimeBits(pt.zcu) or ret_ptr_insts.len == 0) return .none;
    const gpa = sema.gpa;
    var spawn_first_calls = try emission_order.collectSpawnFirstCalls();
    defer spawn_first_calls.deinit(gpa);
    var walker: Operands.ReadOnlyWalker = .{ .sema = sema };
    var result = try PointerFlow.analyze(.{
        .sema = sema,
        .body_tree = body_tree,
        .block_params = block_params,
        .emission_order = emission_order,
        .graph = graph,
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

/// Build the pre-layout tables. The collection passes are separate because they answer different
/// questions; sharing the table keeps the call site from having to carry every collection that
/// they fill. A refusing collector records in the plan's sink and returns
/// `error.ZLoweringFail`, so the `errdefer` below releases the partial tables on that path as
/// well as on an allocation error.
///
/// The cancel-guard decision is not one of these: `Storage.init` runs `collectCallTails` after
/// the call-result policy has settled. The policy itself asks who reads each result, and that
/// answer is the emission order's users index (`collectCallResults`).
pub fn build(plan: *Plan) FailureChannel.Error!SessionTables {
    const pt = plan.pt;
    const sema = plan.sema;
    const body_tree = &plan.body_tree;
    const gpa = sema.gpa;
    var tables: SessionTables = .{};
    errdefer tables.deinit(gpa);
    try tables.collectSites(pt, sema, body_tree, plan.failure_sink);
    try tables.collectStorage(pt, sema, body_tree, plan.failure_sink);
    return tables;
}

test "call tail shape follows the delegation and zero-width markers" {
    const gpa = std.testing.allocator;
    var tables: SessionTables = .{};
    defer tables.deinit(gpa);
    const site: Air.Inst.Index = @enumFromInt(7);

    try std.testing.expect(callTailShape(&tables, site) == null);

    try tables.call_result_delegated.put(gpa, site, {});
    const direct = callTailShape(&tables, site).?;
    try std.testing.expectEqual(CallTailShape.delegated_direct_return, std.meta.activeTag(direct));

    const zero_width_site: Air.Inst.Index = @enumFromInt(13);
    try tables.zero_width_calls.put(gpa, zero_width_site, {});
    const zero_width = callTailShape(&tables, zero_width_site).?;
    try std.testing.expectEqual(CallTailShape.zero_width_direct_return, std.meta.activeTag(zero_width));

    // A runtime-bit site that was not delegated owns a slot and is not a pure tail, even when
    // its only source reader is a `.ret`; the guard stays.
    const requested_site: Air.Inst.Index = @enumFromInt(9);
    try tables.call_result_requests.append(gpa, requested_site);
    try std.testing.expect(callTailShape(&tables, requested_site) == null);
}
