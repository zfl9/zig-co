//! Tag classification in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");

/// Tag sets of the flat emitter's body layout. Each set is written once, here, and the pass asks
/// its question through a named predicate, so a tag that belongs to two sets -- or a set that
/// quietly loses a member -- is decided in one place instead of drifting apart at the call sites.
/// The comptime audit below turns both mistakes into build errors, and a tag `Air.Inst.Tag` gains
/// on an upstream merge stops the build until it is placed in the set it belongs to.
pub const count: usize = 223;

/// Audit tables are indexed by tag value and sized from the enum itself, so a count mismatch still
/// reaches the dedicated check at the end of the comptime block instead of an out-of-bounds error.
const tag_slot_count = @typeInfo(Air.Inst.Tag).@"enum".fields.len;

/// Tags that own a child body and a join position.
const body_container = [_]Air.Inst.Tag{
    .block,          .loop,             .cond_br,      .@"try",
    .try_cold,       .try_ptr,          .try_ptr_cold, .switch_br,
    .loop_switch_br, .dbg_inline_block,
};

/// Source body containers whose join result materializes as a block-parameter `z_label(T)`:
/// structured blocks and inlined debug blocks. A loop's result is always `noreturn`, so it never
/// materializes a join; control-flow-only containers (`cond_br`, the `try` family, switches) carry
/// no source join value. Runtime-bit loop-switch heads and stack-parameter merges are synthetic
/// block parameters registered by `BlockParams` outside this source-tag set.
const block_param_container = [_]Air.Inst.Tag{ .block, .dbg_inline_block };

/// Tags that own a child body, with or without a join position. `z_call` owns its cancel cleanup
/// but no ordinary join: the cleanup is a terminal child entered from the cancel arm, so it must
/// not join `body_container` (join allocation and the source-control audit stay there). The body
/// walks, the locator and the emitter's descent read this set instead.
const body_host = [_]Air.Inst.Tag{
    .block,          .loop,             .cond_br,      .@"try",
    .try_cold,       .try_ptr,          .try_ptr_cold, .switch_br,
    .loop_switch_br, .dbg_inline_block, .z_call,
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
    .dbg_param_ptr,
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

/// Tags whose operand the emitter never reads, because the record is only metadata: a debug
/// record is not a value read. This is the question the slot, load and spill walks ask. The set
/// includes `dbg_arg_inline` even though its operand is walked: it is still not a placement read.
const debug_record = [_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr, .dbg_param_ptr, .dbg_arg_inline };

/// Tags the body walk lays no instruction down for: an inlined call's parameter record belongs to a
/// scope the flat walk never enters. The other debug records are laid down (see
/// `emitted_debug_record`); outside this set, `arg` and `ret_ptr` also emit nothing, but their own
/// arms skip them for different reasons.
const emits_nothing = [_]Air.Inst.Tag{.dbg_arg_inline};

/// Debug records the body walk lays down as metadata. They produce no runtime instruction and no
/// load; membership here is what lets the emitter keep them without turning them into reads.
const emitted_debug_record = [_]Air.Inst.Tag{ .dbg_var_ptr, .dbg_var_val, .dbg_param_ptr };

/// Tags whose operand the emitter never reads for a delivery decision, although the walk still
/// indexes the record as a user of the value it names. `dbg_arg_inline` stays out on purpose: the
/// walk reads the value it names, and keeping that read counted is the conservative side of the
/// delivery rules.
const reads_nothing = [_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr, .dbg_param_ptr };

/// Tags whose record is laid down although it defines no value: a line, a column, nothing else.
/// This is not the whole of "laid down without a value" -- `z_yield`, the terminators and `repeat`
/// define nothing either -- but it is the group whose `emitBody` arm asserts membership here, so
/// the set names that group rather than classifying every value-less tag.
const kept_void = [_]Air.Inst.Tag{ .dbg_stmt, .dbg_empty_stmt };

/// Mirrors of the debug-record arms in `Emitter.emitBody`. Naming them makes the comptime pin
/// below an auditable table: `check-tag-placement.py` keeps each mirror equal to the set its arm
/// must classify.
const no_op_debug_arm = [_]Air.Inst.Tag{.dbg_arg_inline};

const kept_void_debug_arm = [_]Air.Inst.Tag{ .dbg_stmt, .dbg_empty_stmt };

const emitted_debug_arm = [_]Air.Inst.Tag{ .dbg_var_ptr, .dbg_var_val, .dbg_param_ptr };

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
    assertUnique("body_container", &body_container);
    assertUnique("block_param_container", &block_param_container);
    assertUnique("non_register", &non_register);
    assertUnique("body_host", &body_host);
    // `kept_void_debug_arm` is the one mirror no `assertSubset` names, so its own uniqueness has
    // no other check. A repeat here would let the mirror agree with its table by accident.
    assertUnique("kept_void_debug_arm", &kept_void_debug_arm);
    assertDisjoint("body_container", &body_container, "non_register", &non_register);
    assertSubset("body_container", &body_container, "body_host", &body_host);
    assertSubset("block_param_container", &block_param_container, "body_container", &body_container);
    // `body_host` adds exactly `z_call` to the containers. Anything else would either smuggle a
    // join-less tag into the container set above or leave a host out of the walk that must reach it.
    for (body_host) |tag| {
        if (tag != .z_call and !contains(&body_container, tag)) {
            @compileError(@tagName(tag) ++ " is in body_host but is neither a container nor z_call");
        }
    }
    assertSubset("suspend_point", &suspend_point, "non_register", &non_register);
    assertSubset("reads_nothing", &reads_nothing, "debug_record", &debug_record);
    assertSubset("debug_record", &debug_record, "non_register", &non_register);
    assertSubset("emitted_debug_record", &emitted_debug_record, "non_register", &non_register);
    assertSubset("emits_nothing", &emits_nothing, "non_register", &non_register);
    assertSubset("kept_void", &kept_void, "non_register", &non_register);
    assertSubset("no_op_debug_arm", &no_op_debug_arm, "emits_nothing", &emits_nothing);
    assertSubset("emitted_debug_arm", &emitted_debug_arm, "emitted_debug_record", &emitted_debug_record);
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
    for (emitted_debug_arm) |tag| {
        if (!isEmittedDebugRecord(tag)) {
            @compileError(@tagName(tag) ++ " must stay in emitted_debug_record: the emission keeps it");
        }
    }
    // `dbg_arg_inline` emits nothing, yet its operand is still read, so it must stay out of the
    // no-read set. Folding it in would silently stop a read the delivery rules count on.
    if (contains(&reads_nothing, .dbg_arg_inline)) {
        @compileError("reads_nothing must not hold dbg_arg_inline: the walk reads the value it names");
    }
    if (contains(&emits_nothing, .dbg_var_ptr) or contains(&emits_nothing, .dbg_var_val) or
        contains(&emits_nothing, .dbg_param_ptr))
    {
        @compileError("emits_nothing must not hold an emitted debug record");
    }
    // Every tag the switch predicate names must already own a child body. A switch-like tag that
    // forgets the container set would pass the arm walks and fail the body tree instead, which is
    // the quiet order of those two failures.
    for (@typeInfo(Air.Inst.Tag).@"enum".fields) |field| {
        const tag: Air.Inst.Tag = @field(Air.Inst.Tag, field.name);
        if (isSwitchTag(tag) and !isBodyContainer(tag)) {
            @compileError("switch tag " ++ field.name ++ " is not a body container");
        }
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
    return contains(&body_container, tag);
}

/// True for the source containers whose join result materializes as a block parameter.
pub fn isBlockParamContainer(tag: Air.Inst.Tag) bool {
    return contains(&block_param_container, tag);
}

/// True for the two switch instructions whose arms are variable-width case records rather than
/// fixed child slots. `body_container` also holds both; this predicate answers the narrower
/// question every arm-expanding walk asks. The `else` is the rule for every other tag, so a new
/// switch-like tag has to be added here or it will not be expanded as one.
pub fn isSwitchTag(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .switch_br, .loop_switch_br => true,
        else => false,
    };
}

/// True for the tags whose target is a body index rather than an operand: `br` and
/// `switch_dispatch` name the container control leaves for, `repeat` names the loop it re-enters.
/// The operand walk cannot see them -- the field holds an index, not a ref -- so an order check
/// compares the target against the body set itself. Keeping the set here lets `isSourceControl`
/// name the group once instead of repeating its members.
pub fn isStructuralRefTag(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .br, .repeat, .switch_dispatch => true,
        else => false,
    };
}

/// True for a source control-flow tag: a body container, or a branch/jump the emitter rewrites
/// before a body is laid down. The body the pass lays down carries none of these -- its control
/// flow is the label graph -- so the boundary assert can reject every one by name. The body
/// `Air.Legalize` builds afterwards, at the codegen boundary, may hold them: its `expand_*`
/// features rewrite one instruction into a nested source body (the LLVM backend's
/// `int_from_float_safe` does), and that body follows the upstream rules rather than this one.
pub fn isSourceControl(tag: Air.Inst.Tag) bool {
    return isBodyContainer(tag) or isStructuralRefTag(tag);
}

/// True for the terminator tags a lowered flat body may end a block with: the three inserted
/// jumps, the shared exit pair's native `ret`, and the two no-successor exits. The emitter's
/// explicit-fallthrough contract makes every flat block end with one of these; source control is
/// refused before the shape check, and `checkExitPair` refuses the source return spellings.
pub fn isFlatTerminator(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .z_br, .z_cond_br, .z_switch_br, .ret, .trap, .unreach => true,
        else => false,
    };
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
/// nothing about it reaches the emitted body. Only the inlined-parameter record is still dropped; the
/// emitted debug records are metadata and keep their position.
fn emitsNothing(tag: Air.Inst.Tag) bool {
    return contains(&emits_nothing, tag);
}

/// True for a debug record, whether it is laid down or dropped. The placement walks ask this one: a
/// record names a value but consumes no slot and no load, so it must not compete with real readers.
pub fn isDebugRecord(tag: Air.Inst.Tag) bool {
    return contains(&debug_record, tag);
}

/// True for a body member that lays no runtime instruction down on any path. The delivery
/// admission asks this while walking the member chain after a call site: the parameter record and
/// the return-location marker are skipped by the emitter, and every debug record is metadata or
/// dropped, so none of them can stand between a call and its direct reader.
pub fn laysNoRuntimeInstruction(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .arg, .ret_ptr, .dbg_stmt, .dbg_empty_stmt => true,
        else => isDebugRecord(tag) or emitsNothing(tag),
    };
}

/// True for a debug record the emitter lays down. The emitter asks this to keep the record; the
/// placement walks ask `isDebugRecord`.
fn isEmittedDebugRecord(tag: Air.Inst.Tag) bool {
    return contains(&emitted_debug_record, tag);
}

/// True for the tags the emitter never reads the operand of for a delivery decision, although the walk
/// still indexes the record as a user of the value it names. The call-result placement policy asks
/// this (`collectCallResults`): it decides whether another consumer competes with caller-result
/// delegation or a slot read, and counting a dropped record as a competitor is the conservative
/// answer there. `dbg_arg_inline` stays out for the same reason it stays out of `reads_nothing`.
pub fn readsNothing(tag: Air.Inst.Tag) bool {
    return contains(&reads_nothing, tag);
}

test "records that lay no runtime instruction down are the markers and debug records" {
    try std.testing.expect(laysNoRuntimeInstruction(.arg));
    try std.testing.expect(laysNoRuntimeInstruction(.ret_ptr));
    try std.testing.expect(laysNoRuntimeInstruction(.dbg_stmt));
    try std.testing.expect(laysNoRuntimeInstruction(.dbg_empty_stmt));
    try std.testing.expect(laysNoRuntimeInstruction(.dbg_var_val));
    try std.testing.expect(laysNoRuntimeInstruction(.dbg_arg_inline));
    try std.testing.expect(!laysNoRuntimeInstruction(.store));
    try std.testing.expect(!laysNoRuntimeInstruction(.ret));
    try std.testing.expect(!laysNoRuntimeInstruction(.z_call));
}

test "block-param containers are the source containers that materialize joins" {
    try std.testing.expect(isBlockParamContainer(.block));
    try std.testing.expect(isBlockParamContainer(.dbg_inline_block));
    try std.testing.expect(!isBlockParamContainer(.loop));
    try std.testing.expect(!isBlockParamContainer(.cond_br));
    try std.testing.expect(!isBlockParamContainer(.@"try"));
    try std.testing.expect(!isBlockParamContainer(.switch_br));
    try std.testing.expect(!isBlockParamContainer(.loop_switch_br));
}

test "source control names the tags the emitter rewrites" {
    try std.testing.expect(isSourceControl(.block));
    try std.testing.expect(isSourceControl(.loop));
    try std.testing.expect(isSourceControl(.cond_br));
    try std.testing.expect(isSourceControl(.switch_br));
    try std.testing.expect(isSourceControl(.loop_switch_br));
    try std.testing.expect(isSourceControl(.br));
    try std.testing.expect(isSourceControl(.repeat));
    try std.testing.expect(isSourceControl(.switch_dispatch));
    try std.testing.expect(!isSourceControl(.z_label));
    try std.testing.expect(!isSourceControl(.z_br));
    try std.testing.expect(!isSourceControl(.z_cond_br));
    try std.testing.expect(!isSourceControl(.z_switch_br));
    try std.testing.expect(!isSourceControl(.ret));
    try std.testing.expect(!isSourceControl(.unreach));
}
