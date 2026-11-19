//! Drive input decode and expansion in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Drive input decode and expansion
// ==== Drive input decode and expansion ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirWriter = @import("./AirWriter.zig");
const DriveStatusIndex = @import("./TaskHead.zig").DriveStatusIndex;
const Failure = @import("./failure.zig").Failure;
const FailureOr = @import("./failure.zig").FailureOr;
const InstLoc = @import("./InstLoc.zig");
const TaskHead = @import("./TaskHead.zig");
const TaskHeadLayout = @import("./TaskHead.zig").TaskHeadLayout;
const TaskStateIndex = @import("./TaskHead.zig").TaskStateIndex;
const abiSizeOrFail = @import("./air_view.zig").abiSizeOrFail;
const airViewOf = @import("./air_view.zig").airViewOf;
const assertLoweredAir = @import("./air_checks.zig").assertLoweredAir;
const dataOf = @import("./air_view.zig").dataOf;
const decodeDriveFailure = @import("./failure.zig").decodeDriveFailure;
const emitTerminalSequence = @import("./TaskHead.zig").emitTerminalSequence;
const enumFieldRef = @import("./air_view.zig").enumFieldRef;
const findNextExpansionInst = @import("./InstLoc.zig").findNextExpansionInst;
const locateInstBody = @import("./InstLoc.zig").locateInstBody;
const log = @import("./failure.zig").log;
const naturalPtrType = @import("./air_view.zig").naturalPtrType;
const publishedDriveStatusType = @import("./TaskHead.zig").publishedDriveStatusType;
const replaceZInstWithNoOp = @import("./InstLoc.zig").replaceZInstWithNoOp;
const setBlockBody = @import("./air_view.zig").setBlockBody;
const spliceAtLoc = @import("./InstLoc.zig").spliceAtLoc;
const tagOf = @import("./air_view.zig").tagOf;

/// Expand the body's z_resume/z_cancel z instructions one by one, wherever the search reaches them: the
/// main body, block/loop bodies, both cond arms, every switch case and its else body, and the
/// cancel cleanups -- the one body kind no container references (a defer's clone, so only a zfn
/// body has one). The drive itself is driver-side work, so this runs for both body kinds: the
/// driver expansion handles every function's drives, and a zfn body reaches its own sites and
/// cleanups the same way a plain body does (cancel sets canceling + skips already-set branches).
/// The task operand only has to be a `*@Task()` value: the lowered zfn address is read back
/// from the task head (the spawn expansion stored it there), so the spawn may live in any
/// function and the operand may arrive from a local, a container or a parameter.
/// Each z instruction is independent: a step that fails leaves that instruction unexpanded, and
/// an unlowered z instruction is then named when the body fails -- the unlowered tag on a plain
/// body, the returned failure on a zfn body. The backend's `failZUnlowered` arm is a backstop
/// neither path reaches.
pub fn expandDrive(pt: Zcu.PerThread, sema: *Sema) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    var failed_expansions: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer failed_expansions.deinit(gpa);
    var first_failure: ?Failure = null;
    while (true) {
        // Each round rewrites the AIR, and the next round's search reads it. Checking here,
        // rather than once at the end, means a rewrite that left a body pointing outside
        // itself is reported instead of being walked.
        assertLoweredAir(sema);
        // Live read per round (each round rewrites the AIR; a bound slice would dangle
        // past the first expansion - use_after_growth).
        const target = findNextExpansionInst(sema, .drive, &failed_expansions);
        const z_inst = target orelse break;
        const is_cancel = tagOf(sema, z_inst) == .z_cancel;
        const outcome = if (is_cancel) try expandCancelOne(pt, sema, z_inst) else try expandResumeOne(pt, sema, z_inst);
        if (outcome.failureOrNull()) |failure| {
            if (first_failure == null) first_failure = failure;
            try failed_expansions.put(gpa, z_inst, {});
        }
    }
    if (failed_expansions.count() != 0) {
        log.debug("drive-expansion-failures: failed_expansions={d}", .{failed_expansions.count()});
    }
    if (first_failure) |failure| return .{ .failure = failure };
    return .{ .ok = {} };
}

/// resume/cancel share drive decode results (all owned/value copies).
const DriveInputs = struct {
    task_ref: Air.Inst.Ref,
    arg_ref: Air.Inst.Ref,
    state_union_ty: Type,
    state_tag_ty: Type,
    result_ty: Type, // The root zfn's UserRet payload (what `.done` carries).
    entry_ty: Type, // Erased lowered zfn entry pointer (task `entry` field, spawn-written)
    ctx_ty: Type, // ctx type (head field 0); void when the root declares no ZTaskContext.
    inst_loc: InstLoc, // Body nesting (body/cond arm) and position of the drive z instruction.
};

/// Decode the drive inputs (shared by resume/cancel; z instruction void + Bin{t,arg}). A failure
/// carries the refusing origin; the caller leaves the z instruction unexpanded and keeps the
/// baseline.
/// Convention: decode time read-only (appends may reallocate).
pub fn decodeDriveInputs(
    pt: Zcu.PerThread,
    sema: *Sema,
    z_inst: Air.Inst.Index,
) Zcu.SemaError!FailureOr(DriveInputs) {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const view = airViewOf(sema);
    // Decode reads stay live per use (tagOf/dataOf re-derive the slice; no bound
    // slice spans statements here - use_after_growth).

    // -- decode time (read-only, no appends) --
    // z instruction: void; Bin{t, arg} (Sema already coerced arg to ResumeArg).
    const drive_inputs = airViewOf(sema).extraData(Air.Bin, dataOf(sema, z_inst).ty_pl.payload).data;
    const task_ref = drive_inputs.lhs;
    const arg_ref = drive_inputs.rhs;
    // The operand's own type carries the whole driver input set (Sema types it
    // `*@Task()`): the task type names the frame offset, the state union (tag + result
    // payload) and the reserved entry field that the spawn expansion filled with the
    // erased lowered zfn address. Nothing else needs to be in scope, so a task may arrive from a
    // local, a container element or a parameter (the same `@Task()` type is shared by
    // every zfn of a given signature, hence the entry rather than a type lookup).
    const task_ptr_ty = view.typeOf(task_ref, ip);
    if (task_ptr_ty.zigTypeTag(zcu) != .pointer) {
        return .{ .failure = decodeDriveFailure("drive-task-not-ptr", "z_inst={d} type_tag={s}", .{
            @intFromEnum(z_inst), @tagName(task_ptr_ty.zigTypeTag(zcu)),
        }) };
    }
    const task_ty = task_ptr_ty.childType(zcu);
    // Measure Task: the head fields are resolved by name and proved to match the layout
    // constants the emitter encodes (state union variant order included), so the indices read
    // below are known to name the fields they claim.
    try task_ty.resolveFields(pt);
    // The type's layout still has to be resolved here even though the frame offset comes from
    // the head: the cancel path takes a byte-aligned pointer to the state union, which asks for
    // that union's alignment, and resolving the layout is what supplies it.
    try task_ty.resolveLayout(pt);
    const head = try TaskHead.resolve(pt, task_ty);
    const state_union_ty = head.state_union_ty;
    const state_tag_ty = head.state_tag_ty;
    const result_ty = head.result_ty;
    const entry_ty = head.entry_ty;
    // Locate z instruction membership (main top level + block/loop nesting; decode-time
    // read-only, positions authoritative).
    const inst_loc = locateInstBody(sema, z_inst) orelse {
        return .{ .failure = decodeDriveFailure("drive-inst-loc", "z_inst={d} task_ref={d}", .{
            @intFromEnum(z_inst), @intFromEnum(task_ref),
        }) };
    };
    return .{ .ok = .{
        .task_ref = task_ref,
        .arg_ref = arg_ref,
        .state_union_ty = state_union_ty,
        .state_tag_ty = state_tag_ty,
        .result_ty = result_ty,
        .entry_ty = entry_ty,
        .ctx_ty = task_ty.fieldType(TaskHeadLayout.ctx, zcu),
        .inst_loc = inst_loc,
    } };
}

/// Build the drive (shared by resume/cancel): state set to .resuming + arg into slot +
/// frame/result derivation + drive call + yielded/done native if. Return exp (the
/// caller handles splice + z instruction). All inputs value-copied through DriveInputs (the
/// entry type rides along; the entry itself is loaded at emission time).
/// Shape failures (theoretically unreachable, decode already verified) carry the failure from
/// `driveStatusType`.
///
/// The sequence is built in steps, and each step owns the instructions it creates: it appends them
/// to the list it is handed, so "this instruction belongs to the drive" is a property of the step
/// rather than of a line someone remembered to add. The list matters to both callers and they would
/// break differently without a member: `spliceAtLoc` places it after the z instruction, while
/// the cancel path hands the list over as an arm body, where a missing instruction simply does not
/// execute. `emitTerminalSequence` is the one step whose instructions stay out of the list -- they
/// live in the arms of the block it is handed -- and it documents that rule itself.
pub fn emitDriveSequence(
    pt: Zcu.PerThread,
    sema: *Sema,
    drive_inputs: *const DriveInputs,
) Zcu.SemaError!FailureOr(std.ArrayListUnmanaged(Air.Inst.Index)) {
    // Read-only, and before a single instruction exists: a failure leaves the AIR untouched, so the
    // caller can leave the z instruction unexpanded and keep the baseline body.
    const drive_status_ty = switch (driveStatusType(pt.zcu, drive_inputs.task_ref)) {
        .ok => |ty| ty,
        .failure => |failure| return .{ .failure = failure },
    };
    const gpa = pt.zcu.gpa;
    var writer = AirWriter{ .sema = sema };
    var sequence: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    const state_ptr_inst = try emitDriveGuard(&writer, pt, &sequence, drive_inputs);
    try emitDriveResumeStore(&writer, pt, &sequence, drive_inputs, state_ptr_inst);
    const operands = try emitDriveCalleeOperands(&writer, pt, &sequence, drive_inputs, state_ptr_inst);
    const drive_call_inst = try emitDriveCall(&writer, pt, &sequence, drive_inputs, operands);
    // Dispatch on what the drive returned: a Sema native-if, where both arms branch to the block
    // that closes the sequence and `emitTerminalSequence` owns the arm shapes.
    const drive_yielded_ref = try enumFieldRef(pt, drive_status_ty, DriveStatusIndex.yielded);
    const is_yielded_inst = try writer.appendCmpEq(drive_call_inst.toRef(), drive_yielded_ref);
    try sequence.append(gpa, is_yielded_inst);
    const outer_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type,
        .payload = 0,
    } } });
    try sequence.append(gpa, outer_block_inst);
    try emitTerminalSequence(sema, pt, &writer, drive_inputs.state_tag_ty, .{
        .outer_block_inst = outer_block_inst,
        .is_yielded_inst = is_yielded_inst,
        .state_ptr_inst = state_ptr_inst,
        .task_ref = drive_inputs.task_ref,
        .ctx_ty = drive_inputs.ctx_ty,
        .checks_canceling = true,
    });
    // Hand the drive's products to the caller (exp ownership transfers, never deinit).
    return .{ .ok = sequence };
}

/// DriveStatus return type a drive compares against, or the failure when this body cannot build a
/// drive.
///
/// `publishedDriveStatusType` owns the gate and its mutex; this route adds only the origin. The value
/// is read once and carried: the slot is per compilation and another function's lowering may set
/// it, so a second read late in the build could name a different zfn.
fn driveStatusType(zcu: *Zcu, task_ref: Air.Inst.Ref) FailureOr(Type) {
    const ty = publishedDriveStatusType(zcu) orelse {
        // A drive only ever sees a task value after a spawn resolved its zfn, and that rewrite
        // sets the flow type first, so a miss would mean the front end changed that order.
        return .{ .failure = decodeDriveFailure("drive-status-missing", "task_ref={d}", .{@intFromEnum(task_ref)}) };
    };
    return .{ .ok = ty };
}

/// Drive guard: a drive proceeds only from `.yielded` (resume and cancel agree; the cancel path's
/// already-set skip branches live in `expandCancelOne`). Every other state -- `.spawning`,
/// `.resuming`, `.done`, `.canceled` -- traps the way a source-level `unreachable` does.
///
/// Returns the task's state field pointer, which the rest of the sequence and the terminal emitter
/// write through: the address is fixed once the spawn allocated the task, and the drive side knows
/// the `Task` type from its own decode, so no side table is involved.
///
/// Membership: the field pointer, its load, the tag read and the wrapping `block` join `out`. The
/// panic call, the sealing `unreach`, the join branch and the dual-arm branch do not -- they are
/// reachable through that block's body, and rooting them here as well would duplicate them into a
/// second body and strand the arms.
///
/// The panic is a `call` the pass builds, followed by `unreach`, never a bare `unreach`. At the LLVM
/// layer a bare `unreach` is a single `unreachable` instruction with no call, and LLVM keeps a panic
/// path only after seeing `call panic; unreachable`; a block holding nothing but the terminator may
/// be pruned as unreachable (the guard probes prove this by passing: a terminal re-drive landing in
/// such a block is silently skipped). Isomorphic with `Sema.zirUnreachable`, which picks
/// `safetyPanic(.reached_unreachable)` when `wantSafety` is set; the mode answer that decides it
/// comes from `Sema.wantSafetyByMode`, and the call below says what the pass cannot honor.
fn emitDriveGuard(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    drive_inputs: *const DriveInputs,
) Zcu.SemaError!Air.Inst.Index {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const sema = writer.sema;
    const gpa = zcu.gpa;
    // The guard traps the way a source-level `unreachable` does, so it asks the same mode question
    // every other safety decision asks: `Sema.wantSafetyByMode` owns the answer. The pass cannot
    // take the finer-grained route -- a `Block` carries `@setRuntimeSafety` and the comptime
    // short-circuit, and the pass has neither, so a drive inside a `@setRuntimeSafety(false)` scope
    // is still guarded.
    const want_safety = Sema.wantSafetyByMode(zcu.optimizeMode());
    const state_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(drive_inputs.state_union_ty)).toIntern()),
        drive_inputs.task_ref,
        TaskHeadLayout.state,
    );
    try out.append(gpa, state_ptr_inst);
    const guard_state_value = try writer.appendLoad(
        Air.internedToRef(drive_inputs.state_union_ty.toIntern()),
        state_ptr_inst.toRef(),
    );
    try out.append(gpa, guard_state_value);
    const guard_tag_inst = try writer.appendInst(.{ .tag = .get_union_tag, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(drive_inputs.state_tag_ty.toIntern()),
        .operand = guard_state_value.toRef(),
    } } });
    try out.append(gpa, guard_tag_inst);
    const yielded_tag = try enumFieldRef(pt, drive_inputs.state_tag_ty, TaskStateIndex.yielded);
    const guard_is_yielded = try writer.appendCmpEq(guard_tag_inst.toRef(), yielded_tag);
    try out.append(gpa, guard_is_yielded);
    const guard_block = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type,
        .payload = 0,
    } } });
    // The panic entry comes straight from builtin: the pass layer calls
    // `ensureMemoizedStateUpToDate` itself, which is the inner half of `Sema.getPanicIdFunc`, and
    // the `declareDependency` half is a no-op off-incremental. The call carries zero arguments,
    // through the same builder the drive call uses.
    const guard_panic_call: ?Air.Inst.Index = blk: {
        if (!want_safety) break :blk null;
        if (!zcu.backendSupportsFeature(.panic_fn)) break :blk null;
        try pt.ensureMemoizedStateUpToDate(.panic);
        const panic_fn_idx = zcu.builtin_decl_values.get(.@"panic.reachedUnreachable");
        if (panic_fn_idx == .none) break :blk null;
        switch (sema.owner.unwrap()) {
            .func => |owner_func| ip.funcSetHasErrorTrace(owner_func, true),
            else => {},
        }
        try zcu.ensureFuncBodyAnalysisQueued(ip.unwrapCoercedFunc(panic_fn_idx));
        break :blk try writer.appendCall(Air.internedToRef(panic_fn_idx), &.{});
    };
    const guard_unreach_inst = try writer.appendInst(.{ .tag = .unreach, .data = .{ .no_op = {} } });
    const guard_join_br = try writer.appendBr(guard_block, .void_value);
    const guard_cond_br = if (guard_panic_call) |panic_call|
        try writer.appendCondBr(guard_is_yielded.toRef(), &.{guard_join_br}, &.{ panic_call, guard_unreach_inst })
    else
        try writer.appendCondBr(guard_is_yielded.toRef(), &.{guard_join_br}, &.{guard_unreach_inst});
    try setBlockBody(sema, guard_block, &.{guard_cond_br});
    try out.append(gpa, guard_block);
    return state_ptr_inst;
}

/// Move the task into `.resuming` and hand the resume argument to the lowered zfn.
///
/// The tag is transient: the lowered zfn's return path rewrites it to `.yielded` or `.done` once the
/// re-call returns. The argument goes into the state union's `.resuming` payload, and only when it
/// occupies bytes: a zero-width `ResumeArg` (`void`, `struct {}`) has nothing to move.
fn emitDriveResumeStore(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    drive_inputs: *const DriveInputs,
    state_ptr_inst: Air.Inst.Index,
) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const arg_ty = airViewOf(writer.sema).typeOf(drive_inputs.arg_ref, &zcu.intern_pool);
    // Measure before creating anything: a size failure is not a shape mismatch, it propagates and
    // aborts the pass, and the AIR should not be left holding half a store when the measurement
    // itself cannot complete.
    const need_arg_payload = (try abiSizeOrFail(pt, .drive_arg, arg_ty)) != 0;
    const resume_state_inst = try writer.appendSetUnionTag(
        state_ptr_inst.toRef(),
        try enumFieldRef(pt, drive_inputs.state_tag_ty, TaskStateIndex.resuming),
    );
    try out.append(gpa, resume_state_inst);
    if (!need_arg_payload) return;
    const payload_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(arg_ty)).toIntern()),
        state_ptr_inst.toRef(),
        TaskStateIndex.resuming,
    );
    const arg_store_inst = try writer.appendStore(payload_ptr_inst.toRef(), drive_inputs.arg_ref);
    try out.appendSlice(gpa, &.{ payload_ptr_inst, arg_store_inst });
}

/// What the drive call carries after the task handle: the frame the lowered zfn reads its parameters from
/// and writes its locals into, and the slot it writes its result through (a typed null when the
/// result has no runtime bits).
const DriveCallOperands = struct {
    frame: Air.Inst.Ref,
    result: Air.Inst.Ref,
};

/// The two pointers the drive call carries, in the shape its ABI triple expects.
///
/// The frame offset is derived from the alignment the spawn stored in the head, with
/// `alignForward(S, A) = ((S - 1) | (A - 1)) + 1` and `S = @sizeOf(@Task())`. Reading a stored offset
/// back would cost the same load but keep two definitions of the layout, and recomputing it from the
/// frame type is impossible here: `@Task()` is one type per compilation
/// (`std.ztask.Task(Context, Result, ResumeArg)` read from the root context), while a frame belongs
/// to one zfn instantiation, so the head cannot name the frame it was allocated with. The or-shape
/// needs no wrapping arithmetic: `A >= 1`, so `A - 1` cannot underflow.
///
/// The result slot takes the same shape as a spawn's: a result with no runtime bits passes a typed
/// null, anything else the address of the state union's `.done` payload, wrapped in the same optional
/// so the lowered zfn sees one parameter type on both paths.
fn emitDriveCalleeOperands(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    drive_inputs: *const DriveInputs,
    state_ptr_inst: Air.Inst.Index,
) Zcu.SemaError!DriveCallOperands {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const sema = writer.sema;
    const gpa = zcu.gpa;
    const usize_ty = Type.fromInterned(.usize_type);
    const u16_ty = Type.fromInterned(.u16_type);
    const bytes_ptr_ty_ref = Air.internedToRef((try pt.ptrType(.{
        .child = .u8_type,
        .flags = .{ .size = .many },
    })).toIntern());
    const alloc_align_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(u16_ty)).toIntern()),
        drive_inputs.task_ref,
        TaskHeadLayout.alloc_align,
    );
    try out.append(gpa, alloc_align_ptr_inst);
    // The head keeps the alignment in 16 bits; the byte arithmetic below is pointer-sized, so it is
    // widened once here.
    const alloc_align_u16_inst = try writer.appendLoad(
        Air.internedToRef(u16_ty.toIntern()),
        alloc_align_ptr_inst.toRef(),
    );
    try out.append(gpa, alloc_align_u16_inst);
    const alloc_align_value_inst = try writer.appendIntcast(
        Air.internedToRef(usize_ty.toIntern()),
        alloc_align_u16_inst.toRef(),
    );
    try out.append(gpa, alloc_align_value_inst);
    // Fresh read: the appends above may have reallocated the instruction backing (never hold a read
    // across appends). The handle is a task pointer (the allocation base); the size the derivation
    // needs is the head struct's.
    const task_ty = airViewOf(sema).typeOf(drive_inputs.task_ref, ip).childType(zcu);
    const head_size = try abiSizeOrFail(pt, .drive_head, task_ty);
    const align_minus_one_inst = try writer.appendSub(
        alloc_align_value_inst.toRef(),
        Air.internedToRef((try pt.intValue(usize_ty, 1)).toIntern()),
    );
    try out.append(gpa, align_minus_one_inst);
    const aligned_size_inst = try writer.appendOr(
        Air.internedToRef((try pt.intValue(usize_ty, head_size - 1)).toIntern()),
        align_minus_one_inst.toRef(),
    );
    try out.append(gpa, aligned_size_inst);
    const frame_start_inst = try writer.appendAdd(
        aligned_size_inst.toRef(),
        Air.internedToRef((try pt.intValue(usize_ty, 1)).toIntern()),
    );
    try out.append(gpa, frame_start_inst);
    const task_bytes_inst = try writer.appendBitcast(bytes_ptr_ty_ref, drive_inputs.task_ref);
    try out.append(gpa, task_bytes_inst);
    const frame_bytes_inst = try writer.appendPtrAdd(
        bytes_ptr_ty_ref,
        task_bytes_inst.toRef(),
        frame_start_inst.toRef(),
    );
    try out.append(gpa, frame_bytes_inst);
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const anyopaque_ptr_ty_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern());
    const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
    const frame_erased_ptr_inst = try writer.appendBitcast(anyopaque_ptr_ty_ref, frame_bytes_inst.toRef());
    try out.append(gpa, frame_erased_ptr_inst);
    const result_ref: Air.Inst.Ref = if (!drive_inputs.result_ty.hasRuntimeBits(zcu))
        Air.internedToRef((try pt.nullValue(opt_anyopaque_ty)).toIntern())
    else blk: {
        const result_ptr_inst = try writer.appendFieldPtr(
            Air.internedToRef((try pt.singleMutPtrType(drive_inputs.result_ty)).toIntern()),
            state_ptr_inst.toRef(),
            TaskStateIndex.done,
        );
        try out.append(gpa, result_ptr_inst);
        const result_any_ptr = try writer.appendBitcast(anyopaque_ptr_ty_ref, result_ptr_inst.toRef());
        try out.append(gpa, result_any_ptr);
        const wrapped_optional = try writer.appendWrapOptional(
            Air.internedToRef(opt_anyopaque_ty.toIntern()),
            result_any_ptr.toRef(),
        );
        try out.append(gpa, wrapped_optional);
        break :blk wrapped_optional.toRef();
    };
    return .{ .frame = frame_erased_ptr_inst.toRef(), .result = result_ref };
}

/// Emit the drive call through the lowered zfn entry the spawn expansion stored in the head.
///
/// The callee is a runtime value here, so the call carries only the ABI triple: a lowered zfn's leading
/// user parameters live in the frame (the spawn and `zcall` first entries store them there), and the
/// ABI narrowing dropped them from the prototype -- hence the erased entry type, which is not a
/// `zfn` (no skipping, exactly three arguments).
fn emitDriveCall(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    drive_inputs: *const DriveInputs,
    operands: DriveCallOperands,
) Zcu.SemaError!Air.Inst.Index {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const entry_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(drive_inputs.entry_ty)).toIntern()),
        drive_inputs.task_ref,
        TaskHeadLayout.entry,
    );
    try out.append(gpa, entry_ptr_inst);
    const entry_val_inst = try writer.appendLoad(
        Air.internedToRef(drive_inputs.entry_ty.toIntern()),
        entry_ptr_inst.toRef(),
    );
    try out.append(gpa, entry_val_inst);
    const drive_call_inst = try writer.appendCall(entry_val_inst.toRef(), &.{
        drive_inputs.task_ref,
        operands.frame,
        operands.result,
    });
    try out.append(gpa, drive_call_inst);
    return drive_call_inst;
}

/// Expand a single z_resume. A failure carries the refusing origin; the caller leaves the z
/// instruction unexpanded and preserves the baseline.
fn expandResumeOne(pt: Zcu.PerThread, sema: *Sema, z_inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
    const gpa = pt.zcu.gpa;
    const drive_inputs = switch (try decodeDriveInputs(pt, sema, z_inst)) {
        .ok => |inputs| inputs,
        .failure => |failure| return .{ .failure = failure },
    };
    var sequence = switch (try emitDriveSequence(pt, sema, &drive_inputs)) {
        .ok => |sequence| sequence,
        .failure => |failure| return .{ .failure = failure },
    };
    defer sequence.deinit(gpa);
    try spliceAtLoc(sema, drive_inputs.inst_loc, sequence.items);
    replaceZInstWithNoOp(sema, z_inst);
    return .{ .ok = {} };
}

/// Expand a single z_cancel (canceling set-bit + thin resume wrapper; already-set skips
/// driving). A failure carries the refusing origin; the caller leaves the z instruction unexpanded
/// and preserves the baseline. Outer native if (is_cancel? skip : set-bit + drive); drive all inside
/// the else arm, the main splice takes only [cancel_ptr, is_c, outer] (single home, yield-value
/// discipline). `.canceled` finale translation is left to the terminal sequence (a body returns
/// only yielded/done to its caller).
fn expandCancelOne(pt: Zcu.PerThread, sema: *Sema, z_inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
    const gpa = pt.zcu.gpa;
    const drive_inputs = switch (try decodeDriveInputs(pt, sema, z_inst)) {
        .ok => |inputs| inputs,
        .failure => |failure| return .{ .failure = failure },
    };
    // cancel flag bit (Task.canceling: bool).
    const bool_ty = Type.fromInterned(.bool_type);
    var writer = AirWriter{ .sema = sema };
    const cancel_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
        drive_inputs.task_ref,
        TaskHeadLayout.canceling,
    );
    const is_canceling_inst = try writer.appendLoad(Air.internedToRef(bool_ty.toIntern()), cancel_ptr_inst.toRef());
    const store_true_inst = try writer.appendStore(cancel_ptr_inst.toRef(), .bool_true);
    var sequence = switch (try emitDriveSequence(pt, sema, &drive_inputs)) {
        .ok => |sequence| sequence,
        .failure => |failure| return .{ .failure = failure },
    };
    defer sequence.deinit(gpa);
    const outer_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type,
        .payload = 0,
    } } });
    const then_br_inst = try writer.appendBr(outer_block_inst, .void_value);
    // A cond_br arm is a body, so it has to end in a terminator even when the instructions before
    // it already leave in every path. This one belongs to the outer arm, whose last instruction is
    // the gate block; the gate keeps its own.
    const outer_else_br_inst = try writer.appendBr(outer_block_inst, .void_value);
    // Endpoint gate: the two finales are mutually exclusive, and a finished result must not be
    // re-judged, so a cancel that arrives
    // after the task retired leaves the task exactly as it is -- no flag, no drive. A suspended
    // task is driver-visible, so that is the one arm that sets the flag and drives; the transient
    // states are unreachable from a driver (the drive is synchronous, see emitDriveSequence) and
    // fall through to the drive guard, which reports them as the misuse they are.
    const state_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try naturalPtrType(pt, drive_inputs.state_union_ty)).toIntern()),
        drive_inputs.task_ref,
        TaskHeadLayout.state,
    );
    const state_value_inst = try writer.appendLoad(
        Air.internedToRef(drive_inputs.state_union_ty.toIntern()),
        state_ptr_inst.toRef(),
    );
    const state_tag_inst = try writer.appendInst(.{ .tag = .get_union_tag, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(drive_inputs.state_tag_ty.toIntern()),
        .operand = state_value_inst.toRef(),
    } } });
    const is_done_inst = try writer.appendCmpEq(state_tag_inst.toRef(), try enumFieldRef(pt, drive_inputs.state_tag_ty, TaskStateIndex.done));
    const is_canceled_inst = try writer.appendCmpEq(state_tag_inst.toRef(), try enumFieldRef(pt, drive_inputs.state_tag_ty, TaskStateIndex.canceled));
    const is_terminal_inst = try writer.appendBoolOr(is_done_inst.toRef(), is_canceled_inst.toRef());
    const gate_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type,
        .payload = 0,
    } } });
    // Both gate arms break to the gate block itself, and the fall-through that follows it
    // (`outer_else_br_inst`) leaves the outer arm. A non-noreturn block must be a branch target or
    // liveness sees a block no `br` names.
    const gate_skip_br_inst = try writer.appendBr(gate_block_inst, .void_value);
    var gate_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer gate_arm.deinit(gpa);
    try gate_arm.append(gpa, store_true_inst);
    try gate_arm.appendSlice(gpa, sequence.items);
    try gate_arm.append(gpa, try writer.appendBr(gate_block_inst, .void_value));
    const gate_cond_inst = try writer.appendCondBr(is_terminal_inst.toRef(), &.{gate_skip_br_inst}, gate_arm.items);
    try setBlockBody(sema, gate_block_inst, &.{gate_cond_inst});
    var else_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer else_arm.deinit(gpa);
    try else_arm.appendSlice(gpa, &.{
        state_ptr_inst,   state_value_inst, state_tag_inst,  is_done_inst,
        is_canceled_inst, is_terminal_inst, gate_block_inst, outer_else_br_inst,
    });
    const outer_cond_inst = try writer.appendCondBr(is_canceling_inst.toRef(), &.{then_br_inst}, else_arm.items);
    try setBlockBody(sema, outer_block_inst, &.{outer_cond_inst});
    var cancel_prefix: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer cancel_prefix.deinit(gpa);
    try cancel_prefix.appendSlice(gpa, &.{ cancel_ptr_inst, is_canceling_inst, outer_block_inst });
    try spliceAtLoc(sema, drive_inputs.inst_loc, cancel_prefix.items);
    replaceZInstWithNoOp(sema, z_inst);
    return .{ .ok = {} };
}

test "the drive guard's safety decision follows the build mode" {
    // The pass has no `Block`, so the mode default is the whole answer it gets; this pins the
    // direction a mistaken flip would break. The scope override the pass cannot see is covered by
    // `tests/setrt-cross.zig`, which runs a `@setRuntimeSafety` body end to end.
    try std.testing.expect(Sema.wantSafetyByMode(.Debug));
    try std.testing.expect(Sema.wantSafetyByMode(.ReleaseSafe));
    try std.testing.expect(!Sema.wantSafetyByMode(.ReleaseFast));
    try std.testing.expect(!Sema.wantSafetyByMode(.ReleaseSmall));
}
