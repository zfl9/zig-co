//! Body tree and its index tables in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstTable = @import("./InstTable.zig");
const InstView = @import("./InstView.zig");
const BodyRef = AirView.BodyRef;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const log = FailureChannel.log;

/// Body tree - the recursive walk over the bodies Sema laid down (observes only, never decides;
/// emission changes zero behavior). Runs before any AIR append, taking Sema's original bodies as
/// input: the walk records offsets and indices, never native body slices, so later appends cannot
/// dangle a handle. Outputs body membership and the yield-site table; `EmissionOrder` derives its
/// suspend points separately from the recorded `.z_yield` and `.z_call` instructions.
///
/// `complete` goes false only for the three conditions this walk can name: nesting past
/// `max_body_nesting`, an AIR extra range that does not fit, or a flat `z_yield` the walk failed to
/// table. A container tag missing from this walk is caught by the walk/emit lockstep check, not by
/// `complete`. OOM propagates upward. Fixed container bodies decode through
/// `InstView.childBodies`, which checks every window before it borrows and names the failing tag;
/// switches use the typed payload after `InstView.switchPayloadFits`. The flat yield audit at the
/// end turns a walker blind spot into a downgrade rather than a silent plan.
const BodyTree = @This();

// --- Body and yield tables ---
/// Tabled bodies in registration order; a body id is an index into this list.
bodies: std.ArrayListUnmanaged(BodyInfo) = .empty,
/// Which body owns each instruction the body-tree walk visited, dense over the instruction range as it
/// stood when the walk started.
body_of: InstTable = .{},
/// Flat `z_yield` instructions recorded during the walk, in walk order; exposed through
/// `yieldInsts`.
yield_sites: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
// --- Walk result ---
/// Whether the walk finished without a downgrade; false when `reason` or `audit` records one.
complete: bool = true,
/// First downgrade a shape caused (sticky; resident for forensics). Only a reason no table can
/// contradict lives here: it is worded as a construct the program wrote.
reason: Reason = .none,
/// First failed check of the walk's own tables (sticky). Kept apart from `reason` because the two
/// choose the diagnostic family: the AIR extra table and the flat `z_yield` count are things
/// Sema wrote, so a mismatch is a compiler bug and is worded as one.
audit: Audit = .none,

/// What kind of body a body-tree entry is: the function body, a child body owned by a container, or a
/// cancel cleanup. One enum serves the body tree, the z instruction locator and the emitter because the same
/// fact answers all three: who owns the body, which payload shape reads it back, and where an
/// inserted instruction belongs. A single-body container names its concrete kind
/// (`block_body`/`loop_body`/`inline_body`) rather than a catch-all, so a z instruction location can
/// answer its owner body without re-reading the owner tag.
pub const BodyKind = enum {
    /// The function body; no container owns it.
    main,
    block_body,
    loop_body,
    then_body,
    else_body,
    try_body,
    case_body,
    switch_else_body,
    inline_body,
    /// A cancel cleanup: the members the `zcall` site's own ZIR payload cloned for it. Its
    /// owner is that site's `z_call` instruction, and the member range lives in the site's payload.
    cleanup_body,

    /// The body container's name in a `body-walk-<name>-body` origin. Only the three container kinds
    /// reach `emitChild`; any other kind is a registration mistake, not a log value.
    pub fn bodyContainerToken(self: BodyKind) []const u8 {
        return switch (self) {
            .block_body => "block",
            .loop_body => "loop",
            .inline_body => "inline",
            .main, .then_body, .else_body, .try_body, .case_body, .switch_else_body, .cleanup_body => abortCompilation("body kind {s} has no body container token", .{@tagName(self)}),
        };
    }

    /// Whether a cold branch marker may stand at this body's entry label. The marker is emitted at
    /// the label's entry, so the block must be entered only by the cold edge: a per-occurrence child
    /// body qualifies, while the function body, a block/loop/inline body or a shared
    /// continuation/join/done label is also entered by the normal path. A switch case body is
    /// per-occurrence even when the switch itself sits in a labeled loop: its label is the dispatch
    /// target the cold prong names.
    ///
    /// The switch is exhaustive, so a new `BodyKind` has to choose a side instead of silently
    /// reaching the emitter's assertion. The emitter asks this predicate rather than restating the
    /// list.
    pub fn isColdLabelTarget(self: BodyKind) bool {
        return switch (self) {
            .then_body, .else_body, .try_body, .cleanup_body, .case_body, .switch_else_body => true,
            .main, .block_body, .loop_body, .inline_body => false,
        };
    }
};

/// The second identifier a body's kind may need: a switch case body is keyed by its case index.
/// Every other kind carries `.none`, so a reader that asks for the wrong key fails loud instead of
/// indexing another table with a number that happens to be in range. `InstLoc` carries the same
/// pair for the same reason.
pub const BodyKey = union(enum) {
    none,
    case_idx: u32,
};

/// One walked body: the instruction that owns it, its kind, and the switch case key when keyed.
/// This is a final data record exposed through `bodyInfos()`; its fields are public read data.
const BodyInfo = struct {
    owner: ?Air.Inst.Index,
    body_kind: BodyKind,
    key: BodyKey,
};

const Reason = enum { none, nesting_limit };

/// One member per table the body tree reads back, plus the flat yield count. Named after the table and
/// the tag whose body failed to fit, because the token is what the note names.
const Audit = enum {
    none,
    air_table_block,
    air_table_cond,
    air_table_try,
    air_table_try_ptr,
    air_table_inline,
    air_table_cleanup,
    air_table_switch,
    yield_table,

    /// The stable name the note carries; spelled out because `@tagName` gives underscores where
    /// the log contract uses hyphens.
    pub fn token(self: Audit) []const u8 {
        return switch (self) {
            .none => "-",
            .air_table_block => "body-tree-air-table-block",
            .air_table_cond => "body-tree-air-table-cond",
            .air_table_try => "body-tree-air-table-try",
            .air_table_try_ptr => "body-tree-air-table-try-ptr",
            .air_table_inline => "body-tree-air-table-inline",
            .air_table_cleanup => "body-tree-air-table-cleanup",
            .air_table_switch => "body-tree-air-table-switch",
            .yield_table => "body-tree-yield-table",
        };
    }
};

pub fn deinit(self: *BodyTree, gpa: std.mem.Allocator) void {
    self.bodies.deinit(gpa);
    self.body_of.deinit(gpa);
    self.yield_sites.deinit(gpa);
}

/// Number of bodies the walk tabled, including the function body.
pub fn bodyCount(self: *const BodyTree) usize {
    return self.bodies.items.len;
}

/// Tabled bodies in walk order, indexed by body id. The returned slice borrows the owner's list:
/// it stays valid until the next `scanBodies` or `deinit`.
pub fn bodyInfos(self: *const BodyTree) []const BodyInfo {
    return self.bodies.items;
}

/// The body that contains `inst`, or null when the walk did not visit it.
pub fn bodyIdOf(self: *const BodyTree, inst: Air.Inst.Index) ?u32 {
    return self.body_of.get(inst);
}

/// The walk's final classification: complete, a shape downgrade, or a check of the walk's own
/// tables with its stable note token.
const Verdict = union(enum) {
    complete,
    nesting_limit,
    audit: []const u8,
};

/// The walk's verdict, mapping the internal reason/audit tokens to their diagnostic families. An
/// incomplete walk with neither recorded is the walk's own bookkeeping disagreeing, so it aborts
/// instead of inventing a shape to report.
pub fn verdict(self: *const BodyTree) Verdict {
    if (self.complete) return .complete;
    if (self.audit != .none) return .{ .audit = self.audit.token() };
    return switch (self.reason) {
        .nesting_limit => .nesting_limit,
        .none => abortCompilation("body-tree walk failed without a recorded reason or audit", .{}),
    };
}

/// The flat `z_yield` instructions recorded during the walk, in walk order. The returned slice
/// borrows the owner's list: it stays valid until the next `scanBodies` or `deinit`.
pub fn yieldInsts(self: *const BodyTree) []const Air.Inst.Index {
    return self.yield_sites.items;
}

/// Downgrade on a shape (the first downgrade reason stays sticky, and the downgrade is loud).
fn downgradeShape(self: *BodyTree, reason: Reason) void {
    if (self.reason == .none) self.reason = reason;
    self.complete = false;
}

/// Downgrade on a check of the walk's own tables (the first audit verdict stays sticky, and the
/// downgrade is loud).
fn downgradeAudit(self: *BodyTree, audit: Audit) void {
    if (self.audit == .none) self.audit = audit;
    self.complete = false;
}

/// The audit reason for a fixed container whose window failed. `childBodies` only answers
/// `malformed` for the tags in the walk's container arm, so the final arm is a decode bug.
fn childAudit(tag: Air.Inst.Tag) Audit {
    return switch (tag) {
        .block, .loop => .air_table_block,
        .cond_br => .air_table_cond,
        .@"try", .try_cold => .air_table_try,
        .try_ptr, .try_ptr_cold => .air_table_try_ptr,
        .dbg_inline_block => .air_table_inline,
        .z_call => .air_table_cleanup,
        else => abortCompilation("childAudit got non-host {s}", .{@tagName(tag)}),
    };
}

/// One decoded child slot, named rather than unwrapped with `.?`: a shape that decoded without its
/// slot is the view and the walk disagreeing, which must fail loud. The handle is returned so the
/// borrow gate sees the caller's `.get()` at the `addBody` call, not a slice handed across.
fn bodySlot(bodies: [2]?AirView.BodyRef, index: usize) AirView.BodyRef {
    return bodies[index] orelse abortCompilation("decoded child body {d} is absent", .{index});
}

/// Start a fresh walk on this tree. The allocation is reused in place because `Plan` owns
/// the tree and rebuilds it after a spawn expansion; clearing every scan-owned field here keeps a
/// second scan from inheriting bodies, yield sites, or a stale downgrade. `deinit` cannot do this:
/// it leaves the ArrayLists undefined, so a later `deinit` would be unsafe.
fn resetForScan(self: *BodyTree, gpa: std.mem.Allocator, inst_count: u32) Zcu.SemaError!void {
    self.bodies.clearRetainingCapacity();
    self.yield_sites.clearRetainingCapacity();
    self.complete = true;
    self.reason = .none;
    self.audit = .none;
    try self.body_of.reset(gpa, inst_count);
}

/// Observation recorded in the `body-tree:` line: a yield whose immediate owner is a loop body.
/// It drives no lowering decision; in-arm suspends and loops as ancestors are both handled by the
/// emission order and placement rules, not by a loop-specific refusal.
fn suspendInLoopBody(self: *const BodyTree) bool {
    for (self.yield_sites.items) |yield_inst| {
        const body_id = self.body_of.get(yield_inst) orelse
            abortCompilation("a tabled yield has no body member entry: inst={d}", .{@intFromEnum(yield_inst)});
        if (self.bodyKind(body_id) == .loop_body) return true;
    }
    return false;
}

/// Body id of the child an instruction owns in `body_kind`, keyed by `key` when the kind carries
/// one (`BodyKey.none` for every kind that owns a single body). The scan is linear because the
/// body tree holds one entry per body and a caller looks up a handful of them; an index would have
/// to be rebuilt whenever `addBody` appends, which is the more expensive thing to keep correct.
pub fn childBodyId(self: *const BodyTree, owner: Air.Inst.Index, body_kind: BodyKind, key: BodyKey) ?u32 {
    for (self.bodies.items, 0..) |info, body_id| {
        const candidate = info.owner orelse continue;
        if (candidate == owner and info.body_kind == body_kind and std.meta.eql(info.key, key)) {
            return @intCast(body_id);
        }
    }
    return null;
}

/// Kind of a walked body. The emitter's cold-label invariant names the target's shape; the private
/// `BodyInfo` stays private so a reader cannot borrow the owner/key fields by accident.
pub fn bodyKind(self: *const BodyTree, body_id: u32) BodyKind {
    return self.bodies.items[body_id].body_kind;
}

/// The instruction that owns `body_id` -- the body host whose child this is, or the `z_call` whose
/// cancel arm enters a cleanup -- or null for the function body and for a body no instruction owns.
pub fn ownerOf(self: *const BodyTree, body_id: u32) ?Air.Inst.Index {
    if (@as(usize, body_id) >= self.bodies.items.len) {
        abortCompilation("body owner asked for a body outside the table: body={d}", .{body_id});
    }
    return self.bodies.items[body_id].owner;
}

/// The body that contains `body_id`'s owner instruction, or null for the function body. The owner
/// relation is the body tree's, not a control-flow edge: a cleanup body's owner is the `z_call`
/// site, so its parent is the calling body even though the cancel arm, not the call's fall-through,
/// enters the cleanup.
pub fn parentBody(self: *const BodyTree, body_id: u32) ?u32 {
    if (@as(usize, body_id) >= self.bodies.items.len) {
        abortCompilation("body owner chain left the body table: body={d}", .{body_id});
    }
    const info = self.bodies.items[body_id];
    const owner = info.owner orelse return null;
    return self.body_of.get(owner) orelse
        abortCompilation("a body owner is not a body member: body={d} owner={d}", .{
            body_id, @intFromEnum(owner),
        });
}

/// Whether every flat `z_yield` in `tags` names an instruction in `yield_sites`. Mark the tabled
/// yields once, then scan the tag table once, so the audit stays linear when a body has many
/// yields.
fn auditFlatYields(
    gpa: std.mem.Allocator,
    tags: []const Air.Inst.Tag,
    yield_sites: []const Air.Inst.Index,
) std.mem.Allocator.Error!bool {
    var tabled = try std.DynamicBitSetUnmanaged.initEmpty(gpa, tags.len);
    defer tabled.deinit(gpa);
    for (yield_sites) |yield_inst| tabled.set(@intFromEnum(yield_inst));
    for (tags, 0..) |tag, inst_idx| {
        if (tag != .z_yield) continue;
        if (!tabled.isSet(inst_idx)) return false;
    }
    return true;
}

/// Register every body of one function: the main body and every child a walked body owns,
/// including the cancel cleanup a `z_call` hosts.
pub fn scanBodies(
    self: *BodyTree,
    sema: *const Sema,
    func_index: InternPool.Index,
    main_body: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    try self.resetForScan(gpa, @intCast(sema.air_instructions.len));
    try self.bodies.append(gpa, .{
        .owner = null,
        .body_kind = .main,
        .key = .none,
    });
    try self.walkBody(sema, 0, main_body, 0);
    // Self-audit: every flat z_yield must be tabled (slipping the net = walker blind
    // spot). Only a walk that finished can answer the count: a shape downgrade stops it
    // below the nesting cap, so the yields in the part it never reached are unvisited by
    // design, and counting them would report a table bug where the walk refused for a
    // reason the program caused.
    if (self.complete) {
        const tags = sema.air_instructions.items(.tag);
        if (!try auditFlatYields(gpa, tags, self.yield_sites.items)) self.downgradeAudit(.yield_table);
    }
    log.debug(
        "body-tree: func={d} bodies={d} yield_sites={d} in_loop_body={} complete={} reason={s} audit={s}",
        .{
            @intFromEnum(func_index), self.bodies.items.len, self.yield_sites.items.len, self.suspendInLoopBody(),
            self.complete,            @tagName(self.reason), self.audit.token(),
        },
    );
}

fn addBody(
    self: *BodyTree,
    sema: *const Sema,
    owner: ?Air.Inst.Index,
    body_kind: BodyKind,
    key: BodyKey,
    child: []const Air.Inst.Index,
    nest_depth: u32,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    const body_id: u32 = @intCast(self.bodies.items.len);
    if (owner) |owner_inst| {
        // Parent-first numbering is this function's own promise: the owner is a member of the
        // body that is already tabled, so its id is smaller. A ReleaseFast build that let the
        // order slip would pair a body with an unrelated parent instead of reporting the mistake.
        const parent = self.body_of.get(owner_inst) orelse abortCompilation(
            "body tree owner is not in a walked body: owner={d}",
            .{@intFromEnum(owner_inst)},
        );
        alwaysAssert(parent < body_id, "body tree ids are not parent-first: parent={d} body={d}", .{ parent, body_id });
    }
    try self.bodies.append(gpa, .{
        .owner = owner,
        .body_kind = body_kind,
        .key = key,
    });
    try self.walkBody(sema, body_id, child, nest_depth + 1);
}

fn walkBody(
    self: *BodyTree,
    sema: *const Sema,
    body_id: u32,
    body: []const Air.Inst.Index,
    nest_depth: u32,
) Zcu.SemaError!void {
    // The pass's nesting envelope; this is the site that enforces it.
    if (nest_depth > max_body_nesting) {
        self.downgradeShape(.nesting_limit);
        return;
    }
    const gpa = sema.gpa;
    const tags = sema.air_instructions.items(.tag);
    for (body) |inst| {
        self.body_of.setOnce(inst, body_id, "body_of");
        const tag = tags[@intFromEnum(inst)];
        switch (tag) {
            .z_yield => try self.yield_sites.append(gpa, inst),
            .block, .loop, .cond_br, .@"try", .try_cold, .try_ptr, .try_ptr_cold, .dbg_inline_block, .z_call => {
                switch (InstView.childBodies(sema, inst)) {
                    .none => {},
                    .malformed => |bad_tag| self.downgradeAudit(childAudit(bad_tag)),
                    .decoded => |decoded| switch (decoded.shape) {
                        .block => try self.addBody(sema, inst, .block_body, .none, bodySlot(decoded.bodies, 0).get(), nest_depth),
                        .loop => try self.addBody(sema, inst, .loop_body, .none, bodySlot(decoded.bodies, 0).get(), nest_depth),
                        .cond_br => {
                            try self.addBody(sema, inst, .then_body, .none, bodySlot(decoded.bodies, 0).get(), nest_depth);
                            try self.addBody(sema, inst, .else_body, .none, bodySlot(decoded.bodies, 1).get(), nest_depth);
                        },
                        .try_body, .try_ptr => try self.addBody(sema, inst, .try_body, .none, bodySlot(decoded.bodies, 0).get(), nest_depth),
                        .inline_block => try self.addBody(sema, inst, .inline_body, .none, bodySlot(decoded.bodies, 0).get(), nest_depth),
                        .z_call => try self.addBody(sema, inst, .cleanup_body, .none, bodySlot(decoded.bodies, 0).get(), nest_depth),
                    },
                }
            },
            .switch_br, .loop_switch_br => {
                const payload = InstView.dataAs(sema, inst, .pl_op).payload;
                if (!InstView.switchPayloadFits(sema, payload)) {
                    self.downgradeAudit(.air_table_switch);
                    continue;
                }
                const switch_payload = InstView.payloadAs(sema, inst, .pl_op_switch);
                var case_iter = switch_payload.cases.caseCursor();
                while (case_iter.next()) |switch_case| {
                    try self.addBody(sema, inst, .case_body, .{ .case_idx = switch_case.index }, switch_case.body.get(), nest_depth);
                }
                try self.addBody(sema, inst, .switch_else_body, .none, switch_payload.cases.elseBody().get(), nest_depth);
            },
            else => {},
        }
    }
}

/// Container nesting the pass admits below a function's main body. Shared by every walker that
/// reads or rewrites a body: a tighter cap reads the emitter's own shapes as missing and refuses
/// them, while deeper bodies refuse through the body tree's `.nesting_limit` downgrade. A source
/// construct adds one level along any path through it: a `cond_br` registers its `then` and `else`
/// bodies at the same depth, so N nested `if`s reach depth N. The cap therefore admits about 1024
/// nested `if`s; a deeper shape is refused cleanly.
///
/// It bounds work, not the stack: the frontend's own recursion is the practical ceiling for source
/// nesting (400 levels analyze, a few thousand exhaust AstGen), and nothing that deep reaches this
/// pass. Neither axis costs the pass more than linear work -- the emitted body's dominance check
/// answers from a dominator tree -- so the cap is a fail-fast policy, not a cliff: a construct
/// beyond it is refused in seconds with a named reason instead of paying the frontend's cost on a
/// shape nobody writes by hand. Width is not bounded here: an emitted entry dispatch carries one
/// body per suspend point, so a legal body set can hold more bodies than this cap, and every walk
/// over it stays linear in the bodies it scans.
pub const max_body_nesting = 1024;

/// Live body handle for a body id; body 0 is the main body, every other body reads
/// back through its owner. Returns a handle, never a slice: callers iterate with `cursor()` so
/// appends cannot dangle the iteration.
pub fn bodyRefById(sema: *const Sema, body_tree: *const BodyTree, body_id: u32) ?BodyRef {
    if (body_id == 0) return AirView.mainBodyRef(sema);
    return bodyRefFromOwner(sema, body_tree, body_id);
}

/// The members of a tabled body, or an ICE. `bodyRefById` answers null when a body's payload cannot be
/// read back, and `checkPlan` refuses a plan holding such a body before any consumer gets here. A miss
/// at this point is therefore the audit and the consumer disagreeing, not a program shape: skipping
/// the body would silently drop every member it holds.
pub fn tabledBodyRef(sema: *const Sema, body_tree: *const BodyTree, body_id: u32) BodyRef {
    return bodyRefById(sema, body_tree, body_id) orelse abortCompilation(
        "a tabled body's members cannot be read back: body={d}",
        .{body_id},
    );
}

/// Collect every member carrying `want` over every body the body tree tabled, ascending by index.
/// The body list comes from the body tree, not from a recursion over container payloads: the tree
/// tables every body host, including the `z_call` cleanup slot that a main-body-rooted recursion
/// would miss. The
/// indexes are sorted so the numbering is the one the old whole-array scan produced, unchanged
/// wherever the two agree on the set.
pub fn collectTaggedMembers(
    sema: *const Sema,
    body_tree: *const BodyTree,
    want: Air.Inst.Tag,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    gpa: std.mem.Allocator,
) Zcu.SemaError!void {
    out.clearRetainingCapacity();
    const tags = sema.air_instructions.items(.tag);
    for (body_tree.bodies.items, 0..) |_, body_id| {
        // No appends happen in this walk, so the borrowed member slices stay stable. Every caller runs
        // after `checkPlan`, which refuses a plan holding a body whose members cannot be read back, so
        // a miss here is a registration bug this walk must not paper over: the members it would skip
        // are exactly the instructions the caller is looking for.
        const body = tabledBodyRef(sema, body_tree, @intCast(body_id));
        for (body.get()) |inst| {
            if (tags[@intFromEnum(inst)] == want) try out.append(gpa, inst);
        }
    }
    std.mem.sort(Air.Inst.Index, out.items, {}, struct {
        fn lessThan(_: void, lhs: Air.Inst.Index, rhs: Air.Inst.Index) bool {
            return @intFromEnum(lhs) < @intFromEnum(rhs);
        }
    }.lessThan);
}

/// The members of one switch arm: `case_idx` names a case, `null` names the else body. Switch
/// payloads keep every body inline behind that case's items and ranges, so an arm is only
/// reachable by walking the cases; the decoded case handle carries the arm's body as an offset
/// handle, taken before any append can move the backing store.
pub fn switchArmOf(sema: *const Sema, owner: Air.Inst.Index, case_idx: ?u32) ?BodyRef {
    const switch_payload = InstView.payloadAs(sema, owner, .pl_op_switch);
    if (case_idx) |wanted| {
        var case_iter = switch_payload.cases.caseCursor();
        while (case_iter.next()) |switch_case| {
            if (switch_case.index == wanted) return switch_case.body;
        }
        return null;
    }
    return switch_payload.cases.elseBody();
}

/// Members of a tabled body, read back from its owner's payload. The dispatch mirrors
/// walkBody's registration (one place per body kind). The main body has no owner (callers
/// hold its slice themselves); null = body kind not tabled or the switch arm is absent. A
/// payload whose header lies outside the table aborts: the tree tabled this owner only after
/// the same window check, so a later miss is its own registration disagreeing with the AIR.
/// Returned as an offset handle: the caller reads through get, so later appends cannot
/// dangle it.
///
/// Every reader outside this file asks for a body by id (`bodyRefById`), which is the form that
/// answers for the main body as well; this half is the owner-keyed descent those callers reach
/// through it, which is why it stays private.
fn bodyRefFromOwner(sema: *const Sema, body_tree: *const BodyTree, body_id: u32) ?BodyRef {
    const info = body_tree.bodies.items[body_id];
    const owner = info.owner orelse return null;
    switch (info.body_kind) {
        // A cleanup's members are the ones Sema recorded for the site, in the same `air_extra`
        // shape every other body has; the site's payload names the range, so the re-point every
        // expansion does is visible here without a table to keep in step.
        .cleanup_body => return InstView.payloadAs(sema, owner, .ty_pl_z_call).cleanup orelse abortCompilation(
            "cleanup body without a recorded range: owner={d}",
            .{@intFromEnum(owner)},
        ),
        .block_body, .loop_body => return InstView.payloadAs(sema, owner, .ty_pl_block).body,
        .then_body, .else_body => {
            const cond = InstView.payloadAs(sema, owner, .pl_op_cond_br);
            return if (info.body_kind == .then_body) cond.then_body else cond.else_body;
        },
        .try_body => {
            // try (pl_op + Try) and try_ptr (ty_pl + TryPtr) differ in the form their body window
            // rides on, so the owner tag picks the form (closed set - both register in walkBody
            // above). The switch keeps the four tags in one decision; anything else is our own
            // registration bug, fail loud (as the unlowered report does).
            const owner_tag = AirView.tagOf(sema, owner);
            return switch (owner_tag) {
                .try_ptr, .try_ptr_cold => InstView.payloadAs(sema, owner, .ty_pl_try_ptr).body,
                .@"try", .try_cold => InstView.payloadAs(sema, owner, .pl_op_try).body,
                else => abortCompilation("try_body owned by a non-try instruction: owner={d} tag={s}", .{
                    @intFromEnum(owner), @tagName(owner_tag),
                }),
            };
        },
        .inline_body => return InstView.payloadAs(sema, owner, .ty_pl_dbg_inline_block).body,
        .case_body => {
            const case_idx = switch (info.key) {
                .case_idx => |case_idx| case_idx,
                .none => abortCompilation("switch case body without a case index: body={d}", .{body_id}),
            };
            return switchArmOf(sema, owner, case_idx);
        },
        .switch_else_body => return switchArmOf(sema, owner, null),
        .main => return null,
    }
}

// The tables the body tree reads back are Sema's, so a mismatch is a compiler bug: splitting the
// downgrades into `Reason` (a shape the program can cause, worded as that shape) and `Audit` (a
// check of the walk's own bookkeeping, worded as an internal error) is what picks the wording
// family. Both sides are pinned, because moving a member across is a decision about who gets
// blamed for a body that failed to lower -- not a detail of the walk.
test "the body tree blames shapes and audits its own tables, with a distinct token per table" {
    try std.testing.expectEqual(@as(usize, 2), std.enums.values(BodyTree.Reason).len);
    const audits = comptime std.enums.values(BodyTree.Audit);
    var tokens: [audits.len][]const u8 = undefined;
    var count: usize = 0;
    for (audits) |audit| {
        if (audit == .none) continue;
        const token = audit.token();
        try std.testing.expect(std.mem.startsWith(u8, token, "body-tree-"));
        try std.testing.expect(std.mem.indexOfScalar(u8, token, '_') == null);
        for (tokens[0..count]) |seen| try std.testing.expect(!std.mem.eql(u8, seen, token));
        tokens[count] = token;
        count += 1;
    }
    // The seven AIR extra table ranges the walk reads back, plus the flat `z_yield` count.
    try std.testing.expectEqual(@as(usize, 8), count);
}

// The flat-yield audit marks the tabled yields and scans the tag table once; pin both a complete
// table and a missing yield entry.
test "flat yield audit catches a missing table entry" {
    const gpa = std.testing.allocator;
    const tags = [_]Air.Inst.Tag{ .trap, .z_yield, .ret, .z_yield };
    try std.testing.expect(try auditFlatYields(gpa, &tags, &.{
        @as(Air.Inst.Index, @enumFromInt(1)),
        @as(Air.Inst.Index, @enumFromInt(3)),
    }));
    try std.testing.expect(!try auditFlatYields(gpa, &tags, &.{
        @as(Air.Inst.Index, @enumFromInt(1)),
    }));
    try std.testing.expect(try auditFlatYields(gpa, &.{ .trap, .ret }, &.{}));
}

// Rescanning a tree is what happens after a spawn expansion, and a stale downgrade would refuse a
// body the second walk accepted. Pin that every scan-owned field is cleared while the table storage
// stays reusable.
test "resetForScan clears every scan-owned field" {
    const gpa = std.testing.allocator;
    var tree: BodyTree = .{};
    defer tree.deinit(gpa);
    try tree.bodies.append(gpa, .{ .owner = null, .body_kind = .main, .key = .none });
    try tree.yield_sites.append(gpa, @enumFromInt(0));
    try tree.body_of.reset(gpa, 1);
    tree.body_of.set(@enumFromInt(0), 0, "body_of");
    tree.complete = false;
    tree.reason = .nesting_limit;
    tree.audit = .yield_table;

    try tree.resetForScan(gpa, 2);

    try std.testing.expectEqual(@as(usize, 0), tree.bodies.items.len);
    try std.testing.expectEqual(@as(usize, 0), tree.yield_sites.items.len);
    try std.testing.expect(tree.complete);
    try std.testing.expectEqual(Reason.none, tree.reason);
    try std.testing.expectEqual(Audit.none, tree.audit);
    try std.testing.expectEqual(@as(u32, 2), tree.body_of.len());
    try std.testing.expect(tree.body_of.get(@enumFromInt(0)) == null);
    try std.testing.expect(tree.body_of.get(@enumFromInt(1)) == null);
}
