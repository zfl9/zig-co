//! Suspension graph in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const InstView = @import("./InstView.zig");
const BodyTree = @import("./BodyTree.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const LoweredTry = @import("./LoweredTry.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstTable = @import("./InstTable.zig");
const BodyKind = BodyTree.BodyKind;
const abortCompilation = FailureChannel.abortCompilation;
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
///   * the read is reachable from the definition at all (`reaches`). A cleanup body is entered only
///     from the owning site's cancel arm, so the path to a read there crosses the site's own
///     suspend bit: the read executes in the cancel drive, after that site suspended, and sees the
///     value only through the storage the producing segment wrote before it suspended (the state
///     that call site paused on). Without this half a def read only there would look like it never
///     leaves its segment.
///   * no suspend point lies on a path from the definition to the read (`can_reach_suspend` against
///     `cut_rows`). Reachability alone would accept a read at the loop head that the back edge carries
///     past a suspension, and that read gets the storage the suspension destroyed.
///
/// The graph constructor (`build`) is the single place a new suspend point or
/// control-flow tag is taught to this graph. A missing suspend point owns no bit and cuts no
/// segment; a missing edge lets a fixed point skip a path. Both are silent, so a new shape arrives
/// with its edge and a corpus case that flips a placement verdict.
///
/// Entry points by domain:
///
/// * node-domain queries (`u32` ids into `EmissionOrder.order`): structural CFG membership
///   `inCycle`, then the suspension-aware `driveRootsAtOrBefore`, `resumeOf`, `isSuspendPoint`.
/// * inst-domain queries (`Air.Inst.Index` plus the `InstTable` that maps it to a node):
///   `crossesSuspend`, `isSameSegment`, `anchorReachesInSegment`,
///   `resumeSaveReachesReader`. The table is required because a
///   node id is an emission position, not an AIR index.
/// * placement entry: `liveAcrossSuspend`, the one form that also writes the
///   `live-across-suspend` event.
///
/// The read-only queries take `*SuspensionGraph` rather than `*const`: they rebuild `query_seen`,
/// `query_stack` and `cache` for the current `(start, cut)`, so the answer is independent of call
/// order while the cost is not. Treat the receiver as a query session, not as a pure function; a
/// caller that interleaves anchors pays for each cache rebuild.
const SuspensionGraph = @This();

// --- Graph storage ---
/// Allocator for the graph slices and query scratch.
gpa: std.mem.Allocator,
/// The zfn this graph describes; every suspension crossing belongs to one function body and
/// the `live-across-suspend` line names it alongside the instruction pair.
func_index: InternPool.Index,
/// Successor lists in compressed form: `succ[offsets[node]..offsets[node + 1]]`, zero-length for
/// an instruction control does not leave.
offsets: []u32 = &.{},
/// Successor node ids in the compressed rows indexed by `offsets`.
succ: []u32 = &.{},
/// Words per suspend-set row: the suspend-point count rounded up to whole words.
row_words: usize = 0,
/// Suspend points reachable from a node.
can_reach_suspend: []u64 = &.{},
/// Node bitset: whether some suspend point's continuation reaches the node, itself included. It is
/// the condition `ensureScratch` checks before rebuilding the pruned resume rows: a cut node outside
/// this set can be entered by neither prune (`continuation == cut_node` at the seed,
/// `successor == cut_node` during propagation), so its rows would equal the unpruned ones, which one
/// table per graph serves.
resume_reachable: []u64 = &.{},
// --- Suspend metadata ---
/// The node a suspend point resumes at, `no_node` for every other node. It is what lets a `zcall`
/// result and a `@yield` resume value start their live range after the resume instead of at the
/// instruction that produced them.
resume_of: []u32 = &.{},
/// The suspend point a node is, as the bit it owns in every `can_reach_suspend` and `cut_rows`
/// row, `no_suspend_bit` for every other node. A value a suspend point delivers must not be
/// reported as crossing that same point: it comes into existence on the far side of it.
///
/// Not `LabelTables.suspend_ordinal_of`: that one numbers the resume `pc` cases in body-scan order
/// and ends up in the frame; this one is a bit position in the reach rows, follows emission order,
/// and never leaves this graph. Sharing the word would invite a body that passes one for the other.
suspend_bit: []u32 = &.{},
/// Suspend node per bit; the seed of `can_reach_suspend`, `resume_reachable` and `cut_rows`.
suspend_nodes: []u32 = &.{},
/// Whether a node is a `@yield`. A yield always ends its drive, so a resumed drive enters at the
/// continuation and must not traverse the yield edge backwards in the drive-root proof. A `zcall`
/// keeps its edge traversable there because a child that finishes synchronously continues in the
/// caller's drive; its continuation is still a drive root for the yield case. Structural cycle
/// membership expands both kinds.
is_yield: []bool = &.{},
/// Whether a node is the continuation of some suspend point. Drive-entry roots are the entry body's
/// first node plus every continuation.
is_continuation: []bool = &.{},
// --- Reverse edges ---
/// Reverse successor lists in compressed form: `pred[pred_offsets[node]..pred_offsets[node + 1]]`.
/// The drive-root query walks backwards from a reader.
pred_offsets: []u32 = &.{},
/// Predecessor node ids in the compressed rows indexed by `pred_offsets`.
pred: []u32 = &.{},
// --- Query scratch ---
/// Scratch for the cycle, drive-root and placement walks. They never nest, so they share one
/// generation stamp array and one stack; `query_generation` is bumped per query. `ensureScratch`
/// reuses the stack for its reach DFS and its `cut_rows` worklist.
query_seen: []u32 = &.{},
/// Shared DFS/worklist stack for the non-nesting query walks.
query_stack: []u32 = &.{},
/// Generation stamp bumped for each query so scratch slots read as cleared without a full memset.
query_generation: u32 = 0,
// --- Placement cache ---
/// The rows one placement question needs, cached across the reads of one definition.
cache: QueryCache = .{},

/// The "no suspend bit" answer for `suspend_bit`: the node is not a suspend point, so no row owns
/// a bit for it. It spells the same value as `EmissionOrder.no_node` -- both mark an absent entry,
/// not a node -- but carries the bit domain's name so a comparison asks its own table's question.
const no_suspend_bit: u32 = std.math.maxInt(u32);

/// The placement paths that report a `live-across-suspend` record, one member each. The kind is a
/// closed set because the event's shape is a contract the `live-across-suspend-reach` gate reads: a
/// producer that invented a name would print a line the gate counts under no key, and the count it
/// was meant to contribute would vanish from a total that still looked complete.
///
/// The member answers "which placement path asked", not "which frame slot the value lands in".
/// `alloc` and `register_value` happen to name a `FrameSlotSource`, `z_value` and `block_param` do not:
/// a call result and a `@yield` resume value share `z_value` because they share the segment query
/// (`SuspensionGraph.zInstResultStaysInSegment`) even though the frame files them under two sources.
/// Giving that predicate two kinds would make the log say more than the predicate knows.
///
/// Not `pub`: the callers pass an inferred enum literal, so no other file names this type. The log
/// token is what they share, not the declaration.
const LiveAcrossSuspendKind = enum {
    alloc,
    /// The value a z instruction produces: a call result or a `@yield` resume value.
    z_value,
    block_param,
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
/// `user` is the instruction whose storage access has to reach the anchor -- the
/// definition for a local and a spilled value, the delivering instruction for a call result and a
/// block parameter. The answer is `true` for every crossing, `unknown` included: the caller decides what a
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
    user: Air.Inst.Index,
) bool {
    const answer = graph.classifyCrossing(pos_of, anchor, user);
    // A back-edge crossing is the shape a position comparison cannot see: the read sits before the
    // suspension in emission order and the loop brings it around to run again after it. That is the
    // only crossing this event names -- `forward` is visible to a position comparison, so counting it
    // here would report every ordinary crossing twice. A read the anchor never reaches is not this
    // shape either: `classifyFromStart` places it by emission order alone, and the frame slot it needs
    // is the cancel drive's, so it is a crossing for the caller and no event here.
    if (answer.reachable and answer.crossing == .back_edge) {
        log.debug("live-across-suspend: func={d} kind={s} use_inst={d} anchor={d}", .{
            @intFromEnum(graph.func_index), kind.token(), @intFromEnum(user), @intFromEnum(anchor),
        });
    }
    return answer.crossing != .none;
}

/// Whether every runtime read of a z instruction's result stays in the segment that produces it,
/// so no suspension ever stands between the value and a read of it. A call site's callee writes
/// the result in the segment that resumes past the z instruction, and a yield's resume value
/// save stores the `.resuming` payload's value into its slot in that same segment, so in both
/// cases the reads are the caller's own uses and no later write reaches the slot.
///
/// The z instruction is a suspend point, so its live range starts at the continuation; the graph
/// query knows that, and it also knows about the read a loop carries back, which the read's
/// emission position alone cannot show. Only a runtime reader `EmissionOrder.readersOf` reports
/// counts: debug records and a `br` targeting the instruction itself are not reads.
pub fn zInstResultStaysInSegment(
    graph: *SuspensionGraph,
    emission_order: *const EmissionOrder,
    z_inst: Air.Inst.Index,
) bool {
    // Both callers hand in an instruction their own body-tree scans produced (`CallSites` decodes
    // `call_site_of` from the body tree and `ValueRequests` collects `resume_value_requests`),
    // and a successful recording covers every member of every body it
    // collects. A miss is therefore the collection and the recording disagreeing, not a shape:
    // answering `false` would put the value in a frame slot the correct answer may not need, and
    // would leave the inconsistency that produced it silently in place.
    if (!emission_order.hasNode(z_inst)) {
        abortCompilation("a z instruction carrying a placement request is outside the emission order: inst={d}", .{
            @intFromEnum(z_inst),
        });
    }
    var readers = emission_order.readersOf(z_inst);
    while (readers.next()) |user| {
        // The result is delivered by the segment that resumes past the z instruction, and the
        // reads that share that segment never see a suspension between the two. A read a loop
        // carries back does, even though it is written down in this same segment: the z
        // instruction's own earlier execution is what wrote the slot the read finds.
        if (graph.liveAcrossSuspend(&emission_order.pos_of, .z_value, z_inst, user)) return false;
    }
    return true;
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

/// Construct an empty graph owned by `gpa` for the function `func_index`; tables are allocated by
/// `build` or the test fixture.
pub fn init(gpa: std.mem.Allocator, func_index: InternPool.Index) SuspensionGraph {
    return .{ .gpa = gpa, .func_index = func_index };
}

/// Allocate and zero the per-node, per-suspend and per-query tables. The production builder and the
/// cross-suspension fixture both start here, so a table added to the row sets or the scratch cannot
/// leave one of them with an uninitialized slice: `deinit` frees whatever this function allocated,
/// and the two callers then fill the edge tables (`offsets`/`succ`, and the reverse lists derived
/// from them).
fn initFields(
    gpa: std.mem.Allocator,
    func_index: InternPool.Index,
    node_count: u32,
    suspend_count: usize,
) !SuspensionGraph {
    const row_words = (suspend_count + 63) / 64;
    const row_count = @as(usize, node_count) * row_words;
    var graph = SuspensionGraph.init(gpa, func_index);
    errdefer graph.deinit();
    graph.row_words = row_words;
    graph.can_reach_suspend = try gpa.alloc(u64, row_count);
    @memset(graph.can_reach_suspend, 0);
    graph.resume_reachable = try gpa.alloc(u64, @as(usize, node_count + 63) / 64);
    @memset(graph.resume_reachable, 0);
    graph.resume_of = try gpa.alloc(u32, node_count);
    @memset(graph.resume_of, EmissionOrder.no_node);
    graph.suspend_bit = try gpa.alloc(u32, node_count);
    @memset(graph.suspend_bit, no_suspend_bit);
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
    graph.cache.cut_rows_unpruned = try gpa.alloc(u64, row_count);
    @memset(graph.cache.cut_rows_unpruned, 0);
    graph.cache.cut_queued = try gpa.alloc(bool, node_count);
    @memset(graph.cache.cut_queued, false);
    return graph;
}

pub fn deinit(self: *SuspensionGraph) void {
    const gpa = self.gpa;
    gpa.free(self.offsets);
    gpa.free(self.succ);
    gpa.free(self.can_reach_suspend);
    gpa.free(self.resume_reachable);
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
    gpa.free(self.cache.cut_rows_unpruned);
    gpa.free(self.cache.cut_queued);
    self.* = .{ .gpa = gpa, .func_index = @enumFromInt(0) };
}

/// Successor nodes of `node` in the derived control-flow graph.
pub fn successors(self: *const SuspensionGraph, node: u32) []const u32 {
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

/// Whether the emission control-flow graph has a cycle through `node`: a non-empty path from
/// `node` back to it. This is a structural query over the emitted CFG; it deliberately expands
/// every edge, including the continuation edge of `@yield` and `zcall`, so a loop whose back edge
/// crosses a suspension still reports true. The reader is the original instruction, not the load
/// the redirect inserts: that load has no graph node and runs exactly when its reader does.
///
/// Drive frequency is not decided here. A group whose anchor lies on a cycle is only a candidate
/// for `preheaderFor`; that proof separately rejects a container whose preheader a resume drive
/// skips (`driveRootsAtOrBefore`) or whose member path crosses a suspension
/// (`anchorReachesInSegment`). The parameter source turns the refusal into its entry load, while
/// other sources keep their reader anchors. A node outside every cycle answers false.
pub fn inCycle(self: *SuspensionGraph, node: u32) bool {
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
/// `inCycle` answers structural cycle membership independently and still places a yield node on a
/// loop's cycle; the two questions answer different properties.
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
    user: Air.Inst.Index,
) SuspendCrossing {
    return self.classifyCrossing(pos_of, def, user).crossing;
}

/// The definition-side query in full, including whether the read lies in the anchor's segment at
/// all. The reporter is the one consumer that needs that second field; every placement decision
/// narrows it to the state through `classifySuspendCrossing`.
fn classifyCrossing(
    self: *SuspensionGraph,
    pos_of: *const InstTable,
    def: Air.Inst.Index,
    user: Air.Inst.Index,
) CrossingAnswer {
    const def_node = pos_of.get(def) orelse return .{ .crossing = .unknown, .reachable = false };
    const user_node = pos_of.get(user) orelse return .{ .crossing = .unknown, .reachable = false };
    const start = self.availabilityPoint(def_node) orelse return .{ .crossing = .unknown, .reachable = false };
    return self.classifyFromStart(start, def_node, self.suspend_bit[def_node], user_node);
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
    return self.classifyFromStart(a_node, EmissionOrder.no_node, no_suspend_bit, b_node);
}

/// The shared classifier. `start` is the first node of the anchor's live range, `cut_node` the
/// definition whose re-execution begins a new value (`no_node` for a read anchor), and
/// `own_suspend_bit` the suspension that delivers the anchor (`no_suspend_bit` for a read, whose own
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
        // No segment of the anchor reaches this read at all: it sits in a body this graph has no
        // edge into, so a path outside the modeled control flow is the only way to execute it.
        // Placement keeps the value in the frame; emission order is all that is left to classify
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
    const arrived = rowOf(self.resumeRows(), self.row_words, use_node);
    for (reached, arrived, 0..) |left, right, word| {
        var both = left & right;
        // The anchor's own suspend point: a value a `zcall` or `@yield` delivers does not have
        // to survive the suspension that delivered it, so that bit never counts, however many
        // paths lead back to the point. A read anchor passes `no_suspend_bit` here: its own suspension
        // is exactly what separates a later execution of the read.
        if (own_suspend_bit != no_suspend_bit and own_suspend_bit / 64 == word) {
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
/// `FrameSignature`. A placement path asks `liveAcrossSuspend` instead: the same question,
/// plus the record of why the value left the stack. The read-to-read comparison has its own form
/// (`classifyReadToRead`); a read is not a definition and must not be shifted to the continuation.
pub fn crossesSuspend(
    self: *SuspensionGraph,
    pos_of: *const InstTable,
    def: Air.Inst.Index,
    user: Air.Inst.Index,
) bool {
    return self.classifySuspendCrossing(pos_of, def, user) != .none;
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
fn isSameSegment(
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

/// Whether a framed resume value's save reaches `reader` in one segment. The save runs at the
/// yield's continuation, so the live range starts there and the yield's own suspension is already
/// behind it; another suspension between the save and the reader still separates them and keeps
/// the reader on a slot load. The caller also requires the reader to be laid down after the save:
/// the emitter redirects these readers when it lays the save, and a reader already emitted cannot
/// be pointed at a later load.
pub fn resumeSaveReachesReader(
    self: *SuspensionGraph,
    pos_of: *const InstTable,
    yield_inst: Air.Inst.Index,
    reader: Air.Inst.Index,
) bool {
    const yield_node = pos_of.get(yield_inst) orelse return false;
    const reader_node = pos_of.get(reader) orelse return false;
    const start = self.resume_of[yield_node];
    if (start == EmissionOrder.no_node) return false;
    return self.classifyFromStart(start, EmissionOrder.no_node, no_suspend_bit, reader_node).crossing == .none;
}

/// The node a suspend point resumes at: the first instruction of the segment its suspension opens,
/// which is where the emitter lays the resume label. `EmissionOrder.no_node` for a node that is not
/// a suspend point and for a point control leaves the function behind (a `ret` follows it, so no
/// reader can stand behind it either).
///
/// This is `availabilityPoint`'s table read on its own, for the callers that ask where a delivered
/// value becomes readable rather than whether a definition and a read share a segment.
pub fn resumeOf(self: *const SuspensionGraph, node: u32) u32 {
    alwaysAssert(node < self.resume_of.len, "a resume position was asked for a node outside the graph: node={d}", .{node});
    return self.resume_of[node];
}

/// Whether any suspend point is reachable from `inst` in the emission CFG. The ret-location
/// contract asks this of every write through a zfn's result pointer: a write that can reach a
/// suspension can be separated from the terminal return by a drive boundary, so its bytes would
/// be lost in an entry-zone stack slot or a reissued caller result location. A miss in `pos_of`
/// is conservatively a reachable suspension: the write is not laid down where the graph can rule
/// one out.
pub fn reachesSuspendFrom(self: *const SuspensionGraph, pos_of: *const InstTable, inst: Air.Inst.Index) bool {
    const node = pos_of.get(inst) orelse return true;
    alwaysAssert(node < @as(u32, @intCast(self.suspend_bit.len)), "a result write is outside the graph: node={d}", .{node});
    const row = rowOf(self.can_reach_suspend, self.row_words, node);
    for (row) |word| if (word != 0) return true;
    return false;
}

/// Whether `node` is a suspend point (`z_yield` or `z_call`) in emission order. The table is private
/// so a caller asks the question instead of reading the bit position that encodes it; `resumeOf`
/// answers the other half, where the point resumes.
pub fn isSuspendPoint(self: *const SuspensionGraph, node: u32) bool {
    alwaysAssert(node < self.suspend_bit.len, "a suspend-point question was asked for a node outside the graph: node={d}", .{node});
    return self.suspend_bit[node] != no_suspend_bit;
}

/// The node a definition's live range becomes available at: a suspend point delivers its value
/// only after the resume, so the first instruction of the new segment is where its storage first
/// holds the value. `null` when that suspend point has no continuation the emitter wrote, which
/// is the second way `unknown` arises.
///
/// A read at the same suspend point is not shifted: it executes before the suspension, and the
/// read-to-read query starts where the read stands.
fn availabilityPoint(self: *const SuspensionGraph, node: u32) ?u32 {
    if (self.suspend_bit[node] == no_suspend_bit) return node;
    const continuation = self.resume_of[node];
    return if (continuation == EmissionOrder.no_node) null else continuation;
}

/// The rows one placement question needs, cached across the reads of one definition: a placement
/// decision asks about every read of the same anchor, so the answer is rebuilt only when the anchor
/// changes. The keys are per product rather than one pair: `start` names the live range whose reach
/// set is `reach`, and `cut` the definition whose pruned rows are `cut_rows`.
const QueryCache = struct {
    /// First node of the live range: the anchor itself, or its continuation when it is a suspend point.
    start: u32 = EmissionOrder.no_node,
    /// The anchor definition whose re-execution begins a new value. `no_node` when the anchor is a
    /// read: re-executing a read does not produce a fresh value, so no path is cut.
    cut: u32 = EmissionOrder.no_node,
    /// Nodes reachable from `start`, one bit per node.
    reach: []u64 = &.{},
    /// Per-node suspend sets with the paths that come back through `cut` cut: bit `b` is set when
    /// the continuation of suspend point `b` reaches the node without entering `cut`. Built only for
    /// an anchor a continuation can reach; every other anchor reads `cut_rows_unpruned`.
    cut_rows: []u64 = &.{},
    /// The same sets with no path cut, built on first use and never rebuilt. An anchor whose cut node
    /// no continuation reaches and a read anchor (`no_node`) prune nothing, so one table per graph
    /// answers all of them.
    cut_rows_unpruned: []u64 = &.{},
    /// Whether `cut_rows_unpruned` has been built.
    unpruned_rows_built: bool = false,
    /// Whether the rows the query being classified reads are the pruned `cut_rows` rather than
    /// `cut_rows_unpruned`. `ensureScratch` decides it once per query and `resumeRows` reads it, so
    /// the selector cannot ask a different question than the build was keyed on.
    rows_pruned: bool = false,
    /// Worklist flags of the `cut_rows` propagation.
    cut_queued: []bool = &.{},
};

/// Build the per-query sets `classifyFromStart` asks for. `start_node` is the first node of the
/// live range, and `cut_node` the definition whose re-execution begins a new value; `no_node` means
/// the anchor is a read, so no path is cut.
///
/// The two sets are keyed apart because they answer to different anchors: the reach set depends on
/// `start_node` alone, the pruned rows on `cut_node` alone. A single key would rebuild the reach set
/// whenever two anchors share a live-range start and differ in their cut, which is the shape of a
/// definition query followed by the anchor/reader queries that group its loads.
fn ensureScratch(self: *SuspensionGraph, start_node: u32, cut_node: u32) void {
    if (self.cache.start != start_node) {
        self.cache.start = start_node;
        fillReach(self, self.cache.reach, start_node);
    }
    // A cut node no continuation reaches prunes nothing (`closeResumeReachable` states why), so its
    // rows are the unpruned table every such anchor shares; it is built on first use and never
    // rebuilt. A read anchor takes the same table for the same reason: re-executing a read produces
    // no fresh value, so nothing is cut. Neither branch touches `cut_rows`, so a pruned entry cached
    // here survives any number of unpruned queries between the two that need it.
    if (cut_node == EmissionOrder.no_node or !isBitSet(self.resume_reachable, cut_node)) {
        self.cache.rows_pruned = false;
        if (!self.cache.unpruned_rows_built) {
            fillCutRows(self, self.cache.cut_rows_unpruned, EmissionOrder.no_node);
            self.cache.unpruned_rows_built = true;
        }
        return;
    }
    self.cache.rows_pruned = true;
    if (self.cache.cut == cut_node) return;
    self.cache.cut = cut_node;
    fillCutRows(self, self.cache.cut_rows, cut_node);
}

/// Fill `bits` with the nodes reachable from `start`, the start included. A plain DFS: a node's answer
/// does not depend on the path that reached it, and marking on push visits every node once.
fn fillReach(self: *SuspensionGraph, bits: []u64, start: u32) void {
    @memset(bits, 0);
    setBit(bits, start);
    var stack_len: usize = 0;
    self.query_stack[stack_len] = start;
    stack_len += 1;
    while (stack_len > 0) {
        stack_len -= 1;
        const node = self.query_stack[stack_len];
        for (self.successors(node)) |successor| {
            if (isBitSet(bits, successor)) continue;
            setBit(bits, successor);
            self.query_stack[stack_len] = successor;
            stack_len += 1;
        }
    }
}

/// Fill `rows` with the resume sets the read is asked against: bit `b` is set on every node the
/// continuation of suspend point `b` reaches. `cut_node` is the definition whose re-execution begins
/// a new value; `no_node` cuts nothing.
///
/// The cut exists because a definition inside a loop executes again on the next iteration and produces
/// a fresh value, so a read the loop reaches by executing the definition again reads that new one.
/// Without it, `load; add_safe` with a suspend later in the same loop body reports a crossing no
/// execution can take. A read anchor has no such fresh value: `cut_node` is `no_node`, so the loop's
/// suspension stays on the path and the next execution of the read is a later segment.
///
/// The rows are a set-union dataflow, so a worklist hands a grown row to its successors instead of
/// paying a full node scan per round; `cut_queued` keeps a growing row from being pushed once per
/// predecessor. Every seed is laid down before the drain, because a bit seeded after its node was
/// popped would never propagate.
fn fillCutRows(self: *SuspensionGraph, rows: []u64, cut_node: u32) void {
    @memset(rows, 0);
    @memset(self.cache.cut_queued, false);
    var stack_len: usize = 0;
    for (self.suspend_nodes) |node| {
        if (node == EmissionOrder.no_node) continue;
        const suspend_bit = self.suspend_bit[node];
        // `suspend_nodes` and `suspend_bit` are filled by the same recording, so this is an internal
        // invariant, not a fourth answer: skipping the seed would leave every query about this
        // point answering for a suspension the graph does not cut at.
        alwaysAssert(suspend_bit != no_suspend_bit, "suspend node without a suspend bit: node={d}", .{node});
        // Every successor of a suspend point is on the far side of that suspension. The resume
        // continuation is the usual one, but a `z_call` also has a cancel edge into its cleanup
        // child: a value defined before the site is read there in a different drive, so the site's
        // bit must reach that entry too. Seeding only `resume_of` left the cancel arm outside every
        // resume segment and let a pre-call definition look same-segment to a cleanup reader.
        for (self.successors(node)) |successor| {
            // A definition that is itself a far-side successor is produced by that edge, so it
            // does not cross it; seeding there would hand its bit to every successor.
            if (successor == cut_node) continue;
            setSuspendBit(rowOf(rows, self.row_words, successor), suspend_bit);
            if (self.cache.cut_queued[successor]) continue;
            self.cache.cut_queued[successor] = true;
            self.query_stack[stack_len] = successor;
            stack_len += 1;
        }
    }
    while (stack_len > 0) {
        stack_len -= 1;
        const node = self.query_stack[stack_len];
        self.cache.cut_queued[node] = false;
        const row = rowOf(rows, self.row_words, node);
        for (self.successors(node)) |successor| {
            if (successor == cut_node) continue;
            if (!unionRow(rowOf(rows, self.row_words, successor), row)) continue;
            if (self.cache.cut_queued[successor]) continue;
            self.cache.cut_queued[successor] = true;
            self.query_stack[stack_len] = successor;
            stack_len += 1;
        }
    }
}

/// The resume rows the query being classified reads, as `ensureScratch` decided: the unpruned table
/// when the anchor's cut prunes nothing, the per-cut table otherwise.
fn resumeRows(self: *const SuspensionGraph) []u64 {
    return if (self.cache.rows_pruned) self.cache.cut_rows else self.cache.cut_rows_unpruned;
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
    lowered_try_of: *const LoweredTry.Table,
    node: u32,
) ?u32 {
    if (node == EmissionOrder.no_node) return EmissionOrder.no_node;
    if (!emission_order.hasNodes(node)) return null;
    const inst = emission_order.instAt(node);
    if (emission_order.nextInBody(inst)) |next| return next;
    return fallOffBody(sema, body_tree, emission_order, lowered_try_of, emission_order.bodyOfNode(node));
}

/// Where the end of a body continues. A loop body that runs out the bottom re-enters its own head --
/// that is the back edge, and it is the only one the emitter writes without a `repeat`. The entry and
/// cleanup bodies are entered from outside the control flow (the prologue and the cancel arm), so
/// their end goes nowhere. Every other listed child body belongs to a container and continues at that
/// container's join, except a child of a noreturn block container: its container materializes no join
/// and its body ends in a terminal instruction. The switch is exhaustive on purpose: a new `BodyKind`
/// fails to compile here until it is classified, instead of silently picking up a container's join.
fn fallOffBody(
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    lowered_try_of: *const LoweredTry.Table,
    body_id: u32,
) ?u32 {
    if (body_id == EmissionOrder.no_body) return EmissionOrder.no_node;
    if (body_id >= body_tree.bodyCount()) return null;
    const body_kind = body_tree.bodyKind(body_id);
    switch (body_kind) {
        .loop_body => return emission_order.bodyEntry(body_id),
        .main, .cleanup_body => return EmissionOrder.no_node,
        .block_body, .then_body, .else_body, .try_body, .case_body, .switch_else_body, .inline_body => {},
    }
    const owner = body_tree.ownerOf(body_id) orelse return null;
    if (body_kind == .block_body or body_kind == .inline_body) {
        if (InstView.containerIsNoreturn(sema, owner)) return EmissionOrder.no_node;
    }
    return bodyContainerContinuation(sema, body_tree, emission_order, lowered_try_of, owner);
}

/// The node a container's join starts at: the member that follows the container in the container's
/// own body. A lowered try has no member of its own standing in the flow, so its join is read from the
/// payload stand-in, which is what the consumers of the try's value follow.
fn bodyContainerContinuation(
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    lowered_try_of: *const LoweredTry.Table,
    body_container: Air.Inst.Index,
) ?u32 {
    if (emission_order.nodeOf(body_container)) |node| return fallThrough(sema, body_tree, emission_order, lowered_try_of, node);
    // Not laid down: the only body container the emitter takes out of the flow is a lowered try, whose
    // branch reads the flag stand-in and whose value the payload stand-in carries.
    const lowered = lowered_try_of.get(body_container) orelse return null;
    const payload_node = emission_order.nodeOf(lowered.payload_inst) orelse return null;
    return fallThrough(sema, body_tree, emission_order, lowered_try_of, payload_node);
}

/// The node a container's child body starts at, falling through to the container's join when the
/// body is empty. A noreturn block container has no join: an empty child still has no successor.
/// An empty child whose fall-through node is a runtime-bit `z_label` is likewise terminal: no
/// branch argument exists to enter that block parameter, and the shape Sema leaves is the dead
/// else arm of an exhaustive switch when safety is off, which the emitter closes with `unreach`.
fn bodyContainerEntry(
    sema: *const Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    lowered_try_of: *const LoweredTry.Table,
    node: u32,
    body_id: u32,
) Zcu.SemaError!?u32 {
    const entry = emission_order.bodyEntry(body_id) orelse return null;
    if (entry != EmissionOrder.no_node) return entry;
    const container = emission_order.instAt(node);
    const tag = AirView.tagOf(sema, container);
    if ((tag == .block or tag == .dbg_inline_block) and InstView.containerIsNoreturn(sema, container)) {
        return EmissionOrder.no_node;
    }
    const continuation = fallThrough(sema, body_tree, emission_order, lowered_try_of, node) orelse return null;
    if (continuation != EmissionOrder.no_node) {
        const next_inst = emission_order.instAt(continuation);
        if (AirView.tagOf(sema, next_inst) == .z_label) {
            const next_ty = AirView.typeOfIndex(sema, next_inst);
            if (try next_ty.hasRuntimeBitsSema(sema.pt)) return EmissionOrder.no_node;
        }
    }
    return continuation;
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

/// Close `resume_reachable` under the edges: a node is in the set when some far-side successor of a
/// suspend point reaches it, the successor itself included. The seeds are every successor, not only
/// `resume_of`: a `z_call`'s cancel arm is a far-side successor too, and `fillCutRows` cuts a path
/// that enters the anchor definition from any of them. The walk is the plain multi-seed DFS of
/// `fillReach`: reachability needs no dataflow, because a node's answer does not depend on the path
/// that reached it. It borrows the graph's worklist stack for the same reason
/// `closeCanReachSuspend` does: no query runs while the graph is still being built.
///
/// The set answers one question for the placement cache: whether cutting the anchor definition out of
/// the resume rows can change them at all. Neither prune in `fillCutRows` can fire on a cut node
/// outside this set, so the rows such an anchor asks for are the unpruned table.
fn closeResumeReachable(graph: *SuspensionGraph) void {
    @memset(graph.resume_reachable, 0);
    var stack_len: usize = 0;
    for (graph.suspend_nodes) |node| {
        if (node == EmissionOrder.no_node) continue;
        for (graph.successors(node)) |successor| {
            if (isBitSet(graph.resume_reachable, successor)) continue;
            setBit(graph.resume_reachable, successor);
            graph.query_stack[stack_len] = successor;
            stack_len += 1;
        }
    }
    while (stack_len > 0) {
        stack_len -= 1;
        const node = graph.query_stack[stack_len];
        for (graph.successors(node)) |successor| {
            if (isBitSet(graph.resume_reachable, successor)) continue;
            setBit(graph.resume_reachable, successor);
            graph.query_stack[stack_len] = successor;
            stack_len += 1;
        }
    }
}

/// What a lowered `try` contributes to the graph, keyed by either of its two stand-in nodes.
///
/// The branch reads the flag, so the flag node owns both outgoing edges: the continuation, which
/// the payload read opens behind the branch, and the error body. The payload read has no branch of
/// its own; once the continuation runs it, it falls through to the member after the try.
const TryStandIn = union(enum) {
    /// The flag node, which the branch reads.
    flag: struct {
        /// The lowered try both stand-ins belong to, for refusal messages.
        try_inst: Air.Inst.Index,
        /// The payload read the success arm opens with.
        payload: u32,
        /// The error body the branch enters.
        error_body: u32,
    },
    /// The payload read; its only edge is its own fall-through.
    payload: Air.Inst.Index,
};

/// Build the control-flow graph over the order the walk fixed, then close the suspension rows under
/// its edges. The `cut_rows` half of the criterion is built per query (`ensureScratch`), because it
/// depends on the anchor definition; `resume_reachable` tells it which anchors can change the rows,
/// so the ones that cannot share a table built once. A body-tree or emission-order read that does not
/// hold returns a classified failure: the graph is derived from the pass's own tables, so the body
/// boundary can report and roll back a miss instead of taking the process down. The graph's own
/// freshly built tables stay on the panic side (`buildReverseEdges`'s target bound); they check the
/// builder, not the input.
pub fn build(
    gpa: std.mem.Allocator,
    sema: *Sema,
    body_tree: *const BodyTree,
    emission_order: *const EmissionOrder,
    lowered_try_of: *const LoweredTry.Table,
    func_index: InternPool.Index,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!SuspensionGraph {
    const node_count: u32 = @intCast(emission_order.orderedInsts().len);
    const suspend_count: usize = emission_order.suspendPoints().len;
    var graph = try SuspensionGraph.initFields(gpa, func_index, node_count, suspend_count);
    // A refusal below returns `error.ZLoweringFail`, so this release covers those paths as well as
    // the allocation errors.
    errdefer graph.deinit();
    graph.offsets = try gpa.alloc(u32, @as(usize, node_count) + 1);

    // A lowered try is laid down as two stand-ins plus the branch that reads the flag;
    // `TryStandIn` states which node owns which edge.
    var try_stand_ins: std.AutoHashMapUnmanaged(u32, TryStandIn) = .empty;
    defer try_stand_ins.deinit(gpa);
    var lowered_it = lowered_try_of.iterator();
    while (lowered_it.next()) |entry| {
        // Every node below is an instruction the recording laid down inside a body it collected, so a
        // miss is the body collection and the recording disagreeing, not a shape. Leaving the node or
        // edge out would let `classifySuspendCrossing` answer `none` for a read that really crosses the
        // suspension, and the value such a read needs would be left in storage that does not survive it.
        const flag_node = emission_order.nodeOf(entry.flag_inst) orelse
            return sink.fail(.decodeAirFmt("suspension-graph-try-flag", "inst={d}", .{@intFromEnum(entry.try_inst)}));
        const payload_node = emission_order.nodeOf(entry.payload_inst) orelse
            return sink.fail(.decodeAirFmt("suspension-graph-try-payload", "inst={d}", .{@intFromEnum(entry.try_inst)}));
        const try_body = body_tree.childBodyId(entry.try_inst, .try_body, .none) orelse
            return sink.fail(.decodeAirFmt("suspension-graph-try-body", "inst={d}", .{@intFromEnum(entry.try_inst)}));
        // A second claimant would overwrite one try's edges with another's. The stand-ins are
        // pass-owned, so a duplicate is an internal invariant, not a user shape.
        const flag = try try_stand_ins.getOrPut(gpa, flag_node);
        alwaysAssert(!flag.found_existing, "two lowered tries claim one flag node: inst={d} node={d}", .{
            @intFromEnum(entry.try_inst), flag_node,
        });
        flag.value_ptr.* = .{ .flag = .{ .try_inst = entry.try_inst, .payload = payload_node, .error_body = try_body } };
        const payload = try try_stand_ins.getOrPut(gpa, payload_node);
        alwaysAssert(!payload.found_existing, "two lowered tries claim one payload node: inst={d} node={d}", .{
            @intFromEnum(entry.try_inst), payload_node,
        });
        payload.value_ptr.* = .{ .payload = entry.try_inst };
    }

    var edges: std.ArrayListUnmanaged(u32) = .empty;
    defer edges.deinit(gpa);
    graph.offsets[0] = 0;
    for (0..node_count) |node_usize| {
        const node: u32 = @intCast(node_usize);
        const inst = emission_order.instAt(node);
        const tag = AirView.tagOf(sema, inst);
        graph.is_yield[node] = tag == .z_yield;
        if (try_stand_ins.get(node)) |stand_in| {
            switch (stand_in) {
                .flag => |flag| {
                    try appendEdge(&edges, gpa, flag.payload);
                    const entry = (try bodyContainerEntry(sema, body_tree, emission_order, lowered_try_of, node, flag.error_body)) orelse
                        return sink.fail(.decodeAirFmt("suspension-graph-try-edge", "inst={d}", .{@intFromEnum(flag.try_inst)}));
                    try appendEdge(&edges, gpa, entry);
                },
                .payload => |try_inst| {
                    const continuation = fallThrough(sema, body_tree, emission_order, lowered_try_of, node) orelse
                        return sink.fail(.decodeAirFmt("suspension-graph-try-edge", "inst={d}", .{@intFromEnum(try_inst)}));
                    try appendEdge(&edges, gpa, continuation);
                },
            }
        } else switch (tag) {
            // A suspend point resumes at its continuation. That edge is what the criterion is about: a
            // value defined before it and read after it has lost its storage to the suspension. The
            // arm's tag set is `TagSets.suspend_point`, the one table the plan and the emission order
            // read the same question from; `check-suspension-graph-arms.py` holds the two equal.
            .z_yield, .z_call => {
                const continuation = fallThrough(sema, body_tree, emission_order, lowered_try_of, node) orelse
                    return sink.fail(.decodeAirFmt("suspension-graph-continuation", "inst={d}", .{@intFromEnum(inst)}));
                graph.resume_of[node] = continuation;
                try appendEdge(&edges, gpa, continuation);
                // A zcall also owns a cancel arm: the guard branches into the cleanup child when
                // the task's canceling flag is set at the site's done path. That is a real derived
                // edge, not a resume edge -- the drive it opens is the cancel drive, and the
                // cleanup's own fall-through ends it. The guard's branch is what witnesses the edge
                // in the emitted body, so no special-case is needed there.
                if (tag == .z_call) {
                    if (body_tree.childBodyId(inst, .cleanup_body, .none)) |cleanup_body| {
                        const entry = (try bodyContainerEntry(sema, body_tree, emission_order, lowered_try_of, node, cleanup_body)) orelse
                            return sink.fail(.decodeAirFmt("suspension-graph-cleanup", "inst={d}", .{@intFromEnum(inst)}));
                        try appendEdge(&edges, gpa, entry);
                    }
                }
            },
            .block, .dbg_inline_block, .loop => {
                // The enclosing arm admitted only these three tags; name each result and fail loud
                // rather than defaulting an unexpected tag to a loop body.
                const body_kind: BodyKind = switch (tag) {
                    .block => .block_body,
                    .dbg_inline_block => .inline_body,
                    .loop => .loop_body,
                    else => abortCompilation("a non-container reached the container graph arm: tag={s}", .{@tagName(tag)}),
                };
                // A laid-down container was entered by the walk, which enters a container only through
                // the body tree: no child body means the two disagree, and the arm would otherwise
                // leave the container's whole body out of the graph.
                const child = body_tree.childBodyId(inst, body_kind, .none) orelse
                    return sink.fail(.decodeAirFmt("suspension-graph-container", "tag={s} inst={d}", .{ @tagName(tag), @intFromEnum(inst) }));
                const entry = (try bodyContainerEntry(sema, body_tree, emission_order, lowered_try_of, node, child)) orelse
                    return sink.fail(.decodeAirFmt("suspension-graph-container", "tag={s} inst={d}", .{ @tagName(tag), @intFromEnum(inst) }));
                try appendEdge(&edges, gpa, entry);
            },
            .cond_br => {
                const then_body = body_tree.childBodyId(inst, .then_body, .none) orelse
                    return sink.fail(.decodeAirFmt("suspension-graph-cond-br-then", "inst={d}", .{@intFromEnum(inst)}));
                const then_entry = (try bodyContainerEntry(sema, body_tree, emission_order, lowered_try_of, node, then_body)) orelse
                    return sink.fail(.decodeAirFmt("suspension-graph-cond-br-then", "inst={d}", .{@intFromEnum(inst)}));
                try appendEdge(&edges, gpa, then_entry);
                const else_body = body_tree.childBodyId(inst, .else_body, .none) orelse
                    return sink.fail(.decodeAirFmt("suspension-graph-cond-br-else", "inst={d}", .{@intFromEnum(inst)}));
                const else_entry = (try bodyContainerEntry(sema, body_tree, emission_order, lowered_try_of, node, else_body)) orelse
                    return sink.fail(.decodeAirFmt("suspension-graph-cond-br-else", "inst={d}", .{@intFromEnum(inst)}));
                try appendEdge(&edges, gpa, else_entry);
            },
            .switch_br, .loop_switch_br => {
                // A zero-width operand takes exactly one case and the emitter branches straight to
                // it (`InstView.switchFold`). Deriving the other prongs as well would describe control
                // flow no drive performs, and the else body is then the wrong place to land: with
                // runtime safety off it is empty, so `bodyContainerEntry` spells the edge as the
                // container's fall-through and the emitted-body edge check reads it on the join.
                const switch_payload = InstView.payloadAs(sema, inst, .pl_op_switch);
                const folded_case: ?u32 = switch (try InstView.switchFold(sema, inst)) {
                    .case_idx => |case_idx| case_idx,
                    .none, .refuse_valueless => null,
                };
                var case_iter = switch_payload.cases.caseCursor();
                while (case_iter.next()) |switch_case| {
                    if (folded_case) |folded| {
                        if (folded != switch_case.index) continue;
                    }
                    const child = body_tree.childBodyId(inst, .case_body, .{ .case_idx = switch_case.index }) orelse
                        return sink.fail(.decodeAirFmt("suspension-graph-switch-case", "inst={d} case_idx={d}", .{ @intFromEnum(inst), switch_case.index }));
                    const entry = (try bodyContainerEntry(sema, body_tree, emission_order, lowered_try_of, node, child)) orelse
                        return sink.fail(.decodeAirFmt("suspension-graph-switch-case", "inst={d} case_idx={d}", .{ @intFromEnum(inst), switch_case.index }));
                    try appendEdge(&edges, gpa, entry);
                }
                // A folded switch never enters its else arm. The `refuse_valueless` answer keeps the
                // normal edges: the emitter refuses that shape before any emitted body is checked.
                if (folded_case == null) {
                    // The body tree tables a `switch_else_body` for every switch, empty or not, so a miss is the
                    // body tree and this graph disagreeing rather than a switch without an else arm.
                    const else_body = body_tree.childBodyId(inst, .switch_else_body, .none) orelse
                        return sink.fail(.decodeAirFmt("suspension-graph-switch-else", "inst={d}", .{@intFromEnum(inst)}));
                    const else_entry = (try bodyContainerEntry(sema, body_tree, emission_order, lowered_try_of, node, else_body)) orelse
                        return sink.fail(.decodeAirFmt("suspension-graph-switch-else", "inst={d}", .{@intFromEnum(inst)}));
                    try appendEdge(&edges, gpa, else_entry);
                }
            },
            // A `br` leaves for the join of the block it names, which is the member that follows that block
            // in the block's own body.
            .br => {
                const join = bodyContainerContinuation(sema, body_tree, emission_order, lowered_try_of, InstView.dataAs(sema, inst, .br).block_inst) orelse
                    return sink.fail(.decodeAirFmt("suspension-graph-br", "inst={d}", .{@intFromEnum(inst)}));
                try appendEdge(&edges, gpa, join);
            },
            // A `repeat` re-enters the loop head: the back edge the loop-carried rule needed a clause for.
            .repeat => {
                const loop_inst = InstView.dataAs(sema, inst, .repeat).loop_inst;
                // The back edge is the whole point of this arm: a `repeat` that cannot name the first
                // node of its loop body would drop it, and a read the loop carries back past a suspension
                // would then look like a same-segment read.
                const child = body_tree.childBodyId(loop_inst, .loop_body, .none) orelse
                    return sink.fail(.decodeAirFmt("suspension-graph-repeat", "inst={d}", .{@intFromEnum(loop_inst)}));
                const entry = repeatBackEdgeEntry(emission_order, child) orelse
                    return sink.fail(.decodeAirFmt("suspension-graph-repeat", "inst={d}", .{@intFromEnum(loop_inst)}));
                try appendEdge(&edges, gpa, entry);
            },
            // A dispatch re-enters the loop-switch head. The next operand is supplied on the back
            // edge to the head block parameter; a resume continues into the head's *successors*
            // rather than re-evaluating the initial operand's definition. The dispatch's own
            // operand use is checked at the dispatch node, where it executes.
            .switch_dispatch => {
                const head = emission_order.nodeOf(InstView.dataAs(sema, inst, .br).block_inst) orelse
                    return sink.fail(.decodeAirFmt("suspension-graph-dispatch", "inst={d}", .{@intFromEnum(inst)}));
                try appendEdge(&edges, gpa, head);
            },
            // Terminators: control does not continue in this function.
            .ret, .ret_safe, .ret_load, .trap, .unreach => {},
            else => {
                const next = fallThrough(sema, body_tree, emission_order, lowered_try_of, node) orelse
                    return sink.fail(.decodeAirFmt("suspension-graph-continuation", "inst={d}", .{@intFromEnum(inst)}));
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
    for (emission_order.suspendPoints(), 0..) |suspend_point, suspend_bit| {
        // The walk records a suspend point only after laying that instruction down, so a miss here is
        // the record and the node table disagreeing. Skipping the seed would leave every query about
        // this point answering for a suspension the graph does not know exists.
        const node = emission_order.nodeOf(suspend_point) orelse
            return sink.fail(.decodeAirFmt("suspension-graph-suspend", "inst={d}", .{@intFromEnum(suspend_point)}));
        // One node, one bit. A second claim would overwrite the first, and the first bit's own-suspension
        // subtraction would then silently stop matching the node it was recorded for.
        alwaysAssert(graph.suspend_bit[node] == no_suspend_bit, "suspend point recorded twice: inst={d} node={d}", .{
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
    // The resume-reachable set is what lets the placement cache skip a row build, so it is closed here
    // rather than on first query: the queries only read it.
    closeResumeReachable(&graph);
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
        var graph = try SuspensionGraph.initFields(gpa, @enumFromInt(0), node_count, suspends.len);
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
        closeResumeReachable(&graph);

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

    /// Fill the per-cut rows for `cut_node` and hand them back: the operation the cache skips when a
    /// cut node is outside `resume_reachable`, used by a test to show the skip reproduces them. The
    /// cache key is left naming the rows it now holds, because the fill overwrote them and a later
    /// query must not reuse a table built for another anchor.
    fn rebuildPrunedRows(fixture: *SuspendCrossingFixture, cut_node: u32) []const u64 {
        fixture.graph.fillCutRows(fixture.graph.cache.cut_rows, cut_node);
        fixture.graph.cache.cut = cut_node;
        return fixture.graph.cache.cut_rows;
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
/// point and some far-side successor of the point reaches the read without entering the definition
/// again. The far side is the resume continuation, and for a `z_call` also the cancel arm. The
/// production query merges two row sets and then subtracts the definition's own point; this walks
/// the two sides separately.
///
/// One clause is a transcription rather than an independent derivation: the skip of a far-side
/// successor that is the anchor definition (`successor == def_node`). The reason is the same
/// sentence the production seed carries -- that value is produced by the edge -- so a differential
/// mismatch there would prove nothing. The rule itself is pinned by the "a definition at a resume
/// point does not inherit that suspension" test.
fn referenceCrossing(
    fixture: *const SuspendCrossingFixture,
    def: Air.Inst.Index,
    user: Air.Inst.Index,
    seen: []bool,
    stack: []u32,
) CrossingAnswer {
    const graph = &fixture.graph;
    const def_node = fixture.pos_of.get(def) orelse return unknownAnswer();
    const user_node = fixture.pos_of.get(user) orelse return unknownAnswer();
    const start = graph.availabilityPoint(def_node) orelse return unknownAnswer();
    if (!referenceReaches(graph, start, user_node, null, seen, stack)) {
        return .{ .crossing = if (user_node < start) .back_edge else .forward, .reachable = false };
    }
    const own_bit = graph.suspend_bit[def_node];
    var crossing: SuspendCrossing = .none;
    for (graph.suspend_nodes) |suspend_node| {
        if (suspend_node == EmissionOrder.no_node) continue;
        if (own_bit != no_suspend_bit and graph.suspend_bit[suspend_node] == own_bit) continue;
        if (!referenceReaches(graph, start, suspend_node, null, seen, stack)) continue;
        var far_side_reaches = false;
        for (graph.successors(suspend_node)) |successor| {
            if (successor == def_node) continue;
            if (referenceReaches(graph, successor, user_node, def_node, seen, stack)) {
                far_side_reaches = true;
                break;
            }
        }
        if (!far_side_reaches) continue;
        if (suspend_node >= user_node) return .{ .crossing = .back_edge, .reachable = true };
        crossing = .forward;
    }
    return .{ .crossing = crossing, .reachable = true };
}

/// The read-to-read rule walked once per suspend point: no availability shift, no path cut back
/// through the anchor, and no subtraction of the anchor's own suspension. A read at a suspend point
/// is on its near side, and a loop that re-executes it puts the next execution on the far side.
/// "Far side" is every successor of the point, matching the production seed.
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
        if (!referenceReaches(graph, a_node, suspend_node, null, seen, stack)) continue;
        var far_side_reaches = false;
        for (graph.successors(suspend_node)) |successor| {
            if (referenceReaches(graph, successor, b_node, null, seen, stack)) {
                far_side_reaches = true;
                break;
            }
        }
        if (!far_side_reaches) continue;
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

test "a cleanup read is a crossing even though no resume reaches it" {
    const gpa = std.testing.allocator;
    // 0 def -> 1 suspend -> 2 resume, and 3 is a cleanup-body read: it is entered from the cancel arm
    // and from no ordinary instruction, so the definition's reach set does not hold it. This is the
    // counterexample the design record keeps: the definition really does reach the suspension, but no
    // continuation reaches the read, and the read's row in either table is zero, so the old
    // intersection-only rule answered `none` while cleanup is exactly where the frame slot is needed.
    const edges = [_]u32{ 1, 2 };
    const offsets = [_]u32{ 0, 1, 2, 2, 2 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    try std.testing.expect(SuspendCrossingFixture.reachesSuspend(&fixture.graph, 0, 0));
    // `resume_reachable` says the same thing the intersection rule read: no resume reaches the read.
    // It is only the cache's pruning condition, not a reachability answer, so the placement question
    // still comes from the reach clause and the read keeps its frame slot.
    try std.testing.expect(!isBitSet(fixture.graph.resume_reachable, 3));
    try std.testing.expect(fixture.graph.crossesSuspend(&fixture.pos_of, @enumFromInt(0), @enumFromInt(3)));
    try std.testing.expectEqual(
        SuspendCrossing.forward,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(3)),
    );
    try std.testing.expect(!fixture.graph.classifyCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(3)).reachable);
    // The anchor's cut node is outside `resume_reachable` too, so the query answered from the shared
    // rows: the per-cut table is still empty, and the read's own row in the table it did read is
    // empty as well -- the answer cannot have come from the rows.
    try std.testing.expect(!isBitSet(fixture.graph.resume_reachable, 0));
    try std.testing.expect(fixture.graph.cache.unpruned_rows_built);
    try std.testing.expect(!fixture.graph.cache.rows_pruned);
    for (fixture.graph.cache.cut_rows) |word| try std.testing.expectEqual(@as(u64, 0), word);
    for (rowOf(fixture.graph.cache.cut_rows_unpruned, fixture.graph.row_words, 3)) |word| {
        try std.testing.expectEqual(@as(u64, 0), word);
    }
}

test "a reachable cleanup read is separated by the cancel edge" {
    const gpa = std.testing.allocator;
    // 0 def -> 1 suspend -> 2 resume, and 1 also branches to 3, the cleanup entry. Node 3 defines
    // a value that node 4 reads in the same cleanup. The cancel edge is what puts 3 and 4 on the
    // far side of the site's suspension; without it the read would only be the unreachable fallback
    // the previous test pins.
    const edges = [_]u32{ 1, 2, 3, 4 };
    const offsets = [_]u32{ 0, 1, 3, 3, 4, 4 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    try std.testing.expect(isBitSet(fixture.graph.resume_reachable, 3));
    try std.testing.expect(isBitSet(fixture.graph.resume_reachable, 4));
    const spanning = fixture.graph.classifyCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(4));
    try std.testing.expect(spanning.reachable);
    try std.testing.expectEqual(SuspendCrossing.forward, spanning.crossing);
    try std.testing.expect(fixture.graph.crossesSuspend(&fixture.pos_of, @enumFromInt(0), @enumFromInt(4)));
    // The cleanup-local definition is already on the far side. The host's bit must not become a new
    // boundary between that definition and its reader in the same cleanup.
    try std.testing.expect(!fixture.graph.crossesSuspend(&fixture.pos_of, @enumFromInt(3), @enumFromInt(4)));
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

test "a definition no continuation reaches reads the shared resume rows" {
    const gpa = std.testing.allocator;
    // 0 def -> 1 suspend -> 2 resume -> 3 read. The definition stands in the straight-line stretch
    // before the first suspension, so no continuation reaches it and the cut can skip nothing: the
    // query reads the rows every such anchor shares instead of rebuilding its own.
    const edges = [_]u32{ 1, 2, 3 };
    const offsets = [_]u32{ 0, 1, 2, 3, 3 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    try std.testing.expect(!isBitSet(fixture.graph.resume_reachable, 0));
    try std.testing.expectEqual(
        SuspendCrossing.forward,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(3)),
    );
    try std.testing.expect(fixture.graph.cache.unpruned_rows_built);
    // The per-cut table is still the empty one the fields started with: that is what proves the query
    // answered from the shared rows instead of rebuilding them.
    for (fixture.graph.cache.cut_rows) |word| try std.testing.expectEqual(@as(u64, 0), word);
    // Rebuilding this anchor's own rows is the operation the reuse replaces, and it has to reproduce
    // the shared table word for word -- that equality is the whole argument for skipping the build.
    try std.testing.expectEqualSlices(
        u64,
        fixture.graph.cache.cut_rows_unpruned,
        fixture.rebuildPrunedRows(0),
    );
    // The next read of the same definition reuses both tables and answers the same way.
    try std.testing.expectEqual(
        SuspendCrossing.forward,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(2)),
    );
}

test "a definition behind a resume rebuilds the resume rows its cut changes" {
    const gpa = std.testing.allocator;
    // 0 -> 1 suspend -> 2 def after the resume -> 3 read -> 1. The read's back edge reaches the
    // suspension again, but it passes through the definition, which produces a fresh value first:
    // the cut at 2 is what keeps the suspension out of the rows the read is asked against.
    const edges = [_]u32{ 1, 2, 3, 1 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 1, .continuation = 2 },
    });
    defer fixture.deinit(gpa);
    try std.testing.expect(isBitSet(fixture.graph.resume_reachable, 2));
    // The suspension really is on the path from 2 to 3, so the answer below is the cut's doing and
    // not an unreachable read's position fallback.
    try std.testing.expect(SuspendCrossingFixture.reachesSuspend(&fixture.graph, 2, 0));
    try std.testing.expectEqual(
        SuspendCrossing.none,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(2), @enumFromInt(3)),
    );
    // This anchor is one a continuation reaches, so the query built the per-cut rows and never needed
    // the shared table.
    try std.testing.expectEqual(@as(u32, 2), fixture.graph.cache.cut);
    try std.testing.expect(!fixture.graph.cache.unpruned_rows_built);
}

test "a loop definition reads the rows its own cut changes" {
    const gpa = std.testing.allocator;
    // 4 outside -> 0 def -> 1 read -> 2 suspend -> 3 repeat -> 0. The back edge re-executes the
    // definition before the read, so the read never finds the storage the suspension destroyed.
    const edges = [_]u32{ 1, 2, 3, 0, 0 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4, 5 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 2, .continuation = 3 },
    });
    defer fixture.deinit(gpa);
    // The read-to-read form cuts nothing, so it builds the shared rows and the suspension keeps the
    // two reads apart.
    try std.testing.expectEqual(
        SuspendCrossing.back_edge,
        fixture.graph.classifyReadToRead(&fixture.pos_of, @enumFromInt(0), @enumFromInt(1)).crossing,
    );
    try std.testing.expect(isBitSet(fixture.graph.resume_reachable, 0));
    // With the definition as the anchor the same read lies in its segment, because the loop
    // re-executes the definition first. The shared rows answer `back_edge`, so `none` proves the
    // pruned table was selected; the two rows show the bit the cut removed.
    try std.testing.expectEqual(
        SuspendCrossing.none,
        fixture.graph.classifySuspendCrossing(&fixture.pos_of, @enumFromInt(0), @enumFromInt(1)),
    );
    try std.testing.expect(isBitSet(rowOf(fixture.graph.cache.cut_rows_unpruned, fixture.graph.row_words, 1), 0));
    try std.testing.expect(!isBitSet(rowOf(fixture.graph.cache.cut_rows, fixture.graph.row_words, 1), 0));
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

test "a resume save reaches only readers before the next suspension" {
    const gpa = std.testing.allocator;
    // 0 yield -> 1 save/continuation -> 2 reader -> 3 yield -> 4 continuation -> 5 reader. The first
    // reader runs in the save's segment; the second is past the next yield and needs the slot.
    const edges = [_]u32{ 1, 2, 3, 4, 5 };
    const offsets = [_]u32{ 0, 1, 2, 3, 4, 5, 5 };
    var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
        .{ .node = 0, .continuation = 1 },
        .{ .node = 3, .continuation = 4 },
    });
    defer fixture.deinit(gpa);
    try std.testing.expect(fixture.graph.resumeSaveReachesReader(
        &fixture.pos_of,
        @enumFromInt(0),
        @enumFromInt(2),
    ));
    try std.testing.expect(!fixture.graph.resumeSaveReachesReader(
        &fixture.pos_of,
        @enumFromInt(0),
        @enumFromInt(5),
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

test "structural cycle membership ignores suspend kind" {
    const gpa = std.testing.allocator;
    // 0 -> 1 -> 2 -> 0, with 3 outside the cycle.
    const edges = [_]u32{ 1, 2, 0 };
    const offsets = [_]u32{ 0, 1, 2, 3, 3 };
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{});
        defer fixture.deinit(gpa);
        try std.testing.expect(fixture.graph.inCycle(0));
        try std.testing.expect(fixture.graph.inCycle(1));
        try std.testing.expect(fixture.graph.inCycle(2));
        try std.testing.expect(!fixture.graph.inCycle(3));
    }
    // A yield on the cycle keeps its continuation edge in the structural query: the node still
    // lies on the cycle even though a resumed drive starts at its continuation.
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
            .{ .node = 1, .continuation = 2, .is_yield = true },
        });
        defer fixture.deinit(gpa);
        try std.testing.expect(fixture.graph.inCycle(0));
        try std.testing.expect(fixture.graph.inCycle(1));
        try std.testing.expect(fixture.graph.inCycle(2));
    }
    // A `zcall` at the same node answers the same structural question.
    {
        var fixture = try SuspendCrossingFixture.init(gpa, &edges, &offsets, &.{
            .{ .node = 1, .continuation = 2 },
        });
        defer fixture.deinit(gpa);
        try std.testing.expect(fixture.graph.inCycle(0));
        try std.testing.expect(fixture.graph.inCycle(2));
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
    // The linear node is on no cycle either; its refusal as an anchor comes from the drive-root
    // query, not from structural cycle membership.
    try std.testing.expect(!fixture.graph.inCycle(1));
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
        for (0..node_count + 1) |def_idx| {
            for (0..node_count + 1) |user_index| {
                const def: Air.Inst.Index = @enumFromInt(@as(u32, @intCast(def_idx)));
                const user: Air.Inst.Index = @enumFromInt(@as(u32, @intCast(user_index)));
                try std.testing.expectEqual(
                    referenceCrossing(&fixture, def, user, &seen, &stack),
                    fixture.graph.classifyCrossing(&fixture.pos_of, def, user),
                );
                try std.testing.expectEqual(
                    referenceReadCrossing(&fixture, def, user, &seen, &stack),
                    fixture.graph.classifyReadToRead(&fixture.pos_of, def, user),
                );
                // The two narrower forms must answer what the full answer says: the placement rules
                // read the state, and only the reporter reads `reachable`.
                try std.testing.expectEqual(
                    fixture.graph.classifyCrossing(&fixture.pos_of, def, user).crossing,
                    fixture.graph.classifySuspendCrossing(&fixture.pos_of, def, user),
                );
            }
        }
        // A cut node no continuation reaches prunes nothing, so rebuilding its rows must reproduce
        // the shared table word for word. That equality is what lets the cache answer such an anchor
        // from the shared rows instead of building a table that cannot differ.
        try std.testing.expect(fixture.graph.cache.unpruned_rows_built);
        for (0..node_count) |cut_index| {
            const cut_node: u32 = @intCast(cut_index);
            if (isBitSet(fixture.graph.resume_reachable, cut_node)) continue;
            try std.testing.expectEqualSlices(
                u64,
                fixture.graph.cache.cut_rows_unpruned,
                fixture.rebuildPrunedRows(cut_node),
            );
        }
    }
}

test "a body whose entry the tables never recorded is a read failure" {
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
    const container = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = void_ty,
        .payload = 0,
    } } });
    try AirWriter.setBlockBody(&sema, container, &.{});
    try writer.setMainBody(&.{container});
    var body_tree: BodyTree = .{};
    defer body_tree.deinit(gpa);
    try body_tree.scanBodies(&sema, @enumFromInt(0), AirView.mainBodyRef(&sema).get());
    var order = EmissionOrder.init(undefined, gpa);
    defer order.deinit();
    var lowered_try_of: LoweredTry.Table = .{};
    defer lowered_try_of.deinit(gpa);
    // Body 1 is the empty block child. The order never recorded it, so neither a member node nor a
    // lowered-try stand-in names its continuation: `null` is returned, while `no_node` would read
    // as "runs off the end" and shorten the path.
    try std.testing.expectEqual(@as(?u32, null), fallOffBody(&sema, &body_tree, &order, &lowered_try_of, 1));
    try std.testing.expectEqual(@as(?u32, EmissionOrder.no_node), fallOffBody(&sema, &body_tree, &order, &lowered_try_of, EmissionOrder.no_body));
}

test "a repeat whose loop body has no entry is not a legal back edge" {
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
    const empty_loop = try writer.appendInst(.{ .tag = .loop, .data = .{ .ty_pl = .{
        .ty = void_ty,
        .payload = 0,
    } } });
    try AirWriter.setBlockBody(&sema, empty_loop, &.{});
    const body_member = try writer.appendZLabel(0, void_ty);
    const nonempty_loop = try writer.appendInst(.{ .tag = .loop, .data = .{ .ty_pl = .{
        .ty = void_ty,
        .payload = 0,
    } } });
    try AirWriter.setBlockBody(&sema, nonempty_loop, &.{body_member});
    try writer.setMainBody(&.{ empty_loop, nonempty_loop });

    var body_tree: BodyTree = .{};
    defer body_tree.deinit(gpa);
    try body_tree.scanBodies(&sema, @enumFromInt(0), AirView.mainBodyRef(&sema).get());
    var lowered_try_of: LoweredTry.Table = .{};
    defer lowered_try_of.deinit(gpa);
    var sink: FailureChannel.FailureSink = .{};
    var order = EmissionOrder.init(&sema, gpa);
    defer order.deinit();
    try order.build(.{
        .body_tree = &body_tree,
        .lowered_try_of = &lowered_try_of,
        .block_params = null,
        .missed_refs = &.{},
        .failure_sink = &sink,
    });

    // Body 1 is the empty loop body: entered but with no member, so a repeat cannot close a cycle
    // through it. Body 2 holds the label and answers its recorded entry node.
    try std.testing.expectEqual(@as(?u32, null), repeatBackEdgeEntry(&order, 1));
    const entry = order.bodyEntry(2) orelse return error.TestUnexpectedResult;
    try std.testing.expect(entry != EmissionOrder.no_node);
    try std.testing.expectEqual(@as(?u32, entry), repeatBackEdgeEntry(&order, 2));
    // A body id that names no body, and an order that never recorded the body, answer absence.
    try std.testing.expectEqual(@as(?u32, null), repeatBackEdgeEntry(&order, EmissionOrder.no_body));
    var unrecorded = EmissionOrder.init(undefined, gpa);
    defer unrecorded.deinit();
    try std.testing.expectEqual(@as(?u32, null), repeatBackEdgeEntry(&unrecorded, 0));
}
