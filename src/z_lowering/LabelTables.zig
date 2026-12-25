//! Label tables in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const BodyTree = @import("./BodyTree.zig");
const TagSets = @import("./TagSets.zig");
const abortCompilation = @import("./FailureChannel.zig").abortCompilation;

/// Labels and suspend coordinates for one lowered zfn body.
///
/// Labels are names, not positions. Body entries start at label 0, every container owns a join
/// label, and every suspend point owns a continuation label that the pc's dense dispatch already
/// addresses; body and join labels stay internal static branch targets. The scan in `build` follows
/// body-tree order, not emission order, and nothing here depends on the two matching.
///
/// Every field describes the body as it stood when `build` ran, so a rebuild after spawn expansion
/// replaces them together. Try provenance and the operand-walk audit live on the plan container, not
/// here: they are not label tables.
const LabelTables = @This();

// --- Label tables ---
/// Entry label of each body, indexed by body id: an array where the label tables below are maps
/// because the body list is dense and the instruction range is not.
body_label_of: std.ArrayListUnmanaged(u32) = .empty,
/// Continuation label of every suspend point: the block a resume re-enters through the pc dispatch,
/// and the `z_br` target of a yield's park path.
continuation_label_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Join label of every container. Three container kinds branch to it or fall through into it: a
/// `br` targeting its block, and a block, loop, inline block or lowered try handing control back
/// from its own body. `cond_br` and both switch tags are numbered the same way and must carry an
/// entry, because `checkPlan` asks for the owner of every child body -- but the emitter lays their
/// arms down with the *caller's* join, so no branch targets theirs. Both facts are load-bearing:
/// without the entry the audit rejects the plan, and branching to it instead of the caller's join
/// would leave the arms' continuation behind.
join_label_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Body id of a `loop`'s body, the target a `repeat` jumps back to (continue).
loop_body_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// One past the highest label issued; labels are dense over [0, label_count). The
/// emitter reserves three more structural labels above this range: `done` at `label_count`,
/// `yield` at `label_count + 1`, and the entry dispatch's miss arm at `label_count + 2`.
label_count: u32 = 0,
// --- Suspend coordinates ---
/// Suspend points (`z_yield` and `z_call`) in the deterministic scan order `build` uses: body 0's
/// whole member list, then each tabled body's members in id order. That is not emission order -- a
/// member following a container is laid down after that container's body yet is scanned before it
/// -- and nothing here needs it to be: the ordinal is a dense name, and the pc store and the
/// dispatch case are both derived from this one list, so the pair agrees whichever order the list
/// is in. Emission order lives in `EmissionOrder`.
suspend_points: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Zero-based position of a suspend point inside `suspend_points`. The pc records one more than
/// this, because the entry dispatch lists the entry label first and every continuation after it in
/// suspend-point order: a resume stores `suspend_ordinal_of` plus one, the case index whose target
/// is the continuation. A dense index rather than an address, so resuming needs neither a label
/// address nor an indirect branch.
suspend_ordinal_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Frame slot type of the program counter, wide enough for the largest ordinal. A dense index only
/// needs the width its values ask for, so the pc of a function with few enough suspend points fits
/// in a byte where a byte offset would have taken four. Derived, never decided: `build` writes it
/// from `suspend_points.items.len` through `pcSlotType`, and every other reader takes it as is.
pc_ty: Type = Type.fromInterned(.u32_type),

/// Number of structural labels the emitter reserves directly above the label range.
const reserved_label_count: u32 = 3;

/// Label marking a normally completed drive.
pub fn doneLabel(label_tables: *const LabelTables) u32 {
    return label_tables.label_count;
}

/// Label marking a suspended drive.
pub fn yieldLabel(label_tables: *const LabelTables) u32 {
    return label_tables.label_count + 1;
}

/// Label an out-of-range entry-dispatch index lands on.
pub fn missLabel(label_tables: *const LabelTables) u32 {
    return label_tables.label_count + 2;
}

/// First label id available to site-local emitter blocks and synthetic block-parameter heads.
/// Materialized synthetic block parameters claim this range first; `Emitter.next_label` starts
/// past them (`BlockParams.firstFreeLabel`).
pub fn localLabelStart(label_tables: *const LabelTables) u32 {
    return label_tables.label_count + reserved_label_count;
}

pub fn deinit(self: *LabelTables, gpa: std.mem.Allocator) void {
    self.body_label_of.deinit(gpa);
    self.continuation_label_of.deinit(gpa);
    self.join_label_of.deinit(gpa);
    self.loop_body_of.deinit(gpa);
    self.suspend_points.deinit(gpa);
    self.suspend_ordinal_of.deinit(gpa);
}

/// Entry label of a body id; the table is dense over bodies.
pub fn bodyLabel(self: *const LabelTables, body_id: u32) u32 {
    return self.body_label_of.items[body_id];
}

/// Number of bodies the label scan gave an entry label.
pub fn bodyLabelCount(self: *const LabelTables) usize {
    return self.body_label_of.items.len;
}

/// Continuation label of a suspend point, if it was tabled.
pub fn continuationLabel(self: *const LabelTables, inst: Air.Inst.Index) ?u32 {
    return self.continuation_label_of.get(inst);
}

/// Dense suspend ordinal of a suspend point, if it was tabled.
pub fn suspendOrdinal(self: *const LabelTables, inst: Air.Inst.Index) ?u32 {
    return self.suspend_ordinal_of.get(inst);
}

/// Join label of a container, if it was tabled.
pub fn joinLabel(self: *const LabelTables, inst: Air.Inst.Index) ?u32 {
    return self.join_label_of.get(inst);
}

/// Body id of a `loop`'s body, if it was tabled.
pub fn loopBody(self: *const LabelTables, loop_inst: Air.Inst.Index) ?u32 {
    return self.loop_body_of.get(loop_inst);
}

/// Suspend points in the deterministic scan order labels were assigned in.
pub fn suspendPoints(self: *const LabelTables) []const Air.Inst.Index {
    return self.suspend_points.items;
}

/// Check the label tables' own invariants: every suspend point has one continuation label and an
/// ordinal in scan order, and `label_count` equals the labels issued to bodies, container joins
/// and suspend points. Null = the tables agree with themselves; callers keep the cross-owner
/// checks against the body tree, branches and yield sites.
pub fn audit(self: *const LabelTables) ?[]const u8 {
    const suspend_point_count = self.suspend_points.items.len;
    if (self.continuation_label_of.count() != suspend_point_count) return "continuation label count mismatch";
    if (self.suspend_ordinal_of.count() != suspend_point_count) return "continuation ordinal count mismatch";
    for (self.suspend_points.items, 0..) |suspend_point, suspend_ordinal| {
        // The count check above only balances totals, so each suspend point is checked for both keys
        // it needs downstream. The pc store and the dispatch case both derive from the ordinal, so
        // an ordinal that drifts from the suspend-point order would send a resume to the wrong
        // continuation, and the dispatch reads its label straight out of the map.
        if (!self.continuation_label_of.contains(suspend_point)) return "suspend point without a continuation label";
        if ((self.suspend_ordinal_of.get(suspend_point) orelse return "missing continuation ordinal") != @as(u32, @intCast(suspend_ordinal))) {
            return "continuation ordinal does not follow the suspend-point order";
        }
    }
    if (self.label_count != self.body_label_of.items.len + self.join_label_of.count() + suspend_point_count) {
        return "label cursor does not match the issued labels";
    }
    return null;
}

/// Slot type for the program counter of a lowered zfn with `suspend_point_count` suspend points. The
/// pc holds a dense index -- zero for the entry, one past a suspend ordinal for a resume -- so its
/// largest value is the suspend point count itself, and a narrow slot both shrinks the frame and
/// lets the layout pack whatever follows closer.
fn pcSlotType(suspend_point_count: usize) Type {
    if (suspend_point_count <= std.math.maxInt(u8)) return Type.fromInterned(.u8_type);
    if (suspend_point_count <= std.math.maxInt(u16)) return Type.fromInterned(.u16_type);
    return Type.fromInterned(.u32_type);
}

/// Assign labels and suspend-point ordinals by scanning the body tree in body id order. The scan is
/// deterministic but it is not emission order, and the labels do not need it to be: a label is a
/// unique name handed to the emitter, never a position, and what the rest of the pass consumes is
/// the count -- the labels are dense over [0, label_count), and the ids above them are structural,
/// so nothing may assume the label range and the body's range are the same. The three reserved ids
/// are `done`, `yield` and the entry dispatch's miss arm (`doneLabel`/`yieldLabel`/`missLabel`).
/// Synthetic block-parameter labels materialized by `BlockParams` then take ids from
/// `localLabelStart`, and the emitter's site-local blocks start at `BlockParams.firstFreeLabel` (a
/// cancel guard, a yielded edge, a loop-switch void head, a continuation).
pub fn build(sema: *const Sema, body_tree: *const BodyTree) Zcu.SemaError!LabelTables {
    const gpa = sema.gpa;
    var label_tables: LabelTables = .{};
    errdefer label_tables.deinit(gpa);
    const tags = sema.air_instructions.items(.tag);
    for (body_tree.bodyInfos(), 0..) |body_info, body_id| {
        // One label per body. Body 0 keeps the pc base, so the labels may start where the cursor
        // does. A loop body also names its own entry as the target of the `repeat` at its tail.
        try label_tables.body_label_of.append(gpa, label_tables.label_count);
        label_tables.label_count += 1;
        if (body_info.body_kind == .loop_body) {
            // A loop body is registered by the container that owns it (`BodyTree.addBody`), so a
            // `.loop_body` without one means the two tables disagree and the back edge it is the
            // target of would dangle.
            const owner = body_info.owner orelse abortCompilation(
                "loop body without an owner body container: body={d}",
                .{body_id},
            );
            try label_tables.loop_body_of.put(gpa, owner, @intCast(body_id));
        }
        // One label per member that branches to a name: a join for every container, a continuation
        // for every suspend point. Reading the members through the body-by-id handle makes an
        // unreadable body an ICE here, which is where the invariant holds -- a build that skipped it
        // would ship a site table missing every member it holds. No appends happen in this walk, so
        // the borrowed member slices stay stable.
        var member_cursor = BodyTree.tabledBodyRef(sema, body_tree, @intCast(body_id)).cursor();
        while (member_cursor.next()) |inst| {
            const tag = tags[@intFromEnum(inst)];
            if (TagSets.isBodyContainer(tag)) {
                try label_tables.join_label_of.put(gpa, inst, label_tables.label_count);
                label_tables.label_count += 1;
            }
            if (!TagSets.isSuspendPoint(tag)) continue;
            try label_tables.suspend_points.append(gpa, inst);
            try label_tables.suspend_ordinal_of.put(gpa, inst, @intCast(label_tables.suspend_points.items.len - 1));
            try label_tables.continuation_label_of.put(gpa, inst, label_tables.label_count);
            label_tables.label_count += 1;
        }
    }
    label_tables.pc_ty = pcSlotType(label_tables.suspend_points.items.len);
    return label_tables;
}

test "pc slot type widens at 256 and 65536 suspend points" {
    try std.testing.expectEqual(Type.fromInterned(.u8_type), pcSlotType(0));
    try std.testing.expectEqual(Type.fromInterned(.u8_type), pcSlotType(255));
    try std.testing.expectEqual(Type.fromInterned(.u16_type), pcSlotType(256));
    try std.testing.expectEqual(Type.fromInterned(.u16_type), pcSlotType(65535));
    try std.testing.expectEqual(Type.fromInterned(.u32_type), pcSlotType(65536));
}
