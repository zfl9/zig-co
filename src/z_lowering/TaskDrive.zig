//! Drive input decode and expansion in the lowering pass.
//!
//! Task and head field pointers promise the pointee's ABI alignment, so every `*T` this and its
//! neighbours derive goes through `TypeFacts.naturalPtrType`: a byte-aligned pointer reaching an
//! atomic or vector access is the failure the helper exists to prevent, and one spelling is what
//! keeps a new derivation site from quietly choosing the other shape.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstLoc = @import("./InstLoc.zig");
const InstView = @import("./InstView.zig");
const TaskAbi = @import("./TaskAbi.zig");
const TypeFacts = @import("./TypeFacts.zig");
const ZFnAbi = @import("./ZFnAbi.zig");

/// Expand the body's z_resume/z_cancel z instructions one by one, wherever the search reaches them: the
/// main body, block/loop bodies, both cond arms, every switch case and its else body, and the
/// cancel cleanup child of a `z_call` (a defer's clone, so only a zfn body has one). The drive
/// itself is driver-side work, so this runs for both body kinds: the driver expansion handles every
/// function's drives, and a zfn body reaches its own sites and cleanups the same way an ordinary
/// body does (cancel sets canceling + skips already-set branches).
/// The task operand only has to be a `*@Task()` value: the lowered zfn address is read back
/// from the task head (the spawn expansion stored it there), so the spawn may live in any
/// function and the operand may arrive from a local, a container or a parameter.
/// Each z instruction is independent: a step that fails leaves that instruction unexpanded, and
/// an unlowered z instruction is then named when the body fails -- the unlowered tag on an ordinary
/// body, the recorded failure on a zfn body. The backend's `failZUnlowered` arm is a backstop
/// neither path reaches.
pub fn expand(pt: Zcu.PerThread, sema: *Sema, sink: *FailureChannel.FailureSink) FailureChannel.Error!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    var failed_expansions: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer failed_expansions.deinit(gpa);
    // The search hands over where the site sits, so this round does not walk the body a second
    // time to find out (each round rewrites the AIR; a bound slice would dangle past the first
    // expansion - use_after_growth).
    while (InstLoc.locateNextExpansion(sema, .drive, &failed_expansions)) |located| {
        // A site that refuses is marked and skipped, not propagated: an ordinary body has no snapshot
        // to roll back, so the sites behind it still have to expand, or the set of z instructions
        // left unlowered -- and the tag `Diagnostics.scanUnlowered` names -- would change with the
        // refusal order. The reason is already sticky in the sink, so this round only has to avoid
        // selecting the same site again.
        const expanded = if (AirView.tagOf(sema, located.target) == .z_cancel)
            expandCancel(pt, sema, located.target, located.inst_loc, sink)
        else
            expandResume(pt, sema, located.target, located.inst_loc, sink);
        expanded catch |err| switch (err) {
            error.ZLoweringFail => try failed_expansions.put(gpa, located.target, {}),
            else => |transport| return transport,
        };
    }
    // The remaining sites were still expanded, but this call refused at least one, and the
    // caller may not go on to lay the body down as if the expansion had succeeded. The reason
    // stays in the sink; the tag is what carries "a site was refused" back. The set is this
    // call's own, so a reason an earlier step recorded cannot make an expansion that refused
    // nothing report one.
    if (failed_expansions.count() != 0) return error.ZLoweringFail;
}

/// resume/cancel share drive decode results (all owned/value copies).
const DriveInput = struct {
    task_ref: Air.Inst.Ref,
    arg_ref: Air.Inst.Ref,
    state_union_ty: Type,
    state_tag_ty: Type,
    result_ty: Type, // The root zfn's UserRet payload (what `.done` carries).
    entry_ty: Type, // Erased lowered zfn entry pointer (task `entry` field, spawn-written)
    ctx_ty: Type, // ctx type (head field 0); std.co.DefaultContext when none is declared.
    drive_status_ty: Type, // Compilation's DriveStatus enum, read once during decode.
};

/// Decode the drive inputs (shared by resume/cancel; z instruction void + Bin{t,arg}). The caller
/// keeps the location and hands it to the splice. A failure carries the refusing origin; the caller
/// leaves the z instruction unexpanded and keeps the baseline.
/// Convention: decode time read-only (appends may reallocate).
fn decodeDriveInput(
    pt: Zcu.PerThread,
    sema: *Sema,
    z_inst: Air.Inst.Index,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!DriveInput {
    const zcu = pt.zcu;
    // Decode reads stay live per use (AirView.tagOf/InstView.dataAs re-derive the slice; no bound
    // slice spans statements here - use_after_growth).

    // -- decode time (read-only, no appends) --
    // z instruction: void; Bin{t, arg} (Sema already coerced arg to ResumeArg).
    const drive_input = InstView.payloadAs(sema, z_inst, .ty_pl_bin);
    const task_ref = drive_input.lhs;
    const arg_ref = drive_input.rhs;
    // The operand's own type carries the whole driver input set (Sema types it
    // `*@Task()`): the task type names the frame offset, the state union (tag + result
    // payload) and the reserved entry field that the spawn expansion filled with the
    // erased lowered zfn address. Nothing else needs to be in scope, so a task may arrive from a
    // local, a container element or a parameter (the same `@Task()` type is shared by
    // every zfn of a given signature, hence the entry rather than a type lookup).
    const task_ptr_ty = AirView.typeOf(sema, task_ref);
    if (task_ptr_ty.zigTypeTag(zcu) != .pointer) {
        return sink.fail(.decodeDrive("drive-task-not-ptr", "z_inst={d} type_tag={s}", .{
            @intFromEnum(z_inst), @tagName(task_ptr_ty.zigTypeTag(zcu)),
        }));
    }
    const task_ty = task_ptr_ty.childType(zcu);
    // Measure Task: `TaskAbi.Head.resolve` resolves the declaration and proves the head fields by
    // name against the layout constants the emitter encodes (state union variant order included),
    // so the indices read below are known to name the fields they claim.
    // The type's layout still has to be resolved here even though the frame offset comes from
    // the head: the cancel path takes a natural-alignment pointer to the state union, whose
    // alignment is the union's ABI alignment, and resolving the layout is what supplies it.
    try task_ty.resolveLayout(pt);
    const head = try TaskAbi.Head.resolve(pt, task_ty);
    const state_union_ty = head.state_union_ty;
    const state_tag_ty = head.state_tag_ty;
    const result_ty = head.result_ty;
    const entry_ty = head.entry_ty;
    // A drive only ever sees a task value after a spawn resolved its zfn, and that rewrite sets
    // the flow type first, so a miss here means the front end changed that order. Reading it
    // during decode keeps the refusal ahead of every append, so a refused site leaves no partial
    // instruction behind in an ordinary body.
    const drive_status_ty = ZFnAbi.publishedDriveStatusType(zcu) orelse
        return sink.fail(.decodeDrive("drive-status-missing", "task_ref={d}", .{@intFromEnum(task_ref)}));
    return .{
        .task_ref = task_ref,
        .arg_ref = arg_ref,
        .state_union_ty = state_union_ty,
        .state_tag_ty = state_tag_ty,
        .result_ty = result_ty,
        .entry_ty = entry_ty,
        .ctx_ty = task_ty.fieldType(TaskAbi.Layout.ctx, zcu),
        .drive_status_ty = drive_status_ty,
    };
}

/// One read of the task's state union, shared between the drive guard and the cancel terminal gate:
/// the state field pointer, the loaded union value, and the tag extracted from it. The caller
/// places all three instructions in the body list that owns the read; the cancel gate and a bare
/// resume sequence root them in different bodies but use the same values.
const StateProbe = struct {
    ptr_inst: Air.Inst.Index,
    value_inst: Air.Inst.Index,
    tag_inst: Air.Inst.Index,
};

/// Emit the state field pointer, its union load, and the tag extraction. Appends to AIR only; the
/// caller places the returned instructions in its own body list.
fn emitStateProbe(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    drive_input: *const DriveInput,
) Zcu.SemaError!StateProbe {
    const state_ptr_inst = try writer.appendStructFieldPtr(
        try TypeFacts.naturalPtrRef(pt, drive_input.state_union_ty),
        drive_input.task_ref,
        TaskAbi.Layout.state,
    );
    const state_value_inst = try writer.appendLoad(
        Air.internedToRef(drive_input.state_union_ty.toIntern()),
        state_ptr_inst.toRef(),
    );
    const state_tag_inst = try writer.appendInst(.{ .tag = .get_union_tag, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(drive_input.state_tag_ty.toIntern()),
        .operand = state_value_inst.toRef(),
    } } });
    return .{
        .ptr_inst = state_ptr_inst,
        .value_inst = state_value_inst,
        .tag_inst = state_tag_inst,
    };
}

/// Build the drive (shared by resume/cancel): state set to .resuming + arg into slot +
/// frame/result derivation + drive call + yielded/done native if. Return the instruction list;
/// the caller handles splice + z instruction. All inputs value-copied through DriveInput (the
/// entry type rides along; the entry itself is loaded at emission time).
/// `probe` lets a caller share a state read it already took: the cancel path hands over the probe
/// its terminal gate uses, so the drive guard reuses that union load and tag instead of reading the
/// state a second time. A null probe emits a fresh one into the sequence list.
/// The sequence is built in steps, and each step owns the instructions it creates: it appends them
/// to the list it is handed, so "this instruction belongs to the drive" is a property of the step
/// rather than of a line someone remembered to add. The list matters to both callers and they would
/// break differently without a member: `spliceAtLoc` places it after the z instruction, while
/// the cancel path hands the list over as an arm body, where a missing instruction simply does not
/// execute. `emitTerminalSequence` is the one step whose instructions stay out of the list -- they
/// live in the arms of the block it is handed -- and it documents that rule itself.
fn emitSequence(
    pt: Zcu.PerThread,
    sema: *Sema,
    drive_input: *const DriveInput,
    probe: ?StateProbe,
) Zcu.SemaError!std.ArrayListUnmanaged(Air.Inst.Index) {
    const gpa = pt.zcu.gpa;
    const drive_status_ty = drive_input.drive_status_ty;
    var writer: AirWriter = .{ .sema = sema };
    var sequence: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    // The list hands over to the caller on success; an allocation error before that transfer still
    // has to release it.
    errdefer sequence.deinit(gpa);
    const state_probe = if (probe) |ready| ready else blk: {
        const fresh = try emitStateProbe(&writer, pt, drive_input);
        try sequence.appendSlice(gpa, &.{ fresh.ptr_inst, fresh.value_inst, fresh.tag_inst });
        break :blk fresh;
    };
    try emitDriveGuard(&writer, pt, &sequence, drive_input, state_probe);
    try emitDriveResumeStore(&writer, pt, &sequence, drive_input, state_probe.ptr_inst);
    const operands = try emitDriveCalleeOperands(&writer, pt, &sequence, drive_input, state_probe.ptr_inst);
    const drive_call_inst = try emitDriveCall(&writer, pt, &sequence, drive_input, operands);
    // Dispatch on what the drive returned: a Sema native-if, where both arms branch to the block
    // that closes the sequence and `emitTerminalSequence` owns the arm shapes.
    const drive_yielded_ref = try TypeFacts.enumFieldRef(pt, drive_status_ty, ZFnAbi.DriveStatusIndex.yielded);
    const is_yielded_inst = try writer.appendCmpEq(drive_call_inst.toRef(), drive_yielded_ref);
    try sequence.append(gpa, is_yielded_inst);
    const terminal_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type,
        .payload = 0,
    } } });
    try sequence.append(gpa, terminal_block_inst);
    try TaskAbi.emitTerminalSequence(sema, pt, &writer, drive_input.state_tag_ty, .{
        .outer_block_inst = terminal_block_inst,
        .is_yielded_inst = is_yielded_inst,
        .state_ptr_inst = state_probe.ptr_inst,
        .task_ref = drive_input.task_ref,
        .ctx_ty = drive_input.ctx_ty,
        .checks_canceling = true,
    });
    // Hand the drive's products to the caller: ownership of the list transfers here.
    return sequence;
}

/// Shape of the drive guard's failure arm, one row for each (mode, backend) combination the guard
/// can see. `trap` is the row `Sema.safetyPanic` itself falls back to when the backend cannot carry
/// a panic call: an abort is still a definition of the misuse, while `unreach` would hand it to UB.
const GuardFailureArm = enum {
    /// `call panic; unreach`.
    panic,
    /// A bare `trap`.
    trap,
    /// The bare `unreach` an unsafe mode promises.
    unreach,
};

fn guardFailureArm(want_safety: bool, have_panic_fn: bool) GuardFailureArm {
    if (!want_safety) return .unreach;
    return if (have_panic_fn) .panic else .trap;
}

/// Drive guard: a drive proceeds only from `.yielded` (resume and cancel agree; the cancel path's
/// already-set skip branches live in `expandCancel`). Every other state -- `.spawning`,
/// `.resuming`, `.done`, `.canceled` -- traps the way a source-level `unreachable` does.
///
/// Takes the caller's state probe instead of reading the state field itself: `emitSequence` emits a
/// fresh probe for a bare resume, while the cancel path shares the probe its terminal gate already
/// read, so one cancel does not load the state union twice. The probe carries the state field
/// pointer the rest of the sequence and the terminal emitter write through: the address is fixed
/// once the spawn allocated the task, and the drive side knows the `Task` type from its own decode,
/// so no side table is involved.
///
/// Membership: the yielded comparison and the wrapping `block` join `out`; the probe's field
/// pointer, load and tag are placed by the caller in the body list that owns them. The panic call,
/// the failure terminator (`unreach` or `trap`), the join branch and the dual-arm branch do not --
/// they are reachable through that block's body, and rooting them here as well would duplicate
/// them into a second body and strand the arms.
///
/// The failure arm is one of three shapes, all chosen by the same mode answer a source
/// `unreachable` asks (`Sema.analyzeUnreachable`). Safety on with a usable panic function emits the
/// panic call and seals the arm with `unreach`: at the LLVM layer a bare `unreach` is a single
/// `unreachable` instruction with no call, and LLVM keeps a panic path only after seeing
/// `call panic; unreachable` (the guard probes prove this by passing: a terminal re-drive landing in
/// a block holding nothing but the terminator is silently skipped). Safety on without a usable
/// panic call emits `trap`: either the backend lacks `.panic_fn`, the row `Sema.safetyPanic` traps
/// on itself, or the `reachedUnreachable` declaration is missing, where Sema fails the analysis and
/// the pass cannot. An abort is still a definition, while `unreach` would hand the misuse to UB.
/// Safety off emits the bare `unreach` the mode promises. Isomorphic with `Sema.zirUnreachable`,
/// which picks `safetyPanic(.reached_unreachable)` when `wantSafety` is set; the mode answer comes
/// from `Sema.wantSafetyByMode`, and only the panic/trap arm carries the cold marker -- an edge into
/// `unreach` is already dead to the optimizer, so the unsafe build needs none. The arm keeps `.cold`
/// (the spelling upstream's safety branches use) rather than `.unlikely`: the guard is a plain
/// `cond_br` appended to the emitted body, so the backend creates the arm's block and marks it (the
/// assume carries the `cold` callsite attribute); `.unlikely` would only weigh the edge and lose the
/// block-level marker.
fn emitDriveGuard(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    drive_input: *const DriveInput,
    probe: StateProbe,
) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const sema = writer.sema;
    const gpa = zcu.gpa;
    // The guard traps the way a source-level `unreachable` does, so it asks the same mode question
    // every other safety decision asks: `Sema.wantSafetyByMode` owns the answer. The pass cannot
    // take the finer-grained route -- a `Block` carries `@setRuntimeSafety` and the comptime
    // short-circuit, and the pass has neither, so a drive inside a `@setRuntimeSafety(false)` scope
    // is still guarded (`tests/resume-after-done-setrt.zig` pins that limitation).
    const want_safety = Sema.wantSafetyByMode(zcu.optimizeMode());
    const yielded_tag = try TypeFacts.enumFieldRef(pt, drive_input.state_tag_ty, TaskAbi.StateIndex.yielded);
    const guard_is_yielded = try writer.appendCmpEq(probe.tag_inst.toRef(), yielded_tag);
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
            .@"comptime", .nav_val, .nav_ty, .type, .memoized_state => {},
        }
        try zcu.ensureFuncBodyAnalysisQueued(ip.unwrapCoercedFunc(panic_fn_idx));
        break :blk try writer.appendCall(Air.internedToRef(panic_fn_idx), &.{});
    };
    // The arm's shape and its hint come from the split the doc above states.
    var guard_arm: [2]Air.Inst.Index = undefined;
    var guard_arm_len: usize = 0;
    switch (guardFailureArm(want_safety, guard_panic_call != null)) {
        .unreach => {
            guard_arm[0] = try writer.appendInst(.{ .tag = .unreach, .data = .{ .no_op = {} } });
            guard_arm_len = 1;
        },
        .panic => {
            guard_arm[0] = FailureChannel.requirePresent(guard_panic_call, "the panic arm was selected without a panic call", .{});
            guard_arm[1] = try writer.appendInst(.{ .tag = .unreach, .data = .{ .no_op = {} } });
            guard_arm_len = 2;
        },
        .trap => {
            // `trap` is a terminator, so this arm needs no seal.
            guard_arm[0] = try writer.appendInst(.{ .tag = .trap, .data = .{ .no_op = {} } });
            guard_arm_len = 1;
        },
    }
    const guard_join_br = try writer.appendBr(guard_block, .void_value);
    const guard_cond_br = try writer.appendCondBr(
        guard_is_yielded.toRef(),
        &.{guard_join_br},
        guard_arm[0..guard_arm_len],
        if (want_safety) Air.CondBr.BranchHints{ .false = .cold } else .{},
    );
    try AirWriter.setBlockBody(sema, guard_block, &.{guard_cond_br});
    try out.append(gpa, guard_block);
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
    drive_input: *const DriveInput,
    state_ptr_inst: Air.Inst.Index,
) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const arg_ty = AirView.typeOf(writer.sema, drive_input.arg_ref);
    // Measure before creating anything: a size failure is not a shape mismatch, it propagates and
    // aborts the pass, and the AIR should not be left holding half a store when the measurement
    // itself cannot complete.
    // `.resuming` is a union field: its ABI byte size decides whether a payload store exists,
    // not the value-semantic `hasRuntimeBitsSema` predicate.
    const need_arg_payload = (try arg_ty.abiSizeSema(pt)) != 0;
    const resume_state_inst = try writer.appendSetUnionTag(
        state_ptr_inst.toRef(),
        try TypeFacts.enumFieldRef(pt, drive_input.state_tag_ty, TaskAbi.StateIndex.resuming),
    );
    try out.append(gpa, resume_state_inst);
    if (!need_arg_payload) return;
    const payload_ptr_inst = try writer.appendStructFieldPtr(
        try TypeFacts.naturalPtrRef(pt, arg_ty),
        state_ptr_inst.toRef(),
        TaskAbi.StateIndex.resuming,
    );
    const arg_store_inst = try writer.appendStore(payload_ptr_inst.toRef(), drive_input.arg_ref);
    try out.appendSlice(gpa, &.{ payload_ptr_inst, arg_store_inst });
}

/// What the drive call carries after the task handle: the frame the lowered zfn reads its parameters from
/// and writes its locals into, and the slot it writes its result through (a typed null when the
/// result has no runtime bits).
const DriveCallOperands = struct {
    frame: Air.Inst.Ref,
    result: Air.Inst.Ref,
};

/// The two pointers the drive call carries, in the shape its ABI quadruple expects.
///
/// The frame offset is derived from the alignment the spawn stored in the head, with
/// `alignForward(S, A) = ((S - 1) | (A - 1)) + 1` and `S = @sizeOf(@Task())`. Reading a stored offset
/// back would cost the same load but keep two definitions of the layout, and recomputing it from the
/// frame type is impossible here: `@Task()` is one type per compilation
/// (`std.co.Task(Context, Result, ResumeArg)` built by Sema from the root context), while a frame belongs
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
    drive_input: *const DriveInput,
    state_ptr_inst: Air.Inst.Index,
) Zcu.SemaError!DriveCallOperands {
    const zcu = pt.zcu;
    const sema = writer.sema;
    const gpa = zcu.gpa;
    const usize_ty = Type.fromInterned(.usize_type);
    const u16_ty = Type.fromInterned(.u16_type);
    const bytes_ptr_ty_ref = try TypeFacts.ptrTypeRef(pt, .{
        .child = .u8_type,
        .flags = .{ .size = .many },
    });
    const alloc_align_ptr_inst = try writer.appendStructFieldPtr(
        try TypeFacts.naturalPtrRef(pt, u16_ty),
        drive_input.task_ref,
        TaskAbi.Layout.alloc_align,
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
    const task_ty = AirView.typeOf(sema, drive_input.task_ref).childType(zcu);
    const head_size = try task_ty.abiSizeSema(pt);
    const align_minus_one_inst = try writer.appendSub(
        alloc_align_value_inst.toRef(),
        try pt.intRef(usize_ty, 1),
    );
    try out.append(gpa, align_minus_one_inst);
    const aligned_size_inst = try writer.appendBitOr(
        try pt.intRef(usize_ty, head_size - 1),
        align_minus_one_inst.toRef(),
    );
    try out.append(gpa, aligned_size_inst);
    const frame_start_inst = try writer.appendAdd(
        aligned_size_inst.toRef(),
        try pt.intRef(usize_ty, 1),
    );
    try out.append(gpa, frame_start_inst);
    const task_bytes_inst = try writer.appendBitcast(bytes_ptr_ty_ref, drive_input.task_ref);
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
    const result_ref: Air.Inst.Ref = if (!try drive_input.result_ty.hasRuntimeBitsSema(pt))
        try TypeFacts.nullValueRef(pt, opt_anyopaque_ty)
    else blk: {
        const result_ptr_inst = try writer.appendStructFieldPtr(
            try TypeFacts.naturalPtrRef(pt, drive_input.result_ty),
            state_ptr_inst.toRef(),
            TaskAbi.StateIndex.done,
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
/// The callee is a runtime value here, so the call carries only the ABI quadruple: a lowered zfn's
/// leading user parameters live in the frame (the spawn and `zcall` first entries store them there),
/// and the ABI narrowing dropped them from the prototype -- hence the erased entry type, which is
/// not a `zfn` (no skipping, exactly four arguments). Resume and cancel never carry a stack tuple,
/// so the fourth argument is the typed null.
fn emitDriveCall(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    drive_input: *const DriveInput,
    operands: DriveCallOperands,
) Zcu.SemaError!Air.Inst.Index {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const entry_ptr_inst = try writer.appendStructFieldPtr(
        try TypeFacts.naturalPtrRef(pt, drive_input.entry_ty),
        drive_input.task_ref,
        TaskAbi.Layout.entry,
    );
    try out.append(gpa, entry_ptr_inst);
    const entry_val_inst = try writer.appendLoad(
        Air.internedToRef(drive_input.entry_ty.toIntern()),
        entry_ptr_inst.toRef(),
    );
    try out.append(gpa, entry_val_inst);
    const drive_call_inst = try writer.appendCall(entry_val_inst.toRef(), &.{
        drive_input.task_ref,
        operands.frame,
        operands.result,
        try ZFnAbi.nullParamsRef(pt),
    });
    try out.append(gpa, drive_call_inst);
    return drive_call_inst;
}

/// Expand a single z_resume. A failure carries the refusing origin; the caller leaves the z
/// instruction unexpanded and preserves the baseline.
fn expandResume(
    pt: Zcu.PerThread,
    sema: *Sema,
    z_inst: Air.Inst.Index,
    inst_loc: InstLoc,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const gpa = pt.zcu.gpa;
    const drive_input = try decodeDriveInput(pt, sema, z_inst, sink);
    var sequence = try emitSequence(pt, sema, &drive_input, null);
    defer sequence.deinit(gpa);
    try InstLoc.spliceAtLoc(sema, inst_loc, sequence.items);
    InstLoc.replaceZWithNoOp(sema, z_inst);
}

/// Expand a single z_cancel (canceling set-bit + thin resume wrapper; already-set skips
/// driving). A failure carries the refusing origin; the caller leaves the z instruction unexpanded
/// and preserves the baseline. Outer native if (is_cancel? skip : set-bit + drive); drive all inside
/// the else arm, the main splice takes only [cancel_ptr, is_c, outer] (single home, yield-value
/// discipline). `.canceled` finale translation is left to the terminal sequence (a body returns
/// only yielded/done to its caller). The state union is read once: the terminal gate and the drive
/// guard inside its else arm share one probe, so cancel does not load the union twice.
fn expandCancel(
    pt: Zcu.PerThread,
    sema: *Sema,
    z_inst: Air.Inst.Index,
    inst_loc: InstLoc,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const gpa = pt.zcu.gpa;
    const drive_input = try decodeDriveInput(pt, sema, z_inst, sink);
    // cancel flag bit (Task.canceling: bool).
    var writer: AirWriter = .{ .sema = sema };
    const cancel = try TaskAbi.emitCancelAccess(pt, &writer, drive_input.task_ref);
    const cancel_ptr_inst = cancel.ptr_inst;
    const is_canceling_inst = cancel.load_inst;
    const store_true_inst = try writer.appendStore(cancel_ptr_inst.toRef(), .bool_true);
    const state_probe = try emitStateProbe(&writer, pt, &drive_input);
    var sequence = try emitSequence(pt, sema, &drive_input, state_probe);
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
    // states are unreachable from a driver (the drive is synchronous, see emitSequence) and
    // fall through to the drive guard, which reports them as the misuse they are. The probe is
    // placed in this arm before the gate block, so both the gate and that guard read the same tag.
    const is_done_inst = try writer.appendCmpEq(state_probe.tag_inst.toRef(), try TypeFacts.enumFieldRef(pt, drive_input.state_tag_ty, TaskAbi.StateIndex.done));
    const is_canceled_inst = try writer.appendCmpEq(state_probe.tag_inst.toRef(), try TypeFacts.enumFieldRef(pt, drive_input.state_tag_ty, TaskAbi.StateIndex.canceled));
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
    const gate_cond_inst = try writer.appendCondBr(is_terminal_inst.toRef(), &.{gate_skip_br_inst}, gate_arm.items, .{});
    try AirWriter.setBlockBody(sema, gate_block_inst, &.{gate_cond_inst});
    var else_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer else_arm.deinit(gpa);
    try else_arm.appendSlice(gpa, &.{
        state_probe.ptr_inst, state_probe.value_inst, state_probe.tag_inst, is_done_inst,
        is_canceled_inst,     is_terminal_inst,       gate_block_inst,      outer_else_br_inst,
    });
    const outer_cond_inst = try writer.appendCondBr(is_canceling_inst.toRef(), &.{then_br_inst}, else_arm.items, .{});
    try AirWriter.setBlockBody(sema, outer_block_inst, &.{outer_cond_inst});
    var cancel_prefix: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer cancel_prefix.deinit(gpa);
    try cancel_prefix.appendSlice(gpa, &.{ cancel_ptr_inst, is_canceling_inst, outer_block_inst });
    try InstLoc.spliceAtLoc(sema, inst_loc, cancel_prefix.items);
    InstLoc.replaceZWithNoOp(sema, z_inst);
}

test "the drive guard's safety decision follows the build mode" {
    // The pass has no `Block`, so the mode default is the whole answer it gets; this pins the
    // direction a mistaken flip would break. The scope override the pass cannot see is pinned by
    // `tests/resume-after-done-setrt.zig`, which re-drives inside `@setRuntimeSafety(false)`.
    try std.testing.expect(Sema.wantSafetyByMode(.Debug));
    try std.testing.expect(Sema.wantSafetyByMode(.ReleaseSafe));
    try std.testing.expect(!Sema.wantSafetyByMode(.ReleaseFast));
    try std.testing.expect(!Sema.wantSafetyByMode(.ReleaseSmall));
}

test "the drive guard's failure arm follows the mode and the backend" {
    // A backend without `.panic_fn` (arm, powerpc, sparc64, wasm, spirv) cannot carry the panic
    // call, and safety builds there must still abort: `trap`, the row `Sema.safetyPanic` takes.
    // `unreach` on that row would turn a misuse into UB exactly where the mode asked for a report.
    try std.testing.expectEqual(GuardFailureArm.unreach, guardFailureArm(false, false));
    try std.testing.expectEqual(GuardFailureArm.unreach, guardFailureArm(false, true));
    try std.testing.expectEqual(GuardFailureArm.panic, guardFailureArm(true, true));
    try std.testing.expectEqual(GuardFailureArm.trap, guardFailureArm(true, false));
}
