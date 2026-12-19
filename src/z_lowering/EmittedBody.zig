//! Emitted-body verification in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const BlockParams = @import("./BlockParams.zig");
const BodyTree = @import("./BodyTree.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const OriginMarks = @import("./OriginMarks.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstTable = @import("./InstTable.zig");
const PointerFlow = @import("./PointerFlow.zig");
const InstView = @import("./InstView.zig");
const Operands = @import("./Operands.zig");
const SlotLayout = @import("./SlotLayout.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const TaskAbi = @import("./TaskAbi.zig");
const TypeFacts = @import("./TypeFacts.zig");
const DefinitionVisibility = Operands.DefinitionVisibility;
const Failure = FailureChannel.Failure;
const ReadOnlyWalker = Operands.ReadOnlyWalker;
const abortCompilation = FailureChannel.abortCompilation;

/// The state of the rollback-capable `check` verification: the body slice, the frame and result
/// instructions the alignment rule reads, the two shared-exit labels, the operand-walk missed-refs,
/// and the allocator. The private checks it calls take a pointer to it rather than repeating those
/// values as positional parameters. The `assert*` entry points are namespace-level invariant
/// checks over the same body slice: they abort on internal contradictions and carry no `FailureSink`,
/// so they deliberately do not instantiate this type.
const EmittedBody = @This();

sema: *Sema,
body: []const Air.Inst.Index,
frame_base_inst: Air.Inst.Index,
result_ptr_inst: ?Air.Inst.Index,
done_label: u32,
yield_label: u32,
block_params: *const BlockParams = undefined,
missed_refs: []const ?Operands.MissedRef,
gpa: std.mem.Allocator,
/// The body boundary's ledger, for the same reason `PlanSession` carries one: these checks run
/// inside the emitter's transaction, and the reason has to reach the boundary's report.
failure_sink: *FailureChannel.FailureSink,

/// Collect the blocks a flat block hands control to: the label a `z_br` names, both labels of a
/// `z_cond_br`, every case and else label of a `z_switch_br`. Every block ends in an explicit
/// terminator, so a block that runs off its list without one is rejected rather than given an
/// implicit edge to the next label.
///
/// The scan never meets a source control form, because the emitter rewrites every one of them: a
/// `br` and a `repeat` become a `z_br` at emission, a `cond_br` a `z_cond_br`, a
/// `switch_br`/`loop_switch_br` a `z_switch_br`, and a `switch_dispatch` a `z_br` back to the
/// loop-switch head. One
/// arriving here is refused below, because the explicit terminator is the only answer the scan
/// gives -- which is what makes that rewrite a precondition rather than an optimisation.
fn collectBlockTargets(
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
    return collectBodyTargets(sema, body[lo..hi], label_block, gpa, out);
}

/// Collect the blocks of one laid-down instruction list: the label a `z_br` names, both labels of a
/// `z_cond_br`, or the case and else labels of a `z_switch_br`. The list must end in one of those
/// terminators (or a return/trap/unreach); reaching its end without one is an internal shape
/// violation, not an implicit fallthrough.
///
/// The list is the flat body's own members. Every source arm is a label in that body by the time
/// this runs, so there is no second list to walk; the switches this scan reads are the inserted z
/// one, whose targets are labels rather than nested bodies.
fn collectBodyTargets(
    sema: *const Sema,
    members: []const Air.Inst.Index,
    label_block: *const std.AutoHashMapUnmanaged(u32, u32),
    gpa: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u32),
) !void {
    for (members) |inst| {
        const tag = AirView.tagOf(sema, inst);
        switch (tag) {
            .z_br => {
                const jump = InstView.payloadAs(sema, inst, .pl_op_z_br);
                return appendBranchTarget(label_block, jump.id, gpa, out);
            },
            .z_cond_br => {
                const cond = InstView.payloadAs(sema, inst, .pl_op_z_cond_br);
                try appendBranchTarget(label_block, cond.then_label, gpa, out);
                return appendBranchTarget(label_block, cond.else_label, gpa, out);
            },
            // A lowered zfn switch names its arms' labels directly. Every arm is a block in this
            // same flat body, so the scan adds the labels without descending; missing one would
            // drop the arm's path from the graph.
            .z_switch_br => {
                const switch_payload = InstView.payloadAs(sema, inst, .pl_op_z_switch);
                var case_it = switch_payload.cases.caseCursor();
                while (case_it.next()) |case| try appendBranchTarget(label_block, case.label, gpa, out);
                return appendBranchTarget(label_block, switch_payload.cases.elseLabel(), gpa, out);
            },
            .ret, .ret_safe, .ret_load, .unreach, .trap => return,
            // The emitter rewrites every source control form into the label graph (see the doc
            // comment above). One surviving here means the emitted body does not match what this
            // graph assumes, and the block scan cannot answer for it. The boundary assert asks the
            // same question of the same tags, so ask its predicate: a tag added to that set is
            // refused here too, with no second list to keep in step.
            else => if (TagSets.isSourceControl(tag)) abortCompilation(
                "an emitted body still carries the source control instruction {s}",
                .{@tagName(tag)},
            ),
        }
    }
    abortCompilation("an emitted flat block has no explicit terminator", .{});
}

/// The block-level control flow of the flat body in compressed form: block `b` hands control to
/// `edges[start[b]..start[b + 1]]`. Two checks read it -- the commit gate's visibility walk and the
/// edge check -- and both need the same answer for "which blocks does this body enter", derived
/// from the emitted instructions rather than from any plan table.
const BlockEdges = struct {
    edges: std.ArrayListUnmanaged(u32) = .empty,
    start: []u32 = &.{},

    fn deinit(self: *BlockEdges, gpa: std.mem.Allocator) void {
        self.edges.deinit(gpa);
        gpa.free(self.start);
        self.* = .{};
    }
};

fn buildBlockEdges(
    sema: *const Sema,
    body: []const Air.Inst.Index,
    blocks: *const Blocks,
    gpa: std.mem.Allocator,
) !BlockEdges {
    const block_count: u32 = @intCast(blocks.starts.items.len);
    var out: BlockEdges = .{};
    errdefer out.deinit(gpa);
    out.start = try gpa.alloc(u32, @as(usize, block_count) + 1);
    for (0..block_count) |block| {
        out.start[block] = @intCast(out.edges.items.len);
        try collectBlockTargets(sema, body, blocks.starts.items, &blocks.label_block, @intCast(block), gpa, &out.edges);
    }
    out.start[block_count] = @intCast(out.edges.items.len);
    return out;
}

/// Append the block a branch target names. Every id a laid-down body branches on is a label the
/// plan emitted, so a miss means the verifier's graph does not cover the body and the dominance
/// result would be a guess -- and a missing edge can only widen what looks dominating. Loud rather
/// than skipped: the check exists to fail before the backend does.
fn appendBranchTarget(
    label_block: *const std.AutoHashMapUnmanaged(u32, u32),
    id: u32,
    gpa: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u32),
) !void {
    const target = label_block.get(id) orelse abortCompilation("branch target without a label block", .{});
    try out.append(gpa, target);
}

/// Block index that names no block: an immediate dominator the analysis has not assigned yet.
/// `std.math.maxInt(u32)` cannot collide with a real block index, and the `no_` prefix says what
/// it is rather than what was done to the slot (`EmissionOrder.no_node` is the same shape for node
/// ids). The dominator intervals are preorder timers, not block ids, so they have `no_interval`.
const no_block: u32 = std.math.maxInt(u32);

/// Endpoint of a dominator interval that no reachable block owns: the walk never assigned a timer
/// to it. A preorder timer is neither a block id nor an emission position, so it carries its own
/// name; an interval test compares it only against timers.
const no_interval: u32 = std.math.maxInt(u32);

/// The reverse postorder of the blocks the entry reaches: `post[0..len]` is the postorder the DFS
/// produced, and reading it backwards is the order the dominator walk wants.
const DfsOrder = struct {
    post: []u32,
    len: usize,

    fn deinit(self: *DfsOrder, gpa: std.mem.Allocator) void {
        gpa.free(self.post);
    }
};

/// The predecessor lists in compressed form: the predecessors of `block` are
/// `list[start[block]..start[block + 1]]`.
const Predecessors = struct {
    start: []u32,
    list: []u32,

    fn deinit(self: *Predecessors, gpa: std.mem.Allocator) void {
        gpa.free(self.start);
        gpa.free(self.list);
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
fn dominatorIntervals(
    gpa: std.mem.Allocator,
    block_count: u32,
    edges: []const u32,
    edge_start: []const u32,
    enter: []u32,
    exit: []u32,
) !std.DynamicBitSetUnmanaged {
    const count: usize = block_count;
    @memset(enter, no_interval);
    @memset(exit, no_interval);
    var reachable = try std.DynamicBitSetUnmanaged.initEmpty(gpa, count);
    errdefer reachable.deinit(gpa);
    var order = try dfsPostorder(gpa, count, edges, edge_start, &reachable);
    defer order.deinit(gpa);
    var preds = try buildPredecessors(gpa, count, edges, edge_start);
    defer preds.deinit(gpa);
    const idom = try computeImmediateDominators(gpa, count, order, preds);
    defer gpa.free(idom);
    try writeDominatorIntervals(gpa, count, idom, enter, exit);
    return reachable;
}

/// Depth first from the entry, filling `reachable` and returning the postorder. The caller owns
/// the bitset; this walk only marks it.
fn dfsPostorder(
    gpa: std.mem.Allocator,
    count: usize,
    edges: []const u32,
    edge_start: []const u32,
    reachable: *std.DynamicBitSetUnmanaged,
) !DfsOrder {
    const state = try gpa.alloc(u8, count);
    defer gpa.free(state);
    @memset(state, 0);
    const post = try gpa.alloc(u32, count);
    errdefer gpa.free(post);
    const Frame = struct { block: u32, edge: u32 };
    var frames: std.ArrayListUnmanaged(Frame) = .empty;
    defer frames.deinit(gpa);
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
    return .{ .post = post, .len = post_len };
}

/// Group every edge by its target, because an immediate dominator intersects the settled
/// predecessors of a block.
fn buildPredecessors(
    gpa: std.mem.Allocator,
    count: usize,
    edges: []const u32,
    edge_start: []const u32,
) !Predecessors {
    const start = try gpa.alloc(u32, count + 1);
    errdefer gpa.free(start);
    @memset(start, 0);
    for (edges) |target| start[target + 1] += 1;
    for (1..count + 1) |at| start[at] += start[at - 1];
    const list = try gpa.alloc(u32, edges.len);
    errdefer gpa.free(list);
    const cursor = try gpa.alloc(u32, count);
    defer gpa.free(cursor);
    @memcpy(cursor, start[0..count]);
    for (0..count) |block| {
        for (edges[edge_start[block]..edge_start[block + 1]]) |target| {
            list[cursor[target]] = @intCast(block);
            cursor[target] += 1;
        }
    }
    return .{ .start = start, .list = list };
}

/// Compute each block's immediate dominator, indexed by block. The entry dominates itself;
/// unreachable blocks keep `no_block`.
fn computeImmediateDominators(
    gpa: std.mem.Allocator,
    count: usize,
    order: DfsOrder,
    preds: Predecessors,
) ![]u32 {
    const idom = try gpa.alloc(u32, count);
    errdefer gpa.free(idom);
    @memset(idom, no_block);
    idom[0] = 0;
    const rpo_index = try gpa.alloc(u32, count);
    defer gpa.free(rpo_index);
    for (0..order.len) |at| rpo_index[order.post[order.len - 1 - at]] = @intCast(at);
    var settled = false;
    while (!settled) {
        settled = true;
        // The first position in the reverse postorder is the entry, whose dominator it is by
        // definition; the walk starts one past it.
        var at = order.len - 1;
        while (at > 0) {
            at -= 1;
            const block = order.post[at];
            var new_idom = no_block;
            for (preds.list[preds.start[block]..preds.start[block + 1]]) |pred| {
                // A back edge into the block names no path the other predecessors do not already
                // name, and the dominator it would read is the one being computed here.
                if (pred == block) continue;
                if (idom[pred] == no_block) continue;
                new_idom = if (new_idom == no_block)
                    pred
                else
                    intersectDominators(pred, new_idom, idom, rpo_index);
            }
            if (new_idom == no_block) continue;
            if (idom[block] == new_idom) continue;
            idom[block] = new_idom;
            settled = false;
        }
    }
    return idom;
}

/// Lowest common ancestor of two blocks in the dominator tree built so far: climb the deeper one
/// until both sit on the same branch. Both arguments must already have an immediate dominator.
fn intersectDominators(a_in: u32, b_in: u32, idom: []const u32, rpo_index: []const u32) u32 {
    var a = a_in;
    var b = b_in;
    while (a != b) {
        while (rpo_index[a] > rpo_index[b]) a = idom[a];
        while (rpo_index[b] > rpo_index[a]) b = idom[b];
    }
    return a;
}

/// Build the tree's child lists and walk it once, entering a block before its children and
/// leaving it after them. The interval the walk assigns is the subtree, which is exactly what the
/// visibility query compares.
fn writeDominatorIntervals(
    gpa: std.mem.Allocator,
    count: usize,
    idom: []const u32,
    enter: []u32,
    exit: []u32,
) !void {
    const child_start = try gpa.alloc(u32, count + 1);
    defer gpa.free(child_start);
    @memset(child_start, 0);
    for (1..count) |block| {
        if (idom[block] == no_block) continue;
        child_start[idom[block] + 1] += 1;
    }
    for (1..count + 1) |at| child_start[at] += child_start[at - 1];
    const children = try gpa.alloc(u32, child_start[count]);
    defer gpa.free(children);
    const cursor = try gpa.alloc(u32, count);
    defer gpa.free(cursor);
    @memcpy(cursor, child_start[0..count]);
    for (1..count) |block| {
        if (idom[block] == no_block) continue;
        children[cursor[idom[block]]] = @intCast(block);
        cursor[idom[block]] += 1;
    }
    const Frame = struct { block: u32, edge: u32 };
    var frames: std.ArrayListUnmanaged(Frame) = .empty;
    defer frames.deinit(gpa);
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
}

/// Labels split the flat body into blocks: a label opens a block, and everything up to the next
/// label belongs to it. `block_of_pos` maps each position to its block; `label_block` keeps the
/// id-to-block map the branch walk reads.
const Blocks = struct {
    starts: std.ArrayListUnmanaged(u32) = .empty,
    block_of_pos: []u32 = &.{},
    label_block: std.AutoHashMapUnmanaged(u32, u32) = .empty,

    fn deinit(self: *Blocks, gpa: std.mem.Allocator) void {
        self.starts.deinit(gpa);
        gpa.free(self.block_of_pos);
        self.label_block.deinit(gpa);
        self.* = .{};
    }
};

/// Assert that every flat block ends in an explicit terminator and that no terminator stands in
/// the middle of a block. Labels split the body into blocks, so this is also the "no implicit
/// fallthrough into a label" rule: the block before every label (including the first body label)
/// must terminate, an adjacent label pair leaves its first block unterminated, and an instruction
/// after a terminator before the next label is dead code the emitter must never lay down. The
/// emitter's own `emitLabel` guard catches the construction site early; this check covers the
/// finished body the backend will receive.
fn assertFlatBlockShape(sema: *const Sema, body: []const Air.Inst.Index) void {
    if (body.len == 0) abortCompilation("the lowered flat body is empty", .{});
    var start: usize = 0;
    for (body, 0..) |inst, pos| {
        if (pos != 0 and AirView.tagOf(sema, inst) == .z_label) {
            assertFlatBlock(sema, body[start..pos], start);
            start = pos;
        }
    }
    assertFlatBlock(sema, body[start..], start);
}

fn assertFlatBlock(sema: *const Sema, members: []const Air.Inst.Index, start: usize) void {
    const last_tag = AirView.tagOf(sema, members[members.len - 1]);
    if (!TagSets.isFlatTerminator(last_tag)) {
        abortCompilation("an emitted flat block ends in non-terminator {s}: pos={d}", .{
            @tagName(last_tag), start + members.len - 1,
        });
    }
    for (members[0 .. members.len - 1], 0..) |inst, offset| {
        const tag = AirView.tagOf(sema, inst);
        if (TagSets.isFlatTerminator(tag)) {
            abortCompilation("an emitted flat terminator {s} is followed by another instruction in the same block: pos={d}", .{
                @tagName(tag), start + offset,
            });
        }
    }
}

fn verify(self: *const EmittedBody) FailureChannel.Error!void {
    // The exit pair is the premise every scan below relies on, so check it first. For an empty body
    // that is also the only check that can fail without reading the AIR: an empty body is
    // malformed, not a fast path, and it leaves here with `native_ret=0` instead of passing the
    // commit gate silently.
    try self.checkExitPair();
    assertFlatBlockShape(self.sema, self.body);
    try self.checkFlatBranchArgs();
    var blocks = try self.buildBlocks();
    defer blocks.deinit(self.gpa);
    var pos_of = try self.buildDefinitions();
    defer pos_of.deinit(self.gpa);
    try self.checkSlotAlign();
    try self.checkVisibility(&blocks, &pos_of);
}

/// Assert the flat branch/label type contract. `z_label(T)` declares the block parameter type;
/// every `z_br` edge supplies a branch argument whose type exactly equals the target label's `T`
/// (`void` is exactly `.void_value`), and `z_cond_br`/`z_switch_br` may only target exact void
/// labels. `noreturn` has no block parameter value and is refused as a label type. Every
/// materialized block-parameter label must be present at its declared id and have at least one
/// incoming edge. The pass's own shape violations abort here rather than reaching the LLVM backend.
fn checkFlatBranchArgs(self: *const EmittedBody) FailureChannel.Error!void {
    const sema = self.sema;
    const zcu = sema.pt.zcu;
    const ip = &zcu.intern_pool;
    const view = AirView.of(sema);
    const void_ty = Type.fromInterned(.void_type);
    const LabelInfo = struct {
        inst: Air.Inst.Index,
        ty: Type,
    };
    var label_types: std.AutoHashMapUnmanaged(u32, LabelInfo) = .empty;
    defer label_types.deinit(self.gpa);
    var incoming: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer incoming.deinit(self.gpa);
    for (self.body) |inst| {
        if (AirView.tagOf(sema, inst) != .z_label) continue;
        const ty_pl = InstView.dataAs(sema, inst, .ty_pl);
        const id = InstView.payloadAs(sema, inst, .ty_pl_z_label).id;
        const label_ty = ty_pl.ty.toType();
        if (label_ty.toIntern() == .noreturn_type) abortCompilation(
            "z_label {d} declares noreturn, which has no block parameter value",
            .{id},
        );
        const gop = try label_types.getOrPut(self.gpa, id);
        if (gop.found_existing) abortCompilation("duplicate z_label id {d} in flat body", .{id});
        gop.value_ptr.* = .{ .inst = inst, .ty = label_ty };
    }
    for (self.body) |inst| {
        switch (AirView.tagOf(sema, inst)) {
            .z_br => {
                const jump = InstView.payloadAs(sema, inst, .pl_op_z_br);
                const target = label_types.get(jump.id) orelse abortCompilation(
                    "z_br target label {d} is absent from the flat body",
                    .{jump.id},
                );
                const arg_ty = view.typeOf(jump.operand, ip);
                if (!Type.eql(arg_ty, target.ty, zcu)) abortCompilation(
                    "z_br branch argument type does not match z_label(T) {d}",
                    .{jump.id},
                );
                if (Type.eql(target.ty, void_ty, zcu) and jump.operand != .void_value) abortCompilation(
                    "z_br to void label {d} must carry .void_value",
                    .{jump.id},
                );
                const entry = try incoming.getOrPut(self.gpa, jump.id);
                entry.value_ptr.* = if (entry.found_existing) entry.value_ptr.* + 1 else 1;
            },
            .z_cond_br => {
                const cond = InstView.payloadAs(sema, inst, .pl_op_z_cond_br);
                for ([_]u32{ cond.then_label, cond.else_label }) |id| {
                    const target = label_types.get(id) orelse abortCompilation(
                        "z_cond_br target label {d} is absent from the flat body",
                        .{id},
                    );
                    if (!Type.eql(target.ty, void_ty, zcu)) abortCompilation(
                        "z_cond_br target label {d} is not exact void",
                        .{id},
                    );
                    const entry = try incoming.getOrPut(self.gpa, id);
                    entry.value_ptr.* = if (entry.found_existing) entry.value_ptr.* + 1 else 1;
                }
            },
            .z_switch_br => {
                const switch_payload = InstView.payloadAs(sema, inst, .pl_op_z_switch);
                var case_it = switch_payload.cases.caseCursor();
                while (case_it.next()) |case| {
                    const target = label_types.get(case.label) orelse abortCompilation(
                        "z_switch_br case label {d} is absent from the flat body",
                        .{case.label},
                    );
                    if (!Type.eql(target.ty, void_ty, zcu)) abortCompilation(
                        "z_switch_br case label {d} is not exact void",
                        .{case.label},
                    );
                    const entry = try incoming.getOrPut(self.gpa, case.label);
                    entry.value_ptr.* = if (entry.found_existing) entry.value_ptr.* + 1 else 1;
                }
                const else_label = switch_payload.cases.elseLabel();
                const target = label_types.get(else_label) orelse abortCompilation(
                    "z_switch_br else label {d} is absent from the flat body",
                    .{else_label},
                );
                if (!Type.eql(target.ty, void_ty, zcu)) abortCompilation(
                    "z_switch_br else label {d} is not exact void",
                    .{else_label},
                );
                const entry = try incoming.getOrPut(self.gpa, else_label);
                entry.value_ptr.* = if (entry.found_existing) entry.value_ptr.* + 1 else 1;
            },
            else => {},
        }
    }
    for (0..self.block_params.entryCount()) |index| {
        const label = self.block_params.labelAt(index);
        const id = InstView.payloadAs(sema, label, .ty_pl_z_label).id;
        const found = label_types.get(id) orelse abortCompilation(
            "materialized z_label id {d} is absent from the flat body: inst={d}",
            .{ id, @intFromEnum(label) },
        );
        if (found.inst != label) abortCompilation(
            "materialized z_label id {d} names a different instruction in the flat body: expected={d} found={d}",
            .{ id, @intFromEnum(label), @intFromEnum(found.inst) },
        );
        if ((incoming.get(id) orelse 0) == 0) abortCompilation(
            "materialized z_label id {d} has no incoming branch: inst={d}",
            .{ id, @intFromEnum(label) },
        );
    }
}

fn buildBlocks(self: *const EmittedBody) FailureChannel.Error!Blocks {
    var scan = try scanBlocks(self.sema, self.body, self.gpa);
    if (scan.duplicate_label) |id| {
        // The scan found the contradiction; the channel that reports it is this gate's.
        scan.deinit(self.gpa);
        return self.failure_sink.fail(.emittedBody(.label_id_duplicate, "label_id={d}", .{id}));
    }
    return scan.blocks;
}

/// The block scan's answer: the blocks, and the duplicate label the commit gate refuses. It is an
/// out-parameter rather than a failure because the two callers report it differently: the commit
/// gate refuses through the body boundary's ledger, and the edge check (which has no sink) aborts.
const BlockScan = struct {
    blocks: Blocks,
    duplicate_label: ?u32 = null,

    fn deinit(self: *BlockScan, gpa: std.mem.Allocator) void {
        self.blocks.deinit(gpa);
        self.* = .{ .blocks = .{} };
    }
};

/// Split the flat body into blocks at its labels. A label opens a block, and everything up to the
/// next label belongs to it; `label_block` keeps the id-to-block map the branch walks read.
///
/// Two labels sharing one id would have the second silently replace the first, and every branch
/// naming that id would reach the wrong block, with every answer that block produces following it.
/// Ids come from a single counter, so a repeat says the pass's counter disagrees with the body it
/// emitted; the caller decides which channel says so.
fn scanBlocks(sema: *const Sema, body: []const Air.Inst.Index, gpa: std.mem.Allocator) !BlockScan {
    var blocks: Blocks = .{};
    errdefer blocks.deinit(gpa);
    blocks.block_of_pos = try gpa.alloc(u32, body.len);
    try blocks.starts.append(gpa, 0);
    for (body, 0..) |inst, pos| {
        const tag = AirView.tagOf(sema, inst);
        if (tag == .z_label and pos != 0) try blocks.starts.append(gpa, @intCast(pos));
        const block: u32 = @intCast(blocks.starts.items.len - 1);
        blocks.block_of_pos[pos] = block;
        if (tag != .z_label) continue;
        const id = InstView.payloadAs(sema, inst, .ty_pl_z_label).id;
        const entry = try blocks.label_block.getOrPut(gpa, id);
        if (entry.found_existing) return .{ .blocks = blocks, .duplicate_label = id };
        entry.value_ptr.* = block;
    }
    return .{ .blocks = blocks };
}

fn checkExitPair(self: *const EmittedBody) FailureChannel.Error!void {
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
        const tag = AirView.tagOf(self.sema, inst);
        switch (tag) {
            .ret => {
                if (native_ret_count < native_ret_positions.len) native_ret_positions[native_ret_count] = pos;
                native_ret_count += 1;
            },
            // The terminal tail uses `AirWriter.appendRet`, whose only spelling is `.ret`. A source
            // return never reaches this body: `emitRet` consumes all three spellings and lays a
            // `z_br done` down in their place, so one surviving here means the walk carried a return
            // verbatim -- the same mis-emission as a third return. Refuse on sight instead of
            // counting a tag the exit pair can never accept.
            .ret_safe, .ret_load => {
                return self.failure_sink.fail(.emittedBody(
                    .exit_pair,
                    "native_ret={d} ret_pos={d} ret_tag={s}",
                    .{ native_ret_count, pos, @tagName(tag) },
                ));
            },
            .z_label => {
                const id = InstView.payloadAs(self.sema, inst, .ty_pl_z_label).id;
                if (id == self.done_label) done_pos = pos;
                if (id == self.yield_label) yield_pos = pos;
            },
            else => {},
        }
    }
    if (native_ret_count != 2) {
        return self.failure_sink.fail(.emittedBody(.exit_pair, "native_ret={d}", .{native_ret_count}));
    }
    const done_at = done_pos orelse
        return self.failure_sink.fail(.emittedBody(.exit_pair, "done_label={d} absent", .{self.done_label}));
    const yield_at = yield_pos orelse
        return self.failure_sink.fail(.emittedBody(.exit_pair, "yield_label={d} absent", .{self.yield_label}));
    // The equality tests below index the instruction after each terminal label. State the bounds
    // first so the index is proved safe before the structural comparison reads it; a label at the
    // end of the body is a malformed emitted body, not a reason to trust the following test.
    if (done_at + 1 >= self.body.len or yield_at + 1 >= self.body.len) {
        return self.failure_sink.fail(.emittedBody(
            .exit_pair,
            "done_label={d} yield_label={d} body_len={d}",
            .{ done_at, yield_at, self.body.len },
        ));
    }
    if (native_ret_positions[0] != done_at + 1 or native_ret_positions[1] != yield_at + 1) {
        return self.failure_sink.fail(.emittedBody(
            .exit_pair,
            "done_label={d} yield_label={d} ret_pos={d},{d}",
            .{ done_at, yield_at, native_ret_positions[0], native_ret_positions[1] },
        ));
    }
}

fn buildDefinitions(self: *const EmittedBody) FailureChannel.Error!InstTable {
    // Every instruction is laid down once: a second copy would hand the backend two definitions
    // of one value, and its uses would follow whichever copy came first. Positions come along
    // because the visibility test below needs a definition's block and its order.
    var pos_of: InstTable = .{};
    errdefer pos_of.deinit(self.gpa);
    try pos_of.reset(self.gpa, @intCast(self.sema.air_instructions.len));
    for (self.body, 0..) |inst, pos| {
        if (pos_of.contains(inst)) {
            return self.failure_sink.fail(.emittedBody(.duplicate, "use_tag={s}", .{@tagName(AirView.tagOf(self.sema, inst))}));
        }
        pos_of.set(inst, @intCast(pos), "pos_of");
    }
    return pos_of;
}

fn checkVisibility(self: *const EmittedBody, blocks: *const Blocks, pos_of: *const InstTable) FailureChannel.Error!void {
    // Roads between blocks, built once. The visibility test below asks about a use's block and a
    // definition's block for every operand it walks, and rescanning a block per question is what
    // made this check quadratic in the instruction count.
    var block_edges = try buildBlockEdges(self.sema, self.body, blocks, self.gpa);
    defer block_edges.deinit(self.gpa);
    const block_count: u32 = @intCast(blocks.starts.items.len);
    const edges = block_edges.edges.items;
    const edge_start = block_edges.start;
    const enter = try self.gpa.alloc(u32, block_count);
    defer self.gpa.free(enter);
    const exit = try self.gpa.alloc(u32, block_count);
    defer self.gpa.free(exit);
    var reachable = try dominatorIntervals(self.gpa, block_count, edges, edge_start, enter, exit);
    defer reachable.deinit(self.gpa);
    // Walk every block with the definitions visible at each instruction: the ones in blocks that
    // dominate it, plus the ones already laid down in the block itself. Each block hands the walk
    // its own range, so a use is answered from dominance plus block-local order, not from a
    // materialized set of definitions.
    // Use the same operand definition as `assertAllocPlacements`: `visit` alone would skip the
    // argument table of a surviving `z_call`, making the two post-emission checks disagree.
    var walker: ReadOnlyWalker = .{ .sema = self.sema };
    for (0..block_count) |block| {
        const lo: usize = blocks.starts.items[block];
        const hi: usize = if (block + 1 < block_count) blocks.starts.items[block + 1] else self.body.len;
        var visibility: DefinitionVisibility = .{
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
            // A recorded instruction names an operand the walk does not report, so the check below
            // would read a short operand list and pass on a shape it cannot see.
            if (inst_idx < self.missed_refs.len) {
                if (self.missed_refs[inst_idx]) |miss| {
                    return self.failure_sink.fail(.emittedBody(.missed_ref, "use_tag={s} use_inst={d} pos={d} target_inst={d} payload_kind={s} payload_offset={d}", .{
                        @tagName(AirView.tagOf(self.sema, inst)), inst_idx, pos, @intFromEnum(miss.target), miss.location.sourceToken(), miss.location.offset,
                    }));
                }
            }
            visibility.at_pos = @intCast(pos);
            const result = try Operands.walk(&walker, inst, .{ .check = .{ .visibility = &visibility } });
            if (!result.ok) {
                const failure = try self.explainInvisibleOperand(&walker, &visibility, pos_of, blocks, block, pos, inst);
                return self.failure_sink.fail(failure);
            }
        }
    }
}

/// Explain a failed visibility walk. The walk answered "no" for one of two different reasons,
/// and the message says which. An operand the emitter laid down before its definition means the
/// pass wrote a body it cannot justify; a tag the walk cannot decode at all is a shape it refuses
/// rather than a body it produced. The scan runs first because finding the operand is what tells
/// the two apart, and the message that names the wrong one sends the reader looking for a missing
/// feature instead of a misordered body.
fn explainInvisibleOperand(
    self: *const EmittedBody,
    walker: *ReadOnlyWalker,
    visibility: *const DefinitionVisibility,
    pos_of: *const InstTable,
    blocks: *const Blocks,
    block: usize,
    pos: usize,
    inst: Air.Inst.Index,
) !Failure {
    const InvisibleEvidence = struct {
        inst: Air.Inst.Index,
        def_pos: u32,
        def_block: u32,
    };
    var evidence: ?InvisibleEvidence = null;
    for (0..self.sema.air_instructions.len) |candidate_usize| {
        const candidate: Air.Inst.Index = @enumFromInt(candidate_usize);
        if (visibility.contains(candidate)) continue;
        const hit = try Operands.walk(walker, inst, .{ .find = candidate });
        if (!hit.found) continue;
        // A store names two operands and the walker may read only one of them, so the shape it was
        // handed has to be on the record: a low AIR index is a source instruction, one past the end
        // of the body at plan time is material the pass built that captured an operand before the
        // redirect ran.
        const def = pos_of.get(candidate);
        const def_pos: u32 = def orelse @intCast(self.body.len);
        const def_block: u32 = if (def) |at| blocks.block_of_pos[at] else no_block;
        evidence = .{ .inst = candidate, .def_pos = def_pos, .def_block = def_block };
        break;
    }
    if (evidence) |found| {
        const use_tag = AirView.tagOf(self.sema, inst);
        switch (use_tag) {
            .store, .store_safe => {
                const bin = InstView.dataAs(self.sema, inst, .bin_op);

                return .emittedBody(.dominance, "use_tag={s} use_pos={d} block={d} " ++
                    "candidate_inst={d} candidate_tag={s} def_pos={d} def_block={d} " ++
                    "inst={d} air_len={d} ptr_tag={s} value_tag={s}", .{
                    @tagName(use_tag),                                                                 pos,                                                                               block,
                    @intFromEnum(found.inst),                                                          @tagName(AirView.tagOf(self.sema, found.inst)),                                    found.def_pos,
                    found.def_block,                                                                   @intFromEnum(inst),                                                                self.sema.air_instructions.len,
                    if (bin.lhs.toIndex()) |idx| @tagName(AirView.tagOf(self.sema, idx)) else "const", if (bin.rhs.toIndex()) |idx| @tagName(AirView.tagOf(self.sema, idx)) else "const",
                });
            },
            else => {},
        }
        return .emittedBody(.dominance, "use_tag={s} use_pos={d} block={d} " ++
            "candidate_inst={d} candidate_tag={s} def_pos={d} def_block={d}", .{
            @tagName(use_tag),        pos,                                            block,
            @intFromEnum(found.inst), @tagName(AirView.tagOf(self.sema, found.inst)), found.def_pos,
            found.def_block,
        });
    }
    // No operand explains it, so the tag itself is what the walk cannot decode.
    return .operandWalk("operand-walk", AirView.tagOf(self.sema, inst));
}

/// Check one emitted flat body before the pass commits it: every instruction lands exactly once,
/// every instruction an operand names is already defined on every path that reaches the use, and
/// no slot pointer the body dereferences claims more alignment than its storage actually has.
/// The backend reports a broken module without naming the body; failing here keeps the failure
/// inside the pass, where the recorded failure is the report. An instruction the operand walk
/// cannot answer for carries a shape failure (`instruction`), so the wording names the construct
/// instead of the stage that noticed it.
///
/// A program shape never panics here. `BodyEmission.verify` runs `assertGraphEdges` over the same
/// body afterwards; the two entries build their block tables independently, and sharing that scan
/// is a measured change, not a default.
///
/// A new edge shape needs a corpus case, not only a unit test: the file-root tests pin the
/// dominator intervals and the empty-body refusal, while the two-way comparison in `assertGraphEdges`
/// needs a shape that actually emits the transfer.
const CheckOptions = struct {
    sema: *Sema,
    body: []const Air.Inst.Index,
    frame_base_inst: Air.Inst.Index,
    result_ptr_inst: ?Air.Inst.Index,
    done_label: u32,
    yield_label: u32,
    block_params: *const BlockParams,
    missed_refs: []const ?Operands.MissedRef,
    gpa: std.mem.Allocator,
    failure_sink: *FailureChannel.FailureSink,
};

pub fn check(options: CheckOptions) FailureChannel.Error!void {
    const checker: EmittedBody = .{
        .sema = options.sema,
        .body = options.body,
        .frame_base_inst = options.frame_base_inst,
        .result_ptr_inst = options.result_ptr_inst,
        .done_label = options.done_label,
        .yield_label = options.yield_label,
        .block_params = options.block_params,
        .missed_refs = options.missed_refs,
        .gpa = options.gpa,
        .failure_sink = options.failure_sink,
    };
    return checker.verify();
}

/// Assert the flat-control boundary of the body the pass emits: no source control-flow tag
/// survives. The emitter rewrites containers (the `cond_br` and switch forms among them), `br`,
/// `repeat` and `switch_dispatch` into the label graph, so one of them reaching this point means a
/// body kind escaped the walk or an arm carried the instruction verbatim. The backend would then
/// read a source body in a frame-shaped function, which is a miscompile rather than a rejection;
/// abort instead.
///
/// The boundary is the pass's output. `Air.Legalize` runs later, at the codegen boundary, and its
/// `expand_*` features may rewrite one instruction into a nested source body (the LLVM backend's
/// `int_from_float_safe` does), so "the zfn body carries no source control" is not a property of
/// the AIR codegen receives; the backend's follower rule asks for the flat main body instead.
///
/// The scan is flat on purpose: a source container is itself the violation, so there is no child
/// body to descend into. The lowered exit pair's native `ret`, `trap` and `unreach` are not source
/// control and stay legal.
pub fn assertZFnFlatControl(sema: *const Sema, body: []const Air.Inst.Index) void {
    for (body) |inst| {
        const tag = AirView.tagOf(sema, inst);
        if (TagSets.isSourceControl(tag))
            abortCompilation("lowered zfn body still carries source control {s}: inst={d}", .{
                @tagName(tag), @intFromEnum(inst),
            });
    }
}

/// Assert the stack-local placement on the body the backend will see.
///
/// The decision runs on the plan that exists before `expand` splices the spawn prologue and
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
/// `check`'s dominance test catches the same later-segment uses today: a continuation is
/// entered by the drive dispatch, not by the suspended block, so the `alloc`'s block cannot dominate
/// it. This assertion does not rely on that property -- it asks the placement's own criterion -- so a
/// change to how the emitter exposes a continuation cannot silently drop the guard.
pub fn assertAllocPlacements(
    sema: *Sema,
    body: []const Air.Inst.Index,
    layout: *const SlotLayout,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    gpa: std.mem.Allocator,
) Zcu.SemaError!void {
    if (layout.alloc_stack.count() == 0) return;
    var walker: ReadOnlyWalker = .{ .sema = sema };
    var collected: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer collected.deinit(gpa);
    for (body) |inst| {
        try assertStackUsesOf(sema, layout, emission_order, graph, &walker, &collected, inst);
    }
}

/// Ask the placement's own criterion about every operand of one instruction that names a stack
/// local. The walk is the one the placement used, so an instruction whose operand list it cannot
/// decode is the internal contradiction the entry point's doc describes, not a program shape.
fn assertStackUsesOf(
    sema: *const Sema,
    layout: *const SlotLayout,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    walker: *ReadOnlyWalker,
    collected: *std.ArrayListUnmanaged(Air.Inst.Index),
    inst: Air.Inst.Index,
) Zcu.SemaError!void {
    collected.clearRetainingCapacity();
    const outcome = try Operands.walk(walker, inst, .{ .collect = collected });
    if (!outcome.ok) abortCompilation(
        "the emitted body holds a tag the operand walk cannot read: tag={s}",
        .{@tagName(AirView.tagOf(sema, inst))},
    );
    for (collected.items) |operand| {
        if (!layout.alloc_stack.contains(operand)) continue;
        // The two verdicts ask different questions: only an instruction the emitter laid down has
        // a node in the emission order, so only that one can be asked about its segment.
        if (emission_order.pos_of.contains(inst)) {
            assertLaidDownStackUse(sema, layout, emission_order, graph, operand, inst);
        } else {
            assertAppendedStackUse(sema, operand, inst);
        }
    }
}

/// A stack local named by a laid-down instruction must stay in the segment that established it.
/// The graph node is what makes the placement's own segment query askable again here.
fn assertLaidDownStackUse(
    sema: *const Sema,
    layout: *const SlotLayout,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    operand: Air.Inst.Index,
    user: Air.Inst.Index,
) void {
    const tag = AirView.tagOf(sema, user);
    // Debug records are metadata the placement treats as silent: they read no bytes and do not
    // participate in the segment question, including when the initializing store is the anchor
    // and the record stands before it.
    if (TagSets.isDebugRecord(tag)) return;
    // An escaping user has no same-segment exception: the holder can read the address
    // after this drive, whatever segment the user itself runs in. The question is asked
    // of the tag alone, which is what makes the guard independent of the site: an ordinary
    // call is `escape` in the table, and the one call that is not an escape -- a spawn's
    // first drive -- has already been replaced by `expand` with the erased entry
    // call, whose operands are the task, the frame and the result location. So a call
    // left in this body is an ordinary one, and the table's answer covers it.
    if (PointerFlow.escapesByTagAlone(tag)) abortCompilation(
        "a stack local is used by an escaping tag: alloc_inst={d} use={d} tag={s}",
        .{ @intFromEnum(operand), @intFromEnum(user), @tagName(tag) },
    );
    if (graph.crossesSuspend(&emission_order.pos_of, layout.allocAnchor(operand), user)) abortCompilation(
        "a stack local is used in a later segment: alloc_inst={d} use={d} tag={s}",
        .{ @intFromEnum(operand), @intFromEnum(user), @tagName(tag) },
    );
}

/// A stack local named by an instruction the emitter appended has no graph node to ask about, so
/// only the one shape the pass writes is allowed: a store that writes the address value into a
/// slot. Anything else is the access this assertion exists to catch.
fn assertAppendedStackUse(sema: *const Sema, operand: Air.Inst.Index, user: Air.Inst.Index) void {
    switch (AirView.tagOf(sema, user)) {
        // A source branch's value is now carried as the branch argument of the emitted `z_br`.
        // The source `.br` is the node the pointer-flow closure classified as a derivation into
        // the target block parameter; the emitted branch just splices that edge at the same
        // transfer point and reads no memory behind the address.
        .z_br => {
            const pl_op = InstView.dataAs(sema, user, .pl_op);
            if (pl_op.operand.toIndexAllowNone() == operand) return;
            abortCompilation(
                "a stack local is a pass-appended z_br operand but not its branch argument: alloc_inst={d} jump={d}",
                .{ @intFromEnum(operand), @intFromEnum(user) },
            );
        },
        .store, .store_safe => {
            const bin = InstView.dataAs(sema, user, .bin_op);
            // The appended stores the pass builds write the address *value* into a slot; a
            // store whose destination is the stack local itself would be an access this
            // check cannot classify (it has no graph node), so it is refused here too.
            if (bin.lhs.toIndexAllowNone()) |lhs| {
                if (lhs == operand) abortCompilation(
                    "a stack local's storage is a pass-appended store target: alloc_inst={d} store={d}",
                    .{ @intFromEnum(operand), @intFromEnum(user) },
                );
            }
            if (bin.rhs.toIndexAllowNone() == operand) return;
            abortCompilation(
                "a stack local is a pass-appended store operand but not its value: alloc_inst={d} store={d}",
                .{ @intFromEnum(operand), @intFromEnum(user) },
            );
        },
        else => abortCompilation(
            "a stack local is used by a pass-appended tag: alloc_inst={d} use={d} tag={s}",
            .{ @intFromEnum(operand), @intFromEnum(user), @tagName(AirView.tagOf(sema, user)) },
        ),
    }
}

/// Every frame field pointer the pass derives directly from the frame base, plus the result
/// pointer, must claim exactly the alignment the storage guarantees, and nothing more.
///
/// The layout side of the same promise is `FrameLayout.requireSlotAlign`: a slot whose declaration
/// asks for more than its type's alignment records that on the frame tuple's field metadata, which
/// is what lets the pointers here keep the natural type instead of encoding the demand twice. An
/// over-aligned claim is a lie LLVM acts on: for a `@Vector` slot it becomes an aligned move that
/// faults as soon as the buffer lands low.
///
/// The frame arrives as the byte slice `spawn_alloc` returned, and the result pointer a callee writes
/// through points into its caller's frame for the same reason. The frame base cast is not checked
/// itself, since nothing dereferences it; every `struct_field_ptr` taken directly from it is,
/// together with the result pointer. Pointers derived further -- the per-arm child-frame casts and
/// anything a user `bitcast`s afterwards -- are outside this check. The pass builds the child-frame
/// chain from the same `naturalPtrType` helper, and following arbitrary user casts would reject the
/// alignment the source asked for on a promoted local: a `*@Vector(4, u32)` claims the vector
/// alignment by construction (`tests/vector-value-cross.zig`). The allocation is requested with the
/// alignment of both halves and the frame offset is padded up to it, so a direct slot pointer
/// claiming anything the frame does not guarantee is a regression.
///
/// Returns a failure like `check` when one of those pointers carries the wrong alignment.
fn checkSlotAlign(self: *const EmittedBody) FailureChannel.Error!void {
    const sema = self.sema;
    const zcu = sema.pt.zcu;
    const view = AirView.of(sema);
    for (self.body) |inst| {
        const from_frame = switch (AirView.tagOf(sema, inst)) {
            .struct_field_ptr => blk: {
                const field = InstView.payloadAs(sema, inst, .ty_pl_struct_field);
                const base = field.struct_operand.toIndexAllowNone() orelse break :blk false;
                break :blk base == self.frame_base_inst;
            },
            else => false,
        };
        const is_result_ptr = if (self.result_ptr_inst) |idx| inst == idx else false;
        if (!from_frame and !is_result_ptr) continue;
        const ty = view.typeOfIndex(inst, &zcu.intern_pool);
        const want = try TypeFacts.naturalPtrType(sema.pt, ty.childType(zcu));
        if (ty.toIntern() != want.toIntern()) {
            return self.failure_sink.fail(.emittedBody(.slot_align, "use_tag={s}", .{@tagName(AirView.tagOf(sema, inst))}));
        }
    }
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
/// over-wide claim. Two boundaries are deliberate. The walk looks at every store and recognizes only
/// destinations whose element type names a whole hidden region; it does not ask which instruction
/// emitted the store. A typed bulk copy (`@memcpy` over a laundered `[]@Task()`) is user-reachable
/// and would turn this tripwire into an internal abort on someone else's program, while a byte-level
/// copy through a `[*]u8` carries no typed region to recognize -- such programs are already outside
/// the runtime's contract, and no type-level gate can follow a laundered pointer. A user *store* to
/// either region needs no coverage here for the same reason it needs none elsewhere: the frontend
/// refuses it by type (`cannot assign to the whole @Task()`), whatever the pointer was cast from.
pub fn assertHiddenRegionsStayTyped(
    sema: *Sema,
    body: []const Air.Inst.Index,
    task_ty: ?Type,
    frame_ty: Type,
) void {
    const zcu = sema.pt.zcu;
    const ip = &zcu.intern_pool;
    const view = AirView.of(sema);
    const state_ty: ?Type = if (task_ty) |head| head.fieldType(TaskAbi.Layout.state, zcu) else null;
    for (body) |inst| {
        const tag = AirView.tagOf(sema, inst);
        const dest: Air.Inst.Ref = switch (tag) {
            .store, .store_safe => InstView.dataAs(sema, inst, .bin_op).lhs,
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
                if (InstView.dataAs(sema, inst, .bin_op).lhs.toIndexAllowNone()) |lhs| @tagName(AirView.tagOf(sema, lhs)) else "const",
                if (InstView.dataAs(sema, inst, .bin_op).rhs.toIndexAllowNone()) |rhs| @tagName(AirView.tagOf(sema, rhs)) else "const",
            });
        }
        if (hits_task) {
            abortCompilation("z lowering wrote the task head as a whole (use_tag={s})", .{@tagName(tag)});
        }
    }
}

fn dominanceHolds(enter: []const u32, exit: []const u32, dominator: u32, block: u32) bool {
    return enter[dominator] <= enter[block] and exit[block] <= exit[dominator];
}

/// `no_position` is the "no run" answer in the per-node position tables (`first_pos`, `last_pos`);
/// `no_node` is the "no such node" answer for node ids. Both spell `std.math.maxInt(u32)`: one
/// value, one name per domain, so a comparison stays inside the question its table answers.
const no_position: u32 = std.math.maxInt(u32);

/// Assert that `SuspensionGraph` and the emitted body describe the same control flow, in both
/// directions.
///
/// The graph is derived from the emission order before the frame exists, and the frame is sized from
/// it. An edge the body performs but the graph lacks lets `can_reach_suspend` and `cut_rows` walk a
/// graph with a hole in it: a value then crosses a suspension in a register, and the read after the
/// resume finds the storage the suspension destroyed. An edge the graph derives but the body never
/// performs only costs a frame slot nobody needed. Neither is a program shape -- the recording and
/// the emitter descend by tag, so no input can make them disagree -- and neither can travel back as
/// a refusal: a refusal reads as an unsupported shape and sends the reader looking at their own
/// program (`assertAllocPlacements` draws the same line).
///
/// The truth is the flat body. `collectBlockTargets` answers which blocks it hands control to, and
/// the emitter's origin marks answer which instruction's arm laid each transfer down. Rebuilding
/// that answer from a plan label table would compare the emitter's input with the branch it emitted.
///
/// Instructions are not the unit of comparison, runs are. A source branch, a container entry
/// branch, a lowered try stand-in and an explicit terminator run may belong to an AIR node that has
/// no instruction of its own in the flat body -- the emitter replaces the source form with a label,
/// a `z_br` or a stand-in pair. The derived edges are compressed through nodes the emitter gave no
/// run to (elided members, a lowered-try container) to the next node that has one, and one transfer
/// answers for the whole chain. That is also why the check is silent about which tags the emitter
/// elides: elision changes the compression, not the answer.
///
/// A new edge shape is proven by the corpus, not by a unit test: this comparison needs a shape that
/// actually emits the transfer. Add the corpus case and let this assertion see it before relying on
/// the check.
pub fn assertGraphEdges(
    sema: *const Sema,
    body: []const Air.Inst.Index,
    marks: []const OriginMarks.Mark,
    emission_order: *const EmissionOrder,
    body_tree: *const BodyTree,
    graph: *const SuspensionGraph,
    gpa: std.mem.Allocator,
) Zcu.SemaError!void {
    if (body.len == 0) return;
    var origins = try OriginMarks.resolve(gpa, marks, body.len);
    defer origins.deinit(gpa);
    var scan = try scanBlocks(sema, body, gpa);
    defer scan.deinit(gpa);
    if (scan.duplicate_label) |id| abortCompilation(
        "the emitted body has two labels with one id: label_id={d} pos_len={d}",
        .{ id, body.len },
    );
    var block_edges = try buildBlockEdges(sema, body, &scan.blocks, gpa);
    defer block_edges.deinit(gpa);

    // A node is attributed when some run of the body belongs to it. That set is what the compression
    // stops at: a source branch and a suspend point are attributed without having an instruction in
    // the body (their lowering is a `z_br`, a call sequence), and their derived edges are the ones a
    // single transfer of the flat body implements. A container is not: every position of its child
    // body's label is framing, so control passes through the container inside one transfer too.
    const node_count: u32 = @intCast(emission_order.order.items.len);
    var attributed = try std.DynamicBitSetUnmanaged.initEmpty(gpa, node_count);
    defer attributed.deinit(gpa);
    const first_pos = try gpa.alloc(u32, node_count);
    defer gpa.free(first_pos);
    const last_pos = try gpa.alloc(u32, node_count);
    defer gpa.free(last_pos);
    @memset(first_pos, no_position);
    @memset(last_pos, no_position);
    for (0..body.len) |pos| {
        const origin = origins.at(@intCast(pos));
        const node = emission_order.pos_of.get(origin) orelse continue;
        if (first_pos[node] == no_position) first_pos[node] = @intCast(pos);
        last_pos[node] = @intCast(pos);
        attributed.set(node);
    }

    var witnessed: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer witnessed.deinit(gpa);
    var targets: std.ArrayListUnmanaged(u32) = .empty;
    defer targets.deinit(gpa);
    const stamps = try gpa.alloc(u32, node_count);
    defer gpa.free(stamps);
    @memset(stamps, 0);
    const stack = try gpa.alloc(u32, node_count);
    defer gpa.free(stack);
    var reachable = try reachableBlocks(&scan.blocks, &block_edges, gpa);
    defer reachable.deinit(gpa);

    var edge_check: EdgeCheck = .{
        .sema = sema,
        .body = body,
        .blocks = &scan.blocks,
        .block_edges = &block_edges,
        .pos_of = &emission_order.pos_of,
        .emission_order = emission_order,
        .body_tree = body_tree,
        .graph = graph,
        .origins = &origins,
        .attributed = &attributed,
        .first_pos = first_pos,
        .last_pos = last_pos,
        .reachable = &reachable,
        .witnessed = &witnessed,
        .targets = &targets,
        .stamps = stamps,
        .stack = stack,
        .gpa = gpa,
    };
    try edge_check.run();
}

/// The blocks the entry reaches over the same successor relation the edge check reads. An edge into
/// a block this set does not name is a path no execution takes.
fn reachableBlocks(blocks: *const Blocks, block_edges: *const BlockEdges, gpa: std.mem.Allocator) !std.DynamicBitSetUnmanaged {
    const block_count = blocks.starts.items.len;
    var reachable = try std.DynamicBitSetUnmanaged.initEmpty(gpa, block_count);
    errdefer reachable.deinit(gpa);
    const stack = try gpa.alloc(u32, block_count);
    defer gpa.free(stack);
    var len: usize = 0;
    stack[len] = 0;
    len += 1;
    reachable.set(0);
    while (len > 0) {
        len -= 1;
        const block = stack[len];
        for (block_edges.edges.items[block_edges.start[block]..block_edges.start[block + 1]]) |next| {
            if (reachable.isSet(next)) continue;
            reachable.set(next);
            stack[len] = next;
            len += 1;
        }
    }
    return reachable;
}

/// The key one transfer is remembered under: the source node in the high half, the target in the
/// low half. Node ids are indices into the emission order, so both halves fit.
fn edgeKey(from: u32, to: u32) u64 {
    return (@as(u64, from) << 32) | to;
}

/// One edge check's state. Every table is borrowed, so the entry point keeps ownership and this
/// struct releases nothing.
const EdgeCheck = struct {
    sema: *const Sema,
    body: []const Air.Inst.Index,
    blocks: *const Blocks,
    block_edges: *const BlockEdges,
    pos_of: *const InstTable,
    emission_order: *const EmissionOrder,
    body_tree: *const BodyTree,
    graph: *const SuspensionGraph,
    origins: *const OriginMarks.Table,
    /// The nodes some run of the body belongs to. Both directions iterate these, and the compression
    /// below stops at them: a source branch, a container entry branch and a suspend point open a
    /// run without having an instruction of their own in the body; a lowered-try container and an
    /// elided member open none.
    attributed: *const std.DynamicBitSetUnmanaged,
    first_pos: []const u32,
    /// The last position each node's run reaches. A suspend point's continuation label opens a
    /// block inside that run, which is where the drive re-enters the body.
    last_pos: []const u32,
    reachable: *const std.DynamicBitSetUnmanaged,
    /// The transfers already accounted for, keyed by `edgeKey`: one direction records them, the
    /// other asks whether every derived edge had one.
    witnessed: *std.AutoHashMapUnmanaged(u64, void),
    targets: *std.ArrayListUnmanaged(u32),
    /// Visit stamps and the stack for the compression walk.
    stamps: []u32,
    stack: []u32,
    generation: u32 = 0,
    gpa: std.mem.Allocator,

    fn run(self: *EdgeCheck) Zcu.SemaError!void {
        try self.checkTransfers();
        try self.checkDerived();
    }

    fn blockEnd(self: *const EdgeCheck, block: u32) usize {
        return if (block + 1 < self.blocks.starts.items.len) self.blocks.starts.items[block + 1] else self.body.len;
    }

    fn blockTargets(self: *const EdgeCheck, block: u32) []const u32 {
        const start = self.block_edges.start[block];
        return self.block_edges.edges.items[start..self.block_edges.start[block + 1]];
    }

    /// The run that ends inside `block`: the instruction whose arm laid its terminator down.
    fn sourceNode(self: *const EdgeCheck, block: u32) u32 {
        return self.pos_of.get(self.origins.at(@intCast(self.blockEnd(block) - 1))) orelse EmissionOrder.no_node;
    }

    /// The run a block starts in: the first position of it whose origin is a node.
    ///
    /// Body labels and join labels carry no run of their own. A body's predecessors are whichever arm
    /// branches here and the drive's dispatch, which is not part of this body; a join's are whichever
    /// arms broke out. Naming one of them would hide the others, so the scan passes those positions
    /// and answers with the member whose code actually begins there. When that member is the
    /// transfer's own source, the caller's same-origin skip says the block continues one run rather
    /// than starting another.
    ///
    /// A block with no such position belongs to the pass's own framing: the shared exit tail, a call
    /// site's yielded edge, the drive dispatch in front of the entry label. A chain of blocks that
    /// each hand control to exactly one neighbour is followed to the first that has one; a chain
    /// that ends without one answers `no_node`.
    fn entryNode(self: *const EdgeCheck, block: u32) u32 {
        var current = block;
        var hops: usize = 0;
        while (hops <= self.blocks.starts.items.len) : (hops += 1) {
            var pos = self.blocks.starts.items[current];
            const end = self.blockEnd(current);
            while (pos < end) : (pos += 1) {
                if (self.pos_of.get(self.origins.at(@intCast(pos)))) |node| return node;
            }
            const targets = self.blockTargets(current);
            if (targets.len != 1) return EmissionOrder.no_node;
            current = targets[0];
        }
        return EmissionOrder.no_node;
    }

    /// The instruction a block starts executing: the first position that carries an instruction of
    /// the emission order. Unlike `entryNode` this is about what the backend will run, not about
    /// which run the block belongs to; the resume rule asks it of a continuation label, where the
    /// block's opening position is the label itself.
    fn firstLaidNode(self: *const EdgeCheck, block: u32) u32 {
        var current = block;
        var hops: usize = 0;
        while (hops <= self.blocks.starts.items.len) : (hops += 1) {
            var pos = self.blocks.starts.items[current];
            const end = self.blockEnd(current);
            while (pos < end) : (pos += 1) {
                if (self.pos_of.get(self.body[pos])) |node| return node;
            }
            const targets = self.blockTargets(current);
            if (targets.len != 1) return EmissionOrder.no_node;
            current = targets[0];
        }
        return EmissionOrder.no_node;
    }

    /// One direction: every transfer the body performs between two runs is an edge the graph
    /// derived. A run that continues across a label is not a transfer -- a call site's child-frame
    /// setup falls into the continuation its resume edge enters, and both halves are that site's own
    /// lowering -- so the two sides are compared by origin, not by position.
    fn checkTransfers(self: *EdgeCheck) Zcu.SemaError!void {
        for (0..self.blocks.starts.items.len) |block_usize| {
            const block: u32 = @intCast(block_usize);
            const start = self.blocks.starts.items[block];
            const end = self.blockEnd(block);
            var previous = self.origins.at(@intCast(start));
            var pos = start + 1;
            while (pos < end) : (pos += 1) {
                const origin = self.origins.at(@intCast(pos));
                if (origin == previous) continue;
                if (self.pos_of.get(previous)) |from| {
                    if (self.pos_of.get(origin)) |to| try self.expect(from, to);
                }
                previous = origin;
            }
            const from = self.sourceNode(block);
            if (from == EmissionOrder.no_node) continue;
            const last_origin = self.origins.at(@intCast(end - 1));
            for (self.blockTargets(block)) |next| {
                if (self.origins.at(self.blocks.starts.items[next]) == last_origin) continue;
                const to = self.entryNode(next);
                if (to == EmissionOrder.no_node) continue;
                try self.expect(from, to);
            }
        }
    }

    /// Assert that `from` derives an edge to `to`, and record the transfer so the other direction
    /// can ask whether that edge was used.
    fn expect(self: *EdgeCheck, from: u32, to: u32) Zcu.SemaError!void {
        try self.collectTargets(from);
        if (std.mem.indexOfScalar(u32, self.targets.items, to) != null) {
            try self.witnessed.put(self.gpa, edgeKey(from, to), {});
            return;
        }
        const from_inst = self.emission_order.order.items[from];
        const to_inst = self.emission_order.order.items[to];
        abortCompilation(
            "the emitted body transfers where the graph derives no edge: from_inst={d} from_tag={s} to_inst={d} to_tag={s}",
            .{
                @intFromEnum(from_inst), @tagName(AirView.tagOf(self.sema, from_inst)),
                @intFromEnum(to_inst),   @tagName(AirView.tagOf(self.sema, to_inst)),
            },
        );
    }

    /// The other direction: every edge out of a run the body has must be a transfer it performs.
    ///
    /// Two shapes are owed nothing here. A suspend point's continuation is entered by the drive
    /// dispatch, which is not part of this body, so its edge is checked against the block its
    /// continuation label opens instead. And an edge into a block the entry cannot reach is not owed
    /// a transfer either: unreachable blocks are emitted all the same (a switch's case bodies are
    /// laid down whether or not the operand's type leaves a comparison to make), and the graph's
    /// path through one is an over-approximation the placement may keep.
    fn checkDerived(self: *EdgeCheck) Zcu.SemaError!void {
        const node_count: u32 = @intCast(self.emission_order.order.items.len);
        var node: u32 = 0;
        while (node < node_count) : (node += 1) {
            if (!self.attributed.isSet(node)) continue;
            try self.collectTargets(node);
            for (self.targets.items) |to| {
                if (self.witnessed.contains(edgeKey(node, to))) continue;
                if (self.resumeNames(node, to)) continue;
                if (!self.reachable.isSet(self.blocks.block_of_pos[self.first_pos[to]])) continue;
                const from_inst = self.emission_order.order.items[node];
                const to_inst = self.emission_order.order.items[to];
                abortCompilation(
                    "the graph derives an edge the emitted body never performs: from_inst={d} from_tag={s} to_inst={d} to_tag={s} to_block={d}",
                    .{
                        @intFromEnum(from_inst),                      @tagName(AirView.tagOf(self.sema, from_inst)),
                        @intFromEnum(to_inst),                        @tagName(AirView.tagOf(self.sema, to_inst)),
                        self.blocks.block_of_pos[self.first_pos[to]],
                    },
                );
            }
        }
    }

    /// Whether `to` is where the drive re-enters `node`: the derived resume edge of a suspend point,
    /// whose continuation label opens a block in the point's own run. No transfer inside the body
    /// can witness that edge, because the dispatch that takes it belongs to the driver.
    fn resumeNames(self: *const EdgeCheck, node: u32, to: u32) bool {
        if (!self.graph.isSuspendPoint(node)) return false;
        if (self.graph.resumeOf(node) != to) return false;
        if (self.last_pos[node] == no_position) return false;
        return self.firstLaidNode(self.blocks.block_of_pos[self.last_pos[node]]) == to;
    }

    /// The runs a derived edge chain reaches from `node`: follow the edges, pass through the nodes
    /// the emitter gave no run of their own, and stop at the first node that has one.
    ///
    /// Two kinds of node are passed. A member the emitter elides (`arg`, `ret_ptr`, a container's
    /// head) opens no run at all, and a lowered-try container opens none either: its stand-in pair
    /// carries the edges without an instruction of the container's own. Both are what the flat body
    /// compresses away, so the transfer that was emitted stands for the whole chain.
    fn collectTargets(self: *EdgeCheck, node: u32) Zcu.SemaError!void {
        self.targets.clearRetainingCapacity();
        self.nextGeneration();
        var len: usize = 0;
        for (self.successors(node)) |successor| {
            if (self.attributed.isSet(successor)) {
                try self.targets.append(self.gpa, successor);
                continue;
            }
            if (self.stamps[successor] == self.generation) continue;
            self.stamps[successor] = self.generation;
            self.stack[len] = successor;
            len += 1;
        }
        while (len > 0) {
            len -= 1;
            const current = self.stack[len];
            for (self.successors(current)) |successor| {
                if (self.attributed.isSet(successor)) {
                    try self.targets.append(self.gpa, successor);
                    continue;
                }
                if (self.stamps[successor] == self.generation) continue;
                self.stamps[successor] = self.generation;
                self.stack[len] = successor;
                len += 1;
            }
        }
    }

    fn successors(self: *const EdgeCheck, node: u32) []const u32 {
        return self.graph.succ[self.graph.offsets[node]..self.graph.offsets[node + 1]];
    }

    /// Stamps start at zero and are compared against a generation that starts at zero, so the first
    /// walk bumps it. A wrap would make every stamp visible at once, which would hide targets for
    /// the rest of the body; clearing them costs one pass and keeps the answer right.
    fn nextGeneration(self: *EdgeCheck) void {
        if (self.generation == std.math.maxInt(u32)) {
            @memset(self.stamps, 0);
            self.generation = 1;
            return;
        }
        self.generation += 1;
    }
};

test "the dominator intervals answer dominance over a diamond" {
    const gpa = std.testing.allocator;
    // The visibility test asks `enter[D] <= enter[B] and exit[B] <= exit[D]`, so the answer is checked
    // through that relation rather than through the numbering the walk happens to produce.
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
    for (0..4) |block| try std.testing.expect(dominanceHolds(&enter, &exit, 0, @intCast(block)));
    try std.testing.expect(!dominanceHolds(&enter, &exit, 1, 3));
    try std.testing.expect(!dominanceHolds(&enter, &exit, 2, 3));
    try std.testing.expect(!dominanceHolds(&enter, &exit, 1, 2));
    try std.testing.expect(!dominanceHolds(&enter, &exit, 2, 1));
    try std.testing.expect(!dominanceHolds(&enter, &exit, 3, 1));
    try std.testing.expect(!dominanceHolds(&enter, &exit, 3, 2));
}

test "a back edge and a self loop leave the loop body under its header" {
    const gpa = std.testing.allocator;
    // 0 -> 1, 1 -> 2, 2 -> 1 (back edge), 2 -> 2 (self loop), 2 -> 3
    const edges = [_]u32{ 1, 2, 1, 2, 3 };
    const edge_start = [_]u32{ 0, 1, 2, 5, 5 };
    var enter: [4]u32 = undefined;
    var exit: [4]u32 = undefined;
    var reachable = try dominatorIntervals(gpa, 4, &edges, &edge_start, &enter, &exit);
    defer reachable.deinit(gpa);
    for (0..4) |block| try std.testing.expect(reachable.isSet(block));
    try std.testing.expect(dominanceHolds(&enter, &exit, 0, 3));
    // The header dominates the body and everything the body reaches.
    try std.testing.expect(dominanceHolds(&enter, &exit, 1, 2));
    try std.testing.expect(dominanceHolds(&enter, &exit, 1, 3));
    // The body does not dominate the header: the entry reaches it without going through the body.
    try std.testing.expect(!dominanceHolds(&enter, &exit, 2, 1));
}

test "an irreducible loop keeps both entries out of each other's dominator subtree" {
    const gpa = std.testing.allocator;
    // 0 -> 1, 0 -> 2, 1 -> 2, 2 -> 1, 1 -> 3, 2 -> 4. Blocks 1 and 2 form a cycle with two
    // entries from 0, so neither dominates the other; each still dominates the block only it
    // reaches. The iterative idom walk has to settle this without a reducible header.
    const edges = [_]u32{ 1, 2, 2, 3, 1, 4 };
    const edge_start = [_]u32{ 0, 2, 4, 6, 6, 6 };
    var enter: [5]u32 = undefined;
    var exit: [5]u32 = undefined;
    var reachable = try dominatorIntervals(gpa, 5, &edges, &edge_start, &enter, &exit);
    defer reachable.deinit(gpa);
    for (0..5) |block| try std.testing.expect(reachable.isSet(block));
    for (0..5) |block| try std.testing.expect(dominanceHolds(&enter, &exit, 0, @intCast(block)));
    try std.testing.expect(!dominanceHolds(&enter, &exit, 1, 2));
    try std.testing.expect(!dominanceHolds(&enter, &exit, 2, 1));
    try std.testing.expect(dominanceHolds(&enter, &exit, 1, 3));
    try std.testing.expect(dominanceHolds(&enter, &exit, 2, 4));
    try std.testing.expect(!dominanceHolds(&enter, &exit, 3, 4));
    try std.testing.expect(!dominanceHolds(&enter, &exit, 4, 3));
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
    try std.testing.expectEqual(no_interval, enter[2]);
    try std.testing.expectEqual(no_interval, exit[2]);
    // `DefinitionVisibility` consults `reachable` before the intervals, so the sentinel never decides a
    // question on its own; this pins that it cannot answer `true` by accident either way.
    try std.testing.expect(!(enter[2] <= enter[1] and exit[1] <= exit[2]));
    try std.testing.expect(!(enter[1] <= enter[2] and exit[2] <= exit[1]));
}

// An empty body used to leave `verify` early and pass the commit gate; it must reach the exit-pair
// check and be refused as a malformed body. The empty path deliberately touches neither the AIR nor
// the block scan, so the test can run it without a live `Sema`.
test "an empty emitted body is refused at the exit-pair check" {
    var sink: FailureChannel.FailureSink = .{};
    var emitted: EmittedBody = .{
        .sema = undefined,
        .body = &.{},
        .frame_base_inst = undefined,
        .result_ptr_inst = null,
        .done_label = 0,
        .yield_label = 1,
        .missed_refs = &.{},
        .gpa = std.testing.allocator,
        .failure_sink = &sink,
    };
    try std.testing.expectError(error.ZLoweringFail, emitted.verify());
    try std.testing.expectEqualStrings("emit-verify-exit-pair", sink.first.?.debugDetail());
}

test "the z switch edge walk adds every case and else label" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.gpa = gpa;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);
    var writer: AirWriter = .{ .sema = &sema };

    const cases = [_]AirWriter.ZSwitchCasePlan{
        .{ .items = &.{}, .ranges = &.{}, .label = 1, .hint = .none },
        .{ .items = &.{}, .ranges = &.{}, .label = 2, .hint = .none },
    };
    const inst = try writer.appendZSwitchBr(@enumFromInt(9), &cases, 3, .none);
    const body = [_]Air.Inst.Index{inst};

    var label_block: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer label_block.deinit(gpa);
    try label_block.put(gpa, 1, 1);
    try label_block.put(gpa, 2, 2);
    try label_block.put(gpa, 3, 3);

    var out: std.ArrayListUnmanaged(u32) = .empty;
    defer out.deinit(gpa);
    try collectBodyTargets(&sema, &body, &label_block, gpa, &out);
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, out.items);
}
