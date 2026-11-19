//! Emission order in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Emission order
// ==== Emission order ====
const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");

const BodyTree = @import("./BodyTree.zig");
const FlatPlan = @import("./FlatPlan.zig");
const LoweredTry = @import("./FlatPlan.zig").LoweredTry;
const InstTable = @import("./BodyTree.zig").InstTable;
const UsersIndex = @import("./BodyTree.zig").UsersIndex;
const airViewOf = @import("./air_view.zig").airViewOf;
const alwaysAssert = @import("./failure.zig").alwaysAssert;
const bodyRefById = @import("./BodyTree.zig").bodyRefById;
const dataOf = @import("./air_view.zig").dataOf;
const isContainerTag = @import("./TagSets.zig").isContainerTag;
const tagOf = @import("./air_view.zig").tagOf;

/// Node id that names no instruction: control leaves the function here (a return, a trap), or a
/// body has no member to enter. Carried as a value rather than an optional so the control-flow graph
/// can store one id per node without a second representation of "absent".
pub const no_node = std.math.maxInt(u32);

/// The emitted body's emission order, and the tables keyed by it. Once the structured control flow
/// is flattened, the order in which the emitter lays its members down is the only order in which a
/// definition dominates its uses: a container's child bodies come before the member that follows it.
/// The cross-suspend analysis needs that order before the frame exists, so the order is recorded
/// separately from the emitter and the recording must descend into exactly the tags the emitter
/// descends into.
///
/// A node id is an index into `order`, so it is also the instruction's emission position. Every
/// table here is a function of that one order: the membership chain the graph walks, the suspend
/// points it numbers, the position test that answers "laid down", and the two reverse indexes
/// (readers of a definition, branches that target a container). They live together because each is
/// meaningless without the order and each consumer already holds the order; `users` is filled later
/// by `buildUsersIndex`, but it is keyed by this order, not by a plan built on top of it.
///
/// A tag that owns a body or changes control flow must be recorded here and in the emitter's
/// matching arm in the same change: `first_of`, `next_in_body` and `body_of_node` are what the graph
/// reads, and a tag the recording does not reach is a path no later fallback can recover. A new
/// suspend point is recorded in `order` and `suspend_points` here and given its continuation by the
/// plan; the graph numbers it from those two tables. The container and operand-walk gates compare
/// the descents; they do not infer it from this comment.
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
/// as its target has no edge there; `valueContainerReadsStayInSegment` needs those deliveries.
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
/// Whether `recordBody` already recorded a body. The cleanup walk starts from the first cleanup body and
/// covers everything after it, which includes the bodies its recursive walk already entered, so
/// without this guard one body's members are recorded once per covering walk.
recorded_bodies: std.ArrayListUnmanaged(bool) = .empty,

pub fn deinit(self: *EmissionOrder) void {
    self.order.deinit(self.gpa);
    self.suspend_points.deinit(self.gpa);
    self.pos_of.deinit(self.gpa);
    self.users.deinit(self.gpa);
    var br_it = self.branches_of.valueIterator();
    while (br_it.next()) |list| list.deinit(self.gpa);
    self.branches_of.deinit(self.gpa);
    self.first_of.deinit(self.gpa);
    self.next_in_body.deinit(self.gpa);
    self.body_of_node.deinit(self.gpa);
    self.recorded_bodies.deinit(self.gpa);
}

fn record(self: *EmissionOrder, inst: Air.Inst.Index) Zcu.SemaError!void {
    self.pos_of.set(inst, @intCast(self.order.items.len));
    try self.order.append(self.gpa, inst);
    if (tagOf(self.sema, inst) == .br) {
        const target = dataOf(self.sema, inst).br.block_inst;
        if (isContainerTag(tagOf(self.sema, target))) {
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
    if (previous.*) |before| self.next_in_body.set(before, node);
    alwaysAssert(body_id < self.first_of.items.len, "the emission order recorded into an unknown body", .{});
    if (self.first_of.items[body_id] == no_node) self.first_of.items[body_id] = node;
    try self.body_of_node.append(self.gpa, body_id);
    previous.* = inst;
}

/// Record one body's members in emission order, descending into the children the emitter descends
/// into. `recorded_bodies` memoizes the descent: the cleanup walk covers bodies an earlier walk
/// already entered, and the guard is what keeps one body's members from being recorded twice.
/// False when the body tree cannot name this body's members or one of its child bodies; the
/// caller reports either as a decode failure.
pub fn recordBody(self: *EmissionOrder, body_id: u32) Zcu.SemaError!bool {
    if (self.recorded_bodies.items[body_id]) return true;
    self.recorded_bodies.items[body_id] = true;
    const members = bodyRefById(self.sema, self.body_tree, body_id) orelse return false;
    // The member chain of this body, carried across the recursion so a container's successor is
    // the member that follows it rather than the first instruction of the body it owns.
    var previous: ?Air.Inst.Index = null;
    var cursor = members.cursor();
    while (cursor.next()) |inst| {
        switch (tagOf(self.sema, inst)) {
            .z_yield => {
                try self.recordMember(body_id, inst, &previous);
                try self.suspend_points.append(self.gpa, inst);
            },
            .z_call => {
                try self.recordMember(body_id, inst, &previous);
                try self.suspend_points.append(self.gpa, inst);
            },
            .block => {
                try self.recordMember(body_id, inst, &previous);
                const child = self.body_tree.childBodyId(inst, .block_body, .none) orelse return false;
                if (!try self.recordBody(child)) return false;
            },
            .dbg_inline_block => {
                // An inlined call is a block whose body carries the inline debug scope: lay
                // the body down here and let it hand control back through the same join.
                try self.recordMember(body_id, inst, &previous);
                const child = self.body_tree.childBodyId(inst, .inline_body, .none) orelse return false;
                if (!try self.recordBody(child)) return false;
            },
            .loop => {
                try self.recordMember(body_id, inst, &previous);
                const child = self.body_tree.childBodyId(inst, .loop_body, .none) orelse return false;
                if (!try self.recordBody(child)) return false;
            },
            .cond_br => {
                try self.recordMember(body_id, inst, &previous);
                const then_id = self.body_tree.childBodyId(inst, .then_body, .none) orelse return false;
                const else_id = self.body_tree.childBodyId(inst, .else_body, .none) orelse return false;
                if (!try self.recordBody(then_id)) return false;
                if (!try self.recordBody(else_id)) return false;
            },
            .switch_br, .loop_switch_br => {
                try self.recordMember(body_id, inst, &previous);
                // Name the view: it copies the extra table's pointer and length, so the window it
                // is good for ends at the next append (the trap `writeSwitchBody` documents).
                // Recording appends nothing: it writes into this order's own lists, so the case
                // slices stay borrowed from a store that does not move.
                const view = airViewOf(self.sema);
                const unwrapped = view.unwrapSwitch(inst);
                var case_iter = unwrapped.iterateCases();
                while (case_iter.next()) |switch_case| {
                    const case_body = self.body_tree.childBodyId(inst, .case_body, .{ .case_idx = switch_case.idx }) orelse return false;
                    if (!try self.recordBody(case_body)) return false;
                }
                const else_body = self.body_tree.childBodyId(inst, .switch_else_body, .none) orelse return false;
                if (!try self.recordBody(else_body)) return false;
            },
            .@"try", .try_cold, .try_ptr, .try_ptr_cold => {
                // The instruction was taken apart, so what gets recorded is the pair that stands
                // in its place; the error path is a body like any other and the
                // suspend points inside it are recorded in emission order like any other.
                const lowered = self.lowered_try_of.get(inst) orelse return false;
                try self.recordMember(body_id, lowered.flag, &previous);
                try self.recordMember(body_id, lowered.payload, &previous);
                const child = self.body_tree.childBodyId(inst, .try_body, .none) orelse return false;
                if (!try self.recordBody(child)) return false;
            },
            else => {
                if (isContainerTag(tagOf(self.sema, inst))) return false;
                try self.recordMember(body_id, inst, &previous);
            },
        }
    }
    return true;
}
