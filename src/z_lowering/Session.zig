//! Session and pipeline in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirChecks = @import("./AirChecks.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const InstWriter = @import("./InstWriter.zig");
const BodyPrologue = @import("./BodyPrologue.zig");
const BodyTree = @import("./BodyTree.zig");
const CallSites = @import("./CallSites.zig");
const EmittedBody = @import("./EmittedBody.zig");
const Emitter = @import("./Emitter.zig");
const FailureChannel = @import("./FailureChannel.zig");
const LoweredTry = @import("./LoweredTry.zig");
const FrameLayout = @import("./FrameLayout.zig");
const ParamFact = @import("./ParamFact.zig");
const PlacementAudit = @import("./PlacementAudit.zig");
const Plan = @import("./Plan.zig");
const FlatBody = @import("./FlatBody.zig");
const SpawnAllocs = @import("./SpawnAllocs.zig");
const Storage = @import("./Storage.zig");
const TaskAbi = @import("./TaskAbi.zig");
const TaskDrive = @import("./TaskDrive.zig");
const ZFnAbi = @import("./ZFnAbi.zig");
const TaskSpawn = @import("./TaskSpawn.zig");
const TypeFacts = @import("./TypeFacts.zig");
const ValueRequests = @import("./ValueRequests.zig");
const FrameSignature = @import("./FrameSignature.zig");
const ResultPointer = FrameLayout.ResultPointer;
const abortCompilation = FailureChannel.abortCompilation;
const requirePresent = FailureChannel.requirePresent;
const log = FailureChannel.log;

/// The AIR snapshot is captured by `Session.init` and restored by `rollback`, the only place that
/// rolls back the body; `Session.deinit` releases the copy on both success and failure. Restore
/// returns the body to what Sema handed over, so a failed attempt leaves its z instructions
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

/// The per-zfn lowering transaction: one function body owns its AIR snapshot, the published
/// frame/param facts, and the five domain children below, and drives the fixed stage order.
const Session = @This();

// --- Shared lowering context ---
pt: Zcu.PerThread,
sema: *Sema,
func_index: InternPool.Index,
gpa: std.mem.Allocator,
failure_sink: *FailureChannel.FailureSink,
// --- Transaction state ---
/// AIR tables captured by `Session.init` before the first mutation; restore returns the body to
/// Sema's shape, and `deinit` releases the copy.
snapshot: AirSnapshot = .{},
/// Whether this transaction has published its frame type and parameter facts to the Zcu tables.
published: bool = false,
// --- Scope-gate facts ---
/// Stable copy of the entry main body's member list, taken before the first AIR growth.
main_body: []const Air.Inst.Index = &.{},
/// Split hidden and user `.arg` instruction indices for the lowered zfn.
param_insts: ZFnAbi.ParamInsts = .{
    .user_param_insts = .empty,
    .task = undefined,
    .frame = undefined,
    .result = undefined,
    .params = undefined,
},
/// Resolved zfn result type used to build the result pointer and emit returns.
result_ty: Type = undefined,
// --- Domain children ---
/// Planning-layer state: body tree, label tables, block parameters, emission order, spill record,
/// graph, try provenance, and the operand-walk audit.
plan: Plan,
/// Decoded call sites and call-site policies; survives a plan rebuild.
call_sites: CallSites = .{},
/// Body-derived placement requests and their decisions; collected before growth and classified
/// after the emission tables exist.
value_requests: ValueRequests = .{},
/// `.alloc` instructions spawn expansion appended for per-site `StackParams` tuples.
spawn_allocs: SpawnAllocs = .{},
/// Parameter passing facts and the published StackParams tuple.
param_fact: ParamFact = .{},
/// Frame slot columns, group boundaries, and the finished frame tuple type. Owned by the session;
/// `storage` borrows it for storage queries.
frame_layout: FrameLayout = .{},
/// Read-only storage facade over the owners' placement answers and `frame_layout`. Constructed in
/// `runPipeline` after the owner tables exist; it borrows stable fields of this session and owns
/// nothing, so `deinit` releases the owners instead.
storage: Storage = .{},
/// Flat output state built by the prologue and emitter.
flat_body: FlatBody,

/// Construct a session by value and capture the AIR snapshot before any mutation can happen: the
/// snapshot is the transaction's rollback copy, so a session is never live without it. The
/// context and domain children own only their own storage; the borrowed storage view is built
/// later, inside `runPipeline`, once the session sits at its final address.
fn init(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
    sink: *FailureChannel.FailureSink,
) Zcu.SemaError!Session {
    const snapshot = try AirSnapshot.capture(sema);
    return .{
        .pt = pt,
        .sema = sema,
        .func_index = func_index,
        .gpa = pt.zcu.gpa,
        .failure_sink = sink,
        .snapshot = snapshot,
        .plan = Plan.init(pt, sema, func_index, sink),
        .flat_body = FlatBody.init(sema),
    };
}

/// Release the snapshot copy and every child the session owns.
fn deinit(self: *Session) void {
    self.snapshot.release(self.sema);
    self.flat_body.deinit(self.gpa);
    self.frame_layout.deinit(self.gpa);
    self.param_fact.deinit(self.gpa);
    self.spawn_allocs.deinit(self.gpa);
    self.value_requests.deinit(self.gpa);
    self.call_sites.deinit(self.gpa);
    self.plan.deinit();
    self.param_insts.deinit(self.gpa);
    if (self.main_body.len != 0) self.gpa.free(self.main_body);
}

/// Entry counts of the two AIR expansion families, scanned by the Pass before lowering starts.
/// Session uses them as guards before the corresponding expansions so it does not rescan tags.
pub const ExpansionCounts = struct {
    drive_count: u32,
    spawn_count: u32,
};

/// Lower one zfn body with the flat emitter under one snapshot: it owns the whole body or none of
/// it. Drive expansion, planning, layout, spawn expansion, emission, and final verification all sit
/// inside the same transaction; any error unwinds through `errdefer session.rollback`, restoring
/// the AIR and dropping any publication before returning.
pub fn lowerZFnBody(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
    counts: ExpansionCounts,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    var session = try Session.init(pt, func_index, sema, sink);
    defer session.deinit();
    // Registered after the defer above, so an error rolls the snapshot back and drops the
    // publication before deinit releases the session's tables.
    errdefer session.rollback();

    try session.runPipeline(counts);
}

/// Restore the AIR prefix and drop this transaction's published facts.
fn rollback(self: *Session) void {
    log.debug("rollback: func={d}", .{@intFromEnum(self.func_index)});
    self.snapshot.restore(self.sema);
    self.dropPublication();
    self.published = false;
}

/// Rollback hygiene: drop this function's published frame type and parameter facts, so a later
/// call site that asks for a failed callee finds no layout or stale facts instead of an abandoned
/// record. `ensureFuncBodyUpToDate` reports the failure first and both readers fail on it, so the
/// removal is a second line of defence rather than the answer a reader relies on.
fn dropPublication(self: *const Session) void {
    const zcu = self.pt.zcu;
    // The table's readers and writers all take the compiler mutex: that is the protocol every z
    // table follows, and analysis runs every job on `PerThread.Id.main`, so the lock has no
    // contention today. A put can rehash, so the removal has to be inside the same discipline.
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    _ = zcu.zfn_frame_types.swapRemove(self.func_index);
    if (zcu.zfn_param_facts.fetchSwapRemove(self.func_index)) |entry| entry.value.deinit(zcu.gpa);
}

/// Run the drive-expansion, planning, layout, publication, expansion, emission, and verification
/// stages in the order that works; each stage names what breaks when it moves, because the order is
/// this function's content rather than its presentation:
///
///   . drive expansion -- the drive rewrites run first, under the snapshot `Session.init` captured,
///                      and before the body tree or site tables describe the body; a refusal rolls
///                      the expanded prefix back with the rest of the transaction.
///   . plan state     -- the body tree, label tables and audit describe the body after drive
///                      expansion and before any lowering stage appends anything, so they run
///                      first; the body list is copied out for the same reason, since a later
///                      append moves the storage a live slice points into.
///   . scope gate     -- refusals here cost nothing: the only earlier mutation is drive expansion,
///                      and the transaction's snapshot restores it too, so a refusal leaves the
///                      instruction stream exactly as Sema handed it over.
///   . first growth   -- the try stand-ins appear here and never earlier.
///   . emission tables -- `Plan.prepareEmission` writes AIR: it materializes block-parameter
///                      labels at its start (the second growth) and then derives the emission
///                      order, graph and spill; both growths must exist before the order walks
///                      the body, and AIR views taken earlier are stale afterward.
///   . storage decisions -- each value-family owner settles its own placement from the emission
///                      order and graph before layout: ret-location, call results/tails, alloc
///                      promotion, and resume-value crossing. Layout only assigns slots.
///   . layout         -- `Storage.build` fills `frame_layout` and the owners' slot maps from the
///                      already-settled decisions and the spill record; both the decisions and the
///                      spill analysis have to be complete, and the slot maps are what the
///                      prologue rewrites through.
///   . publish        -- the storage frame is registered before the spawn sites expand, because a site sizes
///                      the spawned task's allocation from the target frame, and that is also what lets
///                      a worker spawn its own type.
///   . expandSpawn    -- expansion mutates bodies, so the plan is rebuilt over the new AIR and
///                      `FrameSignature` proves the rebuild still asks for the published layout.
///   . prologue       -- the shared material is laid down after the expansion (it must describe the
///                      final bodies) and before any body is emitted, because the bodies use it; the
///                      shared entry-zone storage comes first, then the argument definitions and the
///                      frame access.
///   . placement audit -- reports placement counts and frame bytes after the final plan rebuild and
///                      the prologue's entry-zone emission. Frame maps are fixed by `layout` and
///                      proved unchanged by `FrameSignature`; the spill record is re-derived by
///                      `expandSpawn`, so its register-value denominator describes the body the
///                      emitter sees. The call-result and StackParams alloca checks read the actual
///                      emitted `FlatBody` handles rather than re-deriving them from decisions.
///   . emission       -- the walk lays down every plan body, then the two terminal tails: every
///                      body edge is an explicit branch, and the entry body's fall-through branches
///                      to the done label that opens the tail.
///   . verification   -- the finished body is checked before it is committed: the emitted-body
///                      checks and cleanup contract read what emission recorded, and the final
///                      lowered-AIR check proves the rewritten AIR still describes itself.
fn runPipeline(self: *Session, counts: ExpansionCounts) FailureChannel.Error!void {
    const pt = self.pt;
    const sema = self.sema;
    const sink = self.failure_sink;

    // ---- Drive expansion ----
    if (counts.drive_count > 0) {
        try TaskDrive.expand(pt, sema, sink);
    }

    const entry_air_len = sema.air_instructions.len;
    const entry_extra_len = sema.air_extra.items.len;
    log.debug("plan: func={d} air_len={d}", .{ @intFromEnum(self.func_index), entry_air_len });

    // ---- Plan layer (read-only) ----
    try self.plan.build();

    // ---- Scope gate (no appends) ----
    try self.proveTaskHead();
    try self.resolveResultType();
    try self.captureMainBody();
    try self.initParamInsts();
    try self.lowerZTaskInst();
    self.call_sites = try CallSites.build(&self.plan);
    self.value_requests = try ValueRequests.build(&self.plan);
    self.assertNoAirGrowth(entry_air_len, entry_extra_len);

    // ---- First growth: try stand-ins ----
    try LoweredTry.lower(sema, &self.plan.body_tree, &self.plan.lowered_try_of, sink);

    // ---- Emission tables: block parameters, order, graph, spill ----
    // `prepareEmission` writes AIR: it materializes block-parameter labels first (the stack-merge
    // sites are supplied on this initial build), invalidating earlier AIR views, before deriving
    // the emission tables.
    try self.plan.prepareEmission(self.call_sites.stackParamMergeSites());

    // ---- Parameter facts ----
    self.param_fact = try ParamFact.init(
        pt,
        sema,
        self.func_index,
        self.param_insts.user_param_insts.items,
        &self.plan.emission_order,
        &self.plan.graph,
    );

    // ---- Storage decisions ----
    // ValueRequests settles its three families first; CallSites then consumes the finalized
    // ret-location decision for call results and cancel tails.
    try self.value_requests.decideRetLocation(&self.plan, self.result_ty);
    try self.value_requests.classifyAllocs(&self.plan);
    try self.value_requests.classifyResumeValues(&self.plan);
    try self.call_sites.collectCallResults(&self.plan, self.result_ty);
    try self.call_sites.collectCallTails(sema, &self.plan.body_tree, self.value_requests.retLocation() == .none);

    // ---- Storage, frame layout ----
    self.storage = try Storage.build(.{
        .pt = self.pt,
        .sema = self.sema,
        .label_tables = &self.plan.label_tables,
        .param_fact = &self.param_fact,
        .value_requests = &self.value_requests,
        .call_sites = &self.call_sites,
        .spill_record = &self.plan.spill_record,
        .spawn_allocs = &self.spawn_allocs,
        .frame_layout = &self.frame_layout,
    });

    // ---- Publish ----
    try self.publish();

    // ---- Expansion ----
    try self.expandSpawn(counts.spawn_count);

    // ---- Prologue ----
    try self.prologue();

    // ---- Placement audit ----
    // One entry prints placement counts first, then the frame byte decomposition: the documented
    // per-body log order ends with `locals` -> `frame-bytes` -> `frame-padding`. Both halves read
    // the layout fixed by `Storage.build` and proved unchanged by `FrameSignature`, while the spill
    // denominators are the ones `Plan.rebuild` just re-derived; the entry-zone alloca checks read
    // the handles the prologue actually emitted into `FlatBody`.
    try PlacementAudit.report(
        self.pt,
        self.sema,
        self.func_index,
        &self.call_sites,
        &self.value_requests,
        &self.storage,
        &self.flat_body,
        &self.plan.spill_record,
    );

    // ---- Emission and verification ----
    try self.emit();
    try self.verify();
}

/// Prove the compilation-wide Task head layout first in the scope gate, before any other scope
/// fact is prepared. The head is an ABI fact that must already be published before a zfn body can
/// be lowered; a missing publication or a drifted layout is refused here before any lowering
/// append. Drive and spawn decode prove it again on their own paths where the resolved fields are
/// consumed; a root body with no drive or spawn site still reaches the emitter, prologue, and
/// hidden-region verifier through the same `TaskAbi.Layout` constants this proof pins.
fn proveTaskHead(self: *const Session) FailureChannel.Error!void {
    const task_ty = TaskAbi.publishedType(self.pt.zcu) orelse
        return self.failure_sink.fail(.decodeAir("task-ty"));
    _ = try TaskAbi.Head.resolve(self.pt, task_ty);
}

/// Record the zfn's resolved result type: read the declared user return type and settle any
/// inferred error set on it. The scope gate calls this before any table is built, so a missing
/// return type or an open inferred error set refuses before the pass appends anything, and layout
/// sizes the result pointer from the settled type.
fn resolveResultType(self: *Session) FailureChannel.Error!void {
    const pt = self.pt;
    const zcu = pt.zcu;
    const sink = self.failure_sink;
    const user_ret = zcu.zUserRetTypeOf(self.func_index) orelse
        return sink.fail(.decodeAir("no-ret-ty"));
    const declared = Type.fromInterned(user_ret);
    self.result_ty = (try TypeFacts.resolveInferredErrorSetUnion(pt, declared)) orelse
        return sink.fail(.decodeAir("plan-ies-unresolved"));
}

/// Copy the entry main body's member list before the first AIR append moves the storage behind
/// `AirView.mainBodyRef`. The stable copy feeds the scope gate and prologue, and an empty entry
/// body refuses here while nothing has been appended yet.
fn captureMainBody(self: *Session) FailureChannel.Error!void {
    const main_ref = AirView.mainBodyRef(self.sema).get();
    if (main_ref.len == 0) return self.failure_sink.fail(.decodeAir("empty-main"));
    self.main_body = try self.gpa.dupe(Air.Inst.Index, main_ref);
}

/// Classify the body's `.arg` instructions into user and hidden roles and prove the sequence
/// matches the declared ABI parameters before any table is built. A body with fewer than the
/// hidden parameters cannot be lowered: the ABI always passes them, so the count refusal goes to
/// the body boundary's sink rather than inventing a shape to support. `ParamFact.assertArgSequence`
/// turns an ordering mismatch into the internal invariant check instead of a wrong slot later.
fn initParamInsts(self: *Session) FailureChannel.Error!void {
    const sema = self.sema;
    const main_body = self.main_body;
    const gpa = self.gpa;
    const sink = self.failure_sink;
    var arg_count: u32 = 0;
    for (main_body) |inst| {
        if (AirView.tagOf(sema, inst) == .arg) arg_count += 1;
    }
    if (arg_count < ZFnAbi.z_hidden_param_count) {
        return sink.fail(.decodeAirFmt("arg-count", "arg_count={d}", .{arg_count}));
    }
    const user_param_count = arg_count - ZFnAbi.z_hidden_param_count;
    var seen: u32 = 0;
    for (main_body) |inst| {
        if (AirView.tagOf(sema, inst) != .arg) continue;
        seen += 1;
        if (seen <= user_param_count) {
            try self.param_insts.user_param_insts.append(gpa, inst);
        } else {
            const hidden_index = seen - user_param_count - 1;
            const role = std.enums.values(ZFnAbi.ZHiddenParam)[hidden_index];
            switch (role) {
                .task => self.param_insts.task = inst,
                .frame => self.param_insts.frame = inst,
                .result => self.param_insts.result = inst,
                .params => self.param_insts.params = inst,
            }
        }
    }
    try ParamFact.assertArgSequence(self.pt, sema, self.func_index, self.param_insts.user_param_insts.items);
}

/// Prove the plan layer and scope gate left both AIR tables at their entry lengths before the
/// first growth. This is the read-only boundary: slices held before the first growth stay valid
/// only while it holds, so any append aborts with the observed table lengths.
fn assertNoAirGrowth(self: *const Session, entry_air_len: usize, entry_extra_len: usize) void {
    const sema = self.sema;
    if (sema.air_instructions.len == entry_air_len and sema.air_extra.items.len == entry_extra_len) return;
    abortCompilation(
        "plan layer appended AIR tables before the first growth: air {d}->{d} extra {d}->{d}",
        .{ entry_air_len, sema.air_instructions.len, entry_extra_len, sema.air_extra.items.len },
    );
}

/// Rewrite every `@task()` z instruction in the body into the bitcast that names the hidden task parameter.
/// The z instruction has no instruction of its own; the walk lays this one down as an ordinary value, so
/// the cross-suspend analysis sees a value rather than a construct it would have to special-case.
fn lowerZTaskInst(self: *const Session) Zcu.SemaError!void {
    const sema = self.sema;
    const gpa = self.gpa;
    const task_arg = self.param_insts.task;
    var task_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer task_insts.deinit(gpa);
    try BodyTree.collectTaggedMembers(sema, &self.plan.body_tree, .z_task, &task_insts, gpa);
    for (task_insts.items) |inst| {
        const ty = InstView.dataAs(sema, inst, .ty_op).ty;
        InstWriter.setTag(sema, inst, .bitcast);
        InstWriter.setData(sema, inst, .ty_op, .{ .ty = ty, .operand = task_arg.toRef() });
    }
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
fn publish(self: *Session) FailureChannel.Error!void {
    const zcu = self.pt.zcu;
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    // Reserve both maps before either write commits. The two tables are one publication: a
    // failure after the frame key landed would leave a callee whose call sites see a frame but
    // no parameter facts. After the reservations neither write can fail.
    try zcu.zfn_frame_types.ensureUnusedCapacity(self.gpa, 1);
    try zcu.zfn_param_facts.ensureUnusedCapacity(self.gpa, 1);
    try self.param_fact.publishLocked(zcu, self.func_index);
    zcu.zfn_frame_types.putAssumeCapacity(self.func_index, self.storage.frameType().toIntern());
    self.published = true;
}

/// Expand every spawn site after the frame is published and before the walk lays the body
/// down. The expansion reports how many sites it changed and which ones were rewritten in place;
/// the count, not an instruction-count side effect, triggers the plan rebuild, and the rewritten
/// indices extend `FrameSignature`'s operand scan past the instructions it appended. The proof
/// still asks whether the rebuilt plan fits the published layout instead of assuming it. The entry
/// spawn count is only an early exit for the common spawn-free body.
fn expandSpawn(self: *Session, spawn_count: u32) FailureChannel.Error!void {
    if (spawn_count == 0) return;
    var signature = try FrameSignature.capture(self.gpa, &self.plan, &self.storage);
    defer signature.deinit(self.gpa);
    var expansion: TaskSpawn.Expansion = .{};
    defer expansion.deinit(self.gpa);
    try TaskSpawn.expand(self.pt, self.sema, &expansion, self.failure_sink);
    // The Storage view already borrows `self.spawn_allocs`; fill it before the plan rebuild and
    // prologue so the rebuild proof, prologue, and emitter observe the expansion's stack allocs.
    for (expansion.stack_allocs.items) |alloc_inst| {
        try self.spawn_allocs.add(self.gpa, alloc_inst);
    }
    if (expansion.count != 0) {
        try self.plan.rebuild();
        try signature.assertMatches(.{
            .plan = &self.plan,
            .ret_ptr_insts = self.value_requests.retPtrInsts(),
            .result_ty = self.result_ty,
            .storage = &self.storage,
            .rewritten_insts = expansion.rewritten_insts.items,
        });
    }
}

/// Lay down the shared material every body reads: the shared entry-zone storage, the user `.arg`
/// placeholders, the frame and result pointers, the parameter reads, the spill stores and the
/// block-param/call/yield reads. It derives the ABI base refs first and runs after the expansion
/// (it must describe the final bodies) and before any body is emitted, because the bodies use it.
fn prologue(self: *Session) FailureChannel.Error!void {
    const pt = self.pt;
    const sema = self.sema;
    const gpa = self.gpa;
    const drive_status_ty = ZFnAbi.publishedDriveStatusType(pt.zcu) orelse
        return self.failure_sink.fail(.decodeAir("plan-drive-status-missing"));
    self.flat_body.base_refs = try ZFnAbi.BaseRefs.derive(pt, drive_status_ty, self.plan.label_tables.pc_ty);
    const frame_ty = self.storage.frameType();
    const frame_ptr_ty_ref = try TypeFacts.naturalPtrRef(pt, frame_ty);
    const frame_access = try FrameLayout.emitFrameAccess(
        &self.flat_body.writer,
        frame_ptr_ty_ref,
        self.param_insts.frame.toRef(),
        self.flat_body.base_refs.pc_ptr_ty_ref,
    );
    // The result pointer is the shared delivery location; a body whose result has no runtime bits
    // has none, so it emits no material and its call sites hand the callee a null.
    const result_has_bits = self.result_ty.hasRuntimeBits(pt.zcu);
    const result_ptr: ?ResultPointer = if (!result_has_bits) null else try FrameLayout.emitResultPointer(
        pt,
        &self.flat_body.writer,
        self.flat_body.base_refs.anyopaque_ptr_ty_ref,
        self.param_insts.result.toRef(),
        self.result_ty,
    );
    self.flat_body.frame_access = frame_access;
    self.flat_body.result_ptr = result_ptr;
    var body_prologue: BodyPrologue = .{
        .pt = pt,
        .func_index = self.func_index,
        .sema = sema,
        .gpa = gpa,
        .writer = &self.flat_body.writer,
        .emitted_body = &self.flat_body.emitted_body,
        .flat_body = &self.flat_body,
        .call_sites = &self.call_sites,
        .value_requests = &self.value_requests,
        .storage = &self.storage,
        .body_tree = &self.plan.body_tree,
        .emission_order = &self.plan.emission_order,
        .graph = &self.plan.graph,
        .param_insts = self.param_insts,
        .param_fact = &self.param_fact,
        .frame_ptr_inst = frame_access.frame_ptr_inst,
        .result_ptr = result_ptr,
        .loads_before = &self.flat_body.loads_before,
        .store_by_def = &self.flat_body.store_by_def,
        .failure_sink = self.failure_sink,
    };
    defer body_prologue.deinit();
    // The shared entry-zone storage is emitted first, before frame access and argument reads;
    // the prefix material follows before the body walk lays down any continuation.
    try body_prologue.emitEntryStorage();
    // User `.arg` instructions stay in the emitted body even though the lowered ABI has no LLVM
    // parameter for them: the backend's `airArg` advances its parameter ordinal per AIR `.arg` and
    // answers `undef` for the leading user ones. Dropping them would shift the hidden quadruple onto
    // the user positions. Their reads are redirected below; the emitted `undef` has no consumer.
    for (self.main_body) |inst| {
        if (AirView.tagOf(sema, inst) == .arg) try self.flat_body.emitted_body.append(gpa, inst);
    }
    try self.flat_body.emitted_body.appendSlice(gpa, &.{ frame_access.frame_ptr_inst, frame_access.pc_ptr_inst });
    if (result_ptr) |ptr| try self.flat_body.emitted_body.appendSlice(gpa, &ptr.insts);
    try body_prologue.rewriteStorage();
    try body_prologue.emitSpills();
    try body_prologue.serveCallResultReads();
    try body_prologue.serveResumeValueReads(self.param_insts.task);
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
fn emit(self: *Session) FailureChannel.Error!void {
    const gpa = self.gpa;
    const frame_layout = self.storage.frameLayout();
    // A leaf body has no child zone: it is asked for its slot only where a call site names it.
    const child_slot = if (frame_layout.window(.child).len() == 0) 0 else frame_layout.childSlot();
    // Entry dispatch: the pc is a dense index, so the table is the entry label plus every
    // continuation, in suspend-point order, and case k jumps to the k'th entry of that table.
    // checkPlan proved every site carries a continuation label, so the lookup cannot miss; a
    // miss here would be the plan and its own audit disagreeing, which is not a program shape.
    const entry_label = self.plan.label_tables.bodyLabel(0);
    var dispatch_labels: std.ArrayListUnmanaged(u32) = .empty;
    defer dispatch_labels.deinit(gpa);
    try dispatch_labels.append(gpa, entry_label);
    for (self.plan.label_tables.suspendPoints()) |suspend_point| {
        try dispatch_labels.append(gpa, requirePresent(
            self.plan.label_tables.continuationLabel(suspend_point),
            "suspend point without a continuation label: inst={d}",
            .{@intFromEnum(suspend_point)},
        ));
    }
    // A dispatch miss is a structural invariant, not a program shape; the plan reserves its
    // label id above the plan range.
    const miss_label = self.plan.label_tables.missLabel();
    const entry = try FrameLayout.emitEntryDispatch(
        &self.flat_body.writer,
        self.flat_body.frame_access.pc_ptr_inst.toRef(),
        self.flat_body.base_refs.pc_ty,
        dispatch_labels.items,
        miss_label,
    );
    try self.flat_body.emitted_body.appendSlice(gpa, &.{
        entry.pc_load_inst,
        entry.dispatch_inst,
        entry.miss_label_inst,
        entry.miss_unreach_inst,
    });
    try self.flat_body.emitted_body.append(gpa, try self.flat_body.writer.appendZLabel(entry_label, .void_type));
    // Recursive emission: the prologue has laid down the shared material, and the walk lays
    // down the bodies from the plan. Every step runs under the caller's snapshot, so a failure
    // anywhere leaves the AIR as it was.
    var emitter: Emitter = .{
        .pt = self.pt,
        .sema = self.sema,
        .gpa = gpa,
        .failure_sink = self.failure_sink,
        .writer = self.flat_body.writer,
        .body_tree = &self.plan.body_tree,
        .label_tables = &self.plan.label_tables,
        .lowered_try_of = &self.plan.lowered_try_of,
        .block_params = &self.plan.block_params,
        .base_refs = self.flat_body.base_refs,
        .frame_access = self.flat_body.frame_access,
        .result_ptr = self.flat_body.result_ptr,
        .task_arg_ref = self.param_insts.task.toRef(),
        .child_slot = child_slot,
        .done_label = self.plan.label_tables.doneLabel(),
        .yield_label = self.plan.label_tables.yieldLabel(),
        .next_label = self.plan.block_params.firstFreeLabel(),
        .call_sites = &self.call_sites,
        .storage = &self.storage,
        .flat_body = &self.flat_body,
        .emitted_body = &self.flat_body.emitted_body,
        .marks = &self.flat_body.member_marks,
        .store_by_def = &self.flat_body.store_by_def,
        .loads_before = &self.flat_body.loads_before,
    };
    defer emitter.deinit();
    try emitter.finish();
    // The walk is the only place a registered load or store can be laid down, so the totals
    // are the proof that every registration found its instruction.
    emitter.assertSplicesLaid();
    self.flat_body.cleanup_bodies_emitted = emitter.cleanupBodiesEmitted();
}

/// Check the finished body before the pass commits, so a structural mistake fails and names
/// itself instead of reaching the backend as a broken module. The cleanup count is the one
/// piece the local emitter left behind for the cancel-cleanup wiring contract.
fn verify(self: *Session) FailureChannel.Error!void {
    const sema = self.sema;
    const gpa = self.gpa;
    const frame_ty = self.storage.frameType();
    try EmittedBody.check(.{
        .sema = sema,
        .body = self.flat_body.emitted_body.items,
        .frame_base_inst = self.flat_body.frame_access.frame_ptr_inst,
        .result_ptr_inst = if (self.flat_body.result_ptr) |rp| rp.resultPtrInst() else null,
        .done_label = self.plan.label_tables.doneLabel(),
        .yield_label = self.plan.label_tables.yieldLabel(),
        .block_params = &self.plan.block_params,
        .missed_refs = self.plan.missed_refs,
        .gpa = gpa,
        .failure_sink = self.failure_sink,
    });
    EmittedBody.assertZFnFlatControl(sema, self.flat_body.emitted_body.items);
    // The placement was decided before the spawn prologue and the emitter's appends existed; this
    // is the same invariant asserted again on the body the backend will see. `try` belongs to the
    // operand walk's allocation failure, not to the assertion.
    try EmittedBody.assertAllocPlacements(
        sema,
        self.flat_body.emitted_body.items,
        &self.storage,
        &self.plan.emission_order,
        &self.plan.graph,
        gpa,
    );
    // The ABI's hidden-parameter promises (the backend states each region's alignment and extent)
    // hold only while no access spans two regions; the rule and its two supporting facts are on the
    // check itself.
    EmittedBody.assertHiddenRegionsStayTyped(sema, self.flat_body.emitted_body.items, frame_ty);
    // The graph sized the frame before the emitter ran, so every edge it derived has to be a
    // transfer the emitted body performs and every transfer has to be one it derived. A
    // disagreement is silent in every later check: the placement walks the graph, and a missing
    // edge there leaves a value in a register across a suspension.
    try EmittedBody.assertGraphEdges(
        sema,
        self.flat_body.emitted_body.items,
        self.flat_body.member_marks.items,
        &self.plan.emission_order,
        &self.plan.body_tree,
        &self.plan.graph,
        gpa,
    );
    try self.flat_body.writer.setMainBody(self.flat_body.emitted_body.items);
    log.debug("emit: func={d} bodies={d} suspend_points={d}", .{
        @intFromEnum(self.func_index), self.plan.label_tables.bodyLabelCount(), self.plan.label_tables.suspendPoints().len,
    });
    // Cancel-cleanup wiring contract: every cleanup body this plan holds must have been laid down
    // by the emitter. A cleanup tabled but never laid down would leave the scopes the caller body
    // had entered unrun while the task still reports `.canceled`, so this aborts rather than
    // refusing -- a refusal would read as an unsupported shape instead of the bug it is. The two
    // sides are independent: the body tree counts what the plan holds, the emitter counts what it
    // laid down. A site whose guard was elided still lays down its runtime-free cleanup as an
    // unreachable terminated block, so the count covers both reachable and unreachable cleanups.
    var cleanup_body_count: u32 = 0;
    for (self.plan.body_tree.bodies.items) |info| {
        if (info.body_kind == .cleanup_body) cleanup_body_count += 1;
    }
    if (self.flat_body.cleanup_bodies_emitted != cleanup_body_count) abortCompilation(
        "cancel cleanup bodies emitted={d} tabled={d}",
        .{ self.flat_body.cleanup_bodies_emitted, cleanup_body_count },
    );
    // The finished AIR must still describe itself: every reachable body names live definitions,
    // no frontend z instruction survived, and the emission order is acyclic and ordered. This is
    // the last check before the transaction commits; a violation records the body failure and
    // unwinds to `lowerZFnBody`'s rollback.
    if (try AirChecks.checkLoweredAir(sema)) |violation| {
        return self.failure_sink.fail(.{ .internal = .{ .check = .{ .lowered_air = violation } } });
    }
}
