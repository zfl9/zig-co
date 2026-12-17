//! Call site decoding and child frame setup in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const ZFnParamFact = Zcu.ZFnParamFact;
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const InstView = @import("./InstView.zig");
const ZFnAbi = @import("./ZFnAbi.zig");
const TypeFacts = @import("./TypeFacts.zig");
const StoreContext = AirWriter.StoreContext;
const abortCompilation = FailureChannel.abortCompilation;

/// One admitted `zcall` call-site record as the body tree sees it: the callee ref, the user arguments
/// paired with their parameter types (the hidden trailing parameters are dropped at decode), the
/// child frame type and the callee's user result type. A child frame is persistent: re-driving the
/// same site re-enters through its continuation via dispatch, without repeating the call setup.
const CallSite = @This();

callee_ref: Air.Inst.Ref,
user_args: std.ArrayListUnmanaged(CallArg),
frame_ty: Type,
/// The callee's published parameter facts, copied at decode time so the site does not depend on
/// the Zcu table's later lifetime.
param_fact: ZFnParamFact = .{},
/// The callee's user return type (`UserRet`; void = void callee). Result placement is settled
/// later by `PlanTables`/`SlotLayout`; this field only carries the type identity the site was built
/// against.
callee_result_ty: Type,
/// Whether the callee's lowered body writes its result pointer only after its last reachable
/// suspension. A callee that may write early needs a frame result slot and cannot delegate to a
/// caller result location whose storage is a stack alloca or another reissued location.
callee_result_writes_terminal: bool = false,

/// One call argument together with the type that gives it meaning at its site: the callee's declared
/// parameter type and its published passing mode, in both call-site records (`zcall` and `@spawn`).
/// Keeping the pair in one record prevents the parallel lists from drifting apart, and using the
/// declared type rather than the argument's own type makes the slot decision ask the question the
/// callee's body answered.
pub const CallArg = struct {
    ref: Air.Inst.Ref,
    param_ty: Type,
    passing_mode: ZFnParamFact.PassingMode,
};

pub fn deinit(self: *CallSite, gpa: std.mem.Allocator) void {
    self.user_args.deinit(gpa);
    self.param_fact.deinit(gpa);
}

/// Decode one call site's z instruction into a `CallSite` record, applying the callee,
/// argument-count and frame rules the caller relies on. `PlanTables.collectSites` calls this once
/// for every `.z_call` body member, including catch-join bodies; there is no separate catch-join
/// decoder. A refusal means the decoder could not shape a site the scan reached; it is recorded in
/// `sink` and returns `error.ZLoweringFail`. The callee-body query is the upstream read the scan
/// already performs; miss paths append no AIR.
pub fn decode(
    pt: Zcu.PerThread,
    sema_mut: *Sema,
    z_inst: Air.Inst.Index,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!CallSite {
    const sema: *const Sema = sema_mut;
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    if (AirView.tagOf(sema, z_inst) != .z_call) {
        return sink.refuse(FailureChannel.decodeAirFailure("decode"));
    }
    // The `z_call` header holds no operand reference (an inner `.call` index, a count and the
    // cleanup range), so the decoded payload is read only for the index.
    const inner_call_inst = InstView.payloadAs(sema, z_inst, .ty_pl_z_call).inner_call;
    const callee_result_ty: Type = InstView.dataAs(sema, z_inst, .ty_pl).ty.toType();
    if (AirView.tagOf(sema, inner_call_inst) != .call) {
        return sink.refuse(FailureChannel.decodeAirFailure("decode"));
    }
    // The window decode proves the argument table fits, so only its count needs a rule here.
    const call = InstView.payloadAs(sema, inner_call_inst, .pl_op_call_args);
    const extra_idx: usize = call.args.len;
    if (extra_idx < ZFnAbi.z_hidden_param_count) {
        return sink.refuse(FailureChannel.decodeAirFailure("decode"));
    }
    // The argument table is read after the callee is brought up to date below, not here: that call
    // re-enters Sema (`ensureFuncBodyUpToDate`), and a slice of `air_extra` held across it would be
    // valid only because the callee owns its own tables -- a premise this file does not establish.
    const user_arg_len = extra_idx - ZFnAbi.z_hidden_param_count;
    const callee_ref = call.operand;
    // A failed resolveValue already left its diagnostic; that is a refusal of this read. OOM is
    // transport, never a refusal, so it keeps its own tag. A comptime exit cannot be raised here:
    // this pass runs on the runtime body, and every way into a z body refuses a comptime block
    // before the callee is analyzed (`TypeFacts.singleValueRef` states the same premise), so the
    // message names the broken invariant instead of inventing a refusal.
    const callee_value = (sema_mut.resolveValue(callee_ref) catch |err| switch (err) {
        error.AnalysisFail => return sink.refuse(FailureChannel.decodeAirFailure("decode")),
        error.OutOfMemory => return error.OutOfMemory,
        error.ComptimeReturn, error.ComptimeBreak => abortCompilation(
            "resolveValue reached a comptime frame while decoding a zcall site",
            .{},
        ),
    }) orelse return sink.refuse(FailureChannel.decodeAirFailure("decode"));
    const interned_index = callee_value.toIntern();
    const callee_key = ip.indexToKey(interned_index);
    if (callee_key != .func) {
        return sink.refuse(FailureChannel.decodeAirFailure("decode"));
    }
    const callee_ty = Type.fromInterned(callee_key.func.ty);
    const callee_info = zcu.typeToFunc(callee_ty) orelse return sink.refuse(FailureChannel.decodeAirFailure("decode"));
    if (callee_info.comptime_bits != 0) {
        return sink.refuse(FailureChannel.decodeAirFailure("decode"));
    }
    if (callee_info.param_types.len < ZFnAbi.z_hidden_param_count) {
        return sink.refuse(FailureChannel.decodeAirFailure("decode"));
    }
    if (user_arg_len != callee_info.param_types.len - ZFnAbi.z_hidden_param_count) {
        return sink.refuse(FailureChannel.decodeAirFailure("decode"));
    }
    var site: CallSite = .{
        .callee_ref = callee_ref,
        .user_args = .empty,
        .frame_ty = undefined,
        .callee_result_ty = callee_result_ty,
    };
    // A refusal returns `error.ZLoweringFail`, so this release covers every path out of the copies
    // below, the allocation errors included.
    errdefer site.deinit(gpa);
    // A call site's child frame is embedded in this frame, so the callee has to be lowered before the
    // slot can be sized. `is_analyzed` makes this return for a callee that is already being
    // analyzed, which means the request is re-entrant: the callee is a body further up this thread's
    // own analysis stack, so the edges leading here are call sites and the callee closes a `zcall`
    // ring. Sema rejects that ring at the call that closes it, and the miss below is the honest
    // answer for it -- a ring has no bottom whose frame could be published. Analysis is
    // single-threaded, so "already analyzed" never means "being lowered on another thread".
    // The wait runs with the mutex free (its own contract), so it is taken again for the lookup.
    //
    // A callee that failed leaves its own diagnostic in `failed_analysis`, and `lowerFnBody` reports
    // no second message once the compilation is failing -- it returns the failure so this body is
    // recorded as a transitive failure and kept out of codegen. So this refusal can only reach the
    // diagnostic when nothing else failed, which is the case no source change can reach.
    pt.ensureFuncBodyUpToDate(interned_index) catch |err| switch (err) {
        error.AnalysisFail => return sink.refuse(FailureChannel.decodeCalleeFailure("callee-analysis")),
        error.OutOfMemory => return error.OutOfMemory,
    };
    // z-dialect: a callee with an inferred error set reports its union unresolved; the body
    // was just ensured above, so the resolved memo must exist (miss = refusal, not guess). The
    // resolved union is not written back: `CallSite.callee_result_ty` is the z instruction's own type,
    // the type identity every AIR use of the call site was built against, and the delivery
    // placements keep the pre-resolution form (an inferred-error-set callee delivers through its
    // slot).
    if (try TypeFacts.resolveInferredErrorSetUnion(pt, callee_result_ty) == null) {
        return sink.refuse(FailureChannel.decodeCalleeFailure("callee-ies-unresolved"));
    }
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const frame_ty = zcu.zfn_frame_types.get(interned_index) orelse {
            // Reached only when the callee published nothing, which `ensureFuncBodyUpToDate` above
            // has already reduced to two cases: a re-entrant callee (a ring, which Sema rejects) or
            // a failed one (whose entries the pipeline's `dropPublication` removed). Both leave the
            // compilation failing before this refusal can reach a user, and the instance key is the
            // only one a frame is published under, so no second lookup could answer for another
            // body.
            return sink.refuse(FailureChannel.decodeAirFailure("decode"));
        };
        site.frame_ty = Type.fromInterned(frame_ty);
        site.callee_result_writes_terminal = zcu.zfn_result_writes_terminal.get(interned_index) orelse false;
        const param_fact = zcu.zfn_param_facts.get(interned_index) orelse
            return sink.refuse(FailureChannel.decodeAirFailure("decode"));
        site.param_fact = try param_fact.dupe(gpa);
    }
    if (site.param_fact.passing_modes.len != user_arg_len) {
        return sink.refuse(FailureChannel.decodeAirFailure("decode"));
    }
    // The argument list is filled last because nothing before this point reads it; if a refusal or
    // an allocation error follows, the `errdefer` above releases it. The cursor re-derives the table
    // for each word, so no slice taken before the last Sema re-entry above outlives it. Only the
    // user prefix is kept: the hidden trailing parameters are named by position in the ABI, not by
    // the call site, so pairing each argument with its callee parameter type here makes the record
    // exact.
    try site.user_args.ensureTotalCapacity(gpa, @intCast(user_arg_len));
    const user_param_types = callee_info.param_types.get(ip)[0 .. callee_info.param_types.len - ZFnAbi.z_hidden_param_count];
    for (user_param_types, 0..) |param_ty, arg_idx| {
        const arg_ref = InstView.windowAt(Air.Inst.Ref, call.args, @intCast(arg_idx));
        site.user_args.appendAssumeCapacity(.{
            .ref = arg_ref,
            .param_ty = Type.fromInterned(param_ty),
            .passing_mode = site.param_fact.passing_modes[arg_idx],
        });
    }
    return site;
}

/// Write a frame's parameter section: spawn writes the root frame and the emitter writes a child
/// frame. One store per declared runtime parameter that needs a
/// slot, in declaration order, and return how many slots were written. Spawn's root frame and the
/// emitter's child frame come through here, because the
/// count has to be the `.arg` sequence the callee's prologue reads back;
/// `assertPrologueSlotsWritten` checks the stores and `paramNeedsSlot` states why a middle
/// parameter can be missing.
///
/// `slot_pos` walks slots while the loop walks declared arguments: a single-valued parameter has no
/// slot and must not shift the ones behind it.
/// `log_context` names the store in the `store-of-alloc` transcript; `null` leaves it silent.
/// `logAllocStore` checks the stored value (`arg.ref`), not the destination pointer. Sema unpacks
/// `@spawn` arguments from their tuple in `Sema.tupleFieldValByIndex`, so that value is a
/// `struct_field_val` rather than an `alloc` and no context could make the log fire there; the
/// spawn path therefore passes null. The emitter passes `.call_param` for sites whose argument can
/// still be an `alloc`.
pub fn appendUserParamStores(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    frame_ptr_ref: Air.Inst.Ref,
    user_args: []const CallArg,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    log_context: ?StoreContext,
) Zcu.SemaError!usize {
    const gpa = pt.zcu.gpa;
    var slot_pos: usize = 0;
    for (user_args) |arg| {
        switch (arg.passing_mode) {
            .none, .stack => continue,
            .frame => {},
        }
        const param_ptr = try writer.appendStructFieldPtr(
            Air.internedToRef((try TypeFacts.naturalPtrType(pt, arg.param_ty)).toIntern()),
            frame_ptr_ref,
            FrameLayout.paramSlotFieldAt(slot_pos),
        );
        const param_store = try writer.appendStore(param_ptr.toRef(), arg.ref);
        if (log_context) |context| AirWriter.logAllocStore(writer.sema, arg.ref, context);
        try out.appendSlice(gpa, &.{ param_ptr, param_store });
        slot_pos += 1;
    }
    return slot_pos;
}

/// Write the `stack` arguments into the callee's `StackParams` tuple through `tuple_ptr_ref` (a
/// pointer to that tuple in caller-side per-drive storage), in declaration order, and return how
/// many fields were written. `tuple_ty` is the callee's published tuple type; its field count must
/// match the `stack` arguments. The companion coverage check reads the same stores back.
pub fn appendStackParamStores(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    tuple_ptr_ref: Air.Inst.Ref,
    tuple_ty: Type,
    user_args: []const CallArg,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    log_context: ?StoreContext,
) Zcu.SemaError!usize {
    const gpa = pt.zcu.gpa;
    var field_pos: usize = 0;
    for (user_args) |arg| {
        switch (arg.passing_mode) {
            .stack => {},
            .none, .frame => continue,
        }
        const field_ptr = try writer.appendStructFieldPtr(
            Air.internedToRef((try TypeFacts.naturalPtrType(pt, arg.param_ty)).toIntern()),
            tuple_ptr_ref,
            field_pos,
        );
        const field_store = try writer.appendStore(field_ptr.toRef(), arg.ref);
        if (log_context) |context| AirWriter.logAllocStore(writer.sema, arg.ref, context);
        try out.appendSlice(gpa, &.{ field_ptr, field_store });
        field_pos += 1;
    }
    const tuple_fields = tuple_ty.structFieldCount(pt.zcu);
    if (field_pos != tuple_fields) {
        abortCompilation("StackParams tuple has {d} fields but {d} stack arguments were written", .{
            tuple_fields, field_pos,
        });
    }
    return field_pos;
}

/// A call site copies its operands into the child frame from the plan, and the emitter reads that
/// copy, so a rewritten operand has to reach it as well. The copy exists because the live argument
/// slice points into `air_extra`, which the emitter itself appends to: a slice held across those
/// appends would dangle. The caller selects the one site whose z instruction the walk just rewrote;
/// another site's read can sit past a terminator or in another arm, and storing it there would leave
/// this setup reading an operand that does not dominate it.
pub fn relinkArg(self: *CallSite, def: Air.Inst.Index, replacement: Air.Inst.Ref) void {
    for (self.user_args.items) |*arg| {
        const arg_inst = arg.ref.toIndexAllowNone() orelse continue;
        if (arg_inst == def) arg.ref = replacement;
    }
}
