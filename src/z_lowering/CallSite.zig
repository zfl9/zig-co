//! Call site decoding and child frame setup in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Call site decoding and child frame setup
// ==== Call site decoding and child frame setup ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirWriter = @import("./AirWriter.zig");
const FailureOr = @import("./failure.zig").FailureOr;
const FrameLayout = @import("./FrameLayout.zig");
const StoreContext = @import("./AirWriter.zig").StoreContext;
const airViewOf = @import("./air_view.zig").airViewOf;
const decodeAirFailure = @import("./failure.zig").decodeAirFailure;
const decodeCalleeFailure = @import("./failure.zig").decodeCalleeFailure;
const logAllocStore = @import("./AirWriter.zig").logAllocStore;
const naturalPtrType = @import("./air_view.zig").naturalPtrType;
const paramNeedsSlot = @import("./air_view.zig").paramNeedsSlot;
const paramSlotFieldAt = @import("./FrameLayout.zig").paramSlotFieldAt;
const z_hidden_param_count = @import("./TaskHead.zig").z_hidden_param_count;

/// Pick the type of the shared child slot: the wider child frame wins, and equal sizes keep the
/// earlier candidate so the choice stays independent of visit order. Alignment is not decided here --
/// the slot declares the strictest alignment of its candidates, so a smaller frame asking for more is
/// served by where the slot sits, not by a different storage type.
pub fn widerChildFrameType(current: ?Type, candidate: Type, zcu: *const Zcu) Type {
    const ty = current orelse return candidate;
    if (candidate.abiSize(zcu) > ty.abiSize(zcu)) return candidate;
    return ty;
}

/// Decode one call site's z instruction into a `CallSite` record (the callee/argument-count/frame rules the
/// top-level scan enforces). `.failure` means the decoder could not shape a site that the caller
/// reached. Shared by the top-level scan and the catch-join admission so both admit exactly the
/// same call sites. The callee-body query is the
/// upstream read the scan already performs; miss paths append no AIR.
pub fn decodeCallSite(
    pt: Zcu.PerThread,
    sema_mut: *Sema,
    z_inst: Air.Inst.Index,
) Zcu.SemaError!FailureOr(CallSite) {
    const sema: *const Sema = sema_mut;
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(z_inst)] != .z_call) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    const callee_result_ty: Type = datas[@intFromEnum(z_inst)].ty_pl.ty.toType();
    const z_call_payload = airViewOf(sema).extraData(
        Air.ZCall,
        datas[@intFromEnum(z_inst)].ty_pl.payload,
    ).data;
    const inner_call_inst = z_call_payload.inner_call;
    if (tags[@intFromEnum(inner_call_inst)] != .call) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    const call_op = datas[@intFromEnum(inner_call_inst)].pl_op;
    const call_payload = call_op.payload;
    const extra_idx: usize = @intCast(sema.air_extra.items[call_payload]);
    if (extra_idx < z_hidden_param_count) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    const call_arg_refs: []const Air.Inst.Ref =
        @ptrCast(sema.air_extra.items[call_payload + 1 ..][0..extra_idx]);
    const user_arg_refs: []const Air.Inst.Ref = call_arg_refs[0 .. extra_idx - z_hidden_param_count];
    const callee_ref = call_op.operand;
    const callee_value = (sema_mut.resolveValue(callee_ref) catch {
        return .{ .failure = decodeAirFailure("decode") };
    }) orelse {
        return .{ .failure = decodeAirFailure("decode") };
    };
    const interned_index = callee_value.toIntern();
    if (ip.indexToKey(interned_index) != .func) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    const callee_ty = Type.fromInterned(ip.indexToKey(interned_index).func.ty);
    const callee_info = zcu.typeToFunc(callee_ty) orelse {
        return .{ .failure = decodeAirFailure("decode") };
    };
    if (callee_info.comptime_bits != 0) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    if (callee_info.param_types.len < z_hidden_param_count) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    if (user_arg_refs.len != callee_info.param_types.len - z_hidden_param_count) {
        return .{ .failure = decodeAirFailure("decode") };
    }
    var site = CallSite{
        .callee_ref = callee_ref,
        .user_args = .empty,
        .frame_ty = undefined,
        .callee_result_ty = callee_result_ty,
    };
    errdefer site.user_args.deinit(gpa);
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
    pt.ensureFuncBodyUpToDate(interned_index) catch {
        return .{ .failure = decodeCalleeFailure("callee-analysis") };
    };
    // z-dialect: a callee with an inferred error set reports its union unresolved; the body
    // was just ensured above, so the resolved memo must exist (miss = refusal, not guess). The
    // resolved union is not written back: `CallSite.callee_result_ty` is the z instruction's own type,
    // the type identity every AIR use of the call site was built against, and the delivery
    // placements keep the pre-resolution form (an inferred-error-set callee delivers through its
    // slot).
    if (try resolveIesUnion(pt, callee_result_ty) == null) {
        return .{ .failure = decodeCalleeFailure("callee-ies-unresolved") };
    }
    site.frame_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.zfn_frame_types.get(interned_index)) |frame_ty|
            break :blk Type.fromInterned(frame_ty);
        // Reached only when the callee published nothing, which `ensureFuncBodyUpToDate` above has
        // already reduced to two cases: a re-entrant callee (a ring, which Sema rejects) or a failed
        // one (whose key `dropFrameKeys` removed). Both leave the compilation failing before this
        // refusal can reach a user, and the instance key is the only one a frame is published
        // under, so no second lookup could answer for another body.
        return .{ .failure = decodeAirFailure("decode") };
    };
    // The list is filled last: every failure above returns `.failure` rather than an error, so an
    // errdefer cannot cover it, and nothing before this point reads it. Only the user prefix is
    // kept: the hidden trailing parameters are named by position in the ABI, not by the call site,
    // so pairing each argument with its callee parameter type here makes the record exact.
    try site.user_args.ensureTotalCapacity(gpa, @intCast(user_arg_refs.len));
    for (user_arg_refs, callee_info.param_types.get(ip)[0 .. callee_info.param_types.len - z_hidden_param_count]) |arg_ref, param_ty| {
        site.user_args.appendAssumeCapacity(.{ .ref = arg_ref, .param_ty = Type.fromInterned(param_ty) });
    }
    return .{ .ok = site };
}

/// One call argument together with the type that gives it meaning at its site: the callee's declared
/// parameter type, in both call-site records (`zcall` and `@spawn`). Keeping the pair in one record
/// prevents the two parallel lists from drifting apart, and using the declared type rather than the
/// argument's own type makes the frame-slot decision ask the question the callee's body answered.
pub const CallArg = struct {
    ref: Air.Inst.Ref,
    param_ty: Type,
};

/// One admitted `zcall` call-site record as the body tree sees it: the callee ref, the user arguments
/// paired with their parameter types (the hidden trailing parameters are dropped at decode), the
/// child frame type and the callee's user result type. A child frame is persistent and the callee
/// re-drives through its own dispatch, so re-calling it is idempotent.
const CallSite = @This();
callee_ref: Air.Inst.Ref,
user_args: std.ArrayListUnmanaged(CallArg),
frame_ty: Type,
/// The callee's user return type (`UserRet`; void = void callee). A non-void call site's
/// result is delivered through a slot the frame carries (see call_result_slot).
callee_result_ty: Type,

/// Write the child frame's parameter section: one store per declared runtime parameter that needs a
/// slot, in declaration order, and return how many slots were written. Both paths that build a child
/// frame -- the spawn expansion and the emitter's pre-call setup -- come through here, because the
/// count has to be the `.arg` sequence the callee's prologue reads back;
/// `assertFramePrologueSlotsWritten` checks the stores and `paramNeedsSlot` states why a middle
/// parameter can be missing.
///
/// `slot_pos` walks slots while the loop walks declared arguments: a single-valued parameter has no
/// slot and must not shift the ones behind it.
/// `log_context` names the store in the `store-of-alloc` transcript; `null` leaves it silent. The
/// spawn frame passes null because its store writes the argument tuple's field
/// (`struct_field_val`), not a direct `alloc`: the check asks about an alloc operand, and the address
/// travels through the tuple on that path. The emitter passes `.call_param`.
pub fn appendUserParamStores(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    frame_typed: Air.Inst.Ref,
    user_args: []const CallArg,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    log_context: ?StoreContext,
) Zcu.SemaError!usize {
    const gpa = pt.zcu.gpa;
    var slot_pos: usize = 0;
    for (user_args) |arg| {
        if (!try paramNeedsSlot(writer.sema, arg.param_ty)) continue;
        const param_ptr = try writer.appendFieldPtr(
            Air.internedToRef((try naturalPtrType(pt, arg.param_ty)).toIntern()),
            frame_typed,
            paramSlotFieldAt(slot_pos),
        );
        const param_store = try writer.appendStore(param_ptr.toRef(), arg.ref);
        if (log_context) |context| logAllocStore(writer.sema, arg.ref, context);
        try out.appendSlice(gpa, &.{ param_ptr, param_store });
        slot_pos += 1;
    }
    return slot_pos;
}

/// Swap an inferred-error-set union for its resolved concrete union. Reads only the post-body memo
/// (callers run after the owning body is analyzed). `null` means the set is still open -- the caller
/// fails loudly rather than sizing a guess; an allocation failure propagates instead, the way
/// `naturalPtrType` leaves it, so a report of "unresolved" keeps naming the fact it actually saw.
pub fn resolveIesUnion(pt: Zcu.PerThread, ty: Type) std.mem.Allocator.Error!?Type {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    if (ty.zigTypeTag(zcu) != .error_union) return ty;
    const set_idx = ip.errorUnionSet(ty.toIntern());
    if (ip.indexToKey(set_idx) != .inferred_error_set_type) return ty;
    const ies_func = zcu.funcInfo(ip.iesFuncIndex(set_idx));
    const resolved = ies_func.resolvedErrorSetUnordered(ip);
    if (resolved == .none) return null;
    const payload = Type.fromInterned(ip.errorUnionPayload(ty.toIntern()));
    return try pt.errorUnionType(Type.fromInterned(resolved), payload);
}

/// A call site copies its operands into the child frame from the plan, and the emitter reads that
/// copy, so a rewritten operand has to reach it as well. The copy exists because the live argument
/// slice points into `air_extra`, which the emitter itself appends to: a slice held across those
/// appends would dangle. Only the site whose own z instruction the walk just rewrote may take
/// `replacement`: every site places its operand reads where that site stands, so another site's
/// read can sit past a terminator or in another arm, and storing it would leave this setup reading
/// an operand that does not dominate it.
pub fn relinkSiteArgs(
    call_site_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, CallSite),
    z_inst: Air.Inst.Index,
    def: Air.Inst.Index,
    replacement: Air.Inst.Ref,
) void {
    const site = call_site_of.getPtr(z_inst) orelse return;
    for (site.user_args.items) |*arg| {
        const arg_inst = arg.ref.toIndexAllowNone() orelse continue;
        if (arg_inst == def) arg.ref = replacement;
    }
}
