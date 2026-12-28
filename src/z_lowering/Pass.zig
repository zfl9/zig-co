//! Pass entry in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirChecks = @import("./AirChecks.zig");
const Diagnostics = @import("./Diagnostics.zig");
const Session = @import("./Session.zig");
const FailureChannel = @import("./FailureChannel.zig");
const TaskDrive = @import("./TaskDrive.zig");
const TaskSpawn = @import("./TaskSpawn.zig");
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const log = FailureChannel.log;

/// State of this call's body: the tag counts the entry scan read, and whether the zfn layout path
/// committed. A body may carry none of the counted tags (every z construct sat in a branch Sema
/// pruned) and still exit cleanly.
const FnLoweringRecord = struct {
    z_yield_count: u32 = 0,
    z_call_count: u32 = 0,
    z_task_count: u32 = 0,
    z_spawn_count: u32 = 0,
    z_resume_count: u32 = 0,
    z_cancel_count: u32 = 0,
    /// The zfn body was laid down and proved clean: frame registered, no live z instruction
    /// left. Ordinary functions leave this false because they have no zfn frame to commit; their
    /// success is carried by the absence of a recorded failure and surviving frontend tags.
    is_zfn_lowered: bool = false,
};

/// The exit decision in one place. A recorded failure is authoritative: a zfn rollback can restore
/// a body with no frontend z instruction left, so tag presence alone would lose the reason. A
/// surviving frontend z instruction is reportable unless a successful zfn lowering owns the body:
/// `AirChecks.checkLoweredAir` already proved its reachable bodies clean, so a leftover there is an
/// unreachable orphan the backend never visits. Ordinary bodies never orphan, and their expansions
/// keep a refused instruction in place; reporting on the recorded failure also covers a future
/// rewrite that removes it.
const ExitVerdict = struct {
    needs_report: bool,
    has_live_unlowered_tag: bool,
};

fn exitVerdict(
    is_zfn_lowered: bool,
    unlowered_count: usize,
    has_failure: bool,
) ExitVerdict {
    const live_z_unlowered = unlowered_count != 0 and !is_zfn_lowered;
    return .{
        .needs_report = has_failure or live_z_unlowered,
        .has_live_unlowered_tag = live_z_unlowered,
    };
}

/// Lower one function body, ordinary or zfn. The exit reports a recorded failure or a live unlowered
/// frontend z instruction at the function source: a fresh Sema error when no earlier analysis error
/// is recorded, otherwise a debug line and a transitive failure, so an already-failing compilation
/// gets no second diagnostic. The backend z instruction arms stay as the anti-miscompile backstop
/// only.
pub fn lowerFnBody(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
    fn_src: Zcu.LazySrcLoc,
) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const func = zcu.funcInfo(func_index);
    const is_zfn = Type.fromInterned(func.ty).isZFn(zcu);

    // Every zfn body is laid down against the zfn ABI the context type defines: head field order,
    // result slot, and the `init`/`on_finish` signatures the pass calls without re-reading them. Sema
    // validates both signatures and publishes that type wherever a task is created, driven,
    // suspended, or observed, and a zfn body only exists once something drove or spawned it, so
    // assert it was published before a body is lowered. Presence only here: the identity is compared
    // at the two places that spell the shape out (the terminal hook and the spawn head's ctx field),
    // because deriving the type from the task type's field table does not work on every path (an
    // inferred-error-set spawn re-enters body analysis while that instantiation is still being
    // resolved).
    if (is_zfn and zcu.z_ctx_ty == .none) {
        abortCompilation("zfn body lowered before Sema validated its context type", .{});
    }

    var z_inst_count: u32 = 0;
    var record: FnLoweringRecord = .{};

    // `sema.air_instructions` holds this body alone: `Sema.analyzeBody` hands the tables over to its
    // caller and empties them on return, so scanning the whole table is scanning the body. That is
    // what makes the per-body counters and the mixed-construct check below correct; the premise
    // lives in a different file, which is why it is stated here rather than assumed.
    for (sema.air_instructions.items(.tag)) |tag| {
        // An ordinary body may never carry these (`Air.isZFnOnlyTag`): AstGen admits them in a zfn body
        // alone, zfn cannot be inline so inlining cannot carry them along, and z instructions are
        // banned in comptime blocks. Violation = Sema-side bug, so it is asserted on the AIR the
        // pass receives: nothing between that source-level gate and here re-checks the enclosing
        // function.
        if (Air.isZFnOnlyTag(tag))
            alwaysAssert(is_zfn, "z instruction outside a zfn body: {s}", .{@tagName(tag)});

        // The total follows the one frontend-tag predicate; the per-tag counters below only name
        // the debug fields and the construct-specific dispatch guards.
        if (Air.isZFrontendTag(tag))
            z_inst_count += 1;

        switch (tag) {
            .z_yield => record.z_yield_count += 1,
            .z_call => record.z_call_count += 1,
            .z_task => record.z_task_count += 1,
            .z_spawn => record.z_spawn_count += 1,
            .z_resume => record.z_resume_count += 1,
            .z_cancel => record.z_cancel_count += 1,
            else => {},
        }
    }

    // Fast path: an ordinary body with no frontend z tag is untouched by this pass. Nothing
    // below can change it (there is no expansion to run), the second scan would find nothing to
    // report, and the ordinary-body exit check covers the expansion boundary rather than pristine
    // Sema AIR: no expansion means no inserted z tag and no member-index rewrite to audit, so the
    // body returns to Sema unchanged. The scan above still checked every tag for the zfn-only
    // assertion first. A zfn body never takes this exit even when all its z constructs were pruned:
    // Session must publish its frame and layout.
    if (!is_zfn and z_inst_count == 0) return;

    log.debug("z-inst-counts: func={d} is_zfn={} z_insts={d} z_yield={d} z_call={d} z_task={d} z_spawn={d} z_resume={d} z_cancel={d}", .{
        @intFromEnum(func_index), is_zfn,                z_inst_count,
        record.z_yield_count,     record.z_call_count,   record.z_task_count,
        record.z_spawn_count,     record.z_resume_count, record.z_cancel_count,
    });

    // The front end bans a body that mixes a source-level zcall with @yield. A @spawn is not a
    // source zcall (AstGen's `has_call` tracks only `zcall`), and its first drive is an ordinary
    // `.call`, so the AIR's `.z_call` tags are exactly the calls the ban is about. Seeing one next
    // to a yield here means the two layers disagree about a program the compiler built itself, so
    // it crashes instead of picking a lowering for a shape the semantics do not define.
    if (record.z_yield_count > 0 and record.z_call_count > 0) {
        abortCompilation("zfn body holds both a source zcall and @yield (the front end admits one or the other)", .{});
    }

    // The body's failure ledger. The expansions, the plan walk and the emitter record their
    // refusals into it and return `error.ZLoweringFail`; `first` wins because several sites can
    // refuse before this boundary runs, and a recorded failure alone is enough to reject the body.
    var sink: FailureChannel.FailureSink = .{};

    // The z instructions are expanded before the body is laid down. An ordinary function expands both
    // families here, in place: drive and spawn share no z instruction, the rewrites are append-only
    // (value and index references stay stable), and each inner loop consumes one z instruction per
    // round, so the order is not a dependency and they converge with no cap. A z instruction that
    // cannot be expanded stays in the AIR, and its recorded failure reaches the exit check even if
    // a later rewrite removes the instruction.
    //
    // A zfn body expands its drives inside `Session.runPipeline`, under the snapshot that
    // `Session.init` captures for the whole body: a drive refusal restores the rewrite, and the
    // frame, plan and emission that follow are covered by the same snapshot, so no half-expanded
    // body leaks. Its spawn sites stay inside the zfn lowering, between layout and emission: a site sizes the spawned task's
    // allocation from the target frame and types its prologue from it, so it can only run once
    // every frame it reads is published -- its own (a worker spawning its own type) and its
    // partner's (a mutual pair, where each member publishes before expanding). The Pass therefore
    // expands only ordinary bodies here; a zfn body's drives and spawns are both part of its
    // transaction.
    //
    // The zfn lowering registers the frame type and lays the body down with its prologue, entry
    // dispatch and terminal tail, which is also where `@task()` becomes a read of the hidden task
    // parameter -- an ABI fact only this step knows. It runs for every zfn body whatever the AIR
    // holds, including one whose z constructs all sat in branches Sema pruned: the front end judges
    // the source form and this step judges the AIR, so neither sees the other's fact. Without that
    // rule the shape would fall through every route: not lowered, it would register no frame type
    // and fail later as whatever touched it first, as a generic spawn refusal pointing away from
    // the declaration that is actually misshapen. The emitter carries a body with no call site (a
    // spawn-only zfn is one), so the shape is admitted rather than refused.
    if (is_zfn) {
        // The session owns the body's snapshot: `Session.init` opens it before runPipeline's drive
        // expansion and `Session.deinit` releases it after the lowered-air check, so a refusal
        // restores the drive rewrite and everything after it, and drops the publication. The Pass
        // only records whether this zfn body was laid down; it never rolls a zfn back here.
        const expansion_counts: Session.ExpansionCounts = .{
            .drive_count = record.z_resume_count + record.z_cancel_count,
            .spawn_count = record.z_spawn_count,
        };
        if (Session.lowerZFnBody(pt, func_index, sema, expansion_counts, &sink)) |_| {
            record.is_zfn_lowered = true;
        } else |err| {
            try sink.absorb(err);
        }
    } else {
        // An ordinary body has no frame and no snapshot: both expansions rewrite it in place. Drive
        // and spawn touch disjoint z instructions, so their order is not a dependency; a refusal
        // leaves the z instruction and its recorded reason for the exit check below.
        if (record.z_resume_count > 0 or record.z_cancel_count > 0) {
            TaskDrive.expand(pt, sema, &sink) catch |err| try sink.absorb(err);
        }
        if (record.z_spawn_count > 0) {
            // An ordinary body has no plan to rebuild and no published frame to prove, so it passes
            // `null`: the expansion skips the record, while the in-place rewrites and the recorded
            // refusal are the same either way.
            TaskSpawn.expand(pt, sema, null, &sink) catch |err| try sink.absorb(err);
        }
    }

    // A recorded failure reaches the report even when rollback left no z instruction to name. A
    // surviving frontend z instruction reaches it only when no successful zfn lowering owns the
    // body: checkLoweredAir already proved the reachable bodies of a lowered zfn clean, so a leftover
    // there is an unreachable orphan the backend never visits. Ordinary bodies never orphan: drive and
    // spawn refusals happen before the rewrite, so the refused z instruction remains and names the
    // body. The failure-only arm keeps a future rewrite that removes it from passing silently; the
    // pure verdict below pins that rule.
    const unlowered = Diagnostics.scanUnlowered(sema.air_instructions.items(.tag));
    const verdict = exitVerdict(record.is_zfn_lowered, unlowered.count, sink.first != null);
    if (verdict.needs_report) {
        if (zcu.failed_analysis.count() != 0 or zcu.transitive_failed_analysis.count() != 0) {
            const failure_tag: []const u8 = if (sink.first) |failure| failure.debugTag() else "-";
            const failure_detail: []const u8 = if (sink.first) |failure| failure.debugDetail() else "-";
            // A condition line, not a failure signal: this branch is taken because a *user* error is
            // already recorded (`failed_analysis` holds Sema's diagnostics), and the user is about to
            // read that error. A second, compiler-flavoured line next to their typo reads like a bug
            // report; `--debug-log z_lowering` still shows it to whoever is chasing a compiler problem.
            log.debug(
                "unlowered: func={d} z_insts={d} failure_class={s} failure_detail={s}",
                .{ @intFromEnum(func_index), unlowered.count, failure_tag, failure_detail },
            );
            // Fail without a diagnostic: the caller records this body as a transitive failure
            // (no `failed_analysis` entry) and never queues it for codegen.
            return error.AnalysisFail;
        } else {
            // An unlowered instruction names itself; a failure with no surviving instruction names
            // the declaration instead.
            const unlowered_tag: ?Air.Inst.Tag = if (verdict.has_live_unlowered_tag)
                unlowered.subject_tag orelse abortCompilation("unlowered z instruction without a tag", .{})
            else
                null;
            return Diagnostics.reportFailure(sema, fn_src, sink.first, unlowered_tag);
        }
    }

    // A successful ordinary body that reached here expanded at least one frontend z tag, so its
    // rewrite must carry no inserted z tag or broken member index: the label graph is the zfn
    // pipeline's shape, and only that pipeline or a refused expansion may touch an ordinary body.
    // A live frontend tag already reached the report above (and a body with no frontend z tag took
    // the entry fast path before any expansion), so this check names the family the exit verdict
    // cannot see and validates the member indices the ordinary path has no commit gate for.
    if (!is_zfn) AirChecks.assertOrdinaryBodyClean(sema);
}

// The verdict is pure: pin the two independent reasons to report and the case that must stay quiet.
// An ordinary body and an uncommitted zfn share the same inputs because neither owns a lowered body;
// a lowered zfn with an unreachable orphan is the one shape where a surviving tag is not evidence.
test "the exit reports every recorded failure and only live unlowered z instructions" {
    const clean_plain = exitVerdict(false, 0, false);
    try std.testing.expect(!clean_plain.needs_report);
    try std.testing.expect(!clean_plain.has_live_unlowered_tag);

    const plain_tag = exitVerdict(false, 2, false);
    try std.testing.expect(plain_tag.needs_report);
    try std.testing.expect(plain_tag.has_live_unlowered_tag);

    const plain_failure = exitVerdict(false, 0, true);
    try std.testing.expect(plain_failure.needs_report);
    try std.testing.expect(!plain_failure.has_live_unlowered_tag);

    // A zfn body that no successful lowering owns is classified like an ordinary body: the surviving
    // tag is live evidence, because no `checkLoweredAir` proved the reachable bodies clean.
    const uncommitted_zfn_tag = exitVerdict(false, 1, false);
    try std.testing.expect(uncommitted_zfn_tag.needs_report);
    try std.testing.expect(uncommitted_zfn_tag.has_live_unlowered_tag);

    const rolled_back_zfn_failure = exitVerdict(false, 0, true);
    try std.testing.expect(rolled_back_zfn_failure.needs_report);
    try std.testing.expect(!rolled_back_zfn_failure.has_live_unlowered_tag);

    const lowered_zfn_orphan = exitVerdict(true, 1, false);
    try std.testing.expect(!lowered_zfn_orphan.needs_report);
    try std.testing.expect(!lowered_zfn_orphan.has_live_unlowered_tag);
}
