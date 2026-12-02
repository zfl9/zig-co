//! Tag classification in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");

/// Tag sets of the flat emitter's body layout. Each set is written once, here, and the pass asks
/// its question through a named predicate, so a tag that belongs to two sets -- or a set that
/// quietly loses a member -- is decided in one place instead of drifting apart at the call sites.
/// The comptime audit below turns both mistakes into build errors, and a tag `Air.Inst.Tag` gains
/// on an upstream merge stops the build until it is placed in the set it belongs to.
pub const count: usize = 221;

// Audit tables are indexed by tag value and sized from the enum itself, so a count mismatch still
// reaches the dedicated check at the end of the comptime block instead of an out-of-bounds error.
const tag_slot_count = @typeInfo(Air.Inst.Tag).@"enum".fields.len;

/// Tags that own a child body and a join position.
const body_container_tags = [_]Air.Inst.Tag{
    .block,     .loop,           .cond_br,          .@"try", .try_cold, .try_ptr, .try_ptr_cold,
    .switch_br, .loop_switch_br, .dbg_inline_block,
};

/// Tags where a drive ends: the pc dispatch re-enters the body after one. The plan gives each a
/// continuation label and a dense ordinal, the emission order records the same instructions in its
/// own list, and the graph cuts its segments there; all three read this one set, so a suspend tag
/// added to two of them fails the build instead of silently leaving the third with an older
/// control flow.
const suspend_point = [_]Air.Inst.Tag{ .z_yield, .z_call };

/// Tags the flat emitter does not keep in a register, besides the containers. Each group below
/// answers with its own mechanism; a tag that turns up in none of them is a decision nobody made.
const non_register = [_]Air.Inst.Tag{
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
    .z_task,
    .z_spawn,
    .z_resume,
    .z_cancel,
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
/// Outside this set, `arg` and `ret_ptr` also emit nothing, but their own arms skip them for
/// different reasons.
const emits_nothing = [_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr, .dbg_arg_inline };

/// Tags whose operand the emitter never reads, because it lays down no instruction for them.
/// `dbg_arg_inline` stays out on purpose: the walk does read the value it names, and keeping that
/// read counted is the conservative side of the delivery rules.
const reads_nothing = [_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr };

/// Tags whose record is laid down although it defines no value: a line, a column, nothing else.
/// This is not the whole of "laid down without a value" -- `z_yield`, the terminators and `repeat`
/// define nothing either -- but it is the group whose `emitBody` arm asserts membership here, so
/// the set names that group rather than classifying every value-less tag.
const kept_void = [_]Air.Inst.Tag{ .dbg_stmt, .dbg_empty_stmt };

/// Mirrors of the two hard-coded debug-record arms in `Emitter.emitBody`. Naming them makes the
/// comptime pin below an auditable table: `check-tag-placement.py` keeps each mirror equal to the
/// set its arm must classify.
const no_op_debug_arm = [_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr, .dbg_arg_inline };

const kept_void_debug_arm = [_]Air.Inst.Tag{ .dbg_stmt, .dbg_empty_stmt };

fn contains(comptime set: []const Air.Inst.Tag, tag: Air.Inst.Tag) bool {
    inline for (set) |member| {
        if (tag == member) return true;
    }
    return false;
}

/// Fail the build when a set repeats a tag. Sets used only as a superset or as a disjoint side
/// otherwise have their duplicates erased by `contains`, so they need this check explicitly.
/// The slot table keeps the audit linear: nested `inline for` over the larger sets exceeds the
/// compiler's comptime backwards-branch budget.
fn assertUnique(comptime name: []const u8, comptime set: []const Air.Inst.Tag) void {
    var seen: [tag_slot_count]bool = @splat(false);
    for (set) |member| {
        const slot = @intFromEnum(member);
        if (seen[slot]) @compileError("tag set " ++ name ++ " repeats " ++ @tagName(member));
        seen[slot] = true;
    }
}

/// Fail the build when a `subset` member is missing from `superset`, naming both sets.
fn assertSubset(
    comptime subset_name: []const u8,
    comptime subset: []const Air.Inst.Tag,
    comptime superset_name: []const u8,
    comptime superset: []const Air.Inst.Tag,
) void {
    assertUnique(subset_name, subset);
    var present: [tag_slot_count]bool = @splat(false);
    for (superset) |member| present[@intFromEnum(member)] = true;
    for (subset) |member| {
        if (!present[@intFromEnum(member)]) {
            @compileError("tag set " ++ subset_name ++ " is missing " ++ @tagName(member) ++
                " from " ++ superset_name);
        }
    }
}

/// Fail the build when a tag is named by both sets: the two questions want one answer each.
fn assertDisjoint(
    comptime left_name: []const u8,
    comptime left: []const Air.Inst.Tag,
    comptime right_name: []const u8,
    comptime right: []const Air.Inst.Tag,
) void {
    var present: [tag_slot_count]bool = @splat(false);
    for (left) |member| present[@intFromEnum(member)] = true;
    for (right) |member| {
        if (present[@intFromEnum(member)]) {
            @compileError("tag sets " ++ left_name ++ " and " ++ right_name ++
                " overlap on " ++ @tagName(member));
        }
    }
}

comptime {
    // The sets answer different questions, so their relationships are the claim: containers are
    // never also a laid-down value, and everything with no code in it is outside the register
    // values by construction.
    assertUnique("body_container_tags", &body_container_tags);
    assertUnique("non_register", &non_register);
    assertDisjoint("body_container_tags", &body_container_tags, "non_register", &non_register);
    assertSubset("suspend_point", &suspend_point, "non_register", &non_register);
    assertSubset("reads_nothing", &reads_nothing, "emits_nothing", &emits_nothing);
    assertSubset("emits_nothing", &emits_nothing, "non_register", &non_register);
    assertSubset("kept_void", &kept_void, "non_register", &non_register);
    // A record the walk lays down and a record it emits nothing for cannot be the same tag: the
    // first claims the body holds it, the second claims nothing of it reaches the body.
    assertDisjoint("kept_void", &kept_void, "emits_nothing", &emits_nothing);
    // The two debug-record arms in `emitBody` restate these memberships. Checking them here rather
    // than in the arm is the difference between a build failure and nothing at all: the arm would be
    // comparing a comptime constant against tags it already names, and a ReleaseFast compiler drops
    // the assertion. The mirrors are audited by `check-tag-placement.py`, so dropping one from this
    // block cannot silently take the build failure away.
    for (no_op_debug_arm) |tag| {
        if (!emitsNothing(tag)) {
            @compileError(@tagName(tag) ++ " must stay in emits_nothing: the emission drops it");
        }
    }
    for (kept_void_debug_arm) |tag| {
        if (!contains(&kept_void, tag)) {
            @compileError(@tagName(tag) ++ " must stay in kept_void: the emission lays it down");
        }
    }
    // `dbg_arg_inline` emits nothing, yet its operand is still read, so it must stay out of the
    // no-read set. Folding it in would silently stop a read the delivery rules count on.
    if (contains(&reads_nothing, .dbg_arg_inline)) {
        @compileError("reads_nothing must not hold dbg_arg_inline: the walk reads the value it names");
    }
    if (@typeInfo(Air.Inst.Tag).@"enum".fields.len != count) {
        @compileError(std.fmt.comptimePrint(
            "Air.Inst.Tag now holds {d} tags, {d} when the tag sets were written; place the new tag",
            .{ @typeInfo(Air.Inst.Tag).@"enum".fields.len, count },
        ));
    }
}

/// True for the tags that own a child body and a join position. Mirrors BodyTree's walk
/// registration, so a container the body tree tabled always gets a join label.
pub fn isBodyContainer(tag: Air.Inst.Tag) bool {
    return contains(&body_container_tags, tag);
}

/// True for a tag that can be the definition side of a cross-suspend value: everything outside
/// `container` and `non_register`.
///
/// The test is a subtraction because most of the enum produces a value, and `count` fails the
/// build when upstream adds a tag, so a new one cannot fall into this answer unnoticed. Side-effect
/// tags that define nothing (`store`, the memory and atomic stores, `prefetch`) are in this class
/// too. Nothing names their result, so the user index answers "no use" and no slot is planned; if
/// one ever did, the emitted-body walk would refuse the body rather than let a read cross a suspend point
/// without a definition. They are not listed above because a set there earns its place by making a
/// decision explicit.
pub fn isRegisterValue(tag: Air.Inst.Tag) bool {
    if (isBodyContainer(tag)) return false;
    return !contains(&non_register, tag);
}

/// True for the tags where a drive ends. The plan, the emission order and the graph each keep their
/// own list of these, and each asks here rather than enumerating the tags again: a tag the three
/// disagree on would cut a segment where no resume follows, which no later check can see.
pub fn isSuspendPoint(tag: Air.Inst.Tag) bool {
    return contains(&suspend_point, tag);
}

/// True for the tags the body walk lays no instruction down for: the flattening erases the record, so
/// nothing about it reaches the emitted body. The slot and load sites ask this one -- a dropped record
/// consumes no slot and no load. `dbg_arg_inline` is a member here but not in `readsNothing`; the two
/// questions differ, and that function's note says how.
pub fn emitsNothing(tag: Air.Inst.Tag) bool {
    return contains(&emits_nothing, tag);
}

/// True for the tags the emitter never reads the operand of, although the walk still indexes the record
/// as a user of the value it names. The call-result delivery policy asks this (`collectCallResults`):
/// it decides whether another consumer competes with a direct delivery, and counting a dropped record
/// as a competitor is the conservative answer there. The slot and load sites ask `emitsNothing`
/// instead, because a record the emitter drops consumes neither.
pub fn readsNothing(tag: Air.Inst.Tag) bool {
    return contains(&reads_nothing, tag);
}
