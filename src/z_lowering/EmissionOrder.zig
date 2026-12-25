//! Emission order in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const BlockParams = @import("./BlockParams.zig");
const BodyTree = @import("./BodyTree.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstTable = @import("./InstTable.zig");
const InstView = @import("./InstView.zig");
const Operands = @import("./Operands.zig");
const TagSets = @import("./TagSets.zig");
const UsersIndex = @import("./UsersIndex.zig");
const LoweredTry = @import("./LoweredTry.zig");
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const log = FailureChannel.log;

/// The emitted body's emission order, and the tables keyed by it. Once the structured control flow
/// is flattened, the order in which the emitter lays its members down is what positions every
/// instruction the tables below index: a container's child bodies come before the member that
/// follows it. The cross-suspend analysis needs that order before the frame exists, so the order is
/// recorded separately from the emitter and the recording must descend into exactly the tags the
/// emitter descends into.
///
/// The order is a position, not a dominance proof. A definition dominating its uses is an invariant
/// of legal AIR, and the pass answers it on the finished body: `EmittedBody.check`'s
/// `checkVisibility` opens a block at every `z_label` and asks `dominatorIntervals`, whose interval
/// test is the dominator tree over those blocks. `AirChecks.checkEmitOrder` walks the same bodies
/// with a monotone `seen` set, which answers use-before-def along one walk -- enough to keep the
/// emitter from reading a value no path computed, not a statement about which block reaches which.
/// A consumer that needs dominance asks the emitted body, because only the flattened body knows the
/// block a branch actually enters.
///
/// The body-tree queries below (`anchorDominatesReader`) answer a different, conservative question
/// for load insertion: every path through the body tree reaches the reader through the anchor, with
/// only single-entry block/inline bodies crossing. They are not the emitted body's block dominator
/// tree; value visibility remains `checkVisibility`'s question.
///
/// A node id is an index into `order`, so it is also the instruction's emission position. Every
/// table here is a function of that one order: the membership chain the graph walks, the suspend
/// points it numbers, the position test that answers "laid down", and the two reverse indexes
/// (readers of a definition, branches that target a container). They live together because each is
/// meaningless without the order and each consumer already holds the order; `users` is filled as the
/// last step of `build`, but it is keyed by this order, not by a plan built on top of it.
///
/// A tag that owns a body or changes control flow must be recorded here and in the emitter's
/// matching arm in the same change: `first_of`, `next_in_body` and `body_of_node` are what the graph
/// reads, and a tag the recording does not reach is a path no later fallback can recover. A new
/// suspend point is recorded in `order` and `suspend_points` here and given its continuation by the
/// plan; the graph numbers it from those two tables. The container gate reads this switch's arms
/// together with `childBodies`, `emitBody` and `TagSets.body_container`, and the operand-walk gate checks
/// the user index this order builds; neither infers the descent from this comment.
///
/// The spawn first-call set is derived from this order as well: a spawn's arguments are operands
/// of the ordinary call Sema left in the body, and that call stays a member until expansion replaces
/// it. Deriving the set here keeps the spawn payload decoder in the assembly layer from being
/// duplicated in the placement layer.
const EmissionOrder = @This();

// --- Build context ---
/// Semantic-analysis tables the recording reads.
sema: *const Sema,
/// Allocator for the order list and index tables.
gpa: std.mem.Allocator,
// --- Recorded order ---
/// Recorded instruction order; a node id is an index into this list.
order: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Suspend-point instructions in emission order. The graph numbers its suspend nodes by this
/// list, which is what lets a definition's own suspension be excluded from its own question.
suspend_points: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Position in `order`, the emission order, and the answer to "the recording laid this
/// instruction down". A body's members keep their relative order here even though a container's
/// child bodies are laid down between them, so two members of one body compare by position, and
/// "runs at or before" is a position test. The table is dense over the instruction range as it
/// stood when the recording began, so an instruction appended later (the emitter's own loads and
/// stores) answers absence -- which is what makes it the laid-down test too.
pos_of: InstTable = .{},
// --- Reverse indexes ---
/// Reverse edges over this order: which instructions read a given definition. Every consumer of
/// "does this value need a slot, and where does its read go" asks this one index (the spill
/// analysis and all three delivery placements), so it belongs to the order that fixes every
/// placement rather than to any one plan built on top of it.
users: UsersIndex = .{},
/// Reverse of `br.block_inst` over the recorded order: which branches target each container.
/// The operand walk sees only `Ref` fields, so a branch naming its target container has no edge
/// there; the container's single-entry proof reads these branch targets.
branches_of: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
/// First member of each body as a node id (an index into `order`), and the link from an
/// instruction to the next member of its own body. The control-flow graph reads these instead of
/// `order[i + 1]`, because a container's child bodies are laid down between the container and the
/// member that follows it: the next element of `order` may be a child body's first instruction.
first_of: std.ArrayListUnmanaged(u32) = .empty,
/// Next member of the same body after a node, or absent at the body's end.
next_in_body: InstTable = .{},
// --- Body provenance ---
/// The body each node was recorded under. The lowered-try stand-ins are laid down inside a body
/// but are not its members, so `BodyTree.bodyIdOf` answers nothing for them and the graph needs
/// its own record.
body_of_node: std.ArrayListUnmanaged(u32) = .empty,
/// The same answer keyed by the stand-in instruction itself. The graph asks by node id; the
/// prologue starts from a reader instruction and needs the body without scanning every lowered
/// try. The plan owns the try pairs, so `build` fills this once per rebuild.
stand_in_body_of: InstTable = .{},
/// Whether the recording already entered a body. A body reached through two payload shapes is
/// still one body, so the guard keeps its members from being recorded twice.
entered_bodies: std.ArrayListUnmanaged(bool) = .empty,
/// The first-drive `.call` of each `@spawn` recorded in this order, decoded from it once during
/// `build`. Flow reads it from the order instead of rebuilding the set for every root. Because
/// the set is built with the order, a rebuild after `TaskSpawn.expand` sees the rewritten AIR
/// (no `z_spawn` remains) and therefore leaves it empty; the pre-expansion set is only needed by
/// the layout queries that run before expansion.
spawn_first_calls: SpawnFirstCalls = .{},

/// Node id that names no instruction: control leaves the function here (a return, a trap), or a
/// body has no member to enter. Carried as a value rather than an optional so the control-flow graph
/// can store one id per node without a second representation of "absent". `no_body` spells the
/// same value for a body id that names no body; the two names keep each guard on its own table.
pub const no_node = std.math.maxInt(u32);

/// Body id that names no body. `bodyEntry` answers `no_node` for it, because a path through no body
/// ends where an empty body does; `null` stays reserved for a body the recording could not read.
pub const no_body = std.math.maxInt(u32);

/// The plan-owned inputs one recording borrows for the call: the body tree, the lowered-try
/// provenance and the materialized block-parameter labels. They stay parameters rather than
/// fields so an EmissionOrder holds no pointer into the Plan that owns it.
pub const BuildInput = struct {
    body_tree: *const BodyTree,
    lowered_try_of: *const LoweredTry.Table,
    block_params: ?*const BlockParams = null,
    missed_refs: []const ?Operands.MissedRef,
    failure_sink: *FailureChannel.FailureSink,
};

/// Construct an empty order. It owns only its tables; `build` receives the plan borrows.
pub fn init(sema: *const Sema, gpa: std.mem.Allocator) EmissionOrder {
    return .{ .sema = sema, .gpa = gpa };
}

/// The `.call` Sema emitted as the first drive of each recorded `z_spawn`. The set is what tells
/// alloc storage that a use of an address derived from a tracked `.alloc` in one of these calls is
/// a synchronous borrow rather than an ordinary call escape.
pub const SpawnFirstCalls = struct {
    calls: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,

    pub fn deinit(self: *SpawnFirstCalls, gpa: std.mem.Allocator) void {
        self.calls.deinit(gpa);
    }

    pub fn contains(self: *const SpawnFirstCalls, inst: Air.Inst.Index) bool {
        return self.calls.contains(inst);
    }

    fn add(self: *SpawnFirstCalls, gpa: std.mem.Allocator, inst: Air.Inst.Index) std.mem.Allocator.Error!void {
        try self.calls.put(gpa, inst, {});
    }
};

/// Decode the spawn payloads the order walked into the order's spawn-first-call set. A spawn
/// whose first call cannot be named yields no entry here; expansion later refuses that site, so
/// the placement stays conservative rather than pretending to know a drive that will not happen.
fn buildSpawnFirstCalls(self: *EmissionOrder) Zcu.SemaError!void {
    var set: SpawnFirstCalls = .{};
    errdefer set.deinit(self.gpa);
    const tags = self.sema.air_instructions.items(.tag);
    for (self.order.items) |inst| {
        if (tags[@intFromEnum(inst)] != .z_spawn) continue;
        const first_call = InstView.payloadAs(self.sema, inst, .ty_pl_z_spawn).first_call;
        const call_inst = first_call.toIndexAllowNone() orelse continue;
        try set.add(self.gpa, call_inst);
    }
    self.spawn_first_calls = set;
}

/// The recorded spawn first-call set; the flow borrows it until the next build or deinit.
pub fn spawnFirstCalls(self: *const EmissionOrder) *const SpawnFirstCalls {
    return &self.spawn_first_calls;
}

pub fn deinit(self: *EmissionOrder) void {
    const gpa = self.gpa;
    self.order.deinit(gpa);
    self.suspend_points.deinit(gpa);
    self.pos_of.deinit(gpa);
    self.users.deinit(gpa);
    var br_it = self.branches_of.valueIterator();
    while (br_it.next()) |list| list.deinit(gpa);
    self.branches_of.deinit(gpa);
    self.first_of.deinit(gpa);
    self.next_in_body.deinit(gpa);
    self.body_of_node.deinit(gpa);
    self.stand_in_body_of.deinit(gpa);
    self.entered_bodies.deinit(gpa);
    self.spawn_first_calls.deinit(gpa);
    // Leave the object reusable: `prepare` clears what it owns, but a deinit that leaves dangling
    // ArrayLists would make the next `users.reset` read lengths from freed memory.
    self.order = .empty;
    self.suspend_points = .empty;
    self.pos_of = .{};
    self.users = .{};
    self.branches_of = .empty;
    self.first_of = .empty;
    self.next_in_body = .{};
    self.body_of_node = .empty;
    self.stand_in_body_of = .{};
    self.entered_bodies = .empty;
    self.spawn_first_calls = .{};
}

/// The node a body starts at, or `no_node` when it holds no member: an empty arm falls straight
/// through to the container's join. A body id outside the table, or inside it but never visited by
/// the walk, is not an empty body: its entry is unknown, and `no_node` would read as "runs off the
/// end" and silently shorten a path the control-flow graph is supposed to describe. `null` says the
/// entry could not be read; the caller names the step that asked for it.
///
/// The question and both tables are this module's: `first_of` and `entered_bodies` are sized and
/// filled by the same recording, so a body in the table the recording never visited leaves its
/// `first_of` slot at `no_node`, which would read as an empty body. That disagreement is a
/// body-tree/recording drift, not a legal shape, and it is answered here rather than at each reader.
pub fn bodyEntry(self: *const EmissionOrder, body_id: u32) ?u32 {
    if (body_id == no_body) return no_node;
    if (body_id >= self.first_of.items.len or body_id >= self.entered_bodies.items.len) return null;
    if (!self.entered_bodies.items[body_id]) return null;
    return self.first_of.items[body_id];
}

/// The body an instruction is emitted in. A lowered-try stand-in is not a body member, so its owner is
/// read from the order's stand-in table. Callers take instructions from `UsersIndex` and drop the shapes
/// the emitter skips, so every remaining reader is one of these two; a miss means the body tree,
/// the emission order and the index disagree.
pub fn bodyOfInst(self: *const EmissionOrder, body_tree: *const BodyTree, user: Air.Inst.Index) u32 {
    if (body_tree.bodyIdOf(user)) |body_id| return body_id;
    return self.stand_in_body_of.get(user) orelse
        abortCompilation("a reader is neither a body member nor a lowered-try stand-in: inst={d}", .{
            @intFromEnum(user),
        });
}

/// Number of owner edges between `body_id` and the function body. The body tree is parent-first
/// and bounded by `BodyTree.max_body_nesting`, but the walk still counts its steps: a cycle is a
/// body-tree/emission-order disagreement, not an answer this predicate may spin on.
fn bodyDepth(body_tree: *const BodyTree, body_id: u32) u32 {
    const limit = body_tree.bodyCount();
    var depth: u32 = 0;
    var current = body_id;
    while (body_tree.parentBody(current)) |parent| {
        depth += 1;
        if (depth > limit) {
            abortCompilation("body owner chain does not terminate: body={d}", .{body_id});
        }
        current = parent;
    }
    return depth;
}

/// Whether every path from the function entry to `reader` runs through `anchor`. The pair is
/// ordered by emission position already, so only the body tree can make the answer false.
///
/// This predicate answers the body-tree half of the proof. A cleanup body is a terminal child of the
/// owning `z_call`, and the cancel arm enters it on the far side of that site's suspension: the body
/// tree can prove that the anchor leads to the cleanup, but it cannot prove that the anchor's load
/// and the cleanup reader share a drive segment. Callers that admit a cleanup reader must therefore
/// ask the suspension graph's `anchorReachesInSegment` as well; a cleanup-specific branch here
/// cannot stand in for that edge.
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
pub fn anchorDominatesReader(self: *const EmissionOrder, body_tree: *const BodyTree, anchor: Air.Inst.Index, reader: Air.Inst.Index) bool {
    const anchor_body = self.bodyOfInst(body_tree, anchor);
    const reader_body = self.bodyOfInst(body_tree, reader);
    const anchor_node = self.pos_of.get(anchor) orelse
        abortCompilation("a read the users index reported has no node: inst={d}", .{@intFromEnum(anchor)});
    const reader_node = self.pos_of.get(reader) orelse
        abortCompilation("a read the users index reported has no node: inst={d}", .{@intFromEnum(reader)});
    alwaysAssert(anchor_node < reader_node, "a later anchor cannot dominate an earlier reader: anchor={d} reader={d}", .{
        @intFromEnum(anchor), @intFromEnum(reader),
    });
    var a = anchor_body;
    var r = reader_body;
    var a_depth = bodyDepth(body_tree, a);
    var r_depth = bodyDepth(body_tree, r);
    // The first body below the common ancestor on the anchor's path; null when the anchor is the
    // ancestor itself.
    var child_a: ?u32 = null;
    while (a_depth > r_depth) {
        child_a = a;
        a = body_tree.parentBody(a) orelse
            abortCompilation("body owner chain ended before the reader's: body={d}", .{anchor_body});
        a_depth -= 1;
    }
    while (r_depth > a_depth) {
        r = body_tree.parentBody(r) orelse
            abortCompilation("body owner chain ended before the anchor's: body={d}", .{reader_body});
        r_depth -= 1;
    }
    var steps: usize = 0;
    while (a != r) {
        child_a = a;
        a = body_tree.parentBody(a) orelse
            abortCompilation("body owner chain ended before a common ancestor: body={d}", .{anchor_body});
        r = body_tree.parentBody(r) orelse
            abortCompilation("body owner chain ended before a common ancestor: body={d}", .{reader_body});
        steps += 1;
        if (steps > body_tree.bodyCount()) {
            abortCompilation("body owner chains do not meet: anchor={d} reader={d}", .{
                anchor_body, reader_body,
            });
        }
    }
    if (child_a == null) return true;
    var current = anchor_body;
    while (current != a) {
        const body_kind = body_tree.bodyKind(current);
        if (body_kind != .block_body and body_kind != .inline_body) return false;
        const owner = body_tree.ownerOf(current) orelse
            abortCompilation("a single-entry body has no owner: body={d}", .{current});
        if (self.branches_of.get(owner)) |branches| {
            for (branches.items) |branch| {
                const node = self.pos_of.get(branch) orelse
                    abortCompilation("a branch to a single-entry container has no node: inst={d}", .{@intFromEnum(branch)});
                if (node < anchor_node) return false;
            }
        }
        current = body_tree.parentBody(current) orelse
            abortCompilation("body owner chain ended before the common ancestor: body={d}", .{current});
    }
    return true;
}

/// The recorded emission node of one instruction, or null when the walk did not lay it down.
pub fn nodeOf(self: *const EmissionOrder, inst: Air.Inst.Index) ?u32 {
    return self.pos_of.get(inst);
}

/// Whether the walk recorded a node for one instruction.
pub fn hasNode(self: *const EmissionOrder, inst: Air.Inst.Index) bool {
    return self.pos_of.contains(inst);
}

/// The next member of the same body after `inst`, or null at the body's end.
pub fn nextInBody(self: *const EmissionOrder, inst: Air.Inst.Index) ?u32 {
    return self.next_in_body.get(inst);
}

/// Whether `node` names an emitted instruction in both node-keyed tables.
pub fn hasNodes(self: *const EmissionOrder, node: u32) bool {
    return node < self.order.items.len and node < self.body_of_node.items.len;
}

/// The body id recorded for one emission node.
pub fn bodyOfNode(self: *const EmissionOrder, node: u32) u32 {
    return self.body_of_node.items[node];
}

/// Iterate the laid-down runtime readers of one definition: the users the emitted body actually
/// reads, excluding debug records and a `br` whose `block_inst` is the definition itself (that is
/// a container delivery, not a read of its result). This is the single reader qualification for
/// placement, delivery and cross-suspend walks.
pub fn readersOf(self: *const EmissionOrder, def: Air.Inst.Index) ReadersCursor {
    return .{ .order = self, .def = def, .cursor = self.users.cursor(def) };
}

/// Cursor over the runtime readers of one definition; the filter is `InstView.isEmittedRead`.
const ReadersCursor = struct {
    order: *const EmissionOrder,
    def: Air.Inst.Index,
    cursor: UsersIndex.Cursor,

    pub fn next(self: *ReadersCursor) ?Air.Inst.Index {
        while (self.cursor.next()) |user| {
            if (user == self.def) continue;
            if (!InstView.isEmittedRead(self.order.sema, self.def, user)) continue;
            return user;
        }
        return null;
    }
};

/// Instructions in emission order; node ids index this slice.
pub fn orderedInsts(self: *const EmissionOrder) []const Air.Inst.Index {
    return self.order.items;
}

/// Suspend points in emission order; the index is the suspend bit.
pub fn suspendPoints(self: *const EmissionOrder) []const Air.Inst.Index {
    return self.suspend_points.items;
}

/// The instruction at one emission position. A node id is an index into this order, so a caller that
/// received one from a table keyed by the same order (the suspension graph's resume table, for
/// instance) names a laid-down instruction here; a node outside the order is that table and the
/// recording disagreeing.
pub fn instAt(self: *const EmissionOrder, node: u32) Air.Inst.Index {
    if (node >= self.order.items.len) {
        abortCompilation("emission position outside the order: node={d} len={d}", .{ node, self.order.items.len });
    }
    return self.order.items[node];
}

/// The outermost cycle container that encloses the reader and can carry its preheader load.
/// A loop-switch head with no outer cycle is its own cycle container: the member hook emits the load
/// before the switch's initial branch and head label, and a dispatch jumps back past it. Callers
/// ask only about a reader the structural CFG cycle query (`SuspensionGraph.inCycle`) reports, so
/// the answer is always an enclosing loop (or the reader itself); a broken owner chain is an
/// internal invariant break.
pub fn cycleContainer(self: *const EmissionOrder, body_tree: *const BodyTree, user: Air.Inst.Index) Air.Inst.Index {
    var current = self.bodyOfInst(body_tree, user);
    var cycle_container: ?Air.Inst.Index = null;
    var steps: usize = 0;
    while (true) {
        if (@as(usize, current) >= body_tree.bodyCount()) {
            abortCompilation("body owner chain left the body table: body={d}", .{current});
        }
        if (steps > body_tree.bodyCount()) {
            abortCompilation("body owner chain does not terminate: inst={d}", .{@intFromEnum(user)});
        }
        const owner = body_tree.ownerOf(current) orelse break;
        switch (AirView.tagOf(self.sema, owner)) {
            .loop, .loop_switch_br => cycle_container = owner,
            else => {},
        }
        current = body_tree.bodyIdOf(owner) orelse
            abortCompilation("a body owner is not a body member: body={d} owner={d}", .{
                current, @intFromEnum(owner),
            });
        steps += 1;
    }
    if (cycle_container) |found| return found;
    if (AirView.tagOf(self.sema, user) == .loop_switch_br) return user;
    abortCompilation("a reader on a CFG cycle has no enclosing cycle container: inst={d}", .{
        @intFromEnum(user),
    });
}

/// Why one body could not be recorded. The failure travels from the body that found it, so a
/// nested child is not reported as the body that started the walk. `inst` names the instruction
/// whose child or stand-in could not be read; a body whose own range was missing has none.
const RecordFailure = struct {
    body_id: u32,
    inst: ?Air.Inst.Index = null,
    reason: Reason,

    const Reason = enum {
        body_members,
        child_body,
        lowered_try,
        unhandled_body_container,
    };
};

/// Record the same failure class through either walk, keeping the origin that names the walk.
fn refuseRecord(
    comptime origin: []const u8,
    failure: RecordFailure,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error {
    if (failure.inst) |inst| {
        return sink.fail(.decodeAirFmt(origin, "body_id={d} reason={s} inst={d}", .{
            failure.body_id, @tagName(failure.reason), @intFromEnum(inst),
        }));
    }
    return sink.fail(.decodeAirFmt(origin, "body_id={d} reason={s}", .{ failure.body_id, @tagName(failure.reason) }));
}

/// Size every table this module owns, record every body the plan holds, fill the reverse-edge
/// index, and decode the recorded spawn first-call set. Sizing and step order live here instead of
/// in `Plan`/`EmissionOrder` because adding a table must not depend on another module remembering
/// to clear it. The graph and spill analysis are built on top by the caller: they need this order
/// complete but own their own state.
pub fn build(
    self: *EmissionOrder,
    input: BuildInput,
) FailureChannel.Error!void {
    try self.prepare(input.body_tree);
    if (try self.recordBody(input.body_tree, input.lowered_try_of, input.block_params, 0)) |failure| {
        return refuseRecord("emission-order", failure, input.failure_sink);
    }
    self.recordStandInBodies(input.body_tree, input.lowered_try_of, input.block_params);
    alwaysAssert(
        self.body_of_node.items.len == self.order.items.len,
        "emission order node and owner tables disagree: nodes={d} owners={d}",
        .{ self.order.items.len, self.body_of_node.items.len },
    );
    try self.buildUsersIndex(input.missed_refs, input.failure_sink);
    try self.buildSpawnFirstCalls();
}

/// Prepare every table this module owns for one recording. The instruction count is the AIR length
/// after the tries were lowered; queries for instructions appended later answer absence. The body
/// count comes from the body tree the plan just built.
fn prepare(self: *EmissionOrder, body_tree: *const BodyTree) Zcu.SemaError!void {
    const gpa = self.gpa;
    const inst_count: u32 = @intCast(self.sema.air_instructions.len);
    self.order.clearRetainingCapacity();
    self.suspend_points.clearRetainingCapacity();
    var br_it = self.branches_of.valueIterator();
    while (br_it.next()) |list| list.deinit(gpa);
    self.branches_of.deinit(gpa);
    self.branches_of = .empty;
    // `users.reset` requires empty lists; releasing them here makes a second build on the same
    // object an explicit re-preparation instead of a length assertion on the previous build.
    self.users.deinit(gpa);
    self.users = .{};
    try self.users.reset(gpa, inst_count);
    self.spawn_first_calls.deinit(gpa);
    self.spawn_first_calls = .{};
    try self.pos_of.reset(gpa, inst_count);
    try self.next_in_body.reset(gpa, inst_count);
    try self.stand_in_body_of.reset(gpa, inst_count);
    self.body_of_node.clearRetainingCapacity();
    try self.first_of.resize(gpa, body_tree.bodyCount());
    @memset(self.first_of.items, no_node);
    try self.entered_bodies.resize(gpa, body_tree.bodyCount());
    @memset(self.entered_bodies.items, false);
}

fn record(self: *EmissionOrder, inst: Air.Inst.Index) Zcu.SemaError!void {
    // Reserve every table this member can touch before publishing any of them. The reverse-edge
    // entry is staged locally until its first load is resident, so a failure leaves no empty list.
    try self.order.ensureUnusedCapacity(self.gpa, 1);
    const branch_target: ?Air.Inst.Index = blk: {
        if (AirView.tagOf(self.sema, inst) != .br) break :blk null;
        const target = InstView.dataAs(self.sema, inst, .br).block_inst;
        if (!TagSets.isBodyContainer(AirView.tagOf(self.sema, target))) break :blk null;
        break :blk target;
    };
    if (branch_target) |target| {
        if (self.branches_of.getPtr(target)) |list| {
            try list.ensureUnusedCapacity(self.gpa, 1);
        } else {
            try self.branches_of.ensureUnusedCapacity(self.gpa, 1);
            var list: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            errdefer list.deinit(self.gpa);
            try list.ensureUnusedCapacity(self.gpa, 1);
            self.branches_of.putAssumeCapacityNoClobber(target, list);
        }
    }
    // A second claimant would put two nodes in `order` while `pos_of` kept only the last one,
    // leaving the graph to walk positions the instruction no longer names.
    self.pos_of.setOnce(inst, @intCast(self.order.items.len), "pos_of");
    self.order.appendAssumeCapacity(inst);
    if (branch_target) |target| {
        const list = self.branches_of.getPtr(target) orelse abortCompilation(
            "a staged branch target lost its reverse-edge list: inst={d} target={d}",
            .{ @intFromEnum(inst), @intFromEnum(target) },
        );
        list.appendAssumeCapacity(inst);
    }
}

/// Record one laid-down instruction and chain it behind the one recorded before it in the same
/// body. `previous` lives in the body's own walk frame, so the chain crosses the recursion: the
/// member after a container links to the container, not to the child body's last instruction.
fn recordMember(
    self: *EmissionOrder,
    body_id: u32,
    inst: Air.Inst.Index,
    previous: *?Air.Inst.Index,
) Zcu.SemaError!void {
    const node: u32 = @intCast(self.order.items.len);
    try self.body_of_node.ensureUnusedCapacity(self.gpa, 1);
    try self.record(inst);
    // A member has at most one successor in its own body; a second link would make the chain
    // depend on which covering walk arrived last.
    if (previous.*) |before| self.next_in_body.setOnce(before, node, "next_in_body");
    alwaysAssert(body_id < self.first_of.items.len, "the emission order recorded into an unknown body", .{});
    if (self.first_of.items[body_id] == no_node) self.first_of.items[body_id] = node;
    self.body_of_node.appendAssumeCapacity(body_id);
    previous.* = inst;
}

/// Record one body's members in emission order, descending into the children the emitter descends
/// into. `entered_bodies` records entry, not completion: a body reached through two payload shapes
/// is still one body, so the guard keeps its members from being recorded twice. A failed recording
/// is not retried -- `build` returns on the first failure -- so the flag is never read after an
/// incomplete descent. Null means this body and its children were recorded. A failure carries the
/// body that found it and, when the read came from an instruction, that instruction.
fn recordBody(
    self: *EmissionOrder,
    body_tree: *const BodyTree,
    lowered_try_of: *const LoweredTry.Table,
    block_params: ?*const BlockParams,
    body_id: u32,
) Zcu.SemaError!?RecordFailure {
    alwaysAssert(body_id < self.entered_bodies.items.len, "emission order entered an unknown body: body={d} len={d}", .{
        body_id, self.entered_bodies.items.len,
    });
    if (self.entered_bodies.items[body_id]) return null;
    self.entered_bodies.items[body_id] = true;
    const members = BodyTree.bodyRefById(self.sema, body_tree, body_id) orelse return .{
        .body_id = body_id,
        .reason = .body_members,
    };
    // The member chain of this body, carried across the recursion so a container's successor is
    // the member that follows it rather than the first instruction of the body it owns.
    var previous: ?Air.Inst.Index = null;
    var cursor = members.cursor();
    while (cursor.next()) |inst| {
        // A suspend point is an ordinary member that also cuts the drive: it goes into the order
        // like any value and into `suspend_points`, which is the list the graph numbers its cut by.
        // Both questions are asked through `TagSets`, so a suspend tag added to that set reaches
        // this walk without an arm here -- the two tables cannot disagree about the set. `z_call`
        // is the one suspend point that also owns a child body, so it takes its own arm below.
        if (TagSets.isSuspendPoint(AirView.tagOf(self.sema, inst)) and AirView.tagOf(self.sema, inst) != .z_call) {
            try self.suspend_points.ensureUnusedCapacity(self.gpa, 1);
            try self.recordMember(body_id, inst, &previous);
            self.suspend_points.appendAssumeCapacity(inst);
            continue;
        }
        switch (AirView.tagOf(self.sema, inst)) {
            .z_call => {
                // Record the site as the suspend point it is, then descend into the cleanup child
                // the emitter lays down immediately after the site's cancel guard. The cleanup is
                // a terminal child: its own fall-through ends the drive, so it is not an arm of a
                // join. An empty cleanup range means the site owns no body and has no child.
                try self.suspend_points.ensureUnusedCapacity(self.gpa, 1);
                try self.recordMember(body_id, inst, &previous);
                self.suspend_points.appendAssumeCapacity(inst);
                if (body_tree.childBodyId(inst, .cleanup_body, .none)) |child| {
                    if (try self.recordBody(body_tree, lowered_try_of, block_params, child)) |failure| return failure;
                }
            },
            .block, .dbg_inline_block, .loop => {
                // Every source container with a block-parameter join has the same shape here: the
                // container member, its child body, then the materialized join label as the next
                // member of this body. `dbg_inline_block` carries an inline debug scope and the
                // loop body its repeat tail; both hand control back through the same join label.
                try self.recordMember(body_id, inst, &previous);
                const container_tag = AirView.tagOf(self.sema, inst);
                const child_kind: BodyTree.BodyKind = switch (container_tag) {
                    .block => .block_body,
                    .dbg_inline_block => .inline_body,
                    .loop => .loop_body,
                    else => abortCompilation("a non-container reached the container child walk: inst={d} tag={s}", .{
                        @intFromEnum(inst), @tagName(container_tag),
                    }),
                };
                const child = body_tree.childBodyId(inst, child_kind, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                if (try self.recordBody(body_tree, lowered_try_of, block_params, child)) |failure| return failure;
                if (block_params) |params| {
                    if (params.labelOf(inst)) |label_inst| try self.recordMember(body_id, label_inst, &previous);
                }
            },
            .cond_br => {
                try self.recordMember(body_id, inst, &previous);
                const then_id = body_tree.childBodyId(inst, .then_body, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                const else_id = body_tree.childBodyId(inst, .else_body, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                if (try self.recordBody(body_tree, lowered_try_of, block_params, then_id)) |failure| return failure;
                if (try self.recordBody(body_tree, lowered_try_of, block_params, else_id)) |failure| return failure;
            },
            .switch_br, .loop_switch_br => {
                try self.recordMember(body_id, inst, &previous);
                const switch_payload = InstView.payloadAs(self.sema, inst, .pl_op_switch);
                var case_iter = switch_payload.cases.caseCursor();
                while (case_iter.next()) |switch_case| {
                    const case_body = body_tree.childBodyId(inst, .case_body, .{ .case_idx = switch_case.index }) orelse return .{
                        .body_id = body_id,
                        .inst = inst,
                        .reason = .child_body,
                    };
                    if (try self.recordBody(body_tree, lowered_try_of, block_params, case_body)) |failure| return failure;
                }
                const else_body = body_tree.childBodyId(inst, .switch_else_body, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                if (try self.recordBody(body_tree, lowered_try_of, block_params, else_body)) |failure| return failure;
            },
            .@"try", .try_cold, .try_ptr, .try_ptr_cold => {
                // The instruction was taken apart, so what gets recorded is the pair that stands
                // in its place; the error path is a body like any other and the
                // suspend points inside it are recorded in emission order like any other. The
                // payload read is emitted after that body, at the head of the continuation, so it
                // is recorded after it: its node then sits where the success path runs it, and its
                // own fall-through is the member after the try.
                const lowered = lowered_try_of.get(inst) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .lowered_try,
                };
                try self.recordMember(body_id, lowered.flag_inst, &previous);
                const child = body_tree.childBodyId(inst, .try_body, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                if (try self.recordBody(body_tree, lowered_try_of, block_params, child)) |failure| return failure;
                try self.recordMember(body_id, lowered.payload_inst, &previous);
            },
            else => {
                if (TagSets.isBodyContainer(AirView.tagOf(self.sema, inst))) return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .unhandled_body_container,
                };
                try self.recordMember(body_id, inst, &previous);
            },
        }
    }
    return null;
}

/// Map each lowered-try stand-in to the body that owns the original try. The body tree was built
/// before `LoweredTry.lower` appended the stand-ins, so `BodyTree.bodyIdOf` cannot answer for them; the
/// try pair names the original instruction, whose body is already known. Filling the table once
/// lets the prologue ask a direct question instead of walking every try for every reader.
fn recordStandInBodies(
    self: *EmissionOrder,
    body_tree: *const BodyTree,
    lowered_try_of: *const LoweredTry.Table,
    block_params: ?*const BlockParams,
) void {
    var try_it = lowered_try_of.iterator();
    while (try_it.next()) |entry| {
        const body_id = body_tree.bodyIdOf(entry.key_ptr.*) orelse
            abortCompilation("a lowered try has no owning body: inst={d}", .{@intFromEnum(entry.key_ptr.*)});
        for ([_]Air.Inst.Index{ entry.value_ptr.flag_inst, entry.value_ptr.payload_inst }) |stand_in| {
            self.stand_in_body_of.setOnce(stand_in, body_id, "stand_in_body_of");
        }
    }
    // A materialized block-parameter label is not a source body member, so the body tree's
    // `body_of` has no entry for it. Map it here so `bodyOfInst` answers its owner's body for the
    // label; this covers source container joins, loop-switch heads and stack-merge labels alike.
    if (block_params) |params| {
        for (0..params.entryCount()) |index| {
            const owner = params.ownerAt(index);
            const label = params.labelAt(index);
            const body_id = body_tree.bodyIdOf(owner) orelse
                abortCompilation("a block-parameter owner has no owning body: inst={d}", .{@intFromEnum(owner)});
            self.stand_in_body_of.setOnce(label, body_id, "stand_in_body_of");
        }
    }
}

/// Fill `users` with the reverse edges of the recorded order, one operand walk per instruction.
/// Every placement consumer reads it -- the spill analysis, the address-flow closure, the delivery
/// placements, the parameter prologue and `emitSpills` -- so no consumer scans the body per
/// definition before this index exists. `prepare` already sized the index; this step only fills it.
///
/// Two checks keep that substitution honest. The walk's own unmodeled result (`ok = false`) fails: an
/// instruction whose operands the walk cannot enumerate has no edges here, and a missing edge is a
/// value that does not get its slot. The other is `missed_refs`, the per-instruction records
/// `scanMissedRefs` wrote at plan audit: a recorded instruction names a reference its payload holds
/// and the walk does not report, so its edges are short for the same reason. `scanMissedRefs` only
/// records them; `checkPlan` does not consume them, so this is the first refusal on the normal path.
/// `EmittedBody.check` and `AirChecks.checkLoweredAir` ask the same question again on the finished body,
/// but placement has already read this index by then, so those later checks are not a substitute.
/// A failed allocation is neither: `walk` carries it out as `error.OutOfMemory` before `ok` is read,
/// so it never reaches the wording above.
fn buildUsersIndex(
    self: *EmissionOrder,
    missed_refs: []const ?Operands.MissedRef,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const sema = self.sema;
    const gpa = self.gpa;
    const air_inst_count: u32 = @intCast(sema.air_instructions.len);
    var collected: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer collected.deinit(gpa);
    var walker: Operands.ReadOnlyWalker = .{ .sema = sema };
    for (0..air_inst_count) |inst_idx| {
        const user: Air.Inst.Index = @enumFromInt(inst_idx);
        // An instruction outside the walked bodies is never emitted, so its edges cannot dangle.
        if (!self.pos_of.contains(user)) continue;
        if (inst_idx < missed_refs.len) {
            if (missed_refs[inst_idx]) |miss| {
                return sink.fail(.emittedBody(.missed_ref, "use_tag={s} use_inst={d} target_inst={d} payload_kind={s} payload_offset={d}", .{
                    AirView.tagNameOf(sema, user), inst_idx, @intFromEnum(miss.target), miss.location.sourceToken(), miss.location.offset,
                }));
            }
        }
        collected.clearRetainingCapacity();
        const outcome = try Operands.walk(&walker, user, .{ .collect = &collected });
        if (!outcome.ok) {
            log.debug("walk-unmodeled: use_inst={d}", .{inst_idx});
            return sink.fail(.operandWalk("operand-walk", AirView.tagOf(sema, user)));
        }
        // A user reads a definition once whatever its operand list says: the placement passes lay
        // down one load per user, not per mention, so a repeated operand must not become a repeated
        // edge.
        for (collected.items, 0..) |def, k| {
            if (std.mem.indexOfScalar(Air.Inst.Index, collected.items[0..k], def) != null) continue;
            try self.users.add(gpa, def, user);
        }
    }
}

test "a body entry answers only what the recording filled" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.gpa = gpa;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);
    var writer: AirWriter = .{ .sema = &sema };
    const void_ty = Air.internedToRef(.void_type);
    try sema.air_extra.append(gpa, 0);
    const empty_block = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = void_ty,
        .payload = 0,
    } } });
    try writer.setBlockBody(empty_block, &.{});
    const member = try writer.appendZLabel(0, void_ty);
    const filled_block = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = void_ty,
        .payload = 0,
    } } });
    try writer.setBlockBody(filled_block, &.{member});
    try writer.setMainBody(&.{ empty_block, filled_block });

    var body_tree: BodyTree = .{};
    defer body_tree.deinit(gpa);
    try body_tree.scanBodies(&sema, @enumFromInt(0), AirView.mainBodyRef(&sema).get());
    var lowered_try_of: LoweredTry.Table = .empty;
    defer lowered_try_of.deinit(gpa);
    var order: EmissionOrder = EmissionOrder.init(&sema, gpa);
    defer order.deinit();
    try order.prepare(&body_tree);
    // Record only the two child bodies: body 1 is entered with no member, body 2 is entered with
    // one member, and the main body 0 stays in the sized tables unvisited.
    try std.testing.expect((try order.recordBody(&body_tree, &lowered_try_of, null, 1)) == null);
    try std.testing.expect((try order.recordBody(&body_tree, &lowered_try_of, null, 2)) == null);
    // An entered body with no member is an empty arm: its container falls through to the join.
    try std.testing.expectEqual(@as(?u32, no_node), order.bodyEntry(1));
    try std.testing.expectEqual(@as(?u32, 0), order.bodyEntry(2));
    // A body in the table the walk never visited is not empty, it is unreadable: the tables were
    // sized by the same preparation, so this is a recording drift the caller names in a refusal.
    try std.testing.expectEqual(@as(?u32, null), order.bodyEntry(0));
    try std.testing.expectEqual(@as(?u32, null), order.bodyEntry(3));
    try std.testing.expectEqual(@as(?u32, no_node), order.bodyEntry(no_body));
}
