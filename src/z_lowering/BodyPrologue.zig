//! Body prologue in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const CallSite = @import("./CallSite.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const InstTable = @import("./InstTable.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const Operands = @import("./Operands.zig");
const PlanTables = @import("./PlanTables.zig");
const SlotLayout = @import("./SlotLayout.zig");
const SpliceTables = @import("./SpliceTables.zig");
const SpillRecord = @import("./SpillRecord.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const TaskHead = @import("./TaskHead.zig");
const TypeFacts = @import("./TypeFacts.zig");
const LoadsBefore = SpliceTables.LoadsBefore;
const RefReader = Operands.RefReader;
const RefRewriter = Operands.RefRewriter;
const ResultPointer = FrameLayout.ResultPointer;
const StoreByDef = SpliceTables.StoreByDef;
const ZFnParams = TaskHead.ZFnParams;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;
const log = FailureChannel.log;

/// The material every body position may depend on, laid down before the walk emits anything, plus
/// the rewrites that point the body's uses at it: the frame access, the parameter and return-pointer
/// redirects, the slots for spilled values and for delivered results, and the reads that consume them.
/// A spilled definition and a delivered result take the same path (a slot pointer laid down ahead of
/// the body, a store where the value is defined, and the read-back loads their readers share); the
/// shapes differ only in where that slot lives -- a frame field, an entry-zone alloca for a call
/// result, or the resume payload the driver fills -- which is why they share this walker and these
/// tables instead of repeating the argument list per shape. Everything here mutates the AIR being
/// built, so the struct is built once the frame is final (the frame decides which slot a value gets)
/// and lives until the emitter reads the two maps back.
const BodyPrologue = @This();

pt: Zcu.PerThread,
sema: *Sema,
gpa: std.mem.Allocator,
/// The body boundary's ledger; every step here runs inside the boundary's transaction.
failures: *FailureChannel.FailureSink,
writer: *AirWriter,
emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
tables: *PlanTables,
layout: *const SlotLayout,
spill: *SpillRecord,
emission_order: *const EmissionOrder,
graph: *SuspensionGraph,
params: ZFnParams,
frame_ptr_inst: Air.Inst.Index,
result_ptr: ?ResultPointer,
loads_before: *LoadsBefore,
store_by_def: *StoreByDef,

/// One cleanup body's readers of a parameter. The body runs at most once per task, so one load at
/// its first member serves every reader, including readers inside loops the cleanup contains.
const ParamCleanupGroup = struct {
    body_id: u32,
    first_inst: Air.Inst.Index,
    readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
};

/// One parameter's cycle readers that share a container. A group is one preheader load: every
/// reader in it is redirected to that load.
const ParamCycleGroup = struct {
    container: Air.Inst.Index,
    readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
};

/// Why one cycle reader kept or lost its preheader load, named after the proof that failed. The
/// reason travels with the decision so a fallback names the reader that caused it instead of only
/// showing the aggregate result.
const PlacementReason = enum {
    admissible,
    root_not_before,
    anchor_crosses_suspend,

    fn token(self: PlacementReason) []const u8 {
        return switch (self) {
            .admissible => "admissible",
            .root_not_before => "root-not-before",
            .anchor_crosses_suspend => "anchor-crosses-suspend",
        };
    }
};

/// One cycle reader's container and the reason it kept or lost its preheader load. Every cycle
/// reader gets a decision, even after the parameter has fallen back, so the transcript names all of
/// them.
const ParamPlacementDecision = struct {
    reader: Air.Inst.Index,
    container: Air.Inst.Index,
    reason: PlacementReason,
};

/// One parameter's rewrite state: the seven temporary lists the collection and classification
/// fill, plus the fallback flag that decides whether the cycle groups can carry a preheader
/// load. The lists live together because every one of them is per-parameter scratch and the
/// three stages below hand the same set forward; keeping them in one owner is what lets
/// `deinit` release the two group tables' nested readers in the same place that creates them.
const ParamReaders = struct {
    readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    cleanup_groups: std.ArrayListUnmanaged(ParamCleanupGroup) = .empty,
    cycle_readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    plain_readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    prologue_readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    groups: std.ArrayListUnmanaged(ParamCycleGroup) = .empty,
    placement_decisions: std.ArrayListUnmanaged(ParamPlacementDecision) = .empty,
    fallback_to_prologue: bool = false,

    fn deinit(self: *ParamReaders, gpa: std.mem.Allocator) void {
        self.readers.deinit(gpa);
        for (self.cleanup_groups.items) |*group| group.readers.deinit(gpa);
        self.cleanup_groups.deinit(gpa);
        self.cycle_readers.deinit(gpa);
        self.plain_readers.deinit(gpa);
        self.prologue_readers.deinit(gpa);
        for (self.groups.items) |*group| group.readers.deinit(gpa);
        self.groups.deinit(gpa);
        self.placement_decisions.deinit(gpa);
    }

    /// Sort one parameter's emitted readers by where their load has to run: a cleanup entry, a
    /// cycle container's preheader, or the function prologue. The cycle/plain split is the only
    /// decision made here; `classify` still has to check that every cycle reader of one container
    /// shares a drive entry.
    fn collect(self: *ParamReaders, prologue: *BodyPrologue, arg_inst: Air.Inst.Index) FailureChannel.Error!void {
        var user_cursor = prologue.emission_order.users.cursor(arg_inst);
        while (user_cursor.next()) |user| {
            if (user == arg_inst) continue;
            if (!prologue.isEmittedRead(arg_inst, user)) continue;
            try self.readers.append(prologue.gpa, user);
            const owner = prologue.cleanupOwner(prologue.readerBodyId(user));
            switch (owner) {
                .body => |cleanup_body_id| {
                    const first_inst = prologue.firstBodyMember(cleanup_body_id) orelse
                        return prologue.failures.refuse(FailureChannel.decodeAirFailureFmt("prologue-cleanup-entry", "body_id={d}", .{cleanup_body_id}));
                    const group_index = try self.cleanupGroupFor(prologue, cleanup_body_id, first_inst);
                    try self.cleanup_groups.items[group_index].readers.append(prologue.gpa, user);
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
        return;
    }

    /// Index of the cleanup group for one cleanup body, appending the group when this is its first
    /// reader. `first_inst` is where the group's load is laid down, so it is only read while the
    /// group is created.
    fn cleanupGroupFor(
        self: *ParamReaders,
        prologue: *BodyPrologue,
        cleanup_body_id: u32,
        first_inst: Air.Inst.Index,
    ) std.mem.Allocator.Error!usize {
        for (self.cleanup_groups.items, 0..) |group, index| {
            if (group.body_id == cleanup_body_id) return index;
        }
        try self.cleanup_groups.append(prologue.gpa, .{
            .body_id = cleanup_body_id,
            .first_inst = first_inst,
        });
        return self.cleanup_groups.items.len - 1;
    }

    /// Index of the cycle group for one container, appending the group when this is its first
    /// reader. Both proofs below are asked per reader against the container, so two readers that
    /// share a container share the one preheader load it carries.
    fn cycleGroupFor(
        self: *ParamReaders,
        prologue: *BodyPrologue,
        container: Air.Inst.Index,
    ) std.mem.Allocator.Error!usize {
        for (self.groups.items, 0..) |group, index| {
            if (group.container == container) return index;
        }
        try self.groups.append(prologue.gpa, .{ .container = container });
        return self.groups.items.len - 1;
    }

    /// Turn the cycle readers into one group per container and decide whether their preheader
    /// loads are admissible. A reader the container cannot serve falls back to the single prologue
    /// load that dominates every ordinary reader. Cleanup groups are placed separately: their body
    /// entry is the only path the cancel arm takes, and a prologue load there would be paid by every
    /// normal drive.
    ///
    /// The two proofs are the ones `preheaderFor` asks of every other source, minus the definition
    /// guard: a parameter's slot is filled before the first drive, so no store has to precede the
    /// preheader. Asking them here rather than through a root count is what lets a loop behind a
    /// `zcall` take the preheader: the call's continuation is a second drive entry, and both it and
    /// the entry body stand before the container.
    ///
    /// The head reader (`user == container`) is exempt from both. Its parameter read is the initial
    /// store in front of the head label, and a dispatch jumps to that label without re-running the
    /// store; a drive resuming at a continuation inside the case body never re-executes the head, so
    /// the preheader load has run on every path that reads the parameter. Every non-head reader
    /// keeps both proofs: a root past the container means the resumed drive reaches that reader
    /// without the preheader load, and the anchor proof covers a suspension between the container
    /// and the reader.
    ///
    /// Every reader gets a decision even after the parameter has fallen back, so the transcript
    /// names all of them and why each one could not keep its preheader load.
    fn classify(self: *ParamReaders, prologue: *BodyPrologue, entry_root: u32) FailureChannel.Error!void {
        for (self.cycle_readers.items) |user| {
            // Cleanup readers never reach this query: `rewriteStorage` places them at their own
            // body entry, not by the cycle question. A repeating reader always has an enclosing
            // loop (or is the loop switch head), so a miss here is a body-tree/graph
            // disagreement rather than a reader without a container.
            const container = prologue.cycleContainer(user);
            const container_node = prologue.emission_order.pos_of.get(container) orelse
                abortCompilation("a cycle container is not in the emission order: inst={d}", .{
                    @intFromEnum(container),
                });
            var reason: PlacementReason = .admissible;
            // A root past the container means a drive can resume there without running the
            // container's own instruction, so a load hung on the container would not have run. A
            // root *at* the container is admissible: a suspend point's continuation label is laid
            // down by that point's own emitter, ahead of the `loads_before` entry registered on the
            // member that follows it, so a drive entering at the label runs the preheader load
            // before the container's body. That order is an emitter invariant, not a property of
            // this file; moving either side of it makes equality as unsafe as a root further in.
            // The head reader is the one exemption: its read is the initial store before the head
            // label, not a read the dispatch re-executes (see the doc above).
            if (user != container and !prologue.graph.driveRootsAtOrBefore(entry_root, container_node)) {
                reason = .root_not_before;
            } else if (user != container and !prologue.graph.anchorReachesInSegment(
                &prologue.emission_order.pos_of,
                container,
                user,
            )) {
                reason = .anchor_crosses_suspend;
            }
            if (reason == .admissible) {
                const group_index = try self.cycleGroupFor(prologue, container);
                try self.groups.items[group_index].readers.append(prologue.gpa, user);
            }
            try self.placement_decisions.append(prologue.gpa, .{
                .reader = user,
                .container = container,
                .reason = reason,
            });
            if (reason != .admissible) self.fallback_to_prologue = true;
        }
        for (self.placement_decisions.items) |decision| {
            log.debug("param-load-placement: container={d} reader={d} placement={s} reason={s}", .{
                @intFromEnum(decision.container),
                @intFromEnum(decision.reader),
                if (decision.reason == .admissible and !self.fallback_to_prologue) "preheader" else "prologue",
                decision.reason.token(),
            });
        }
        if (self.fallback_to_prologue) {
            try self.prologue_readers.appendSlice(prologue.gpa, self.cycle_readers.items);
            try self.prologue_readers.appendSlice(prologue.gpa, self.plain_readers.items);
        }
        return;
    }

    /// Lay down the one field pointer the parameter's loads share, then one load per placement
    /// its readers were sorted into -- one per covering anchor for the ordinary readers, one per
    /// cleanup body, one per cycle container, and the single prologue load that replaces all of them when the
    /// cycle proof falls back. The all-uses sweep closes the parameter: it is the audit for
    /// a reference the users index did not report, and it has to run after every placement.
    /// Between them it would re-point the readers whose own redirect has not been written yet --
    /// cleanup groups and container preheaders both sit after the prologue -- and their
    /// `redirectRead` would then find nothing, silently leaving its load dead and reporting a
    /// placement that did not happen. When the prologue load exists, a remaining reference reaches
    /// that dominating load; otherwise `auditUses` performs the same sweep as a check only.
    fn emit(
        self: *ParamReaders,
        prologue: *BodyPrologue,
        arg_inst: Air.Inst.Index,
        slot_pos: usize,
        inst_count: u32,
    ) FailureChannel.Error!void {
        const field = FrameLayout.paramSlotFieldAt(slot_pos);
        // All placements share the one field pointer; the loads differ only in where they run.
        const field_ptr = try FrameLayout.emitParamFieldPtr(prologue.pt, prologue.writer, prologue.frame_ptr_inst, arg_inst, field);
        try prologue.emitted_body.append(prologue.gpa, field_ptr);
        var walker: RefRewriter = .{ .sema = prologue.sema };

        // The prologue load is laid down first because it has to dominate every reader it
        // serves; its readers are redirected with the others below, and the all-uses sweep that
        // ends this parameter runs after them (see the note there). Without it the sweep still
        // runs, as a check only, so no parameter skips the audit.
        const prologue_load: ?Air.Inst.Index = if (self.prologue_readers.items.len != 0) blk: {
            const load = try FrameLayout.appendParamLoad(prologue.writer, field_ptr, arg_inst);
            try prologue.emitted_body.append(prologue.gpa, load);
            break :blk load;
        } else null;
        if (prologue_load) |load| {
            for (self.prologue_readers.items) |user| {
                try prologue.redirectRead(&walker, user, arg_inst, load.toRef());
            }
        }

        for (self.cleanup_groups.items) |group| {
            const load = try FrameLayout.appendParamLoad(prologue.writer, field_ptr, arg_inst);
            try prologue.loads_before.add(prologue.gpa, group.first_inst, load);
            log.debug("param-cleanup-load: body_id={d} param_inst={d} first_inst={d} reader_count={d} placement=cleanup-entry", .{
                group.body_id,
                @intFromEnum(arg_inst),
                @intFromEnum(group.first_inst),
                group.readers.items.len,
            });
            for (group.readers.items) |user| {
                try prologue.redirectRead(&walker, user, arg_inst, load.toRef());
            }
        }

        if (!self.fallback_to_prologue) {
            for (self.groups.items) |group| {
                const load = try FrameLayout.appendParamLoad(prologue.writer, field_ptr, arg_inst);
                try prologue.loads_before.add(prologue.gpa, group.container, load);
                for (group.readers.items) |user| {
                    try prologue.redirectRead(&walker, user, arg_inst, load.toRef());
                }
            }
            // Ordinary readers take the same grouping as a spilled value's: a parameter's slot
            // supports the same argument (filled before the first drive and never stored in the
            // body), so an earlier anchor that dominates a later reader covers it, and the only
            // separation left is a drive that resumes between them. `classify` already took the
            // readers that repeat inside a drive, so no group here can reach a preheader.
            var body_groups = try prologue.groupByBody(self.plain_readers.items, .def_reader, null);
            defer body_groups.deinit(prologue.gpa);
            for (body_groups.groups.items) |group| {
                const load = try FrameLayout.appendParamLoad(prologue.writer, field_ptr, arg_inst);
                try prologue.loads_before.add(prologue.gpa, group.anchor, load);
                for (group.members.items) |user| {
                    try prologue.redirectRead(&walker, user, arg_inst, load.toRef());
                }
            }
        }

        if (prologue_load) |load| {
            try prologue.redirectUses(inst_count, arg_inst, load.toRef(), .param_rewrite);
        } else {
            try prologue.auditUses(inst_count, arg_inst);
        }
        return;
    }
};

/// Rewrite one parameter's readers and lay down the loads they share. The collection,
/// classification and emission pass one `ParamReaders` between them, so the seven temporary
/// lists have a single owner and are released at the end of the parameter.
fn rewriteParamReaders(
    self: *BodyPrologue,
    arg_inst: Air.Inst.Index,
    slot_pos: usize,
    entry_root: u32,
    inst_count: u32,
) FailureChannel.Error!void {
    var readers: ParamReaders = .{};
    defer readers.deinit(self.gpa);
    try readers.collect(self, arg_inst);
    // A parameter with no emitted reader keeps its frame slot but costs no material: the caller
    // still writes it, and no instruction in this body will load it.
    if (readers.readers.items.len == 0) return;
    try readers.classify(self, entry_root);
    return readers.emit(self, arg_inst, slot_pos, inst_count);
}

/// Point the body's uses at the material that replaces a function-level value: a frame load for a
/// parameter, a slot pointer for a local that left the stack, or the caller's result location for
/// the return pointer. Runs before any label or dispatch lands, because the operand walker
/// refuses unknown tags (`z_label` among them) and the replacement refs have to dominate every
/// reader.
pub fn rewriteStorage(self: *BodyPrologue) FailureChannel.Error!void {
    // The body as it stood before any of this material existed. A slot pointer the pass built, or
    // load carries no function-level value, so only the original instructions can hold a
    // reference that needs redirecting -- and reading the count once keeps each rewrite linear
    // in the body instead of in what the rewrites themselves append.
    const inst_count: u32 = @intCast(self.sema.air_instructions.len);
    const entry_root = self.emission_order.bodyEntry(0) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("prologue-body-entry"));
    for (self.params.user_param_insts.items, 0..) |arg_inst, slot_pos| {
        try self.rewriteParamReaders(arg_inst, slot_pos, entry_root, inst_count);
    }
    for (self.tables.alloc_insts.items) |alloc_inst| {
        // A local that stays on the stack keeps its own storage: there is no slot pointer to
        // send its uses at, and the body lays the `alloc` down itself.
        if (self.layout.alloc_stack.contains(alloc_inst)) continue;
        const slot_ptr = try self.writer.appendStructFieldPtr(
            Air.internedToRef((try TypeFacts.naturalPtrType(
                self.pt,
                AirView.dataOf(self.sema, alloc_inst).ty.childType(self.pt.zcu),
            )).toIntern()),
            self.frame_ptr_inst.toRef(),
            requirePresent(
                self.tables.alloc_frame.get(alloc_inst),
                "a promoted local without a frame slot: alloc_inst={d}",
                .{@intFromEnum(alloc_inst)},
            ),
        );
        try self.emitted_body.append(self.gpa, slot_ptr);
        try self.redirectUses(inst_count, alloc_inst, slot_ptr.toRef(), .alloc_rewrite);
    }
    // A return pointer names the caller's result location. A body whose result has no runtime
    // bits has no such location (`result_ptr` is null), but its `ret_ptr` still needs a defined
    // address: the composite-write path derives field pointers from it, and those instructions
    // stay in the body (the stores through them are the ones Sema already dropped). An `alloc`
    // of the pointer type is the upstream answer for "the address of a zero-bit value": it
    // lowers to a well-defined non-null integer, and nothing is ever written through it.
    if (self.result_ptr) |result_ptr| {
        for (self.tables.ret_ptr_insts.items) |ret_ptr_inst| {
            try self.redirectUses(inst_count, ret_ptr_inst, result_ptr.ref, .ret_ptr_rewrite);
        }
    } else {
        for (self.tables.ret_ptr_insts.items) |ret_ptr_inst| {
            const scratch = try self.writer.appendAlloc(AirView.dataOf(self.sema, ret_ptr_inst).ty);
            try self.emitted_body.append(self.gpa, scratch);
            try self.redirectUses(inst_count, ret_ptr_inst, scratch.toRef(), .ret_ptr_scratch);
        }
    }
    return;
}

/// The body a reader is emitted in. A lowered-try stand-in is not a body member, so its owner is
/// read from the order's stand-in table. Callers take readers from `UsersIndex` and drop the shapes
/// the emitter skips, so every remaining reader is one of these two; a miss means the body tree,
/// the emission order and the index disagree.
fn readerBodyId(self: *const BodyPrologue, user: Air.Inst.Index) u32 {
    if (self.emission_order.body_tree.body_of.get(user)) |body_id| return body_id;
    return self.emission_order.stand_in_body_of.get(user) orelse
        abortCompilation("a parameter reader is neither a body member nor a lowered-try stand-in: inst={d}", .{
            @intFromEnum(user),
        });
}

/// Which cleanup body owns a body, if any. A cleanup is an entry domain of its own: the cancel arm
/// enters it at most once per task, so a reader there is placed at the cleanup entry rather than by
/// the drive-cycle question. The owner chain of a body nested inside the cleanup reaches the same
/// cleanup body id. A broken chain is an internal invariant break, not a fourth answer.
const CleanupOwner = union(enum) { not_cleanup, body: u32 };

/// The cleanup body that owns `body_id`, if any. A cleanup body is its own owner; a nested body
/// reaches it through the owner chain, so a reader inside a loop inside a cleanup still answers
/// the same body. The owner relation is a tree: a cycle, a missing owner, or an owner outside
/// the body table means the body tree and the walk disagree, which is not a placement answer.
fn cleanupOwner(self: *const BodyPrologue, body_id: u32) CleanupOwner {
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

/// The body that contains `body_id`'s owner instruction, or null for the function body. The owner
/// relation is the body tree's, not a control-flow edge: a cleanup body's owner is the `z_call`
/// site, so its parent is the calling body even though the cancel arm, not the call's fall-through,
/// enters the cleanup. `anchorDominatesReader` guards that difference with the cleanup domain.
fn parentBody(self: *const BodyPrologue, body_id: u32) ?u32 {
    const body_tree = self.emission_order.body_tree;
    if (@as(usize, body_id) >= body_tree.bodies.items.len) {
        abortCompilation("body owner chain left the body table: body={d}", .{body_id});
    }
    const info = body_tree.bodies.items[body_id];
    const owner = info.owner orelse return null;
    return body_tree.body_of.get(owner) orelse
        abortCompilation("a body owner is not a body member: body={d} owner={d}", .{
            body_id, @intFromEnum(owner),
        });
}

/// Number of owner edges between `body_id` and the function body. The body tree is parent-first
/// and bounded by `BodyTree.max_body_nesting`, but the walk still counts its steps: a cycle is a
/// body-tree/emission-order disagreement, not an answer this predicate may spin on.
fn bodyDepth(self: *const BodyPrologue, body_id: u32) u32 {
    const limit = self.emission_order.body_tree.bodies.items.len;
    var depth: u32 = 0;
    var current = body_id;
    while (self.parentBody(current)) |parent| {
        depth += 1;
        if (depth > limit) {
            abortCompilation("body owner chain does not terminate: body={d}", .{body_id});
        }
        current = parent;
    }
    return depth;
}

/// Whether both bodies stand in the same cleanup domain. A cleanup body is entered by the cancel
/// arm, not by the call's fall-through, so an anchor outside it does not dominate a reader inside
/// it (or the reverse), even though the body tree makes the cleanup a child of the calling body.
fn sameCleanupDomain(self: *const BodyPrologue, a: u32, b: u32) bool {
    return switch (self.cleanupOwner(a)) {
        .not_cleanup => switch (self.cleanupOwner(b)) {
            .not_cleanup => true,
            .body => false,
        },
        .body => |cleanup| switch (self.cleanupOwner(b)) {
            .not_cleanup => false,
            .body => |other| other == cleanup,
        },
    };
}

/// Whether every path from the function entry to `reader` runs through `anchor`. The pair is
/// ordered by emission position already, so only the body tree can make the answer false.
///
/// The two bodies meet at their lowest common ancestor:
///   * the anchor is in the ancestor itself: it is a member laid before the child container that
///     leads to the reader (a later member would stand after the child body in the emission order),
///     so every path into that child passed it. The child may be conditional or repeat; a path that
///     skips the child skips the reader too.
///   * the anchor is in a descendant body: it must reach that body's continuation, and every body
///     between it and the ancestor must be a single-entry `block` or `inline` body. A branch to
///     such a body's container leaves at the parent's next member, so one before the anchor bypasses
///     it and one after does not; a return, a branch to an outer container, or a loop edge either
///     leaves the function or skips the reader, so it cannot reach the reader without the anchor.
///     A `loop` or conditional body is not single-entry: its continuation is reachable without
///     entering it.
///   * the two bodies are in different child subtrees: the anchor's chain up to its child of the
///     ancestor must be single-entry and reach that child's continuation; the reader's child
///     follows it in the ancestor's member order (an earlier one would put the reader before the
///     anchor), so every path to the reader passed the anchor.
fn anchorDominatesReader(self: *const BodyPrologue, anchor: Air.Inst.Index, reader: Air.Inst.Index) bool {
    const anchor_body = self.readerBodyId(anchor);
    const reader_body = self.readerBodyId(reader);
    const anchor_node = self.emission_order.pos_of.get(anchor) orelse
        abortCompilation("a read the users index reported has no node: inst={d}", .{@intFromEnum(anchor)});
    const reader_node = self.emission_order.pos_of.get(reader) orelse
        abortCompilation("a read the users index reported has no node: inst={d}", .{@intFromEnum(reader)});
    alwaysAssert(anchor_node < reader_node, "a later anchor cannot dominate an earlier reader: anchor={d} reader={d}", .{
        @intFromEnum(anchor), @intFromEnum(reader),
    });
    if (!self.sameCleanupDomain(anchor_body, reader_body)) return false;
    var a = anchor_body;
    var r = reader_body;
    var a_depth = self.bodyDepth(a);
    var r_depth = self.bodyDepth(r);
    // The first body below the common ancestor on the anchor's path; null when the anchor is the
    // ancestor itself.
    var child_a: ?u32 = null;
    while (a_depth > r_depth) {
        child_a = a;
        a = self.parentBody(a) orelse
            abortCompilation("body owner chain ended before the reader's: body={d}", .{anchor_body});
        a_depth -= 1;
    }
    while (r_depth > a_depth) {
        r = self.parentBody(r) orelse
            abortCompilation("body owner chain ended before the anchor's: body={d}", .{reader_body});
        r_depth -= 1;
    }
    var steps: usize = 0;
    while (a != r) {
        child_a = a;
        a = self.parentBody(a) orelse
            abortCompilation("body owner chain ended before a common ancestor: body={d}", .{anchor_body});
        r = self.parentBody(r) orelse
            abortCompilation("body owner chain ended before a common ancestor: body={d}", .{reader_body});
        steps += 1;
        if (steps > self.emission_order.body_tree.bodies.items.len) {
            abortCompilation("body owner chains do not meet: anchor={d} reader={d}", .{
                anchor_body, reader_body,
            });
        }
    }
    if (child_a == null) return true;
    var current = anchor_body;
    while (current != a) {
        const info = self.emission_order.body_tree.bodies.items[current];
        if (info.body_kind != .block_body and info.body_kind != .inline_body) return false;
        const owner = info.owner orelse
            abortCompilation("a single-entry body has no owner: body={d}", .{current});
        if (self.emission_order.branches_of.get(owner)) |branches| {
            for (branches.items) |branch| {
                const node = self.emission_order.pos_of.get(branch) orelse
                    abortCompilation("a branch to a single-entry container has no node: inst={d}", .{@intFromEnum(branch)});
                if (node < anchor_node) return false;
            }
        }
        current = self.parentBody(current) orelse
            abortCompilation("body owner chain ended before the common ancestor: body={d}", .{current});
    }
    return true;
}

/// The first member of a tabled body. A load placed at a cleanup entry rides in front of this
/// member, so `emitBody` lays it down before anything the cleanup itself emits, a container's own
/// labels included. Callers ask only about a cleanup body that already has a reader, so an empty
/// body or an entry the recording never saw is a failed body read, reported by the caller.
fn firstBodyMember(self: *const BodyPrologue, body_id: u32) ?Air.Inst.Index {
    const node = self.emission_order.bodyEntry(body_id) orelse return null;
    if (node == EmissionOrder.no_node or node >= self.emission_order.order.items.len) return null;
    return self.emission_order.order.items[node];
}

/// Whether one drive can execute this ordinary reader more than once. A cleanup reader never
/// reaches this question: its body is entered at most once per task, and `rewriteStorage`
/// places its load at the cleanup entry. The graph answers the loop question on emission edges:
/// a `@yield` cuts the back edge, a `zcall` does not. The reader came from `UsersIndex`, so its
/// node exists; a miss is an internal invariant break.
fn readerRepeatsWithinDrive(self: *BodyPrologue, user: Air.Inst.Index) bool {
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
fn cycleContainer(self: *const BodyPrologue, user: Air.Inst.Index) Air.Inst.Index {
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
        switch (AirView.tagOf(self.sema, owner)) {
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
    if (AirView.tagOf(self.sema, user) == .loop_switch_br) return user;
    abortCompilation("a reader that repeats within a drive has no enclosing loop container: inst={d}", .{
        @intFromEnum(user),
    });
}

/// Which redirect the prologue is performing. The value names the rewrite in the debug log and
/// keeps the four call sites from spelling their own label.
const RewriteContext = enum {
    param_rewrite,
    alloc_rewrite,
    ret_ptr_rewrite,
    ret_ptr_scratch,

    fn token(self: RewriteContext) []const u8 {
        return switch (self) {
            .param_rewrite => "param-rewrite",
            .alloc_rewrite => "alloc-rewrite",
            .ret_ptr_rewrite => "ret-ptr-rewrite",
            .ret_ptr_scratch => "ret-ptr-scratch",
        };
    }
};

/// Swap every use of `old` for `new` among the body's first `inst_count` instructions, then the
/// call argument tables (a copy the emitter reads later, so it needs the same redirect). A
/// reference still in place afterwards is one the walk did not see, and the body cannot be laid
/// down with it left behind. `context` names the rewrite in the debug log.
fn redirectUses(self: *BodyPrologue, inst_count: u32, old: Air.Inst.Index, new: Air.Inst.Ref, context: RewriteContext) FailureChannel.Error!void {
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
    var walker: RefRewriter = .{ .sema = self.sema };
    for (0..inst_count) |j| {
        const user: Air.Inst.Index = @enumFromInt(j);
        if (user == old) continue;
        const outcome = try walker.visitOwnPayload(user, .{
            .replace = .{ .old = old, .new = new },
        });
        if (!outcome.ok) {
            log.debug("rewrite-unmodeled: context={s} use_inst={d}", .{ context.token(), @intFromEnum(user) });
            return self.failures.refuse(FailureChannel.instructionFailure("operand-walk", AirView.tagOf(self.sema, user)));
        }
        if (Operands.findRefPayloadOffset(self.sema, user, old)) |word| {
            Operands.reportMissedRef(self.sema, user, old, word);
            return self.failures.refuse(FailureChannel.emittedBodyFailure(.missed_ref, "use_tag={s} use_inst={d}", .{
                @tagName(AirView.tagOf(self.sema, user)), @intFromEnum(user),
            }));
        }
    }
    return;
}

/// Check the body's first `inst_count` instructions for a reference `old` that every placement
/// should have redirected. This is the check-only half of `redirectUses`: a parameter whose readers
/// all sit in cleanup bodies or loop preheaders has no dominating prologue load to sweep a leftover
/// into, so `ParamReaders.emit` calls this instead of leaving the audit out. Records the emitter
/// drops and stores the callee already filled carry refs on purpose, so the same membership and
/// `isEmittedRead` gates as collection decide which instructions owe a redirect.
fn auditUses(self: *BodyPrologue, inst_count: u32, old: Air.Inst.Index) FailureChannel.Error!void {
    var reader: RefReader = .{ .sema = self.sema };
    for (0..inst_count) |j| {
        const user: Air.Inst.Index = @enumFromInt(j);
        if (user == old) continue;
        // The users index only carries instructions the emission order recorded; an instruction
        // outside every walked body is never emitted and owes no redirect here.
        if (!self.emission_order.pos_of.contains(user) or !self.isEmittedRead(old, user)) continue;
        const outcome = try Operands.walk(&reader, user, .{ .find = old });
        if (!outcome.ok) {
            return self.failures.refuse(FailureChannel.instructionFailure("operand-walk", AirView.tagOf(self.sema, user)));
        }
        if (outcome.found) {
            return self.failures.refuse(FailureChannel.emittedBodyFailure(.missed_ref, "use_tag={s} use_inst={d} target_inst={d}", .{
                @tagName(AirView.tagOf(self.sema, user)), @intFromEnum(user), @intFromEnum(old),
            }));
        }
    }
    return;
}

/// Append a load of `slot_ptr` for `user`, register it against that reader, and point the read at
/// it. The caller owns the guards (which readers need a load at all); this is the part every
/// read shape does the same way.
fn loadRedirect(
    self: *BodyPrologue,
    walker: *RefRewriter,
    user: Air.Inst.Index,
    def: Air.Inst.Index,
    def_ty: Type,
    slot_ptr: Air.Inst.Index,
) FailureChannel.Error!void {
    const load = try self.writer.appendLoad(
        Air.internedToRef(def_ty.toIntern()),
        slot_ptr.toRef(),
    );
    try self.loads_before.add(self.gpa, user, load);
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
fn redirectRead(
    self: *BodyPrologue,
    walker: *RefRewriter,
    user: Air.Inst.Index,
    def: Air.Inst.Index,
    replacement: Air.Inst.Ref,
) FailureChannel.Error!void {
    const outcome = try Operands.walk(walker, user, .{ .replace = .{ .old = def, .new = replacement } });
    if (!outcome.ok) return self.failures.refuse(FailureChannel.instructionFailure("operand-walk", AirView.tagOf(self.sema, user)));
    alwaysAssert(outcome.found, "reader holds no reference to the value being redirected", .{});
    if (self.tables.call_site_of.getPtr(user)) |site| site.relinkArg(def, replacement);
    return;
}

/// Where a grouped load is anchored, and why. The token is the `spill-load`, `payload-load` and
/// `call-result-load` event's `anchor_kind`, so these names are a closed vocabulary a transcript
/// reader may switch on.
///
/// `def_reader` and `continuation` are the unshared form of the sources this walk groups: the load
/// sits at the one reader that consumes it. A register value's slot is filled where the value is
/// defined and read where each reader runs, so an unshared load names that reader; the storage of a
/// resume value or a framed call result is filled at the continuation the reader follows, so its
/// unshared load names that read. `body_first` is an anchor at the earliest reader of a body that
/// dominates the rest of its group (the group may include readers in a child or parent body), and
/// `container` is the preheader of a cycle container; both are what the grouping produces, for
/// every source whose readers this pass places -- a direct source included, because its storage is
/// written behind the resume and the same late anchor serves it.
const ReadAnchorKind = enum {
    def_reader,
    continuation,
    body_first,
    container,

    fn token(self: ReadAnchorKind) []const u8 {
        return switch (self) {
            .def_reader => "def_reader",
            .continuation => "continuation",
            .body_first => "body_first",
            .container => "container",
        };
    }
};

/// One load and the readers it serves. `anchor` is the instruction the load is registered on --
/// the group's earliest reader, the cycle container whose preheader carries it, or the one reader
/// of an unshared load -- and every member is redirected to that load.
const ReadGroup = struct {
    anchor: Air.Inst.Index,
    kind: ReadAnchorKind,
    members: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
};

/// One definition's readers split into the groups their loads serve. The groups are built from the
/// readers' emission positions, so a later group's anchor is a later point in the emission order.
const ReadGroups = struct {
    groups: std.ArrayListUnmanaged(ReadGroup) = .empty,

    fn deinit(self: *ReadGroups, gpa: std.mem.Allocator) void {
        for (self.groups.items) |*group| group.members.deinit(gpa);
        self.groups.deinit(gpa);
    }

    fn totalMembers(self: *const ReadGroups) u32 {
        var total: u32 = 0;
        for (self.groups.items) |group| total += @intCast(group.members.items.len);
        return total;
    }

    /// The group whose anchor the emitter reaches first, which is what the `spill-load` event
    /// names. Comparing anchors rather than taking the first group keeps the answer independent of
    /// the order the groups were created in (a preheader group is created after the body group it
    /// shares the definition with).
    fn firstGroup(self: *const ReadGroups, pos_of: *const InstTable) ?usize {
        const no_node = EmissionOrder.no_node;
        var best: ?usize = null;
        var best_node: u32 = no_node;
        for (self.groups.items, 0..) |group, index| {
            const node = pos_of.get(group.anchor) orelse
                abortCompilation("a grouped load anchor is not in the emission order: inst={d}", .{
                    @intFromEnum(group.anchor),
                });
            if (best_node != no_node and best_node <= node) continue;
            best = index;
            best_node = node;
        }
        return best;
    }
};

/// Split one definition's crossing readers into the groups their loads serve: one group per anchor
/// that dominates its readers without a suspension between them, plus one group per reader no
/// earlier anchor covers.
///
/// Readers are sorted by emission position. A body's members execute in order, so its earliest
/// reader runs before every later one; a single-entry `block`/`inline` body's reader also carries
/// into the parent unless a branch to the block stands before it; and an anchor in an ancestor
/// body stands before the branch into every child body on the reader's path. A reader the emission
/// flow can reach from that anchor only through a suspension starts a new group: a drive that
/// resumes at a continuation enters after the earlier anchor, so the group's load would not have
/// run on that reader's path. The details are `anchorDominatesReader` and `groupByBody`.
///
/// A group whose readers all repeat inside one drive is then moved to the preheader of the cycle
/// container they share, which is the only step that changes how often the load runs.
///
/// `def_node` is the definition's emission position, which is where its slot store runs; the
/// preheader guard compares it with the container's position.
///
/// The body grouping is the part a frame parameter's readers share (`ParamReaders.emit`): its slot
/// is written before the first drive and never in the body, so only the drive-resume question above
/// applies to it, and the preheader step is already covered by `ParamReaders.classify`.
///
/// Every source whose load this pass places takes this engine: the spilled register value, the
/// framed and direct resume value, both call-result gears, and the parameter's body half. The
/// `def_node` they pass is the point whose storage write has to precede a preheader -- a spilled
/// value's store, a resume value's save, or the `@yield`/`zcall` whose storage the driver or the
/// callee fills behind it.
fn groupReaders(
    self: *BodyPrologue,
    def_node: u32,
    readers: []Air.Inst.Index,
    unshared: ReadAnchorKind,
    entry_root: u32,
) FailureChannel.Error!ReadGroups {
    var groups = try self.groupByBody(readers, unshared, null);
    errdefer groups.deinit(self.gpa);
    for (groups.groups.items) |*group| {
        if (try self.preheaderFor(group, def_node, entry_root)) |container| {
            group.anchor = container;
            group.kind = .container;
        }
    }
    return groups;
}

/// The body-grouping half of `groupReaders`: one group per anchor that covers its readers without
/// a suspension between the anchor and the reader, plus a new group for a reader no earlier anchor
/// covers. A group of several members reports `body_first`; the caller decides whether a later step
/// moves it.
///
/// Readers are sorted by emission position. A reader joins an earlier group when the group's anchor
/// dominates it (`anchorDominatesReader`) and the graph reports no suspension between the two: a
/// body's members run in order, a `block` body's anchor carries past every `break` that follows it
/// into the parent, and an anchor in an ancestor body already stands before every child container
/// on the reader's path. The latest covering group is chosen, so the load stays as close to the
/// reader as the proof allows; an earlier group keeps the members it already has, so choosing a
/// later one never drops a load that some reader still needs.
///
/// `delivered_by` names the suspend point whose value these readers read back, for a load that
/// lives at the anchor rather than at the definition: the delivery's own suspension does not
/// separate the anchor from a later reader, because the anchor runs after that continuation (a
/// loop that re-executes the delivery re-executes the anchor too). Null for readers that are not
/// deliveries, such as a parameter's.
fn groupByBody(
    self: *BodyPrologue,
    readers: []Air.Inst.Index,
    unshared: ReadAnchorKind,
    delivered_by: ?Air.Inst.Index,
) FailureChannel.Error!ReadGroups {
    const pos_of = &self.emission_order.pos_of;
    // Sorting by emission position is what makes "the earlier reader is the anchor" true; the users
    // index reports readers in instruction order, which is not emission order once a container's
    // bodies are laid between its members.
    std.mem.sort(Air.Inst.Index, readers, pos_of, struct {
        fn lessThan(table: *const InstTable, a: Air.Inst.Index, b: Air.Inst.Index) bool {
            const a_node = table.get(a) orelse
                abortCompilation("a read the users index reported has no node: inst={d}", .{@intFromEnum(a)});
            const b_node = table.get(b) orelse
                abortCompilation("a read the users index reported has no node: inst={d}", .{@intFromEnum(b)});
            return a_node < b_node;
        }
    }.lessThan);
    var groups: ReadGroups = .{};
    errdefer groups.deinit(self.gpa);
    for (readers) |reader| {
        // The groups are in anchor order, so the last covering group is the one whose load sits
        // closest to this reader. Earlier groups stay as they are: a reader joining a later one
        // does not remove the load their own members read.
        var holder: ?usize = null;
        for (groups.groups.items, 0..) |group, index| {
            if (!self.anchorDominatesReader(group.anchor, reader)) continue;
            const reaches = if (delivered_by) |delivery|
                self.graph.anchorReachesInSegmentDelivered(pos_of, group.anchor, reader, delivery)
            else
                self.graph.anchorReachesInSegment(pos_of, group.anchor, reader);
            if (reaches) holder = index;
        }
        if (holder) |index| {
            try groups.groups.items[index].members.append(self.gpa, reader);
            continue;
        }
        try groups.groups.append(self.gpa, .{ .anchor = reader, .kind = unshared });
        try groups.groups.items[groups.groups.items.len - 1].members.append(self.gpa, reader);
    }
    for (groups.groups.items) |*group| {
        if (group.members.items.len > 1) group.kind = .body_first;
    }
    return groups;
}

/// The cycle container whose preheader can carry one group's load, or null when the group cannot
/// prove it. Every member has to repeat inside one drive and share one container, the container's
/// preheader has to be behind the definition's store, and every drive root that reaches the
/// container has to stand at or before it; no suspend point may stand between the container and any
/// member it serves: a resumed drive enters at a continuation, and a load that did not run there
/// would leave its readers naming it anyway.
///
/// The frequency argument is positional, not measured: the anchor is the container and the members
/// are inside its body, so the load runs at most once per entry instead of once per reader per
/// iteration, and the store that fills the slot runs at least as often.
fn preheaderFor(self: *BodyPrologue, group: *const ReadGroup, def_node: u32, entry_root: u32) FailureChannel.Error!?Air.Inst.Index {
    const pos_of = &self.emission_order.pos_of;
    var container: ?Air.Inst.Index = null;
    for (group.members.items) |member| {
        // A cleanup body is entered by the cancel arm, which is not a drive; the shared graph
        // deliberately has no edge into it, and `cycleContainer` refuses the query. Readers there
        // keep their own loads, which is the conservative side of a question the graph cannot
        // answer.
        switch (self.cleanupOwner(self.readerBodyId(member))) {
            .not_cleanup => {},
            .body => return null,
        }
        const node = pos_of.get(member) orelse
            abortCompilation("a read the users index reported has no node: inst={d}", .{@intFromEnum(member)});
        if (!self.graph.hasCycleWithinDrive(node)) return null;
        const found = self.cycleContainer(member);
        if (container) |known| {
            if (known != found) return null;
        } else {
            container = found;
        }
    }
    const found = container orelse return null;
    const container_node = pos_of.get(found) orelse
        abortCompilation("a cycle container is not in the emission order: inst={d}", .{@intFromEnum(found)});
    // The load runs in front of the container instruction, so the store that fills the slot has to
    // be behind that point. A definition inside the container body is laid after the container
    // (AIR indices follow emission order for the pair), which is why the comparison rejects it.
    if (def_node >= container_node) return null;
    // The load runs on every path from a drive entry to the container if every such entry stands at
    // or before the container. A root strictly inside the container means a drive can resume past
    // the container instruction; a root at the container is admissible because the continuation
    // label is laid down by the suspend point's emitter, ahead of the load registered on the
    // container. Several roots are fine as long as each one measures up: a `zcall` continuation is
    // also reachable from the entry that dispatched the call, and refusing that pair would drop the
    // preheader for every loop behind a call.
    if (!self.graph.driveRootsAtOrBefore(entry_root, container_node)) return null;
    for (group.members.items) |member| {
        // A loop-switch head is its own container, and it can be one of its own readers: `switch (n)`
        // reads `n` at the initial store, in front of the head label, which a dispatch does not
        // repeat (it jumps to the label). The read-to-read query would then be a self-query with
        // nothing to prove, so the head member skips it. The root proof above is still asked of it,
        // and refusing there is harmless rather than wrong: the group keeps its anchor, which for a
        // head member is the head itself -- the same instruction a preheader load would be
        // registered on. A parameter's head reader is the case that needs more than that, because
        // its fallback is the prologue, a different instruction (see `ParamReaders.classify`).
        if (member == found) continue;
        if (!self.graph.anchorReachesInSegment(pos_of, found, member)) return null;
    }
    return found;
}

/// What one definition's load grouping came to: the group the emitter reaches first, and the totals
/// its counter line reports. The caller prints the line, because its format literal is where the
/// event's name lives -- the log-schema gate reads that literal off the `log` call, and a helper that
/// formatted it would leave the event invisible to the gate.
const LoadSummary = struct {
    anchor: Air.Inst.Index,
    kind: ReadAnchorKind,
    uses: u32,
    loads: u32,
};

/// Lay down one load per group and point every member at it.
///
/// Every grouped source hands in the same shape (`groupReaders`, or `groupByBody` for the
/// loop-switch slot, whose storage a re-entry rewrites), so the emission is one loop and only the
/// callers' report lines differ. A caller that has to name the reader it failed on passes
/// `on_refuse`; `emitSpills` is the only one that does, because `spill-rewrite` reports the use the
/// operand walk could not decode and the walk is per reader. The hook returns the error it was
/// handed, so the caller's rewrite failure keeps travelling unchanged.
fn installGroupedLoads(
    self: *BodyPrologue,
    def: Air.Inst.Index,
    def_ty: Type,
    slot_ptr: Air.Inst.Index,
    groups: *const ReadGroups,
    on_refuse: ?*const fn (reader: Air.Inst.Index, err: FailureChannel.Error) FailureChannel.Error,
) FailureChannel.Error!LoadSummary {
    var walker: RefRewriter = .{ .sema = self.sema };
    const load_ty_ref = Air.internedToRef(def_ty.toIntern());
    for (groups.groups.items) |group| {
        const load = try self.writer.appendLoad(load_ty_ref, slot_ptr.toRef());
        try self.loads_before.add(self.gpa, group.anchor, load);
        for (group.members.items) |user| {
            self.redirectRead(&walker, user, def, load.toRef()) catch |err| {
                return if (on_refuse) |hook| hook(user, err) else err;
            };
        }
    }
    const first = groups.firstGroup(&self.emission_order.pos_of) orelse abortCompilation(
        "a grouped load has no anchor: inst={d}",
        .{@intFromEnum(def)},
    );
    const first_group = groups.groups.items[first];
    return .{
        .anchor = first_group.anchor,
        .kind = first_group.kind,
        .uses = groups.totalMembers(),
        .loads = @intCast(groups.groups.items.len),
    };
}

/// Lay down a spilled definition's slot pointer in the prologue and record the store that fills
/// it; the emitter replays that store where the definition is laid down. The readers a suspension
/// separates from the definition then name the loads that read the slot back, and those loads are
/// grouped by where their readers run (see `groupReaders`): one load per covering anchor, one per
/// cycle container whose preheader proves it runs before every reader, and one per reader for the
/// rest.
///
/// The `spill-load` event is the only measurement of how many loads one definition costs: the
/// placement counts say which values took a frame slot, not how often the slot is read back. One
/// line per definition that lays at least one load (an absent line is zero, like the placement
/// family), naming the first load's anchor and the number of loads against the number of readers
/// they serve. The two numbers are the acceptance surface for load sharing: with one load per
/// reader they are equal, and the gap is exactly the sharing that happened.
///
/// An operand walk that cannot model a reader returns `error.ZLoweringFail` through the failure
/// sink; an allocation failure keeps travelling unchanged.
pub fn emitSpills(self: *BodyPrologue) FailureChannel.Error!void {
    const entry_root = self.emission_order.bodyEntry(0) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("prologue-body-entry"));
    // The users index was built before this material existed, so the walk below visits the
    // instructions that existed then; the material itself carries no cross-suspend operand.
    for (self.spill.defs.items) |def| {
        // Both tables hold an entry for every definition: `SpillAnalysis.analyze` admits a type only
        // after proving it has runtime bits, and `SlotLayout.init` reserves a slot for each. A miss
        // is those two steps disagreeing, so it names the definition rather than loading through null.
        const def_ty: Type = requirePresent(self.spill.ty_of.get(def), "a spilled definition without a type: inst={d}", .{@intFromEnum(def)});
        const slot: u32 = requirePresent(self.spill.slot_of.get(def), "a spilled definition without a slot: inst={d}", .{@intFromEnum(def)});
        const def_node = self.emission_order.pos_of.get(def) orelse
            abortCompilation("a spilled definition is not in the emission order: inst={d}", .{@intFromEnum(def)});
        const slot_ptr = try self.writer.appendStructFieldPtr(
            Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, def_ty)).toIntern()),
            self.frame_ptr_inst.toRef(),
            slot,
        );
        try self.emitted_body.append(self.gpa, slot_ptr);
        const store = try self.writer.appendStore(slot_ptr.toRef(), def.toRef());
        AirWriter.logAllocStore(self.sema, def.toRef(), .spill_def);
        try self.store_by_def.set(self.gpa, def, store);
        var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer readers.deinit(self.gpa);
        var user_cursor = self.emission_order.users.cursor(def);
        while (user_cursor.next()) |user| {
            if (user == def) continue;
            // The spill set was derived from this same predicate, so a read it does not report is
            // left alone and a read it reports is redirected: the two passes have to agree, or a
            // read would use the original value across the suspension the slot exists to survive.
            // The index holds laid-down users only, so a read without a node is the index and the
            // node table disagreeing, not a read to skip.
            alwaysAssert(self.emission_order.pos_of.contains(user), "a read the users index reported has no node", .{});
            // A record the emitter lays no instruction down for takes no load, and `SpillAnalysis.analyze`
            // derived the set without it; `placeReads` skips the same set.
            if (TagSets.emitsNothing(AirView.tagOf(self.sema, user))) continue;
            if (!SuspensionGraph.liveAcrossSuspend(self.graph, &self.emission_order.pos_of, .register_value, def, user)) continue;
            try readers.append(self.gpa, user);
        }
        if (readers.items.len == 0) continue;
        var groups = try self.groupReaders(def_node, readers.items, .def_reader, entry_root);
        defer groups.deinit(self.gpa);
        const summary = try self.installGroupedLoads(def, def_ty, slot_ptr, &groups, &refuseSpillRewrite);
        log.debug("spill-load: def={d} anchor={d} anchor_kind={s} uses={d} loads={d}", .{
            @intFromEnum(def),
            @intFromEnum(summary.anchor),
            summary.kind.token(),
            summary.uses,
            summary.loads,
        });
    }
}

/// Report the reader a spilled definition's rewrite could not decode, then hand the failure back.
/// `spill-rewrite` is the only event that can name the use: the operand walk fails per instruction,
/// and `installGroupedLoads` is where that instruction is in hand.
fn refuseSpillRewrite(reader: Air.Inst.Index, err: FailureChannel.Error) FailureChannel.Error {
    if (err == error.ZLoweringFail) log.debug("spill-rewrite: use_inst={d}", .{@intFromEnum(reader)});
    return err;
}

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
const ReadSource = union(enum) {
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
/// A spilled definition is not a third path. A definition reaches `SpillRecord.defs` only through the
/// `needs_slot` gate, and a zero-width definition has no readers at all (see `SpillAnalysis.analyze`), so it
/// never gets a slot and never reaches `emitSpills`. A call result with runtime bits and a resume
/// value with runtime bits are absent for a different reason: their placement hands `placeReads` a
/// slot, so they never ask this question.
const ZeroWidthOrigin = enum {
    container,
    z_inst,
};

/// Point every reader of `def` at a load through the storage named by `source.slot`, or, when the
/// value has no runtime bits, at the type's one possible value named by `source.single`. A load
/// takes the read's own place, so it shares the arm with its consumer and no join can route around
/// it; only an instruction the walk lays down can dangle, and a `br` into a container is that
/// container's delivery, not a read of its result. The unmodeled tag goes into the recorded failure
/// so the user-visible wording can name the construct instead of the stage.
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
fn placeReads(
    self: *BodyPrologue,
    def: Air.Inst.Index,
    def_ty: Type,
    source: ReadSource,
) FailureChannel.Error!void {
    const single: ?Air.Inst.Ref = switch (source) {
        .slot => null,
        .single => |origin| (try TypeFacts.singleValueRef(self.sema, def_ty)) orelse {
            // No runtime bits and no single value: a comptime-only type (`type`,
            // `comptime_int`), which Sema keeps out of runtime values (see `singleValueRef`).
            // Refusing here keeps the pass from parking a value its readers could not name.
            // Pick the literal here: the enum value is runtime, but both tokens are static and the
            // origin helper takes a comptime token so its log record and Failure cannot drift.
            return switch (origin) {
                .container => self.failures.refuse(FailureChannel.decodeAirFailure("container-reads")),
                .z_inst => self.failures.refuse(FailureChannel.decodeAirFailure("zero-width-reads")),
            };
        },
    };
    var walker: RefRewriter = .{ .sema = self.sema };
    var user_cursor = self.emission_order.users.cursor(def);
    while (user_cursor.next()) |user| {
        if (user == def) continue;
        if (!self.isEmittedRead(def, user)) continue;
        if (single) |value| {
            try self.redirectRead(&walker, user, def, value);
        } else {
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
        }
    }
}

/// Whether `user` reads `def` in the emitted body: the filter every read placement shares, so a
/// load is never hung on an instruction that reads nothing. A record the emitter lays no
/// instruction down for is not a reader (the flattening drops it, and a load in front of it would
/// have nothing to consume it); a store the callee's write already filled reads nothing (see
/// `PlanTables.store_filled`), so its operand keeps naming the z instruction and the emitter lays
/// no store down; a `br` whose target *is* the definition is that container's delivery, not a read
/// of its result.
///
/// A parameter's collection and `auditUses` ask the same question without a definition in hand:
/// their subject is the `.arg`, which no `br` can deliver, so they pass it and the delivery clause
/// never fires. One predicate serves both so a new "not a reader" shape cannot be added to one
/// placement path and forgotten in the other.
fn isEmittedRead(self: *const BodyPrologue, def: Air.Inst.Index, user: Air.Inst.Index) bool {
    const use_tag = AirView.tagOf(self.sema, user);
    if (TagSets.emitsNothing(use_tag)) return false;
    if (self.tables.store_filled.contains(user)) return false;
    if (use_tag == .br and AirView.dataOf(self.sema, user).br.block_inst == def) return false;
    return true;
}

/// A value-carrying container delivers its result into its own frame slot, or into the alloca
/// that stands in for one when the read stays in the same segment. The slot pointer is issued in
/// the prologue, so the read stays valid across a suspend as well. A container whose value has
/// no runtime bits has no slot (`SlotLayout` skipped it) and no store (`carriesValue` refuses
/// it): its readers name the type's one value instead.
pub fn placeContainerReads(self: *BodyPrologue) FailureChannel.Error!void {
    for (self.tables.value_containers.items) |block_inst| {
        const container_ty = AirView.dataOf(self.sema, block_inst).ty_pl.ty.toType();
        if (!container_ty.hasRuntimeBits(self.pt.zcu)) {
            try self.placeReads(block_inst, container_ty, .{ .single = .container });
            continue;
        }
        const slot_ptr = if (self.layout.value_container_stack.get(block_inst)) |alloc_inst| alloc_inst else blk: {
            const field_ptr = try self.writer.appendStructFieldPtr(
                Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, container_ty)).toIntern()),
                self.frame_ptr_inst.toRef(),
                requirePresent(
                    self.tables.value_container_frame.get(block_inst),
                    "a framed value container without a slot: inst={d}",
                    .{@intFromEnum(block_inst)},
                ),
            );
            try self.emitted_body.append(self.gpa, field_ptr);
            break :blk field_ptr;
        };
        try self.placeReads(block_inst, container_ty, .{ .slot = slot_ptr });
    }
    return;
}

/// A call result lands in the caller-side slot the frame reserved for it, in the alloca that
/// serves the reads in this segment, or in the loop switch's slot a dispatch re-enters.
///
/// The callee writes that storage at its `ret`, through the result pointer the call hands it, so the
/// write is behind the call site's continuation however the reads are placed; a load may therefore
/// stand anywhere the reads are reachable from. The three gears differ in where the storage lives,
/// not in how the loads are placed: `.stack` and `.frame` group their readers across the segment
/// with `groupReaders`, while `.direct` groups only within a body because a re-entry rewrites the
/// loop switch's slot. The `call-result-load` line reports the shape a definition took, one line per
/// definition that lays at least one load: `loads` equal to `uses` is the reader-per-load fallback,
/// and the gap between them is the sharing the placement proved.
pub fn placeCallResultReads(self: *BodyPrologue) FailureChannel.Error!void {
    // A body with no request has no load to place and no use for the entry root, so it is not
    // refused for a missing one; the lookup still happens once per body, not once per definition.
    if (self.tables.call_result_frame_requests.items.len == 0) return;
    const entry_root = self.emission_order.bodyEntry(0) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("prologue-body-entry"));
    for (self.tables.call_result_frame_requests.items) |z_inst| {
        const site: CallSite = requirePresent(
            self.tables.call_site_of.get(z_inst),
            "a call-result request without a call-site record: inst={d}",
            .{@intFromEnum(z_inst)},
        );
        const callee_result_ty = site.callee_result_ty;
        const slot_ptr: Air.Inst.Index = blk: {
            if (self.layout.call_result_stack.get(z_inst)) |alloc_inst| break :blk alloc_inst;
            // The switch's slot is issued with the entry zone, before the frame access, so the
            // read needs no pointer of its own: the alloca already says where the value is.
            if (self.tables.dispatch_delivery.get(z_inst)) |dispatch_inst| {
                const switch_inst = AirView.dataOf(self.sema, dispatch_inst).br.block_inst;
                break :blk self.layout.loop_switch_stack.get(switch_inst) orelse
                    abortCompilation("dispatch delivery without a loop-switch slot", .{});
            }
            const field_ptr = try self.writer.appendStructFieldPtr(
                Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, callee_result_ty)).toIntern()),
                self.frame_ptr_inst.toRef(),
                requirePresent(
                    self.tables.call_result_frame.get(z_inst),
                    "a framed call result without a slot: inst={d}",
                    .{@intFromEnum(z_inst)},
                ),
            );
            try self.emitted_body.append(self.gpa, field_ptr);
            break :blk field_ptr;
        };
        var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer readers.deinit(self.gpa);
        var user_cursor = self.emission_order.users.cursor(z_inst);
        while (user_cursor.next()) |user| {
            if (user == z_inst) continue;
            if (!self.isEmittedRead(z_inst, user)) continue;
            try readers.append(self.gpa, user);
        }
        if (readers.items.len == 0) continue;
        var groups: ReadGroups = .{};
        defer groups.deinit(self.gpa);
        // The two grouping gears need the call site's position and the entry the drive resumes from:
        // the preheader guard compares the position against the container and bounds the roots.
        const def_node = self.emission_order.pos_of.get(z_inst) orelse
            abortCompilation("a grouped call result is not in the emission order: inst={d}", .{@intFromEnum(z_inst)});
        if (self.layout.call_result_stack.contains(z_inst)) {
            // Every read is in the segment the callee wrote the result in (`SlotLayout.callResult`
            // settles the alloca only then), so the storage holds this call's value anywhere behind
            // the continuation and the slot's grouping applies unchanged: one load at the earliest
            // covering anchor (a reader in the same body, a block body's reader that reaches its
            // parent, or an ancestor-body reader), or at a cycle container's preheader when the body
            // repeats inside one drive. Readers no shared anchor dominates (the two arms of an `if`
            // with no parent reader) keep one load each.
            groups = try self.groupReaders(def_node, readers.items, .def_reader, entry_root);
        } else if (self.tables.dispatch_delivery.contains(z_inst)) {
            // The loop switch's slot holds the operand the head dispatches on, and a re-entry writes
            // it again (`switch_dispatch`, and the head's own store). A re-entry is a back edge, not
            // a suspend point, so it cannot be hoisted across: a load at the body's first reader is
            // safe because the body's members run in order and a dispatch that leaves it re-enters
            // at the head, which re-executes that reader (and its load) before this later reader.
            // Readers in another body are ordered by the body proof `groupByBody` asks, not by the
            // case-body execution: a block body's reader carries into its parent when no branch to
            // the block precedes it, and an ancestor-body reader covers a child. Readers the proof
            // cannot cover keep their own loads.
            groups = try self.groupByBody(readers.items, .def_reader, z_inst);
        } else {
            groups = try self.groupReaders(def_node, readers.items, .continuation, entry_root);
        }
        const summary = try self.installGroupedLoads(z_inst, callee_result_ty, slot_ptr, &groups, null);
        log.debug("call-result-load: def={d} anchor={d} anchor_kind={s} uses={d} loads={d}", .{
            @intFromEnum(z_inst),
            @intFromEnum(summary.anchor),
            summary.kind.token(),
            summary.uses,
            summary.loads,
        });
    }
    return;
}

/// A resume value is delivered out of band: the driver writes the argument into the task's
/// `.resuming` payload, so a read that happens before the next suspension reads it in place
/// there, with no slot and no consumer to write for. Only a read that crosses a further
/// suspension needs the frame slot the resume value save fills, and its field pointer is laid
/// down once per yield.
///
/// A framed resume value's reads are grouped exactly like a spilled register value's, and the
/// `spill-load` event reports them the same way: the definition it names is the `@yield`
/// instruction, and the slot's only write is the save laid down at that yield's continuation, so
/// every anchor the grouping accepts is behind the write. A directly placed value takes the same
/// grouping, with the `@yield` as the definition whose storage the driver fills before it dispatches:
/// every read is in the segment the driver wrote it for (`zInstResultStaysInSegment` answers `.none`
/// only then), so one load at the body's earliest reader, or at a cycle container's preheader when
/// the readers repeat inside one drive, reads this dispatch's value. `payload-load` reports that
/// half, one line per definition, because no slot is involved and `spill-load` is the frame's
/// measurement.
pub fn placeYieldReads(self: *BodyPrologue, task_arg: Air.Inst.Index) FailureChannel.Error!void {
    const direct_state_ptr = try self.payloadStatePointer(task_arg);
    const entry_root = self.emission_order.bodyEntry(0) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("prologue-body-entry"));
    for (self.tables.yield_frame_requests.items) |inst| {
        const yield_ty = AirView.dataOf(self.sema, inst).ty_op.ty.toType();
        const yield_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, yield_ty)).toIntern());
        const storage_ptr: Air.Inst.Index = if (self.layout.yield_direct.contains(inst)) payload_slot: {
            // The access pointer was issued only when some yield reads straight from the payload;
            // this branch is that set, so a null here is `payloadStatePointer` disagreeing with
            // `yield_direct` rather than a yield without a value.
            const payload_ptr = try TaskHead.emitResumingPayloadPtr(
                self.writer,
                requirePresent(
                    direct_state_ptr,
                    "a direct yield read without the payload access: inst={d}",
                    .{@intFromEnum(inst)},
                ),
                yield_ptr_ty_ref,
            );
            try self.emitted_body.append(self.gpa, payload_ptr);
            break :payload_slot payload_ptr;
        } else frame_slot: {
            const field_ptr = try self.writer.appendStructFieldPtr(
                yield_ptr_ty_ref,
                self.frame_ptr_inst.toRef(),
                requirePresent(
                    self.tables.yield_frame.get(inst),
                    "a framed yield value without a slot: inst={d}",
                    .{@intFromEnum(inst)},
                ),
            );
            try self.emitted_body.append(self.gpa, field_ptr);
            break :frame_slot field_ptr;
        };
        if (self.layout.yield_direct.contains(inst)) {
            try self.placeDirectYieldReads(inst, yield_ty, storage_ptr, entry_root);
            continue;
        }
        try self.placeGroupedYieldReads(inst, yield_ty, storage_ptr, entry_root);
    }
    return;
}

/// Lay down one framed resume value's loads: one per group of readers, exactly like a spilled
/// register value. An unshared load names the read after the yield's continuation, which is why
/// its anchor kind is `continuation` rather than `def_reader`.
fn placeGroupedYieldReads(
    self: *BodyPrologue,
    inst: Air.Inst.Index,
    yield_ty: Type,
    slot_ptr: Air.Inst.Index,
    entry_root: u32,
) FailureChannel.Error!void {
    var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer readers.deinit(self.gpa);
    var user_cursor = self.emission_order.users.cursor(inst);
    while (user_cursor.next()) |user| {
        if (user == inst) continue;
        if (!self.isEmittedRead(inst, user)) continue;
        try readers.append(self.gpa, user);
    }
    if (readers.items.len == 0) return;
    const def_node = self.emission_order.pos_of.get(inst) orelse
        abortCompilation("a yield whose resume value takes a slot is not in the emission order: inst={d}", .{@intFromEnum(inst)});
    var groups = try self.groupReaders(def_node, readers.items, .continuation, entry_root);
    defer groups.deinit(self.gpa);
    const summary = try self.installGroupedLoads(inst, yield_ty, slot_ptr, &groups, null);
    log.debug("spill-load: def={d} anchor={d} anchor_kind={s} uses={d} loads={d}", .{
        @intFromEnum(inst),
        @intFromEnum(summary.anchor),
        summary.kind.token(),
        summary.uses,
        summary.loads,
    });
}

/// Lay down a directly placed resume value's reads: one load per group of readers, exactly like a
/// spilled register value. The storage is the `.resuming` payload the driver rewrites before every
/// dispatch, so a load may stand anywhere in the segment behind the resume; the grouping puts it at
/// the body's earliest reader, at a cycle container's preheader when the readers repeat inside one
/// drive, and at each reader when neither is provable.
///
/// A `@yield` that ends a loop body is the shape the preheader guard refuses: its container stands
/// before the yield, so `def_node` rejects it, and the loads stay per reader. That is not a missed
/// share: the payload is rewritten on every dispatch, so a load in front of the container would read
/// the previous dispatch's value.
///
/// `storage_ptr` is the payload pointer, issued once per body (`payloadStatePointer`), not a frame
/// field: every direct value in the body reads through the same pointer.
///
/// The `payload-load` line reports which shape a definition took: `loads` against `uses`, one line
/// per definition that lays at least one load (an absent line is zero, like the placement family).
/// The two numbers are equal for the per-reader fallback and the gap is the sharing that happened.
fn placeDirectYieldReads(
    self: *BodyPrologue,
    inst: Air.Inst.Index,
    yield_ty: Type,
    storage_ptr: Air.Inst.Index,
    entry_root: u32,
) FailureChannel.Error!void {
    var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer readers.deinit(self.gpa);
    var user_cursor = self.emission_order.users.cursor(inst);
    while (user_cursor.next()) |user| {
        if (user == inst) continue;
        if (!self.isEmittedRead(inst, user)) continue;
        try readers.append(self.gpa, user);
    }
    if (readers.items.len == 0) return;
    const def_node = self.emission_order.pos_of.get(inst) orelse
        abortCompilation("a direct yield read is not in the emission order: inst={d}", .{@intFromEnum(inst)});
    var groups = try self.groupReaders(def_node, readers.items, .def_reader, entry_root);
    defer groups.deinit(self.gpa);
    const summary = try self.installGroupedLoads(inst, yield_ty, storage_ptr, &groups, null);
    log.debug("payload-load: def={d} anchor={d} anchor_kind={s} uses={d} loads={d}", .{
        @intFromEnum(inst),
        @intFromEnum(summary.anchor),
        summary.kind.token(),
        summary.uses,
        summary.loads,
    });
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
pub fn placeZeroWidthReads(self: *BodyPrologue) FailureChannel.Error!void {
    const sets = [_]*const std.AutoHashMapUnmanaged(Air.Inst.Index, void){
        &self.tables.zero_width_calls,
        &self.tables.zero_width_yields,
    };
    for (sets) |set| {
        var site_it = set.keyIterator();
        while (site_it.next()) |inst| {
            const ty = AirView.of(self.sema).typeOfIndex(inst.*, &self.pt.zcu.intern_pool);
            try self.placeReads(inst.*, ty, .{ .single = .z_inst });
        }
    }
    return;
}

/// Issue the task's resume-payload pointer, once, when some yield reads its value straight from
/// the payload instead of going through a frame slot (the resume value save fills that slot).
fn payloadStatePointer(self: *BodyPrologue, task_arg: Air.Inst.Index) Zcu.SemaError!?Air.Inst.Index {
    if (self.layout.yield_direct.count() == 0) return null;
    const task_ty: Type = requirePresent(
        self.tables.task_ty,
        "a yield payload read without a task type",
        .{},
    );
    const access = try TaskHead.emitStateAccess(
        self.pt,
        self.writer,
        task_ty,
        task_arg.toRef(),
    );
    try self.emitted_body.appendSlice(self.gpa, &access.insts());
    return access.state_ptr_inst;
}
