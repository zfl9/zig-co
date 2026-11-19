//! Emit plan in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Emit plan
// ==== Emit plan ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirSnapshot = @import("./air_checks.zig").AirSnapshot;
const AirWriter = @import("./AirWriter.zig");
const BaseRefs = @import("./TaskHead.zig").BaseRefs;
const BodyParams = @import("./BodyPrologue.zig").BodyParams;
const BodyPrologue = @import("./BodyPrologue.zig");
const BodyTree = @import("./BodyTree.zig");
const Emitter = @import("./Emitter.zig");
const FailureOr = @import("./failure.zig").FailureOr;
const RefRewriter = @import("./operand_walk.zig").RefRewriter;
const FrameSignature = @import("./SlotLayout.zig").FrameSignature;
const LoadsByUser = @import("./PlacementCounts.zig").LoadsByUser;
const PlacementCounts = @import("./PlacementCounts.zig");
const PlanSession = @import("./PlanSession.zig");
const ResultPointer = @import("./FrameLayout.zig").ResultPointer;
const SlotLayout = @import("./SlotLayout.zig");
const StoreByDef = @import("./PlacementCounts.zig").StoreByDef;
const abortCompilation = @import("./failure.zig").abortCompilation;
const airViewOf = @import("./air_view.zig").airViewOf;
const assertHiddenRegionsStayTyped = @import("./EmittedBody.zig").assertHiddenRegionsStayTyped;
const assertLocalPlacements = @import("./EmittedBody.zig").assertLocalPlacements;
const buildEmissionOrder = @import("./PlanSession.zig").buildEmissionOrder;
const buildPlan = @import("./PlanSession.zig").buildPlan;
const buildPlanTables = @import("./PlanTables.zig").buildPlanTables;
const checkEmittedBody = @import("./EmittedBody.zig").checkEmittedBody;
const checkLoweredAir = @import("./air_checks.zig").checkLoweredAir;
const childSlotSummary = @import("./SlotLayout.zig").childSlotSummary;
const bodyRefById = @import("./BodyTree.zig").bodyRefById;
const collectTaggedMembers = @import("./BodyTree.zig").collectTaggedMembers;
const dataHoldsRef = @import("./operand_walk.zig").dataHoldsRef;
const dataOf = @import("./air_view.zig").dataOf;
const dataPtrOf = @import("./air_view.zig").dataPtrOf;
const decodeAirFailure = @import("./failure.zig").decodeAirFailure;
const decodeAirFailureFmt = @import("./failure.zig").decodeAirFailureFmt;
const dropFrameKeys = @import("./BodyTree.zig").dropFrameKeys;
const emitEntryDispatch = @import("./FrameLayout.zig").emitEntryDispatch;
const emitFrameAccess = @import("./FrameLayout.zig").emitFrameAccess;
const emitResultPointer = @import("./FrameLayout.zig").emitResultPointer;
const expandSpawn = @import("./task_spawn.zig").expandSpawn;
const instructionFailure = @import("./failure.zig").instructionFailure;
const log = @import("./failure.zig").log;
const naturalPtrType = @import("./air_view.zig").naturalPtrType;
const paramNeedsSlot = @import("./air_view.zig").paramNeedsSlot;
const publishedDriveStatusType = @import("./TaskHead.zig").publishedDriveStatusType;
const reportFrameBytes = @import("./SlotLayout.zig").reportFrameBytes;
const reportMissedRef = @import("./operand_walk.zig").reportMissedRef;
const resolveIesUnion = @import("./CallSite.zig").resolveIesUnion;
const setTag = @import("./air_view.zig").setTag;
const tagOf = @import("./air_view.zig").tagOf;
const walkInstruction = @import("./operand_walk.zig").walkInstruction;
const z_hidden_param_count = @import("./TaskHead.zig").z_hidden_param_count;

/// Split the body's `.arg` instructions at the hidden-parameter boundary. A body with fewer than the
/// three hidden parameters cannot be lowered: the ABI always passes them, so the count is a
/// structural precondition of the zfn calling convention rather than a shape to support.
/// `.failure` carries the count refusal; the caller does not add a reason.
fn splitBodyParams(
    sema: *const Sema,
    main: []const Air.Inst.Index,
    gpa: std.mem.Allocator,
) Zcu.SemaError!FailureOr(BodyParams) {
    var arg_count: u32 = 0;
    for (main) |inst| {
        if (tagOf(sema, inst) == .arg) arg_count += 1;
    }
    if (arg_count < z_hidden_param_count) {
        return .{ .failure = decodeAirFailureFmt("arg-count", "arg_count={d}", .{arg_count}) };
    }
    const user_count = arg_count - z_hidden_param_count;
    var params: BodyParams = .{ .task = undefined, .frame = undefined, .result = undefined };
    errdefer params.deinit(gpa);
    var seen: u32 = 0;
    for (main) |inst| {
        if (tagOf(sema, inst) != .arg) continue;
        seen += 1;
        if (seen <= user_count) {
            try params.user_param_insts.append(gpa, inst);
        } else if (seen == user_count + 1) {
            params.task = inst;
        } else if (seen == user_count + 2) {
            params.frame = inst;
        } else if (seen == user_count + 3) {
            params.result = inst;
        }
    }
    return .{ .ok = params };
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
    if (fn_info.param_types.len < z_hidden_param_count) {
        abortCompilation("zfn body {d} declares fewer parameters than the hidden ABI triple", .{
            @intFromEnum(func_index),
        });
    }
    const declared_user_params = fn_info.param_types.get(ip)[0 .. fn_info.param_types.len - z_hidden_param_count];
    var slot_pos: usize = 0;
    for (declared_user_params) |param_ty| {
        if (!try paramNeedsSlot(sema, Type.fromInterned(param_ty))) continue;
        if (slot_pos >= arg_insts.len) {
            abortCompilation("zfn body {d} has no slot for declared parameter {d}", .{
                @intFromEnum(func_index), slot_pos,
            });
        }
        const arg_ty = dataOf(sema, arg_insts[slot_pos]).arg.ty.toType();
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
    var task_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer task_defs.deinit(gpa);
    try collectTaggedMembers(sema, body_tree, .z_task, &task_defs, gpa);
    for (task_defs.items) |inst| {
        const ty = dataOf(sema, inst).ty_op.ty;
        setTag(sema, inst, .bitcast);
        dataPtrOf(sema, inst).* = .{ .ty_op = .{ .ty = ty, .operand = task_arg.toRef() } };
    }
}

/// Lower one zfn body with the flat emitter under a snapshot: it owns the whole body or none of
/// it, so a failure restores the AIR to the state the pass found it in. The frame keys are dropped
/// too, because publication happens mid-plan -- before a spawn expansion and a plan rebuild that can
/// still fail -- so a failed path may have registered one. The entry's rule is "failure means
/// nothing registered", and this line is what makes it true wherever the path ends.
pub fn lowerZFnBody(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
) Zcu.SemaError!FailureOr(void) {
    var snapshot = try AirSnapshot.capture(sema);
    defer snapshot.release(sema);
    const outcome = try emitPlan(pt, func_index, sema);
    if (outcome.failureOrNull()) |failure| {
        snapshot.restore(sema);
        dropFrameKeys(pt, func_index);
        return .{ .failure = failure };
    }
    if (try checkLoweredAir(sema)) |violation| {
        log.debug("rollback: func={d}", .{@intFromEnum(func_index)});
        snapshot.restore(sema);
        dropFrameKeys(pt, func_index);
        return .{ .failure = .{ .internal = .{ .check = .{ .lowered_air = violation } } } };
    }
    return .{ .ok = {} };
}

/// Lower one zfn body: plan it, lay its frame out, expand its spawn sites, emit the flat body and
/// check it before handing it back.
///
/// The stages below run in the only order that works, and each one names what breaks when it moves,
/// because the order is this function's content rather than its presentation:
///
///   . plan layer     — the body tree, plan and audit describe the body as Sema left it, so they run
///                      before anything is appended; the body list is copied out for the same reason,
///                      since a later append moves the storage a live slice points into.
///   . scope gate     — refusals here cost nothing: nothing has been appended yet, so a refusal
///                      leaves the instruction stream exactly as the caller's snapshot will restore it.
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
///                      `FrameSignature` proves the rebuild still asks for the published layout
///                      instead of trusting that it does.
///   . prologue       — the shared material is laid down after the expansion (it must describe the
///                      final bodies) and before any body is emitted, because the bodies use it; the
///                      argument definitions and the frame access come first for that reason.
///   . emission       — the walk lays down every plan body, then the two terminal tails: a body that
///                      runs off its end falls through into the tail that follows it.
///   . verification   — the finished body is checked before it is committed, and the cleanup contract
///                      reads what emission recorded.
fn emitPlan(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    // Snapshots the instruction slice, so the first instruction append invalidates it. Growth starts
    // at `lowerTries`; from there on this binding is only good for reads that go through the live
    // `extra` pointer (`getMainBody`), and every instruction read takes a fresh `airViewOf(sema)`.
    const view = airViewOf(sema);
    // The body length before this pass appends anything: an AIR index at or past it names
    // material this pass built, which is what tells a missed redirect from a late one.
    const entry_air_len = sema.air_instructions.len;
    log.debug("plan: func={d} air_len={d}", .{ @intFromEnum(func_index), entry_air_len });

    // ---- Plan layer (read-only) ----
    // A spawn site is still a z instruction here (a zfn body expands its sites after this
    // layout), but its first drive is an ordinary `.call`: no walk has to skip anything, so the
    // layout matches the body the emitter lays down once the sites are expanded.
    var session: PlanSession = undefined;
    try PlanSession.init(&session, pt, sema, func_index);
    defer session.deinit();
    if ((try buildPlan(&session, null)).failureOrNull()) |failure| return .{ .failure = failure };

    // ---- Scope gate (no appends before this point) ----
    const drive_status_ty = publishedDriveStatusType(zcu) orelse
        return .{ .failure = decodeAirFailure("plan-drive-status-missing") };
    const user_ret = zcu.zUserRetTypeOf(func_index);
    var result_ty = Type.fromInterned(user_ret orelse
        return .{ .failure = decodeAirFailure("no-ret-ty") });
    // z-dialect: an inferred error set resolves at body end (this body is fully analyzed by
    // pass time); size the concrete union, and fail loudly while it is still open.
    if (try resolveIesUnion(pt, result_ty)) |resolved| {
        result_ty = resolved;
    } else {
        return .{ .failure = decodeAirFailure("plan-ies-unresolved") };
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
    try main_owned.appendSlice(gpa, view.getMainBody());
    const main = main_owned.items;
    if (main.len == 0) {
        return .{ .failure = decodeAirFailure("empty-main") };
    }
    var params = switch (try splitBodyParams(sema, main, gpa)) {
        .ok => |params| params,
        .failure => |failure| return .{ .failure = failure },
    };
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
    var tables = switch (try buildPlanTables(&session)) {
        .ok => |tables| tables,
        .failure => |failure| return .{ .failure = failure },
    };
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
    // The read-only half ends here, and that is pinned rather than stated: an instruction appended
    // above this line would invalidate the body list copied at the top, the capture-time `view` and
    // every table built over Sema-era indices, and the damage would surface as a dangling slice
    // rather than as a wrong answer. The try stand-ins are the first growth on purpose.
    if (sema.air_instructions.len != entry_air_len) {
        abortCompilation("plan layer appended instructions before the first growth: entry={d} now={d}", .{
            entry_air_len, sema.air_instructions.len,
        });
    }
    if ((try lowerTries(&session)).failureOrNull()) |failure| return .{ .failure = failure };
    if ((try buildEmissionOrder(&session)).failureOrNull()) |failure| return .{ .failure = failure };
    // The call-result delivery policy asks who reads each result, and the emission order's users
    // index is that answer; the layout below asks for the slots it requests, so it runs here.
    if ((try tables.collectCallResults(pt, sema, &session.emission_order, result_ty)).failureOrNull()) |failure| return .{ .failure = failure };
    // A `loop_switch_br` is the switch a `continue :label <operand>` returns to: each non-zero-width
    // operand gets an entry-zone alloca that the head stores and loads and every dispatch stores back
    // (the slot only has to survive the back edge inside one drive). The containers come from every
    // body the body tree tabled -- a cleanup holds one too -- collected before any append below.
    var loop_switch_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer loop_switch_insts.deinit(gpa);
    try collectTaggedMembers(sema, &session.body_tree, .loop_switch_br, &loop_switch_insts, gpa);

    // ---- Mutation point ----
    const base_refs = try BaseRefs.derive(pt, drive_status_ty, session.plan.pc_ty);
    // The emitter's own appends start here, not the first mutation of the AIR: the try stand-ins
    // above already grew it, and `@task` was rewritten in place before that. What this half reads it
    // reads by index -- the copied body list and fresh views -- and the writer's appends below are
    // only visible through the latter. An instruction the pass built -- a slot pointer, a stack slot for
    // a call result -- is laid down by appearing in one of the body lists below.
    var writer = AirWriter{ .sema = sema };
    var emitted_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer emitted_body.deinit(gpa);
    const child = childSlotSummary(pt, &tables.call_site_of);
    var layout = try SlotLayout.init(pt, sema, .{
        .session = &session,
        .tables = &tables,
        .user_params = params.user_param_insts.items,
        .loop_switches = loop_switch_insts,
        .child = child,
        .writer = &writer,
        .emitted_body = &emitted_body,
    });
    defer layout.deinit(gpa);
    // The counts close over the whole locals group, which `SlotLayout.init` just finished, so
    // they are reported after it rather than between the decisions.
    try PlacementCounts.report(pt, sema, &tables, &layout, &session.spill);
    const frame = &layout.frame;
    const frame_ty = layout.frame_ty;
    // The counts below slice the slot list by the recorded group boundaries and every frame
    // access is derived from them, so the boundaries are checked against the list before either
    // reads them.
    frame.assertLayout();
    try reportFrameBytes(pt, frame, frame_ty);
    // The frame is final here. Publishing it before the rest of the body is emitted is what makes a
    // spawn cycle lowerable: a site sizes the spawned task's allocation from the target frame and types
    // its prologue from it, so a worker spawning its own type reads the frame of the body it is
    // inside, and a mutual pair reads the partner's layout, which that partner published before it
    // expanded anything. A body that fails after this point drops the entry again
    // (`dropFrameKeys`).
    //
    // One key, one layout: the instance. A generic template's instances size their frames from their
    // own parameters (`byLen(N = 0)` and `byLen(N = 4)` differ), so a template-level key could only
    // hold the last instance that published and would be wrong for every other one.
    // `zfn_user_ret_types` and `zfn_task_types` keep their template key because their answer does
    // not vary by instance; the frame table never registers one.
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        try zcu.zfn_frame_types.put(gpa, func_index, frame_ty.toIntern());
    }
    // Spawn sites expand here: after the layout whose frame they size, and before the emitter lays
    // the body down. They append instructions and splice them into bodies, so the plan-layer tables
    // above describe the pre-expansion body and are rebuilt when anything was expanded. The frame is
    // not rebuilt -- a caller already sized a task from the frame published above, so the body
    // running inside it has to carry the same slots, and the check below proves the rebuild asks
    // for exactly that layout instead of assuming it.
    var spawn_site_count: u32 = 0;
    for (sema.air_instructions.items(.tag)) |tag| {
        if (tag == .z_spawn) spawn_site_count += 1;
    }
    if (spawn_site_count != 0) {
        var signature = try FrameSignature.capture(
            gpa,
            @intCast(sema.air_instructions.len),
            &session.plan,
            &session.spill,
        );
        defer signature.deinit(gpa);
        if ((try expandSpawn(pt, sema)).failureOrNull()) |failure| return .{ .failure = failure };
        if (sema.air_instructions.len != signature.inst_count) {
            var carried_tries = session.plan.lowered_try_of;
            defer carried_tries.deinit(gpa);
            session.plan.lowered_try_of = .empty;
            session.reset();
            if ((try buildPlan(&session, &carried_tries)).failureOrNull()) |failure| return .{ .failure = failure };
            if ((try buildEmissionOrder(&session)).failureOrNull()) |failure| return .{ .failure = failure };
            try signature.assertMatches(pt, &session.plan, &session.spill, &session.emission_order, &session.graph, &layout);
        }
    }
    const frame_ptr_ty_ref = Air.internedToRef((try naturalPtrType(pt, frame_ty)).toIntern());
    const child_slot = if (frame.has_child) frame.childSlot() else 0;
    // User `.arg` instructions stay in the emitted body even though the lowered ABI has no LLVM
    // parameter for them: the backend's `airArg` advances its parameter ordinal per AIR `.arg` and
    // answers `undef` for the leading user ones. Dropping them would shift the hidden triple onto
    // the user positions. Their reads are redirected below; the emitted `undef` has no consumer.
    for (main) |inst| {
        if (tagOf(sema, inst) == .arg) try emitted_body.append(gpa, inst);
    }
    const frame_access = try emitFrameAccess(
        &writer,
        frame_ptr_ty_ref,
        params.frame.toRef(),
        base_refs.pc_ptr_ty_ref,
    );
    const frame_ptr_inst = frame_access.frame_ptr_inst;
    try emitted_body.appendSlice(gpa, &.{ frame_ptr_inst, frame_access.pc_ptr_inst });
    // The result pointer is the shared delivery location; a body whose result has no runtime bits
    // has none, so it emits no material and its call sites hand the callee a null.
    const result_ptr: ?ResultPointer = if (!result_has_bits) null else try emitResultPointer(
        pt,
        &writer,
        base_refs.anyopaque_ptr_ty_ref,
        params.result.toRef(),
        result_ty,
    );
    if (result_ptr) |ptr| try emitted_body.appendSlice(gpa, &ptr.insts);
    var loads_by_user: LoadsByUser = .empty;
    defer {
        var load_it = loads_by_user.valueIterator();
        while (load_it.next()) |loads| loads.deinit(gpa);
        loads_by_user.deinit(gpa);
    }
    var store_by_def: StoreByDef = .empty;
    defer store_by_def.deinit(gpa);
    var prologue = BodyPrologue{
        .pt = pt,
        .sema = sema,
        .gpa = gpa,
        .writer = &writer,
        .emitted_body = &emitted_body,
        .tables = &tables,
        .layout = &layout,
        .spill = &session.spill,
        .emission_order = &session.emission_order,
        .graph = &session.graph,
        .params = params,
        .frame_ptr_inst = frame_ptr_inst,
        .result_ptr = result_ptr,
        .loads_by_user = &loads_by_user,
        .store_by_def = &store_by_def,
    };
    if ((try prologue.rewriteStorage()).failureOrNull()) |failure| return .{ .failure = failure };
    if ((try prologue.emitSpills()).failureOrNull()) |failure| return .{ .failure = failure };
    if ((try prologue.placeContainerReads()).failureOrNull()) |failure| return .{ .failure = failure };
    if ((try prologue.placeCallResultReads()).failureOrNull()) |failure| return .{ .failure = failure };
    if ((try prologue.placeYieldReads(params.task)).failureOrNull()) |failure| return .{ .failure = failure };
    if ((try prologue.placeZeroWidthReads()).failureOrNull()) |failure| return .{ .failure = failure };
    // Entry dispatch: the pc is a dense index, so the table is the entry label plus every
    // continuation, in suspend-point order, and case k jumps to the k'th entry of that table. checkPlan
    // proved every site carries a continuation label, so the unwrap below cannot trap.
    var dispatch_labels: std.ArrayListUnmanaged(u32) = .empty;
    defer dispatch_labels.deinit(gpa);
    try dispatch_labels.append(gpa, 0);
    for (session.plan.suspend_points.items) |suspend_point| try dispatch_labels.append(gpa, session.plan.cont_label.get(suspend_point).?);
    const entry = try emitEntryDispatch(
        &writer,
        frame_access.pc_ptr_inst.toRef(),
        base_refs.pc_ty,
        dispatch_labels.items,
    );
    try emitted_body.appendSlice(gpa, &.{ entry.pc_load_inst, entry.dispatch_inst });
    try emitted_body.append(gpa, try writer.appendZLabel(0));
    // Recursive emission: the prologue has laid down the shared material, and the walk lays
    // down the bodies from the plan. Every step runs under the caller's snapshot, so a failure
    // anywhere leaves the AIR as it was.
    var emitter = Emitter{
        .pt = pt,
        .sema = sema,
        .gpa = gpa,
        .writer = writer,
        .body_tree = &session.body_tree,
        .plan = &session.plan,
        .base_refs = base_refs,
        .frame_access = frame_access,
        .result_ptr = result_ptr,
        .child_slot_ty = child.ty,
        .task_arg_ref = params.task.toRef(),
        .child_slot = child_slot,
        .done_label = session.plan.label_count,
        .yield_label = session.plan.label_count + 1,
        .next_label = session.plan.label_count + 2,
        .tables = &tables,
        .layout = &layout,
        .emitted_body = emitted_body,
        .store_by_def = &store_by_def,
        .loads_by_user = &loads_by_user,
    };
    defer emitter.loop_switch_head.deinit(gpa);
    defer emitter.pending_yield_edges.deinit(gpa);
    const emitted = try emitter.emitBody(0, null);
    if (emitted.failureOrNull()) |failure| return .{ .failure = failure };
    // Yield/done exit pair: done carries the delivered result; yield hands control back to the driver.
    // It goes down before the yielded edges so a body that runs off its end falls through into the
    // done label, as the body walk documents, rather than into the first call-site edge block.
    try emitter.emitted_body.appendSlice(gpa, &.{
        try writer.appendZLabel(session.plan.label_count),
        try writer.appendRet(base_refs.done_ref),
        try writer.appendZLabel(session.plan.label_count + 1),
        try writer.appendRet(base_refs.yielded_ref),
    });
    try emitter.flushYieldEdges();
    emitted_body = emitter.emitted_body;
    // The body is complete here: check it before the pass commits, so a structural mistake
    // fails and names itself instead of reaching the backend as a broken module.
    if ((try checkEmittedBody(
        sema,
        emitted_body.items,
        frame_access.frame_ptr_inst,
        if (result_ptr) |rp| rp.insts[1] else null,
        session.plan.label_count,
        session.plan.label_count + 1,
        session.plan.missed_refs,
        gpa,
    )).failureOrNull()) |failure| return .{ .failure = failure };
    // The placement was decided before the spawn prologue and the emitter's appends existed; this
    // is the same invariant asserted again on the body the backend will see. `try` belongs to the
    // operand walk's allocation failure, not to the assertion.
    try assertLocalPlacements(
        sema,
        emitted_body.items,
        &layout,
        &session.emission_order,
        &session.graph,
        gpa,
    );
    // The ABI's hidden-parameter promises (the backend states each region's alignment and extent)
    // hold only while no access spans two regions; the rule and its two supporting facts are on the
    // check itself.
    try assertHiddenRegionsStayTyped(sema, emitted_body.items, tables.task_ty, frame_ty);
    try writer.setMainBody(emitted_body.items);
    log.debug("emit: func={d} bodies={d} suspend_points={d}", .{
        @intFromEnum(func_index), session.plan.body_label.items.len, session.plan.suspend_points.items.len,
    });
    // Cancel-cleanup wiring contract: every cleanup body this plan holds must have been spliced onto
    // its site's cancel arm. A cleanup tabled but never spliced would leave the scopes the caller
    // body had entered unrun while the task still reports `.canceled`, so this aborts rather than refusing
    // -- a refusal would read as an unsupported shape instead of the bug it is. The two sides are
    // independent: the body tree counts what the plan holds, the emitter counts what it laid down,
    // and a site whose guard was elided while a cleanup exists fails here instead of dropping it.
    var cleanup_body_count: u32 = 0;
    for (session.body_tree.bodies.items) |info| {
        if (info.body_kind == .cleanup_body) cleanup_body_count += 1;
    }
    if (emitter.cleanup_bodies_spliced != cleanup_body_count) abortCompilation(
        "cancel cleanup bodies spliced={d} tabled={d}",
        .{ emitter.cleanup_bodies_spliced, cleanup_body_count },
    );
    return .{ .ok = {} };
}

/// Put a flag and a payload read in the place of every try in the walked bodies. Air defines a
/// try as a payload value plus an error path that always returns; the backend would lay that
/// path down itself, with a plain AIR `ret` the zfn ABI has to rewrite, so the flat path takes
/// the instruction apart instead. Each consumer is re-pointed at the payload read, which makes
/// the value an ordinary register value the cross-suspend analysis can carry. The instruction
/// itself keeps its shape, so the body tree still finds the error path it owns, and the emitter
/// lays the path down with the rest of the body.
fn lowerTries(session: *PlanSession) Zcu.SemaError!FailureOr(void) {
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
        const members = bodyRefById(sema, body_tree, @intCast(body_id)) orelse
            return .{ .failure = decodeAirFailure("try-lower") };
        var cursor = members.cursor();
        while (cursor.next()) |inst| {
            switch (tagOf(sema, inst)) {
                .@"try", .try_cold, .try_ptr, .try_ptr_cold => try tries.append(gpa, inst),
                else => {},
            }
        }
    }
    if (tries.items.len == 0) return .{ .ok = {} };
    var writer = AirWriter{ .sema = sema };
    for (tries.items) |inst| {
        const pointer_operand = switch (tagOf(sema, inst)) {
            .try_ptr, .try_ptr_cold => true,
            else => false,
        };
        // The appends below move the AIR arrays, so the instruction and its type are read
        // through a view taken for this try. A view captured before the loop would still point
        // at the old arrays once the first pair of stand-ins grew them (use_after_growth).
        const data = dataOf(sema, inst);
        const operand: Air.Inst.Ref = if (pointer_operand)
            airViewOf(sema).extraData(Air.TryPtr, data.ty_pl.payload).data.ptr
        else
            data.pl_op.operand;
        const result_ty = airViewOf(sema).typeOfIndex(inst, ip);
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
        try plan.lowered_try_of.put(gpa, inst, .{ .flag = flag, .payload = payload });
    }
    // The stand-ins are not body members, so the shared walker is handed each candidate user
    // explicitly. A user outside every body is never emitted, and its operand is left alone.
    var walker = RefRewriter{ .sema = sema };
    const live_count: u32 = @intCast(sema.air_instructions.len);
    for (tries.items) |inst| {
        const payload = plan.lowered_try_of.get(inst).?.payload;
        for (0..live_count) |user_idx| {
            const user: Air.Inst.Index = @enumFromInt(user_idx);
            if (user == inst) continue;
            // One walk answers both questions: the replacement reports whether it found the
            // instruction, so a hit rewrites the operand and a miss leaves it alone. The
            // membership pre-walk this replaced only repeated the traversal.
            const outcome = try walkInstruction(&walker, user, .{
                .replace = .{ .old = inst, .new = payload.toRef() },
            });
            if (!outcome.ok) {
                return .{ .failure = instructionFailure("operand-walk", tagOf(sema, user)) };
            }
            if (!outcome.found) {
                if (dataHoldsRef(sema, user, inst)) |word| {
                    reportMissedRef(sema, user, inst, word);
                    return .{ .failure = decodeAirFailure("try-lower") };
                }
            }
        }
    }
    return .{ .ok = {} };
}
