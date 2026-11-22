//! Failure reports and unlowered diagnostics in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Failure reports and unlowered diagnostics
// ==== Failure reports and unlowered diagnostics ====
const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");

const BodyTree = @import("./BodyTree.zig");
const FailureChannel = @import("./FailureChannel.zig");
const Failure = FailureChannel.Failure;
const abortCompilation = FailureChannel.abortCompilation;

/// The two lines every internal failure opens with: the compiler-failed wording and the note that says
/// the program is not at fault. Neither line names the case -- the caller adds one note naming the
/// check or the unlowered instruction, because a failure that names itself in the opening line and one
/// that names itself in a note are read (and grepped) differently.
fn beginInternalError(sema: *Sema, fn_src: Zcu.LazySrcLoc) Zcu.SemaError!*Zcu.ErrorMsg {
    const msg = try sema.errMsg(
        fn_src,
        "z lowering pass: internal compiler error",
        .{},
    );
    try sema.errNote(fn_src, msg, "this is a compiler bug, not a problem with the program", .{});
    return msg;
}

/// Report a failure at the function's source. `first_failure` is the first failure the lowering
/// recorded (the body boundary's `FailureSink.first`, read here under this name because no owner
/// says which failure is meant); `unlowered_tag` is the evidence a plain function left behind when
/// no failure was recorded. At least one must supply the report; a recorded failure wins, because an unlowered
/// instruction is fallback evidence and cannot explain why the body failed. A report with neither is
/// a contract break, not a user error.
///
/// The shape and internal families never share wording: a shape names the construct the user wrote,
/// while an internal check says the compiler failed and keeps its check name in a note where the
/// teeth gate still finds it.
pub fn reportFailure(
    sema: *Sema,
    fn_src: Zcu.LazySrcLoc,
    first_failure: ?Failure,
    unlowered_tag: ?Air.Inst.Tag,
) Zcu.SemaError {
    const failure: Failure = if (first_failure) |known| known else .{
        .internal = .{ .unlowered_z_inst = unlowered_tag orelse
            abortCompilation("failure report without a recorded failure or an unlowered instruction", .{}) },
    };
    const err_msg = switch (failure) {
        .shape => |shape| try reportShapeFailure(sema, fn_src, shape),
        .internal => |internal| try reportInternalFailure(sema, fn_src, internal),
    };
    return sema.failWithOwnedErrorMsg(null, err_msg);
}

/// Word a shape failure. The construct is the subject: naming the untouched z instruction would
/// point the user away from the instruction the walk could not rewrite, and an origin name is a
/// place in the pass rather than a fact about the program. An internal step never reaches here: its
/// origin cannot be worded as a construct, which is why it is not in `Shape`.
fn reportShapeFailure(
    sema: *Sema,
    fn_src: Zcu.LazySrcLoc,
    shape: Failure.Shape,
) Zcu.SemaError!*Zcu.ErrorMsg {
    return switch (shape) {
        .nesting_limit => sema.errMsg(
            fn_src,
            "z lowering pass could not lower this zfn: control-flow nesting deeper than {d} levels is not supported",
            .{BodyTree.max_body_nesting},
        ),
        .instruction => |tag| sema.errMsg(
            fn_src,
            "z lowering pass could not lower this function: {s}",
            .{walkUnsupportedWording(tag)},
        ),
        .spawn => |limit| switch (limit) {
            .frame_too_large => |info| sema.errMsg(
                fn_src,
                "z lowering pass could not lower this @spawn: the task head plus root frame needs " ++
                    "{d} bytes (root frame {d}), but the task head stores the allocation size " ++
                    "in a u32 (maximum {d})",
                .{ info.allocation_size, info.frame_size, info.max_size },
            ),
            .alignment_too_large => |info| sema.errMsg(
                fn_src,
                "z lowering pass could not lower this @spawn: the allocation needs {d}-byte alignment; " ++
                    "the task head's alloc_align field is a u16, whose largest power-of-two alignment " ++
                    "is {d} bytes",
                .{ info.alignment, info.max_alignment },
            ),
        },
    };
}

/// Word an internal failure. The case names itself in a note; the body is the pass's own artifact,
/// so the opening line says the compiler failed rather than pointing at a program shape.
fn reportInternalFailure(
    sema: *Sema,
    fn_src: Zcu.LazySrcLoc,
    internal: Failure.Internal,
) Zcu.SemaError!*Zcu.ErrorMsg {
    const msg = try beginInternalError(sema, fn_src);
    switch (internal) {
        .check => |check| switch (check) {
            .emitted_body => |violation| try sema.errNote(
                fn_src,
                msg,
                "the emitted body failed `{s}`",
                .{violation.token()},
            ),
            .lowered_air => |violation| try sema.errNote(
                fn_src,
                msg,
                "the lowered AIR failed `{s}`",
                .{violation.token()},
            ),
            .plan_audit => |reason| try sema.errNote(
                fn_src,
                msg,
                "the plan audit could not account for this body: {s}",
                .{reason},
            ),
            .body_tree_audit => |token| try sema.errNote(
                fn_src,
                msg,
                "the body tree audit failed `{s}`",
                .{token},
            ),
        },
        // A failed read names what it could not read; the token alone is a place in the pass.
        .decode => |decode| try reportDecodeNote(sema, fn_src, msg, decode),
        // A z instruction nothing expanded: the pass's own bookkeeping is the only thing missing, so
        // the tag names what survived. A note, not the opening line, because the same opening must
        // read correctly for a plain function and for a zfn -- the side exit runs for both.
        .unlowered_z_inst => |unlowered_tag| try sema.errNote(
            fn_src,
            msg,
            "`{s}` was not expanded",
            .{@tagName(unlowered_tag)},
        ),
    }
    return msg;
}

/// Word a failed read: what it could not read, then the step that refused. Both halves are needed --
/// the origin names a place in the pass, and the note says which of the pass's reads failed there.
fn reportDecodeNote(
    sema: *Sema,
    fn_src: Zcu.LazySrcLoc,
    msg: *Zcu.ErrorMsg,
    decode: Failure.Internal.Decode,
) Zcu.SemaError!void {
    const subject = decode.subject();
    try sema.errNote(fn_src, msg, "could not read {s} (`{s}`)", .{ subject, decode.detail() });
}

/// Count the unlowered z instructions the exit check reports -- the tags `Air.isZFrontendTag` names,
/// which are also the ones the success-path assert rejects and the backend's backstop reports.
///
/// `z_task` counts too. It is value-shaped, but nothing lowers it on the way out: the emitter
/// rewrites it, and the backend reports an unlowered instruction instead of guessing, so a body that
/// keeps one is as unlowered as a body that keeps any other frontend tag. Excluding it would hide
/// exactly the instruction the assert is about to reject; naming it first would blame a prologue
/// artifact instead of the z instruction that failed, which is why the count covers all six while
/// `firstUnlowered` prefers a frontend instruction other than `z_task`.
/// The inserted `z_label`/`z_br`/`z_cond_br` are the ones that do not count: they are what the pass
/// leaves *for* codegen.
pub fn countUnlowered(tags: []const Air.Inst.Tag) usize {
    var count: usize = 0;
    for (tags) |tag| {
        if (Air.isZFrontendTag(tag)) count += 1;
    }
    return count;
}

/// First unlowered z instruction for the error report, over the same predicate as `countUnlowered`
/// (so a non-zero count always names a tag; the `orelse` at the call site is a tripwire against a
/// future second scan drifting away). `z_task` is named only when nothing else is left: it is a
/// prologue artifact the emitter rewrites, and `@task()` usually stands earlier in the body than the
/// z instruction that failed, so naming it first would blame the wrong construct.
pub fn firstUnlowered(tags: []const Air.Inst.Tag) ?Air.Inst.Tag {
    var task_only: ?Air.Inst.Tag = null;
    for (tags) |tag| {
        if (!Air.isZFrontendTag(tag)) continue;
        switch (tag) {
            .z_task => {
                if (task_only == null) task_only = tag;
            },
            else => return tag,
        }
    }
    return task_only;
}

/// Wording for a tag the operand walk does not model and the pass acknowledges as unsupported in a
/// zfn body, for the refusal the rewrite walks report. The labels below are the decision record: the
/// walk lockstep gate requires them to equal its acknowledged unsupported set, so covering one of
/// these tags later, or leaving a new one unmodeled, stops the gate until the wording is revisited.
/// Every other tag reaching this function is a coverage miss in the walk, not a shape a program
/// wrote, so it fails loudly here instead of inventing wording; the body-walk refusals that can name
/// an unlowered tag are `.decode.air`. The text is the whole primary message for a `shape.instruction`
/// refusal, not a secondary `errNote`.
fn walkUnsupportedWording(tag: Air.Inst.Tag) []const u8 {
    // The target is not the constraint: Sema admits these instructions only on the target that owns
    // them, and the body walk then refuses them anyway, because a zfn body is emitted by this pass
    // and the pass has no lowering for them. Saying "only available on the wasm target" here would
    // name a target the compilation is already using, so the note names the body instead.
    return switch (tag) {
        .wasm_memory_size => "a zfn body cannot use `@wasmMemorySize`",
        .work_group_id, .work_group_size, .work_item_id => "a zfn body cannot use a work-group builtin (`@workGroupId`, `@workGroupSize` or `@workItemId`)",
        else => abortCompilation("operand walk has no arm for {s} and no unsupported-tag wording", .{@tagName(tag)}),
    };
}

// The reporter has to see what the success-path assert rejects: `z_task` is value-shaped, but
// nothing lowers it on the way out, so a scan that stopped at the five source-spelled z instructions
// would leave a kept `z_task` unnamed. The inserted labels are the mirror case -- they are what the
// pass leaves for codegen, so counting them would make every lowered body look unlowered. When a
// prologue artifact and an expandable z instruction both survive, the expandable one is the subject.
test "the unlowered report counts and names every z instruction, and leaves the inserted labels alone" {
    const tags = [_]Air.Inst.Tag{ .arg, .z_task, .z_label, .ret, .z_call };
    try std.testing.expectEqual(@as(usize, 2), countUnlowered(&tags));
    try std.testing.expectEqual(Air.Inst.Tag.z_call, firstUnlowered(&tags).?);
    const prologue_only = [_]Air.Inst.Tag{ .arg, .z_task };
    try std.testing.expectEqual(Air.Inst.Tag.z_task, firstUnlowered(&prologue_only).?);
    try std.testing.expectEqual(null, firstUnlowered(&[_]Air.Inst.Tag{ .arg, .z_label, .z_cond_br }));
}

// The unlowered question has one answer, asked from three places (this file's reporter, its success-path
// assert, and the backend's backstop). The fork's tags have to land in exactly one of the two
// classes, so a new z instruction cannot be quietly counted as already lowered. Both counts are
// pinned too: moving a tag from one class to the other is a decision, not a detail.
test "the frontend-tag predicate splits the fork's tags into exactly the frontend and the inserted" {
    var frontend_tags: usize = 0;
    var inserted_count: usize = 0;
    for (std.enums.values(Air.Inst.Tag)) |tag| {
        if (!std.mem.startsWith(u8, @tagName(tag), "z_")) continue;
        const is_frontend_tag = Air.isZFrontendTag(tag);
        try std.testing.expect(is_frontend_tag != Air.isZInsertedTag(tag));
        if (is_frontend_tag) frontend_tags += 1 else inserted_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 6), frontend_tags);
    try std.testing.expectEqual(@as(usize, 3), inserted_count);
}
