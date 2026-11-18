//! Plan data and tag sets in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Plan data and tag sets
// ==== Plan data and tag sets ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const BodyTree = @import("./BodyTree.zig").BodyTree;
const InstTable = @import("./BodyTree.zig").InstTable;
const UsersIndex = @import("./BodyTree.zig").UsersIndex;
const airViewOf = @import("./air_view.zig").airViewOf;
const alwaysAssert = @import("./common.zig").alwaysAssert;
const bodyRefById = @import("./plan_build.zig").bodyRefById;
const dataOf = @import("./air_view.zig").dataOf;
const tagOf = @import("./air_view.zig").tagOf;
// The one lowering path for a zfn body: build a plan from the body tree, then lay the bodies down.
// Building a plan appends nothing to the AIR, so a failure rolls the body back untouched -- and
// then fails the compilation, naming the failure: there is no second path to hand the shape to.
// The backend's `failZUnlowered` arm is a backstop that a failed body never reaches.

/// The two halves the flat path puts in a try's place: a flag that says whether the operand
/// holds an error, and the payload read the value consumers follow. The try instruction itself
/// stays untouched so the body tree can still find the error path it owns.
pub const LoweredTry = struct {
    flag: Air.Inst.Index,
    payload: Air.Inst.Index,
};
/// Label assignment over the flat body tree. A plan is pure data: one entry label per body
/// (body 0 sits at the pc base, label 0), one join label per container (the position right
/// after the container in its parent body), and one continuation label per suspend point. The
/// continuation labels are the dispatch targets the pc already addresses, so they never move
/// once issued; body and join labels are internal static branch targets.
pub const FlatPlan = struct {
    body_label: std.ArrayListUnmanaged(u32) = .empty,
    cont_label: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// Suspend points (`z_yield` and `z_call`) in the deterministic scan order `buildFlatPlan` uses: body
    /// 0's whole member list, then each tabled body's members in id order. That is not emission
    /// order -- a member following a container is laid down after that container's body yet is
    /// scanned before it -- and nothing here needs it to be: the ordinal is a dense name, and the pc
    /// store and the dispatch case are both derived from this one list, so the pair agrees
    /// whichever order the list is in. Emission order lives in `EmissionOrder`.
    suspend_points: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Zero-based position of a suspend point inside `suspend_points`. The pc records one more than this,
    /// because the entry dispatch lists the entry label first and every continuation after it in
    /// suspend-point order: a resume stores `suspend_ordinal + 1`, the case index whose target is the continuation.
    /// A dense index rather than an address, so resuming needs neither a label address nor an
    /// indirect branch.
    suspend_ordinal: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// Frame slot type of the program counter, wide enough for the largest ordinal. A dense index
    /// only needs the width its values ask for, so the pc of a function with few enough suspend points
    /// fits in a byte where a byte offset would have taken four.
    pc_ty: Type = Type.fromInterned(.u32_type),
    /// Join label of every container instruction. A `br` targeting the container lands here
    /// (break), and a then/else or case body falls through here.
    after_label: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// Body id of a `loop`'s body, the target a `repeat` jumps back to (continue).
    loop_body_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    /// The stand-ins a lowered try was given, keyed by the try instruction.
    lowered_try_of: std.AutoHashMapUnmanaged(Air.Inst.Index, LoweredTry) = .empty,
    /// One past the highest label issued; labels are dense over [0, label_count).
    label_count: u32 = 1,
    /// Per-instruction flag: the payload names a reference the operand walk does not report, so that
    /// instruction's operand list is short and a verification built on the walk cannot be trusted.
    /// Filled by `scanMissedRefs`, consulted by the assert/check families.
    ///
    /// The flags cover the AIR as it stood when the plan was audited, and nothing after it: the site
    /// syntheses and the whole emission append past the end of this slice, so a consumer's
    /// `inst_idx < missed_refs.len` half is that exemption, not a bounds check. It is sound by
    /// construction rather than by accident -- those instructions are built by `AirWriter`, which
    /// lays down each tag's canonical payload -- so a miss there could only be a writer bug, the one
    /// class of miss this tripwire cannot cover.
    missed_refs: []bool = &.{},

    pub fn deinit(self: *FlatPlan, gpa: std.mem.Allocator) void {
        if (self.missed_refs.len != 0) gpa.free(self.missed_refs);
        self.body_label.deinit(gpa);
        self.cont_label.deinit(gpa);
        self.suspend_points.deinit(gpa);
        self.suspend_ordinal.deinit(gpa);
        self.after_label.deinit(gpa);
        self.loop_body_of.deinit(gpa);
        self.lowered_try_of.deinit(gpa);
    }
};
/// Tag sets of the flat emitter's body layout. Each set is written once, here, and the pass asks
/// its question through a named predicate, so a tag that belongs to two sets -- or a set that
/// quietly loses a member -- is decided in one place instead of drifting apart at the call sites.
/// The comptime audit below turns both mistakes into build errors, and a tag `Air.Inst.Tag` gains
/// on an upstream merge stops the build until it is placed in the set it belongs to.
pub const TagSets = struct {
    pub const count: usize = 221;

    /// Tags that own a child body and a join position.
    pub const container = [_]Air.Inst.Tag{
        .block,     .loop,           .cond_br,          .@"try", .try_cold, .try_ptr, .try_ptr_cold,
        .switch_br, .loop_switch_br, .dbg_inline_block,
    };

    /// Tags the flat emitter does not keep in a register, besides the containers. Each group below
    /// answers with its own mechanism; a tag that turns up in none of them is a decision nobody made.
    pub const non_register = [_]Air.Inst.Tag{
        // Framed storage: the value always lives in a slot, because the pass rewrote every use to
        // point at it.
        .alloc,
        .ret_ptr,
        .inferred_alloc,
        .inferred_alloc_comptime,
        // A parameter definition: the prologue stores the argument where its uses read it.
        .arg,
        // No-code decorations: no instruction is laid down (see `emits_nothing`), except the two
        // whose record is kept for the debugger (see `kept_void`).
        .dbg_stmt,
        .dbg_empty_stmt,
        .dbg_var_val,
        .dbg_var_ptr,
        .dbg_arg_inline,
        // z instructions: expanded by the pass or refused by name; `z_yield` is the one that survives into the
        // body, which is why it is laid down rather than expanded.
        .z_yield,
        .z_call,
        .z_spawn,
        .z_resume,
        .z_cancel,
        .z_task,
        // Terminators and the loop edge: no consumer, so nothing is worth keeping.
        .br,
        .ret,
        .ret_safe,
        .ret_load,
        .repeat,
        .unreach,
        .trap,
    };

    /// Tags the body walk emits no instruction for: the record names a value the flattening takes
    /// away, and an inlined call's parameter record belongs to a scope the flat walk never enters.
    /// `arg` and `ret_ptr` are skipped by their own arms, each for its own reason.
    pub const emits_nothing = [_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr, .dbg_arg_inline };

    /// Tags whose operand the emitter never reads, because it lays down no instruction for them.
    /// `dbg_arg_inline` stays out on purpose: the walk does read the value it names, and keeping that
    /// read counted is the conservative side of the delivery rules.
    pub const reads_nothing = [_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr };

    /// Tags whose record is laid down although it defines no value: a line, a column, nothing else.
    /// This is not the whole of "laid down without a value" -- `z_yield`, the terminators and `repeat`
    /// define nothing either -- but it is the group whose `emitBody` arm asserts membership here, so
    /// the set names that group rather than classifying every value-less tag.
    pub const kept_void = [_]Air.Inst.Tag{ .dbg_stmt, .dbg_empty_stmt };
};
pub fn tagIn(comptime set: []const Air.Inst.Tag, tag: Air.Inst.Tag) bool {
    inline for (set) |member| {
        if (tag == member) return true;
    }
    return false;
}
/// Fail the build when a set repeats a tag or when a `subset` member is missing from `superset`.
/// Both are claims about the sets above, so a wrong edit fails at comptime naming the tag.
pub fn assertTagSubset(comptime subset: []const Air.Inst.Tag, comptime superset: []const Air.Inst.Tag) void {
    inline for (subset, 0..) |member, index| {
        inline for (subset, 0..) |earlier, earlier_index| {
            if (earlier_index < index and member == earlier) {
                @compileError("tag set repeats " ++ @tagName(member));
            }
        }
        var found = false;
        inline for (superset) |candidate| {
            if (member == candidate) found = true;
        }
        if (!found) @compileError("tag set is missing " ++ @tagName(member));
    }
}
/// Fail the build when a tag is named by both sets: the two questions want one answer each.
pub fn assertTagSetsDisjoint(comptime left: []const Air.Inst.Tag, comptime right: []const Air.Inst.Tag) void {
    inline for (left) |member| {
        inline for (right) |candidate| {
            if (member == candidate) @compileError("tag sets overlap on " ++ @tagName(member));
        }
    }
}
comptime {
    // The sets answer different questions, so their relationships are the claim: containers are
    // never also a laid-down value, and everything with no code in it is outside the register
    // values by construction.
    assertTagSetsDisjoint(&TagSets.container, &TagSets.non_register);
    assertTagSubset(&TagSets.reads_nothing, &TagSets.emits_nothing);
    assertTagSubset(&TagSets.emits_nothing, &TagSets.non_register);
    assertTagSubset(&TagSets.kept_void, &TagSets.non_register);
    // A record the walk lays down and a record it emits nothing for cannot be the same tag: the
    // first claims the body holds it, the second claims nothing of it reaches the body.
    assertTagSetsDisjoint(&TagSets.kept_void, &TagSets.emits_nothing);
    // The two debug-record arms in `emitBody` restate these memberships. Checking them here rather
    // than in the arm is the difference between a build failure and nothing at all: the arm would be
    // comparing a comptime constant against tags it already names, and a ReleaseFast compiler drops
    // the assertion.
    for ([_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr, .dbg_arg_inline }) |tag| {
        if (!emitsNothing(tag)) {
            @compileError(@tagName(tag) ++ " must stay in TagSets.emits_nothing: the emission drops it");
        }
    }
    for ([_]Air.Inst.Tag{ .dbg_stmt, .dbg_empty_stmt }) |tag| {
        if (!tagIn(&TagSets.kept_void, tag)) {
            @compileError(@tagName(tag) ++ " must stay in TagSets.kept_void: the emission lays it down");
        }
    }
    // `dbg_arg_inline` emits nothing, yet its operand is still read, so it must stay out of the
    // no-read set. Folding it in would silently stop a read the delivery rules count on.
    if (tagIn(&TagSets.reads_nothing, .dbg_arg_inline)) {
        @compileError("TagSets.reads_nothing must not hold dbg_arg_inline: the walk reads the value it names");
    }
    if (@typeInfo(Air.Inst.Tag).@"enum".fields.len != TagSets.count) {
        @compileError(std.fmt.comptimePrint(
            "Air.Inst.Tag now holds {d} tags, {d} when the tag sets were written; place the new tag",
            .{ @typeInfo(Air.Inst.Tag).@"enum".fields.len, TagSets.count },
        ));
    }
}
/// True for the tags that own a child body and a join position. Mirrors BodyTree's walk
/// registration, so a container the body tree tabled always gets a join label.
pub fn isContainerTag(tag: Air.Inst.Tag) bool {
    return tagIn(&TagSets.container, tag);
}
/// True for a tag that can be the definition side of a cross-suspend value: everything outside the
/// two sets above.
///
/// The test is a subtraction because most of the enum produces a value, and `TagSets.count` fails the
/// build when upstream adds a tag, so a new one cannot fall into this answer unnoticed. Side-effect
/// tags that define nothing (`store`, the memory and atomic stores, `prefetch`) are in this class
/// too. Nothing names their result, so the user index answers "no use" and no slot is planned; if
/// one ever did, the emitted-body walk would refuse the body rather than let a read cross a suspend point
/// without a definition. They are not listed above because a set there earns its place by making a
/// decision explicit.
pub fn isRegisterValue(tag: Air.Inst.Tag) bool {
    if (isContainerTag(tag)) return false;
    return !tagIn(&TagSets.non_register, tag);
}
/// True for the tags the body walk lays no instruction down for: the flattening erases the record, so
/// nothing about it reaches the emitted body. The slot and load sites ask this one -- a dropped record
/// consumes no slot and no load. `dbg_arg_inline` is a member here but not in `readsNothing`; the two
/// questions differ, and that function's note says how.
pub fn emitsNothing(tag: Air.Inst.Tag) bool {
    return tagIn(&TagSets.emits_nothing, tag);
}
/// True for the tags the emitter never reads the operand of, although the walk still indexes the record
/// as a user of the value it names. The call-result delivery policy asks this (`collectCallResults`):
/// it decides whether another consumer competes with a direct delivery, and counting a dropped record
/// as a competitor is the conservative answer there. The slot and load sites ask `emitsNothing`
/// instead, because a record the emitter drops consumes neither.
pub fn readsNothing(tag: Air.Inst.Tag) bool {
    return tagIn(&TagSets.reads_nothing, tag);
}
/// Cross-suspend spill plan: which register values ride a frame slot. The criterion is data
/// flow, not shape: a definition a suspension stands between and one of its reads would be read
/// through a resume edge that no pre-suspension definition dominates, so it parks itself in its
/// slot where it is defined and reloads at every use. A scalar and an aggregate take the same
/// path.
pub const SpillPlan = struct {
    defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Register-value definitions with runtime bits, i.e. the ones that could ever need a slot: the
    /// denominator of the `register-value-placement` event. Not the slot count -- `slot_of.count()`
    /// is that, and a definition whose reads all stay in its own segment needs no slot at all.
    total_count: u32 = 0,
    /// The byte size of those definitions' types. The `direct` placement's bytes are this minus the
    /// frame half, which the layout records: the two sides are measured independently, so the
    /// subtraction is a reading rather than a restatement.
    total_bytes: u64 = 0,
    ty_of: std.AutoHashMapUnmanaged(Air.Inst.Index, Type) = .empty,
    slot_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,

    pub fn deinit(self: *SpillPlan, gpa: std.mem.Allocator) void {
        self.defs.deinit(gpa);
        self.ty_of.deinit(gpa);
        self.slot_of.deinit(gpa);
    }
};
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
pub const EmissionOrder = struct {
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

    pub fn record(self: *EmissionOrder, inst: Air.Inst.Index) Zcu.SemaError!void {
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
    pub fn recordMember(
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
};
/// The placement paths that report a `live-across-suspend` record, one member each. The kind is a
/// closed set because the event's shape is a contract the `live-across-suspend-reach` gate reads: a
/// producer that invented a name would print a line the gate counts under no key, and the count it
/// was meant to contribute would vanish from a total that still looked complete.
///
/// The member answers "which path kept this value alive", not "what storage did it get": `local` is
/// an address the promotion decision followed, `z_inst` a call result, `container` a value container's
/// slot, and `register_value` a spilled definition. All four are the same observation -- a read a
/// position comparison calls same-segment but a loop carries around to execute after a suspension --
/// so they share one helper (`liveAcrossSuspend`) and differ only in the name they print.
pub const LiveAcrossSuspendKind = enum {
    local,
    z_inst,
    container,
    register_value,

    pub fn token(self: LiveAcrossSuspendKind) []const u8 {
        return @tagName(self);
    }
};
