//! Flat plan in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const BodyTree = @import("./BodyTree.zig");
const LoweredTry = @import("./LoweredTry.zig");
const Operands = @import("./Operands.zig");
const TagSets = @import("./TagSets.zig");
const abortCompilation = @import("./FailureChannel.zig").abortCompilation;

/// Flat plan of one lowered zfn body: labels, resume coordinates and the plan-era audit record.
///
/// Labels are names, not positions. Body entries start at label 0, every container owns a join
/// label, and every suspend point owns a continuation label that the pc's dense dispatch already
/// addresses; body and join labels stay internal static branch targets. The scan in `build` follows
/// body-tree order, not emission order, and nothing here depends on the two matching.
///
/// Every field below describes the body as it stood when `build` ran, so a rebuild after spawn
/// expansion replaces them together: `suspend_ordinal_of` and `pc_ty` turn a continuation into a
/// compact resume value, `loop_body_of` keeps body provenance, and `missed_refs` records the operand
/// walk's blind spots in the AIR that scan read. Try provenance is the exception: `lowered_try_of`
/// is owned by the session and adopted here, so it survives a rebuild without a caller moving it.
const FlatPlan = @This();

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
/// One past the highest plan label issued; plan labels are dense over [0, label_count). The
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
// --- Lowered-try provenance ---
/// The stand-ins a lowered try was given, keyed by the try instruction. `LoweredTry` owns the
/// table type and its producer; the session preserves it across resets because it resets the plan.
lowered_try_of: LoweredTry.Table = .empty,
// --- Audit ---
/// Per-instruction record: the payload names a reference the operand walk does not report, so that
/// instruction's operand list is short and a verification built on the walk cannot be trusted.
/// `build` scans the AIR as it stands for these records, so the slice covers every instruction that
/// existed when the plan was built: the Sema-era body on the first build, and the expansion's own
/// appends as well on a rebuild, because the scan sizes itself against the live instruction count.
/// Only instructions appended *after* the plan (`AirWriter`'s emission material) lie past the end,
/// and a consumer's `inst_idx < missed_refs.len` half is that exemption, not a bounds check. It is
/// sound by construction rather than by accident, because those instructions are built by
/// `AirWriter`, which lays down each tag's canonical payload -- so a miss there could only be a
/// writer bug, the one class of miss this tripwire cannot cover.
missed_refs: []?Operands.MissedRef = &.{},

/// Number of structural labels the emitter reserves directly above the plan range.
const reserved_label_count: u32 = 3;

/// Label marking a normally completed drive.
pub fn doneLabel(plan: *const FlatPlan) u32 {
    return plan.label_count;
}

/// Label marking a suspended drive.
pub fn yieldLabel(plan: *const FlatPlan) u32 {
    return plan.label_count + 1;
}

/// Label an out-of-range entry-dispatch index lands on.
pub fn missLabel(plan: *const FlatPlan) u32 {
    return plan.label_count + 2;
}

/// First label id available to site-local emitter blocks and synthetic block-parameter heads.
/// Materialized synthetic block parameters claim this range first; `Emitter.next_label` starts
/// past them (`BlockParams.firstFreeLabel`).
pub fn localLabelStart(plan: *const FlatPlan) u32 {
    return plan.label_count + reserved_label_count;
}

pub fn deinit(self: *FlatPlan, gpa: std.mem.Allocator) void {
    gpa.free(self.missed_refs);
    self.body_label_of.deinit(gpa);
    self.continuation_label_of.deinit(gpa);
    self.join_label_of.deinit(gpa);
    self.loop_body_of.deinit(gpa);
    self.suspend_points.deinit(gpa);
    self.suspend_ordinal_of.deinit(gpa);
    self.lowered_try_of.deinit(gpa);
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

/// Assign labels and suspend-point ordinals by scanning the body tree in body id order, then record
/// the operand walk's blind spots in the same AIR. The scan is deterministic but it is not emission
/// order, and the plan does not need it to be: a label is a unique name handed to the emitter, never
/// a position, and what the rest of the pass consumes is the count -- the plan's own labels are
/// dense over [0, label_count), and the ids above them are structural, so nothing may assume the
/// plan's range and the body's range are the same. The three reserved ids are `done`, `yield` and
/// the entry dispatch's miss arm (`doneLabel`/`yieldLabel`/`missLabel`). Synthetic block-parameter
/// labels materialized by `BlockParams` then take ids from `localLabelStart`, and the emitter's
/// site-local blocks start at `BlockParams.firstFreeLabel` (a cancel guard, a yielded edge, a
/// loop-switch void head, a continuation).
///
/// `lowered_try_of` is the stand-in provenance the session owns: empty on the first build, and
/// preserved across the reset that follows a spawn expansion, where the stand-ins are already in
/// the AIR. The plan adopts it before the last fallible step, so exactly one owner holds the table
/// on every path: the session field before adoption, the local plan after it.
pub fn build(
    sema: *const Sema,
    body_tree: *const BodyTree,
    lowered_try_of: *LoweredTry.Table,
) Zcu.SemaError!FlatPlan {
    const gpa = sema.gpa;
    var plan: FlatPlan = .{};
    errdefer plan.deinit(gpa);
    const tags = sema.air_instructions.items(.tag);
    for (body_tree.bodies.items, 0..) |body_info, body_id| {
        // One label per body. Body 0 keeps the pc base, so the labels may start where the cursor
        // does. A loop body also names its own entry as the target of the `repeat` at its tail.
        try plan.body_label_of.append(gpa, plan.label_count);
        plan.label_count += 1;
        if (body_info.body_kind == .loop_body) {
            // A loop body is registered by the container that owns it (`BodyTree.addBody`), so a
            // `.loop_body` without one means the two tables disagree and the back edge it is the
            // target of would dangle.
            const owner = body_info.owner orelse abortCompilation(
                "loop body without an owner body container: body={d}",
                .{body_id},
            );
            try plan.loop_body_of.put(gpa, owner, @intCast(body_id));
        }
        // One label per member that branches to a name: a join for every container, a continuation
        // for every suspend point. Reading the members through the body-by-id handle makes an
        // unreadable body an ICE here, which is where the invariant holds -- a plan that skipped it
        // would ship a site table missing every member it holds. No appends happen in this walk, so
        // the borrowed member slices stay stable.
        var member_cursor = BodyTree.tabledBodyRef(sema, body_tree, @intCast(body_id)).cursor();
        while (member_cursor.next()) |inst| {
            const tag = tags[@intFromEnum(inst)];
            if (TagSets.isBodyContainer(tag)) {
                try plan.join_label_of.put(gpa, inst, plan.label_count);
                plan.label_count += 1;
            }
            if (!TagSets.isSuspendPoint(tag)) continue;
            try plan.suspend_points.append(gpa, inst);
            try plan.suspend_ordinal_of.put(gpa, inst, @intCast(plan.suspend_points.items.len - 1));
            try plan.continuation_label_of.put(gpa, inst, plan.label_count);
            plan.label_count += 1;
        }
    }
    plan.lowered_try_of = lowered_try_of.*;
    lowered_try_of.* = .empty;
    plan.pc_ty = pcSlotType(plan.suspend_points.items.len);
    plan.missed_refs = try Operands.scanMissedRefs(sema, gpa);
    return plan;
}

test "pc slot type widens at 256 and 65536 suspend points" {
    try std.testing.expectEqual(Type.fromInterned(.u8_type), pcSlotType(0));
    try std.testing.expectEqual(Type.fromInterned(.u8_type), pcSlotType(255));
    try std.testing.expectEqual(Type.fromInterned(.u16_type), pcSlotType(256));
    try std.testing.expectEqual(Type.fromInterned(.u16_type), pcSlotType(65535));
    try std.testing.expectEqual(Type.fromInterned(.u32_type), pcSlotType(65536));
}
