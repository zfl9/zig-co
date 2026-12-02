//! Body pipeline in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirChecks = @import("./AirChecks.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const BodyPrologue = @import("./BodyPrologue.zig");
const BodyTree = @import("./BodyTree.zig");
const EmittedBody = @import("./EmittedBody.zig");
const Emitter = @import("./Emitter.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const Operands = @import("./Operands.zig");
const OriginMarks = @import("./OriginMarks.zig");
const PlacementAudit = @import("./PlacementAudit.zig");
const PlanSession = @import("./PlanSession.zig");
const PlanTables = @import("./PlanTables.zig");
const SlotLayout = @import("./SlotLayout.zig");
const SpliceTables = @import("./SpliceTables.zig");
const TaskDrive = @import("./TaskDrive.zig");
const TaskHead = @import("./TaskHead.zig");
const TaskSpawn = @import("./TaskSpawn.zig");
const TypeFacts = @import("./TypeFacts.zig");
const AirSnapshot = AirChecks.AirSnapshot;
const BaseRefs = TaskHead.BaseRefs;
const ZFnParams = TaskHead.ZFnParams;
const FrameSignature = SlotLayout.FrameSignature;
const LoadsBefore = SpliceTables.LoadsBefore;
const ReadOnlyWalker = Operands.ReadOnlyWalker;
const WritableWalker = Operands.WritableWalker;
const ResultPointer = FrameLayout.ResultPointer;
const StoreByDef = SpliceTables.StoreByDef;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;
const log = FailureChannel.log;

/// Rollback hygiene: drop this function's frame registration, so a later call site that asks for a
/// failed callee finds no layout instead of an abandoned one. `ensureFuncBodyUpToDate` reports the
/// failure first and both readers refuse on it, so the removal is a second line of defence rather
/// than the answer a reader relies on.
fn dropFrameKeys(pt: Zcu.PerThread, func_index: InternPool.Index) void {
    const zcu = pt.zcu;
    // The table's readers and writers all take the compiler mutex: that is the protocol every z
    // table follows, and analysis runs every job on `PerThread.Id.main`, so the lock has no
    // contention today. A put can rehash, so the removal has to be inside the same discipline.
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    _ = zcu.zfn_frame_types.swapRemove(func_index);
}

/// Split the body's `.arg` instructions at the hidden-parameter boundary. A body with fewer than the
/// three hidden parameters cannot be lowered: the ABI always passes them, so the count is a
/// structural precondition of the zfn calling convention rather than a shape to support.
/// The count refusal goes to the body boundary's sink; the caller does not add a reason.
fn splitBodyParams(
    sema: *const Sema,
    main: []const Air.Inst.Index,
    gpa: std.mem.Allocator,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!ZFnParams {
    var arg_count: u32 = 0;
    for (main) |inst| {
        if (AirView.tagOf(sema, inst) == .arg) arg_count += 1;
    }
    if (arg_count < TaskHead.z_hidden_param_count) {
        return sink.refuse(FailureChannel.decodeAirFailureFmt("arg-count", "arg_count={d}", .{arg_count}));
    }
    const user_param_count = arg_count - TaskHead.z_hidden_param_count;
    // The walk below assigns the three hidden indices; `deinit` releases only the user list, so
    // registering the release before they are set cannot read the undefined fields.
    var params: ZFnParams = .{ .task = undefined, .frame = undefined, .result = undefined };
    errdefer params.deinit(gpa);
    var seen: u32 = 0;
    for (main) |inst| {
        if (AirView.tagOf(sema, inst) != .arg) continue;
        seen += 1;
        if (seen <= user_param_count) {
            try params.user_param_insts.append(gpa, inst);
        } else if (seen == user_param_count + 1) {
            params.task = inst;
        } else if (seen == user_param_count + 2) {
            params.frame = inst;
        } else if (seen == user_param_count + 3) {
            params.result = inst;
        }
    }
    return params;
}

/// Prove this body's `.arg` sequence is its declared user parameter list with the single-valued
/// parameters removed, in declaration order and with their types. `SlotLayout` builds the frame's
/// parameter section from the `.arg` sequence, every site addresses it by slot position, and the
/// sites decide which arguments get a slot with `paramNeedsSlot` -- so the sequence and the
/// declaration have to agree. When they do not, the sites and the callee are counting different
/// parameters, and the mismatch surfaces as a wrong slot, a store past the frame, or a garbage
/// parameter -- silently, because each individual write is well-typed. An internal invariant, hence
/// panic instead of refusing: no user shape makes it false.
///
/// A zfn's function type spells the user parameters out and then the hidden triple the ABI appends
/// (task, frame, result); only the prefix is the frame's parameter list, and the `.arg` instructions
/// for the triple are the last three of the body's own sequence.
fn assertParamSlotSequence(
    pt: Zcu.PerThread,
    sema: *Sema,
    func_index: InternPool.Index,
    arg_insts: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const fn_ty = Type.fromInterned(zcu.funcInfo(func_index).ty);
    const fn_info = zcu.typeToFunc(fn_ty) orelse
        abortCompilation("zfn body {d} has no function type", .{@intFromEnum(func_index)});
    if (fn_info.param_types.len < TaskHead.z_hidden_param_count) {
        abortCompilation("zfn body {d} declares fewer parameters than the hidden ABI triple", .{
            @intFromEnum(func_index),
        });
    }
    const user_param_types = fn_info.param_types.get(ip)[0 .. fn_info.param_types.len - TaskHead.z_hidden_param_count];
    var slot_pos: usize = 0;
    for (user_param_types) |param_ty| {
        if (!try TypeFacts.paramNeedsSlot(sema, Type.fromInterned(param_ty))) continue;
        if (slot_pos >= arg_insts.len) {
            abortCompilation("zfn body {d} has no slot for declared parameter {d}", .{
                @intFromEnum(func_index), slot_pos,
            });
        }
        const arg_ty = AirView.dataOf(sema, arg_insts[slot_pos]).arg.ty.toType();
        if (arg_ty.toIntern() != param_ty) {
            abortCompilation("zfn body {d} parameter slot {d} holds type {d}, declared {d}", .{
                @intFromEnum(func_index), slot_pos, @intFromEnum(arg_ty.toIntern()), @intFromEnum(param_ty),
            });
        }
        slot_pos += 1;
    }
    if (slot_pos != arg_insts.len) {
        abortCompilation("zfn body {d} has {d} parameter slots, declared {d}", .{
            @intFromEnum(func_index), arg_insts.len, slot_pos,
        });
    }
}

/// Rewrite every `@task()` z instruction in the body into the bitcast that names the hidden task parameter.
/// The z instruction has no instruction of its own; the walk lays this one down as an ordinary value, so
/// the cross-suspend analysis sees a value rather than a construct it would have to special-case.
fn lowerZTaskInst(
    sema: *Sema,
    body_tree: *const BodyTree,
    task_arg: Air.Inst.Index,
    gpa: std.mem.Allocator,
) Zcu.SemaError!void {
    var task_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer task_insts.deinit(gpa);
    try BodyTree.collectTaggedMembers(sema, body_tree, .z_task, &task_insts, gpa);
    for (task_insts.items) |inst| {
        const ty = AirView.dataOf(sema, inst).ty_op.ty;
        AirView.setTag(sema, inst, .bitcast);
        AirView.dataPtrOf(sema, inst).* = .{ .ty_op = .{ .ty = ty, .operand = task_arg.toRef() } };
    }
}

/// Lower one zfn body with the flat emitter under a snapshot: it owns the whole body or none of
/// it. The snapshot opens before the drive expansion, so a drive refusal restores the rewrite; the
/// frame, plan and emission that follow are covered by the same snapshot. The frame keys are
/// dropped too, because publication happens mid-plan -- before a spawn expansion and a plan rebuild
/// that can still fail -- so a failed path may have registered one. The entry's rule is "failure
/// means nothing registered", and this line is what makes it true wherever the path ends.
pub fn lowerZFnBody(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    var snapshot = try AirSnapshot.capture(sema);
    defer snapshot.release(sema);
    // The drive expansion appends and rewrites, so it belongs inside the transaction: a refusal
    // must leave the body as Sema handed it over, not half-expanded. A body with no
    // `z_resume`/`z_cancel` skips the walk; `z_spawn` sites stay for `lowerZFnBodyInner`, which
    // expands them after the frame is published.
    var drive_count: u32 = 0;
    for (sema.air_instructions.items(.tag)) |tag| {
        switch (tag) {
            .z_resume, .z_cancel => drive_count += 1,
            else => {},
        }
    }
    if (drive_count > 0) {
        TaskDrive.expand(pt, sema, sink) catch |err| {
            // Same shape as the inner catch below: a refusal is already in the sink, so restore
            // the snapshot and drop the frame keys before returning the tag. A transport error
            // keeps travelling and does not restore, exactly as the `try` this replaced did.
            try sink.absorb(err);
            snapshot.restore(sema);
            dropFrameKeys(pt, func_index);
            return error.ZLoweringFail;
        };
    }
    lowerZFnBodyInner(pt, func_index, sema, sink) catch |err| {
        // The reason, if this was a refusal, is already in the sink. A transport error keeps
        // travelling, exactly as the `try` this replaced did: an OOM return does not restore.
        try sink.absorb(err);
        snapshot.restore(sema);
        dropFrameKeys(pt, func_index);
        return error.ZLoweringFail;
    };
    if (try AirChecks.checkLowered(sema)) |violation| {
        log.debug("rollback: func={d}", .{@intFromEnum(func_index)});
        snapshot.restore(sema);
        dropFrameKeys(pt, func_index);
        return sink.refuse(.{ .internal = .{ .check = .{ .lowered_air = violation } } });
    }
}

/// Lower one zfn body: plan it, lay its frame out, expand its spawn sites, emit the flat body and
/// check it before handing it back.
///
/// The stages below run in the only order that works, and each one names what breaks when it moves,
/// because the order is this function's content rather than its presentation:
///
///   . plan layer     — the body tree, plan and audit describe the body before this function
///                      appends anything, so they run first; the body list is copied out for the same
///                      reason, since a later append moves the storage a live slice points into.
///   . scope gate     — refusals here cost nothing: this function has not appended anything yet, so
///                      a refusal leaves the instruction stream exactly as the caller's snapshot will
///                      restore it.
///   . first growth   — the try stand-ins appear here and never earlier: the walk below orders them
///                      like any other definition, so they must exist before it starts.
///   . layout         — the frame asks the emission order for its evidence (the segment a value lives in,
///                      derived from emission position) and takes its spill slots from the plan, so
///                      both have to be
///                      complete; the slot maps it fills are what the prologue rewrites through.
///   . publish        — the frame is registered before the spawn sites expand, because a site sizes
///                      the spawned task's allocation from the target frame, and that is also what lets
///                      a worker spawn its own type.
///   . expand         — expansion mutates bodies, so the plan is rebuilt over the new AIR and
///                      `FrameSignature` proves the rebuild still asks for the published layout.
///                      The placement audit follows that rebuild: its register-value denominator
///                      comes from the rebuilt spill record, not the layout-time one.
///   . prologue       — the shared material is laid down after the expansion (it must describe the
///                      final bodies) and before any body is emitted, because the bodies use it; the
///                      argument definitions and the frame access come first for that reason.
///   . emission       — the walk lays down every plan body, then the two terminal tails: a body that
///                      runs off its end falls through into the tail that follows it.
///   . verification   — the finished body is checked before it is committed, and the cleanup contract
///                      reads what emission recorded.
fn lowerZFnBodyInner(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    // The plan layer reads the AIR through fresh `AirView.of(sema)` calls and index reads; no view
    // is held across the first growth below.
    // The table lengths before this pass appends anything: an AIR index at or past the instruction
    // length names material this pass built, and either length changing below the read-only half
    // would dangle every body slice copied from it.
    const entry_air_len = sema.air_instructions.len;
    const entry_extra_len = sema.air_extra.items.len;
    log.debug("plan: func={d} air_len={d}", .{ @intFromEnum(func_index), entry_air_len });

    // ---- Plan layer (read-only) ----
    // A spawn site is still a z instruction here (a zfn body expands its sites after this
    // layout), but its first drive is an ordinary `.call`: no walk has to skip anything, so the
    // layout matches the body the emitter lays down once the sites are expanded.
    var session: PlanSession = undefined;
    PlanSession.init(&session, pt, sema, func_index, sink);
    defer session.deinit();
    try PlanSession.build(&session);

    // ---- Scope gate (no appends before this point) ----
    const drive_status_ty = TaskHead.publishedDriveStatusType(zcu) orelse
        return sink.refuse(FailureChannel.decodeAirFailure("plan-drive-status-missing"));
    const user_ret = zcu.zUserRetTypeOf(func_index);
    var result_ty = Type.fromInterned(user_ret orelse
        return sink.refuse(FailureChannel.decodeAirFailure("no-ret-ty")));
    // z-dialect: an inferred error set resolves at body end (this body is fully analyzed by
    // pass time); size the concrete union, and fail loudly while it is still open.
    if (try TypeFacts.resolveInferredErrorSetUnion(pt, result_ty)) |resolved| {
        result_ty = resolved;
    } else {
        return sink.refuse(FailureChannel.decodeAirFailure("plan-ies-unresolved"));
    }
    // A result with no runtime bits has no location to hand a child: this body builds no result
    // material, and it passes a typed null on (`emitChildCall`) while its own `ret` stores nothing
    // (`emitRet`). `void` is the common case, but every zero-width type takes the same path.
    const result_has_bits = result_ty.hasRuntimeBits(zcu);
    // The prologue re-emits the parameter loads and the return pointer, and the walker
    // rewrites every argument use; the body walk skips `.arg` and the value-carrying debug
    // records, so what remains is a plan over blocks and branches.
    var main_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer main_owned.deinit(gpa);
    try main_owned.appendSlice(gpa, AirView.mainBodyRef(sema).get());
    const main = main_owned.items;
    if (main.len == 0) {
        return sink.refuse(FailureChannel.decodeAirFailure("empty-main"));
    }
    var params = try splitBodyParams(sema, main, gpa, sink);
    defer params.deinit(gpa);
    // The frame's parameter section is built from this `.arg` sequence and every site addresses it by
    // slot position, so the sequence has to be the declared runtime parameter list with the
    // single-valued parameters removed -- the rule `paramNeedsSlot` states. Read-only, and before the
    // first growth below, so a drift fails before anything is appended or published.
    try assertParamSlotSequence(pt, sema, func_index, params.user_param_insts.items);
    // `@task()` reads the body's own task pointer, which the zfn ABI already passes as a hidden
    // parameter: rewrite the z instruction into the bitcast that names it, the same rewrite the leaf makes,
    // so the walk lays it down as an ordinary value and the cross-suspend analysis sees a value
    // rather than a z instruction.
    try lowerZTaskInst(sema, &session.body_tree, params.task, gpa);
    // The tables are built before the frame (it sizes what they ask for) and keep filling while the
    // frame fills the slot maps; the prologue then rewrites the call arguments in place.
    var tables = try PlanTables.build(&session);
    defer tables.deinit(gpa);

    // ---- Cross-suspend analysis ----
    // The try lowering below is the pass's first AIR growth, and it has to sit here rather than in
    // the frame block: the recording orders a lowered try through the two stand-ins that stand in
    // its place, so they have to be in the AIR before the recording begins. From that append on,
    // nothing reads the body through the view captured at the top; those reads go by index.
    // A value the spill analysis keeps in a register must not be read across a suspend point: the
    // resume edge enters at a continuation label that no pre-suspend definition dominates. Deriving
    // the plan from the emission order makes the criterion data flow rather than shape, so a scalar
    // and an aggregate take the same path. Runs before the frame, because the slots it asks for are
    // part of the layout.
    // The read-only half ends here, and that is pinned rather than stated: an append to either AIR
    // table above this line would invalidate the body list copied at the top and every table built
    // over Sema-era indices, and the damage would surface as a dangling slice rather than as a wrong
    // answer. The try stand-ins are the first growth on purpose.
    if (sema.air_instructions.len != entry_air_len or sema.air_extra.items.len != entry_extra_len) {
        abortCompilation(
            "plan layer appended AIR tables before the first growth: air {d}->{d} extra {d}->{d}",
            .{ entry_air_len, sema.air_instructions.len, entry_extra_len, sema.air_extra.items.len },
        );
    }
    try lowerTries(&session, &tables);
    try PlanSession.buildEmissionAnalysis(&session);
    // The call-result delivery policy asks who reads each result, and the emission order's users
    // index is that answer; the layout below asks for the slots it requests, so it runs here.
    try tables.collectCallResults(pt, sema, &session.emission_order, result_ty);
    // A `loop_switch_br` is the switch a `continue :label <operand>` returns to: each non-zero-width
    // operand gets an entry-zone alloca that the head stores and loads and every dispatch stores back
    // (the slot only has to survive the back edge inside one drive). The containers come from every
    // body the body tree tabled -- a cleanup holds one too -- collected before any append below.
    var loop_switch_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer loop_switch_insts.deinit(gpa);
    try BodyTree.collectTaggedMembers(sema, &session.body_tree, .loop_switch_br, &loop_switch_insts, gpa);

    // ---- Mutation point ----
    // The emission owns the material it lays down: the frame layout, the emitted body, the writer
    // and the prologue/emitter state. The plan outputs above stay in this frame and are borrowed
    // by the emission, so their `defer`s outlive the emission's own cleanup.
    var emission: BodyEmission = undefined;
    emission.init(.{
        .pt = pt,
        .sema = sema,
        .failures = sink,
        .func_index = func_index,
        .session = &session,
        .tables = &tables,
        .main = main,
        .params = &params,
        .drive_status_ty = drive_status_ty,
        .result_ty = result_ty,
        .result_has_bits = result_has_bits,
    });
    defer emission.deinit();
    try emission.layout(loop_switch_insts.items);
    try emission.publish();
    try emission.expand();
    try emission.auditPlacement();
    try emission.prologue();
    try emission.emit();
    try emission.verify();
}

/// The plan outputs `BodyEmission` borrows. Grouping them keeps `init` from taking twelve
/// positional values; the object copies the values, never the allocations.
const BodyEmissionInputs = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    failures: *FailureChannel.FailureSink,
    func_index: InternPool.Index,
    session: *PlanSession,
    tables: *PlanTables,
    main: []const Air.Inst.Index,
    params: *const ZFnParams,
    drive_status_ty: Type,
    result_ty: Type,
    result_has_bits: bool,
};

/// The material the emission half of one zfn body owns: the frame layout, the body list the walk
/// fills, the writer that appends to `air_extra`, and the prologue/emitter state built over them.
/// The plan outputs stay in `lowerZFnBodyInner` and are borrowed here, so this object never owns
/// the session, the tables, the parameter list, or the result type.
const BodyEmission = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    gpa: std.mem.Allocator,
    failures: *FailureChannel.FailureSink,
    func_index: InternPool.Index,

    // Plan outputs, borrowed from the driver. The driver's `defer`s outlive this object's.
    session: *PlanSession,
    tables: *PlanTables,
    main: []const Air.Inst.Index,
    params: *const ZFnParams,
    drive_status_ty: Type,
    result_ty: Type,
    result_has_bits: bool,

    // Material the emission creates and owns.
    base_refs: BaseRefs,
    writer: AirWriter,
    emitted_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// The emitter's claim about which instruction each run of `emitted_body` implements. The edge
    /// check reads it; nothing else does, and the body list is meaningless without it (a branch tag
    /// has no instruction of its own in the flat body).
    member_marks: std.ArrayListUnmanaged(OriginMarks.Mark) = .empty,
    child_ty: ?Type = null,
    slot_layout: SlotLayout = .{},
    frame_access: FrameLayout.FrameAccess,
    result_ptr: ?ResultPointer = null,
    loads_before: LoadsBefore = .{},
    store_by_def: StoreByDef = .{},
    cleanup_bodies_spliced: u32 = 0,

    fn init(self: *BodyEmission, inputs: BodyEmissionInputs) void {
        self.* = .{
            .pt = inputs.pt,
            .sema = inputs.sema,
            .gpa = inputs.pt.zcu.gpa,
            .failures = inputs.failures,
            .func_index = inputs.func_index,
            .session = inputs.session,
            .tables = inputs.tables,
            .main = inputs.main,
            .params = inputs.params,
            .drive_status_ty = inputs.drive_status_ty,
            .result_ty = inputs.result_ty,
            .result_has_bits = inputs.result_has_bits,
            .base_refs = undefined,
            .writer = .{ .sema = inputs.sema },
            .emitted_body = .empty,
            .member_marks = .empty,
            .child_ty = null,
            .slot_layout = .{},
            .frame_access = undefined,
            .result_ptr = null,
            .loads_before = .{},
            .store_by_def = .{},
            .cleanup_bodies_spliced = 0,
        };
    }

    fn deinit(self: *BodyEmission) void {
        self.store_by_def.deinit(self.gpa);
        self.loads_before.deinit(self.gpa);
        self.slot_layout.deinit(self.gpa);
        self.emitted_body.deinit(self.gpa);
        self.member_marks.deinit(self.gpa);
    }

    /// Lay the frame out and take the slot maps from the plan. This is the mutation point: the
    /// allocas `SlotLayout.init` issues are the first instructions the emission appends, and every
    /// read after them goes by index.
    fn layout(self: *BodyEmission, loop_switch_insts: []const Air.Inst.Index) FailureChannel.Error!void {
        self.base_refs = try BaseRefs.derive(self.pt, self.drive_status_ty, self.session.plan.pc_ty);
        const child: SlotLayout.ChildSlot = SlotLayout.ChildSlot.init(self.pt, &self.tables.call_site_of);
        self.child_ty = child.ty;
        self.slot_layout = try SlotLayout.init(self.pt, self.sema, .{
            .session = self.session,
            .tables = self.tables,
            .user_param_insts = self.params.user_param_insts.items,
            .loop_switch_insts = loop_switch_insts,
            .child = child,
            .writer = &self.writer,
            .emitted_body = &self.emitted_body,
        });
        // The frame-byte report slices every group window, and the placement audit later walks the
        // locals group through the same boundaries. Check them against the slot list here, so a
        // mis-offset fails before either report derives counts from it.
        self.slot_layout.frame.assertLayout();
        try PlacementAudit.reportFrameBytes(self.pt, &self.slot_layout);
    }

    /// Report the placement tallies after the final plan rebuild. The frame maps are fixed by
    /// `layout` and proved unchanged by `FrameSignature`; the spill record is re-derived by `expand`,
    /// and its register-value denominator is the one the emitted body actually has.
    fn auditPlacement(self: *BodyEmission) FailureChannel.Error!void {
        try PlacementAudit.report(self.pt, self.sema, self.tables, &self.slot_layout, &self.session.spill);
    }

    /// Publish the frame before the spawn sites expand: a site sizes the spawned task's allocation
    /// from the target frame and types its prologue from it, so a worker spawning its own type reads
    /// the frame of the body it is inside, and a mutual pair reads the partner's layout, which that
    /// partner published before it expanded anything. A body that fails after this point drops the
    /// entry again (`dropFrameKeys`).
    ///
    /// One key, one layout: the instance. A generic template's instances size their frames from their
    /// own parameters (`byLen(N = 0)` and `byLen(N = 4)` differ), so a template-level key could only
    /// hold the last instance that published and would be wrong for every other one.
    /// `zfn_user_ret_types` keeps its template key because its answer does not vary by instance;
    /// the task head is the compilation-wide `z_task_ty`, and the frame table never registers a
    /// template key.
    fn publish(self: *BodyEmission) FailureChannel.Error!void {
        const zcu = self.pt.zcu;
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        try zcu.zfn_frame_types.put(self.gpa, self.func_index, self.slot_layout.frame_ty.toIntern());
    }

    /// Expand every spawn site after the frame is published and before the walk lays the body
    /// down. The expansion reports how many sites it changed and which ones were rewritten in place;
    /// the count, not an instruction-count side effect, triggers the plan rebuild, and the rewritten
    /// indices extend `FrameSignature`'s operand scan past the instructions it appended. The proof
    /// still asks whether the rebuilt plan fits the published layout instead of assuming it. The tag
    /// scan is only an early exit for the common spawn-free body.
    fn expand(self: *BodyEmission) FailureChannel.Error!void {
        var has_spawn_site = false;
        for (self.sema.air_instructions.items(.tag)) |tag| {
            if (tag == .z_spawn) {
                has_spawn_site = true;
                break;
            }
        }
        if (!has_spawn_site) return;
        var signature = try FrameSignature.capture(self.gpa, self.session);
        defer signature.deinit(self.gpa);
        var expansion: TaskSpawn.Expansion = .{};
        defer expansion.deinit(self.gpa);
        try TaskSpawn.expand(self.pt, self.sema, self.failures, &expansion);
        if (expansion.count != 0) {
            try self.session.rebuild();
            try signature.assertMatches(.{
                .session = self.session,
                .layout = &self.slot_layout,
                .rewritten_insts = expansion.rewritten_insts.items,
            });
        }
    }

    /// Lay down the shared material every body reads: the user `.arg` placeholders, the frame and
    /// result pointers, the parameter reads, the spill stores and the container/call/yield reads.
    /// It runs after the expansion (it must describe the final bodies) and before any body is
    /// emitted, because the bodies use it.
    fn prologue(self: *BodyEmission) FailureChannel.Error!void {
        const pt = self.pt;
        const sema = self.sema;
        const gpa = self.gpa;
        const frame_ty = self.slot_layout.frame_ty;
        const frame_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(pt, frame_ty)).toIntern());
        // User `.arg` instructions stay in the emitted body even though the lowered ABI has no LLVM
        // parameter for them: the backend's `airArg` advances its parameter ordinal per AIR `.arg` and
        // answers `undef` for the leading user ones. Dropping them would shift the hidden triple onto
        // the user positions. Their reads are redirected below; the emitted `undef` has no consumer.
        for (self.main) |inst| {
            if (AirView.tagOf(sema, inst) == .arg) try self.emitted_body.append(gpa, inst);
        }
        const frame_access = try FrameLayout.emitFrameAccess(
            &self.writer,
            frame_ptr_ty_ref,
            self.params.frame.toRef(),
            self.base_refs.pc_ptr_ty_ref,
        );
        const frame_ptr_inst = frame_access.frame_ptr_inst;
        try self.emitted_body.appendSlice(gpa, &.{ frame_ptr_inst, frame_access.pc_ptr_inst });
        // The result pointer is the shared delivery location; a body whose result has no runtime bits
        // has none, so it emits no material and its call sites hand the callee a null.
        const result_ptr: ?ResultPointer = if (!self.result_has_bits) null else try FrameLayout.emitResultPointer(
            pt,
            &self.writer,
            self.base_refs.anyopaque_ptr_ty_ref,
            self.params.result.toRef(),
            self.result_ty,
        );
        if (result_ptr) |ptr| try self.emitted_body.appendSlice(gpa, &ptr.insts);
        self.frame_access = frame_access;
        self.result_ptr = result_ptr;
        var body_prologue: BodyPrologue = .{
            .pt = pt,
            .func_index = self.func_index,
            .sema = sema,
            .gpa = gpa,
            .writer = &self.writer,
            .emitted_body = &self.emitted_body,
            .tables = self.tables,
            .layout = &self.slot_layout,
            .spill = &self.session.spill,
            .emission_order = &self.session.emission_order,
            .graph = &self.session.graph,
            .params = self.params.*,
            .frame_ptr_inst = frame_ptr_inst,
            .result_ptr = result_ptr,
            .loads_before = &self.loads_before,
            .store_by_def = &self.store_by_def,
            .failures = self.failures,
        };
        try body_prologue.rewriteStorage();
        try body_prologue.emitSpills();
        try body_prologue.serveContainerReads();
        try body_prologue.serveCallResultReads();
        try body_prologue.serveYieldReads(self.params.task);
        try body_prologue.serveZeroWidthReads();
    }

    /// Lay down the entry dispatch, the recursive body walk and the yield/done exit pair. The
    /// emitter is a local: only its cleanup count survives, because `verify` compares it with the
    /// body tree's count after the emitter's own lists are released.
    fn emit(self: *BodyEmission) FailureChannel.Error!void {
        const gpa = self.gpa;
        const frame = &self.slot_layout.frame;
        // A leaf body has no child zone: it is asked for its slot only where a call site names it.
        const child_slot = if (frame.window(.child).len() == 0) 0 else frame.childSlot();
        // Entry dispatch: the pc is a dense index, so the table is the entry label plus every
        // continuation, in suspend-point order, and case k jumps to the k'th entry of that table.
        // checkPlan proved every site carries a continuation label, so the lookup cannot miss; a
        // miss here would be the plan and its own audit disagreeing, which is not a program shape.
        const entry_label = self.session.plan.body_label_of.items[0];
        var dispatch_labels: std.ArrayListUnmanaged(u32) = .empty;
        defer dispatch_labels.deinit(gpa);
        try dispatch_labels.append(gpa, entry_label);
        for (self.session.plan.suspend_points.items) |suspend_point| {
            try dispatch_labels.append(gpa, requirePresent(
                self.session.plan.continuation_label_of.get(suspend_point),
                "suspend point without a continuation label: inst={d}",
                .{@intFromEnum(suspend_point)},
            ));
        }
        const entry = try FrameLayout.emitEntryDispatch(
            &self.writer,
            self.frame_access.pc_ptr_inst.toRef(),
            self.base_refs.pc_ty,
            dispatch_labels.items,
        );
        try self.emitted_body.appendSlice(gpa, &.{ entry.pc_load_inst, entry.dispatch_inst });
        try self.emitted_body.append(gpa, try self.writer.appendZLabel(entry_label));
        // Recursive emission: the prologue has laid down the shared material, and the walk lays
        // down the bodies from the plan. Every step runs under the caller's snapshot, so a failure
        // anywhere leaves the AIR as it was.
        var emitter: Emitter = .{
            .pt = self.pt,
            .sema = self.sema,
            .gpa = gpa,
            .failures = self.failures,
            .writer = self.writer,
            .body_tree = &self.session.body_tree,
            .plan = &self.session.plan,
            .base_refs = self.base_refs,
            .frame_access = self.frame_access,
            .result_ptr = self.result_ptr,
            .child_slot_ty = self.child_ty,
            .task_arg_ref = self.params.task.toRef(),
            .child_slot = child_slot,
            .done_label = self.session.plan.label_count,
            .yield_label = self.session.plan.label_count + 1,
            .next_label = self.session.plan.label_count + 2,
            .tables = self.tables,
            .layout = &self.slot_layout,
            .emitted_body = &self.emitted_body,
            .marks = &self.member_marks,
            .store_by_def = &self.store_by_def,
            .loads_before = &self.loads_before,
        };
        defer emitter.deinit();
        try emitter.emitBody(0, null);
        // The exit pair and the per-site yielded edges are emitted together: their order is an
        // emitter invariant, not a sequence this driver has to keep in sync.
        try emitter.emitExitTail();
        // The walk is the only place a registered load or store can be laid down, so the totals
        // are the proof that every registration found its instruction.
        emitter.assertSplicesLaid();
        self.cleanup_bodies_spliced = emitter.cleanupBodiesSpliced();
    }

    /// Check the finished body before the pass commits, so a structural mistake fails and names
    /// itself instead of reaching the backend as a broken module. The cleanup count is the one
    /// piece the local emitter left behind for the cancel-cleanup wiring contract.
    fn verify(self: *BodyEmission) FailureChannel.Error!void {
        const sema = self.sema;
        const gpa = self.gpa;
        const frame_ty = self.slot_layout.frame_ty;
        try EmittedBody.check(
            sema,
            self.emitted_body.items,
            self.frame_access.frame_ptr_inst,
            if (self.result_ptr) |rp| rp.resultPtrInst() else null,
            self.session.plan.label_count,
            self.session.plan.label_count + 1,
            self.session.plan.missed_refs,
            gpa,
            self.failures,
        );
        // The placement was decided before the spawn prologue and the emitter's appends existed; this
        // is the same invariant asserted again on the body the backend will see. `try` belongs to the
        // operand walk's allocation failure, not to the assertion.
        try EmittedBody.assertAllocPlacements(
            sema,
            self.emitted_body.items,
            &self.slot_layout,
            &self.session.emission_order,
            &self.session.graph,
            gpa,
        );
        // The ABI's hidden-parameter promises (the backend states each region's alignment and extent)
        // hold only while no access spans two regions; the rule and its two supporting facts are on the
        // check itself.
        EmittedBody.assertHiddenRegionsStayTyped(sema, self.emitted_body.items, self.tables.task_ty, frame_ty);
        // The graph sized the frame before the emitter ran, so every edge it derived has to be a
        // transfer the emitted body performs and every transfer has to be one it derived. A
        // disagreement is silent in every later check: the placement walks the graph, and a missing
        // edge there leaves a value in a register across a suspension.
        try EmittedBody.assertGraphEdges(
            sema,
            self.emitted_body.items,
            self.member_marks.items,
            &self.session.emission_order,
            &self.session.body_tree,
            &self.session.graph,
            gpa,
        );
        try self.writer.setMainBody(self.emitted_body.items);
        log.debug("emit: func={d} bodies={d} suspend_points={d}", .{
            @intFromEnum(self.func_index), self.session.plan.body_label_of.items.len, self.session.plan.suspend_points.items.len,
        });
        // Cancel-cleanup wiring contract: every cleanup body this plan holds must have been spliced onto
        // its site's cancel arm. A cleanup tabled but never spliced would leave the scopes the caller
        // body had entered unrun while the task still reports `.canceled`, so this aborts rather than refusing
        // -- a refusal would read as an unsupported shape instead of the bug it is. The two sides are
        // independent: the body tree counts what the plan holds, the emitter counts what it laid down,
        // and a site whose guard was elided while a cleanup exists fails here instead of dropping it.
        var cleanup_body_count: u32 = 0;
        for (self.session.body_tree.bodies.items) |info| {
            if (info.body_kind == .cleanup_body) cleanup_body_count += 1;
        }
        if (self.cleanup_bodies_spliced != cleanup_body_count) abortCompilation(
            "cancel cleanup bodies spliced={d} tabled={d}",
            .{ self.cleanup_bodies_spliced, cleanup_body_count },
        );
    }
};

/// Put a flag and a payload read in the place of every try in the walked bodies. Air defines a
/// try as a payload value plus an error path that always returns; the backend would lay that
/// path down itself, with a plain AIR `ret` the zfn ABI has to rewrite, so the flat path takes
/// the instruction apart instead. Each consumer is re-pointed at the payload read, which makes
/// the value an ordinary register value the cross-suspend analysis can carry. The instruction
/// itself keeps its shape, so the body tree still finds the error path it owns, and the emitter
/// lays the path down with the rest of the body.
fn lowerTries(session: *PlanSession, tables: *PlanTables) FailureChannel.Error!void {
    const pt = session.pt;
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const plan = &session.plan;
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    const ip = &zcu.intern_pool;
    // No appends while a body slice is borrowed, so the tries are collected first.
    var tries: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer tries.deinit(gpa);
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = BodyTree.bodyRefById(sema, body_tree, @intCast(body_id)) orelse
            return session.failures.refuse(FailureChannel.decodeAirFailure("try-lower"));
        var cursor = members.cursor();
        while (cursor.next()) |inst| {
            switch (AirView.tagOf(sema, inst)) {
                .@"try", .try_cold, .try_ptr, .try_ptr_cold => try tries.append(gpa, inst),
                else => {},
            }
        }
    }
    if (tries.items.len == 0) return;
    var writer: AirWriter = .{ .sema = sema };
    for (tries.items) |inst| {
        const pointer_operand = switch (AirView.tagOf(sema, inst)) {
            .try_ptr, .try_ptr_cold => true,
            else => false,
        };
        // The appends below move the AIR arrays, so the instruction and its type are read
        // through a view taken for this try. A view captured before the loop would still point
        // at the old arrays once the first pair of stand-ins grew them (use_after_growth).
        const data = AirView.dataOf(sema, inst);
        const operand: Air.Inst.Ref = if (pointer_operand)
            AirView.headerOf(sema, Air.TryPtr, inst, data.ty_pl.payload).data.ptr
        else
            data.pl_op.operand;
        const result_ty = AirView.of(sema).typeOfIndex(inst, ip);
        const flag = try writer.appendInst(.{
            // Pointer operands read through is_non_err_ptr (same boolean contract as
            // is_non_err; the plain tag would hand codegen a pointer type it rejects).
            .tag = if (pointer_operand) .is_non_err_ptr else .is_non_err,
            .data = .{ .un_op = operand },
        });
        const payload = try writer.appendInst(.{
            .tag = if (pointer_operand) .unwrap_errunion_payload_ptr else .unwrap_errunion_payload,
            .data = .{ .ty_op = .{ .ty = Air.internedToRef(result_ty.toIntern()), .operand = operand } },
        });
        try plan.lowered_try_of.put(gpa, inst, .{ .flag_inst = flag, .payload_inst = payload });
    }
    // The stand-ins are not body members, so every instruction has to be asked whether it names a
    // try. One read-only pass collects each instruction's operands; the writable walk then runs only
    // for the pairs that actually name one, because a rewrite per try would walk the whole AIR once
    // per try. A user outside every body is never emitted, and its operand is left alone.
    var walker: ReadOnlyWalker = .{ .sema = sema };
    var rewriter: WritableWalker = .{ .sema = sema };
    var collected: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer collected.deinit(gpa);
    const live_count: u32 = @intCast(sema.air_instructions.len);
    for (0..live_count) |user_idx| {
        const user: Air.Inst.Index = @enumFromInt(user_idx);
        collected.clearRetainingCapacity();
        const collected_outcome = try Operands.walk(&walker, user, .{ .collect = &collected });
        if (!collected_outcome.ok) {
            return session.failures.refuse(FailureChannel.instructionFailure("operand-walk", AirView.tagOf(sema, user)));
        }
        for (collected.items) |operand| {
            if (operand == user) continue; // a self-reference is not a use the rewrite could drop
            const lowered = plan.lowered_try_of.get(operand) orelse continue;
            const outcome = try Operands.walk(&rewriter, user, .{
                .replace = .{ .old = operand, .new = lowered.payload_inst.toRef() },
            });
            if (!outcome.ok) {
                return session.failures.refuse(FailureChannel.instructionFailure("operand-walk", AirView.tagOf(sema, user)));
            }
            // The collect walk just reported this operand, so the replace walk has to find it: the
            // two walks share one arm list, and an answer that differed would send the rewrite to a
            // different instruction than the one that was read.
            alwaysAssert(outcome.found, "a collected operand was not replaced: use_inst={d} def_inst={d}", .{
                @intFromEnum(user), @intFromEnum(operand),
            });
            // A `z_call` keeps its arguments on the inner call, and the site copied them when it
            // was decoded. The walk above reaches that inner table, so the copy is relinked with it:
            // the same pairing `SlotLoads.redirectRead` performs for the prologue's rewrites, and
            // the one place where a call argument could otherwise be left naming the try.
            if (tables.call_site_of.getPtr(user)) |site| site.relinkArg(operand, lowered.payload_inst.toRef());
        }
        // A payload word the walk does not report can still name a try. Asking the raw window for the
        // whole replacement set answers that in one scan per instruction, where a probe per try would
        // re-scan the same payload once per try, and the scan skips the targets the walk did report:
        // those are rewritten above, so a hit that survives the filter is the walk's blind spot and
        // the body is refused instead of shipping a use of an instruction nothing lays down.
        const hit = Operands.findPayloadRefIn(sema, user, &plan.lowered_try_of, collected.items) orelse continue;
        Operands.reportMissedRef(sema, user, hit.target, hit.offset);
        return session.failures.refuse(FailureChannel.decodeAirFailure("try-lower"));
    }
}
