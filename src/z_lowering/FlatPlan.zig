//! Flat plan in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Flat plan
// ==== Flat plan ====
const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const BodyTree = @import("./BodyTree.zig");
const airViewOf = @import("./air_view.zig").airViewOf;
const bodyRefFromOwner = @import("./BodyTree.zig").bodyRefFromOwner;
const isContainerTag = @import("./TagSets.zig").isContainerTag;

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
const FlatPlan = @This();
body_label: std.ArrayListUnmanaged(u32) = .empty,
cont_label: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Suspend points (`z_yield` and `z_call`) in the deterministic scan order `build` uses: body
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

/// Slot type for the program counter of a lowered zfn with `suspend_point_count` suspend points. The pc holds a
/// dense index -- zero for the entry, one past a suspend ordinal for a resume -- so its largest value is the
/// suspend point count itself, and a narrow slot both shrinks the frame and lets the layout pack whatever
/// follows closer.
fn pcSlotType(suspend_point_count: usize) Type {
    if (suspend_point_count <= std.math.maxInt(u8)) return Type.fromInterned(.u8_type);
    if (suspend_point_count <= std.math.maxInt(u16)) return Type.fromInterned(.u16_type);
    return Type.fromInterned(.u32_type);
}

/// Assign labels and suspend-point ordinals by scanning the body tree in body id order. The scan is
/// deterministic but it is not emission order, and the plan does not need it to be: a label is a
/// unique name handed to the emitter, never a position, and what the rest of the pass consumes is
/// the count -- labels dense over [0, label_count) with none spare, because the emitter reserves
/// the three labels directly above `label_count` for its done, yield and next blocks.
pub fn build(
    sema: *const Sema,
    body_tree: *const BodyTree,
) Zcu.SemaError!FlatPlan {
    const gpa = sema.gpa;
    var plan = FlatPlan{};
    errdefer plan.deinit(gpa);
    const tags = sema.air_instructions.items(.tag);
    for (body_tree.bodies.items, 0..) |body_info, body_id| {
        // The entry body keeps the pc base (label 0); every other body takes a fresh label.
        try plan.body_label.append(gpa, if (body_id == 0) 0 else plan.label_count);
        if (body_id != 0) plan.label_count += 1;
        if (body_info.body_kind == .loop_body) {
            if (body_info.owner) |owner| try plan.loop_body_of.put(gpa, owner, @intCast(body_id));
        }
        // The main body carries no owner, so its members come from the view directly; every
        // other body reads back through its owner's payload. No appends happen in this walk,
        // so the borrowed slices stay stable. A body whose members cannot be read back is a
        // body-tree registration bug: this loop has no failure channel, so it skips, and
        // `checkPlan` rejects any plan built this way rather than shipping an incomplete site
        // table.
        const members = if (body_id == 0)
            airViewOf(sema).getMainBody()
        else
            (bodyRefFromOwner(sema, body_tree, @intCast(body_id)) orelse continue).get();
        for (members) |inst| {
            const tag = tags[@intFromEnum(inst)];
            if (isContainerTag(tag)) {
                try plan.after_label.put(gpa, inst, plan.label_count);
                plan.label_count += 1;
            }
            if (tag != .z_yield and tag != .z_call) continue;
            try plan.suspend_points.append(gpa, inst);
            try plan.suspend_ordinal.put(gpa, inst, @intCast(plan.suspend_points.items.len - 1));
            try plan.cont_label.put(gpa, inst, plan.label_count);
            plan.label_count += 1;
        }
    }
    plan.pc_ty = pcSlotType(plan.suspend_points.items.len);
    return plan;
}

test "pc slot type narrows to the widest rank the dispatch has to address" {
    try std.testing.expectEqual(Type.fromInterned(.u8_type), pcSlotType(0));
    try std.testing.expectEqual(Type.fromInterned(.u8_type), pcSlotType(255));
    try std.testing.expectEqual(Type.fromInterned(.u16_type), pcSlotType(256));
    try std.testing.expectEqual(Type.fromInterned(.u16_type), pcSlotType(65535));
    try std.testing.expectEqual(Type.fromInterned(.u32_type), pcSlotType(65536));
}
