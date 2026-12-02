//! Emission order in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const BodyTree = @import("./BodyTree.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FlatPlan = @import("./FlatPlan.zig");
const InstTable = @import("./InstTable.zig");
const Operands = @import("./Operands.zig");
const TagSets = @import("./TagSets.zig");
const UsersIndex = @import("./UsersIndex.zig");
const LoweredTry = FlatPlan.LoweredTry;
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
/// together with `childrenOf`, `emitBody` and `TagSets.container`, and the operand-walk gate checks
/// the user index this order builds; neither infers the descent from this comment.
///
/// The spawn first-call set is derived from this order as well: a spawn's arguments are operands
/// of the ordinary call Sema left in the body, and that call stays a member until expansion replaces
/// it. Deriving the set here keeps the spawn payload decoder in the assembly layer from being
/// duplicated in the placement layer.
const EmissionOrder = @This();

sema: *const Sema,
body_tree: *const BodyTree,
gpa: std.mem.Allocator,
/// What a lowered try put in its place, so the order records the pair rather than the try.
lowered_try_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, LoweredTry),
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
/// Reverse edges over this order: which instructions read a given definition. Every consumer of
/// "does this value need a slot, and where does its read go" asks this one index (the spill
/// analysis and all three delivery placements), so it belongs to the order that fixes every
/// placement rather than to any one plan built on top of it.
users: UsersIndex = .{},
/// Reverse of `br.block_inst` over the recorded order: which branches target each container. The
/// operand index stops at `Ref` fields, so a branch that writes a container's slot by naming it
/// as its target has no edge there; `valueContainerStaysInSegment` needs those deliveries.
branches_of: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
/// First member of each body as a node id (an index into `order`), and the link from an
/// instruction to the next member of its own body. The control-flow graph reads these instead of
/// `order[i + 1]`, because a container's child bodies are laid down between the container and the
/// member that follows it: the next element of `order` may be a child body's first instruction.
first_of: std.ArrayListUnmanaged(u32) = .empty,
next_in_body: InstTable = .{},
/// The body each node was recorded under. The lowered-try stand-ins are laid down inside a body
/// but are not its members, so `body_tree.body_of` answers nothing for them and the graph needs
/// its own record.
body_of_node: std.ArrayListUnmanaged(u32) = .empty,
/// The same answer keyed by the stand-in instruction itself. The graph asks by node id; the
/// prologue starts from a reader instruction and needs the body without scanning every lowered
/// try. The plan owns the try pairs, so `build` fills this once per rebuild.
stand_in_body_of: InstTable = .{},
/// Whether the recording already entered a body. The cleanup walk starts from the first cleanup body
/// and covers everything after it, which includes the bodies its recursive walk already entered, so
/// without this guard one body's members are recorded once per covering walk.
entered_bodies: std.ArrayListUnmanaged(bool) = .empty,

/// Node id that names no instruction: control leaves the function here (a return, a trap), or a
/// body has no member to enter. Carried as a value rather than an optional so the control-flow graph
/// can store one id per node without a second representation of "absent". `no_body` spells the
/// same value for a body id that names no body; the two names keep each guard on its own table.
pub const no_node = std.math.maxInt(u32);

/// Body id that names no body. `bodyEntry` answers `no_node` for it, because a path through no body
/// ends where an empty body does; `null` stays reserved for a body the recording could not read.
pub const no_body = std.math.maxInt(u32);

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
};

/// Decode the spawn payloads the order walked. A spawn whose first call cannot be named yields no
/// entry here; expansion later refuses that site, so the placement stays conservative rather than
/// pretending to know a drive that will not happen.
pub fn collectSpawnFirstCalls(self: *const EmissionOrder) Zcu.SemaError!SpawnFirstCalls {
    var set: SpawnFirstCalls = .{};
    errdefer set.deinit(self.gpa);
    const tags = self.sema.air_instructions.items(.tag);
    const datas = self.sema.air_instructions.items(.data);
    for (self.order.items) |inst| {
        if (tags[@intFromEnum(inst)] != .z_spawn) continue;
        const payload = datas[@intFromEnum(inst)].ty_pl.payload;
        const first_call = AirView.headerOf(self.sema, Air.ZSpawn, inst, payload).data.first_call;
        const call_inst = first_call.toIndexAllowNone() orelse continue;
        try set.calls.put(self.gpa, call_inst, {});
    }
    return set;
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
pub fn bodyOfInst(self: *const EmissionOrder, user: Air.Inst.Index) u32 {
    if (self.body_tree.body_of.get(user)) |body_id| return body_id;
    return self.stand_in_body_of.get(user) orelse
        abortCompilation("a reader is neither a body member nor a lowered-try stand-in: inst={d}", .{
            @intFromEnum(user),
        });
}

/// Which cleanup body owns a body, if any. A cleanup is an entry domain of its own: the cancel arm
/// enters it at most once per task, so a reader there is inserted at the cleanup entry rather than by
/// the drive-cycle question. The owner chain of a body nested inside the cleanup reaches the same
/// cleanup body id. A broken chain is an internal invariant break, not a body-table answer.
const CleanupOwner = union(enum) { not_cleanup, body: u32 };

/// The cleanup body that owns `body_id`, if any. A cleanup body is its own owner; a nested body
/// reaches it through the owner chain, so a reader inside a loop inside a cleanup still answers
/// the same body. The owner relation is a tree: a cycle, a missing owner, or an owner outside
/// the body table means the body tree and the walk disagree, which is not a body-table answer.
pub fn cleanupOwner(self: *const EmissionOrder, body_id: u32) CleanupOwner {
    const body_tree = self.body_tree;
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
/// `EmittedBody.cancelArmEnters` is the other reader: it asks whether a transfer enters a cleanup
/// subtree, which walks this chain from both ends.
pub fn parentBody(self: *const EmissionOrder, body_id: u32) ?u32 {
    const body_tree = self.body_tree;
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
fn bodyDepth(self: *const EmissionOrder, body_id: u32) u32 {
    const limit = self.body_tree.bodies.items.len;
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
fn sameCleanupDomain(self: *const EmissionOrder, a: u32, b: u32) bool {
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
pub fn anchorDominatesReader(self: *const EmissionOrder, anchor: Air.Inst.Index, reader: Air.Inst.Index) bool {
    const anchor_body = self.bodyOfInst(anchor);
    const reader_body = self.bodyOfInst(reader);
    const anchor_node = self.pos_of.get(anchor) orelse
        abortCompilation("a read the users index reported has no node: inst={d}", .{@intFromEnum(anchor)});
    const reader_node = self.pos_of.get(reader) orelse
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
        if (steps > self.body_tree.bodies.items.len) {
            abortCompilation("body owner chains do not meet: anchor={d} reader={d}", .{
                anchor_body, reader_body,
            });
        }
    }
    if (child_a == null) return true;
    var current = anchor_body;
    while (current != a) {
        const info = self.body_tree.bodies.items[current];
        if (info.body_kind != .block_body and info.body_kind != .inline_body) return false;
        const owner = info.owner orelse
            abortCompilation("a single-entry body has no owner: body={d}", .{current});
        if (self.branches_of.get(owner)) |branches| {
            for (branches.items) |branch| {
                const node = self.pos_of.get(branch) orelse
                    abortCompilation("a branch to a single-entry container has no node: inst={d}", .{@intFromEnum(branch)});
                if (node < anchor_node) return false;
            }
        }
        current = self.parentBody(current) orelse
            abortCompilation("body owner chain ended before the common ancestor: body={d}", .{current});
    }
    return true;
}

/// The kind of one body in the body tree. Callers ask about a body they reached through this
/// order's tables (an instruction's owner, a member's parent), so an id outside the table is an
/// internal invariant break rather than a body-table answer.
pub fn bodyKind(self: *const EmissionOrder, body_id: u32) BodyTree.BodyKind {
    if (@as(usize, body_id) >= self.body_tree.bodies.items.len) {
        abortCompilation("body kind asked for a body outside the table: body={d}", .{body_id});
    }
    return self.body_tree.bodies.items[body_id].body_kind;
}

/// The instruction that owns `body_id` -- the container whose child body this is -- or null for the
/// function body and for a body no instruction owns. A cleanup body's owner is the `z_call` site its
/// cancel arm belongs to, which `cleanupSite` answers with the body checks that question needs.
pub fn ownerOf(self: *const EmissionOrder, body_id: u32) ?Air.Inst.Index {
    if (@as(usize, body_id) >= self.body_tree.bodies.items.len) {
        abortCompilation("body owner asked for a body outside the table: body={d}", .{body_id});
    }
    return self.body_tree.bodies.items[body_id].owner;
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

/// The `z_call` site a cleanup body was cloned for, which is the site its cancel arm belongs to.
/// A load placed at the cleanup entry runs in the cancel drive, so a source whose only write is an
/// ordinary instruction proves availability by dominating this site: every path to the site ran the
/// write, and the cancel arm runs only after the site suspended. Callers ask only about a cleanup
/// body that already has a reader; a non-cleanup body or a missing owner is an internal invariant
/// break, not a body-table answer.
///
/// The site is the owner instruction, not `parentBody`'s answer: a cleanup body's parent is the
/// calling body, but the site is the one instruction whose continuation the cancel arm replaces.
pub fn cleanupSite(self: *const EmissionOrder, body_id: u32) Air.Inst.Index {
    const body_tree = self.body_tree;
    if (@as(usize, body_id) >= body_tree.bodies.items.len) {
        abortCompilation("cleanup site asked for a body outside the table: body={d}", .{body_id});
    }
    const info = body_tree.bodies.items[body_id];
    if (info.body_kind != .cleanup_body) {
        abortCompilation("cleanup site asked for a non-cleanup body: body={d} kind={s}", .{ body_id, @tagName(info.body_kind) });
    }
    return info.owner orelse
        abortCompilation("a cleanup body has no owning site: body={d}", .{body_id});
}

/// The first member of a tabled body. A load placed at a cleanup entry rides in front of this
/// member, so `emitBody` lays it down before anything the cleanup itself emits, a container's own
/// labels included. Callers ask only about a cleanup body that already has a reader, so an empty
/// body or an entry the recording never saw is a failed body read, reported by the caller.
pub fn firstMember(self: *const EmissionOrder, body_id: u32) ?Air.Inst.Index {
    const node = self.bodyEntry(body_id) orelse return null;
    if (node == no_node or node >= self.order.items.len) return null;
    return self.order.items[node];
}

/// The outermost cycle container that encloses the reader and can carry its preheader load.
/// A loop-switch head with no outer cycle is its own container: the member hook emits the load
/// before the switch's initial store and head label, and a dispatch jumps back past it. Callers
/// ask only about a reader the graph reports as repeating within one drive, so the answer is
/// always an enclosing loop (or the reader itself); a cleanup domain or a broken owner chain is
/// an internal invariant break.
pub fn cycleContainer(self: *const EmissionOrder, user: Air.Inst.Index) Air.Inst.Index {
    const body_tree = self.body_tree;
    var current = self.bodyOfInst(user);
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
        unhandled_container,
    };
};

/// Record the same failure class through either walk, keeping the origin that names the walk.
fn refuseRecord(
    sink: *FailureChannel.FailureSink,
    comptime origin: []const u8,
    failure: RecordFailure,
) FailureChannel.Error {
    if (failure.inst) |inst| {
        return sink.refuse(FailureChannel.decodeAirFailureFmt(origin, "body_id={d} reason={s} inst={d}", .{
            failure.body_id, @tagName(failure.reason), @intFromEnum(inst),
        }));
    }
    return sink.refuse(FailureChannel.decodeAirFailureFmt(origin, "body_id={d} reason={s}", .{
        failure.body_id, @tagName(failure.reason),
    }));
}

/// Size every table this module owns, record every body the plan holds, and fill the reverse-edge
/// index. Sizing and step order live here instead of in the session because adding a table must not
/// depend on another module remembering to clear it. The graph and spill analysis are built on top
/// by the caller: they need this order complete but own their own state.
pub fn build(
    self: *EmissionOrder,
    missed_refs: []const bool,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    try self.prepare();
    if (try self.recordBody(0)) |failure| {
        return refuseRecord(sink, "emission-order", failure);
    }
    // A cleanup body is not reachable from the entry body, so it needs an explicit walk. Without
    // it a cleanup reading the zcall result kept the z instruction operand, which nothing defines,
    // and the emitted-body check refused the body. The bodies come from the body tree rather than a
    // site list: the entered-body guard keeps a container first entered by another walk from being
    // recorded again here.
    for (self.body_tree.bodies.items, 0..) |info, body_id| {
        if (info.body_kind != .cleanup_body) continue;
        if (try self.recordBody(@intCast(body_id))) |failure| {
            return refuseRecord(sink, "emission-order-cleanup", failure);
        }
    }
    self.recordStandInBodies();
    alwaysAssert(
        self.body_of_node.items.len == self.order.items.len,
        "emission order node and owner tables disagree: nodes={d} owners={d}",
        .{ self.order.items.len, self.body_of_node.items.len },
    );
    try self.buildUsersIndex(missed_refs, sink);
}

/// Prepare every table this module owns for one recording. The instruction count is the AIR length
/// after the tries were lowered; queries for instructions appended later answer absence. The body
/// count comes from the body tree the plan just built.
fn prepare(self: *EmissionOrder) Zcu.SemaError!void {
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
    try self.pos_of.reset(gpa, inst_count);
    try self.next_in_body.reset(gpa, inst_count);
    try self.stand_in_body_of.reset(gpa, inst_count);
    self.body_of_node.clearRetainingCapacity();
    try self.first_of.resize(gpa, self.body_tree.bodies.items.len);
    @memset(self.first_of.items, no_node);
    try self.entered_bodies.resize(gpa, self.body_tree.bodies.items.len);
    @memset(self.entered_bodies.items, false);
}

fn record(self: *EmissionOrder, inst: Air.Inst.Index) Zcu.SemaError!void {
    // A second claimant would put two nodes in `order` while `pos_of` kept only the last one,
    // leaving the graph to walk positions the instruction no longer names.
    self.pos_of.setOnce(inst, @intCast(self.order.items.len), "pos_of");
    try self.order.append(self.gpa, inst);
    if (AirView.tagOf(self.sema, inst) == .br) {
        const target = AirView.dataOf(self.sema, inst).br.block_inst;
        if (TagSets.isContainer(AirView.tagOf(self.sema, target))) {
            const entry = try self.branches_of.getOrPut(self.gpa, target);
            if (!entry.found_existing) entry.value_ptr.* = .empty;
            try entry.value_ptr.append(self.gpa, inst);
        }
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
    try self.record(inst);
    // A member has at most one successor in its own body; a second link would make the chain
    // depend on which covering walk arrived last.
    if (previous.*) |before| self.next_in_body.setOnce(before, node, "next_in_body");
    alwaysAssert(body_id < self.first_of.items.len, "the emission order recorded into an unknown body", .{});
    if (self.first_of.items[body_id] == no_node) self.first_of.items[body_id] = node;
    try self.body_of_node.append(self.gpa, body_id);
    previous.* = inst;
}

/// Record one body's members in emission order, descending into the children the emitter descends
/// into. `entered_bodies` records entry, not completion: the cleanup walk covers bodies an earlier
/// walk already entered, so the guard keeps one body's members from being recorded twice. A failed
/// recording is not retried -- `build` returns on the first failure -- so the flag is never read
/// after an incomplete descent. Null means this body and its children were recorded. A failure
/// carries the body that found it and, when the read came from an instruction, that instruction.
fn recordBody(self: *EmissionOrder, body_id: u32) Zcu.SemaError!?RecordFailure {
    alwaysAssert(body_id < self.entered_bodies.items.len, "emission order entered an unknown body: body={d} len={d}", .{
        body_id, self.entered_bodies.items.len,
    });
    if (self.entered_bodies.items[body_id]) return null;
    self.entered_bodies.items[body_id] = true;
    const members = BodyTree.bodyRefById(self.sema, self.body_tree, body_id) orelse return .{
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
        // this walk without an arm here -- the two tables cannot disagree about the set.
        if (TagSets.isSuspendPoint(AirView.tagOf(self.sema, inst))) {
            try self.recordMember(body_id, inst, &previous);
            try self.suspend_points.append(self.gpa, inst);
            continue;
        }
        switch (AirView.tagOf(self.sema, inst)) {
            .block => {
                try self.recordMember(body_id, inst, &previous);
                const child = self.body_tree.childBodyId(inst, .block_body, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                if (try self.recordBody(child)) |failure| return failure;
            },
            .dbg_inline_block => {
                // An inlined call is a block whose body carries the inline debug scope: lay
                // the body down here and let it hand control back through the same join.
                try self.recordMember(body_id, inst, &previous);
                const child = self.body_tree.childBodyId(inst, .inline_body, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                if (try self.recordBody(child)) |failure| return failure;
            },
            .loop => {
                try self.recordMember(body_id, inst, &previous);
                const child = self.body_tree.childBodyId(inst, .loop_body, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                if (try self.recordBody(child)) |failure| return failure;
            },
            .cond_br => {
                try self.recordMember(body_id, inst, &previous);
                const then_id = self.body_tree.childBodyId(inst, .then_body, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                const else_id = self.body_tree.childBodyId(inst, .else_body, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                if (try self.recordBody(then_id)) |failure| return failure;
                if (try self.recordBody(else_id)) |failure| return failure;
            },
            .switch_br, .loop_switch_br => {
                AirView.assertSwitchPayloadFits(self.sema, inst);
                try self.recordMember(body_id, inst, &previous);
                // Name the view: it copies the extra table's pointer and length, so the window it
                // is good for ends at the next append (the trap `writeSwitchBody` documents).
                // Recording appends nothing: it writes into this order's own lists, so the case
                // slices stay borrowed from a store that does not move.
                const view = AirView.of(self.sema);
                const unwrapped = view.unwrapSwitch(inst);
                var case_iter = unwrapped.iterateCases();
                while (case_iter.next()) |switch_case| {
                    const case_body = self.body_tree.childBodyId(inst, .case_body, .{ .case_idx = switch_case.idx }) orelse return .{
                        .body_id = body_id,
                        .inst = inst,
                        .reason = .child_body,
                    };
                    if (try self.recordBody(case_body)) |failure| return failure;
                }
                const else_body = self.body_tree.childBodyId(inst, .switch_else_body, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                if (try self.recordBody(else_body)) |failure| return failure;
            },
            .@"try", .try_cold, .try_ptr, .try_ptr_cold => {
                // The instruction was taken apart, so what gets recorded is the pair that stands
                // in its place; the error path is a body like any other and the
                // suspend points inside it are recorded in emission order like any other.
                const lowered = self.lowered_try_of.get(inst) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .lowered_try,
                };
                try self.recordMember(body_id, lowered.flag_inst, &previous);
                try self.recordMember(body_id, lowered.payload_inst, &previous);
                const child = self.body_tree.childBodyId(inst, .try_body, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                if (try self.recordBody(child)) |failure| return failure;
            },
            else => {
                if (TagSets.isContainer(AirView.tagOf(self.sema, inst))) return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .unhandled_container,
                };
                try self.recordMember(body_id, inst, &previous);
            },
        }
    }
    return null;
}

/// Map each lowered-try stand-in to the body that owns the original try. The body tree was built
/// before `lowerTries` appended the stand-ins, so `body_tree.body_of` cannot answer for them; the
/// try pair names the original instruction, whose body is already known. Filling the table once
/// lets the prologue ask a direct question instead of walking every try for every reader.
fn recordStandInBodies(self: *EmissionOrder) void {
    var try_it = self.lowered_try_of.iterator();
    while (try_it.next()) |entry| {
        const body_id = self.body_tree.body_of.get(entry.key_ptr.*) orelse
            abortCompilation("a lowered try has no owning body: inst={d}", .{@intFromEnum(entry.key_ptr.*)});
        for ([_]Air.Inst.Index{ entry.value_ptr.flag_inst, entry.value_ptr.payload_inst }) |stand_in| {
            self.stand_in_body_of.setOnce(stand_in, body_id, "stand_in_body_of");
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
/// value that does not get its slot. The other is `missed_refs`, the per-instruction flags
/// `scanMissedRefs` recorded at plan audit: a flagged instruction names a reference its payload holds
/// and the walk does not report, so its edges are short for the same reason. `scanMissedRefs` only
/// records flags; `checkPlan` does not consume them, so this is the first refusal on the normal path.
/// `EmittedBody.check` and `AirChecks.checkLowered` ask the same question again on the finished body,
/// but placement has already read this index by then, so those later checks are not a substitute.
/// A failed allocation is neither: `walk` carries it out as `error.OutOfMemory` before `ok` is read,
/// so it never reaches the wording above.
fn buildUsersIndex(
    self: *EmissionOrder,
    missed_refs: []const bool,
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
        if (inst_idx < missed_refs.len and missed_refs[inst_idx]) {
            return sink.refuse(FailureChannel.emittedBodyFailure(.missed_ref, "use_tag={s} use_inst={d}", .{
                @tagName(AirView.tagOf(sema, user)), inst_idx,
            }));
        }
        collected.clearRetainingCapacity();
        const outcome = try Operands.walk(&walker, user, .{ .collect = &collected });
        if (!outcome.ok) {
            log.debug("walk-unmodeled: use_inst={d}", .{inst_idx});
            return sink.refuse(FailureChannel.instructionFailure("operand-walk", AirView.tagOf(sema, user)));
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
    var order: EmissionOrder = .{
        .sema = undefined,
        .body_tree = undefined,
        .gpa = gpa,
        .lowered_try_of = undefined,
    };
    defer order.deinit();
    try order.first_of.appendSlice(gpa, &.{ 0, no_node, 5 });
    try order.entered_bodies.appendSlice(gpa, &.{ true, true, false });
    try std.testing.expectEqual(@as(?u32, 0), order.bodyEntry(0));
    // An entered body with no member is an empty arm: its container falls through to the join.
    try std.testing.expectEqual(@as(?u32, no_node), order.bodyEntry(1));
    // A body in the table the walk never visited is not empty, it is unreadable: the tables were
    // sized by the same preparation, so this is a recording drift the caller names in a refusal.
    try std.testing.expectEqual(@as(?u32, null), order.bodyEntry(2));
    try std.testing.expectEqual(@as(?u32, null), order.bodyEntry(3));
    try std.testing.expectEqual(@as(?u32, no_node), order.bodyEntry(no_body));
}
