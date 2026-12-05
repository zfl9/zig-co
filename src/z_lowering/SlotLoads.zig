//! Slot loads in the lowering pass.
//!
//! The loads that read one frame slot: which users are readers, where each load is inserted, and
//! how many readers one load serves. The engine is source-agnostic -- a caller supplies the slot's
//! write model (one point, or a container's deliveries) and availability, and the engine owns
//! grouping, preheader promotion, entry fallback and cleanup insertion. It reads the emission
//! order, the suspension graph and the plan tables; it never asks which frame-slot source the
//! value came from.
//!
//! Public entries and the literal combinations each accepts. The parameter types are private, so
//! these combinations are the contract; a new caller that passes a different pair is a new source,
//! not a new spelling of an existing one.
//!
//! | entry | `SlotWrite` | `CleanupProof` | `LoadAnchorKind` | other |
//! |---|---|---|---|---|
//! | `insertSlotLoads` | `.before_body` | `.unconditional` | `.def_reader` | `at_entry = true` |
//! | `groupReaders` | `.at` or `.deliveries` | `.write_dominates_site`, `.deliveries_outside_cleanup`, or `.none` | `.def_reader` or `.continuation` | -- |
//! | `groupByBody` | -- | -- | `.def_reader` | `delivered_by` only for a loop-switch result |
//! | `installGroupedLoads` | -- | -- | every kind the groups carry | `on_refuse` only from `emitSpills` |
//! | `serveSlotReads` | `.deliveries` | `.deliveries_outside_cleanup` | `.def_reader` | one value container |
//! | `serveReads` | -- | -- | -- | `ReadSource.slot` or `.single` |
//! | `collectEmittedReaders` / `isEmittedRead` | -- | -- | -- | the shared reader filter |
//!
//! `groupReaders` is the frame-slot, resume-value and call-result wrapper; `insertSlotLoads` is the
//! parameter wrapper and the only entry that may create the entry load. `groupByBody` is called
//! directly only by the loop-switch gear, whose slot a re-entry rewrites and which therefore skips
//! the preheader. `installGroupedLoads` is the common install step, not a second grouping policy.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const AirWriter = @import("./AirWriter.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstTable = @import("./InstTable.zig");
const Operands = @import("./Operands.zig");
const PlanTables = @import("./PlanTables.zig");
const SpliceTables = @import("./SpliceTables.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const TypeFacts = @import("./TypeFacts.zig");
const LoadsBefore = SpliceTables.LoadsBefore;
const WritableWalker = Operands.WritableWalker;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;

/// The slot-load engine: the pass state it reads, the two tables it fills, and the insertion
/// rules that turn one slot's readers into loads. The source stages build it from the prologue
/// walker; the engine never imports that walker.
const SlotLoads = @This();

sema: *Sema,
gpa: std.mem.Allocator,
failures: *FailureChannel.FailureSink,
writer: *AirWriter,
emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
tables: *PlanTables,
emission_order: *const EmissionOrder,
graph: *SuspensionGraph,
loads_before: *LoadsBefore,

/// One value container's write model: the container whose result the slot holds, and every
/// instruction that can deliver into it. The write list is an over-approximation of the stores the
/// emitter lays: a `br` whose operand a call or yield delivers leaves the store to the callee or
/// driver, and the call site is the write that matters there.
const ValueContainerDeliveries = struct {
    container: Air.Inst.Index,
    writes: []const Air.Inst.Index,
};

/// How one source's slot holds the value a drive reads. The insertion decision reads this and the
/// readers only; it never asks which source the slot came from. A source that cannot name one
/// write point (`alloc` with arbitrary user stores) has no value for `write` and stays out of this
/// engine.
const SlotWrite = union(enum) {
    /// The caller wrote the slot before the first drive and the body never stores it.
    before_body,
    /// The slot is written where `inst` is emitted: an only store, or the per-drive save or
    /// delivery point. A preheader is legal only when this point stands before the container.
    at: Air.Inst.Index,
    /// The slot has several static write points: a value container's deliveries. The container is
    /// part of the model because the proof for a later anchor is "the container ran", not "one of
    /// these writes dominates": a typed container delivers on every path that leaves its body, so
    /// the container's own dominance places a delivery on every path to the anchor
    /// (`valueContainerReaches`). The delivery point of a suspend site is still the one-point arm;
    /// a container has no single resume instruction to name.
    deliveries: ValueContainerDeliveries,
};

/// What a source proves about a cleanup body's entry. `none` keeps the readers in their own body
/// groups, which is the conservative answer rather than a missing one.
const CleanupProof = enum {
    none,
    /// The slot holds this drive's value in every cleanup body: the caller wrote it before the
    /// first drive and nothing in the body rewrites it (a frame parameter).
    unconditional,
    /// The slot's only write point dominates the `z_call` site each cleanup body was cloned for.
    /// Every path to that site ran the write, and the cancel arm runs only after the site
    /// suspended, so the cleanup reads the value the site paused on. A single-store slot whose
    /// store sits in a conditional arm the site may skip, or after the site, fails the proof and
    /// keeps its readers on their own loads.
    write_dominates_site,
    /// Every delivery into the slot stands outside cleanup bodies, so the slot cannot change
    /// between a cleanup body's entry and any reader in that body: the cancel arm enters the body
    /// at most once and a cleanup body has no suspension. A delivery inside a cleanup body would
    /// stand after the entry load and before the reader it serves, so that shape keeps its own
    /// loads. The writes come from `SlotWrite.deliveries`; the write list is an over-approximation,
    /// so a refusal here can only lose sharing, never read a changed slot.
    deliveries_outside_cleanup,
};

const SlotAvailability = struct {
    /// Every drive entry already holds this drive's value, so an entry load may serve readers on
    /// every drive. That is also the license for one entry load to absorb every ordinary group
    /// once a refused preheader creates it: a reader standing after a body or container anchor
    /// still finds this drive's value in the entry load.
    at_entry: bool = false,
    /// What a cleanup body may read at its entry.
    at_cleanup: CleanupProof = .none,
};

/// One source's storage and availability answers. `ptr` is laid down by the caller; the engine adds
/// only loads and redirects readers.
const SlotReadSpec = struct {
    def: Air.Inst.Index,
    ty: Type,
    ptr: Air.Inst.Index,
    write: SlotWrite,
    availability: SlotAvailability,
    /// Anchor kind for a reader no earlier anchor covers.
    unshared: LoadAnchorKind,
};

/// Where a load may ride. `entry` has no instruction: its load is appended to the prologue material
/// after the caller's slot pointer, which is before the entry dispatch, so it runs on every drive.
/// `cleanup_entry` is the first member of a cleanup body; `inst` is any instruction in the emission
/// order.
const LoadAnchor = union(enum) {
    entry,
    cleanup_entry: struct {
        body_id: u32,
        first_inst: Air.Inst.Index,
    },
    inst: Air.Inst.Index,

    /// The instruction a body-group anchor names. `groupByBody` creates only `.inst` anchors; the
    /// entry and cleanup anchors come from the promotion and cleanup steps.
    fn instOf(self: LoadAnchor) Air.Inst.Index {
        return self.instOrNull() orelse abortCompilation("a body group is anchored at a non-instruction", .{});
    }

    /// The instruction anchor, or null for the two anchors the promotion and cleanup steps create.
    /// Queries that walk every group answer null rather than abort: they have nothing to say about
    /// an anchor whose load the group itself already owns.
    fn instOrNull(self: LoadAnchor) ?Air.Inst.Index {
        return switch (self) {
            .inst => |inst| inst,
            .entry, .cleanup_entry => null,
        };
    }
};

/// One cleanup body's readers. The cancel arm enters the body at most once per task; the first
/// member is where the entry fallback rides.
const CleanupReaders = struct {
    body_id: u32,
    first_inst: Air.Inst.Index,
    readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
};

/// What one preheader query answered. `admissible` names the chosen container; the other two
/// name a proof `preheaderAdmissible` refused. The token is reported only when the group falls
/// back to an entry load.
const PreheaderVerdict = enum {
    admissible,
    root_not_before,
    anchor_crosses_suspend,

    pub fn token(self: PreheaderVerdict) []const u8 {
        return switch (self) {
            .admissible => "admissible",
            .root_not_before => "root-not-before",
            .anchor_crosses_suspend => "anchor-crosses-suspend",
        };
    }
};

/// What one group's preheader query answered. `refused` names a failed admissibility proof, which
/// is the reason an entry fallback carries; `ineligible` covers the group-level answers the event
/// does not report (no shared container, a member that does not repeat, or a write point at or
/// after the container).
const PreheaderOutcome = union(enum) {
    chosen: Air.Inst.Index,
    refused: PreheaderVerdict,
    ineligible,
};

/// One cleanup body's own load (the entry fallback or the body anchor the rule chose). A caller
/// reports these on its per-definition event with `body_id`, so a body that reuses an ordinary
/// entry load has no row here.
const CleanupLoadSummary = struct {
    body_id: u32,
    anchor: Air.Inst.Index,
    kind: LoadAnchorKind,
    readers: u32,
    loads: u32,
};

/// What one slot's load insertion came to: the first load's identity and totals, the reason an
/// entry fallback recorded, and the cleanup bodies that laid their own load.
const SlotReadSummary = struct {
    load: LoadSummary,
    reason: ?PreheaderVerdict = null,
    cleanups: []CleanupLoadSummary = &.{},
};

/// Where a grouped load is anchored, and why. The token is the `register-value-load`,
/// `resume-value-load` and `call-result-load` event's `anchor_kind`, so these names are a closed
/// vocabulary a transcript reader may switch on.
///
/// `def_reader` and `continuation` are the unshared form of the sources this walk groups: the load
/// sits at the one reader that consumes it. A register value's slot is filled where the value is
/// defined and read where each reader runs, so an unshared load names that reader; the storage of a
/// resume value or a framed call result is filled at the continuation the reader follows, so its
/// unshared load names that read. `body_first` is an anchor at the earliest reader of a body that
/// dominates the rest of its group (the group may include readers in a child or parent body); every
/// source that gets this far produces it. `cycle_container` is the preheader of a cycle container,
/// which only a source that can prove a re-entry does not rewrite the slot behind it takes: the
/// frame-slot and resume-value sources prove it with their one write point, the value-container
/// source proves it by the container's own dominance (`valueContainerReaches`), and the call-result
/// `.direct` gear keeps its loads inside the body because a re-entry writes the dispatch slot again.
///
/// `entry` is the prologue material before the entry dispatch, where one load runs on every drive and
/// may serve readers in several segments; only the parameter source produces it, because it is also
/// the fallback a refused preheader takes there. `cleanup_entry` is a cleanup body's first member,
/// where one load serves every reader the cancel arm reaches; any source whose `CleanupProof` holds
/// produces it when the body cannot be served by one anchor or a reader repeats in a loop the
/// cleanup runs (`appendCleanupGroup`). The per-definition events report it as their first anchor
/// only when every reader stands in cleanup bodies -- the defer body's ordinary path is a reader
/// too, so a corpus case reports an earlier anchor and the gate reads the cleanup load's block
/// instead.
///
/// `branch` and `delivery` are the two points a source names besides its readers. Both are ordinary
/// instructions (`mergeBranchGroups` / `mergeDeliveryGroups`), so `LoadAnchor.inst` carries them.
/// `branch` is the conditional branch that opens the arms a group's readers stand in: the one anchor
/// an arm reader and a reader behind the join share, which the body grouping cannot name (an arm
/// body is not single-entry, so its reader does not dominate the join). A value container reaches
/// this anchor through the same container-dominance proof the preheader uses. `delivery` is the
/// instruction a suspend point resumes at: where a delivered value (`zcall` result, `@yield` resume
/// value) first holds in its storage, and where a load runs on every drive that resumes at the
/// point. Either token appears only when the load it names replaces at least two loads.
const LoadAnchorKind = enum {
    def_reader,
    continuation,
    body_first,
    cycle_container,
    entry,
    cleanup_entry,
    branch,
    delivery,

    pub fn token(self: LoadAnchorKind) []const u8 {
        return switch (self) {
            .def_reader => "def_reader",
            .continuation => "continuation",
            .body_first => "body_first",
            .cycle_container => "cycle_container",
            .entry => "entry",
            .cleanup_entry => "cleanup_entry",
            .branch => "branch",
            .delivery => "delivery",
        };
    }
};

/// One load and the readers it serves. `anchor` is where the load rides -- the group's earliest
/// reader, the cycle container whose preheader carries it, the prologue material, or a cleanup
/// body's first member -- and every member is redirected to that load. `absorbed` marks a group
/// whose members moved into another group's load, either the entry load or an earlier anchor that
/// covers them: it lays nothing down and every total skips it.
///
/// `members` owns its allocation. A merge copies the readers into the target's list and clears this
/// one, so the source keeps its allocation for `ReaderGroups.deinit`; the one whole-list move (a
/// cleanup entry group) appends the struct and sets the source's `members` to `.empty`, which
/// transfers the allocation to the appended copy. `absorbed` alone neither frees nor clears
/// `members`; a new merge path has to do one of the two.
const ReaderGroup = struct {
    anchor: LoadAnchor,
    kind: LoadAnchorKind,
    members: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    absorbed: bool = false,
};

/// One definition's readers split into the groups their loads serve. The groups are built from the
/// readers' emission positions, so a later group's anchor is a later point in the emission order.
pub const ReaderGroups = struct {
    groups: std.ArrayListUnmanaged(ReaderGroup) = .empty,

    pub fn deinit(self: *ReaderGroups, gpa: std.mem.Allocator) void {
        for (self.groups.items) |*group| group.members.deinit(gpa);
        self.groups.deinit(gpa);
    }

    fn totalMembers(self: *const ReaderGroups) u32 {
        var total: u32 = 0;
        for (self.groups.items) |group| {
            if (group.absorbed) continue;
            total += @intCast(group.members.items.len);
        }
        return total;
    }

    /// The number of loads these groups lay down: one per non-absorbed group.
    fn loadCount(self: *const ReaderGroups) u32 {
        var total: u32 = 0;
        for (self.groups.items) |group| {
            if (!group.absorbed) total += 1;
        }
        return total;
    }

    /// The group whose anchor the emitter reaches first, which is what the load event names.
    /// Comparing anchors rather than taking the first group keeps the answer independent of the
    /// order the groups were created in (a preheader group is created after the body group it
    /// shares the definition with). The entry anchor sorts before every instruction: its load is
    /// laid down in the prologue material, ahead of the entry dispatch.
    fn firstGroup(self: *const ReaderGroups, pos_of: *const InstTable) ?usize {
        var best: ?usize = null;
        var best_rank: u8 = 0;
        var best_node: u32 = 0;
        for (self.groups.items, 0..) |group, index| {
            if (group.absorbed) continue;
            const order: struct { rank: u8, node: u32 } = switch (group.anchor) {
                .entry => .{ .rank = 0, .node = 0 },
                .cleanup_entry => |entry| .{ .rank = 1, .node = pos_of.get(entry.first_inst) orelse
                    abortCompilation("a grouped load anchor is not in the emission order: inst={d}", .{
                        @intFromEnum(entry.first_inst),
                    }) },
                .inst => |inst| .{ .rank = 1, .node = pos_of.get(inst) orelse
                    abortCompilation("a grouped load anchor is not in the emission order: inst={d}", .{
                        @intFromEnum(inst),
                    }) },
            };
            if (best != null) {
                if (best_rank < order.rank) continue;
                if (best_rank == order.rank and best_node <= order.node) continue;
            }
            best = index;
            best_rank = order.rank;
            best_node = order.node;
        }
        return best;
    }
};

/// What one definition's load grouping came to: the group the emitter reaches first, and the totals
/// its counter line reports. The caller prints the line, because its format literal is where the
/// event's name lives -- the log-schema gate reads that literal off the `log` call, and a helper that
/// formatted it would leave the event invisible to the gate.
const LoadSummary = struct {
    anchor: Air.Inst.Index,
    kind: LoadAnchorKind,
    reader_count: u32,
    load_count: u32,
    /// The entry load this insertion laid down, when one exists. The parameter source sweeps the
    /// body's remaining readers into it; every other source has no entry anchor and leaves it null.
    entry_load: ?Air.Inst.Index = null,
};

/// How a definition reaches the readers `serveReads` rewrites. The two arms are the two sources
/// there are, and putting them in one union is what makes an impossible pair unrepresentable: a
/// value with storage cannot take the single-value path, and a value with no storage cannot take a
/// load.
///
/// The pair used to be `?Air.Inst.Index` plus a five-member `ReadShape`, and that let two members
/// name a branch they can never reach: a call result and a resume value are handed a non-optional
/// slot by their own placement (see `serveCallResultReads` / `serveYieldReads`), so their `slot_ptr`
/// is never null and the zero-width failure below is not theirs to report. A shape that cannot occur
/// is the same defect as a placement for values that have no storage.
const ReadSource = union(enum) {
    /// Storage the prologue can point a reader at: an entry-zone alloca, a frame field, the loop
    /// switch's slot, or the task's resume payload. The value has runtime bits, so every reader
    /// loads through it and the single-value path does not apply.
    slot: Air.Inst.Index,
    /// No storage at all: the value is the type's one possible value, which every reader names
    /// directly. Only a value with no runtime bits is delivered this way, and only the paths that
    /// can hand `serveReads` no storage name an origin, because the origin is the failure's subject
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
/// value with runtime bits are absent for a different reason: their placement hands `serveReads` a
/// slot, so they never ask this question.
const ZeroWidthOrigin = enum {
    value_container,
    z_inst,
};

/// Index of the cleanup group for one body, appending the group when this is its first reader.
fn cleanupGroupFor(
    self: SlotLoads,
    cleanup: *std.ArrayListUnmanaged(CleanupReaders),
    body_id: u32,
    first_inst: Air.Inst.Index,
) std.mem.Allocator.Error!usize {
    for (cleanup.items, 0..) |body, index| {
        if (body.body_id == body_id) return index;
    }
    try cleanup.append(self.gpa, .{
        .body_id = body_id,
        .first_inst = first_inst,
    });
    return cleanup.items.len - 1;
}

/// Split one slot's readers by cleanup domain. A cleanup body's first member is where its load
/// rides; the body table and the walk agree on it, so a missing entry is a failed body read, not a
/// grouping answer.
fn partitionReaders(
    self: SlotLoads,
    readers: []Air.Inst.Index,
    ordinary: *std.ArrayListUnmanaged(Air.Inst.Index),
    cleanup: *std.ArrayListUnmanaged(CleanupReaders),
) FailureChannel.Error!void {
    for (readers) |reader| {
        switch (self.emission_order.cleanupOwner(self.emission_order.bodyOfInst(reader))) {
            .not_cleanup => try ordinary.append(self.gpa, reader),
            .body => |body_id| {
                const first_inst = self.emission_order.firstMember(body_id) orelse
                    return self.failures.refuse(FailureChannel.decodeAirFailureFmt("prologue-cleanup-entry", "body_id={d}", .{body_id}));
                const index = try self.cleanupGroupFor(cleanup, body_id, first_inst);
                try cleanup.items[index].readers.append(self.gpa, reader);
            },
        }
    }
}

/// The entry group, when the insertion laid one down. Only a load in the prologue material, ahead
/// of the entry dispatch, is safe to reuse from a cleanup body: every other load stands after some
/// drive root, and a drive that resumes at a continuation past that root reaches the cleanup body
/// without running it. This is also why a cleanup body never reuses a body or preheader load.
fn entryGroup(groups: *const ReaderGroups) ?usize {
    for (groups.groups.items, 0..) |group, index| {
        if (group.absorbed) continue;
        switch (group.anchor) {
            .entry => return index,
            .cleanup_entry, .inst => {},
        }
    }
    return null;
}

/// Insert one slot's loads. The source supplies storage, write model and availability; the step
/// order is `runGroupPipeline`, shared with `groupReaders`, and this wrapper adds the parameter
/// source's entry fallback, the reported reason, and the installation:
///
///   1. split the readers by cleanup domain;
///   2. group the ordinary readers by the anchor that dominates them without a suspension;
///   3. promote a group whose anchor repeats inside one drive to its container's preheader, or,
///      when that proof fails and the source is available at entry, lay one entry load and move
///      every ordinary group into it;
///   4. merge every group whose final anchor covers it into that anchor's group, which is how a
///      preheader the promotion chose serves a group behind it;
///   5. merge the groups a conditional branch or a delivery point covers into one load at that
///      point, when the point replaces at least two loads (`mergeBranchGroups`,
///      `mergeDeliveryGroups`);
///   6. let each cleanup body reuse the entry load when one exists; otherwise place one load at
///      the single body anchor that covers it, or at the cleanup entry when the body needs more
///      than one anchor or a reader repeats;
///   7. install one load per group and redirect every member.
///
/// The one policy difference from `groupReaders` is `entry_fallback`: only the parameter source
/// proved `at_entry`, so only it may absorb every ordinary group into one entry load when a
/// preheader is refused. The other sources pass false and keep the group's own load.
///
/// Step 3 keys on the group's anchor, not on its members: a group anchored by a reader outside the
/// loop already runs at most once per drive and covers its repeating members, which is exactly the
/// shape a pre-loop reader shares with a cycle reader. Only a group that starts inside the cycle
/// has a frequency to trade. Step 4 belongs to the same question the other way around: a preheader
/// the promotion chose can stand before a group whose own anchor did not cover it, and then one
/// load serves both.
///
/// Once a refusal creates the entry load, that load serves every ordinary group: it runs before the
/// entry dispatch on every drive, and `SlotAvailability.at_entry` is the source's proof that the
/// slot already holds this drive's value wherever a reader stands. A body or container load beside
/// it would read the same value a second time, so every remaining group's members move into the
/// entry group and their own loads are never laid. The refusal that created the entry load stays
/// the reported `reason`; it answers why no preheader could carry the group that forced the
/// fallback, not why the other groups moved.
///
/// Step 6 reuses only the entry load. A body or preheader load stands after some drive root, and a
/// drive that resumes at a continuation past that root reaches the cleanup body without running it;
/// the entry load is the one insertion laid down before the entry dispatch and therefore runs on
/// every drive. A cleanup body that does not reuse it decides between the entry and one body anchor
/// (`appendCleanupGroup`): the anchor wins when it covers every reader and none repeats, because the
/// cancel arm enters the body once and the load then runs no more often than the entry load while
/// starting later; the entry wins when the body needs two or more anchors, or when a loop would
/// reload the body anchor per iteration.
const GroupPipelineResult = struct {
    groups: ReaderGroups,
    entry_reason: ?PreheaderVerdict,
    cleanups: []CleanupLoadSummary,
};

/// The steps every grouped source runs, in the order the proofs require. `entry_fallback` is the
/// one policy difference: a repeating group whose preheader proof failed moves its readers into one
/// entry load only when the source proved the slot holds this drive's value at entry. Without that
/// proof the group keeps its own load.
///
/// The caller owns both returned allocations: `groups` through `ReaderGroups.deinit`, `cleanups`
/// through `gpa.free`. The pipeline partitions the caller's reader list into its own ordinary and
/// cleanup lists; `groupByBody` sorts the ordinary list in place, never the caller's slice.
fn runGroupPipeline(
    self: SlotLoads,
    write: SlotWrite,
    cleanup: CleanupProof,
    unshared: LoadAnchorKind,
    readers: []Air.Inst.Index,
    entry_root: u32,
    entry_fallback: bool,
) FailureChannel.Error!GroupPipelineResult {
    var ordinary: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer ordinary.deinit(self.gpa);
    var cleanup_bodies: std.ArrayListUnmanaged(CleanupReaders) = .empty;
    defer {
        for (cleanup_bodies.items) |*body| body.readers.deinit(self.gpa);
        cleanup_bodies.deinit(self.gpa);
    }
    try self.partitionReaders(readers, &ordinary, &cleanup_bodies);

    var cleanup_summaries: std.ArrayListUnmanaged(CleanupLoadSummary) = .empty;
    errdefer cleanup_summaries.deinit(self.gpa);

    var groups = try self.groupByBody(ordinary.items, unshared, null);
    errdefer groups.deinit(self.gpa);

    var entry_members: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer entry_members.deinit(self.gpa);
    var entry_reason: ?PreheaderVerdict = null;
    for (groups.groups.items) |*group| {
        const anchor = group.anchor.instOrNull() orelse continue;
        // The anchor is one of the members, so an anchor that does not repeat is already an
        // `ineligible` answer; the precheck keeps the common case off the per-member walk.
        if (!self.readerRepeatsWithinDrive(anchor)) continue;
        switch (try self.preheaderFor(group, write, entry_root)) {
            .chosen => |container| {
                group.anchor = .{ .inst = container };
                group.kind = .cycle_container;
            },
            .refused => |reason| {
                if (!entry_fallback) continue;
                if (entry_members.items.len == 0) entry_reason = reason;
                try entry_members.appendSlice(self.gpa, group.members.items);
                group.absorbed = true;
            },
            .ineligible => {},
        }
    }
    // The preheader step may have moved a group's anchor behind another group, which is a shape
    // `groupByBody` could not see: it compares anchors that are readers. Merging before the entry
    // fallback keeps the walk over instruction anchors only; an entry load absorbs every ordinary
    // group in one step, so running the merge after it would find nothing left to do.
    try self.mergeForwardGroups(&groups);
    // The two synthetic anchors join after the forward merge. A branch or a delivery point can be
    // earlier than a group's anchor without being a group's anchor, which is the one thing
    // `mergeForwardGroups` cannot see; the branch is asked first because it stands later and a load
    // kept there has the shorter live range.
    try self.mergeBranchGroups(&groups, write);
    try self.mergeDeliveryGroups(&groups, write);
    if (entry_members.items.len != 0) {
        // One entry load serves every ordinary group, including the ones whose preheader proof
        // succeeded: the load is one instruction in the prologue material, before the entry
        // dispatch, and the source proved the slot already holds this drive's value. A group that
        // keeps its own load beside it pays a second read of the same value. Each absorbed group
        // keeps its own member allocation for `ReaderGroups.deinit`; the entry group owns the new
        // list built here.
        for (groups.groups.items) |*group| {
            if (group.absorbed) continue;
            try entry_members.appendSlice(self.gpa, group.members.items);
            group.absorbed = true;
        }
        try groups.groups.append(self.gpa, .{
            .anchor = .entry,
            .kind = .entry,
            .members = entry_members,
        });
        entry_members = .empty;
    }
    for (cleanup_bodies.items) |*body| {
        if (entryGroup(&groups)) |index| {
            try groups.groups.items[index].members.appendSlice(self.gpa, body.readers.items);
            continue;
        }
        const reader_count: u32 = @intCast(body.readers.items.len);
        const placement = try self.appendCleanupGroup(write, cleanup, body, &groups, unshared);
        if (placement) |load| try cleanup_summaries.append(self.gpa, .{
            .body_id = body.body_id,
            .anchor = load.anchor,
            .kind = load.kind,
            .readers = reader_count,
            .loads = 1,
        });
    }
    return .{
        .groups = groups,
        .entry_reason = entry_reason,
        .cleanups = try cleanup_summaries.toOwnedSlice(self.gpa),
    };
}

pub fn insertSlotLoads(
    self: SlotLoads,
    spec: SlotReadSpec,
    readers: []Air.Inst.Index,
    entry_root: u32,
) FailureChannel.Error!SlotReadSummary {
    var result = try self.runGroupPipeline(
        spec.write,
        spec.availability.at_cleanup,
        spec.unshared,
        readers,
        entry_root,
        spec.availability.at_entry,
    );
    defer result.groups.deinit(self.gpa);
    errdefer self.gpa.free(result.cleanups);
    const load = try self.installGroupedLoads(spec.def, spec.ty, spec.ptr, &result.groups, null);
    // A cycle-container first load is admissible by construction; an entry first load carries the
    // refusal that moved it there. A body-first load has no single refusal to report.
    const reason: ?PreheaderVerdict = switch (load.kind) {
        .entry => result.entry_reason orelse abortCompilation("an entry load without a refusal reason", .{}),
        .cycle_container => .admissible,
        else => null,
    };
    return .{ .load = load, .reason = reason, .cleanups = result.cleanups };
}

/// Where one cleanup body's load rides when it lays one down: the entry fallback or the single
/// covering body anchor. A proof that refuses the entry leaves the body's groups unreported.
const CleanupPlacement = struct {
    anchor: Air.Inst.Index,
    kind: LoadAnchorKind,
};

/// Append the group one cleanup body's readers need, and report where its load rides when the body
/// lays one down (the entry fallback or the single covering anchor).
///
/// The entry load is the fallback, not the default. `cleanupEntryAdmissible` proves the slot holds
/// this drive's value at the body's first member, so a load may ride there. When one body-local
/// anchor covers every reader and no reader repeats, that anchor is the better placement: the
/// cancel arm enters the body once, and without a cycle the anchor runs at most once, the same
/// count as the entry load, while it skips the paths that never reach a reader and keeps the value
/// live only from the anchor to its readers. The entry load stays when no one anchor covers the
/// body -- two arms, or an arm plus a reader behind the join, would put two loads on one path --
/// and when a reader sits in a loop the cleanup runs, where the entry's one load beats one per
/// iteration. Without the proof the readers keep the body-local grouping the shared emission order
/// still proves, which is one load per covering anchor inside the cleanup and never a missing
/// insertion.
fn appendCleanupGroup(
    self: SlotLoads,
    write: SlotWrite,
    proof: CleanupProof,
    body: *CleanupReaders,
    groups: *ReaderGroups,
    unshared: LoadAnchorKind,
) FailureChannel.Error!?CleanupPlacement {
    // The grouping answers both placements: one group is the body-local answer, and two or more
    // are the reason the entry load exists.
    var body_groups = try self.groupByBody(body.readers.items, unshared, null);
    defer body_groups.deinit(self.gpa);
    if (self.cleanupEntryAdmissible(write, proof, body)) {
        if (body_groups.groups.items.len == 1 and !self.cleanupBodyRepeats(body)) {
            const group = &body_groups.groups.items[0];
            const placement: CleanupPlacement = .{ .anchor = group.anchor.instOf(), .kind = group.kind };
            try groups.groups.append(self.gpa, group.*);
            group.members = .empty;
            return placement;
        }
        const members = body.readers;
        body.readers = .empty;
        try groups.groups.append(self.gpa, .{
            .anchor = .{ .cleanup_entry = .{ .body_id = body.body_id, .first_inst = body.first_inst } },
            .kind = .cleanup_entry,
            .members = members,
        });
        return .{ .anchor = body.first_inst, .kind = .cleanup_entry };
    }
    // The proof refused the entry; every covering anchor inside the body still lays its own load,
    // and a body needing several of them has no single placement a caller could report. The IR
    // gates pin those loads by their cancel-target blocks.
    for (body_groups.groups.items) |*group| {
        try groups.groups.append(self.gpa, group.*);
        group.members = .empty;
    }
    return null;
}

/// Whether one cleanup body's readers can run more than once per cancel. The cancel arm enters the
/// body at most once per task, but a loop the cleanup itself runs can execute a reader again, and
/// that is the shape the entry load is for: it runs once instead of once per iteration.
fn cleanupBodyRepeats(self: SlotLoads, body: *const CleanupReaders) bool {
    for (body.readers.items) |reader| {
        if (self.readerRepeatsWithinDrive(reader)) return true;
    }
    return false;
}

/// Whether the slot holds this drive's value at `body`'s entry.
///
/// `unconditional` is the caller-written parameter: the storage predates the first drive and no
/// body store can rewrite it. `write_dominates_site` is every source with one write point: the
/// write has to dominate the `z_call` site the body was cloned for, which is the instruction whose
/// continuation the cancel arm replaces. The proof is asked of the ordinary body tree, so a write
/// inside a cleanup body answers `false` (it stands in another cleanup domain), and the position
/// guard refuses a write laid down at or after the site before dominance is even asked, because
/// `anchorDominatesReader` asserts the order rather than answering it.
fn cleanupEntryAdmissible(
    self: SlotLoads,
    write: SlotWrite,
    proof: CleanupProof,
    body: *const CleanupReaders,
) bool {
    switch (proof) {
        .none => return false,
        .unconditional => return true,
        .write_dominates_site => {
            const inst = switch (write) {
                // A parameter's slot is filled before the first drive; no instruction in the body
                // names that write, and none rewrites the slot.
                .before_body => return true,
                .at => |inst| inst,
                // This proof is the single-write one; a multi-write source must use
                // `deliveries_outside_cleanup`.
                .deliveries => return false,
            };
            const site = self.emission_order.cleanupSite(body.body_id);
            const pos_of = &self.emission_order.pos_of;
            const inst_node = pos_of.get(inst) orelse
                abortCompilation("a slot write is not in the emission order: inst={d}", .{@intFromEnum(inst)});
            const site_node = pos_of.get(site) orelse
                abortCompilation("a cleanup site is not in the emission order: inst={d}", .{@intFromEnum(site)});
            if (inst_node >= site_node) return false;
            return self.emission_order.anchorDominatesReader(inst, site);
        },
        .deliveries_outside_cleanup => {
            const writes = switch (write) {
                .deliveries => |deliveries| deliveries.writes,
                .before_body, .at => return false,
            };
            for (writes) |inst| {
                switch (self.emission_order.cleanupOwner(self.emission_order.bodyOfInst(inst))) {
                    .not_cleanup => {},
                    // The cancel arm runs cleanup bodies in an order the emission order does not
                    // model, so any delivery in any cleanup body refuses the entry load. The
                    // reader's own body is the common case; a sibling cleanup body could have run
                    // first and changed the slot, which the entry load would then read instead of
                    // the value the per-reader loads see.
                    .body => return false,
                }
            }
            return true;
        },
    }
}

/// Whether one drive (or one cancel arm) can execute this reader more than once. The graph answers
/// the loop question on emission edges: a `@yield` cuts the back edge, a `zcall` does not, and a
/// loop inside a cleanup body is a cycle like any other -- the cancel arm enters the body once,
/// but the loop can run the reader again. The reader came from `UsersIndex`, so its node exists; a
/// miss is an internal invariant break.
fn readerRepeatsWithinDrive(self: SlotLoads, user: Air.Inst.Index) bool {
    const node = self.emission_order.pos_of.get(user) orelse
        abortCompilation("a reader is not in the emission order: inst={d}", .{
            @intFromEnum(user),
        });
    return self.graph.hasCycleWithinDrive(node);
}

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
/// container they share, which is the only step that changes how often the load runs. The moved
/// anchor can cover another group the reader anchors could not -- two sequential loops are the
/// shape -- so the last step merges what the final anchors cover (`mergeForwardGroups`). Two more
/// merges follow it: a conditional branch that covers the groups its arms split apart
/// (`mergeBranchGroups`) and the instruction a delivery resumes at (`mergeDeliveryGroups`). Both
/// name a point the reader anchors cannot: neither is a reader, and neither is a container or an
/// entry the promotion creates.
///
/// `write` names the point whose storage write has to precede a preheader -- a spilled value's
/// store, a resume value's save, or the `@yield`/`zcall` whose storage the driver or the callee
/// fills behind it. A parameter has no body write (`before_body`), so the guard does not apply to
/// it. A value container has one write per delivery (`deliveries`); its proof asks the container
/// instead (`valueContainerReaches`), and the same answer serves the branch merge.
///
/// Every frame-slot source and the value-container source take this wrapper, and it owns the
/// cleanup split: readers in a cleanup body cannot share a load with readers outside it (the cancel
/// arm is a drive of its own), so each
/// body is answered separately (`appendCleanupGroup`) while the ordinary readers take the grouping
/// and the preheader. The parameter source runs the same pipeline with `entry_fallback` true
/// (`insertSlotLoads`), so the step order has one definition.
pub fn groupReaders(
    self: SlotLoads,
    write: SlotWrite,
    cleanup: CleanupProof,
    readers: []Air.Inst.Index,
    unshared: LoadAnchorKind,
    entry_root: u32,
) FailureChannel.Error!ReaderGroups {
    const result = try self.runGroupPipeline(write, cleanup, unshared, readers, entry_root, false);
    self.gpa.free(result.cleanups);
    return result.groups;
}

/// The body-grouping half of `groupReaders`: one group per anchor that covers its readers without
/// a suspension between the anchor and the reader, plus a new group for a reader no earlier anchor
/// covers. A group of several members reports `body_first`; the caller decides whether a later step
/// moves it.
///
/// Readers are sorted in place by emission position; callers pass a mutable temporary they own. A
/// reader joins an earlier group when the group's anchor dominates it (`anchorDominatesReader`) and
/// the graph reports no suspension between the two: a body's members run in order, a `block` body's
/// anchor carries past every `break` that follows it into the parent, and an anchor in an ancestor
/// body already stands before every child container on the reader's path. The latest covering group
/// is chosen, so the load stays as close to the reader as the proof allows; an earlier group keeps
/// the members it already has, so choosing a later one never drops a load that some reader still
/// needs.
///
/// `delivered_by` names the suspend point whose value these readers read back, for a load that
/// lives at the anchor rather than at the definition: the delivery's own suspension does not
/// separate the anchor from a later reader, because the anchor runs after that continuation (a
/// loop that re-executes the delivery re-executes the anchor too). Null for readers that are not
/// deliveries, such as a parameter's.
pub fn groupByBody(
    self: SlotLoads,
    readers: []Air.Inst.Index,
    unshared: LoadAnchorKind,
    delivered_by: ?Air.Inst.Index,
) FailureChannel.Error!ReaderGroups {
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
    var groups: ReaderGroups = .{};
    errdefer groups.deinit(self.gpa);
    for (readers) |reader| {
        // The groups are in anchor order, so the last covering group is the one whose load sits
        // closest to this reader. Earlier groups stay as they are: a reader joining a later one
        // does not remove the load their own members read.
        var holder: ?usize = null;
        for (groups.groups.items, 0..) |group, index| {
            const anchor = group.anchor.instOf();
            if (!self.emission_order.anchorDominatesReader(anchor, reader)) continue;
            const reaches = if (delivered_by) |delivery|
                self.graph.anchorReachesInSegmentDelivered(pos_of, anchor, reader, delivery)
            else
                self.graph.anchorReachesInSegment(pos_of, anchor, reader);
            if (reaches) holder = index;
        }
        if (holder) |index| {
            try groups.groups.items[index].members.append(self.gpa, reader);
            continue;
        }
        try groups.groups.append(self.gpa, .{ .anchor = .{ .inst = reader }, .kind = unshared });
        try groups.groups.items[groups.groups.items.len - 1].members.append(self.gpa, reader);
    }
    for (groups.groups.items) |*group| {
        if (group.members.items.len > 1) group.kind = .body_first;
    }
    return groups;
}

/// Merge every group whose final anchor covers it into that anchor's group.
///
/// `groupByBody` compares the anchors it starts with, which are readers, and `preheaderFor` then
/// moves a repeating group's anchor to its container. Two sequential loops that each read the value
/// once are two groups until that move -- the first loop's body reader does not dominate the second
/// loop's -- and one container preheader serving both loops afterwards. Nothing in the first step can
/// see that: the covering anchor is not a reader, it is the container the second step chose. The
/// groups are created in reader order, and a preheader can move a later group's anchor in front of
/// an earlier group's, so the target is chosen from every other group rather than from the ones the
/// scan has already passed.
///
/// A merge is legal only into a group whose anchor stands earlier in the emission order. Moving a
/// load forward would let a container that repeats serve a group that does not, which trades one
/// load per drive for one per iteration, and the rule the preheader exists for is the other
/// direction. Requiring the target's anchor to be strictly earlier also makes the relation acyclic
/// by construction: every merge moves a group's members to an anchor before the one that would have
/// served them, so two groups can never absorb each other.
///
/// The target is the nearest such anchor (largest node among the covering groups), so the load stays
/// as close to its readers as the proofs allow, and the pass repeats until no group moves: a group
/// that collects the members of the groups behind it can still be covered by an earlier anchor, and
/// merging the chain one link at a time would leave a load the chain's first anchor could carry.
///
/// Only a group anchored at an instruction takes part. An entry load is laid down before the entry
/// dispatch and its group absorbs every ordinary group on its own (`insertSlotLoads`), and a
/// cleanup body's group reuses that load or keeps its own -- a body or preheader load can stand after
/// a drive root that a drive resuming at the cleanup's site did not run. The target is searched among
/// every other group, not only the ones created before this one: the creation order follows the
/// readers, and the preheader step may move a later group's anchor behind an earlier group's.
fn mergeForwardGroups(self: SlotLoads, groups: *ReaderGroups) std.mem.Allocator.Error!void {
    const pos_of = &self.emission_order.pos_of;
    var merged = true;
    while (merged) {
        merged = false;
        for (groups.groups.items, 0..) |*group, index| {
            if (group.absorbed) continue;
            const anchor = group.anchor.instOrNull() orelse continue;
            const anchor_node = pos_of.get(anchor) orelse
                abortCompilation("a grouped load anchor is not in the emission order: inst={d}", .{@intFromEnum(anchor)});
            var target: ?usize = null;
            var target_node: u32 = 0;
            for (groups.groups.items, 0..) |*earlier, earlier_index| {
                if (earlier_index == index) continue;
                if (earlier.absorbed) continue;
                const earlier_anchor = earlier.anchor.instOrNull() orelse continue;
                const earlier_node = pos_of.get(earlier_anchor) orelse
                    abortCompilation("a grouped load anchor is not in the emission order: inst={d}", .{@intFromEnum(earlier_anchor)});
                if (earlier_node >= anchor_node) continue;
                if (target != null and earlier_node < target_node) continue;
                if (!self.anchorCoversGroup(earlier_anchor, group)) continue;
                target = earlier_index;
                target_node = earlier_node;
            }
            const found = target orelse continue;
            try groups.groups.items[found].members.appendSlice(self.gpa, group.members.items);
            group.members.clearRetainingCapacity();
            group.absorbed = true;
            merged = true;
        }
    }
}

/// Whether one anchor covers every reader of a group: the pair of proofs `groupByBody` asks a reader
/// before it joins a group, asked on behalf of a group whose load is going away.
///
/// The position test comes first because `anchorDominatesReader` asserts that order rather than
/// answering it: an anchor later in the emission order cannot dominate, and a group that stands
/// before its candidate keeps its load instead of failing the run.
fn anchorCoversGroup(self: SlotLoads, anchor: Air.Inst.Index, group: *const ReaderGroup) bool {
    const pos_of = &self.emission_order.pos_of;
    const anchor_node = pos_of.get(anchor) orelse
        abortCompilation("a grouped load anchor is not in the emission order: inst={d}", .{@intFromEnum(anchor)});
    for (group.members.items) |member| {
        const member_node = pos_of.get(member) orelse
            abortCompilation("a read the users index reported has no node: inst={d}", .{@intFromEnum(member)});
        if (anchor_node >= member_node) return false;
        if (!self.emission_order.anchorDominatesReader(anchor, member)) return false;
        if (!self.graph.anchorReachesInSegment(pos_of, anchor, member)) return false;
    }
    return true;
}

/// Whether the write that fills the slot runs before `anchor` on every path. `before_body` is the
/// parameter's caller-written slot, which no instruction names and no body store rewrites; every
/// other write is an instruction, and the position test comes first because `anchorDominatesReader`
/// asserts that order rather than answering it.
///
/// The question is asked of a *candidate* anchor rather than of a reader: a load in front of an
/// anchor reads the slot there, so a write that does not dominate the anchor can leave the load
/// reading storage the definition behind it has not filled. A reader the anchor dominates is not
/// enough for that reason -- the anchor may stand in an arm the write only reaches on one path.
fn writeReaches(self: SlotLoads, write: SlotWrite, anchor: Air.Inst.Index) bool {
    const inst = switch (write) {
        .before_body => return true,
        .at => |inst| inst,
        // A multi-write source has no one write point to dominate the anchor; its proof is the
        // container's own dominance (`valueContainerReaches`).
        .deliveries => |deliveries| return self.valueContainerReaches(deliveries, anchor),
    };
    const pos_of = &self.emission_order.pos_of;
    const inst_node = pos_of.get(inst) orelse
        abortCompilation("a slot write is not in the emission order: inst={d}", .{@intFromEnum(inst)});
    const anchor_node = pos_of.get(anchor) orelse
        abortCompilation("a grouped load anchor is not in the emission order: inst={d}", .{@intFromEnum(anchor)});
    if (inst_node >= anchor_node) return false;
    return self.emission_order.anchorDominatesReader(inst, anchor);
}

/// Whether a load at `anchor` reads the value a value container delivered.
///
/// No single write dominates an anchor behind several deliveries, so the proof asks the container
/// instead. A value container delivers on every path that leaves its body -- Sema refuses a
/// fall-through result (`incompatible types: 'T' and 'void'`) -- which makes "the container ran"
/// and "some delivery wrote the slot" the same fact. Three checks follow:
///
///   * the container stands before the anchor and every delivery stands before the anchor too, so
///     nothing rewrites the slot between the load and its readers;
///   * the container dominates the anchor, so every path to the anchor passed through the body and
///     left it through a delivery;
///   * the anchor stands outside the container's own body, where the container has run but no
///     delivery can have.
///
/// The write list is an over-approximation (a `br` whose operand a call or yield delivers leaves the
/// store to the callee or driver), so the position test can only refuse a safe shape, never accept a
/// stale read.
fn valueContainerReaches(self: SlotLoads, deliveries: ValueContainerDeliveries, anchor: Air.Inst.Index) bool {
    const pos_of = &self.emission_order.pos_of;
    const container_node = pos_of.get(deliveries.container) orelse
        abortCompilation("a value container is not in the emission order: inst={d}", .{
            @intFromEnum(deliveries.container),
        });
    const anchor_node = pos_of.get(anchor) orelse
        abortCompilation("a grouped load anchor is not in the emission order: inst={d}", .{@intFromEnum(anchor)});
    if (container_node >= anchor_node) return false;
    for (deliveries.writes) |write| {
        const node = pos_of.get(write) orelse
            abortCompilation("a slot write is not in the emission order: inst={d}", .{@intFromEnum(write)});
        if (node >= anchor_node) return false;
    }
    if (!self.emission_order.anchorDominatesReader(deliveries.container, anchor)) return false;
    var body = self.emission_order.bodyOfInst(anchor);
    while (true) {
        if (self.emission_order.ownerOf(body)) |owner| {
            if (owner == deliveries.container) return false;
        }
        body = self.emission_order.parentBody(body) orelse return true;
    }
}

/// Whether one path can read the slot through two of the groups a synthetic anchor would absorb,
/// which is the only thing that makes such a load cheaper than the loads it replaces.
///
/// A pair counts only when the two members come from different groups: two members of one group
/// already share one load, so a path that reads both pays one either way. That is what separates the
/// shape this rule answers (a reader inside an arm and a reader behind the join, so the path through
/// the arm reads both) from two arms that each read once: no path from one group reaches the other
/// there -- the arms are mutually exclusive -- so merging them would replace one load per path with
/// one load per path and only lengthen the live range, which is not a trade this pass makes.
///
/// Reachability is asked with the in-segment query, which is the stronger question: a path that
/// crosses a suspension between the two readers cannot share one load anyway. The emission order
/// decides which direction is asked, and a reader that reaches a later one is the witness a forward
/// load needs; a back edge that reaches an earlier member is the loop shape the preheader already
/// covers.
fn groupsReadTwice(self: SlotLoads, groups: *const ReaderGroups, moves: []const usize) bool {
    const pos_of = &self.emission_order.pos_of;
    for (moves, 0..) |first_index, first_position| {
        const first = &groups.groups.items[first_index];
        for (moves[first_position + 1 ..]) |second_index| {
            const second = &groups.groups.items[second_index];
            for (first.members.items) |before| {
                const before_node = pos_of.get(before) orelse
                    abortCompilation("a read the users index reported has no node: inst={d}", .{@intFromEnum(before)});
                for (second.members.items) |after| {
                    const after_node = pos_of.get(after) orelse
                        abortCompilation("a read the users index reported has no node: inst={d}", .{@intFromEnum(after)});
                    if (before_node >= after_node) continue;
                    if (self.graph.anchorReachesInSegment(pos_of, before, after)) return true;
                }
            }
        }
    }
    return false;
}

/// Merge groups into the conditional branch that opens the arms their readers stand in.
///
/// The shape: one reader inside an arm, another behind the join (or anywhere else the arms' fall
/// through reaches). `groupByBody` cannot name a shared anchor for them -- an arm body is not
/// single-entry, so the arm reader does not dominate the join reader, and each reader opens a group
/// of its own -- and `mergeForwardGroups` only merges into anchors that already exist, which are
/// readers, preheaders and cleanup entries. The `cond_br` instruction is the anchor both readers
/// share, and the pair of proofs the body grouping asks of a reader already answers for it:
/// `anchorDominatesReader` places it before the arm it opens and before the join, and
/// `anchorReachesInSegment` refuses a suspension on any path from it to a member -- which is also
/// the drive-root proof, because a drive that resumes at a continuation between the branch and a
/// member resumes at a suspension standing on such a path.
///
/// No dominator tree is needed for that, and none is built: the candidate is *named* by the body
/// tree (the owner of the arm a group's anchor stands in), not searched for among all instructions,
/// and the existing body-level query answers the one pair. What a search would buy is the answer for
/// a synthesized point no table names, and no such point has a caller.
///
/// The walk follows the whole owner chain rather than stopping at the first body that is not an
/// arm. A braced `if` body is a `block` container inside the arm in AIR, and a loop body sits under
/// its `loop`; neither kind is a conditional body, yet both stand inside one. Stopping there would
/// hide the branch from exactly the shapes whose arm contains a block or a loop -- for example two
/// loops whose first one is behind a conditional, where the branch is the only anchor the two
/// loop preheaders share. It stops at a cleanup body instead: the cancel arm is a domain of its own,
/// so no branch outside it can cover a reader inside it.
///
/// The branch earns the anchor only when both conditions hold:
///   * it replaces at least two loads (the groups merged into it), or the static count is unchanged
///     and all that grew is a live range;
///   * some path reads the slot through two of those groups (`groupsReadTwice`), which is the win
///     itself: the load at the branch replaces both reads. With two arms that each read once and no
///     path reaching a member of both groups, a path paid one load before and pays one after, so the
///     merge would buy static count only and pay live range. The condition also bounds the cost: a
///     path that leaves an arm before reading still runs one load it may not have run before, the
///     same bounded trade a preheader makes on a loop whose body never enters.
///
/// The order relative to `mergeForwardGroups` is fixed by what each can see: the forward merge works
/// on anchors that exist, so it runs first and leaves one group per final anchor; the branch then
/// absorbs the ones it covers, and the delivery point (`mergeDeliveryGroups`) is asked last so the
/// load stays as close to its readers as the proofs allow.
fn mergeBranchGroups(self: SlotLoads, groups: *ReaderGroups, write: SlotWrite) FailureChannel.Error!void {
    var merged = true;
    while (merged) {
        merged = false;
        for (groups.groups.items, 0..) |_, index| {
            if (groups.groups.items[index].absorbed) continue;
            const seed = groups.groups.items[index].anchor.instOrNull() orelse continue;
            var body = self.emission_order.bodyOfInst(seed);
            while (true) {
                switch (self.emission_order.bodyKind(body)) {
                    .then_body, .else_body => {
                        const branch = self.emission_order.ownerOf(body) orelse
                            abortCompilation("a conditional body has no owner: body={d}", .{body});
                        if (try self.branchMergeAt(groups, index, branch, write)) {
                            merged = true;
                            break;
                        }
                    },
                    // A cleanup body is entered by the cancel arm, which is not a drive: no branch
                    // outside it can cover a reader inside it, so the walk stops at its boundary.
                    .cleanup_body => break,
                    else => {},
                }
                body = self.emission_order.parentBody(body) orelse break;
            }
            if (merged) break;
        }
    }
}

/// One candidate of `mergeBranchGroups`: absorb the groups `branch` covers into a load at the
/// branch, and report whether that happened.
fn branchMergeAt(
    self: SlotLoads,
    groups: *ReaderGroups,
    seed: usize,
    branch: Air.Inst.Index,
    write: SlotWrite,
) FailureChannel.Error!bool {
    const pos_of = &self.emission_order.pos_of;
    const branch_node = pos_of.get(branch) orelse
        abortCompilation("a conditional branch is not in the emission order: inst={d}", .{@intFromEnum(branch)});
    if (!writeReaches(self, write, branch)) return false;
    // The seed is the group whose anchor stands in the arm; it has to move earlier like every other
    // group, so its own anchor has to be behind the branch.
    const seed_anchor = groups.groups.items[seed].anchor.instOf();
    const seed_node = pos_of.get(seed_anchor) orelse
        abortCompilation("a grouped load anchor is not in the emission order: inst={d}", .{@intFromEnum(seed_anchor)});
    if (seed_node <= branch_node) return false;

    var moves: std.ArrayListUnmanaged(usize) = .empty;
    defer moves.deinit(self.gpa);
    for (groups.groups.items, 0..) |*group, index| {
        if (group.absorbed) continue;
        // An entry or cleanup group is never absorbed: its load runs once per drive (or once per
        // task) and a branch load would run on every path through the branch instead.
        const anchor = group.anchor.instOrNull() orelse continue;
        const anchor_node = pos_of.get(anchor) orelse
            abortCompilation("a grouped load anchor is not in the emission order: inst={d}", .{@intFromEnum(anchor)});
        if (anchor_node <= branch_node) continue;
        if (!self.anchorCoversGroup(branch, group)) continue;
        try moves.append(self.gpa, index);
    }
    if (moves.items.len < 2) return false;
    if (!self.groupsReadTwice(groups, moves.items)) return false;
    try groups.groups.append(self.gpa, .{ .anchor = .{ .inst = branch }, .kind = .branch });
    const target = &groups.groups.items[groups.groups.items.len - 1];
    for (moves.items) |index| {
        const group = &groups.groups.items[index];
        try target.members.appendSlice(self.gpa, group.members.items);
        group.members.clearRetainingCapacity();
        group.absorbed = true;
    }
    return true;
}

/// The instruction a suspend point resumes at, or null when the point is not a suspend point or
/// control leaves the function behind it.
fn deliveryPoint(self: SlotLoads, site: Air.Inst.Index) ?Air.Inst.Index {
    const node = self.emission_order.pos_of.get(site) orelse
        abortCompilation("a suspend point is not in the emission order: inst={d}", .{@intFromEnum(site)});
    const continuation = self.graph.resumeOf(node);
    if (continuation == EmissionOrder.no_node) return null;
    return self.emission_order.instAt(continuation);
}

/// Merge every group a delivered value's readers sit in into one load at the delivery point.
///
/// A suspend point hands its value over at its resume: a `zcall` result is written through the result
/// pointer before the callee's drive ends, and a resume value is in the payload the driver wrote
/// before it dispatched, so the instruction the point resumes at is a place where the storage holds
/// this drive's value and a load registered there runs on every drive that resumes at the point. The
/// value proof is the same one `anchorCoversGroup` asks anywhere: `anchorDominatesReader` over the
/// members, and `anchorReachesInSegment`, which refuses a second suspension between the point and a
/// member.
///
/// Two things are specific to a delivery. The point has to be behind the site: a suspend point at
/// the tail of a body falls through to its head or to a join, and both are reachable without the
/// site (`fallOffBody`), so a load there would read a slot this drive's delivery never filled. The
/// point also has to be reachable only through the site, which is the same pair asked once more with
/// the site as the anchor -- a `block` whose own `break` stands before the site is exactly the shape
/// that fails it, and a load at the join would then run on a path the call never ran.
///
/// Like the branch, the point is taken only when it replaces at least two loads *and* some path
/// reads the slot through two of them (`groupsReadTwice`). Two arms that each read once are the
/// shape that fails the second condition: the delivery point would run once per path before the
/// branch, which is what the two arm loads cost together, so the merge would buy static count only
/// and pay live range. One group keeps its own anchor for the same reason: a reader anchor is behind
/// the point (a shorter live range for the same count) and a preheader is entered at most once per
/// loop (the same count, and a load the point would move in front of the loop the preheader was
/// placed for).
fn mergeDeliveryGroups(self: SlotLoads, groups: *ReaderGroups, write: SlotWrite) FailureChannel.Error!void {
    const site = switch (write) {
        .before_body => return,
        .at => |inst| inst,
        // The delivery point is named by a suspend site; a multi-write container has none.
        .deliveries => return,
    };
    if (!TagSets.isSuspendPoint(AirView.tagOf(self.sema, site))) return;
    const point = self.deliveryPoint(site) orelse return;
    const pos_of = &self.emission_order.pos_of;
    const point_node = pos_of.get(point) orelse
        abortCompilation("a delivery point is not in the emission order: inst={d}", .{@intFromEnum(point)});
    const site_node = pos_of.get(site) orelse
        abortCompilation("a suspend point is not in the emission order: inst={d}", .{@intFromEnum(site)});
    if (point_node <= site_node) return;
    if (!self.emission_order.anchorDominatesReader(site, point)) return;

    var moves: std.ArrayListUnmanaged(usize) = .empty;
    defer moves.deinit(self.gpa);
    for (groups.groups.items, 0..) |*group, index| {
        if (group.absorbed) continue;
        const anchor = group.anchor.instOrNull() orelse continue;
        const anchor_node = pos_of.get(anchor) orelse
            abortCompilation("a grouped load anchor is not in the emission order: inst={d}", .{@intFromEnum(anchor)});
        if (anchor_node <= point_node) continue;
        if (!self.anchorCoversGroup(point, group)) continue;
        try moves.append(self.gpa, index);
    }
    if (moves.items.len < 2) return;
    if (!self.groupsReadTwice(groups, moves.items)) return;
    try groups.groups.append(self.gpa, .{ .anchor = .{ .inst = point }, .kind = .delivery });
    const target = &groups.groups.items[groups.groups.items.len - 1];
    for (moves.items) |index| {
        const group = &groups.groups.items[index];
        try target.members.appendSlice(self.gpa, group.members.items);
        group.members.clearRetainingCapacity();
        group.absorbed = true;
    }
}

/// Whether `container`'s preheader may carry a load that serves `member`, and if not, which of the
/// two proofs refused it. Both paths place through this one answer: a parameter's repeated group
/// (`insertSlotLoads`) and every group `preheaderFor` moves.
///
/// A root past the container means a drive can resume there without running the container's own
/// instruction, so a load hung on the container would not have run. A root *at* the container is
/// admissible: a suspend point's continuation label is laid down by that point's own emitter, ahead
/// of the `loads_before` entry registered on the member that follows it, so a drive entering at the
/// label runs the preheader load before the container's body. That order is an emitter invariant, not
/// a property of this file; moving either side of it makes equality as unsafe as a root further in.
///
/// The head member (`member == container`) is exempt from both proofs. A loop-switch head can be one
/// of its own readers: `switch (n)` reads `n` at the initial store, in front of the head label, and a
/// dispatch jumps to that label without re-running the store; a drive resuming at a continuation
/// inside a case body never re-executes the head, so the preheader load has run on every path that
/// reads the value. The read-to-read proof would be a self-query with nothing to prove.
///
/// What a refusal costs depends on the caller, and only the entry-available source needs the
/// exemption: it falls back to the entry load, a different instruction. Every other source keeps the
/// group at its anchor, and for a head member that anchor is the head itself -- the same instruction
/// a preheader load would be registered on, so refusing there changes the transcript's
/// `anchor_kind`, not the code.
fn preheaderAdmissible(
    self: SlotLoads,
    cycle_container: Air.Inst.Index,
    member: Air.Inst.Index,
    entry_root: u32,
) PreheaderVerdict {
    if (member == cycle_container) return .admissible;
    const pos_of = &self.emission_order.pos_of;
    const cycle_container_node = pos_of.get(cycle_container) orelse
        abortCompilation("a cycle container is not in the emission order: inst={d}", .{
            @intFromEnum(cycle_container),
        });
    if (!self.graph.driveRootsAtOrBefore(entry_root, cycle_container_node)) return .root_not_before;
    if (!self.graph.anchorReachesInSegment(pos_of, cycle_container, member)) return .anchor_crosses_suspend;
    return .admissible;
}

/// The cycle container whose preheader can carry one group's load, or `ineligible` when the group
/// cannot prove it. Every member has to repeat inside one drive and share one container, and the
/// container's preheader has to be behind the write point. The two positional proofs the members
/// have to pass are `preheaderAdmissible`; what this function adds is the part that belongs to the
/// group and to the write rather than to one reader: one container for every member, one
/// repetition inside the drive, and a write point that runs before the preheader.
///
/// `refused` names an admissibility proof that failed; it is the reason an entry fallback reports.
/// `ineligible` covers the answers no fallback depends on: a cleanup member, a member that does not
/// repeat, two containers, a write point at or after the container, or a delivery set whose
/// container does not reach the preheader.
///
/// The frequency argument is positional, not measured: the anchor is the container and the members
/// are inside its body, so the load runs at most once per entry instead of once per reader per
/// iteration, and the write that fills the slot runs at least as often.
fn preheaderFor(self: SlotLoads, group: *const ReaderGroup, write: SlotWrite, entry_root: u32) FailureChannel.Error!PreheaderOutcome {
    const pos_of = &self.emission_order.pos_of;
    var cycle_container: ?Air.Inst.Index = null;
    for (group.members.items) |member| {
        // A cleanup body is entered by the cancel arm, which is not a drive; the shared graph
        // deliberately has no edge into it, and `cycleContainer` refuses the query. Readers there
        // keep their own loads, which is the conservative side of a question the graph cannot
        // answer.
        switch (self.emission_order.cleanupOwner(self.emission_order.bodyOfInst(member))) {
            .not_cleanup => {},
            .body => return .ineligible,
        }
        const node = pos_of.get(member) orelse
            abortCompilation("a read the users index reported has no node: inst={d}", .{@intFromEnum(member)});
        if (!self.graph.hasCycleWithinDrive(node)) return .ineligible;
        const found = self.emission_order.cycleContainer(member);
        if (cycle_container) |known| {
            if (known != found) return .ineligible;
        } else {
            cycle_container = found;
        }
    }
    const found = cycle_container orelse return .ineligible;
    const cycle_container_node = pos_of.get(found) orelse
        abortCompilation("a cycle container is not in the emission order: inst={d}", .{@intFromEnum(found)});
    // The load runs in front of the container instruction, so the write that fills the slot has to
    // be behind that point. A definition inside the container body is laid after the container
    // (AIR indices follow emission order for the pair), which is why the comparison rejects it.
    const write_after_container = switch (write) {
        .before_body => false,
        .at => |inst| (pos_of.get(inst) orelse
            abortCompilation("a slot write is not in the emission order: inst={d}", .{@intFromEnum(inst)})) >= cycle_container_node,
        // A multi-write container proves the same answer through its own dominance: the deliveries
        // all stand before the anchor, and the container dominates it (`valueContainerReaches`).
        .deliveries => |deliveries| !self.valueContainerReaches(deliveries, found),
    };
    if (write_after_container) return .ineligible;
    for (group.members.items) |member| {
        switch (self.preheaderAdmissible(found, member, entry_root)) {
            .admissible => {},
            .root_not_before => return .{ .refused = .root_not_before },
            .anchor_crosses_suspend => return .{ .refused = .anchor_crosses_suspend },
        }
    }
    return .{ .chosen = found };
}

/// Lay down one load per group and point every member at it.
///
/// Every grouped source hands in the same shape (`groupReaders`, or `groupByBody` for the
/// loop-switch slot, whose storage a re-entry rewrites), so the emission is one loop and only the
/// callers' report lines differ. A caller that has to name the reader it failed on passes
/// `on_refuse`; `emitSpills` is the only one that does, because `spill-rewrite` reports the use the
/// operand walk could not decode and the walk is per reader. The hook returns the error it was
/// handed, so the caller's rewrite failure keeps travelling unchanged.
pub fn installGroupedLoads(
    self: SlotLoads,
    def: Air.Inst.Index,
    def_ty: Type,
    slot_ptr: Air.Inst.Index,
    groups: *const ReaderGroups,
    on_refuse: ?*const fn (reader: Air.Inst.Index, err: FailureChannel.Error) FailureChannel.Error,
) FailureChannel.Error!LoadSummary {
    var walker: WritableWalker = .{ .sema = self.sema };
    const load_ty_ref = Air.internedToRef(def_ty.toIntern());
    var entry_load: ?Air.Inst.Index = null;
    for (groups.groups.items) |group| {
        if (group.absorbed) continue;
        const load = try self.writer.appendLoad(load_ty_ref, slot_ptr.toRef());
        switch (group.anchor) {
            .entry => {
                alwaysAssert(entry_load == null, "a slot placed two entry loads: inst={d}", .{@intFromEnum(def)});
                try self.emitted_body.append(self.gpa, load);
                entry_load = load;
            },
            .cleanup_entry => |entry| try self.loads_before.add(self.gpa, entry.first_inst, load),
            .inst => |anchor| try self.loads_before.add(self.gpa, anchor, load),
        }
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
        .anchor = switch (first_group.anchor) {
            .entry => def,
            .cleanup_entry => |entry| entry.first_inst,
            .inst => |inst| inst,
        },
        .kind = first_group.kind,
        .reader_count = groups.totalMembers(),
        .load_count = groups.loadCount(),
        .entry_load = entry_load,
    };
}

/// Append a load of `slot_ptr` for `user`, register it against that reader, and point the read at
/// it. The caller owns the guards (which readers need a load at all); this is the part every
/// read shape does the same way.
fn loadRedirect(
    self: SlotLoads,
    walker: *WritableWalker,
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
/// behind: the first replacement stands, the second load is dead, and the insertion it reports
/// never happened. Every caller takes its readers from `UsersIndex`, which reports only
/// instructions that hold the definition, so the miss can only come from this pass rewriting one
/// reader twice -- an invariant no program shape can produce, hence `alwaysAssert`.
fn redirectRead(
    self: SlotLoads,
    walker: *WritableWalker,
    user: Air.Inst.Index,
    def: Air.Inst.Index,
    replacement: Air.Inst.Ref,
) FailureChannel.Error!void {
    const outcome = try Operands.walk(walker, user, .{ .replace = .{ .old = def, .new = replacement } });
    if (!outcome.ok) return self.failures.refuse(FailureChannel.operandWalkFailure("operand-walk", AirView.tagOf(self.sema, user)));
    alwaysAssert(outcome.found, "reader holds no reference to the value being redirected", .{});
    if (self.tables.call_site_of.getPtr(user)) |site| site.relinkArg(def, replacement);
    return;
}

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
pub fn serveReads(
    self: SlotLoads,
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
                .value_container => self.failures.refuse(FailureChannel.decodeAirFailure("value-container-reads")),
                .z_inst => self.failures.refuse(FailureChannel.decodeAirFailure("zero-width-reads")),
            };
        },
    };
    var walker: WritableWalker = .{ .sema = self.sema };
    var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer readers.deinit(self.gpa);
    try self.collectEmittedReaders(def, &readers);
    for (readers.items) |user| {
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

/// Lay down one load per reader when the slot has no groupable definition: no collected write
/// point, so no delivery proof exists. `serveSlotReads` answers the shapes that do have a proof
/// through the shared grouping pipeline; this is the conservative answer for the rest.
fn fallbackSlotReads(
    self: SlotLoads,
    def: Air.Inst.Index,
    def_ty: Type,
    slot_ptr: Air.Inst.Index,
    readers: []const Air.Inst.Index,
) FailureChannel.Error!?SlotReadSummary {
    if (readers.len == 0) return null;
    try self.serveReads(def, def_ty, .{ .slot = slot_ptr });
    const pos_of = &self.emission_order.pos_of;
    var anchor = readers[0];
    var anchor_node = pos_of.get(anchor) orelse abortCompilation(
        "a reader is not in the emission order: inst={d}",
        .{@intFromEnum(anchor)},
    );
    for (readers[1..]) |reader| {
        const node = pos_of.get(reader) orelse abortCompilation(
            "a reader is not in the emission order: inst={d}",
            .{@intFromEnum(reader)},
        );
        if (node < anchor_node) {
            anchor = reader;
            anchor_node = node;
        }
    }
    return .{ .load = .{
        .anchor = anchor,
        .kind = .def_reader,
        .reader_count = @intCast(readers.len),
        .load_count = @intCast(readers.len),
    } };
}

/// Insert one value container's reads through the shared grouping pipeline.
///
/// The slot has one static write per delivery, so the single-write preheader guard does not apply;
/// `SlotWrite.deliveries` carries the container instead, and `valueContainerReaches` answers the
/// three anchors that read one (the body grouping's own anchor, a cycle container's preheader, and
/// a conditional branch) by asking whether the container dominates the point. Readers in a cleanup
/// body cannot share an ordinary anchor (the cancel arm is a drive of its own), but they need no
/// per-write dominance proof: a cleanup body has no suspension and a delivery inside it is the only
/// write that could change the slot between its entry and a reader, so
/// `CleanupProof.deliveries_outside_cleanup` places one entry load exactly when every delivery
/// stands outside cleanup bodies. A shape no proof covers keeps one load per reader.
///
/// The gear that chose the slot pointer does not enter the proof: a stack slot only has to last one
/// segment and a frame slot holds the delivered value across suspends, so the same positional
/// answer serves both, and the graph queries reject any reader separated from the anchor by a
/// suspension.
pub fn serveSlotReads(
    self: SlotLoads,
    def: Air.Inst.Index,
    def_ty: Type,
    slot_ptr: Air.Inst.Index,
    writes: []const Air.Inst.Index,
) FailureChannel.Error!?SlotReadSummary {
    var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer readers.deinit(self.gpa);
    try self.collectEmittedReaders(def, &readers);
    if (readers.items.len == 0 or writes.len == 0) return self.fallbackSlotReads(def, def_ty, slot_ptr, readers.items);

    const entry_root = self.emission_order.bodyEntry(0) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("prologue-body-entry"));
    const write: SlotWrite = .{ .deliveries = .{ .container = def, .writes = writes } };
    var groups = try self.groupReaders(write, .deliveries_outside_cleanup, readers.items, .def_reader, entry_root);
    defer groups.deinit(self.gpa);
    const load = try self.installGroupedLoads(def, def_ty, slot_ptr, &groups, null);
    return .{ .load = load };
}

/// Collect the instructions that read `def` in the emitted body. This is the one reader
/// population every load placement starts from: the filter is `isEmittedRead`, and a source adds
/// its own evidence (a crossing, a save partition) after the list exists. Keeping the loop here is
/// what keeps a new exclusion from being applied to one source and forgotten in another. Appends to
/// `out`; the caller decides whether the list starts empty.
pub fn collectEmittedReaders(
    self: SlotLoads,
    def: Air.Inst.Index,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) std.mem.Allocator.Error!void {
    var user_cursor = self.emission_order.users.cursor(def);
    while (user_cursor.next()) |user| {
        if (user == def) continue;
        if (!self.isEmittedRead(def, user)) continue;
        try out.append(self.gpa, user);
    }
}

/// Whether `user` reads `def` in the emitted body: the filter every read insertion shares, so a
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
pub fn isEmittedRead(self: SlotLoads, def: Air.Inst.Index, user: Air.Inst.Index) bool {
    const use_tag = AirView.tagOf(self.sema, user);
    if (TagSets.isDebugRecord(use_tag)) return false;
    if (self.tables.store_filled.contains(user)) return false;
    if (use_tag == .br and InstView.dataAs(self.sema, user, .br).block_inst == def) return false;
    return true;
}
