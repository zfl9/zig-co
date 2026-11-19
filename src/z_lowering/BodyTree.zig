//! Body tree and its index tables in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Body tree and its index tables
// ==== Body tree and its index tables ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const BodyRef = @import("./air_view.zig").BodyRef;
const Failure = @import("./failure.zig").Failure;
const abortCompilation = @import("./failure.zig").abortCompilation;
const airViewOf = @import("./air_view.zig").airViewOf;
const alwaysAssert = @import("./failure.zig").alwaysAssert;
const bodyRefFromSlice = @import("./air_view.zig").bodyRefFromSlice;
const borrowBody = @import("./air_view.zig").borrowBody;
const dataOf = @import("./air_view.zig").dataOf;
const log = @import("./failure.zig").log;
const tagOf = @import("./air_view.zig").tagOf;

/// Rollback hygiene: drop this function's frame registration, so a later call site that asks for a
/// failed callee finds no layout instead of an abandoned one. `ensureFuncBodyUpToDate` reports the
/// failure first and both readers refuse on it, so the removal is a second line of defence rather
/// than the answer a reader relies on.
pub fn dropFrameKeys(pt: Zcu.PerThread, func_index: InternPool.Index) void {
    const zcu = pt.zcu;
    // The table's readers and writers all take the compiler mutex: that is the protocol every z
    // table follows, and analysis runs every job on `PerThread.Id.main`, so the lock has no
    // contention today. A put can rehash, so the removal has to be inside the same discipline.
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    _ = zcu.zfn_frame_types.swapRemove(func_index);
}

/// A table dense over AIR instruction indices. The body tree and the emission order each answer one
/// such question per instruction ("which body is this in", "where does it stand", "did the emission
/// order record it"), and the spill pair loop asks the same questions once per pair: a hash lookup per
/// question was the pass's dominant cost on wide bodies, an array index is not. `unset` records what
/// the maps recorded by absence -- an index no walk reached, either a superseded Sema instruction or
/// a stand-in appended after the table was filled -- and a query past the filled range answers the
/// same way, so callers need no bounds check of their own.
pub const InstTable = struct {
    pub const unset = std.math.maxInt(u32);

    values: std.ArrayListUnmanaged(u32) = .empty,

    pub fn deinit(self: *InstTable, gpa: std.mem.Allocator) void {
        self.values.deinit(gpa);
    }

    /// Sizes the table for `count` instructions and clears every entry. Callers size it once the
    /// instruction range they will record is settled; only the setters below write inside that
    /// range.
    pub fn reset(self: *InstTable, gpa: std.mem.Allocator, count: u32) Zcu.SemaError!void {
        try self.values.resize(gpa, count);
        @memset(self.values.items, unset);
    }

    pub fn set(self: *InstTable, inst: Air.Inst.Index, value: u32) void {
        const index = @intFromEnum(inst);
        // Recording an index the table was not sized for means the fill ran before the AIR stopped
        // growing; the pair loop would read that as absence, so fail loudly instead of mislabeling.
        alwaysAssert(index < self.values.items.len, "instruction table index out of range", .{});
        self.values.items[index] = value;
    }

    /// Record the value for an index that has none. `body_of` is filled that way: a body lists its
    /// own members and no two bodies list the same instruction, which is what lets the redefinition
    /// barrier read `body_of(def) == body_id` as "this body lists the definition". A second claimant
    /// would make those two spellings disagree, so it fails here instead of settling by last write.
    fn setOnce(self: *InstTable, inst: Air.Inst.Index, value: u32) void {
        const index = @intFromEnum(inst);
        alwaysAssert(index < self.values.items.len, "instruction table index out of range", .{});
        alwaysAssert(self.values.items[index] == unset, "instruction table entry claimed twice", .{});
        self.values.items[index] = value;
    }

    pub fn get(self: *const InstTable, inst: Air.Inst.Index) ?u32 {
        const index = @intFromEnum(inst);
        if (index >= self.values.items.len) return null;
        const value = self.values.items[index];
        return if (value == unset) null else value;
    }

    pub fn contains(self: *const InstTable, inst: Air.Inst.Index) bool {
        return self.get(inst) != null;
    }
};

/// Reverse edges of the operand walk: for each instruction, the instructions whose operand list
/// names it. Every placement consumer asks "which instructions read this definition" -- the spill
/// analysis, the address-flow closure, the delivery placements (call result, value container, yield
/// value), the parameter prologue's readers, and `emitSpills` -- and one build answers all of them.
/// The walk is the one those callers used, so an operand it does not report yields no edge --
/// `buildUsersIndex` is where that reach is checked. The call-result delivery policy is one of those
/// consumers (`collectCallResults`), so no placement path scans the body per definition any more.
pub const UsersIndex = struct {
    lists: std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,

    pub fn deinit(self: *UsersIndex, gpa: std.mem.Allocator) void {
        for (self.lists.items) |*list| list.deinit(gpa);
        self.lists.deinit(gpa);
    }

    /// Sizes the table for `count` instructions and clears every list. The index is built once, so
    /// the lists start empty; a query past the range answers "no users", the same rule and the same
    /// reason as `InstTable`: the emitter appends instructions after the build.
    pub fn reset(self: *UsersIndex, gpa: std.mem.Allocator, count: u32) Zcu.SemaError!void {
        alwaysAssert(self.lists.items.len == 0, "users index reset before its previous build finished", .{});
        try self.lists.resize(gpa, count);
        for (self.lists.items) |*list| list.* = .empty;
    }

    pub fn add(
        self: *UsersIndex,
        gpa: std.mem.Allocator,
        def: Air.Inst.Index,
        user: Air.Inst.Index,
    ) Zcu.SemaError!void {
        const index = @intFromEnum(def);
        if (index >= self.lists.items.len) return;
        try self.lists.items[index].append(gpa, user);
    }

    /// Iterate one definition's users. The lists are not appended to after the build, but the handle
    /// is the same funnel `BodyRef` is: it stores the definition and every step re-reads the live
    /// table, so a slice of it is never held (and the checker that enforces that funnel sees one
    /// shape for both).
    pub fn usersCursor(self: *const UsersIndex, def: Air.Inst.Index) UsersCursor {
        return .{ .index = self, .def = def, .pos = 0 };
    }
};

/// Offset-based iteration cursor: the loop form of `UsersIndex.usersCursor`. `next` re-reads the
/// table and hands out one index per call, so an append to any list cannot dangle the iteration.
const UsersCursor = struct {
    index: *const UsersIndex,
    def: Air.Inst.Index,
    pos: usize,

    pub fn next(self: *UsersCursor) ?Air.Inst.Index {
        const def_index = @intFromEnum(self.def);
        if (def_index >= self.index.lists.items.len) return null;
        const items = self.index.lists.items[def_index].items;
        if (self.pos >= items.len) return null;
        const user = items[self.pos];
        self.pos += 1;
        return user;
    }
};

/// Body tree - the recursive walk over the bodies Sema laid down (observes only, never decides;
/// emission changes zero behavior). Runs before all gates and any AIR append (REJECT bodies covered
/// too), taking Sema's original bodies as input (zero appends while the tree is built, extra slice
/// borrows stable; every record is an index, naturally immune to reallocation). Outputs body
/// membership and the suspend point table, which `buildEmissionOrder` lays out as `order` and its
/// control-flow graph; `suspendInLoopBody` answers the lexical loop question that
/// cross-checks it. Unknown shapes always yield complete=false (loud, never skipping functions); OOM
/// propagates upward. Trust layering: body-level slices hand-guarded (fits); switch internals reuse
/// upstream battle-tested iterators (unwrapSwitch/CaseIterator, isomorphic with print+Liveness);
/// cond trailing confirmed via Sema emission as an Index table (zirCondBr appends
/// instructions.items []Index; Air.zig's Ref note is loose wording), read directly as
/// Index; flat self-audit at the end (any z_yield slipping the net means incomplete,
/// guarding against walker blind spots).
const BodyTree = @This();

/// One walked body.
const BodyInfo = struct {
    owner: ?Air.Inst.Index,
    body_kind: BodyKind,
    key: BodyKey,
};

const YieldSite = struct { inst: Air.Inst.Index, body: u32, pos: u32 };

bodies: std.ArrayListUnmanaged(BodyInfo) = .empty,
/// Which body owns each instruction the body-tree walk visited, dense over the instruction range as it
/// stood when the walk started.
body_of: InstTable = .{},
yield_sites: std.ArrayListUnmanaged(YieldSite) = .empty,
/// The `z_call` sites whose payload names a cancel cleanup, in the order the walk met them. A
/// cleanup is a body like any other -- the plan gives it a label and the emission order places it
/// -- but it is entered from the site's cancel arm and from no ordinary instruction, so it is
/// tabled after the body the entry point reaches and named here rather than discovered by a
/// container.
cleanup_sites: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
complete: bool = true,
/// First downgrade a shape caused (sticky; resident for forensics). Only a reason no table can
/// contradict lives here: it is worded as a construct the program wrote.
reason: Reason = .none,
/// First failed check of the walk's own tables (sticky). Kept apart from `reason` because the two
/// choose the diagnostic family: the AIR extra table and the flat `z_yield` count are things
/// Sema wrote, so a mismatch is a compiler bug and is worded as one.
audit: Audit = .none,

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
            .yield_table => "body-tree-yield-table",
        };
    }
};

pub fn deinit(self: *BodyTree, gpa: std.mem.Allocator) void {
    self.bodies.deinit(gpa);
    self.body_of.deinit(gpa);
    self.yield_sites.deinit(gpa);
    self.cleanup_sites.deinit(gpa);
}

/// Downgrade on a shape (first cause sticky + loud).
fn downgradeShape(self: *BodyTree, reason: Reason) void {
    if (self.reason == .none) self.reason = reason;
    self.complete = false;
}

/// Downgrade on a check of the walk's own tables (first cause sticky + loud).
fn downgradeAudit(self: *BodyTree, audit: Audit) void {
    if (self.audit == .none) self.audit = audit;
    self.complete = false;
}

/// Body-level bounds guard (start+len stays inside total).
fn fits(total: usize, start: usize, len: u32) bool {
    const body_len: usize = len;
    return start <= total and body_len <= total - start;
}

/// Any suspend landing directly inside a loop body (loop structure-gate input; in-arm
// suspends - then/else/block - taken over by the existing splice, loops merely
/// their ancestors, never constituting direct-hang rejection; the walk only
/// records, never decides).
fn suspendInLoopBody(self: *const BodyTree) bool {
    for (self.yield_sites.items) |yield_site| {
        if (self.bodies.items[yield_site.body].body_kind == .loop_body) return true;
    }
    return false;
}

/// Body id of the child an instruction owns in `body_kind`, keyed by `key` when the kind carries
/// one (`BodyKey.none` for every kind that owns a single body). The scan is linear because a
/// the body tree holds one entry per body and a caller looks up a handful of them; an index would have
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

/// Whether a body the tree tabled lists this instruction: `body_of` records one entry per
/// visited member and nothing else. A Sema-era index missing here was superseded in place --
/// Sema rewrites a placeholder by overwriting its slot, leaving the instruction it built for
/// that slot unreferenced, as the `switch_dispatch` behind a `continue :label` does -- so no
/// body carries it, it is never emitted, and its operand words are not reads at runtime.
/// Callers before the emission order is recorded ask here; afterwards, `EmissionOrder.pos_of`
/// answers the same question for the same bodies, plus the lowered-try stand-ins the recording put
/// in their place.
fn hasMember(self: *const BodyTree, inst: Air.Inst.Index) bool {
    return self.body_of.contains(inst);
}

/// Register every body of one function: the main body, every child a walked body owns, and every
/// cancel cleanup (which no container references, so the entry-rooted walk alone cannot reach it).
pub fn scanBodies(
    self: *BodyTree,
    sema: *const Sema,
    func_index: InternPool.Index,
    main_body: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    try self.body_of.reset(gpa, @intCast(sema.air_instructions.len));
    try self.bodies.append(gpa, .{
        .owner = null,
        .body_kind = .main,
        .key = .none,
    });
    try self.walkBody(sema, 0, main_body, 0);
    // Table one body per cancel cleanup. The site's payload names the member range, so walking
    // the cleanup registers its own containers and gives the plan the body label and join
    // labels it needs; the emitter then lays it down through `emitBody` like any other body,
    // which is what keeps a cross-suspend read inside the cleanup ahead of the instruction that
    // reads it. The bodies are tabled after everything the entry point reaches, in the order
    // the walk met the sites (AIR creation order): a cleanup is entered from its site's cancel
    // arm, an entry domain of its own, and keeping their ids at the end keeps body numbering
    // and the emission order's node numbering independent of the representation.
    //
    // A defer body cannot hold a `z_call` (AstGen bans suspension there), so the list does not
    // grow while it is being tabled; the index form keeps that from being load-bearing.
    var site_pos: usize = 0;
    while (site_pos < self.cleanup_sites.items.len) : (site_pos += 1) {
        const site = self.cleanup_sites.items[site_pos];
        const payload = sema.air_instructions.items(.data)[@intFromEnum(site)].ty_pl.payload;
        const z_call_payload = airViewOf(sema).extraData(Air.ZCall, payload).data;
        const members = borrowBody(sema, z_call_payload.cleanup_off, z_call_payload.cleanup_len);
        try self.addBody(sema, site, .cleanup_body, .none, members.get(), 0);
    }
    // Self-audit: every flat z_yield must be tabled (slipping the net = walker blind
    // spot). Only a walk that finished can answer the count: a shape downgrade stops it
    // below the nesting cap, so the yields in the part it never reached are unvisited by
    // design, and counting them would report a table bug where the walk refused for a
    // reason the program caused.
    if (self.complete) {
        const tags = sema.air_instructions.items(.tag);
        for (tags, 0..) |tag, i| {
            if (tag != .z_yield) continue;
            const yield_inst: Air.Inst.Index = @enumFromInt(i);
            var seen = false;
            for (self.yield_sites.items) |yield_site| {
                if (yield_site.inst == yield_inst) {
                    seen = true;
                    break;
                }
            }
            if (!seen) self.downgradeAudit(.yield_table);
        }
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
        const parent = self.body_of.get(owner_inst) orelse
            abortCompilation("body tree owner is not in a walked body", .{});
        alwaysAssert(parent < body_id, "body tree ids are not parent-first", .{});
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
    const datas = sema.air_instructions.items(.data);
    const extra = sema.air_extra.items;
    const view = airViewOf(sema);
    for (body, 0..) |inst, pos| {
        self.body_of.setOnce(inst, body_id);
        const tag = tags[@intFromEnum(inst)];
        if (tag == .z_yield) try self.yield_sites.append(gpa, .{
            .inst = inst,
            .body = body_id,
            .pos = @intCast(pos),
        });
        switch (tag) {
            .block, .loop => {
                const payload = datas[@intFromEnum(inst)].ty_pl.payload;
                const block_extra = view.extraData(Air.Block, payload);
                if (!fits(extra.len, block_extra.end, block_extra.data.body_len)) {
                    self.downgradeAudit(.air_table_block);
                    continue;
                }
                const child_body = borrowBody(sema, block_extra.end, block_extra.data.body_len);
                const body_kind: BodyKind = if (tag == .loop) .loop_body else .block_body;
                try self.addBody(sema, inst, body_kind, .none, child_body.get(), nest_depth);
            },
            .cond_br => {
                const payload = datas[@intFromEnum(inst)].pl_op.payload;
                const cond_extra = view.extraData(Air.CondBr, payload);
                const then_len = cond_extra.data.then_body_len;
                const else_len = cond_extra.data.else_body_len;
                if (!fits(extra.len, cond_extra.end, then_len) or !fits(extra.len, @as(usize, cond_extra.end) + then_len, else_len)) {
                    self.downgradeAudit(.air_table_cond);
                    continue;
                }
                // trailing confirmed via emission as an Index table (not Ref); read
                // directly through a validated handle.
                const then_arm = borrowBody(sema, cond_extra.end, then_len);
                const else_arm = borrowBody(sema, cond_extra.end + then_len, else_len);
                try self.addBody(sema, inst, .then_body, .none, then_arm.get(), nest_depth);
                try self.addBody(sema, inst, .else_body, .none, else_arm.get(), nest_depth);
            },
            .@"try", .try_cold => {
                const payload = datas[@intFromEnum(inst)].pl_op.payload;
                const try_extra = view.extraData(Air.Try, payload);
                if (!fits(extra.len, try_extra.end, try_extra.data.body_len)) {
                    self.downgradeAudit(.air_table_try);
                    continue;
                }
                const child_body = borrowBody(sema, try_extra.end, try_extra.data.body_len);
                try self.addBody(sema, inst, .try_body, .none, child_body.get(), nest_depth);
            },
            .try_ptr, .try_ptr_cold => {
                const payload = datas[@intFromEnum(inst)].ty_pl.payload;
                const try_ptr_extra = view.extraData(Air.TryPtr, payload);
                if (!fits(extra.len, try_ptr_extra.end, try_ptr_extra.data.body_len)) {
                    self.downgradeAudit(.air_table_try_ptr);
                    continue;
                }
                const child_body = borrowBody(sema, try_ptr_extra.end, try_ptr_extra.data.body_len);
                try self.addBody(sema, inst, .try_body, .none, child_body.get(), nest_depth);
            },
            .switch_br, .loop_switch_br => {
                const unwrapped_switch = view.unwrapSwitch(inst);
                var case_iter = unwrapped_switch.iterateCases();
                while (case_iter.next()) |switch_case| {
                    try self.addBody(sema, inst, .case_body, .{ .case_idx = switch_case.idx }, bodyRefFromSlice(sema, switch_case.body).get(), nest_depth);
                }
                try self.addBody(sema, inst, .switch_else_body, .none, bodyRefFromSlice(sema, case_iter.elseBody()).get(), nest_depth);
            },
            .dbg_inline_block => {
                const payload = datas[@intFromEnum(inst)].ty_pl.payload;
                const inline_extra = view.extraData(Air.DbgInlineBlock, payload);
                if (!fits(extra.len, inline_extra.end, inline_extra.data.body_len)) {
                    self.downgradeAudit(.air_table_inline);
                    continue;
                }
                const child_body = borrowBody(sema, inline_extra.end, inline_extra.data.body_len);
                try self.addBody(sema, inst, .inline_body, .none, child_body.get(), nest_depth);
            },
            // The site's payload names the cancel cleanup's members. A range past the table is
            // a written-wrong payload (Sema's), so it audits instead of reading out of bounds;
            // the body itself is tabled after the entry body's walk, so the ids stay put.
            .z_call => {
                const z_call_payload = view.extraData(Air.ZCall, datas[@intFromEnum(inst)].ty_pl.payload).data;
                if (z_call_payload.cleanup_len == 0) continue;
                if (!fits(extra.len, z_call_payload.cleanup_off, z_call_payload.cleanup_len)) {
                    self.downgradeAudit(.air_table_cleanup);
                    continue;
                }
                try self.cleanup_sites.append(gpa, inst);
            },
            else => {},
        }
    }
}

/// Container nesting the pass admits below a function's main body. Shared by every walker that
/// reads or rewrites a body: a tighter cap reads the emitter's own shapes as missing and refuses
/// them, while deeper bodies refuse through the body tree's `.nesting_limit` downgrade. One nested runtime
/// construct costs two levels (its `then` and `else` bodies), so the cap admits half as many source
/// levels: 1024 admits about 512 nested `if`s, and a shape at 520 source levels is refused cleanly.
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
    /// A cancel cleanup: the members a `z_defer_cleanup` registered for one `zcall` site. Its
    /// owner is that site's `z_call` instruction, and the member range lives in the site's payload.
    cleanup_body,

    /// The container's name in a `body-walk-<name>-body` origin. Only the three container kinds
    /// reach `emitChild`; any other kind is a registration mistake, not a log value.
    pub fn containerToken(self: BodyKind) []const u8 {
        return switch (self) {
            .block_body => "block",
            .loop_body => "loop",
            .inline_body => "inline",
            else => abortCompilation("body kind {s} has no container token", .{@tagName(self)}),
        };
    }
};

/// The second identifier a body's kind may need: a switch case body is keyed by its case index.
/// Every other kind carries `.none`, so a reader that asks for the wrong key fails loud instead of
/// indexing another table with a number that happens to be in range.
const BodyKey = union(enum) {
    none,
    case_idx: u32,
};

/// Live body handle for a body id; body 0 is the main body, every other body reads
/// back through its owner. Returns a handle, never a slice: callers iterate with `cursor()` so
/// appends cannot dangle the iteration.
pub fn bodyRefById(sema: *const Sema, body_tree: *const BodyTree, body_id: u32) ?BodyRef {
    if (body_id == 0) return bodyRefFromSlice(sema, airViewOf(sema).getMainBody());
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
/// The body list comes from the body tree, not from a recursion over container payloads: a cancel
/// cleanup is a body like any other -- the plan labels it and the emitter lays it down -- but no
/// container references it, so a main-body-rooted recursion is blind to its members, and a
/// `@task()` or a labeled switch inside a `defer` was refused for exactly that reason. The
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
/// reachable by walking the cases. The iterator borrows from the view's extra snapshot, so the
/// offset handle is taken at the borrow point, before any append can move the backing store.
pub fn switchArmOf(sema: *const Sema, owner: Air.Inst.Index, case_idx: ?u32) ?BodyRef {
    const view = airViewOf(sema);
    var case_iter = view.unwrapSwitch(owner).iterateCases();
    if (case_idx) |wanted| {
        while (case_iter.next()) |switch_case| {
            if (switch_case.idx == wanted) return bodyRefFromSlice(sema, switch_case.body);
        }
        return null;
    }
    while (case_iter.next()) |_| {}
    return bodyRefFromSlice(sema, case_iter.elseBody());
}

/// Members of a tabled body, read back from its owner's payload. The dispatch mirrors
/// walkBody's registration (one place per body kind). The main body has no owner (callers
/// hold its slice themselves); null = body kind not tabled or payload not understood.
/// Returned as an offset handle: the caller reads through get, so later appends cannot
/// dangle it.
pub fn bodyRefFromOwner(sema: *const Sema, body_tree: *const BodyTree, body_id: u32) ?BodyRef {
    const info = body_tree.bodies.items[body_id];
    const owner = info.owner orelse return null;
    const datas = sema.air_instructions.items(.data);
    const view = airViewOf(sema);
    switch (info.body_kind) {
        // A cleanup's members are the ones Sema recorded for the site, in the same `air_extra`
        // shape every other body has; the site's payload names the range, so the re-point every
        // expansion does is visible here without a table to keep in step.
        .cleanup_body => return cleanupBodyOf(sema, owner),
        .block_body, .loop_body => {
            const block_extra = view.extraData(Air.Block, datas[@intFromEnum(owner)].ty_pl.payload);
            return borrowBody(sema, block_extra.end, block_extra.data.body_len);
        },
        .then_body, .else_body => {
            const cond_extra = view.extraData(Air.CondBr, datas[@intFromEnum(owner)].pl_op.payload);
            if (info.body_kind == .then_body)
                return borrowBody(sema, cond_extra.end, cond_extra.data.then_body_len);
            return borrowBody(
                sema,
                cond_extra.end + cond_extra.data.then_body_len,
                cond_extra.data.else_body_len,
            );
        },
        .try_body => {
            // try (pl_op + Try) and try_ptr (ty_pl + TryPtr) share the slot: dispatch on
            // the owner tag (closed set - both register in walkBody above). Anything else
            // is our own registration bug, fail loud (firstUnloweredTag precedent).
            const owner_tag = tagOf(sema, owner);
            if (owner_tag == .try_ptr or owner_tag == .try_ptr_cold) {
                const try_ptr_extra = view.extraData(Air.TryPtr, datas[@intFromEnum(owner)].ty_pl.payload);
                return borrowBody(sema, try_ptr_extra.end, try_ptr_extra.data.body_len);
            }
            if (owner_tag == .@"try" or owner_tag == .try_cold) {
                const try_extra = view.extraData(Air.Try, datas[@intFromEnum(owner)].pl_op.payload);
                return borrowBody(sema, try_extra.end, try_extra.data.body_len);
            }
            return abortCompilation("try_body owned by a non-try instruction", .{});
        },
        .inline_body => {
            const inline_extra = view.extraData(Air.DbgInlineBlock, datas[@intFromEnum(owner)].ty_pl.payload);
            return borrowBody(sema, inline_extra.end, inline_extra.data.body_len);
        },
        .case_body => {
            const case_idx = switch (info.key) {
                .case_idx => |case_idx| case_idx,
                else => abortCompilation("switch case body without a case index", .{}),
            };
            return switchArmOf(sema, owner, case_idx);
        },
        .switch_else_body => return switchArmOf(sema, owner, null),
        .main => return null,
    }
}

/// Members of a cancel cleanup, read from the owning site's payload. The range is re-pointed by
/// `writeCleanupBody`, so this reads it live rather than caching it: a `BodyRef` handle stays valid
/// across later appends, and every read re-checks it against the live table.
pub fn cleanupBodyOf(sema: *const Sema, owner: Air.Inst.Index) BodyRef {
    const z_call_payload = airViewOf(sema).extraData(Air.ZCall, dataOf(sema, owner).ty_pl.payload).data;
    if (z_call_payload.cleanup_len == 0) abortCompilation("cleanup body without a recorded range", .{});
    return borrowBody(sema, z_call_payload.cleanup_off, z_call_payload.cleanup_len);
}

// The failure model has two top-level classes; the payloads below them choose wording and debug
// labels, not another result class. Pin the class of every member so moving one across the split is
// a test change, not a silent reclassification. `Shape` is exhaustive over the constructs a source
// change can remove, and `Internal` over what the compiler owes for its own work: a check it reached
// (`check`), a read that did not hold (`decode`), and the unlowered evidence (`unlowered_z_inst`).
test "the failure model keeps shapes and internal failures on their own side" {
    const shapes = [_]Failure{
        .{ .shape = .nesting_limit },
        .{ .shape = .{ .instruction = .wasm_memory_size } },
        .{ .shape = .{ .spawn = .{ .frame_too_large = .{ .allocation_size = 8, .frame_size = 4, .max_size = std.math.maxInt(u32) } } } },
        .{ .shape = .{ .spawn = .{ .alignment_too_large = .{ .alignment = 65536, .max_alignment = 32768 } } } },
    };
    for (shapes) |failure| try std.testing.expectEqualStrings("shape", failure.debugTag());
    const internal = [_]Failure{
        .{ .internal = .{ .check = .{ .emitted_body = .duplicate } } },
        .{ .internal = .{ .check = .{ .emitted_body = .missed_ref } } },
        .{ .internal = .{ .check = .{ .emitted_body = .dominance } } },
        .{ .internal = .{ .check = .{ .emitted_body = .slot_align } } },
        .{ .internal = .{ .check = .{ .lowered_air = .unlowered_z_inst } } },
        .{ .internal = .{ .check = .{ .plan_audit = "plan audit" } } },
        .{ .internal = .{ .check = .{ .body_tree_audit = Audit.yield_table.token() } } },
        .{ .internal = .{ .decode = .{ .air = "body-walk-br-join" } } },
        .{ .internal = .{ .decode = .{ .callee = "callee-analysis" } } },
        .{ .internal = .{ .decode = .{ .spawn = "first-call-not-a-call" } } },
        .{ .internal = .{ .decode = .{ .drive = "drive-inst-loc" } } },
        .{ .internal = .{ .unlowered_z_inst = .arg } },
    };
    for (internal) |failure| try std.testing.expectEqualStrings("internal", failure.debugTag());
    // A failed read keeps its origin as the debug detail, so the transcript names the step that
    // could not read rather than only the member that carries it.
    try std.testing.expectEqualStrings(
        "body-walk-br-join",
        (Failure{ .internal = .{ .decode = .{ .air = "body-walk-br-join" } } }).debugDetail(),
    );
    // The two head-field limits keep their own transcript tokens: a reader can tell a size
    // refusal from an alignment refusal without decoding the wording.
    try std.testing.expectEqualStrings(
        "frame-too-large",
        (Failure{ .shape = .{ .spawn = .{ .frame_too_large = .{
            .allocation_size = 8,
            .frame_size = 4,
            .max_size = std.math.maxInt(u32),
        } } } }).debugDetail(),
    );
    try std.testing.expectEqualStrings(
        "alignment-too-large",
        (Failure{ .shape = .{ .spawn = .{ .alignment_too_large = .{
            .alignment = 65536,
            .max_alignment = 32768,
        } } } }).debugDetail(),
    );
}

// The ICE note prints the token the `self-check:` line recorded, so the two must be one string per
// invariant: a member whose token repeats another, loses the family prefix, or never reaches the
// note would leave a reader grepping a word no line contains. Pinned here rather than in a fixture
// because a program cannot make the pass reach any of them.
//
// One token is deliberately outside the `lowered-` family: `unlowered-z-inst` names an instruction
// state, and prefixing it would spell `lowered-unlowered-...`. The exception is pinned rather than
// assumed, so a later rename has to decide it again.
test "every lowered AIR invariant has its own family token" {
    const violations = comptime std.enums.values(Failure.Internal.Check.LoweredAirViolation);
    var tokens: [violations.len][]const u8 = undefined;
    var count: usize = 0;
    for (violations) |violation| {
        const token = violation.token();
        if (violation == .unlowered_z_inst) {
            try std.testing.expectEqualStrings("unlowered-z-inst", token);
        } else {
            try std.testing.expect(std.mem.startsWith(u8, token, "lowered-"));
        }
        try std.testing.expect(std.mem.indexOfScalar(u8, token, '_') == null);
        try std.testing.expectEqualStrings(
            token,
            (Failure{ .internal = .{ .check = .{ .lowered_air = violation } } }).debugDetail(),
        );
        for (tokens[0..count]) |seen| try std.testing.expect(!std.mem.eql(u8, seen, token));
        tokens[count] = token;
        count += 1;
    }
    // The eight refusals of `checkLoweredAir`/`checkEmitOrder`.
    try std.testing.expectEqual(@as(usize, 8), count);
}

// The commit gate's verdicts reach the user through the same token the `failure:` line records:
// `emittedBodyFailure` logs `token()`, `reportInternalFailure` prints it in the ICE note, and
// `debugDetail()` carries it into the failure transcript. Pinning the set keeps a member from
// being added with a spelling no line contains.
test "every emitted-body verdict has its own family token" {
    const violations = comptime std.enums.values(Failure.Internal.Check.EmittedBodyViolation);
    var tokens: [violations.len][]const u8 = undefined;
    var count: usize = 0;
    for (violations) |violation| {
        const token = violation.token();
        try std.testing.expect(std.mem.startsWith(u8, token, "emit-verify-"));
        try std.testing.expect(std.mem.indexOfScalar(u8, token, '_') == null);
        try std.testing.expectEqualStrings(
            token,
            (Failure{ .internal = .{ .check = .{ .emitted_body = violation } } }).debugDetail(),
        );
        for (tokens[0..count]) |seen| try std.testing.expect(!std.mem.eql(u8, seen, token));
        tokens[count] = token;
        count += 1;
    }
    // The six verdicts of the emission-stage checks.
    try std.testing.expectEqual(@as(usize, 6), count);
}

// The hint bags are one layout rule shared by this writer, `Air.UnwrappedSwitch` and the front
// end's writer: a wrong count moves every word that follows it, so the point where a second bag
// starts has to be a stated number. The corpus's widest switch does not reach it;
// `tests/zfn-branch-hint.zig` carries the end-to-end pin on the packed bits themselves.
test "switch hint bags hold ten prongs and cover the else prong" {
    try std.testing.expectEqual(@as(u32, 1), Air.SwitchBr.hintBagCount(0));
    try std.testing.expectEqual(@as(u32, 1), Air.SwitchBr.hintBagCount(9));
    try std.testing.expectEqual(@as(u32, 2), Air.SwitchBr.hintBagCount(10));
    try std.testing.expectEqual(@as(u32, 2), Air.SwitchBr.hintBagCount(19));
    try std.testing.expectEqual(@as(u32, 3), Air.SwitchBr.hintBagCount(20));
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
    // The six AIR extra table ranges the walk reads back, plus the flat `z_yield` count.
    try std.testing.expectEqual(@as(usize, 7), count);
}
