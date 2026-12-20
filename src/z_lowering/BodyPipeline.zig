//! Body pipeline in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirChecks = @import("./AirChecks.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const AirWriter = @import("./AirWriter.zig");
const InstWriter = @import("./InstWriter.zig");
const BodyPrologue = @import("./BodyPrologue.zig");
const BodyTree = @import("./BodyTree.zig");
const EmittedBody = @import("./EmittedBody.zig");
const Emitter = @import("./Emitter.zig");
const FailureChannel = @import("./FailureChannel.zig");
const LoweredTry = @import("./LoweredTry.zig");
const FrameLayout = @import("./FrameLayout.zig");
const OriginMarks = @import("./OriginMarks.zig");
const ParamFact = @import("./ParamFact.zig");
const PlacementAudit = @import("./PlacementAudit.zig");
const PlanSession = @import("./PlanSession.zig");
const PlanTables = @import("./PlanTables.zig");
const SlotLayout = @import("./SlotLayout.zig");
const SpliceTables = @import("./SpliceTables.zig");
const TaskDrive = @import("./TaskDrive.zig");
const ZFnAbi = @import("./ZFnAbi.zig");
const TaskSpawn = @import("./TaskSpawn.zig");
const TypeFacts = @import("./TypeFacts.zig");
const FrameSignature = @import("./FrameSignature.zig");
const LoadsBefore = SpliceTables.LoadsBefore;
const ResultPointer = FrameLayout.ResultPointer;
const StoreByDef = SpliceTables.StoreByDef;
const abortCompilation = FailureChannel.abortCompilation;
const requirePresent = FailureChannel.requirePresent;
const log = FailureChannel.log;

/// The AIR snapshot is owned by the transaction in `lowerZFnBody`, the only place that rolls back.
/// Restore returns the body to what Sema handed over, so a failed attempt leaves its z instructions
/// in place, where the pass names them and fails the compilation. It is the institutional backstop
/// of the mutate-then-read-only principle: every body handle is a function-local `BodyRef`, none
/// outlives the attempt that created it, and restore is the only length shrink in the pass. Side maps
/// are attempt-locals too; published frame and parameter facts are dropped explicitly by
/// `dropPublication`.
///
/// `extra` is copied fully, including hidden-operand backfills and other in-place overwrite entries,
/// with the `main_block` entry restored together. A rewritten cancel cleanup rides on the same copy:
/// its range lives in the owning `z_call`'s payload below this length, so restoring the prefix puts
/// the old range back without a second ledger.
const AirSnapshot = struct {
    tags: []Air.Inst.Tag = &.{},
    datas: []Air.Inst.Data = &.{},
    extra: []u32 = &.{},

    fn capture(sema: *Sema) Zcu.SemaError!AirSnapshot {
        const gpa = sema.gpa;
        const tags = try gpa.dupe(Air.Inst.Tag, sema.air_instructions.items(.tag));
        errdefer gpa.free(tags);
        const datas = try gpa.dupe(Air.Inst.Data, sema.air_instructions.items(.data));
        errdefer gpa.free(datas);
        const extra = try gpa.dupe(u32, sema.air_extra.items);
        errdefer gpa.free(extra);
        return .{ .tags = tags, .datas = datas, .extra = extra };
    }

    fn restore(self: *const AirSnapshot, sema: *Sema) void {
        @memcpy(sema.air_instructions.items(.tag)[0..self.tags.len], self.tags);
        @memcpy(sema.air_instructions.items(.data)[0..self.datas.len], self.datas);
        sema.air_instructions.len = self.tags.len;
        @memcpy(sema.air_extra.items[0..self.extra.len], self.extra);
        sema.air_extra.shrinkRetainingCapacity(self.extra.len);
    }

    fn release(self: *AirSnapshot, sema: *Sema) void {
        const gpa = sema.gpa;
        gpa.free(self.tags);
        gpa.free(self.datas);
        gpa.free(self.extra);
        self.* = .{};
    }
};

/// Rollback hygiene: drop this function's published frame type and parameter facts, so a later
/// call site that asks for a failed callee finds no layout or stale facts instead of an abandoned
/// record. `ensureFuncBodyUpToDate` reports the failure first and both readers fail on it, so the
/// removal is a second line of defence rather than the answer a reader relies on.
fn dropPublication(pt: Zcu.PerThread, func_index: InternPool.Index) void {
    const zcu = pt.zcu;
    // The table's readers and writers all take the compiler mutex: that is the protocol every z
    // table follows, and analysis runs every job on `PerThread.Id.main`, so the lock has no
    // contention today. A put can rehash, so the removal has to be inside the same discipline.
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    _ = zcu.zfn_frame_types.swapRemove(func_index);
    if (zcu.zfn_param_facts.fetchSwapRemove(func_index)) |entry| entry.value.deinit(zcu.gpa);
}

/// Split the body's `.arg` instructions at the hidden-parameter boundary. A body with fewer than
/// the hidden parameters cannot be lowered: the ABI always passes them, so the count is a
/// structural precondition of the zfn calling convention rather than a shape to support.
/// The count refusal goes to the body boundary's sink; the caller does not add a reason.
fn splitBodyParamInsts(
    sema: *const Sema,
    main: []const Air.Inst.Index,
    gpa: std.mem.Allocator,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!ZFnAbi.ParamInsts {
    var arg_count: u32 = 0;
    for (main) |inst| {
        if (AirView.tagOf(sema, inst) == .arg) arg_count += 1;
    }
    if (arg_count < ZFnAbi.z_hidden_param_count) {
        return sink.fail(.decodeAirFmt("arg-count", "arg_count={d}", .{arg_count}));
    }
    const user_param_count = arg_count - ZFnAbi.z_hidden_param_count;
    // The walk below assigns the hidden roles in `ZFnAbi.ZHiddenParam` order; `deinit` releases only the
    // user list, so registering the release before they are set cannot read the undefined fields.
    var param_insts: ZFnAbi.ParamInsts = .{
        .task = undefined,
        .frame = undefined,
        .result = undefined,
        .params = undefined,
    };
    errdefer param_insts.deinit(gpa);
    var seen: u32 = 0;
    for (main) |inst| {
        if (AirView.tagOf(sema, inst) != .arg) continue;
        seen += 1;
        if (seen <= user_param_count) {
            try param_insts.user_param_insts.append(gpa, inst);
            continue;
        }
        const hidden_index = seen - user_param_count - 1;
        const role = std.enums.values(ZFnAbi.ZHiddenParam)[@intCast(hidden_index)];
        switch (role) {
            .task => param_insts.task = inst,
            .frame => param_insts.frame = inst,
            .result => param_insts.result = inst,
            .params => param_insts.params = inst,
        }
    }
    return param_insts;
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
        const ty = InstView.dataAs(sema, inst, .ty_op).ty;
        InstWriter.setTag(sema, inst, .bitcast);
        InstWriter.setData(sema, inst, .ty_op, .{ .ty = ty, .operand = task_arg.toRef() });
    }
}

/// Lower one zfn body with the flat emitter under a snapshot: it owns the whole body or none of
/// it. The snapshot opens before the drive expansion, so a drive refusal restores the rewrite; the
/// frame, plan and emission that follow are covered by the same snapshot. The publication is
/// dropped too, because it happens mid-plan -- before a spawn expansion and a plan rebuild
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
            // the snapshot and drop the publication before returning the tag. A transport error
            // keeps travelling and does not restore, exactly as the `try` this replaced did.
            try sink.absorb(err);
            snapshot.restore(sema);
            dropPublication(pt, func_index);
            return error.ZLoweringFail;
        };
    }
    lowerZFnBodyInner(pt, func_index, sema, sink) catch |err| {
        // The reason, if this was a refusal, is already in the sink. A transport error keeps
        // travelling, exactly as the `try` this replaced did: an OOM return does not restore.
        try sink.absorb(err);
        snapshot.restore(sema);
        dropPublication(pt, func_index);
        return error.ZLoweringFail;
    };
    if (try AirChecks.checkLowered(sema)) |violation| {
        log.debug("rollback: func={d}", .{@intFromEnum(func_index)});
        snapshot.restore(sema);
        dropPublication(pt, func_index);
        return sink.fail(.{ .internal = .{ .check = .{ .lowered_air = violation } } });
    }
}

/// Lower one zfn body: plan it, lay its frame out, expand its spawn sites, emit the flat body and
/// check it before handing it back.
///
/// The stages below run in the only order that works, and each one names what breaks when it moves,
/// because the order is this function's content rather than its presentation:
///
///   . plan layer     -- the body tree, plan and audit describe the body before this function
///                      appends anything, so they run first; the body list is copied out for the same
///                      reason, since a later append moves the storage a live slice points into.
///   . scope gate     -- refusals here cost nothing: this function has not appended anything yet, so
///                      a refusal leaves the instruction stream exactly as the caller's snapshot will
///                      restore it.
///   . first growth   -- the try stand-ins appear here and never earlier; block-parameter
///                      materialization follows the try lowering, and both must exist before the
///                      emission order walks the body.
///   . layout         -- the frame asks the emission order for its evidence (the segment a value lives in,
///                      derived from emission position) and takes its spill slots from the plan, so
///                      both have to be
///                      complete; the slot maps it fills are what the prologue rewrites through.
///   . publish        -- the frame is registered before the spawn sites expand, because a site sizes
///                      the spawned task's allocation from the target frame, and that is also what lets
///                      a worker spawn its own type.
///   . expand         -- expansion mutates bodies, so the plan is rebuilt over the new AIR and
///                      `FrameSignature` proves the rebuild still asks for the published layout.
///                      The placement audit follows that rebuild: its register-value denominator
///                      comes from the rebuilt spill record, not the layout-time one.
///   . prologue       -- the shared material is laid down after the expansion (it must describe the
///                      final bodies) and before any body is emitted, because the bodies use it; the
///                      argument definitions and the frame access come first for that reason.
///   . emission       -- the walk lays down every plan body, then the two terminal tails: a body that
///                      runs off its end falls through into the tail that follows it.
///   . verification   -- the finished body is checked before it is committed, and the cleanup contract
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
    session.init(pt, sema, func_index, sink);
    defer session.deinit();
    // The first build runs before `PlanTables` exists, so it cannot materialize stack-merge
    // block parameters yet. `started` is still false, so this call only builds the plan.
    try session.build(&.{});

    // ---- Scope gate (no appends before this point) ----
    const drive_status_ty = ZFnAbi.publishedDriveStatusType(zcu) orelse
        return sink.fail(.decodeAir("plan-drive-status-missing"));
    const user_ret = zcu.zUserRetTypeOf(func_index);
    var result_ty = Type.fromInterned(user_ret orelse
        return sink.fail(.decodeAir("no-ret-ty")));
    // z-dialect: an inferred error set resolves at body end (this body is fully analyzed by
    // pass time); size the concrete union, and fail loudly while it is still open.
    if (try TypeFacts.resolveInferredErrorSetUnion(pt, result_ty)) |resolved| {
        result_ty = resolved;
    } else {
        return sink.fail(.decodeAir("plan-ies-unresolved"));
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
        return sink.fail(.decodeAir("empty-main"));
    }
    var param_insts = try splitBodyParamInsts(sema, main, gpa, sink);
    defer param_insts.deinit(gpa);
    // The frame's parameter section is built from this `.arg` sequence and every site addresses it by
    // slot position, so the sequence has to be the declared runtime parameter list with the
    // single-valued parameters removed -- the rule `paramNeedsSlot` states. Read-only, and before the
    // first growth below, so a drift fails before anything is appended or published.
    try ParamFact.assertArgSequence(pt, sema, func_index, param_insts.user_param_insts.items);
    // `@task()` reads the body's own task pointer, which the zfn ABI already passes as a hidden
    // parameter: rewrite the z instruction into the bitcast that names it, the same rewrite the leaf makes,
    // so the walk lays it down as an ordinary value and the cross-suspend analysis sees a value
    // rather than a z instruction.
    try lowerZTaskInst(sema, &session.body_tree, param_insts.task, gpa);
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
    try LoweredTry.lower(&session, &tables);
    // Materialize one `z_label(T)` per source container whose result is not `noreturn`, per
    // runtime-bit loop-switch head, and per stack-merge call site; re-point container readers at
    // their labels, then keep the call-site copies in step. This is the next growth after the
    // lowered tries: all of it happens inside the caller's snapshot and refreshes label ids from
    // the plan just built.
    try session.block_params.materialize(
        sema,
        &session.body_tree,
        &session.plan,
        tables.stack_param_merge_sites.items,
        sink,
    );
    tables.relinkBlockParams(&session.block_params);
    try session.buildEmissionAnalysis();
    // The parameter facts are classified from the finished emission order and suspension graph,
    // and must exist before the frame layout sizes `frame.params` from the `frame` parameters alone.
    var param_fact = try ParamFact.init(
        pt,
        sema,
        func_index,
        param_insts.user_param_insts.items,
        &session.emission_order,
        &session.graph,
    );
    defer param_fact.deinit(gpa);
    // The callee's own ret-location decision reads the raw AIR, before prologue rewriting and
    // before the frame is laid out: a `ret_ptr` whose access can reach a suspension (or escapes)
    // takes one frame locals slot and copies to the hidden result at terminal `ret_load`.
    try tables.decideRetLocation(pt, sema, &session.emission_order, &session.graph, result_ty);
    // The call-result delivery policy asks who reads each result, and the emission order's users
    // index is that answer; the layout below asks for the slots it requests, so it runs here.
    try tables.collectCallResults(pt, sema, &session.emission_order, result_ty);
    // ---- Mutation point ----
    // The emission owns the material it lays down: the frame layout, the emitted body, the writer
    // and the prologue/emitter state. The plan outputs above stay in this frame and are borrowed
    // by the emission, so their `defer`s outlive the emission's own cleanup.
    var emission: BodyEmission = undefined;
    emission.init(.{
        .pt = pt,
        .sema = sema,
        .failure_sink = sink,
        .func_index = func_index,
        .session = &session,
        .tables = &tables,
        .main = main,
        .param_insts = &param_insts,
        .param_fact = &param_fact,
        .drive_status_ty = drive_status_ty,
        .result_ty = result_ty,
        .result_has_bits = result_has_bits,
    });
    defer emission.deinit();
    try emission.layout();
    try emission.publish();
    try emission.expand();
    try emission.auditPlacement();
    try emission.prologue();
    try emission.emit();
    try emission.verify();
}

/// The plan outputs `BodyEmission` borrows. Grouping them keeps `init` from taking twelve
/// positional values; the object copies the values, never the allocations.
const BodyEmissionInput = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    failure_sink: *FailureChannel.FailureSink,
    func_index: InternPool.Index,
    session: *PlanSession,
    tables: *PlanTables,
    main: []const Air.Inst.Index,
    param_insts: *const ZFnAbi.ParamInsts,
    param_fact: *ParamFact,
    drive_status_ty: Type,
    result_ty: Type,
    result_has_bits: bool,
};

/// The material the emission half of one zfn body owns: the frame layout, the body list the walk
/// fills, the writer that appends to `air_extra`, and the prologue/emitter state built over them.
/// The plan outputs stay in `lowerZFnBodyInner` and are borrowed here, so this object never owns
/// the session, the tables, the parameter `.arg` indices, or the result type.
const BodyEmission = struct {
    // --- Shared lowering context ---
    /// Per-thread compiler context for frame layout and type facts.
    pt: Zcu.PerThread,
    /// Sema whose AIR the pipeline rewrites, expands, and commits.
    sema: *Sema,
    /// Allocator for owned frame, table, splice, and body state.
    gpa: std.mem.Allocator,
    /// Body boundary ledger where layout, spawn, and emission refusals are reported.
    failure_sink: *FailureChannel.FailureSink,
    /// The zfn being lowered, keyed in published frame and parameter facts.
    func_index: InternPool.Index,
    // --- Plan outputs borrowed from the driver ---
    /// Plan session owning the body tree, flat plan, block parameters, and analysis records.
    session: *PlanSession,
    /// Plan tables built for this body and finalized by layout and prologue phases.
    tables: *PlanTables,
    /// Original main-body member slice used to append `.arg` placeholders before prologue material.
    main: []const Air.Inst.Index,
    /// Split hidden and user `.arg` instruction indices for the lowered zfn.
    param_insts: *const ZFnAbi.ParamInsts,
    /// Classified parameter facts naming each parameter's passing mode and stack or frame location.
    param_fact: *ParamFact,
    /// Published drive status type used to derive ABI base refs.
    drive_status_ty: Type,
    /// Resolved zfn result type used to build the result pointer and emit returns.
    result_ty: Type,
    /// Whether the result type has runtime bits; false skips result-pointer material and stores.
    result_has_bits: bool,
    // --- Material created and owned by this emission ---
    /// Cached ABI refs and pointer types shared by the prologue and emitter.
    base_refs: ZFnAbi.BaseRefs,
    /// Writer that appends instructions and extra payloads to the AIR.
    writer: AirWriter,
    /// Emitted body under construction, in the order the pipeline lays instructions down.
    emitted_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// The emitter's claim about which instruction each run of `emitted_body` implements. The edge
    /// check reads it; nothing else does, and the body list is meaningless without it (a branch tag
    /// has no instruction of its own in the flat body).
    member_marks: std.ArrayListUnmanaged(OriginMarks.Mark) = .empty,
    /// Most general child frame type across call sites; null for a leaf body.
    child_ty: ?Type = null,
    /// Completed frame layout and placement maps shared with the emitter and verifier.
    slot_layout: SlotLayout = .{},
    /// Frame and pc pointers laid down by the prologue for the emitter.
    frame_access: FrameLayout.FrameAccess,
    /// Caller result pointer material for this body; null when the result has no runtime bits.
    result_ptr: ?ResultPointer = null,
    /// Load splice table filled by the prologue and consumed by the emitter.
    loads_before: LoadsBefore = .{},
    /// Store splice table filled by the prologue and consumed by the emitter.
    store_by_def: StoreByDef = .{},
    /// Cancel cleanups spliced onto call sites; `verify` compares the count with the body tree's total.
    cleanup_bodies_spliced: u32 = 0,

    fn init(self: *BodyEmission, input: BodyEmissionInput) void {
        self.* = .{
            .pt = input.pt,
            .sema = input.sema,
            .gpa = input.pt.zcu.gpa,
            .failure_sink = input.failure_sink,
            .func_index = input.func_index,
            .session = input.session,
            .tables = input.tables,
            .main = input.main,
            .param_insts = input.param_insts,
            .param_fact = input.param_fact,
            .drive_status_ty = input.drive_status_ty,
            .result_ty = input.result_ty,
            .result_has_bits = input.result_has_bits,
            .base_refs = undefined,
            .writer = .{ .sema = input.sema },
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
    fn layout(self: *BodyEmission) FailureChannel.Error!void {
        self.base_refs = try ZFnAbi.BaseRefs.derive(self.pt, self.drive_status_ty, self.session.plan.pc_ty);
        const child: SlotLayout.ChildSlot = SlotLayout.ChildSlot.init(self.pt, &self.tables.call_site_of);
        self.child_ty = child.ty;
        self.slot_layout = try SlotLayout.init(self.pt, self.sema, .{
            .session = self.session,
            .tables = self.tables,
            .param_fact = self.param_fact,
            .child = child,
            .writer = &self.writer,
            .emitted_body = &self.emitted_body,
        });
        // The frame-byte report slices every group window, and the placement audit later walks the
        // locals group through the same boundaries. Check them against the slot list here, so a
        // mis-offset fails before either report derives counts from it.
        self.slot_layout.frame.assertLayout();
        try PlacementAudit.reportFrameBytes(self.pt, &self.slot_layout, self.func_index);
    }

    /// Report the placement tallies after the final plan rebuild. The frame maps are fixed by
    /// `layout` and proved unchanged by `FrameSignature`; the spill record is re-derived by `expand`,
    /// and its register-value denominator is the one the emitted body actually has.
    fn auditPlacement(self: *BodyEmission) FailureChannel.Error!void {
        try PlacementAudit.report(self.pt, self.sema, self.tables, &self.slot_layout, &self.session.spill, self.func_index);
    }

    /// Publish the frame before the spawn sites expand: a site sizes the spawned task's allocation
    /// from the target frame and types its prologue from it, so a worker spawning its own type reads
    /// the frame of the body it is inside, and a mutual pair reads the partner's layout, which that
    /// partner published before it expanded anything. A body that fails after this point drops the
    /// publication again (`dropPublication`).
    ///
    /// One key, one layout: the instance. A generic template's instances size their frames from their
    /// own parameters (`byLen(N = 0)` and `byLen(N = 4)` differ), so a template-level key could only
    /// hold the last instance that published and would be wrong for every other one.
    /// `zfn_user_ret_types_by_nav` keeps the declaration nav key because a declared return type
    /// that is already concrete does not vary by instance; the task head is the compilation-wide
    /// `z_task_ty`, and the frame table never registers a template key.
    fn publish(self: *BodyEmission) FailureChannel.Error!void {
        const zcu = self.pt.zcu;
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        // Reserve both maps before either write commits. The two tables are one publication: a
        // failure after the frame key landed would leave a callee whose call sites see a frame but
        // no parameter facts. After the reservations neither write can fail.
        try zcu.zfn_frame_types.ensureUnusedCapacity(self.gpa, 1);
        try zcu.zfn_param_facts.ensureUnusedCapacity(self.gpa, 1);
        try self.param_fact.publishLocked(zcu, self.func_index);
        zcu.zfn_frame_types.putAssumeCapacity(self.func_index, self.slot_layout.frame_ty.toIntern());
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
        var signature = try FrameSignature.capture(self.gpa, self.session, self.tables);
        defer signature.deinit(self.gpa);
        var expansion: TaskSpawn.Expansion = .{};
        defer expansion.deinit(self.gpa);
        try TaskSpawn.expand(self.pt, self.sema, self.failure_sink, &expansion);
        for (expansion.stack_allocs.items) |alloc_inst| {
            try self.slot_layout.spawn_stack_allocs.put(self.gpa, alloc_inst, {});
        }
        if (expansion.count != 0) {
            try self.session.rebuild(self.tables.stack_param_merge_sites.items);
            self.tables.relinkBlockParams(&self.session.block_params);
            try signature.assertMatches(.{
                .session = self.session,
                .tables = self.tables,
                .layout = &self.slot_layout,
                .rewritten_insts = expansion.rewritten_insts.items,
            });
        }
    }

    /// Lay down the shared material every body reads: the user `.arg` placeholders, the frame and
    /// result pointers, the parameter reads, the spill stores and the block-param/call/yield reads.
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
        // answers `undef` for the leading user ones. Dropping them would shift the hidden quadruple onto
        // the user positions. Their reads are redirected below; the emitted `undef` has no consumer.
        for (self.main) |inst| {
            if (AirView.tagOf(sema, inst) == .arg) try self.emitted_body.append(gpa, inst);
        }
        const frame_access = try FrameLayout.emitFrameAccess(
            &self.writer,
            frame_ptr_ty_ref,
            self.param_insts.frame.toRef(),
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
            self.param_insts.result.toRef(),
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
            .param_insts = self.param_insts.*,
            .param_fact = self.param_fact,
            .frame_ptr_inst = frame_ptr_inst,
            .result_ptr = result_ptr,
            .loads_before = &self.loads_before,
            .store_by_def = &self.store_by_def,
            .failure_sink = self.failure_sink,
        };
        try body_prologue.rewriteStorage();
        try body_prologue.emitSpills();
        try body_prologue.serveCallResultReads();
        try body_prologue.serveYieldReads(self.param_insts.task);
        try body_prologue.serveZeroWidthReads();
        // Debug metadata is the last read of the finished storage decisions. A stripped module
        // emits none of it, and the prologue adds no runtime material (see `emitDebugInfo`).
        const zcu = pt.zcu;
        const mod = requirePresent(
            zcu.navFileScope(zcu.funcInfo(self.func_index).owner_nav).mod,
            "a zfn body without an owner module: func={d}",
            .{@intFromEnum(self.func_index)},
        );
        if (!mod.strip) {
            try body_prologue.emitDebugInfo();
        }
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
        // A dispatch miss is a structural invariant, not a program shape; the plan reserves its
        // label id above the plan range.
        const miss_label = self.session.plan.missLabel();
        const entry = try FrameLayout.emitEntryDispatch(
            &self.writer,
            self.frame_access.pc_ptr_inst.toRef(),
            self.base_refs.pc_ty,
            dispatch_labels.items,
            miss_label,
        );
        try self.emitted_body.appendSlice(gpa, &.{
            entry.pc_load_inst,
            entry.dispatch_inst,
            entry.miss_label_inst,
            entry.miss_unreach_inst,
        });
        try self.emitted_body.append(gpa, try self.writer.appendZLabel(entry_label, .void_type));
        // Recursive emission: the prologue has laid down the shared material, and the walk lays
        // down the bodies from the plan. Every step runs under the caller's snapshot, so a failure
        // anywhere leaves the AIR as it was.
        var emitter: Emitter = .{
            .pt = self.pt,
            .sema = self.sema,
            .gpa = gpa,
            .failure_sink = self.failure_sink,
            .writer = self.writer,
            .body_tree = &self.session.body_tree,
            .plan = &self.session.plan,
            .block_params = &self.session.block_params,
            .base_refs = self.base_refs,
            .frame_access = self.frame_access,
            .result_ptr = self.result_ptr,
            .child_slot_ty = self.child_ty,
            .task_arg_ref = self.param_insts.task.toRef(),
            .child_slot = child_slot,
            .done_label = self.session.plan.doneLabel(),
            .yield_label = self.session.plan.yieldLabel(),
            .next_label = self.session.block_params.firstFreeLabel(),
            .tables = self.tables,
            .layout = &self.slot_layout,
            .emitted_body = &self.emitted_body,
            .marks = &self.member_marks,
            .store_by_def = &self.store_by_def,
            .loads_before = &self.loads_before,
        };
        defer emitter.deinit();
        try emitter.finish();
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
        try EmittedBody.check(.{
            .sema = sema,
            .body = self.emitted_body.items,
            .frame_base_inst = self.frame_access.frame_ptr_inst,
            .result_ptr_inst = if (self.result_ptr) |rp| rp.resultPtrInst() else null,
            .done_label = self.session.plan.doneLabel(),
            .yield_label = self.session.plan.yieldLabel(),
            .block_params = &self.session.block_params,
            .missed_refs = self.session.plan.missed_refs,
            .gpa = gpa,
            .failure_sink = self.failure_sink,
        });
        EmittedBody.assertZFnFlatControl(sema, self.emitted_body.items);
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
