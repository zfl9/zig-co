//! Flat plan in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Flat plan
// ==== Flat plan ====
const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirView = @import("./AirView.zig");
const BodyTree = @import("./BodyTree.zig");
const Operands = @import("./Operands.zig");
const TagSets = @import("./TagSets.zig");

/// Flat plan of one lowered zfn body: labels, resume coordinates and the plan-era audit record.
///
/// Labels are names, not positions. Body entries start at label 0, every container owns a join
/// label, and every suspend point owns a continuation label that the pc's dense dispatch already
/// addresses; body and join labels stay internal static branch targets. The scan in `build` follows
/// body-tree order, not emission order, and nothing here depends on the two matching.
///
/// The rest travels with the same rebuild epoch: `suspend_ordinal` and `pc_ty` turn a continuation
/// into a compact resume value, `loop_body_of` and `lowered_try_of` keep body and try provenance,
/// `missed_refs` records the operand walk's blind spots in the AIR this plan describes, and
/// `audit_reason` names a body the scan could not read back.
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
/// Why this scan could not read back a tabled body. The label for that body was already issued,
/// so numbering stays total; without this field a caller could mistake the result for a complete
/// plan. `checkPlan` reports it before asking any other audit question.
audit_reason: ?[]const u8 = null,
/// Per-instruction flag: the payload names a reference the operand walk does not report, so that
/// instruction's operand list is short and a verification built on the walk cannot be trusted.
/// `build` scans the plan-era AIR once for these flags; later appends lie past the end of the slice.
/// A consumer's `inst_idx < missed_refs.len` half is that exemption, not a bounds check. It is sound
/// by construction rather than by accident -- appended instructions are built by `AirWriter`, which
/// lays down each tag's canonical payload -- so a miss there could only be a writer bug, the one
/// class of miss this tripwire cannot cover.
missed_refs: []bool = &.{},

/// The two halves the flat path puts in a try's place: a flag that says whether the operand
/// holds an error, and the payload read the value consumers follow. The try instruction itself
/// stays untouched so the body tree can still find the error path it owns.
pub const LoweredTry = struct {
    flag: Air.Inst.Index,
    payload: Air.Inst.Index,
};

pub fn deinit(self: *FlatPlan, gpa: std.mem.Allocator) void {
    gpa.free(self.missed_refs);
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

/// Assign labels and suspend-point ordinals by scanning the body tree in body id order, then record
/// the operand walk's blind spots in the same AIR. The scan is deterministic but it is not emission
/// order, and the plan does not need it to be: a label is a unique name handed to the emitter, never
/// a position, and what the rest of the pass consumes is the count -- labels dense over
/// [0, label_count) with none spare, because the emitter reserves the three labels directly above
/// `label_count` for its done, yield and next blocks.
///
/// `carried_tries` is the lowered-try provenance of a plan rebuilt after spawn expansion: those
/// stand-ins are already in the AIR, so the caller moves the table here instead of rediscovering it.
/// Ownership transfers before any later fallible step, so both a returned plan and an `errdefer`
/// release exactly one copy.
pub fn build(
    sema: *const Sema,
    body_tree: *const BodyTree,
    carried_tries: ?*std.AutoHashMapUnmanaged(Air.Inst.Index, LoweredTry),
) Zcu.SemaError!FlatPlan {
    const gpa = sema.gpa;
    var plan: FlatPlan = .{};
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
        // body-tree registration bug: label numbering stays total and `audit_reason` carries the
        // gap to the caller, which refuses the plan instead of shipping an incomplete site table.
        const members = if (body_id == 0)
            AirView.of(sema).getMainBody()
        else if (BodyTree.bodyRefFromOwner(sema, body_tree, @intCast(body_id))) |body_ref|
            body_ref.get()
        else {
            plan.audit_reason = "tabled body without readable members";
            continue;
        };
        for (members) |inst| {
            const tag = tags[@intFromEnum(inst)];
            if (TagSets.isContainer(tag)) {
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
    if (carried_tries) |carried| {
        plan.lowered_try_of = carried.*;
        carried.* = .empty;
    }
    plan.pc_ty = pcSlotType(plan.suspend_points.items.len);
    plan.missed_refs = try Operands.scanMissedRefs(sema, gpa);
    return plan;
}

test "pc slot type narrows to the widest rank the dispatch has to address" {
    try std.testing.expectEqual(Type.fromInterned(.u8_type), pcSlotType(0));
    try std.testing.expectEqual(Type.fromInterned(.u8_type), pcSlotType(255));
    try std.testing.expectEqual(Type.fromInterned(.u16_type), pcSlotType(256));
    try std.testing.expectEqual(Type.fromInterned(.u16_type), pcSlotType(65535));
    try std.testing.expectEqual(Type.fromInterned(.u32_type), pcSlotType(65536));
}
