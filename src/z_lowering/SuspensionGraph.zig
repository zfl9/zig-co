//! Suspension graph in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const BodyTree = @import("./BodyTree.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstTable = @import("./InstTable.zig");
const BodyKind = BodyTree.BodyKind;
const alwaysAssert = FailureChannel.alwaysAssert;
const log = FailureChannel.log;

/// The control-flow graph of the emission order with its suspend points marked, and the rows that
/// answer the question every placement rule asks: does this read execute with the definition that
/// produced the value, or in a later segment?
///
/// Nodes are indices into `EmissionOrder.order`, so a node id is also the emission position of the
/// instruction. Edges are the branches the emitter will lay down, derived from the member links the
/// emission order recorded: the graph describes the emitted body without the emitter having run, which
/// it cannot, because the emitter needs the frame this graph sizes.
///
/// A "segment" is one suspension-free stretch of the emitted body: a path through the graph that
/// crosses no suspend point. A suspend point is a *potential* suspension, so it ends a segment even
/// when a `zcall`'s callee returns done; a `@yield` ends both the segment and the drive, while a
/// `zcall` ends the drive only when the callee yields. One drive can therefore execute several
/// segments, and a loop can execute one segment several times. A read executes with the value only
/// when both halves hold, and each half alone is wrong in a way the corpus has a shape for:
///   * the read is reachable from the definition at all (`reaches`). A cleanup body is entered from
///     the cancel arm and from no ordinary instruction, so nothing reaches it: the read executes in
///     the cancel drive, after the owning call site suspended, and sees the value only through the
///     storage the producing segment wrote before it suspended (the state that call site paused on).
///     Without this half a def read only there would look like it never leaves its segment.
///   * no suspend point lies on a path from the definition to the read (`can_reach_suspend` against
///     `cut_rows`). Reachability alone would accept a read at the loop head that the back edge carries
///     past a suspension, and that read gets the storage the suspension destroyed.
///
/// The graph constructor (`build`) is the single place a new suspend point or
/// control-flow tag is taught to this graph. A missing suspend point owns no bit and cuts no
/// segment; a missing edge lets a fixed point skip a path. Both are silent, so a new shape arrives
/// with its edge and a corpus case that flips a placement verdict.
const SuspensionGraph = @This();

gpa: std.mem.Allocator,
/// Successor lists in compressed form: `succ[offsets[node]..offsets[node + 1]]`, zero-length for
/// an instruction control does not leave.
offsets: []u32 = &.{},
succ: []u32 = &.{},
/// Words per suspend-set row: the suspend-point count rounded up to whole words.
row_words: usize = 0,
/// Suspend points reachable from a node.
can_reach_suspend: []u64 = &.{},
/// The node a suspend point resumes at, `no_node` for every other node. It is what lets a `zcall`
/// result and a `@yield` resume value start their live range after the resume instead of at the
/// instruction that produced them.
resume_of: []u32 = &.{},
/// The suspend point a node is, as the bit it owns in every `can_reach_suspend` and `cut_rows`
/// row, `no_node` for every other node. A value a suspend point delivers must not be reported as
/// crossing that same point: it comes into existence on the far side of it.
///
/// Not `FlatPlan.suspend_ordinal_of`: that one numbers the resume `pc` cases in body-scan order
/// and ends up in the frame; this one is a bit position in the reach rows, follows emission order,
/// and never leaves this graph. Sharing the word would invite a body that passes one for the other.
suspend_bit: []u32 = &.{},
/// Suspend node per bit; the seed of the resume-reach sweep and of `cut_rows`.
suspend_nodes: []u32 = &.{},
/// Whether a node is a `@yield`. Its out-edge goes to the continuation, which belongs to the next
/// drive, so the same-drive cycle query does not expand it. A `zcall` out-edge stays: a child that
/// finishes synchronously continues in the caller's drive.
is_yield: []bool = &.{},
/// Whether a node is the continuation of some suspend point. Drive-entry roots are the entry body's
/// first node plus every continuation.
is_continuation: []bool = &.{},
/// Reverse successor lists in compressed form: `pred[pred_offsets[node]..pred_offsets[node + 1]]`.
/// The drive-root query walks backwards from a reader.
pred_offsets: []u32 = &.{},
pred: []u32 = &.{},
/// Scratch for the cycle, drive-root and placement walks. They never nest, so they share one
/// generation stamp array and one stack; `query_generation` is bumped per query. `ensureScratch`
/// reuses the stack for its reach DFS and its `cut_rows` worklist.
query_seen: []u32 = &.{},
query_stack: []u32 = &.{},
query_generation: u32 = 0,
/// The rows one placement question needs, cached across the reads of one definition.
cache: QueryCache = .{},

/// The placement paths that report a `live-across-suspend` record, one member each. The kind is a
/// closed set because the event's shape is a contract the `live-across-suspend-reach` gate reads: a
/// producer that invented a name would print a line the gate counts under no key, and the count it
/// was meant to contribute would vanish from a total that still looked complete.
///
/// The member answers "which placement path asked", not "which frame slot the value lands in".
/// `alloc` and `register_value` happen to name a `FrameSlotSource`, `z_value` and `container` do not:
/// a call result and a `@yield` resume value share `z_value` because they share the segment query
/// (`Placement.zInstResultStaysInSegment`) even though the frame files them under two sources.
/// Giving that predicate two kinds would make the log say more than the predicate knows.
///
/// Not `pub`: the callers pass an inferred enum literal, so no other file names this type. The log
/// token is what they share, not the declaration.
const LiveAcrossSuspendKind = enum {
    alloc,
    /// The value a z instruction produces: a call result or a `@yield` resume value.
    z_value,
    container,
    register_value,

    fn token(self: LiveAcrossSuspendKind) []const u8 {
        return @tagName(self);
    }
};

/// Record one read the graph separates from its anchor by a back edge, and answer whether the read
/// lies beyond a suspension at all. The four placement paths all ask the same question of the same
/// graph, so they all come through here: a miss in one of them would be a value that silently stopped
/// being counted, and a second copy of the `back_edge` test is where that divergence would start.
///
/// `use_inst` is the read and `anchor` is the instruction whose storage has to reach it -- the
/// definition for a local and a spilled value, the delivering instruction for a call result and a
/// container. The answer is `true` for every crossing, `unknown` included: the caller decides what a
/// crossing costs, but none of them may disagree about what counts as one.
///
/// This is the placement family's entry point, not a general graph query. The event is part of the
/// measurement of why a value left the stack, so a consumer that is not placing a value -- the
/// `assertAllocPlacements` audit -- asks `crossesSuspend` instead; the read-to-read comparison asks
/// `isSameSegment`, because a read is not a definition and is not shifted to the continuation.
/// Recording the event in either place would count one decision twice.
///
/// Unlike `crossesSuspend`, this form writes the event as well as answering the question: the name
/// is the event's token, and the boolean is the same crossing the event explains. It is a free
/// function only because `LiveAcrossSuspendKind` is private -- callers pass an inferred literal and
/// share the token, not the type.
pub fn liveAcrossSuspend(
    graph: *SuspensionGraph,
    pos_of: *const InstTable,
    kind: LiveAcrossSuspendKind,
    anchor: Air.Inst.Index,
    use_inst: Air.Inst.Index,
) bool {
    const answer = graph.classifyCrossing(pos_of, anchor, use_inst);
    // A back-edge crossing is the shape a position comparison cannot see: the read sits before the
    // suspension in emission order and the loop brings it around to run again after it. That is the
    // only crossing this event names -- `forward` is visible to a position comparison, so counting it
    // here would report every ordinary crossing twice. A read the anchor never reaches is not this
    // shape either: `classifyFromStart` places it by emission order alone, and the frame slot it needs
    // is the cancel drive's, so it is a crossing for the caller and no event here.
    if (answer.reachable and answer.crossing == .back_edge) {
        log.debug("live-across-suspend: kind={s} use_inst={d} anchor={d}", .{
            kind.token(), @intFromEnum(use_inst), @intFromEnum(anchor),
        });
    }
    return answer.crossing != .none;
}

/// Which suspend points stand between a definition and a read, and in which direction they lie. The
/// placement rules ask whether the answer is `none`: that is the answer that keeps the storage on the
/// stack. `forward` and `back_edge` name the direction in emission order, and `back_edge` is the
/// shape `live-across-suspend` records. `unknown` is the conservative answer for a question the graph
/// cannot answer, and it counts as a crossing.
///
/// A suspend point is one node shared by its two sides, and the sides are seeded differently: a
/// definition there becomes available at the continuation (`availabilityPoint`), while a read there
/// executes before the suspension. `classifySuspendCrossing` asks the definition form;
/// `classifyReadToRead` asks between two reads.
const SuspendCrossing = enum {
    /// No suspend point lies on any path from the definition to the read: one segment holds both, and
    /// the storage keeps its stack home. A single arm that crosses a suspend point is enough to deny
    /// it, because on that arm the value is live across the possible suspension.
    none,
    /// A suspend point between them in emission order. A position comparison sees this shape, but it
    /// cannot see `back_edge`; that is why the criterion is graph reachability, not position.
    ///
    /// A read the anchor never reaches answers `forward` when emission order puts it after the anchor.
    /// There is no suspend point to name on that shape, and both callers of the classification only
    /// ask whether the answer is `none`, so the direction is all that is left to report. The caller
    /// distinguishes the shape only where the answer is an event (`CrossingAnswer.reachable`).
    forward,
    /// A suspend point laid down *after* the read that reaches it again around a cycle, so the second
    /// execution of the read happens on the far side of it. Emission order cannot express this: the
    /// read is written down once and the back edge is what re-executes it.
    ///
    /// An unreachable read laid down *before* the anchor answers `back_edge` by position, for the same
    /// reason it answers `forward` above: no suspend point exists to name. `liveAcrossSuspend` keeps
    /// the two apart through `CrossingAnswer.reachable`, so the event only names the cycle shape.
    back_edge,
    /// The graph cannot answer: one side is not a node of the graph, or the suspend point at the
    /// definition has no continuation the emitter wrote, so no segment follows it. A frame slot costs
    /// bytes; a read of storage a suspension destroyed is a wrong answer.
    unknown,
};

/// One query's answer: where a suspend point lies relative to the anchor and the read, and whether
/// the read lies in the anchor's segment at all. The second field has no member in the four-state
/// enum -- a read the anchor never reaches is placed by emission order alone -- and the placement
/// event needs it: that read takes a frame slot because the cancel drive runs it, not because a loop
/// carried it past a suspension, so counting it under the back-edge event would name the wrong cause.
/// `reachable` is a claim only when `crossing` is not `unknown`.
const CrossingAnswer = struct {
    crossing: SuspendCrossing,
    reachable: bool,
};

/// Allocate and zero the per-node, per-suspend and per-query tables. The production builder and the
/// cross-suspension fixture both start here, so a table added to the row sets or the scratch cannot
/// leave one of them with an uninitialized slice: `deinit` frees whatever this function allocated,
/// and the two callers then fill the edge tables (`offsets`/`succ`, and the reverse lists derived
/// from them).
fn initFields(
    gpa: std.mem.Allocator,
    node_count: u32,
    suspend_count: usize,
) !SuspensionGraph {
    const row_words = (suspend_count + 63) / 64;
    const row_count = @as(usize, node_count) * row_words;
    var graph: SuspensionGraph = .{ .gpa = gpa };
    errdefer graph.deinit();
    graph.row_words = row_words;
    graph.can_reach_suspend = try gpa.alloc(u64, row_count);
    @memset(graph.can_reach_suspend, 0);
    graph.resume_of = try gpa.alloc(u32, node_count);
    @memset(graph.resume_of, EmissionOrder.no_node);
    graph.suspend_bit = try gpa.alloc(u32, node_count);
    @memset(graph.suspend_bit, EmissionOrder.no_node);
    graph.suspend_nodes = try gpa.alloc(u32, suspend_count);
    @memset(graph.suspend_nodes, EmissionOrder.no_node);
    graph.is_yield = try gpa.alloc(bool, node_count);
    @memset(graph.is_yield, false);
    graph.is_continuation = try gpa.alloc(bool, node_count);
    @memset(graph.is_continuation, false);
    graph.query_seen = try gpa.alloc(u32, node_count);
    @memset(graph.query_seen, 0);
    graph.query_stack = try gpa.alloc(u32, node_count);
    @memset(graph.query_stack, 0);
    graph.cache.reach = try gpa.alloc(u64, @as(usize, node_count + 63) / 64);
    @memset(graph.cache.reach, 0);
    graph.cache.cut_rows = try gpa.alloc(u64, row_count);
    @memset(graph.cache.cut_rows, 0);
    graph.cache.cut_queued = try gpa.alloc(bool, node_count);
    @memset(graph.cache.cut_queued, false);
    return graph;
}

pub fn deinit(self: *SuspensionGraph) void {
    const gpa = self.gpa;
    gpa.free(self.offsets);
    gpa.free(self.succ);
    gpa.free(self.can_reach_suspend);
    gpa.free(self.resume_of);
    gpa.free(self.suspend_bit);
    gpa.free(self.suspend_nodes);
    gpa.free(self.is_yield);
    gpa.free(self.is_continuation);
    gpa.free(self.pred_offsets);
    gpa.free(self.pred);
    gpa.free(self.query_seen);
    gpa.free(self.query_stack);
    gpa.free(self.cache.reach);
    gpa.free(self.cache.cut_rows);
    gpa.free(self.cache.cut_queued);
    self.* = .{ .gpa = gpa };
}

fn successors(self: *const SuspensionGraph, node: u32) []const u32 {
    return self.succ[self.offsets[node]..self.offsets[node + 1]];
}

fn predecessors(self: *const SuspensionGraph, node: u32) []const u32 {
    return self.pred[self.pred_offsets[node]..self.pred_offsets[node + 1]];
}

/// Bump the shared visited stamp. Zero is reserved for "never seen"; a wrap clears the array
/// instead of letting an old stamp alias the new query.
fn nextQueryStamp(self: *SuspensionGraph) u32 {
    self.query_generation +%= 1;
    if (self.query_generation == 0) {
        @memset(self.query_seen, 0);
        self.query_generation = 1;
    }
    return self.query_generation;
}

/// Whether one drive can execute `node` again without first suspending. A `@yield` cuts the
/// search at its out-edge; a `zcall` does not, because a child that finishes synchronously
/// continues in the caller's drive. The reader is the original instruction, not the load the
/// redirect inserts: that load has no graph node and runs exactly when its reader does.
///
/// A node that *is* a `@yield` answers `false` without searching: the next execution of that node
/// begins in the drive its own suspension created, so reaching it again costs a suspension by
/// definition. Seeding the search there would walk forward from the continuation and report a cycle
/// out of a loop that surrounds both -- a cycle no single drive can execute.
///
/// The `zcall` answer stays conservative on purpose: it keeps the edge even for a callee whose every
/// path yields, because proving that needs a summary of the callee's body -- a cross-function
/// analysis this pass does not do. Such a loop is reported as repeating within one drive, and a read
/// behind the call then falls back to the prologue load: the preheader proof refuses it, because a
/// drive that resumes at the continuation enters inside the loop. A summary would cut the edge, make
/// the read an ordinary one, and place a load at it; the difference is a load on the drives that
/// never reach this loop, never correctness.
pub fn hasCycleWithinDrive(self: *SuspensionGraph, node: u32) bool {
    if (self.is_yield[node]) return false;
    const stamp = self.nextQueryStamp();
    var len: usize = 0;
    for (self.successors(node)) |successor| {
        if (successor == node) return true;
        if (self.query_seen[successor] == stamp) continue;
        self.query_seen[successor] = stamp;
        self.query_stack[len] = successor;
        len += 1;
    }
    while (len > 0) {
        len -= 1;
        const current = self.query_stack[len];
        if (self.is_yield[current]) continue;
        for (self.successors(current)) |successor| {
            if (successor == node) return true;
            if (self.query_seen[successor] == stamp) continue;
            self.query_seen[successor] = stamp;
            self.query_stack[len] = successor;
            len += 1;
        }
    }
    return false;
}

/// Whether every drive entry that can reach `node` stands at or before it, which is the condition a
/// load hung on `node` needs: the load runs on every path from such an entry to `node`, so it has
/// run by the time a reader `node` reaches does. A root past `node` is a resume point inside the
/// cycle, whose drive enters after the load and would reach a reader without running it. A node no
/// drive entry reaches answers `false`, and so does a `@yield`: a resumed drive enters at the
/// yield's continuation, so no root before the yield would have run on a path that reaches it again.
/// `hasCycleWithinDrive` refuses that node too, and the two questions must not disagree about it.
///
/// Several roots are fine as long as each one measures up. A `zcall` continuation is also reachable
/// from the entry that dispatched the call, and refusing that pair would drop the preheader for
/// every loop behind a call.
pub fn driveRootsAtOrBefore(self: *SuspensionGraph, entry_root: u32, node: u32) bool {
    if (self.is_yield[node]) return false;
    const stamp = self.nextQueryStamp();
    self.query_seen[node] = stamp;
    self.query_stack[0] = node;
    var len: usize = 1;
    var found = false;
    // Reverse edges, and the yield cut: a reverse edge whose source is a `@yield` is the cut forward
    // edge, so it is not traversed. The walk keeps going past a recorded root so a second one
    // behind a `zcall` continuation is not missed, and it stops at the first root past `node`.
    while (len > 0) {
        len -= 1;
        const current = self.query_stack[len];
        if (current == entry_root or self.is_continuation[current]) {
            if (node < current) return false;
            found = true;
        }
        for (self.predecessors(current)) |predecessor| {
            if (self.is_yield[predecessor]) continue;
            if (self.query_seen[predecessor] == stamp) continue;
            self.query_seen[predecessor] = stamp;
            self.query_stack[len] = predecessor;
            len += 1;
        }
    }
    return found;
}

/// Which suspend points stand between a definition and a read of it, and in which direction.
///
/// A definition that *is* a suspend point -- a `zcall` result, a `@yield` resume value -- becomes
/// available only after the resume, so its live range starts at the continuation. An instruction
/// no body lists cannot be answered, and the answer is then a crossing: the conservative side
/// costs frame bytes, while a missed crossing is a read of storage the suspension destroyed.
///
/// The first argument is the definition side. A read at a suspend point is not a definition and
/// is not shifted to the continuation; `classifyReadToRead` is the form that asks between two
/// reads. The direction is the answer here. A caller that only asks whether the two sides are
/// separated asks `crossesSuspend`, and one that is a placement path and has to record the event
/// asks `liveAcrossSuspend`; both narrow the full answer and neither adds a question of its own,
/// which is why the classification is written once, in `classifyCrossing`.
fn classifySuspendCrossing(
    self: *SuspensionGraph,
    pos_of: *const InstTable,
    def: Air.Inst.Index,
    use: Air.Inst.Index,
) SuspendCrossing {
    return self.classifyCrossing(pos_of, def, use).crossing;
}

/// The definition-side query in full, including whether the read lies in the anchor's segment at
/// all. The reporter is the one consumer that needs that second field; every placement decision
/// narrows it to the state through `classifySuspendCrossing`.
fn classifyCrossing(
    self: *SuspensionGraph,
    pos_of: *const InstTable,
    def: Air.Inst.Index,
    use: Air.Inst.Index,
) CrossingAnswer {
    const def_node = pos_of.get(def) orelse return .{ .crossing = .unknown, .reachable = false };
    const use_node = pos_of.get(use) orelse return .{ .crossing = .unknown, .reachable = false };
    const start = self.availabilityPoint(def_node) orelse return .{ .crossing = .unknown, .reachable = false };
    return self.classifyFromStart(start, def_node, self.suspend_bit[def_node], use_node);
}

/// The read-to-read form: both sides are reads, so the live range starts where the anchor
/// stands and no path back through it is cut. A read does not produce a fresh value; a loop
/// that carries it past a suspension therefore makes its next execution a later segment, and
/// the suspension still separates the two executions even when the instruction is the same.
fn classifyReadToRead(
    self: *SuspensionGraph,
    pos_of: *const InstTable,
    a: Air.Inst.Index,
    b: Air.Inst.Index,
) CrossingAnswer {
    const a_node = pos_of.get(a) orelse return .{ .crossing = .unknown, .reachable = false };
    const b_node = pos_of.get(b) orelse return .{ .crossing = .unknown, .reachable = false };
    return self.classifyFromStart(a_node, EmissionOrder.no_node, EmissionOrder.no_node, b_node);
}

/// The read-to-read form for an anchor that is a load of a delivered value: the delivery's own
/// suspension did not separate the anchor from the value, so it must not separate the anchor from
/// a later reader either. The anchor runs after the continuation, and a loop that re-executes the
/// delivery re-executes the anchor before the reader; every other suspension still counts.
///
/// Without this, a loop-switch dispatch delivery's readers sit in the delivery's cycle: the
/// read-to-read query sees the call again around the back edge and refuses to share, even though
/// the load at the first reader is laid down after the continuation and runs again on each
/// iteration.
fn classifyReadToReadDelivered(
    self: *SuspensionGraph,
    pos_of: *const InstTable,
    a: Air.Inst.Index,
    b: Air.Inst.Index,
    delivery: Air.Inst.Index,
) CrossingAnswer {
    const a_node = pos_of.get(a) orelse return .{ .crossing = .unknown, .reachable = false };
    const b_node = pos_of.get(b) orelse return .{ .crossing = .unknown, .reachable = false };
    const delivery_node = pos_of.get(delivery) orelse return .{ .crossing = .unknown, .reachable = false };
    return self.classifyFromStart(a_node, EmissionOrder.no_node, self.suspend_bit[delivery_node], b_node);
}

/// The shared classifier. `start` is the first node of the anchor's live range, `cut_node` the
/// definition whose re-execution begins a new value (`no_node` for a read anchor), and
/// `own_suspend_bit` the suspension that delivers the anchor (`no_node` for a read, whose own
/// suspension still separates a later execution from the read).
fn classifyFromStart(
    self: *SuspensionGraph,
    start: u32,
    cut_node: u32,
    own_suspend_bit: u32,
    use_node: u32,
) CrossingAnswer {
    alwaysAssert(start != EmissionOrder.no_node, "suspension query with no start node", .{});
    self.ensureScratch(start, cut_node);
    if (!isBitSet(self.cache.reach, use_node)) {
        // No segment of the anchor reaches this read at all: it sits in a body entered from
        // elsewhere (a cleanup body is entered from the cancel arm, from no ordinary instruction).
        // The read executes in the cancel drive, after the owning call site suspended, so placement
        // keeps the value in the frame; it sees the state that call site paused on (the latest
        // write), not storage two segments share. Emission order is all that is left to classify
        // it, and the answer is not `reachable`: that is what keeps the event from naming this
        // shape after a loop. The comparison is strict because `start` is seeded into the reach
        // set, so a read there is never this branch.
        return .{ .crossing = if (use_node < start) .back_edge else .forward, .reachable = false };
    }
    // Node ids are emission positions, so a witness laid down at or after the read is the shape no
    // position comparison can express: the read is written down once, and only the graph sees the
    // loop carry it around to execute again on the far side of that suspension.
    var crossing: SuspendCrossing = .none;
    const reached = rowOf(self.can_reach_suspend, self.row_words, start);
    const arrived = rowOf(self.cache.cut_rows, self.row_words, use_node);
    for (reached, arrived, 0..) |left, right, word| {
        var both = left & right;
        // The anchor's own suspend point: a value a `zcall` or `@yield` delivers does not have
        // to survive the suspension that delivered it, so that bit never counts, however many
        // paths lead back to the point. A read anchor passes `no_node` here: its own suspension
        // is exactly what separates a later execution of the read.
        if (own_suspend_bit != EmissionOrder.no_node and own_suspend_bit / 64 == word) {
            both &= ~(@as(u64, 1) << @intCast(own_suspend_bit % 64));
        }
        while (both != 0) {
            const bit: u32 = @intCast(@ctz(both));
            both &= both - 1;
            // A set bit is one `build` or the fixture seeded, and both write `suspend_nodes` where
            // they write the bit. A bit without a node would mean the two tables disagree, and
            // skipping it here would answer `.none` for a crossing that exists.
            const witness = self.suspend_nodes[word * 64 + bit];
            alwaysAssert(witness != EmissionOrder.no_node, "suspension bit without a suspend node: bit={d}", .{word * 64 + bit});
            if (witness >= use_node) return .{ .crossing = .back_edge, .reachable = true };
            crossing = .forward;
        }
    }
    return .{ .crossing = crossing, .reachable = true };
}

/// Whether a suspend point stands between a definition and a read of it: `true` when the read does
/// not execute with the value, so the definition needs a frame slot.
///
/// This is the pure form of the question: no event, no placement decision, `unknown` counted as a
/// crossing. It serves the consumers that must stay silent -- the audit in `assertAllocPlacements`,
/// the spill admission in `SpillAnalysis.analyze`, and the spawn-expansion proof in
/// `SlotLayout.FrameSignature`. A placement path asks `liveAcrossSuspend` instead: the same question,
/// plus the record of why the value left the stack. The read-to-read comparison has its own form
/// (`classifyReadToRead`); a read is not a definition and must not be shifted to the continuation.
pub fn crossesSuspend(
    self: *SuspensionGraph,
    pos_of: *const InstTable,
    def: Air.Inst.Index,
    use: Air.Inst.Index,
) bool {
    return self.classifySuspendCrossing(pos_of, def, use) != .none;
}

/// Whether one segment can hold both reads: whether at least one of the two directions has no
/// suspension on any path between the two sides. Both directions are asked because the pair is
/// laid down once while execution can reach it from either flow order: an ordinary layout
/// answers `a` to `b`, while a pair the loop carries backwards answers `b` to `a`. The relation
/// is symmetric in its answer; the two calls are the two orders, not two questions.
///
/// Neither side is a definition. A read at a suspend point stays on the near side of it, so the
/// query starts at the read itself, cuts no path back through it, and does not subtract its own
/// suspend bit. That is what separates this query from `classifySuspendCrossing`; reusing the
/// definition form here shifts the read to the continuation and can call a pre-suspend read and
/// a post-resume read one segment. `unknown` counts as a crossing, so both sides unknown answers
/// `false`.
///
/// Short-circuit order: the `a`-to-`b` direction is asked first, and the reverse only when it
/// crosses.
pub fn isSameSegment(
    self: *SuspensionGraph,
    pos_of: *const InstTable,
    a: Air.Inst.Index,
    b: Air.Inst.Index,
) bool {
    return self.classifyReadToRead(pos_of, a, b).crossing == .none or
        self.classifyReadToRead(pos_of, b, a).crossing == .none;
}

/// Whether `anchor` reaches `reader` with no suspension on the way: the one-way form of
/// `isSameSegment`, and the question a shared load asks. A load laid down at `anchor` runs only on
/// the paths that pass through it, so a reader the anchor reaches without crossing a suspend
/// has the load's value on every path; `isSameSegment` answers a different question -- whether one
/// segment holds both reads -- and its second direction says nothing about a load that sits at the
/// anchor. `unknown` and an unreachable reader count as a crossing, so a pair the graph cannot
/// prove is served by its own load.
pub fn anchorReachesInSegment(
    self: *SuspensionGraph,
    pos_of: *const InstTable,
    anchor: Air.Inst.Index,
    reader: Air.Inst.Index,
) bool {
    return self.classifyReadToRead(pos_of, anchor, reader).crossing == .none;
}

/// The one-way form for a load that reads a delivered value back: like `anchorReachesInSegment`,
/// but the delivery's own suspension does not count, because the load sits behind its
/// continuation. A second suspension between the anchor and the reader still keeps them apart.
/// `delivery` is the `zcall` whose result the readers read; a node that is not a suspend point
/// contributes no bit, so the query degrades to the plain form.
pub fn anchorReachesInSegmentDelivered(
    self: *SuspensionGraph,
    pos_of: *const InstTable,
    anchor: Air.Inst.Index,
    reader: Air.Inst.Index,
    delivery: Air.Inst.Index,
) bool {
    return self.classifyReadToReadDelivered(pos_of, anchor, reader, delivery).crossing == .none;
}

/// The node a definition's live range becomes available at: a suspend point delivers its value
/// only after the resume, so the first instruction of the new segment is where its storage first
/// holds the value. `null` when that suspend point has no continuation the emitter wrote, which
/// is the second way `unknown` arises.
///
/// A read at the same suspend point is not shifted: it executes before the suspension, and the
/// read-to-read query starts where the read stands.
fn availabilityPoint(self: *const SuspensionGraph, node: u32) ?u32 {
    if (self.suspend_bit[node] == EmissionOrder.no_node) return node;
    const continuation = self.resume_of[node];
    return if (continuation == EmissionOrder.no_node) null else continuation;
}

/// The rows one placement question needs, cached across the reads of one definition: a placement
/// decision asks about every read of the same anchor, so the answer is rebuilt only when the anchor
/// changes. `start` and `cut` are that anchor, not part of the answer, and they travel with the rows
/// because a half-matched pair of keys would answer from rows built for another anchor.
const QueryCache = struct {
    /// First node of the live range: the anchor itself, or its continuation when it is a suspend point.
    start: u32 = EmissionOrder.no_node,
    /// The anchor definition whose re-execution begins a new value. `no_node` when the anchor is a
    /// read: re-executing a read does not produce a fresh value, so no path is cut.
    cut: u32 = EmissionOrder.no_node,
    /// Nodes reachable from `start`, one bit per node.
    reach: []u64 = &.{},
    /// Per-node suspend sets: bit `b` is set when the continuation of suspend point `b` reaches the
    /// node without entering `cut`.
    cut_rows: []u64 = &.{},
    /// Worklist flags of the `cut_rows` propagation.
    cut_queued: []bool = &.{},
};

/// Build the two per-query sets `classifyFromStart` asks for. `start_node` is the first node of
/// the live range, and `cut_node` the definition whose re-execution begins a new value;
/// `no_node` means the anchor is a read, so no path is cut.
fn ensureScratch(self: *SuspensionGraph, start_node: u32, cut_node: u32) void {
    if (self.cache.start == start_node and self.cache.cut == cut_node) return;
    self.cache.start = start_node;
    self.cache.cut = cut_node;
    @memset(self.cache.reach, 0);
    @memset(self.cache.cut_rows, 0);
    @memset(self.cache.cut_queued, false);
    // Forward reachability from the start is a plain DFS: a node's answer does not depend on the
    // path that reached it, and marking on push visits every node once.
    setBit(self.cache.reach, start_node);
    var stack_len: usize = 0;
    self.query_stack[stack_len] = start_node;
    stack_len += 1;
    while (stack_len > 0) {
        stack_len -= 1;
        const node = self.query_stack[stack_len];
        for (self.successors(node)) |successor| {
            if (isBitSet(self.cache.reach, successor)) continue;
            setBit(self.cache.reach, successor);
            self.query_stack[stack_len] = successor;
            stack_len += 1;
        }
    }
    // The resume rows the read is asked against, with the paths that come back around through the
    // anchor definition cut: a definition inside a loop executes again on the next iteration and
    // produces a fresh value, so a read the loop reaches by executing the definition again reads
    // that new one. Without the cut, `load; add_safe` with a suspend later in the same loop body
    // reports a crossing no execution can take. A read anchor has no such fresh value: `cut_node`
    // is `no_node`, so the loop's suspension stays on the path and the next execution of the read
    // is a later segment. The rows are a set-union dataflow, so a worklist hands a grown row to
    // its successors instead of paying a full node scan per round; `cut_queued` keeps a growing
    // row from being pushed once per predecessor. Every seed is laid down before the drain, because
    // a bit seeded after its node was popped would never propagate.
    stack_len = 0;
    for (self.suspend_nodes) |node| {
        if (node == EmissionOrder.no_node) continue;
        const suspend_bit = self.suspend_bit[node];
        // `suspend_nodes` and `suspend_bit` are filled by the same recording, so this is an internal
        // invariant, not a fourth answer: skipping the seed would leave every query about this
        // point answering for a suspension the graph does not cut at.
        alwaysAssert(suspend_bit != EmissionOrder.no_node, "suspend node without a suspend bit: node={d}", .{node});
        const continuation = self.resume_of[node];
        if (continuation == EmissionOrder.no_node) continue;
        // A definition that is itself the first instruction of the resumed segment is produced by
        // that resume, so it does not cross it; seeding there would hand its bit to every
        // successor.
        if (continuation == cut_node) continue;
        setSuspendBit(rowOf(self.cache.cut_rows, self.row_words, continuation), suspend_bit);
        if (self.cache.cut_queued[continuation]) continue;
        self.cache.cut_queued[continuation] = true;
        self.query_stack[stack_len] = continuation;
        stack_len += 1;
    }
    while (stack_len > 0) {
        stack_len -= 1;
        const node = self.query_stack[stack_len];
        self.cache.cut_queued[node] = false;
        const row = rowOf(self.cache.cut_rows, self.row_words, node);
        for (self.successors(node)) |successor| {
            if (successor == cut_node) continue;
            if (!unionRow(rowOf(self.cache.cut_rows, self.row_words, successor), row)) continue;
            if (self.cache.cut_queued[successor]) continue;
            self.cache.cut_queued[successor] = true;
            self.query_stack[stack_len] = successor;
            stack_len += 1;
        }
    }
}

/// One suspend-set row of `node`.
fn rowOf(rows: []u64, row_words: usize, node: u32) []u64 {
    const base = @as(usize, node) * row_words;
    return rows[base .. base + row_words];
}

/// Union `source` into `target`; the answer is whether anything was added, which is what tells the
/// worklist closures to keep going.
fn unionRow(target: []u64, source: []const u64) bool {
    var added = false;
    for (target, source) |*slot, bits| {
        const merged = slot.* | bits;
        if (merged != slot.*) {
            slot.* = merged;
            added = true;
        }
    }
    return added;
}

fn setSuspendBit(row: []u64, suspend_bit: u32) void {
    row[suspend_bit / 64] |= @as(u64, 1) << @intCast(suspend_bit % 64);
}

/// One node bit in a bitset over nodes.
fn isBitSet(bits: []const u64, node: u32) bool {
    return bits[node / 64] & (@as(u64, 1) << @intCast(node % 64)) != 0;
}

fn setBit(bits: []u64, node: u32) void {
    bits[node / 64] |= @as(u64, 1) << @intCast(node % 64);
}

/// Record one successor, unless there is none: a body that runs off its end into nothing (the entry
/// body's, a cleanup's, a terminator's) ends the path.
fn appendEdge(edges: *std.ArrayListUnmanaged(u32), gpa: std.mem.Allocator, node: u32) Zcu.SemaError!void {
    if (node == EmissionOrder.no_node) return;
    try edges.append(gpa, node);
}

/// The node control reaches after `node` when it stays in the same body: the next member, or whatever
/// the end of that body continues into.
fn fallThrough(
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    node: u32,
) ?u32 {
    if (node == EmissionOrder.no_node) return EmissionOrder.no_node;
    if (node >= emission_order.order.items.len or node >= emission_order.body_of_node.items.len) return null;
    const inst = emission_order.order.items[node];
    if (emission_order.next_in_body.get(inst)) |next| return next;
    return fallOffBody(sema, body_tree, emission_order, emission_order.body_of_node.items[node]);
}

/// Where the end of a body continues. A loop body that runs out the bottom re-enters its own head --
/// that is the back edge, and it is the only one the emitter writes without a `repeat`. The entry and
/// cleanup bodies are entered from outside the control flow (the prologue and the cancel arm), so
/// their end goes nowhere. Every listed child body belongs to a container and continues at that
/// container's join. The switch is exhaustive on purpose: a new `BodyKind` fails to compile here
/// until it is classified, instead of silently picking up a container's join.
fn fallOffBody(
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    body_id: u32,
) ?u32 {
    if (body_id == EmissionOrder.no_node) return EmissionOrder.no_node;
    if (body_id >= body_tree.bodies.items.len) return null;
    const info = body_tree.bodies.items[body_id];
    switch (info.body_kind) {
        .loop_body => return emission_order.bodyEntry(body_id),
        .main, .cleanup_body => return EmissionOrder.no_node,
        .block_body, .then_body, .else_body, .try_body, .case_body, .switch_else_body, .inline_body => {},
    }
    const owner = info.owner orelse return null;
    return containerContinuation(sema, body_tree, emission_order, owner);
}

/// The node a container's join starts at: the member that follows the container in the container's
/// own body. A lowered try has no member of its own standing in the flow, so its join is read from the
/// payload stand-in, which is what the consumers of the try's value follow.
fn containerContinuation(
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    container: Air.Inst.Index,
) ?u32 {
    if (emission_order.pos_of.get(container)) |node| return fallThrough(sema, body_tree, emission_order, node);
    // Not laid down: the only container the emitter takes out of the flow is a lowered try, whose
    // branch reads the flag stand-in and whose value the payload stand-in carries.
    const lowered = emission_order.lowered_try_of.get(container) orelse return null;
    const payload_node = emission_order.pos_of.get(lowered.payload_inst) orelse return null;
    return fallThrough(sema, body_tree, emission_order, payload_node);
}

/// The node a container's child body starts at, falling through to the container's join when the body
/// is empty.
fn containerEntry(
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    node: u32,
    body_id: u32,
) ?u32 {
    const entry = emission_order.bodyEntry(body_id) orelse return null;
    return if (entry == EmissionOrder.no_node) fallThrough(sema, body_tree, emission_order, node) else entry;
}

/// The node a `.repeat` branches back to. Unlike an empty container child, which falls through to
/// its join, an empty loop body is not a legal back-edge target: accepting `no_node` here would let
/// `appendEdge` drop the cycle, and a read the loop carries past a suspension would then look
/// same-segment. `null` names a body whose entry the recording could not read or that holds no
/// member.
fn repeatBackEdgeEntry(emission_order: *const EmissionOrder, loop_body: u32) ?u32 {
    const entry = emission_order.bodyEntry(loop_body) orelse return null;
    return if (entry == EmissionOrder.no_node) null else entry;
}

/// Build the reverse of the graph's compressed successor lists. The drive-root query needs the
/// edges in the other direction; deriving them once here keeps the graph builder the only place
/// that knows how an edge is spelled. `sources` holds each edge's source node, grouped by target.
const ReverseEdges = struct {
    pred_offsets: []u32 = &.{},
    pred: []u32 = &.{},

    fn deinit(self: *ReverseEdges, gpa: std.mem.Allocator) void {
        gpa.free(self.pred_offsets);
        gpa.free(self.pred);
    }
};

fn buildReverseEdges(gpa: std.mem.Allocator, offsets: []const u32, succ: []const u32) !ReverseEdges {
    const node_count: usize = offsets.len - 1;
    var reverse: ReverseEdges = .{};
    errdefer reverse.deinit(gpa);
    reverse.pred_offsets = try gpa.alloc(u32, node_count + 1);
    @memset(reverse.pred_offsets, 0);
    for (succ) |target| {
        alwaysAssert(@as(usize, target) < node_count, "suspension graph edge targets an unknown node", .{});
        reverse.pred_offsets[target + 1] += 1;
    }
    for (1..node_count + 1) |node| reverse.pred_offsets[node] += reverse.pred_offsets[node - 1];
    reverse.pred = try gpa.alloc(u32, succ.len);
    const cursor = try gpa.dupe(u32, reverse.pred_offsets[0..node_count]);
    defer gpa.free(cursor);
    for (0..node_count) |source| {
        for (succ[offsets[source]..offsets[source + 1]]) |target| {
            reverse.pred[cursor[target]] = @intCast(source);
            cursor[target] += 1;
        }
    }
    return reverse;
}

/// Close `can_reach_suspend` under the edges: a node reaches every suspend point its successors
/// reach. The caller seeds each suspend point's own row first; the reverse edges are the ones it
/// already built.
///
/// The rows are a set-union dataflow, so a worklist hands a grown row to its predecessors instead of
/// paying a full node scan per round. It borrows the graph's own two worklist tables -- the stack and
/// the flags the placement cache uses -- because no query can run while the graph is still being
/// built, and a second pair would be the third copy of the same "one entry per node" idiom.
fn closeCanReachSuspend(graph: *SuspensionGraph) void {
    const queued = graph.cache.cut_queued;
    @memset(queued, false);
    var queue_len: usize = 0;
    for (graph.suspend_nodes) |node| {
        if (node == EmissionOrder.no_node or queued[node]) continue;
        queued[node] = true;
        graph.query_stack[queue_len] = node;
        queue_len += 1;
    }
    while (queue_len > 0) {
        queue_len -= 1;
        const node = graph.query_stack[queue_len];
        queued[node] = false;
        const row = rowOf(graph.can_reach_suspend, graph.row_words, node);
        for (graph.predecessors(node)) |predecessor| {
            if (!unionRow(rowOf(graph.can_reach_suspend, graph.row_words, predecessor), row)) continue;
            if (queued[predecessor]) continue;
            queued[predecessor] = true;
            graph.query_stack[queue_len] = predecessor;
            queue_len += 1;
        }
    }
}

/// Build the control-flow graph over the order the walk fixed, then close the suspension rows under
/// its edges. The `cut_rows` half of the criterion is built per query (`ensureScratch`), because it
/// depends on the anchor definition. A body-tree or emission-order read that does not hold returns a
/// classified failure: the graph is derived from the pass's own tables, so the body boundary can
/// report and roll back a miss instead of taking the process down. The graph's own freshly built
/// tables stay on the panic side (`buildReverseEdges`'s target bound); they check the builder, not
/// the input.
pub fn build(
    gpa: std.mem.Allocator,
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!SuspensionGraph {
    const node_count: u32 = @intCast(emission_order.order.items.len);
    const suspend_count: usize = emission_order.suspend_points.items.len;
    var graph = try SuspensionGraph.initFields(gpa, node_count, suspend_count);
    // A refusal below returns `error.ZLoweringFail`, so this release covers those paths as well as
    // the allocation errors.
    errdefer graph.deinit();
    graph.offsets = try gpa.alloc(u32, @as(usize, node_count) + 1);

    // A lowered try is laid down as two stand-ins plus the branch that reads the flag, so the pair -- not
    // the try instruction -- carries the branch: the flag runs into the payload, and the payload chooses
    // between the try body (error path) and the try's continuation (success path).
    var try_flag_to_payload: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer try_flag_to_payload.deinit(gpa);
    var try_payload_to_body: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer try_payload_to_body.deinit(gpa);
    var lowered_it = emission_order.lowered_try_of.iterator();
    while (lowered_it.next()) |entry| {
        // Every node below is an instruction the recording laid down inside a body it collected, so a
        // miss is the body collection and the recording disagreeing, not a shape. Leaving the node or
        // edge out would let `classifySuspendCrossing` answer `none` for a read that really crosses the
        // suspension, and the value such a read needs would be left in storage that does not survive it.
        const flag_node = emission_order.pos_of.get(entry.value_ptr.flag_inst) orelse
            return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-try-flag", "inst={d}", .{@intFromEnum(entry.key_ptr.*)}));
        const payload_node = emission_order.pos_of.get(entry.value_ptr.payload_inst) orelse
            return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-try-payload", "inst={d}", .{@intFromEnum(entry.key_ptr.*)}));
        // A second claimant would overwrite one try's edge with another's. The stand-ins are
        // pass-owned, so a duplicate is an internal invariant, not a user shape.
        const flag = try try_flag_to_payload.getOrPut(gpa, flag_node);
        alwaysAssert(!flag.found_existing, "two lowered tries claim one flag node: inst={d} node={d}", .{
            @intFromEnum(entry.key_ptr.*), flag_node,
        });
        flag.value_ptr.* = payload_node;
        const try_body = body_tree.childBodyId(entry.key_ptr.*, .try_body, .none) orelse
            return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-try-body", "inst={d}", .{@intFromEnum(entry.key_ptr.*)}));
        const payload = try try_payload_to_body.getOrPut(gpa, payload_node);
        alwaysAssert(!payload.found_existing, "two lowered tries claim one payload node: inst={d} node={d}", .{
            @intFromEnum(entry.key_ptr.*), payload_node,
        });
        payload.value_ptr.* = try_body;
    }

    var edges: std.ArrayListUnmanaged(u32) = .empty;
    defer edges.deinit(gpa);
    graph.offsets[0] = 0;
    for (0..node_count) |node_usize| {
        const node: u32 = @intCast(node_usize);
        const inst = emission_order.order.items[node];
        const tag = AirView.tagOf(sema, inst);
        graph.is_yield[node] = tag == .z_yield;
        if (try_flag_to_payload.get(node)) |payload_node| {
            try appendEdge(&edges, gpa, payload_node);
        } else if (try_payload_to_body.get(node)) |try_body| {
            const entry = containerEntry(sema, body_tree, emission_order, node, try_body) orelse
                return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-try-edge", "inst={d}", .{@intFromEnum(inst)}));
            try appendEdge(&edges, gpa, entry);
            const continuation = fallThrough(sema, body_tree, emission_order, node) orelse
                return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-try-edge", "inst={d}", .{@intFromEnum(inst)}));
            try appendEdge(&edges, gpa, continuation);
        } else switch (tag) {
            // A suspend point resumes at its continuation. That edge is what the criterion is about: a
            // value defined before it and read after it has lost its storage to the suspension. The
            // arm's tag set is `TagSets.suspend_point`, the one table the plan and the emission order
            // read the same question from; `check-suspension-graph-arms.py` holds the two equal.
            .z_yield, .z_call => {
                const continuation = fallThrough(sema, body_tree, emission_order, node) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-continuation", "inst={d}", .{@intFromEnum(inst)}));
                graph.resume_of[node] = continuation;
                try appendEdge(&edges, gpa, continuation);
            },
            .block, .dbg_inline_block, .loop => {
                const body_kind: BodyKind = switch (tag) {
                    .block => .block_body,
                    .dbg_inline_block => .inline_body,
                    else => .loop_body,
                };
                // A laid-down container was entered by the walk, which enters a container only through
                // the body tree: no child body means the two disagree, and the arm would otherwise
                // leave the container's whole body out of the graph.
                const child = body_tree.childBodyId(inst, body_kind, .none) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-container", "tag={s} inst={d}", .{ @tagName(tag), @intFromEnum(inst) }));
                const entry = containerEntry(sema, body_tree, emission_order, node, child) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-container", "tag={s} inst={d}", .{ @tagName(tag), @intFromEnum(inst) }));
                try appendEdge(&edges, gpa, entry);
            },
            .cond_br => {
                const then_body = body_tree.childBodyId(inst, .then_body, .none) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-cond-br-then", "inst={d}", .{@intFromEnum(inst)}));
                const then_entry = containerEntry(sema, body_tree, emission_order, node, then_body) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-cond-br-then", "inst={d}", .{@intFromEnum(inst)}));
                try appendEdge(&edges, gpa, then_entry);
                const else_body = body_tree.childBodyId(inst, .else_body, .none) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-cond-br-else", "inst={d}", .{@intFromEnum(inst)}));
                const else_entry = containerEntry(sema, body_tree, emission_order, node, else_body) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-cond-br-else", "inst={d}", .{@intFromEnum(inst)}));
                try appendEdge(&edges, gpa, else_entry);
            },
            .switch_br, .loop_switch_br => {
                // The case slices are borrowed from the extra table and this walk appends nothing, so the
                // view stays valid for the whole loop (the trap `writeSwitchBody` documents). The view
                // must be a named local: `UnwrappedSwitch` stores a pointer to it.
                AirView.assertSwitchPayloadFits(sema, inst);
                const view = AirView.of(sema);
                const unwrapped = view.unwrapSwitch(inst);
                var case_iter = unwrapped.iterateCases();
                while (case_iter.next()) |switch_case| {
                    const child = body_tree.childBodyId(inst, .case_body, .{ .case_idx = switch_case.idx }) orelse
                        return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-switch-case", "inst={d} case_idx={d}", .{ @intFromEnum(inst), switch_case.idx }));
                    const entry = containerEntry(sema, body_tree, emission_order, node, child) orelse
                        return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-switch-case", "inst={d} case_idx={d}", .{ @intFromEnum(inst), switch_case.idx }));
                    try appendEdge(&edges, gpa, entry);
                }
                // The body tree tables a `switch_else_body` for every switch, empty or not, so a miss is the
                // body tree and this graph disagreeing rather than a switch without an else arm.
                const else_body = body_tree.childBodyId(inst, .switch_else_body, .none) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-switch-else", "inst={d}", .{@intFromEnum(inst)}));
                const else_entry = containerEntry(sema, body_tree, emission_order, node, else_body) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-switch-else", "inst={d}", .{@intFromEnum(inst)}));
                try appendEdge(&edges, gpa, else_entry);
            },
            // A `br` leaves for the join of the block it names, which is the member that follows that block
            // in the block's own body.
            .br => {
                const join = containerContinuation(sema, body_tree, emission_order, AirView.dataOf(sema, inst).br.block_inst) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-br", "inst={d}", .{@intFromEnum(inst)}));
                try appendEdge(&edges, gpa, join);
            },
            // A `repeat` re-enters the loop head: the back edge the loop-carried rule needed a clause for.
            .repeat => {
                const loop_inst = AirView.dataOf(sema, inst).repeat.loop_inst;
                // The back edge is the whole point of this arm: a `repeat` that cannot name the first
                // node of its loop body would drop it, and a read the loop carries back past a suspension
                // would then look like a same-segment read.
                const child = body_tree.childBodyId(loop_inst, .loop_body, .none) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-repeat", "inst={d}", .{@intFromEnum(loop_inst)}));
                const entry = repeatBackEdgeEntry(emission_order, child) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-repeat", "inst={d}", .{@intFromEnum(loop_inst)}));
                try appendEdge(&edges, gpa, entry);
            },
            // A dispatch re-enters the loop-switch head. The head's operand is not re-read from where
            // it was defined: the dispatch writes the switch's slot and the head loads it, so the
            // segment that resumes continues into the head's *successors*, not into the operand's
            // definition.
            // The head's own read is a read of the slot, which every entry into the loop body has
            // already written.
            .switch_dispatch => {
                const head = emission_order.pos_of.get(AirView.dataOf(sema, inst).br.block_inst) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-dispatch", "inst={d}", .{@intFromEnum(inst)}));
                try appendEdge(&edges, gpa, head);
            },
            // Terminators: control does not continue in this function.
            .ret, .ret_safe, .ret_load, .trap, .unreach => {},
            else => {
                const next = fallThrough(sema, body_tree, emission_order, node) orelse
                    return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-continuation", "inst={d}", .{@intFromEnum(inst)}));
                try appendEdge(&edges, gpa, next);
            },
        }
        graph.offsets[node + 1] = @intCast(edges.items.len);
    }
    graph.succ = try gpa.dupe(u32, edges.items);
    const reverse = try buildReverseEdges(gpa, graph.offsets, graph.succ);
    graph.pred_offsets = reverse.pred_offsets;
    graph.pred = reverse.pred;

    // Seed, then close under the edges. A suspend point carries its own bit where it stands: a
    // definition there is already past it once the resume runs, while a read there executes before the
    // suspension and stays in the segment on this side of it (`availabilityPoint` shifts the
    // definition, never the read).
    for (emission_order.suspend_points.items, 0..) |suspend_point, suspend_bit| {
        // The walk records a suspend point only after laying that instruction down, so a miss here is
        // the record and the node table disagreeing. Skipping the seed would leave every query about
        // this point answering for a suspension the graph does not know exists.
        const node = emission_order.pos_of.get(suspend_point) orelse
            return sink.refuse(FailureChannel.decodeAirFailureFmt("suspension-graph-suspend", "inst={d}", .{@intFromEnum(suspend_point)}));
        // One node, one bit. A second claim would overwrite the first, and the first bit's own-suspension
        // subtraction would then silently stop matching the node it was recorded for.
        alwaysAssert(graph.suspend_bit[node] == EmissionOrder.no_node, "suspend point recorded twice: inst={d} node={d}", .{
            @intFromEnum(suspend_point), node,
        });
        graph.suspend_bit[node] = @intCast(suspend_bit);
        graph.suspend_nodes[suspend_bit] = node;
        if (graph.resume_of[node] != EmissionOrder.no_node) graph.is_continuation[graph.resume_of[node]] = true;
        setSuspendBit(rowOf(graph.can_reach_suspend, graph.row_words, node), @intCast(suspend_bit));
    }
    // A back edge can carry a suspend point into a node the forward pass has already left behind, so
    // the seeds are closed under the edges.
    closeCanReachSuspend(&graph);
    return graph;
}

// The fixture and the reference walks below are test scaffolding, not part of the graph: they mirror
// the builder and the classifier so a unit test can pin the four boundary shapes on a graph it wrote
// itself. They sit next to the tests that use them instead of between the production functions.

/// A `SuspensionGraph` built by hand for the `SuspendCrossing` tests. The production builder derives the
/// same tables from a `Sema` and an `EmissionOrder`, and a unit test can construct neither; the placement
/// question reads only the edges, the suspend points and their continuations, so the fixture supplies
/// those directly. Instruction `i` stands at node `i`, and an index past the last node is the "not
/// laid down" shape.
const SuspendCrossingFixture = struct {
    const Suspend = struct {
        node: u32,
        continuation: u32,
        is_yield: bool = false,
    };

    graph: SuspensionGraph,
    pos_of: InstTable,

    fn init(
        gpa: std.mem.Allocator,
        edges: []const u32,
        offsets: []const u32,
        suspends: []const Suspend,
    ) !SuspendCrossingFixture {
        const node_count: u32 = @intCast(offsets.len - 1);
        var graph = try SuspensionGraph.initFields(gpa, node_count, suspends.len);
        errdefer graph.deinit();
        graph.offsets = try gpa.dupe(u32, offsets);
        graph.succ = try gpa.dupe(u32, edges);
        const reverse = try buildReverseEdges(gpa, graph.offsets, graph.succ);
        graph.pred_offsets = reverse.pred_offsets;
        graph.pred = reverse.pred;

        for (suspends, 0..) |suspend_point, suspend_bit| {
            graph.resume_of[suspend_point.node] = suspend_point.continuation;
            graph.suspend_bit[suspend_point.node] = @intCast(suspend_bit);
            graph.suspend_nodes[suspend_bit] = suspend_point.node;
            graph.is_yield[suspend_point.node] = suspend_point.is_yield;
            if (suspend_point.continuation != EmissionOrder.no_node) graph.is_continuation[suspend_point.continuation] = true;
            setSuspendBit(rowOf(graph.can_reach_suspend, graph.row_words, suspend_point.node), @intCast(suspend_bit));
        }
        // The builder closes the same relation with the same function, so the fixture cannot hand
        // `classifySuspendCrossing` a reach relation production would not produce.
        closeCanReachSuspend(&graph);

        var pos_of: InstTable = .{};
        errdefer pos_of.deinit(gpa);
        try pos_of.reset(gpa, node_count);
        for (0..node_count) |node| pos_of.set(@enumFromInt(@as(u32, @intCast(node))), @intCast(node), "pos_of");
        return .{ .graph = graph, .pos_of = pos_of };
    }

    fn deinit(self: *SuspendCrossingFixture, gpa: std.mem.Allocator) void {
        self.graph.deinit();
        self.pos_of.deinit(gpa);
    }

    /// Whether the closed reach relation says `node` reaches the suspend point with bit `suspend_bit`.
    /// The rows are indexed by node, one word per 64 suspend points, so this is not the node bitset
    /// `isBitSet` answers.
    fn reachesSuspend(graph: *const SuspensionGraph, node: u32, suspend_bit: u32) bool {
        const row = rowOf(graph.can_reach_suspend, graph.row_words, node);
        return row[suspend_bit / 64] & (@as(u64, 1) << @intCast(suspend_bit % 64)) != 0;
    }
};

/// Whether `to` is reachable from `from`, with `blocked` (when given) never entered. A plain DFS per
/// question: the differential test needs an answer the row closure did not produce, so it must not
/// share the closure's propagation.
fn referenceReaches(
    graph: *const SuspensionGraph,
    from: u32,
    to: u32,
    blocked: ?u32,
    seen: []bool,
    stack: []u32,
) bool {
    @memset(seen, false);
    seen[from] = true;
    var len: usize = 0;
    stack[len] = from;
    len += 1;
    while (len > 0) {
        len -= 1;
        const node = stack[len];
        if (node == to) return true;
        for (graph.successors(node)) |successor| {
            if (blocked) |skip| {
                if (successor == skip) continue;
            }
            if (seen[successor]) continue;
            seen[successor] = true;
            stack[len] = successor;
            len += 1;
        }
    }
    return false;
}

/// The documented rule asked once per suspend point: a crossing exists when the start reaches the
/// point and the point's continuation reaches the read without entering the definition again. The
/// production query merges two row sets and then subtracts the definition's own point; this walks
/// the two sides separately.
///
/// One clause is a transcription rather than an independent derivation: the skip of a suspend point
/// whose continuation is the anchor definition (`continuation == def_node`). The reason is the same
/// sentence the production seed carries -- that value is produced by the resume -- so a differential
/// mismatch there would prove nothing. The rule itself is pinned by the "a definition at a resume
/// point does not inherit that suspension" test.
fn referenceCrossing(
    fixture: *const SuspendCrossingFixture,
    def: Air.Inst.Index,
    use: Air.Inst.Index,
    seen: []bool,
    stack: []u32,
) CrossingAnswer {
    const graph = &fixture.graph;
    const def_node = fixture.pos_of.get(def) orelse return unknownAnswer();
    const use_node = fixture.pos_of.get(use) orelse return unknownAnswer();
    const start = graph.availabilityPoint(def_node) orelse return unknownAnswer();
    if (!referenceReaches(graph, start, use_node, null, seen, stack)) {
        return .{ .crossing = if (use_node < start) .back_edge else .forward, .reachable = false };
    }
    const own_bit = graph.suspend_bit[def_node];
    var crossing: SuspendCrossing = .none;
    for (graph.suspend_nodes) |suspend_node| {
        if (suspend_node == EmissionOrder.no_node) continue;
        if (own_bit != EmissionOrder.no_node and graph.suspend_bit[suspend_node] == own_bit) continue;
        const continuation = graph.resume_of[suspend_node];
        if (continuation == EmissionOrder.no_node or continuation == def_node) continue;
        if (!referenceReaches(graph, start, suspend_node, null, seen, stack)) continue;
        if (!referenceReaches(graph, continuation, use_node, def_node, seen, stack)) continue;
        if (suspend_node >= use_node) return .{ .crossing = .back_edge, .reachable = true };
        crossing = .forward;
    }
    return .{ .crossing = crossing, .reachable = true };
}

/// The read-to-read rule walked once per suspend point: no availability shift, no path cut back
/// through the anchor, and no subtraction of the anchor's own suspension. A read at a suspend point
/// is on its near side, and a loop that re-executes it puts the next execution on the far side.
fn referenceReadCrossing(
    fixture: *const SuspendCrossingFixture,
    a: Air.Inst.Index,
    b: Air.Inst.Index,
    seen: []bool,
    stack: []u32,
) CrossingAnswer {
    const graph = &fixture.graph;
    const a_node = fixture.pos_of.get(a) orelse return unknownAnswer();
    const b_node = fixture.pos_of.get(b) orelse return unknownAnswer();
    if (!referenceReaches(graph, a_node, b_node, null, seen, stack)) {
        return .{ .crossing = if (b_node < a_node) .back_edge else .forward, .reachable = false };
    }
    var crossing: SuspendCrossing = .none;
    for (graph.suspend_nodes) |suspend_node| {
        if (suspend_node == EmissionOrder.no_node) continue;
        const continuation = graph.resume_of[suspend_node];
        if (continuation == EmissionOrder.no_node) continue;
        if (!referenceReaches(graph, a_node, suspend_node, null, seen, stack)) continue;
        if (!referenceReaches(graph, continuation, b_node, null, seen, stack)) continue;
        if (suspend_node >= b_node) return .{ .crossing = .back_edge, .reachable = true };
        crossing = .forward;
    }
    return .{ .crossing = crossing, .reachable = true };
}

fn unknownAnswer() CrossingAnswer {
    return .{ .crossing = .unknown, .reachable = false };
}

test "an unreachable read is placed by emission order on either side of the start" {
    const gpa = std.testing.allocator;
    // 0 def -> 1 suspend -> 2 resume -> 3 join. Node 4 is a cleanup-body read: it is entered from the
    // cancel arm and from no ordinary instruction, so no segment of the definition reaches it.
    const edges = [_]u32{ 1, 2, 3 };
    const offsets = [_]u32{ 0, 1, 2, 3, 3, 3 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    // The cleanup body is laid down after the main body, so emission order puts the read after the
    // start even though the reach set does not hold it.
    try std.testing.expectEqual(
        SuspendCrossing.forward,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(4)),
    );
    // The same fallback in the other direction: a read laid down before the start is a back edge.
    try std.testing.expectEqual(
        SuspendCrossing.back_edge,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(2), @enumFromInt(0)),
    );
    // A reachable read on the far side of the suspension is the position-visible crossing.
    try std.testing.expectEqual(
        SuspendCrossing.forward,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(2)),
    );
    // An instruction the position table does not hold (node 5, past the last node) cannot be answered.
    try std.testing.expectEqual(
        SuspendCrossing.unknown,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(5)),
    );
}

test "a witness suspension at or after the read is a back edge" {
    const gpa = std.testing.allocator;
    // 0 def -> 1 read -> 2 suspend -> 3 resume -> 1. The read is written down once, and the back edge
    // from 3 re-executes it on the far side of the suspension.
    const edges = [_]u32{ 1, 2, 3, 1 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 2, .continuation = 3 },
    });
    defer fixture.deinit(gpa);
    // Emission order sees the read before the suspension; only the witness position (2 >= 1) answers
    // that the loop carries the read past it.
    try std.testing.expectEqual(
        SuspendCrossing.back_edge,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(1)),
    );
    // A read laid down after the same suspension is separated in the ordinary direction.
    try std.testing.expectEqual(
        SuspendCrossing.forward,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(3)),
    );
}

test "a definition at a resume point does not inherit that suspension" {
    const gpa = std.testing.allocator;
    // 0 suspend -> 1 def -> 2 read -> 3 repeat -> 0. The definition is the first instruction of the
    // resumed segment, so the suspension that delivered it is behind it, not between it and the read.
    const edges = [_]u32{ 1, 2, 3, 0 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 0, .continuation = 1 },
    });
    defer fixture.deinit(gpa);
    // The definition's segment does reach the suspension (3 -> 0), so the same-segment answer below is
    // the seed rule's doing and not an empty reach set.
    try std.testing.expect(SuspendCrossingFixture.reachesSuspend(&fixture.graph, 1, 0));
    try std.testing.expectEqual(
        SuspendCrossing.none,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(1), @enumFromInt(2)),
    );
}

test "the resume sweep cuts the path that re-executes the definition" {
    const gpa = std.testing.allocator;
    // 4 outside -> 0 def -> 1 read -> 2 suspend -> 3 repeat -> 0. The back edge re-executes the
    // definition at 0 before the read runs again, so the read never finds storage the suspension
    // destroyed.
    const edges = [_]u32{ 1, 2, 3, 0, 0 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4, 5 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 2, .continuation = 3 },
    });
    defer fixture.deinit(gpa);
    try std.testing.expect(SuspendCrossingFixture.reachesSuspend(&fixture.graph, 0, 0));
    try std.testing.expectEqual(
        SuspendCrossing.none,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(1)),
    );
    // A definition outside the cycle (4 -> 0) has no such path back through itself before the read:
    // the suspension stays between the two.
    try std.testing.expectEqual(
        SuspendCrossing.back_edge,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(4), @enumFromInt(1)),
    );
}

test "a read at a suspend point stays in the segment before it" {
    const gpa = std.testing.allocator;
    // 0 def -> 1 suspend -> 2 continuation. The operand read at 1 executes before the suspension;
    // the value the suspension delivers is the one whose range starts at 2.
    const edges = [_]u32{ 1, 2 };
    const offsets = [_]u32{ 0, 1, 2, 2 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    try std.testing.expectEqual(
        SuspendCrossing.none,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(1)),
    );
    try std.testing.expectEqual(
        SuspendCrossing.forward,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(2)),
    );
}

test "a loop carries a suspend-point read past its own suspension" {
    const gpa = std.testing.allocator;
    // 0 def -> 1 suspend -> 2 continuation -> 3 back-edge read -> 1. The read at 1 runs again after
    // the suspension on the next iteration, so the definition reaches it across the back edge.
    const edges = [_]u32{ 1, 2, 3, 1 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    try std.testing.expectEqual(
        SuspendCrossing.back_edge,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(1)),
    );
}

test "a read at a suspend point is not in its continuation's segment" {
    const gpa = std.testing.allocator;
    // 0 prior read -> 1 read at the suspend point -> 2 continuation -> 3 read after the resume.
    const edges = [_]u32{ 1, 2, 3 };
    const offsets = [_]u32{ 0, 1, 2, 3, 3 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    // The read-to-read form starts at the read itself. The definition-side form answers a value's
    // live range: it shifts node 1 to its continuation and would call this pair same-segment.
    try std.testing.expect(!fixture.graph.isSameSegment(
        &fixture.pos_of,
        @enumFromInt(1),
        @enumFromInt(3),
    ));
    // The same read against itself is one instruction in one segment.
    try std.testing.expect(fixture.graph.isSameSegment(
        &fixture.pos_of,
        @enumFromInt(1),
        @enumFromInt(1),
    ));
    // A prior read and a read after the resume are separated as well.
    try std.testing.expect(!fixture.graph.isSameSegment(
        &fixture.pos_of,
        @enumFromInt(0),
        @enumFromInt(3),
    ));
}

test "an anchor reaches a reader only past no suspend point" {
    const gpa = std.testing.allocator;
    // 0 read -> 1 read at the suspend point -> 2 continuation -> 3 read after the resume.
    const edges = [_]u32{ 1, 2, 3 };
    const offsets = [_]u32{ 0, 1, 2, 3, 3 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    // A reader at the suspend point executes before the suspension, so the anchor before it serves
    // it; the reader after the resume is a drive entry of its own and may not name that load.
    try std.testing.expect(fixture.graph.anchorReachesInSegment(
        &fixture.pos_of,
        @enumFromInt(0),
        @enumFromInt(1),
    ));
    try std.testing.expect(!fixture.graph.anchorReachesInSegment(
        &fixture.pos_of,
        @enumFromInt(0),
        @enumFromInt(3),
    ));
    // From the continuation the read after the resume is in the segment, and the reverse direction
    // is not: the question is one-way, and a reader the anchor cannot reach at all is a crossing
    // rather than an answer.
    try std.testing.expect(fixture.graph.anchorReachesInSegment(
        &fixture.pos_of,
        @enumFromInt(2),
        @enumFromInt(3),
    ));
    try std.testing.expect(!fixture.graph.anchorReachesInSegment(
        &fixture.pos_of,
        @enumFromInt(3),
        @enumFromInt(2),
    ));
}

test "a load behind the delivery's continuation does not count the delivery as a crossing" {
    const gpa = std.testing.allocator;
    // 0 delivery suspend -> 1 anchor read -> 2 reader -> 0 (the loop back edge). The read-to-read
    // form sees the delivery again around the loop and calls the pair separated, but the load at 1
    // stands behind the delivery's continuation and runs again on each iteration, so the delivery
    // itself is not a separation for the load. A second suspension still is.
    const edges = [_]u32{ 1, 2, 0 };
    const offsets = [_]u32{ 0, 1, 2, 3 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 0, .continuation = 1 },
    });
    defer fixture.deinit(gpa);
    try std.testing.expect(!fixture.graph.anchorReachesInSegment(
        &fixture.pos_of,
        @enumFromInt(1),
        @enumFromInt(2),
    ));
    try std.testing.expect(fixture.graph.anchorReachesInSegmentDelivered(
        &fixture.pos_of,
        @enumFromInt(1),
        @enumFromInt(2),
        @enumFromInt(0),
    ));

    // 0 delivery -> 1 anchor -> 2 second suspend -> 3 continuation/reader -> 0. The anchor's loop
    // path reaches the second suspension and the reader's continuation is behind it; subtracting
    // the delivery's bit leaves that second bit in the intersection, so the pair stays separated.
    const second_edges = [_]u32{ 1, 2, 3, 0 };
    const second_offsets = [_]u32{ 0, 1, 2, 3, 4 };
    var second = try SuspendCrossingFixture.init(gpa, &second_edges, &second_offsets, &.{
        .{ .node = 0, .continuation = 1 },
        .{ .node = 2, .continuation = 3 },
    });
    defer second.deinit(gpa);
    try std.testing.expect(!second.graph.anchorReachesInSegmentDelivered(
        &second.pos_of,
        @enumFromInt(1),
        @enumFromInt(3),
        @enumFromInt(0),
    ));
}

test "a loop keeps a suspend-point read out of its own segment" {
    const gpa = std.testing.allocator;
    // 0 prior read -> 1 read at the suspend point -> 2 continuation -> 3 back-edge read -> 1.
    const edges = [_]u32{ 1, 2, 3, 1 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    // The back edge re-executes the read at 1 after its own suspension, so the two executions are
    // not one segment. The definition-side form answers a value's live range and cuts the path back
    // through its anchor; the read-to-read form must not.
    try std.testing.expect(!fixture.graph.isSameSegment(
        &fixture.pos_of,
        @enumFromInt(1),
        @enumFromInt(1),
    ));
}

test "the same-drive cycle cuts at a yield and keeps a zcall" {
    const gpa = std.testing.allocator;
    // 0 -> 1 -> 2 -> 0, with 3 outside the cycle.
    const edges = [_]u32{ 1, 2, 0 };
    const offsets = [_]u32{ 0, 1, 2, 3, 3 };
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{});
        defer fixture.deinit(gpa);
        try std.testing.expect(fixture.graph.hasCycleWithinDrive(0));
        try std.testing.expect(fixture.graph.hasCycleWithinDrive(1));
        try std.testing.expect(fixture.graph.hasCycleWithinDrive(2));
        try std.testing.expect(!fixture.graph.hasCycleWithinDrive(3));
    }
    // The same cycle with a yield at 1: its continuation belongs to the next drive, so nothing
    // reaches 0 again within one drive.
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
            .{ .node = 1, .continuation = 2, .is_yield = true },
        });
        defer fixture.deinit(gpa);
        try std.testing.expect(!fixture.graph.hasCycleWithinDrive(0));
        try std.testing.expect(!fixture.graph.hasCycleWithinDrive(1));
        try std.testing.expect(!fixture.graph.hasCycleWithinDrive(2));
    }
    // A `zcall` at the same node keeps its continuation in the drive, so the cycle survives.
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
            .{ .node = 1, .continuation = 2 },
        });
        defer fixture.deinit(gpa);
        try std.testing.expect(fixture.graph.hasCycleWithinDrive(0));
        try std.testing.expect(fixture.graph.hasCycleWithinDrive(2));
    }
}

test "the drive roots stop at a yield and follow a zcall back to the entry" {
    const gpa = std.testing.allocator;
    // 0 entry -> 1 suspend -> 2 continuation -> 3 reader. A yield makes 2 the only root of 3; a
    // zcall keeps the same-drive edge back to the entry, so 3 has two possible drive entries. Both
    // answers are admissible for 3: the difference between them is how many roots there are, and a
    // load hung on 3 needs each of them at or before it, not that there be one.
    const edges = [_]u32{ 1, 2, 3 };
    const offsets = [_]u32{ 0, 1, 2, 3, 3 };
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
            .{ .node = 1, .continuation = 2, .is_yield = true },
        });
        defer fixture.deinit(gpa);
        try std.testing.expect(fixture.graph.driveRootsAtOrBefore(0, 3));
        // The yield itself is the one node no load may be anchored to: its own drive entered at 1
        // and left through the suspension, so nothing before it ran on the drive that comes back.
        try std.testing.expect(!fixture.graph.driveRootsAtOrBefore(0, 1));
    }
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
            .{ .node = 1, .continuation = 2 },
        });
        defer fixture.deinit(gpa);
        try std.testing.expect(fixture.graph.driveRootsAtOrBefore(0, 3));
    }
    // A linear body's one root stands before its reader; a node no root reaches does not answer.
    {
        const linear_edges = [_]u32{1};
        const linear_offsets = [_]u32{ 0, 1, 1, 1 };
        var fixture = try SuspendCrossingFixture.init(gpa, &linear_edges, &linear_offsets, &.{});
        defer fixture.deinit(gpa);
        try std.testing.expect(fixture.graph.driveRootsAtOrBefore(0, 1));
        try std.testing.expect(!fixture.graph.driveRootsAtOrBefore(0, 2));
    }
}

test "a preheader load covers every root that stands at or before its container" {
    const gpa = std.testing.allocator;
    // 0 entry -> 1 loop head -> 2 body -> 1. One root, and it stands before the head, so a load
    // registered on the head runs on the only path that reaches it.
    const loop_edges = [_]u32{ 1, 2, 1 };
    const loop_offsets = [_]u32{ 0, 1, 2, 3 };
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &loop_edges, &loop_offsets, &.{});
        defer fixture.deinit(gpa);
        try std.testing.expect(fixture.graph.driveRootsAtOrBefore(0, 1));
        try std.testing.expect(fixture.graph.driveRootsAtOrBefore(0, 2));
    }
    // The same loop with a resume point inside it (2 -> 3 -> 1): the drive that enters at 3 stands
    // past the head, so the head's load has not run on the path that reaches a reader that way.
    const resume_edges = [_]u32{ 1, 2, 3, 1 };
    const resume_offsets = [_]u32{ 0, 1, 2, 3, 4 };
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &resume_edges, &resume_offsets, &.{
            .{ .node = 2, .continuation = 3 },
        });
        defer fixture.deinit(gpa);
        try std.testing.expect(!fixture.graph.driveRootsAtOrBefore(0, 1));
        try std.testing.expect(!fixture.graph.driveRootsAtOrBefore(0, 2));
        // A node at or past every root qualifies: the continuation is the last one.
        try std.testing.expect(fixture.graph.driveRootsAtOrBefore(0, 3));
    }
}

test "a yield node has no drive root of its own" {
    const gpa = std.testing.allocator;
    // 0 entry -> 1 yield -> 2 continuation. The yield is reachable from the entry, but a resumed
    // drive enters at 2, so no load placed at a root would run on a path that reaches 1 again.
    const edges = [_]u32{ 1, 2 };
    const offsets = [_]u32{ 0, 1, 2, 2 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2, .is_yield = true },
    });
    defer fixture.deinit(gpa);
    try std.testing.expect(!fixture.graph.driveRootsAtOrBefore(0, 1));
    // The continuation is the root of everything after it, which is what the caller places against.
    try std.testing.expect(fixture.graph.driveRootsAtOrBefore(0, 2));
    // The same node answers "no same-drive cycle", which is what routes a yield reader to the
    // prologue; the two queries agree instead of one of them claiming a root the other denies.
    try std.testing.expect(!fixture.graph.hasCycleWithinDrive(1));
}

test "a suspend point without a continuation answers unknown for its own value" {
    const gpa = std.testing.allocator;
    // 1 def -> 0 suspend, and the suspend point wrote no continuation: the body it ends has nothing
    // the emitter re-enters, so the value it would deliver has no first node of a segment.
    const edges = [_]u32{0};
    const offsets = [_]u32{ 0, 0, 1 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 0, .continuation = EmissionOrder.no_node },
    });
    defer fixture.deinit(gpa);
    try std.testing.expectEqual(
        SuspendCrossing.unknown,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(1)),
    );
    // `unknown` is a crossing for the placement decision: the conservative side costs frame bytes.
    try std.testing.expect(fixture.graph.crossesSuspend(&fixture.pos_of, @enumFromInt(0), @enumFromInt(1)));
    // A definition before the suspend point is not affected: its read executes before the suspension
    // that has no continuation, so the segment on this side still holds both.
    try std.testing.expectEqual(
        SuspendCrossing.none,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(1), @enumFromInt(0)),
    );
}

test "the shared closure agrees with a per-suspend-point reference on random graphs" {
    const gpa = std.testing.allocator;
    // The graphs are small enough to answer by walking, and the walk is a different algorithm from
    // the row closure: reachability from one node at a time, no bitset propagation. A row the closure
    // forgets to grow shows up as a disagreement instead of as the same mistake on both sides.
    var prng = std.Random.DefaultPrng.init(0x5eed_5a11);
    const random = prng.random();
    const max_nodes = 7;
    var seen: [max_nodes + 1]bool = undefined;
    var stack: [max_nodes + 1]u32 = undefined;
    for (0..128) |_| {
        const node_count: u32 = 2 + random.uintLessThan(u32, max_nodes - 1);
        var edges: std.ArrayListUnmanaged(u32) = .empty;
        defer edges.deinit(gpa);
        var offsets: std.ArrayListUnmanaged(u32) = .empty;
        defer offsets.deinit(gpa);
        try offsets.append(gpa, 0);
        for (0..node_count) |_| {
            for (0..random.uintLessThan(u32, 3)) |_| try edges.append(gpa, random.uintLessThan(u32, node_count));
            try offsets.append(gpa, @intCast(edges.items.len));
        }
        var suspends: std.ArrayListUnmanaged(SuspendCrossingFixture.Suspend) = .empty;
        defer suspends.deinit(gpa);
        var suspended = [_]bool{false} ** max_nodes;
        for (0..random.uintLessThan(u32, 4)) |_| {
            const node = random.uintLessThan(u32, node_count);
            if (suspended[node]) continue;
            suspended[node] = true;
            // A suspend point whose body runs off its end has no continuation, which is the shape
            // `availabilityPoint` answers `null` for; otherwise the continuation is one of its
            // successors, as the builder derives it from `fallThrough`.
            const fan = offsets.items[node + 1] - offsets.items[node];
            const continuation: u32 = if (fan == 0)
                EmissionOrder.no_node
            else
                edges.items[offsets.items[node] + random.uintLessThan(u32, fan)];
            try suspends.append(gpa, .{ .node = node, .continuation = continuation, .is_yield = random.boolean() });
        }
        var fixture = try SuspendCrossingFixture.init(gpa, edges.items, offsets.items, suspends.items);
        defer fixture.deinit(gpa);
        // One index past the last node exercises the "not laid down" answer.
        for (0..node_count + 1) |def_index| {
            for (0..node_count + 1) |use_index| {
                const def: Air.Inst.Index = @enumFromInt(@as(u32, @intCast(def_index)));
                const use: Air.Inst.Index = @enumFromInt(@as(u32, @intCast(use_index)));
                try std.testing.expectEqual(
                    referenceCrossing(&fixture, def, use, &seen, &stack),
                    fixture.graph.classifyCrossing(&fixture.pos_of, def, use),
                );
                try std.testing.expectEqual(
                    referenceReadCrossing(&fixture, def, use, &seen, &stack),
                    fixture.graph.classifyReadToRead(&fixture.pos_of, def, use),
                );
                // The two narrower forms must answer what the full answer says: the placement rules
                // read the state, and only the reporter reads `reachable`.
                try std.testing.expectEqual(
                    fixture.graph.classifyCrossing(&fixture.pos_of, def, use).crossing,
                    fixture.graph.classifySuspendCrossing(&fixture.pos_of, def, use),
                );
            }
        }
    }
}

test "a body whose entry the tables never recorded is a read failure" {
    const gpa = std.testing.allocator;
    var order: EmissionOrder = .{
        .sema = undefined,
        .body_tree = undefined,
        .gpa = gpa,
        .lowered_try_of = undefined,
    };
    defer order.deinit();
    var body_tree: BodyTree = .{};
    defer body_tree.deinit(gpa);
    try body_tree.bodies.append(gpa, .{ .owner = null, .body_kind = .block_body, .key = .none });
    // A container body with no owner and no recorded entry cannot be continued from: `null` names the
    // step that asked, while `no_node` would read as "runs off the end" and shorten the path.
    try std.testing.expectEqual(@as(?u32, null), fallOffBody(undefined, &body_tree, &order, 0));
    try std.testing.expectEqual(@as(?u32, EmissionOrder.no_node), fallOffBody(undefined, &body_tree, &order, EmissionOrder.no_node));
}

test "a repeat whose loop body has no entry is not a legal back edge" {
    const gpa = std.testing.allocator;
    var order: EmissionOrder = .{
        .sema = undefined,
        .body_tree = undefined,
        .gpa = gpa,
        .lowered_try_of = undefined,
    };
    defer order.deinit();
    try order.first_of.append(gpa, EmissionOrder.no_node);
    try order.entered_bodies.append(gpa, true);
    // An empty but entered loop body is not the same as "runs off its end": a repeat must close a
    // cycle, so the helper answers null and the builder refuses instead of appending no edge.
    try std.testing.expectEqual(@as(?u32, null), repeatBackEdgeEntry(&order, 0));
    order.first_of.items[0] = 3;
    try std.testing.expectEqual(@as(?u32, 3), repeatBackEdgeEntry(&order, 0));
    // A body id that names no body or one the recording never entered is the same refusal.
    try std.testing.expectEqual(@as(?u32, null), repeatBackEdgeEntry(&order, EmissionOrder.no_node));
    order.entered_bodies.items[0] = false;
    try std.testing.expectEqual(@as(?u32, null), repeatBackEdgeEntry(&order, 0));
}
