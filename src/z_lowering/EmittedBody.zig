//! Emitted-body verification in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Emitted-body verification
// ==== Emitted-body verification ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const EmissionOrder = @import("./plans.zig").EmissionOrder;
const Failure = @import("./common.zig").Failure;
const FailureOr = @import("./common.zig").FailureOr;
const InstTable = @import("./BodyTree.zig").InstTable;
const LocalAddress = @import("./LocalAddress.zig").LocalAddress;
const RefReader = @import("./operand_walk.zig").RefReader;
const SlotLayout = @import("./SlotLayout.zig").SlotLayout;
const SuspensionGraph = @import("./SuspensionGraph.zig").SuspensionGraph;
const TaskHeadLayout = @import("./common.zig").TaskHeadLayout;
const abortCompilation = @import("./common.zig").abortCompilation;
const airViewOf = @import("./air_view.zig").airViewOf;
const dataOf = @import("./air_view.zig").dataOf;
const emittedBodyFailure = @import("./common.zig").emittedBodyFailure;
const instructionFailure = @import("./common.zig").instructionFailure;
const log = @import("./common.zig").log;
const tagOf = @import("./air_view.zig").tagOf;
const walkInstruction = @import("./plan_build.zig").walkInstruction;
/// Collect the blocks a flat block hands control to: the label a `z_br` names, both labels of a
/// `z_cond_br`, the case targets of the entry dispatch, or simply the next block when the block
/// runs off its end.
///
/// The scan never meets a source branch, because the emitter rewrites every one of them: a `br` and
/// a `repeat` become a `z_br` at emission, and a `switch_dispatch` becomes a store plus a jump. A
/// source control-flow tag arriving here would mean the body does not match what this graph
/// assumes, and the fallthrough below is the only answer the scan gives without asking -- which is
/// what makes that rewrite a precondition rather than an optimisation.
pub fn collectBlockTargets(
    sema: *const Sema,
    body: []const Air.Inst.Index,
    starts: []const u32,
    label_block: *const std.AutoHashMapUnmanaged(u32, u32),
    block: u32,
    gpa: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u32),
) !void {
    const lo: usize = starts[block];
    const hi: usize = if (block + 1 < starts.len) starts[block + 1] else body.len;
    // No terminator: control runs into the block that follows. The last block runs off the end of
    // the function body, so it has no successor of its own.
    const fallthrough_block: ?u32 = if (block + 1 < starts.len) block + 1 else null;
    return collectBodyTargets(sema, body[lo..hi], airViewOf(sema), label_block, gpa, out, fallthrough_block);
}
/// Collect the blocks of one laid-down instruction list: the label a `z_br` names, both labels of a
/// `z_cond_br`, the case targets of a switch, or `fallthrough_block` when the list runs off its end
/// without a terminator.
///
/// The flat-body scan and the switch-arm scan ask the same question of the same shapes; the only
/// difference is what follows the list, which the caller names. A switch's case body lives in
/// `air_extra` rather than the flat body, and control leaving it continues inside the switch, so it
/// has no successor of its own (`fallthrough_block = null`). One scan also keeps the two callers
/// from disagreeing about which tags are terminators or about the source-branch precondition below.
pub fn collectBodyTargets(
    sema: *const Sema,
    members: []const Air.Inst.Index,
    view: Air,
    label_block: *const std.AutoHashMapUnmanaged(u32, u32),
    gpa: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u32),
    fallthrough_block: ?u32,
) !void {
    for (members) |inst| {
        const data = dataOf(sema, inst);
        switch (tagOf(sema, inst)) {
            .z_br => {
                const id = view.extraData(Air.ZBr, data.ty_pl.payload).data.id;
                return appendBranchTarget(label_block, id, gpa, out);
            },
            .z_cond_br => {
                const extra = view.extraData(Air.ZCondBr, data.pl_op.payload).data;
                try appendBranchTarget(label_block, extra.then_label, gpa, out);
                return appendBranchTarget(label_block, extra.else_label, gpa, out);
            },
            // A switch a laid-down body carries: the entry dispatch, or a user switch the emitter
            // kept as one. Its case bodies live in `air_extra` (one jump each), so the block scan
            // cannot see the branches inside them: without this edge the case paths leave the
            // graph, and a definition a case can bypass passes as a dominator.
            .switch_br, .loop_switch_br => {
                const unwrapped = view.unwrapSwitch(inst);
                var case_it = unwrapped.iterateCases();
                while (case_it.next()) |case| {
                    try collectBodyTargets(sema, case.body, view, label_block, gpa, out, null);
                }
                return collectBodyTargets(sema, case_it.elseBody(), view, label_block, gpa, out, null);
            },
            .ret, .ret_safe, .ret_load, .unreach, .trap => return,
            // The emitter rewrites every source branch: `br` and `repeat` become a `z_br`,
            // `cond_br` becomes a `z_cond_br`, and `switch_dispatch` becomes a store plus a jump.
            // One surviving here means the emitted body does not match what this graph assumes, and
            // the fallthrough would answer for it with an edge the body does not have.
            .br, .cond_br, .repeat, .switch_dispatch => abortCompilation(
                "an emitted body still carries the source control instruction {s}",
                .{@tagName(tagOf(sema, inst))},
            ),
            else => {},
        }
    }
    if (fallthrough_block) |next_block| try out.append(gpa, next_block);
}
/// Append the block a branch target names. Every id a laid-down body branches on is a label the
/// plan emitted, so a miss means the verifier's graph does not cover the body and the dominance
/// result would be a guess -- and a missing edge can only widen what looks dominating. Loud rather
/// than skipped: the check exists to fail before the backend does.
pub fn appendBranchTarget(
    label_block: *const std.AutoHashMapUnmanaged(u32, u32),
    id: u32,
    gpa: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u32),
) !void {
    const target = label_block.get(id) orelse abortCompilation("branch target without a label block", .{});
    try out.append(gpa, target);
}
/// Answers "is the definition this operand names visible at this use" for one laid-down body. A
/// definition is visible when its block dominates the use's block, or when it sits earlier in the
/// use's own block; labels are values only across blocks, so an earlier label in the same block
/// names no definition. Blocks no path from the entry reaches answer `true` for every definition
/// outside themselves -- what the reachability test that measured dominance block by block said
/// about them too, since a block nothing can reach falls out of the entry's paths either way.
pub const DefinitionVisibility = struct {
    sema: *const Sema,
    /// Laid-down position of every body instruction; anything else reads as absent.
    pos_of: *const InstTable,
    block_of_pos: []const u32,
    /// Dominator-tree preorder intervals (`dominatorIntervals`); an unreachable block keeps the
    /// sentinel, so no interval test can match it.
    enter: []const u32,
    exit: []const u32,
    reachable: *const std.DynamicBitSetUnmanaged,
    at_block: u32,
    at_pos: u32,

    pub fn contains(visibility: DefinitionVisibility, inst: Air.Inst.Index) bool {
        const pos = visibility.pos_of.get(inst) orelse return false;
        const def_block = visibility.block_of_pos[pos];
        if (def_block == visibility.at_block) {
            if (pos >= visibility.at_pos) return false;
            return tagOf(visibility.sema, inst) != .z_label;
        }
        if (!visibility.reachable.isSet(visibility.at_block)) return true;
        if (!visibility.reachable.isSet(def_block)) return false;
        return visibility.enter[def_block] <= visibility.enter[visibility.at_block] and
            visibility.exit[visibility.at_block] <= visibility.exit[def_block];
    }
};
/// Preorder intervals of the dominator tree over `block_count` blocks whose paths are
/// `edges[edge_start[block]..edge_start[block + 1]]`, plus the blocks the entry reaches. A
/// visibility question needs "does D dominate B", which the intervals answer as
/// `enter[D] <= enter[B] and exit[B] <= exit[D]`; the tree answers every candidate from the intervals.
/// A per-block reachability pass would rescan every block for every candidate dominator, which is
/// the cost the tree removes.
///
/// Immediate dominators follow Cooper/Harvey/Kennedy: walk the blocks in reverse postorder and
/// intersect the already settled predecessors of each one, repeating until nothing moves. The
/// emitted body is the pass's own output and can nest the same arm body twice, so the repetition is
/// what keeps the result independent of reducibility.
pub fn dominatorIntervals(
    gpa: std.mem.Allocator,
    block_count: u32,
    edges: []const u32,
    edge_start: []const u32,
    enter: []u32,
    exit: []u32,
) !std.DynamicBitSetUnmanaged {
    const unset: u32 = std.math.maxInt(u32);
    const count: usize = block_count;
    @memset(enter, unset);
    @memset(exit, unset);
    // Depth first from the entry: the postorder it leaves behind read backwards is the reverse
    // postorder the dominator walk wants, and the same walk marks every block the entry reaches.
    var reachable = try std.DynamicBitSetUnmanaged.initEmpty(gpa, count);
    errdefer reachable.deinit(gpa);
    const Frame = struct { block: u32, edge: u32 };
    var frames: std.ArrayListUnmanaged(Frame) = .empty;
    defer frames.deinit(gpa);
    const state = try gpa.alloc(u8, count);
    defer gpa.free(state);
    @memset(state, 0);
    const post = try gpa.alloc(u32, count);
    defer gpa.free(post);
    var post_len: usize = 0;
    state[0] = 1;
    reachable.set(0);
    try frames.append(gpa, .{ .block = 0, .edge = edge_start[0] });
    while (frames.items.len != 0) {
        const frame = &frames.items[frames.items.len - 1];
        const block = frame.block;
        if (frame.edge < edge_start[block + 1]) {
            const next = edges[frame.edge];
            frame.edge += 1;
            if (state[next] != 0) continue;
            state[next] = 1;
            reachable.set(next);
            try frames.append(gpa, .{ .block = next, .edge = edge_start[next] });
        } else {
            post[post_len] = block;
            post_len += 1;
            state[block] = 2;
            frames.items.len -= 1;
        }
    }
    // Predecessors, because an immediate dominator intersects the settled ones.
    const pred_start = try gpa.alloc(u32, count + 1);
    defer gpa.free(pred_start);
    @memset(pred_start, 0);
    for (edges) |target| pred_start[target + 1] += 1;
    for (1..count + 1) |at| pred_start[at] += pred_start[at - 1];
    const preds = try gpa.alloc(u32, edges.len);
    defer gpa.free(preds);
    const cursor = try gpa.alloc(u32, count);
    defer gpa.free(cursor);
    @memcpy(cursor, pred_start[0..count]);
    for (0..count) |block| {
        for (edges[edge_start[block]..edge_start[block + 1]]) |target| {
            preds[cursor[target]] = @intCast(block);
            cursor[target] += 1;
        }
    }
    const idom = try gpa.alloc(u32, count);
    defer gpa.free(idom);
    @memset(idom, unset);
    idom[0] = 0;
    const rpo_index = try gpa.alloc(u32, count);
    defer gpa.free(rpo_index);
    for (0..post_len) |at| rpo_index[post[post_len - 1 - at]] = @intCast(at);
    var settled = false;
    while (!settled) {
        settled = true;
        // The first position in the reverse postorder is the entry, whose dominator it is by
        // definition; the walk starts one past it.
        var at = post_len - 1;
        while (at > 0) {
            at -= 1;
            const block = post[at];
            var new_idom = unset;
            for (preds[pred_start[block]..pred_start[block + 1]]) |pred| {
                // A back edge into the block names no path the other predecessors do not already
                // name, and the dominator it would read is the one being computed here.
                if (pred == block) continue;
                if (idom[pred] == unset) continue;
                new_idom = if (new_idom == unset)
                    pred
                else
                    intersectDominators(pred, new_idom, idom, rpo_index);
            }
            if (new_idom == unset) continue;
            if (idom[block] == new_idom) continue;
            idom[block] = new_idom;
            settled = false;
        }
    }
    // Children of the tree, then one walk handing every block the interval its subtree covers.
    const child_start = try gpa.alloc(u32, count + 1);
    defer gpa.free(child_start);
    @memset(child_start, 0);
    for (1..count) |block| {
        if (idom[block] == unset) continue;
        child_start[idom[block] + 1] += 1;
    }
    for (1..count + 1) |at| child_start[at] += child_start[at - 1];
    const children = try gpa.alloc(u32, child_start[count]);
    defer gpa.free(children);
    @memcpy(cursor, child_start[0..count]);
    for (1..count) |block| {
        if (idom[block] == unset) continue;
        children[cursor[idom[block]]] = @intCast(block);
        cursor[idom[block]] += 1;
    }
    var timer: u32 = 0;
    enter[0] = timer;
    timer += 1;
    try frames.append(gpa, .{ .block = 0, .edge = child_start[0] });
    while (frames.items.len != 0) {
        const frame = &frames.items[frames.items.len - 1];
        const block = frame.block;
        if (frame.edge < child_start[block + 1]) {
            const next = children[frame.edge];
            frame.edge += 1;
            enter[next] = timer;
            timer += 1;
            try frames.append(gpa, .{ .block = next, .edge = child_start[next] });
        } else {
            exit[block] = timer - 1;
            frames.items.len -= 1;
        }
    }
    return reachable;
}
/// Lowest common ancestor of two blocks in the dominator tree built so far: climb the deeper one
/// until both sit on the same branch. Both arguments must already have an immediate dominator.
pub fn intersectDominators(a_in: u32, b_in: u32, idom: []const u32, rpo_index: []const u32) u32 {
    var a = a_in;
    var b = b_in;
    while (a != b) {
        while (rpo_index[a] > rpo_index[b]) a = idom[a];
        while (rpo_index[b] > rpo_index[a]) b = idom[b];
    }
    return a;
}
test "the dominator intervals answer dominance over a diamond" {
    const gpa = std.testing.allocator;
    // The visibility test asks `enter[D] <= enter[B] and exit[B] <= exit[D]`, so the answer is checked
    // through that relation rather than through the numbering the walk happens to produce.
    const Dom = struct {
        fn holds(enter: []const u32, exit: []const u32, dominator: u32, block: u32) bool {
            return enter[dominator] <= enter[block] and exit[block] <= exit[dominator];
        }
    };
    // 0 -> 1, 0 -> 2, 1 -> 3, 2 -> 3
    const edges = [_]u32{ 1, 2, 3, 3 };
    const edge_start = [_]u32{ 0, 2, 3, 4, 4 };
    var enter: [4]u32 = undefined;
    var exit: [4]u32 = undefined;
    var reachable = try dominatorIntervals(gpa, 4, &edges, &edge_start, &enter, &exit);
    defer reachable.deinit(gpa);
    for (0..4) |block| try std.testing.expect(reachable.isSet(block));
    // The entry dominates every block; neither arm dominates the join, and neither dominates the
    // other arm -- the two claims a one-pass walk over reverse postorder would also get right.
    for (0..4) |block| try std.testing.expect(Dom.holds(&enter, &exit, 0, @intCast(block)));
    try std.testing.expect(!Dom.holds(&enter, &exit, 1, 3));
    try std.testing.expect(!Dom.holds(&enter, &exit, 2, 3));
    try std.testing.expect(!Dom.holds(&enter, &exit, 1, 2));
    try std.testing.expect(!Dom.holds(&enter, &exit, 2, 1));
}
test "a back edge and a self loop leave the loop body under its header" {
    const gpa = std.testing.allocator;
    const Dom = struct {
        fn holds(enter: []const u32, exit: []const u32, dominator: u32, block: u32) bool {
            return enter[dominator] <= enter[block] and exit[block] <= exit[dominator];
        }
    };
    // 0 -> 1, 1 -> 2, 2 -> 1 (back edge), 2 -> 2 (self loop), 2 -> 3
    const edges = [_]u32{ 1, 2, 1, 2, 3 };
    const edge_start = [_]u32{ 0, 1, 2, 5, 5 };
    var enter: [4]u32 = undefined;
    var exit: [4]u32 = undefined;
    var reachable = try dominatorIntervals(gpa, 4, &edges, &edge_start, &enter, &exit);
    defer reachable.deinit(gpa);
    for (0..4) |block| try std.testing.expect(reachable.isSet(block));
    try std.testing.expect(Dom.holds(&enter, &exit, 0, 3));
    // The header dominates the body and everything the body reaches.
    try std.testing.expect(Dom.holds(&enter, &exit, 1, 2));
    try std.testing.expect(Dom.holds(&enter, &exit, 1, 3));
    // The body does not dominate the header: the entry reaches it without going through the body.
    try std.testing.expect(!Dom.holds(&enter, &exit, 2, 1));
}
test "an unreachable block keeps the sentinel so no interval test matches it" {
    const gpa = std.testing.allocator;
    // 0 -> 1; block 2 has no predecessor at all.
    const edges = [_]u32{1};
    const edge_start = [_]u32{ 0, 1, 1, 1 };
    var enter: [3]u32 = undefined;
    var exit: [3]u32 = undefined;
    var reachable = try dominatorIntervals(gpa, 3, &edges, &edge_start, &enter, &exit);
    defer reachable.deinit(gpa);
    try std.testing.expect(reachable.isSet(0));
    try std.testing.expect(reachable.isSet(1));
    try std.testing.expect(!reachable.isSet(2));
    try std.testing.expectEqual(std.math.maxInt(u32), enter[2]);
    try std.testing.expectEqual(std.math.maxInt(u32), exit[2]);
    // `DefinitionVisibility` consults `reachable` before the intervals, so the sentinel never decides a
    // question on its own; this pins that it cannot answer `true` by accident either way.
    try std.testing.expect(!(enter[2] <= enter[1] and exit[1] <= exit[2]));
    try std.testing.expect(!(enter[1] <= enter[2] and exit[2] <= exit[1]));
}
/// One emitted body and the material every check below reads: the body slice, the frame base and
/// result pointer the slot-alignment rule needs, the two shared-exit labels, the operand-walk miss
/// flags, and the allocator. Grouping them keeps each check from carrying eight positional values.
pub const EmittedBody = @This();
sema: *Sema,
body: []const Air.Inst.Index,
frame_base: Air.Inst.Index,
result_ptr: ?Air.Inst.Index,
done_label: u32,
yield_label: u32,
missed_refs: []const bool,
gpa: std.mem.Allocator,

/// Labels split the flat body into blocks: a label opens a block, and everything up to the next
/// label belongs to it. `block_of_pos` maps each position to its block; `label_block` keeps the
/// id-to-block map the branch walk reads.
pub const Blocks = struct {
    starts: std.ArrayListUnmanaged(u32) = .empty,
    block_of_pos: []u32 = &.{},
    label_block: std.AutoHashMapUnmanaged(u32, u32) = .empty,

    pub fn deinit(self: *Blocks, gpa: std.mem.Allocator) void {
        self.starts.deinit(gpa);
        gpa.free(self.block_of_pos);
        self.label_block.deinit(gpa);
        self.* = .{};
    }
};

pub fn check(self: *const EmittedBody) !FailureOr(void) {
    if (self.body.len == 0) return .{ .ok = {} };
    var blocks = switch (try self.buildBlocks()) {
        .ok => |blocks| blocks,
        .failure => |failure| return .{ .failure = failure },
    };
    defer blocks.deinit(self.gpa);
    if ((try self.checkExitPair()).failureOrNull()) |failure| return .{ .failure = failure };
    var pos_of = switch (try self.buildDefinitions()) {
        .ok => |pos_of| pos_of,
        .failure => |failure| return .{ .failure = failure },
    };
    defer pos_of.deinit(self.gpa);
    if ((try self.checkAlignment()).failureOrNull()) |failure| return .{ .failure = failure };
    return self.checkVisibility(&blocks, &pos_of);
}

pub fn buildBlocks(self: *const EmittedBody) !FailureOr(Blocks) {
    var blocks = Blocks{};
    errdefer blocks.deinit(self.gpa);
    blocks.block_of_pos = try self.gpa.alloc(u32, self.body.len);
    const view = airViewOf(self.sema);
    // A label opens a block; everything up to the next label belongs to it.
    try blocks.starts.append(self.gpa, 0);
    for (self.body, 0..) |inst, pos| {
        const tag = tagOf(self.sema, inst);
        if (tag == .z_label and pos != 0) try blocks.starts.append(self.gpa, @intCast(pos));
        const block: u32 = @intCast(blocks.starts.items.len - 1);
        blocks.block_of_pos[pos] = block;
        if (tag == .z_label) {
            const id = view.extraData(Air.ZLabel, dataOf(self.sema, inst).ty_pl.payload).data.id;
            // Two labels sharing one id would have the second silently replace the first, and every
            // branch naming that id would reach the wrong block, with the dominance answers that
            // block produces following it. Ids come from a single counter, so a repeat says the
            // pass's counter disagrees with the body it emitted: the commit gate refuses it as an
            // internal check, the same channel as the duplicate instruction it looks for.
            const entry = try blocks.label_block.getOrPut(self.gpa, id);
            if (entry.found_existing) {
                blocks.deinit(self.gpa);
                return .{ .failure = emittedBodyFailure(.label_id_duplicate, "label_id={d}", .{id}) };
            }
            entry.value_ptr.* = block;
        }
    }
    return .{ .ok = blocks };
}

pub fn checkExitPair(self: *const EmittedBody) !FailureOr(void) {
    const view = airViewOf(self.sema);
    // The shared-exit premise every rule below relies on: a lowered body has exactly two native
    // returns, one immediately after the done label and one immediately after the yield label.
    // Every source return is rewritten to `z_br done` and every suspension to `z_br yield`, so a
    // third native return (or a return under another label) means the emitter grew a path that
    // leaves the shared pair -- exactly the shape the cancel-guard elision assumes does not exist.
    var native_ret_positions: [2]usize = undefined;
    var native_ret_count: usize = 0;
    var done_pos: ?usize = null;
    var yield_pos: ?usize = null;
    for (self.body, 0..) |inst, pos| {
        switch (tagOf(self.sema, inst)) {
            .ret, .ret_safe, .ret_load => {
                if (native_ret_count < native_ret_positions.len) native_ret_positions[native_ret_count] = pos;
                native_ret_count += 1;
            },
            .z_label => {
                const id = view.extraData(Air.ZLabel, dataOf(self.sema, inst).ty_pl.payload).data.id;
                if (id == self.done_label) done_pos = pos;
                if (id == self.yield_label) yield_pos = pos;
            },
            else => {},
        }
    }
    if (native_ret_count != 2) {
        return .{ .failure = emittedBodyFailure(.exit_pair, "native_ret={d}", .{native_ret_count}) };
    }
    const done_at = done_pos orelse
        return .{ .failure = emittedBodyFailure(.exit_pair, "done_label={d} absent", .{self.done_label}) };
    const yield_at = yield_pos orelse
        return .{ .failure = emittedBodyFailure(.exit_pair, "yield_label={d} absent", .{self.yield_label}) };
    // The equality tests below index the instruction after each terminal label. State the bounds
    // first so the index is proved safe before the structural comparison reads it; a label at the
    // end of the body is a malformed emitted body, not a reason to trust the following test.
    if (done_at + 1 >= self.body.len or yield_at + 1 >= self.body.len) {
        return .{ .failure = emittedBodyFailure(
            .exit_pair,
            "done_label={d} yield_label={d} body_len={d}",
            .{ done_at, yield_at, self.body.len },
        ) };
    }
    if (native_ret_positions[0] != done_at + 1 or
        tagOf(self.sema, self.body[done_at + 1]) != .ret or
        native_ret_positions[1] != yield_at + 1 or
        tagOf(self.sema, self.body[yield_at + 1]) != .ret)
    {
        return .{ .failure = emittedBodyFailure(
            .exit_pair,
            "done_label={d} yield_label={d} ret_pos={d},{d}",
            .{ done_at, yield_at, native_ret_positions[0], native_ret_positions[1] },
        ) };
    }
    return .{ .ok = {} };
}

pub fn buildDefinitions(self: *const EmittedBody) !FailureOr(InstTable) {
    // Every instruction is laid down once: a second copy would hand the backend two definitions
    // of one value, and its uses would follow whichever copy came first. Positions come along
    // because the visibility test below needs a definition's block and its order.
    var pos_of: InstTable = .{};
    errdefer pos_of.deinit(self.gpa);
    try pos_of.reset(self.gpa, @intCast(self.sema.air_instructions.len));
    for (self.body, 0..) |inst, pos| {
        if (pos_of.contains(inst)) {
            pos_of.deinit(self.gpa);
            return .{ .failure = emittedBodyFailure(.duplicate, "use_tag={s}", .{@tagName(tagOf(self.sema, inst))}) };
        }
        pos_of.set(inst, @intCast(pos));
    }
    return .{ .ok = pos_of };
}

pub fn checkAlignment(self: *const EmittedBody) !FailureOr(void) {
    // The slot pointers may not claim more alignment than the frame guarantees: an aligned claim
    // is a lie LLVM acts on, and for a `@Vector` slot it becomes an aligned move that faults as
    // soon as the buffer lands low. The rule and its stop condition are in `checkSlotAlign`.
    return checkSlotAlign(self.sema, self.body, self.frame_base, self.result_ptr);
}

pub fn checkVisibility(self: *const EmittedBody, blocks: *const Blocks, pos_of: *const InstTable) !FailureOr(void) {
    const block_count: u32 = @intCast(blocks.starts.items.len);
    // Roads between blocks, built once. The visibility test below asks about a use's block and a
    // definition's block for every operand it walks, and rescanning a block per question is what
    // made this check quadratic in the instruction count.
    var edges: std.ArrayListUnmanaged(u32) = .empty;
    defer edges.deinit(self.gpa);
    var dispatched: std.ArrayListUnmanaged(u32) = .empty;
    defer dispatched.deinit(self.gpa);
    const edge_start = try self.gpa.alloc(u32, @as(usize, block_count) + 1);
    defer self.gpa.free(edge_start);
    for (0..block_count) |block| {
        edge_start[block] = @intCast(edges.items.len);
        try collectBlockTargets(self.sema, self.body, blocks.starts.items, &blocks.label_block, @intCast(block), self.gpa, &edges);
    }
    edge_start[block_count] = @intCast(edges.items.len);
    const enter = try self.gpa.alloc(u32, block_count);
    defer self.gpa.free(enter);
    const exit = try self.gpa.alloc(u32, block_count);
    defer self.gpa.free(exit);
    var reachable = try dominatorIntervals(self.gpa, block_count, edges.items, edge_start, enter, exit);
    defer reachable.deinit(self.gpa);
    // Walk every block with the definitions visible at each instruction: the ones in blocks that
    // dominate it, plus the ones already laid down in the block itself. Each block hands the walk
    // its own range, so a use is answered from dominance plus block-local order, not from a
    // materialized set of definitions.
    var walker = RefReader{ .sema = self.sema };
    for (0..block_count) |block| {
        const lo: usize = blocks.starts.items[block];
        const hi: usize = if (block + 1 < block_count) blocks.starts.items[block + 1] else self.body.len;
        var visibility = DefinitionVisibility{
            .sema = self.sema,
            .pos_of = pos_of,
            .block_of_pos = blocks.block_of_pos,
            .enter = enter,
            .exit = exit,
            .reachable = &reachable,
            .at_block = @intCast(block),
            .at_pos = @intCast(lo),
        };
        var pos = lo;
        while (pos < hi) : (pos += 1) {
            const inst = self.body[pos];
            const inst_idx = @intFromEnum(inst);
            // A flagged instruction names an operand the walk does not report, so the check below
            // would read a short operand list and pass on a shape it cannot see.
            if (inst_idx < self.missed_refs.len and self.missed_refs[inst_idx]) {
                return .{ .failure = emittedBodyFailure(.missed_ref, "use_tag={s} use_inst={d} pos={d}", .{
                    @tagName(tagOf(self.sema, inst)), inst_idx, pos,
                }) };
            }
            visibility.at_pos = @intCast(pos);
            const result = try walker.visit(inst, .{ .check = .{ .visibility = &visibility } });
            if (!result.ok) {
                return .{ .failure = try self.explainInvisibleOperand(&walker, &visibility, pos_of, blocks, block, pos, inst) };
            }
        }
    }
    return .{ .ok = {} };
}

/// Explain a failed visibility walk. The walk answered "no" for one of two different reasons,
/// and the message says which. An operand the emitter laid down before its definition means the
/// pass wrote a body it cannot justify; a tag the walk cannot decode at all is a shape it refuses
/// rather than a body it produced. The scan runs first because finding the operand is what tells
/// the two apart, and the message that names the wrong one sends the reader looking for a missing
/// feature instead of a misordered body.
pub fn explainInvisibleOperand(
    self: *const EmittedBody,
    walker: *RefReader,
    visibility: *const DefinitionVisibility,
    pos_of: *const InstTable,
    blocks: *const Blocks,
    block: usize,
    pos: usize,
    inst: Air.Inst.Index,
) !Failure {
    var invisible = false;
    for (0..self.sema.air_instructions.len) |candidate_usize| {
        const candidate: Air.Inst.Index = @enumFromInt(candidate_usize);
        if (visibility.contains(candidate)) continue;
        const hit = try walker.visit(inst, .{ .find = candidate });
        if (!hit.found) continue;
        invisible = true;
        log.debug("verify-operand: candidate_inst={d} candidate_tag={s} use_tag={s} use_pos={d}", .{
            candidate_usize, @tagName(tagOf(self.sema, candidate)), @tagName(tagOf(self.sema, inst)), pos,
        });
        // A store names two operands and the walker may read only one of them, so the shape it was
        // handed has to be on the record: a low AIR index is a source instruction, one past the end
        // of the body at plan time is material the pass built that captured an operand before the
        // redirect ran.
        switch (tagOf(self.sema, inst)) {
            .store, .store_safe => {
                const bin = dataOf(self.sema, inst).bin_op;
                log.debug("verify-store: inst={d} air_len={d} ptr_tag={s} value_tag={s}", .{
                    @intFromEnum(inst),
                    self.sema.air_instructions.len,
                    if (bin.lhs.toIndex()) |idx| @tagName(tagOf(self.sema, idx)) else "const",
                    if (bin.rhs.toIndex()) |idx| @tagName(tagOf(self.sema, idx)) else "const",
                });
            },
            else => {},
        }
        const def = pos_of.get(candidate);
        const def_pos: u32 = def orelse @intCast(self.body.len);
        const def_block: u32 = if (def) |at| blocks.block_of_pos[at] else std.math.maxInt(u32);
        log.debug("verify-dominance: def_pos={d} use_pos={d} def_block={d} use_block={d}", .{
            def_pos, pos, def_block, block,
        });
        break;
    }
    if (invisible) {
        return emittedBodyFailure(.dominance, "use_tag={s} block={d}", .{
            @tagName(tagOf(self.sema, inst)), block,
        });
    }
    // No operand explains it, so the tag itself is what the walk cannot decode.
    return instructionFailure("operand-walk", tagOf(self.sema, inst));
}
/// Check one emitted flat body before the pass commits it: every instruction lands exactly once,
/// every instruction an operand names is already defined on every path that reaches the use, and
/// no slot pointer the body dereferences claims more alignment than its storage actually has.
/// The backend reports a broken module without naming the body; failing here keeps the failure
/// inside the pass, where the returned failure is the report. An instruction the operand walk
/// cannot answer for carries a shape failure (`instruction`), so the wording names the construct
/// instead of the stage that noticed it.
///
/// A program shape never panics here.
pub fn checkEmittedBody(
    sema: *Sema,
    body: []const Air.Inst.Index,
    frame_base: Air.Inst.Index,
    result_ptr_inst: ?Air.Inst.Index,
    done_label: u32,
    yield_label: u32,
    missed_refs: []const bool,
    gpa: std.mem.Allocator,
) !FailureOr(void) {
    const emitted = EmittedBody{
        .sema = sema,
        .body = body,
        .frame_base = frame_base,
        .result_ptr = result_ptr_inst,
        .done_label = done_label,
        .yield_label = yield_label,
        .missed_refs = missed_refs,
        .gpa = gpa,
    };
    return emitted.check();
}
/// Assert the stack-local placement on the body the backend will see.
///
/// The decision runs on the plan that exists before `expandSpawn` splices the spawn prologue and
/// before the emitter appends its own stores and loads; both can name a stack local's `alloc`
/// through an instruction `classify` never saw. The pass produced both sides, so a violation is an
/// internal invariant, not a program shape: it aborts through `abortCompilation` instead of
/// returning a `Failure`, because a refusal would read as an unsupported shape and send the reader
/// looking at their own program. The `SemaError` channel carries only the operand walk's allocation
/// failure -- a failed allocation is the environment's, not the program's.
///
/// A laid-down use is a node of the rebuilt emission order, so the same segment query the placement
/// used can be asked again on the final graph. A use the emitter appended has no node: every such
/// use the pass builds stores the address *value* (a spill store at the definition, or the spawn
/// prologue's copy into the child frame, which sits before the first call), so anything else is the
/// access this assertion exists to catch.
///
/// `checkEmittedBody`'s dominance test catches the same later-segment uses today: a continuation is
/// entered by the drive dispatch, not by the suspended block, so the `alloc`'s block cannot dominate
/// it. This assertion does not rely on that property -- it asks the placement's own criterion -- so a
/// change to how the emitter exposes a continuation cannot silently drop the guard.
pub fn assertLocalPlacements(
    sema: *Sema,
    body: []const Air.Inst.Index,
    layout: *const SlotLayout,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    gpa: std.mem.Allocator,
) Zcu.SemaError!void {
    if (layout.local_stack.count() == 0) return;
    var walker = RefReader{ .sema = sema };
    var collected: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer collected.deinit(gpa);
    for (body) |inst| {
        collected.clearRetainingCapacity();
        const outcome = try walkInstruction(&walker, inst, .{ .collect = &collected });
        if (!outcome.ok) abortCompilation(
            "the emitted body holds a tag the operand walk cannot read: tag={s}",
            .{@tagName(tagOf(sema, inst))},
        );
        for (collected.items) |operand| {
            if (!layout.local_stack.contains(operand)) continue;
            if (emission_order.pos_of.contains(inst)) {
                // An escaping use has no same-segment exception: the holder can read the address
                // after this drive, whatever segment the use itself runs in. The question is asked
                // of the tag alone, which is what makes the guard independent of the site: a plain
                // call is `escape` in the table, and the one call that is not an escape -- a spawn's
                // first drive -- has already been replaced by `expandSpawn` with the erased entry
                // call, whose operands are the task, the frame and the result location. So a call
                // left in this body is an ordinary one, and the table's answer covers it.
                const tag = tagOf(sema, inst);
                if (LocalAddress.escapesByTag(tag)) abortCompilation(
                    "a stack local is used by an escaping tag: local_inst={d} use={d} tag={s}",
                    .{ @intFromEnum(operand), @intFromEnum(inst), @tagName(tag) },
                );
                if (graph.crossesSuspend(&emission_order.pos_of, operand, inst)) abortCompilation(
                    "a stack local is used in a later segment: local_inst={d} use={d} tag={s}",
                    .{ @intFromEnum(operand), @intFromEnum(inst), @tagName(tag) },
                );
                continue;
            }
            switch (tagOf(sema, inst)) {
                .store, .store_safe => {
                    const bin = dataOf(sema, inst).bin_op;
                    // The appended stores the pass builds write the address *value* into a slot; a
                    // store whose destination is the stack local itself would be an access this
                    // check cannot classify (it has no graph node), so it is refused here too.
                    if (bin.lhs.toIndexAllowNone()) |lhs| {
                        if (lhs == operand) abortCompilation(
                            "a stack local's storage is a pass-appended store target: local_inst={d} store={d}",
                            .{ @intFromEnum(operand), @intFromEnum(inst) },
                        );
                    }
                    if (bin.rhs.toIndexAllowNone() == operand) continue;
                    abortCompilation(
                        "a stack local is a pass-appended store operand but not its value: local_inst={d} store={d}",
                        .{ @intFromEnum(operand), @intFromEnum(inst) },
                    );
                },
                else => abortCompilation(
                    "a stack local is used by a pass-appended tag: local_inst={d} use={d} tag={s}",
                    .{ @intFromEnum(operand), @intFromEnum(inst), @tagName(tagOf(sema, inst)) },
                ),
            }
        }
    }
}
/// Every pointer the pass takes out of the frame must claim exactly the alignment the frame
/// guarantees, and nothing more.
///
/// The layout side of the same promise is `FrameLayout.requireSlotAlign`: a slot whose declaration
/// asks for more than its type's alignment records that on the frame tuple's field metadata, which
/// is what lets the pointers here keep the natural type instead of encoding the demand twice.
///
/// The frame arrives as the byte slice `spawn_alloc` returned, and the result pointer a callee writes
/// through points into its caller's frame for the same reason. The frame base cast is not checked
/// itself, since nothing dereferences it: every field pointer taken from it is, which is how the
/// pass reaches its slots. The arm path casts the frame again per arm and is not covered here; it
/// takes the same pointer types from the same place. Keep the check: the allocation is requested
/// with the alignment of both halves and the frame offset is padded up to it, so a slot pointer
/// claiming anything the frame does not guarantee is a regression.
///
/// NOTE: the walk deliberately stops at the pointers the pass itself takes from the frame base.
/// Following it through user `bitcast`s would flag pointer types the program asked for, for locals
/// that live in the frame: a `*@Vector(4, u32)` from a promoted local claims the vector alignment
/// the source language promises, and that claim is true by construction -- the frame offset is
/// padded to the frame's alignment and the allocation base carries it. So the demand is the natural
/// type, which a byte-aligned placeholder no longer satisfies; a site that builds the placeholder
/// fails here rather than at the first misaligned access (`tests/vector-value-cross.zig`).
///
/// Returns a failure like `checkEmittedBody` when a frame-derived pointer carries the wrong
/// alignment.
pub fn checkSlotAlign(
    sema: *Sema,
    body: []const Air.Inst.Index,
    frame_base: Air.Inst.Index,
    result_ptr_inst: ?Air.Inst.Index,
) Zcu.SemaError!FailureOr(void) {
    const zcu = sema.pt.zcu;
    const view = airViewOf(sema);
    for (body) |inst| {
        const from_frame = switch (tagOf(sema, inst)) {
            .struct_field_ptr => blk: {
                const field = view.extraData(Air.StructField, dataOf(sema, inst).ty_pl.payload).data;
                const base = field.struct_operand.toIndexAllowNone() orelse break :blk false;
                break :blk base == frame_base;
            },
            else => false,
        };
        const is_result_ptr = if (result_ptr_inst) |idx| inst == idx else false;
        if (!from_frame and !is_result_ptr) continue;
        const ty = view.typeOfIndex(inst, &zcu.intern_pool);
        const want = try naturalPtrType(sema.pt, ty.childType(zcu));
        if (ty.toIntern() != want.toIntern()) {
            return .{ .failure = emittedBodyFailure(.slot_align, "use_tag={s}", .{@tagName(tagOf(sema, inst))}) };
        }
    }
    return .{ .ok = {} };
}
/// The hidden parameters must stay inside their own region.
///
/// `task`, `frame` and `result` address three byte ranges of one allocation: the head, the frame
/// (trailing the head, or inlined as a caller's frame child slot), and the result slot (the head's
/// `.done` payload at the root, a caller slot under `zcall`). The ABI's parameter attributes rest on
/// those ranges staying disjoint -- the backend states each one's true alignment and extent on the
/// erased pointers -- so a write that named a whole region would hand LLVM a promise the program
/// does not keep. Two facts keep the ranges disjoint today: state transitions change the union tag
/// only (`set_union_tag`, never a whole-union store), and every writer names bytes through a
/// field/element pointer (that is also why the ABI states no `noalias`: the caller reads the result
/// back through the head and through its own frame while all three pointers live in one allocation).
///
/// This check enforces the second fact on the emitted body: a store whose destination's element type
/// is the head, the state union, or the frame aborts here instead of reaching the backend as an
/// over-wide claim. Two boundaries are deliberate. Only the tags the pass itself emits are walked: a
/// typed bulk copy (`@memcpy` over a laundered `[]@Task()`) is user-reachable and would turn this
/// tripwire into an internal abort on someone else's program, while a byte-level copy through a
/// `[*]u8` carries no typed region to recognize -- such programs are already outside the runtime's
/// contract, and no type-level gate can follow a laundered pointer. A user *store* to either region
/// needs no coverage here for the same reason it needs none elsewhere: the frontend refuses it by
/// type (`cannot assign to the whole @Task()`), whatever the pointer was cast from.
pub fn assertHiddenRegionsStayTyped(
    sema: *Sema,
    body: []const Air.Inst.Index,
    task_ty: ?Type,
    frame_ty: Type,
) Zcu.SemaError!void {
    const zcu = sema.pt.zcu;
    const ip = &zcu.intern_pool;
    const view = airViewOf(sema);
    const state_ty: ?Type = if (task_ty) |head| head.fieldType(TaskHeadLayout.state, zcu) else null;
    for (body) |inst| {
        const tag = tagOf(sema, inst);
        const dest: Air.Inst.Ref = switch (tag) {
            .store, .store_safe => dataOf(sema, inst).bin_op.lhs,
            else => continue,
        };
        const dest_ty = view.typeOf(dest, ip);
        if (dest_ty.zigTypeTag(zcu) != .pointer) continue;
        const region = dest_ty.childType(zcu).toIntern();
        const hits_state = if (state_ty) |state| region == state.toIntern() else false;
        const hits_task = if (task_ty) |head| region == head.toIntern() else false;
        if (region == frame_ty.toIntern()) {
            abortCompilation("z lowering wrote the frame as a whole (use_tag={s})", .{@tagName(tag)});
        }
        if (hits_state) {
            abortCompilation("z lowering wrote the task state union as a whole (use_tag={s} inst={d} lhs_tag={s} value_tag={s})", .{
                @tagName(tag),
                @intFromEnum(inst),
                if (dataOf(sema, inst).bin_op.lhs.toIndexAllowNone()) |lhs| @tagName(tagOf(sema, lhs)) else "const",
                if (dataOf(sema, inst).bin_op.rhs.toIndexAllowNone()) |rhs| @tagName(tagOf(sema, rhs)) else "const",
            });
        }
        if (hits_task) {
            abortCompilation("z lowering wrote the task head as a whole (use_tag={s})", .{@tagName(tag)});
        }
    }
}
/// Swap an inferred-error-set union for its resolved concrete union. Reads only the post-body memo
/// (callers run after the owning body is analyzed). `null` means the set is still open -- the caller
/// fails loudly rather than sizing a guess; an allocation failure propagates instead, the way
/// `naturalPtrType` leaves it, so a report of "unresolved" keeps naming the fact it actually saw.
pub fn resolveIesUnion(pt: Zcu.PerThread, ty: Type) std.mem.Allocator.Error!?Type {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    if (ty.zigTypeTag(zcu) != .error_union) return ty;
    const set_idx = ip.errorUnionSet(ty.toIntern());
    if (ip.indexToKey(set_idx) != .inferred_error_set_type) return ty;
    const ies_func = zcu.funcInfo(ip.iesFuncIndex(set_idx));
    const resolved = ies_func.resolvedErrorSetUnordered(ip);
    if (resolved == .none) return null;
    const payload = Type.fromInterned(ip.errorUnionPayload(ty.toIntern()));
    return try pt.errorUnionType(Type.fromInterned(resolved), payload);
}
/// The real `@Task()` type behind a zfn's erased task parameter: the hidden parameter erases to
/// `*anyopaque`, so its layout is unusable and the registry has to supply the real one
/// (`Zcu.zTaskTypeOf` owns the key chain). The compilation's one context type stands behind every
/// zfn's erased parameter; a miss means the registration never happened, and a caller that needs the
/// layout has to refuse rather than guess.
pub fn taskTypeOfZFn(zcu: *Zcu, func_index: InternPool.Index) ?Type {
    const task_ty = zcu.zTaskTypeOf(func_index) orelse return null;
    return Type.fromInterned(task_ty);
}
/// Pointer type for storage whose address carries the pointee's own alignment. Every site uses this
/// form now: the allocation base is aligned to the task's and the frame's alignment, the frame offset
/// is padded so the frame starts aligned, and a typed frame field therefore yields a naturally
/// aligned address. Promising less than the
/// address offers is not merely wasteful -- LLVM treats an atomic or vector access through a
/// byte-aligned pointer as unaligned -- so `checkEmittedBody` rejects any frame-derived pointer that
/// still asks for byte alignment, which turns a missed site into a failure rather than a misaligned
/// access.
pub fn naturalPtrType(pt: Zcu.PerThread, pointee: Type) std.mem.Allocator.Error!Type {
    return pt.ptrType(.{
        .child = pointee.toIntern(),
    });
}
