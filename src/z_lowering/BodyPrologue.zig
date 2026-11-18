//! Body prologue in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Body prologue
// ==== Body prologue ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirWriter = @import("./AirWriter.zig").AirWriter;
const EmissionOrder = @import("./plans.zig").EmissionOrder;
const FailureOr = @import("./common.zig").FailureOr;
const LoadsByUser = @import("./PlacementCounts.zig").LoadsByUser;
const PlanTables = @import("./PlanTables.zig").PlanTables;
const RefRewriter = @import("./operand_walk.zig").RefRewriter;
const ResultPointer = @import("./FrameLayout.zig").ResultPointer;
const SlotLayout = @import("./SlotLayout.zig").SlotLayout;
const SpillPlan = @import("./plans.zig").SpillPlan;
const StoreByDef = @import("./PlacementCounts.zig").StoreByDef;
const SuspensionGraph = @import("./SuspensionGraph.zig").SuspensionGraph;
const TaskHeadLayout = @import("./common.zig").TaskHeadLayout;
const TaskStateIndex = @import("./common.zig").TaskStateIndex;
const abortCompilation = @import("./common.zig").abortCompilation;
const airViewOf = @import("./air_view.zig").airViewOf;
const alwaysAssert = @import("./common.zig").alwaysAssert;
const appendParamLoad = @import("./FrameLayout.zig").appendParamLoad;
const bodyEntry = @import("./SuspensionGraph.zig").bodyEntry;
const dataHoldsRef = @import("./placement_checks.zig").dataHoldsRef;
const dataOf = @import("./air_view.zig").dataOf;
const decodeAirFailure = @import("./common.zig").decodeAirFailure;
const decodeAirFailureFmt = @import("./common.zig").decodeAirFailureFmt;
const emitParamFieldPtr = @import("./FrameLayout.zig").emitParamFieldPtr;
const emitsNothing = @import("./plans.zig").emitsNothing;
const emittedBodyFailure = @import("./common.zig").emittedBodyFailure;
const instructionFailure = @import("./common.zig").instructionFailure;
const liveAcrossSuspend = @import("./SuspensionGraph.zig").liveAcrossSuspend;
const log = @import("./common.zig").log;
const logAllocStore = @import("./LocalAddress.zig").logAllocStore;
const naturalPtrType = @import("./EmittedBody.zig").naturalPtrType;
const no_node = @import("./plans.zig").no_node;
const paramSlotFieldAt = @import("./FrameLayout.zig").paramSlotFieldAt;
const relinkSiteArgs = @import("./plan_build.zig").relinkSiteArgs;
const reportMissedRef = @import("./placement_checks.zig").reportMissedRef;
const singleValueRef = @import("./air_view.zig").singleValueRef;
const tagOf = @import("./air_view.zig").tagOf;
const walkInstruction = @import("./plan_build.zig").walkInstruction;
/// How a definition reaches the readers `placeReads` rewrites. The two arms are the two sources
/// there are, and putting them in one union is what makes an impossible pair unrepresentable: a
/// value with storage cannot take the single-value path, and a value with no storage cannot take a
/// load.
///
/// The pair used to be `?Air.Inst.Index` plus a five-member `ReadShape`, and that let two members
/// name a branch they can never reach: a call result and a resume value are handed a non-optional
/// slot by their own placement (see `placeCallResultReads` / `placeYieldReads`), so their `slot_ptr`
/// is never null and the zero-width failure below is not theirs to report. A shape that cannot occur
/// is the same defect as a placement for values that have no storage.
pub const ReadSource = union(enum) {
    /// Storage the prologue can point a reader at: an entry-zone alloca, a frame field, the loop
    /// switch's slot, or the task's resume payload. The value has runtime bits, so every reader
    /// loads through it and the single-value path does not apply.
    slot: Air.Inst.Index,
    /// No storage at all: the value is the type's one possible value, which every reader names
    /// directly. Only a value with no runtime bits is delivered this way, and only the paths that
    /// can hand `placeReads` no storage name an origin, because the origin is the failure's subject
    /// when the type turns out to have neither storage nor a single value.
    single: ZeroWidthOrigin,
};
/// Which path delivered a zero-width value to its readers.
///
///   * a container -- its deliveries and reads name the type's one value, so it owns no slot;
///   * the zero-width walk over `zcall` results and `@yield` resume values -- the instruction still
///     drives its child or parks the task, only its value stops being storage.
///
/// A spilled definition is not a third path. A definition reaches `SpillPlan.defs` only through the
/// `needs_slot` gate, and a zero-width definition has no readers at all (see `analyzeSpills`), so it
/// never gets a slot and never reaches `emitSpills`. A call result with runtime bits and a resume
/// value with runtime bits are absent for a different reason: their placement hands `placeReads` a
/// slot, so they never ask this question.
pub const ZeroWidthOrigin = enum {
    container,
    z_inst,

    pub fn token(self: ZeroWidthOrigin) []const u8 {
        return switch (self) {
            .container => "container-reads",
            .z_inst => "zero-width-reads",
        };
    }
};
/// Which redirect the prologue is performing. The value names the rewrite in the debug log and
/// keeps the four call sites from spelling their own label.
pub const RewriteContext = enum {
    param_rewrite,
    alloc_rewrite,
    ret_ptr_rewrite,
    ret_ptr_scratch,

    pub fn token(self: RewriteContext) []const u8 {
        return switch (self) {
            .param_rewrite => "param-rewrite",
            .alloc_rewrite => "alloc-rewrite",
            .ret_ptr_rewrite => "ret-ptr-rewrite",
            .ret_ptr_scratch => "ret-ptr-scratch",
        };
    }
};
/// Which cleanup body owns a body, if any. A cleanup is an entry domain of its own: the cancel arm
/// enters it at most once per task, so a reader there is placed at the cleanup entry rather than by
/// the drive-cycle question. The owner chain of a body nested inside the cleanup reaches the same
/// cleanup body id. A broken chain is an internal invariant break, not a fourth answer.
pub const CleanupOwner = union(enum) { not_cleanup, body: u32 };
/// One cleanup body's readers of a parameter. The body runs at most once per task, so one load at
/// its first member serves every reader, including readers inside loops the cleanup contains.
pub const ParamCleanupGroup = struct {
    body_id: u32,
    first_inst: Air.Inst.Index,
    readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
};
/// One parameter's cycle readers that share a container, plus the single drive root the container is
/// reached from. A group is one preheader load: every reader in it is redirected to that load.
pub const ParamCycleGroup = struct {
    container: Air.Inst.Index,
    root_node: u32,
    readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
};
/// One cycle reader's drive-root answer, kept only long enough to log it after the whole parameter
/// has been classified: a group's placement can still fall back because another reader in the same
/// parameter has no usable container.
pub const ParamRootDecision = struct {
    reader: Air.Inst.Index,
    container: Air.Inst.Index,
    roots_count: u8,
    is_entry: bool,
    accepted: bool,
};
/// The material every body position may depend on, laid down before the walk emits anything, plus
/// the rewrites that point the body's uses at it: the frame access, the parameter and return-pointer
/// redirects, the slots for spilled values and for delivered results, and the reads that consume them.
/// A spilled definition and a delivered result take the same path (a slot pointer laid down ahead of
/// the body, a store where the value is defined, a load at every reader); the shapes differ only in
/// where that slot lives -- a frame field, an entry-zone alloca for a call result, or the resume payload the
/// driver fills -- which is why they share this walker and these tables instead of repeating the
/// argument list per shape. Everything here mutates the AIR being built, so the struct is built once
/// the frame is final (the frame decides which slot a value gets) and lives until the emitter reads
/// the two maps back.
pub const BodyPrologue = @This();
pt: Zcu.PerThread,
sema: *Sema,
gpa: std.mem.Allocator,
writer: *AirWriter,
emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
tables: *PlanTables,
layout: *const SlotLayout,
spill: *SpillPlan,
emission_order: *const EmissionOrder,
graph: *SuspensionGraph,
params: BodyParams,
frame_ptr_inst: Air.Inst.Index,
result_ptr: ?ResultPointer,
loads_by_user: *LoadsByUser,
store_by_def: *StoreByDef,

/// One parameter's rewrite state: the seven temporary lists the collection and classification
/// fill, plus the fallback flag that decides whether the cycle groups can carry a preheader
/// load. The lists live together because every one of them is per-parameter scratch and the
/// three stages below hand the same set forward; keeping them in one owner is what lets
/// `deinit` release the two group tables' nested readers in the same place that creates them.
pub const ParamReaders = struct {
    readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    cleanup_groups: std.ArrayListUnmanaged(ParamCleanupGroup) = .empty,
    cycle_readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    plain_readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    prologue_readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    groups: std.ArrayListUnmanaged(ParamCycleGroup) = .empty,
    root_decisions: std.ArrayListUnmanaged(ParamRootDecision) = .empty,
    fallback_to_prologue: bool = false,

    pub fn deinit(self: *ParamReaders, gpa: std.mem.Allocator) void {
        self.readers.deinit(gpa);
        for (self.cleanup_groups.items) |*group| group.readers.deinit(gpa);
        self.cleanup_groups.deinit(gpa);
        self.cycle_readers.deinit(gpa);
        self.plain_readers.deinit(gpa);
        self.prologue_readers.deinit(gpa);
        for (self.groups.items) |*group| group.readers.deinit(gpa);
        self.groups.deinit(gpa);
        self.root_decisions.deinit(gpa);
    }

    /// Sort one parameter's emitted readers by where their load has to run: a cleanup entry, a
    /// cycle container's preheader, or the function prologue. The cycle/plain split is the only
    /// decision made here; `classify` still has to check that every cycle reader of one container
    /// shares a drive entry.
    pub fn collect(self: *ParamReaders, prologue: *BodyPrologue, arg_inst: Air.Inst.Index) !FailureOr(void) {
        var user_cursor = prologue.emission_order.users.usersCursor(arg_inst);
        while (user_cursor.next()) |user| {
            if (user == arg_inst) continue;
            if (!prologue.readerIsEmitted(user)) continue;
            try self.readers.append(prologue.gpa, user);
            const owner = prologue.cleanupOwner(prologue.readerBodyId(user));
            switch (owner) {
                .body => |cleanup_body_id| {
                    const first_inst = prologue.firstBodyMember(cleanup_body_id) orelse
                        return .{ .failure = decodeAirFailureFmt("prologue-cleanup-entry", "body_id={d}", .{cleanup_body_id}) };
                    var group_index: ?usize = null;
                    for (self.cleanup_groups.items, 0..) |group, index| {
                        if (group.body_id == cleanup_body_id) {
                            group_index = index;
                            break;
                        }
                    }
                    if (group_index == null) {
                        try self.cleanup_groups.append(prologue.gpa, .{
                            .body_id = cleanup_body_id,
                            .first_inst = first_inst,
                        });
                        group_index = self.cleanup_groups.items.len - 1;
                    }
                    try self.cleanup_groups.items[group_index.?].readers.append(prologue.gpa, user);
                },
                .not_cleanup => {
                    if (prologue.readerRepeatsWithinDrive(user)) {
                        try self.cycle_readers.append(prologue.gpa, user);
                    } else {
                        try self.plain_readers.append(prologue.gpa, user);
                    }
                },
            }
        }
        return .{ .ok = {} };
    }

    /// Turn the cycle readers into one group per container and decide whether their preheader
    /// loads are admissible. A reader a container cannot cover, or a drive with several possible
    /// entries, falls back to the single prologue load that dominates every ordinary reader.
    /// Cleanup groups are placed separately: their body entry is the only path the cancel arm
    /// takes, and a prologue load there would be paid by every normal drive.
    pub fn classify(self: *ParamReaders, prologue: *BodyPrologue, entry_root: u32) !FailureOr(void) {
        for (self.cycle_readers.items) |user| {
            const user_node = prologue.emission_order.pos_of.get(user) orelse
                abortCompilation("a parameter reader is not in the emission order: inst={d}", .{
                    @intFromEnum(user),
                });
            // Cleanup readers never reach this query: `rewriteStorage` places them at their own
            // body entry, not by the cycle question. A repeating reader always has an enclosing
            // loop (or is the loop switch head), so a miss here is a body-tree/graph
            // disagreement rather than a reader without a container.
            const container = prologue.cycleContainer(user);
            const container_node = prologue.emission_order.pos_of.get(container) orelse
                abortCompilation("a cycle container is not in the emission order: inst={d}", .{
                    @intFromEnum(container),
                });
            const roots = prologue.graph.driveRootSet(entry_root, user_node);
            const root_count: u8 = switch (roots) {
                .single => 1,
                .multiple => 2,
                .none => 0,
            };
            const enters_at_entry = switch (roots) {
                .single => |root| root == entry_root,
                else => false,
            };
            try self.root_decisions.append(prologue.gpa, .{
                .reader = user,
                .container = container,
                .roots_count = root_count,
                .is_entry = enters_at_entry,
                .accepted = false,
            });
            const root_node = switch (roots) {
                .single => |root| root,
                .multiple, .none => {
                    self.fallback_to_prologue = true;
                    break;
                },
            };
            // A root inside the container means a drive can resume there without running the
            // container's own instruction; a load hung on the container would not have run.
            if (container_node < root_node) {
                self.fallback_to_prologue = true;
                break;
            }
            var group_index: ?usize = null;
            for (self.groups.items, 0..) |*group, index| {
                if (group.container == container) {
                    group_index = index;
                    break;
                }
            }
            if (group_index) |index| {
                // One container, one load: every reader share of it must come from the same drive
                // entry, or the first reader's load is not guaranteed to have run on the other
                // reader's path.
                if (self.groups.items[index].root_node != root_node) {
                    self.fallback_to_prologue = true;
                    break;
                }
            } else {
                try self.groups.append(prologue.gpa, .{ .container = container, .root_node = root_node });
                group_index = self.groups.items.len - 1;
            }
            try self.groups.items[group_index.?].readers.append(prologue.gpa, user);
            self.root_decisions.items[self.root_decisions.items.len - 1].accepted = true;
        }
        for (self.root_decisions.items) |decision| {
            log.debug("param-root-set: container={d} reader={d} roots={d} entry={} placement={s}", .{
                @intFromEnum(decision.container),
                @intFromEnum(decision.reader),
                decision.roots_count,
                decision.is_entry,
                if (decision.accepted and !self.fallback_to_prologue) "preheader" else "prologue",
            });
        }
        if (self.fallback_to_prologue) {
            try self.prologue_readers.appendSlice(prologue.gpa, self.cycle_readers.items);
            try self.prologue_readers.appendSlice(prologue.gpa, self.plain_readers.items);
        }
        return .{ .ok = {} };
    }

    /// Lay down the one field pointer the parameter's loads share, then one load per placement
    /// its readers were sorted into. The all-uses sweep closes the parameter: it is the audit for
    /// a reference the users index did not report, and it has to run after every placement.
    /// Between them it would re-point the readers whose own redirect has not been written yet --
    /// cleanup groups and container preheaders both sit after the prologue -- and their
    /// `redirectRead` would then find nothing, silently leaving its load dead and reporting a
    /// placement that did not happen. A remaining reference reaches this dominating prologue load
    /// instead.
    pub fn emit(
        self: *ParamReaders,
        prologue: *BodyPrologue,
        arg_inst: Air.Inst.Index,
        slot_pos: usize,
        inst_count: u32,
    ) !FailureOr(void) {
        const field = paramSlotFieldAt(slot_pos);
        const arg_ty = dataOf(prologue.sema, arg_inst).arg.ty.toType();
        // All placements share the one field pointer; the loads differ only in where they run.
        const field_ptr = try emitParamFieldPtr(prologue.pt, prologue.writer, prologue.frame_ptr_inst, arg_inst, field);
        try prologue.emitted_body.append(prologue.gpa, field_ptr);
        var walker = RefRewriter{ .sema = prologue.sema };

        // The prologue load is laid down first because it has to dominate every reader it
        // serves; its readers are redirected with the others below, and the all-uses sweep that
        // ends this parameter runs after them (see the note there).
        const prologue_load: ?Air.Inst.Index = if (self.prologue_readers.items.len != 0) blk: {
            const load = try appendParamLoad(prologue.writer, field_ptr, arg_inst);
            try prologue.emitted_body.append(prologue.gpa, load);
            break :blk load;
        } else null;
        if (prologue_load) |load| {
            for (self.prologue_readers.items) |user| {
                if ((try prologue.redirectRead(&walker, user, arg_inst, load.toRef())).failureOrNull()) |failure|
                    return .{ .failure = failure };
            }
        }

        for (self.cleanup_groups.items) |group| {
            const load = try appendParamLoad(prologue.writer, field_ptr, arg_inst);
            try prologue.registerLoad(group.first_inst, load);
            log.debug("param-cleanup-load: body_id={d} param_inst={d} first_inst={d} reader_count={d} placement=cleanup-entry", .{
                group.body_id,
                @intFromEnum(arg_inst),
                @intFromEnum(group.first_inst),
                group.readers.items.len,
            });
            for (group.readers.items) |user| {
                if ((try prologue.redirectRead(&walker, user, arg_inst, load.toRef())).failureOrNull()) |failure|
                    return .{ .failure = failure };
            }
        }

        if (!self.fallback_to_prologue) {
            for (self.groups.items) |group| {
                const load = try appendParamLoad(prologue.writer, field_ptr, arg_inst);
                try prologue.registerLoad(group.container, load);
                for (group.readers.items) |user| {
                    if ((try prologue.redirectRead(&walker, user, arg_inst, load.toRef())).failureOrNull()) |failure|
                        return .{ .failure = failure };
                }
            }
            for (self.plain_readers.items) |user| {
                if ((try prologue.loadRedirect(&walker, user, arg_inst, arg_ty, field_ptr)).failureOrNull()) |failure|
                    return .{ .failure = failure };
            }
        }

        if (prologue_load) |load| {
            if ((try prologue.redirectUses(inst_count, arg_inst, load.toRef(), .param_rewrite)).failureOrNull()) |failure|
                return .{ .failure = failure };
        }
        return .{ .ok = {} };
    }
};

/// Rewrite one parameter's readers and lay down the loads they share. The collection,
/// classification and emission pass one `ParamReaders` between them, so the seven temporary
/// lists have a single owner and are released at the end of the parameter.
pub fn rewriteParamReaders(
    self: *BodyPrologue,
    arg_inst: Air.Inst.Index,
    slot_pos: usize,
    entry_root: u32,
    inst_count: u32,
) Zcu.SemaError!FailureOr(void) {
    var readers = ParamReaders{};
    defer readers.deinit(self.gpa);
    if ((try readers.collect(self, arg_inst)).failureOrNull()) |failure| return .{ .failure = failure };
    // A parameter with no emitted reader keeps its frame slot but costs no material: the caller
    // still writes it, and no instruction in this body will load it.
    if (readers.readers.items.len == 0) return .{ .ok = {} };
    if ((try readers.classify(self, entry_root)).failureOrNull()) |failure| return .{ .failure = failure };
    return readers.emit(self, arg_inst, slot_pos, inst_count);
}

/// Point the body's uses at the material that replaces a function-level value: a frame load for a
/// parameter, a slot pointer for a local that left the stack, or the caller's result location for
/// the return pointer. Runs before any label or dispatch lands, because the operand walker
/// refuses unknown tags (`z_label` among them) and the replacement refs have to dominate every
/// reader.
pub fn rewriteStorage(self: *BodyPrologue) Zcu.SemaError!FailureOr(void) {
    // The body as it stood before any of this material existed. A slot pointer the pass built, or
    // load carries no function-level value, so only the original instructions can hold a
    // reference that needs redirecting -- and reading the count once keeps each rewrite linear
    // in the body instead of in what the rewrites themselves append.
    const inst_count: u32 = @intCast(self.sema.air_instructions.len);
    const entry_root = bodyEntry(self.emission_order, 0) orelse
        return .{ .failure = decodeAirFailure("prologue-body-entry") };
    for (self.params.user_param_insts.items, 0..) |arg_inst, slot_pos| {
        if ((try self.rewriteParamReaders(arg_inst, slot_pos, entry_root, inst_count)).failureOrNull()) |failure|
            return .{ .failure = failure };
    }
    for (self.tables.local_insts.items) |local_inst| {
        // A local that stays on the stack keeps its own storage: there is no slot pointer to
        // send its uses at, and the body lays the `alloc` down itself.
        if (self.layout.local_stack.contains(local_inst)) continue;
        const slot_ptr = try self.writer.appendFieldPtr(
            Air.internedToRef((try naturalPtrType(
                self.pt,
                dataOf(self.sema, local_inst).ty.childType(self.pt.zcu),
            )).toIntern()),
            self.frame_ptr_inst.toRef(),
            self.tables.local_slot.get(local_inst).?,
        );
        try self.emitted_body.append(self.gpa, slot_ptr);
        if ((try self.redirectUses(inst_count, local_inst, slot_ptr.toRef(), .alloc_rewrite)).failureOrNull()) |failure|
            return .{ .failure = failure };
    }
    // A return pointer names the caller's result location. A body whose result has no runtime
    // bits has no such location (`result_ptr` is null), but its `ret_ptr` still needs a defined
    // address: the composite-write path derives field pointers from it, and those instructions
    // stay in the body (the stores through them are the ones Sema already dropped). An `alloc`
    // of the pointer type is the upstream answer for "the address of a zero-bit value": it
    // lowers to a well-defined non-null integer, and nothing is ever written through it.
    if (self.result_ptr) |result_ptr| {
        for (self.tables.ret_ptr_insts.items) |ret_ptr_inst| {
            if ((try self.redirectUses(inst_count, ret_ptr_inst, result_ptr.ref, .ret_ptr_rewrite)).failureOrNull()) |failure|
                return .{ .failure = failure };
        }
    } else {
        for (self.tables.ret_ptr_insts.items) |ret_ptr_inst| {
            const scratch = try self.writer.appendAlloc(dataOf(self.sema, ret_ptr_inst).ty);
            try self.emitted_body.append(self.gpa, scratch);
            if ((try self.redirectUses(inst_count, ret_ptr_inst, scratch.toRef(), .ret_ptr_scratch)).failureOrNull()) |failure|
                return .{ .failure = failure };
        }
    }
    return .{ .ok = {} };
}

/// Whether an instruction the users index reports will actually be laid down as a reader.
/// Debug records and stores a child already filled are dropped by the emitter, so a load placed
/// before them would run without being read. Every other user is a real operand read.
pub fn readerIsEmitted(self: *const BodyPrologue, user: Air.Inst.Index) bool {
    if (emitsNothing(tagOf(self.sema, user))) return false;
    if (self.tables.store_filled.contains(user)) return false;
    return true;
}

/// The body a reader is emitted in. A lowered-try stand-in is not a body member, so its owner is
/// found by reversing `plan.lowered_try_of`. Callers take readers from `UsersIndex` and drop the
/// shapes the emitter skips, so every remaining reader is one of these two; a miss means the
/// body tree, the emission order and the index disagree.
pub fn readerBodyId(self: *const BodyPrologue, user: Air.Inst.Index) u32 {
    const body_tree = self.emission_order.body_tree;
    if (body_tree.body_of.get(user)) |body_id| return body_id;
    var try_it = self.emission_order.lowered_try_of.iterator();
    while (try_it.next()) |entry| {
        if (entry.value_ptr.flag == user or entry.value_ptr.payload == user) {
            return body_tree.body_of.get(entry.key_ptr.*) orelse
                abortCompilation("a lowered try stand-in has no owning body: inst={d}", .{
                    @intFromEnum(entry.key_ptr.*),
                });
        }
    }
    abortCompilation("a parameter reader is neither a body member nor a lowered-try stand-in: inst={d}", .{
        @intFromEnum(user),
    });
}

/// The cleanup body that owns `body_id`, if any. A cleanup body is its own owner; a nested body
/// reaches it through the owner chain, so a reader inside a loop inside a cleanup still answers
/// the same body. The owner relation is a tree: a cycle, a missing owner, or an owner outside
/// the body table means the body tree and the walk disagree, which is not a placement answer.
pub fn cleanupOwner(self: *const BodyPrologue, body_id: u32) CleanupOwner {
    const body_tree = self.emission_order.body_tree;
    var current = body_id;
    var steps: usize = 0;
    while (true) {
        if (@as(usize, current) >= body_tree.bodies.items.len) {
            abortCompilation("body owner chain left the body table: body={d}", .{current});
        }
        if (steps > body_tree.bodies.items.len) {
            abortCompilation("body owner chain does not terminate: body={d}", .{body_id});
        }
        const info = body_tree.bodies.items[current];
        if (info.body_kind == .cleanup_body) return .{ .body = current };
        const owner = info.owner orelse return .not_cleanup;
        current = body_tree.body_of.get(owner) orelse
            abortCompilation("a body owner is not a body member: body={d} owner={d}", .{
                current, @intFromEnum(owner),
            });
        steps += 1;
    }
}

/// The first member of a tabled body. A load placed at a cleanup entry rides in front of this
/// member, so `emitBody` lays it down before anything the cleanup itself emits, a container's own
/// labels included. Callers ask only about a cleanup body that already has a reader, so an empty
/// body or an entry the recording never saw is a failed body read, reported by the caller.
pub fn firstBodyMember(self: *const BodyPrologue, body_id: u32) ?Air.Inst.Index {
    const node = bodyEntry(self.emission_order, body_id) orelse return null;
    if (node == no_node or node >= self.emission_order.order.items.len) return null;
    return self.emission_order.order.items[node];
}

/// Whether one drive can execute this ordinary reader more than once. A cleanup reader never
/// reaches this question: its body is entered at most once per task, and `rewriteStorage`
/// places its load at the cleanup entry. The graph answers the loop question on emission edges:
/// a `@yield` cuts the back edge, a `zcall` does not. The reader came from `UsersIndex`, so its
/// node exists; a miss is an internal invariant break.
pub fn readerRepeatsWithinDrive(self: *BodyPrologue, user: Air.Inst.Index) bool {
    const node = self.emission_order.pos_of.get(user) orelse
        abortCompilation("a parameter reader is not in the emission order: inst={d}", .{
            @intFromEnum(user),
        });
    return self.graph.hasCycleWithinDrive(node);
}

/// The outermost cycle container that encloses the reader and can carry its preheader load.
/// A loop-switch head with no outer cycle is its own container: the member hook emits the load
/// before the switch's initial store and head label, and a dispatch jumps back past it. Callers
/// ask only about a reader the graph reports as repeating within one drive, so the answer is
/// always an enclosing loop (or the reader itself); a cleanup domain or a broken owner chain is
/// an internal invariant break.
pub fn cycleContainer(self: *const BodyPrologue, user: Air.Inst.Index) Air.Inst.Index {
    const body_tree = self.emission_order.body_tree;
    var current = self.readerBodyId(user);
    var container: ?Air.Inst.Index = null;
    var steps: usize = 0;
    while (true) {
        if (@as(usize, current) >= body_tree.bodies.items.len) {
            abortCompilation("body owner chain left the body table: body={d}", .{current});
        }
        if (steps > body_tree.bodies.items.len) {
            abortCompilation("body owner chain does not terminate: inst={d}", .{@intFromEnum(user)});
        }
        const info = body_tree.bodies.items[current];
        // A cleanup body is an entry domain of its own: the cancel arm enters it, and a
        // preheader in an ordinary body does not dominate that entry. Cleanup readers are
        // classified before this query, so reaching one here means the two classifications
        // disagree.
        if (info.body_kind == .cleanup_body) {
            abortCompilation("a cleanup reader reached the cycle-container query: inst={d}", .{
                @intFromEnum(user),
            });
        }
        const owner = info.owner orelse break;
        switch (tagOf(self.sema, owner)) {
            .loop, .loop_switch_br => container = owner,
            else => {},
        }
        current = body_tree.body_of.get(owner) orelse
            abortCompilation("a body owner is not a body member: body={d} owner={d}", .{
                current, @intFromEnum(owner),
            });
        steps += 1;
    }
    if (container) |found| return found;
    if (tagOf(self.sema, user) == .loop_switch_br) return user;
    abortCompilation("a reader that repeats within a drive has no enclosing loop container: inst={d}", .{
        @intFromEnum(user),
    });
}

/// Swap every use of `old` for `new` among the body's first `inst_count` instructions, then the
/// call argument tables (a copy the emitter reads later, so it needs the same redirect). A
/// reference still in place afterwards is one the walk did not see, and the body cannot be laid
/// down with it left behind. `context` names the rewrite in the debug log.
pub fn redirectUses(self: *BodyPrologue, inst_count: u32, old: Air.Inst.Index, new: Air.Inst.Ref, context: RewriteContext) Zcu.SemaError!FailureOr(void) {
    // The call-site tables are not a view of the AIR, so rewriting them first cannot make the walk
    // below enumerate more (or fewer) references; one order for all three redirects keeps this
    // method the only place either happens.
    {
        var site_it = self.tables.call_site_of.valueIterator();
        while (site_it.next()) |site| {
            for (site.user_args.items) |*arg| {
                if (arg.ref.toIndexAllowNone()) |arg_inst| {
                    if (arg_inst == old) arg.ref = new;
                }
            }
        }
    }
    var walker = RefRewriter{ .sema = self.sema };
    for (0..inst_count) |j| {
        const user: Air.Inst.Index = @enumFromInt(j);
        if (user == old) continue;
        const outcome = try walker.visit(user, .{
            .replace = .{ .old = old, .new = new },
        });
        if (!outcome.ok) {
            log.debug("rewrite-unmodeled: context={s} use_inst={d}", .{ context.token(), @intFromEnum(user) });
            return .{ .failure = instructionFailure("operand-walk", tagOf(self.sema, user)) };
        }
        if (dataHoldsRef(self.sema, user, old)) |word| {
            reportMissedRef(self.sema, user, old, word);
            return .{ .failure = emittedBodyFailure(.missed_ref, "use_tag={s} use_inst={d}", .{
                @tagName(tagOf(self.sema, user)), @intFromEnum(user),
            }) };
        }
    }
    return .{ .ok = {} };
}

/// Register a load to splice in front of `user`. A reader may already hold loads for other
/// values, and a container owns one shared load for all readers in its cycle group, so the list
/// is appended to rather than replaced.
pub fn registerLoad(self: *BodyPrologue, user: Air.Inst.Index, load: Air.Inst.Index) Zcu.SemaError!void {
    const entry = try self.loads_by_user.getOrPut(self.gpa, user);
    if (!entry.found_existing) entry.value_ptr.* = .empty;
    try entry.value_ptr.append(self.gpa, load);
}

/// Append a load of `slot_ptr` for `user`, register it against that reader, and point the read at
/// it. The caller owns the guards (which readers need a load at all); this is the part every
/// read shape does the same way.
pub fn loadRedirect(
    self: *BodyPrologue,
    walker: *RefRewriter,
    user: Air.Inst.Index,
    def: Air.Inst.Index,
    def_ty: Type,
    slot_ptr: Air.Inst.Index,
) Zcu.SemaError!FailureOr(void) {
    const load = try self.writer.appendLoad(
        Air.internedToRef(def_ty.toIntern()),
        slot_ptr.toRef(),
    );
    try self.registerLoad(user, load);
    return self.redirectRead(walker, user, def, load.toRef());
}

/// Point one reader at `replacement`, and require that the rewrite landed. The
/// replacement is a slot load for a value that crosses a suspend, or the type's one value for a
/// value that has no bits. The call-site argument tables are a copy of the body's operands, so
/// they are relinked here rather than at each read shape.
///
/// A reader with no reference left is the shape a second rewrite of the same instruction leaves
/// behind: the first replacement stands, the second load is dead, and the placement it reports
/// never happened. Every caller takes its readers from `UsersIndex`, which reports only
/// instructions that hold the definition, so the miss can only come from this pass rewriting one
/// reader twice -- an invariant no program shape can produce, hence `alwaysAssert`.
pub fn redirectRead(
    self: *BodyPrologue,
    walker: *RefRewriter,
    user: Air.Inst.Index,
    def: Air.Inst.Index,
    replacement: Air.Inst.Ref,
) Zcu.SemaError!FailureOr(void) {
    const outcome = try walkInstruction(walker, user, .{ .replace = .{ .old = def, .new = replacement } });
    if (!outcome.ok) return .{ .failure = instructionFailure("operand-walk", tagOf(self.sema, user)) };
    alwaysAssert(outcome.found, "reader holds no reference to the value being redirected", .{});
    relinkSiteArgs(&self.tables.call_site_of, user, def, replacement);
    return .{ .ok = {} };
}

/// Lay down a spilled definition: its slot pointer, the store that fills it, and a load at
/// every reader a suspension separates from the definition. The definition dominates its
/// readers, so the store runs on every path that reaches one; the slot pointer keeps every
/// such load valid after the suspension.
/// Lay down the slot pointer and the definition's store for every spilled value, then point each
/// reader that crosses a suspension at a fresh load of that slot.
///
/// Answers `false` when the operand walk does not model a reader: the shape it cannot enumerate
/// is a failure the caller has to report, not a failure to allocate. Every prologue step that
/// walks answers this way.
pub fn emitSpills(self: *BodyPrologue) Zcu.SemaError!FailureOr(void) {
    // The users index was built before this material existed, so the walk below visits the
    // instructions that existed then; the material itself carries no cross-suspend operand.
    for (self.spill.defs.items) |def| {
        const def_ty = self.spill.ty_of.get(def).?;
        // Both tables hold an entry for every definition: `analyzeSpills` asserts the type has
        // runtime bits before admitting one, and `SlotLayout.init` reserves a slot for each.
        const slot = self.spill.slot_of.get(def).?;
        const slot_ptr = try self.writer.appendFieldPtr(
            Air.internedToRef((try naturalPtrType(self.pt, def_ty)).toIntern()),
            self.frame_ptr_inst.toRef(),
            slot,
        );
        try self.emitted_body.append(self.gpa, slot_ptr);
        const store = try self.writer.appendStore(slot_ptr.toRef(), def.toRef());
        logAllocStore(self.sema, def.toRef(), .spill_def);
        try self.store_by_def.put(self.gpa, def, store);
        var spill_walker = RefRewriter{ .sema = self.sema };
        var user_cursor = self.emission_order.users.usersCursor(def);
        while (user_cursor.next()) |user| {
            if (user == def) continue;
            // The spill set was derived from this same predicate, so a read it does not report is
            // left alone and a read it reports is rewritten: the two passes have to agree, or a
            // read would use the original value across the suspension the slot exists to survive.
            // The index holds laid-down users only, so a read without a node is the index and the
            // node table disagreeing, not a read to skip.
            alwaysAssert(self.emission_order.pos_of.contains(user), "a read the users index reported has no node", .{});
            // A record the emitter lays no instruction down for takes no load, and `analyzeSpills`
            // derived the set without it; `placeReads` skips the same set.
            if (emitsNothing(tagOf(self.sema, user))) continue;
            if (!liveAcrossSuspend(self.graph, &self.emission_order.pos_of, .register_value, def, user)) continue;
            if ((try self.loadRedirect(&spill_walker, user, def, def_ty, slot_ptr)).failureOrNull()) |failure| {
                log.debug("spill-rewrite: use_inst={d}", .{@intFromEnum(user)});
                return .{ .failure = failure };
            }
        }
    }
    return .{ .ok = {} };
}

/// Point every reader of `def` at a fresh load of `slot_ptr`, or, when the value has no runtime
/// bits, at the type's one possible value (`slot_ptr == null`). A load takes the read's own
/// place, so it shares the arm with its consumer and no join can route around it; only an
/// instruction the walk lays down can dangle, and a `br` into a container is that container's
/// delivery, not a read of its result. The unmodeled tag goes into the returned failure so the
/// user-visible wording can name the construct instead of the stage.
///
/// `source` decides which of the two paths this is, so neither call site can ask for a load
/// without storage or a single value without saying where the question came from.
///
/// A one-valued type is named by its one possible value even when that value has no
/// representation of its own (an empty enum's `u0` tag). The consumers this pass rewrites
/// either fold it (`switch_br`), drop the store (Sema drops a store of a type with one possible
/// value), skip the call argument (the callee's parameter iteration reports `.no_bits`), or
/// gate the slot on "has runtime bits" (the result slot and the resume payload). Inline
/// assembly is the one consumer that would materialize it, and Sema rejects a zero-bit operand
/// in `zirAsm`, so an accepted body never hands one to codegen.
pub fn placeReads(
    self: *BodyPrologue,
    def: Air.Inst.Index,
    def_ty: Type,
    source: ReadSource,
) Zcu.SemaError!FailureOr(void) {
    const single: ?Air.Inst.Ref = switch (source) {
        .slot => null,
        .single => |origin| (try singleValueRef(self.sema, def_ty)) orelse {
            // No runtime bits and no single value: a comptime-only type (`type`,
            // `comptime_int`), which Sema keeps out of runtime values (see `singleValueRef`).
            // Refusing here keeps the pass from parking a value its readers could not name.
            return .{ .failure = decodeAirFailure(origin.token()) };
        },
    };
    var walker = RefRewriter{ .sema = self.sema };
    var user_cursor = self.emission_order.users.usersCursor(def);
    while (user_cursor.next()) |user| {
        if (user == def) continue;
        const use_tag = tagOf(self.sema, user);
        // A record the emitter lays no instruction down for is not a reader of this value: the
        // flattening drops it, so a load placed before it would run with nothing to consume it.
        if (emitsNothing(use_tag)) continue;
        // A store the callee's write already filled reads nothing (see `PlanTables.store_filled`),
        // so its operand keeps naming the z instruction and the emitter lays no store down.
        if (self.tables.store_filled.contains(user)) continue;
        if (use_tag == .br and dataOf(self.sema, user).br.block_inst == def) continue;
        const placed = if (single) |value|
            try self.redirectRead(&walker, user, def, value)
        else
            try self.loadRedirect(
                &walker,
                user,
                def,
                def_ty,
                switch (source) {
                    .slot => |slot_ptr| slot_ptr,
                    // `single` is only null on the `.slot` arm, so this arm cannot be reached;
                    // naming it keeps the switch total rather than silently falling through.
                    .single => abortCompilation("a single-value read reached the load path", .{}),
                },
            );
        if (placed.failureOrNull()) |failure| return .{ .failure = failure };
    }
    return .{ .ok = {} };
}

/// A value-carrying container delivers its result into its own frame slot, or into the alloca
/// that stands in for one when the read stays in the same segment. The slot pointer is issued in
/// the prologue, so the read stays valid across a suspend as well. A container whose value has
/// no runtime bits has no slot (`SlotLayout` skipped it) and no store (`carriesValue` refuses
/// it): its readers name the type's one value instead.
pub fn placeContainerReads(self: *BodyPrologue) Zcu.SemaError!FailureOr(void) {
    for (self.tables.value_containers.items) |block_inst| {
        const container_ty = dataOf(self.sema, block_inst).ty_pl.ty.toType();
        if (!container_ty.hasRuntimeBits(self.pt.zcu)) {
            if ((try self.placeReads(block_inst, container_ty, .{ .single = .container })).failureOrNull()) |failure|
                return .{ .failure = failure };
            continue;
        }
        const slot_ptr = if (self.layout.value_container_stack.get(block_inst)) |alloc_inst| alloc_inst else blk: {
            const field_ptr = try self.writer.appendFieldPtr(
                Air.internedToRef((try naturalPtrType(self.pt, container_ty)).toIntern()),
                self.frame_ptr_inst.toRef(),
                self.tables.value_container_slot.get(block_inst).?,
            );
            try self.emitted_body.append(self.gpa, field_ptr);
            break :blk field_ptr;
        };
        if ((try self.placeReads(block_inst, container_ty, .{ .slot = slot_ptr })).failureOrNull()) |failure|
            return .{ .failure = failure };
    }
    return .{ .ok = {} };
}

/// A call result lands in the caller-side slot the frame reserved for it, in the alloca that
/// serves the reads in this segment, or in the loop switch's slot a dispatch re-enters.
pub fn placeCallResultReads(self: *BodyPrologue) Zcu.SemaError!FailureOr(void) {
    for (self.tables.call_result_slot_requests.items) |z_inst| {
        const site = self.tables.call_site_of.get(z_inst).?;
        const callee_result_ty = site.callee_result_ty;
        const slot_ptr: Air.Inst.Index = blk: {
            if (self.layout.call_result_stack.get(z_inst)) |alloc_inst| break :blk alloc_inst;
            // The switch's slot is issued with the entry zone, before the frame access, so the
            // read needs no pointer of its own: the alloca already says where the value is.
            if (self.tables.dispatch_delivery.get(z_inst)) |dispatch_inst| {
                const switch_inst = dataOf(self.sema, dispatch_inst).br.block_inst;
                break :blk self.layout.loop_switch_stack.get(switch_inst) orelse
                    abortCompilation("dispatch delivery without a loop-switch slot", .{});
            }
            const field_ptr = try self.writer.appendFieldPtr(
                Air.internedToRef((try naturalPtrType(self.pt, callee_result_ty)).toIntern()),
                self.frame_ptr_inst.toRef(),
                self.tables.call_result_slot.get(z_inst).?,
            );
            try self.emitted_body.append(self.gpa, field_ptr);
            break :blk field_ptr;
        };
        if ((try self.placeReads(z_inst, callee_result_ty, .{ .slot = slot_ptr })).failureOrNull()) |failure|
            return .{ .failure = failure };
    }
    return .{ .ok = {} };
}

/// A resume value is delivered out of band: the driver writes the argument into the task's
/// `.resuming` payload, so a read that happens before the next suspension reads it in place
/// there, with no slot and no consumer to write for. Only a read that crosses a further
/// suspension needs the frame slot the resume value save fills, and its field pointer is laid
/// down once per yield.
pub fn placeYieldReads(self: *BodyPrologue, task_arg: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
    const direct_state_ptr = try self.payloadStatePointer(task_arg);
    for (self.tables.yield_slot_requests.items) |inst| {
        const yield_ty = dataOf(self.sema, inst).ty_op.ty.toType();
        const yield_ptr_ty_ref = Air.internedToRef((try naturalPtrType(self.pt, yield_ty)).toIntern());
        const slot_ptr: Air.Inst.Index = if (self.layout.yield_direct.contains(inst)) payload_slot: {
            const payload_ptr = try self.writer.appendFieldPtr(
                yield_ptr_ty_ref,
                direct_state_ptr.?.toRef(),
                TaskStateIndex.resuming,
            );
            try self.emitted_body.append(self.gpa, payload_ptr);
            break :payload_slot payload_ptr;
        } else frame_slot: {
            const field_ptr = try self.writer.appendFieldPtr(
                yield_ptr_ty_ref,
                self.frame_ptr_inst.toRef(),
                self.tables.yield_slot.get(inst).?,
            );
            try self.emitted_body.append(self.gpa, field_ptr);
            break :frame_slot field_ptr;
        };
        if ((try self.placeReads(inst, yield_ty, .{ .slot = slot_ptr })).failureOrNull()) |failure|
            return .{ .failure = failure };
    }
    return .{ .ok = {} };
}

/// A suspension whose value has no runtime bits: a `z_yield` with a zero-width resume type, or a
/// `z_call` with a zero-width result. There is nothing to park and nothing to read back, so every
/// reader names the type's one possible value on both sides of the suspend. The instruction
/// itself stays (a yield still parks, a call still drives its child); only its value stops being
/// storage.
///
/// A type with no runtime bits is named by its one possible value. `noreturn`'s is the
/// unreachable marker, which the emitter lowers as `unreachable`; an empty enum's is its `u0`
/// tag, which the accepted consumers above do not materialize (inline assembly rejects it in
/// Sema; see `placeReads`). A value with no reader at all needs neither: the call still drives,
/// the yield still parks.
pub fn placeZeroWidthReads(self: *BodyPrologue) Zcu.SemaError!FailureOr(void) {
    const sets = [_]*const std.AutoHashMapUnmanaged(Air.Inst.Index, void){
        &self.tables.zero_width_calls,
        &self.tables.zero_width_yields,
    };
    for (sets) |set| {
        var site_it = set.keyIterator();
        while (site_it.next()) |inst| {
            const ty = airViewOf(self.sema).typeOfIndex(inst.*, &self.pt.zcu.intern_pool);
            if ((try self.placeReads(inst.*, ty, .{ .single = .z_inst })).failureOrNull()) |failure|
                return .{ .failure = failure };
        }
    }
    return .{ .ok = {} };
}

/// Issue the task's resume-payload pointer, once, when some yield reads its value straight from
/// the payload instead of going through a frame slot (the resume value save fills that slot).
pub fn payloadStatePointer(self: *BodyPrologue, task_arg: Air.Inst.Index) Zcu.SemaError!?Air.Inst.Index {
    if (self.layout.yield_direct.count() == 0) return null;
    const task_ty = self.tables.task_ty.?;
    const task_ptr = try self.writer.appendBitcast(
        Air.internedToRef((try self.pt.singleMutPtrType(task_ty)).toIntern()),
        task_arg.toRef(),
    );
    const state_ty = task_ty.fieldType(TaskHeadLayout.state, self.pt.zcu);
    const state_ptr_inst = try self.writer.appendFieldPtr(
        Air.internedToRef((try self.pt.singleMutPtrType(state_ty)).toIntern()),
        task_ptr.toRef(),
        TaskHeadLayout.state,
    );
    try self.emitted_body.appendSlice(self.gpa, &.{ task_ptr, state_ptr_inst });
    return state_ptr_inst;
}
/// A zfn body's parameters in the order the zfn ABI lays them down: the user's own first, then the
/// three hidden ones -- the task pointer (the allocation base/head, the same for every frame in the
/// call chain), the frame pointer, and the result pointer.
pub const BodyParams = struct {
    user_param_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    task: Air.Inst.Index,
    frame: Air.Inst.Index,
    result: Air.Inst.Index,

    pub fn deinit(self: *BodyParams, gpa: std.mem.Allocator) void {
        self.user_param_insts.deinit(gpa);
    }
};
