//! Pass entry in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Pass entry
// ==== Pass entry ====
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirSnapshot = @import("./air_checks.zig").AirSnapshot;
const Failure = @import("./failure.zig").Failure;
const abortCompilation = @import("./failure.zig").abortCompilation;
const alwaysAssert = @import("./failure.zig").alwaysAssert;
const assertLoweredAir = @import("./air_checks.zig").assertLoweredAir;
const countUnloweredZInsts = @import("./diagnostics.zig").countUnloweredZInsts;
const dropFrameKeys = @import("./BodyTree.zig").dropFrameKeys;
const expandDrive = @import("./task_drive.zig").expandDrive;
const expandSpawn = @import("./task_spawn.zig").expandSpawn;
const firstUnloweredTag = @import("./diagnostics.zig").firstUnloweredTag;
const log = @import("./failure.zig").log;
const lowerZFnBody = @import("./emit_plan.zig").lowerZFnBody;
const reportFailureAtSource = @import("./diagnostics.zig").reportFailureAtSource;

/// Lower one function body, plain or zfn. An unlowered z instruction at exit is reported here, at
/// the function source: a fresh Sema error when the compilation has no recorded error yet, a log
/// line otherwise (a second error would only double-report an already-failing compile). The backend
/// z instruction arms stay as the anti-miscompile backstop only.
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
    if (is_zfn and zcu.z_validated_ctx_ty == .none) {
        abortCompilation("zfn body lowered before Sema validated its context type", .{});
    }

    var record: FnLoweringRecord = .{ .is_zfn = is_zfn };
    // First failure for the terminal report. The expansions and the plan walk return their cause;
    // this body boundary keeps the first one and owns the rollback.
    var first_failure: ?Failure = null;
    // `sema.air_instructions` holds this body alone: `Sema.analyzeBody` hands the tables over to its
    // caller and empties them on return, so scanning the whole table is scanning the body. That is
    // what makes the per-body counters below -- and the two `abortCompilation` calls that read
    // them -- correct; the premise lives in a different file, which is why it is stated here rather
    // than assumed.
    const tags = sema.air_instructions.items(.tag);
    for (tags) |tag| {
        switch (tag) {
            .z_yield => record.z_yield_count += 1,
            .z_call => record.z_call_count += 1,
            .z_spawn => record.z_spawn_count += 1,
            .z_resume => record.z_resume_count += 1,
            .z_cancel => record.z_cancel_count += 1,
            .z_task => record.z_task_count += 1,
            else => {},
        }
        // z_yield/z_task may only appear inside zfn bodies (gated by AstGen;
        // zfn cannot be inline so inlining cannot carry them along; z instructions are
        // banned in comptime blocks). Violation = Sema-side bug.
        alwaysAssert(tag != .z_yield or is_zfn, "z_yield outside a zfn body", .{});
        alwaysAssert(tag != .z_task or is_zfn, "z_task outside a zfn body", .{});
    }

    const z_inst_count = record.z_yield_count + record.z_call_count + record.z_spawn_count +
        record.z_resume_count + record.z_cancel_count + record.z_task_count;
    log.debug("z-inst-counts: func={d} is_zfn={} z_insts={d} z_yield={d} z_call={d} z_spawn={d} z_resume={d} z_cancel={d} z_task={d}", .{
        @intFromEnum(func_index), is_zfn,                z_inst_count,
        record.z_yield_count,     record.z_call_count,   record.z_spawn_count,
        record.z_resume_count,    record.z_cancel_count, record.z_task_count,
    });

    // Two steps, in this order, for every analyzed body.
    //
    // The driver expansion first rewrites the driver z instructions into ordinary AIR, wherever
    // they sit: the same expanders serve a plain function and a zfn body, because the spawn stores
    // the lowered zfn address in the task head and the drive reads it back from there, so neither cares
    // which kind of body the z instruction came from. Their order does not matter either (each
    // rewrites only its own z instructions), they are append-only (value and index references stay stable),
    // and each inner loop consumes one z instruction per round, so they converge with no cap. A z instruction that
    // cannot be expanded stays in the AIR and the exit check below reports it.
    //
    // The zfn lowering then registers the frame type and lays the body down with its prologue,
    // entry dispatch and terminal tail, which is also where `@task()` becomes a read of the hidden
    // task parameter -- an ABI fact only this step knows. It runs for every zfn body whatever the
    // AIR holds, including one whose z constructs all sat in branches Sema pruned: the front end
    // judges the source form and this step judges the AIR, so neither sees the other's fact. Without
    // that rule the shape would fall through every route: not lowered, it would register no frame
    // type and fail later as whatever touched it first, as a generic spawn refusal pointing away from
    // the declaration that is actually misshapen. The emitter carries a body with no call site (a
    // spawn-only zfn is one), so the shape is admitted rather than refused.
    //
    // A zfn body's `@spawn` sites belong to the zfn lowering, between its layout and its emission:
    // a site sizes the spawned task's allocation from the target frame and types its prologue from it,
    // so it can only run once every frame it reads is published -- its own (a worker spawning its
    // own type) and its partner's (a mutual pair, where each member publishes before expanding).
    // The driver expansion therefore handles only the drives there; a plain body has no frame and
    // expands its sites during driver expansion, where the drive order is still the whole story.
    //
    // The front end bans a body that mixes a source-level zcall with @yield. A @spawn is not a
    // source zcall (AstGen's `has_call` tracks only `zcall`), and its first drive is an ordinary
    // `.call`, so the AIR's `.z_call` tags are exactly the calls the ban is about. Seeing one next
    // to a yield here means the two layers disagree about a program the compiler built itself, so
    // it crashes instead of picking a lowering for a shape the semantics do not define.
    if (record.z_yield_count > 0 and record.z_call_count > 0) {
        abortCompilation("zfn body holds both a source zcall and @yield (the front end admits one or the other)", .{});
    }

    // A zfn body rolls back as a whole -- the expansions included -- so the snapshot is taken before
    // driver expansion. Plain functions take none: their expansions rewrite in place, and a failure is
    // reported as an unlowered z instruction, which already fails the compilation the body would
    // have been emitted in.
    var snapshot: ?AirSnapshot = if (is_zfn) try AirSnapshot.capture(sema) else null;
    defer {
        if (snapshot) |*held| held.release(sema);
    }

    const driver_z_insts = record.z_spawn_count + record.z_resume_count + record.z_cancel_count;
    if (driver_z_insts > 0) {
        if ((try expandDrive(pt, sema)).failureOrNull()) |failure| {
            if (first_failure == null) first_failure = failure;
        }
        // A zfn body's spawn sites wait for its own layout: a site sizes the spawned task's
        // allocation from the target frame and types the prologue's frame pointer from it, so a
        // worker spawning its own type has no frame to read until this body published one, and a
        // mutual pair reads the partner's layout the same way (each member publishes before it
        // expands anything). The emitter expands them, right after publishing; a plain body has no
        // frame of its own, so it keeps this order.
        if (!is_zfn) {
            if ((try expandSpawn(pt, sema)).failureOrNull()) |failure| {
                if (first_failure == null) first_failure = failure;
            }
        }
    }

    if (is_zfn) {
        switch (try lowerZFnBody(pt, func_index, sema)) {
            .ok => record.is_lowered = true,
            .failure => |failure| {
                if (first_failure == null) first_failure = failure;
                if (snapshot) |*held| held.restore(sema) else abortCompilation("zfn lowering without a snapshot", .{});
                dropFrameKeys(pt, func_index);
            },
        }
    }

    // Runs even where the block above rolled the body back: the restore truncated `air_instructions`,
    // shrank `air_extra` and re-pointed the cleanup ranges at it, so a member index or a cleanup range
    // left dangling by that is exactly what this catches. The report below reads the restored AIR
    // only to count z instruction tags, which cannot see a dangling index.
    assertLoweredAir(sema);

    // Unlowered z instructions have nowhere else to go: the backend arms exist only to stop a
    // miscompile, so the pass reports them here, at the function source. A clean compilation gets a
    // fresh error;
    // a compilation that is already failing gets a bare `error.AnalysisFail` with no second
    // diagnostic, which the caller records as a transitive failure and keeps out of codegen (a
    // second error would only double-report).
    // A lowering path that succeeded may orphan the z instructions it replaced (dead code the backend
    // never visits; checkLoweredAir already proved the reachable bodies clean), so only a body that was
    // not lowered can hand a live z instruction over. Plain functions never orphan (in-place expansion
    // only), and a failure restores the pristine body, where table presence equals reachability.
    const lowered = record.is_lowered;
    const unlowered_count = countUnloweredZInsts(sema.air_instructions.items(.tag));
    // A body that was not lowered reaches this check two ways: it kept a z instruction, or the
    // path that ran failed and rolled the body back to one that never carried any (every z
    // construct sat in a branch Sema pruned). The first report names the unlowered instruction;
    // the second has nothing to point at, so it names the failure -- without it the declaration
    // would fail here silently and surface later from whatever touched the function first.
    const not_lowered_with_z_inst = unlowered_count != 0 and (!is_zfn or !lowered);
    const not_lowered_without_z_inst = unlowered_count == 0 and is_zfn and !lowered and first_failure != null;
    if (not_lowered_with_z_inst or not_lowered_without_z_inst) {
        if (zcu.failed_analysis.count() != 0 or zcu.transitive_failed_analysis.count() != 0) {
            const failure_tag: []const u8 = if (first_failure) |failure| failure.debugTag() else "-";
            const failure_detail: []const u8 = if (first_failure) |failure| failure.debugDetail() else "-";
            // A condition line, not a failure signal: this branch is taken because a *user* error is
            // already recorded (`failed_analysis` holds Sema's diagnostics), and the user is about to
            // read that error. A second, compiler-flavoured line next to their typo reads like a bug
            // report; `--debug-log z_lowering` still shows it to whoever is chasing a compiler problem,
            // and a line meant to be always-on would need a gate of its own instead.
            log.debug(
                "unlowered: func={d} z_insts={d} failure_class={s} failure_detail={s}",
                .{ @intFromEnum(func_index), unlowered_count, failure_tag, failure_detail },
            );
            // Fail without a diagnostic: the caller records this body as a transitive failure
            // (no `failed_analysis` entry) and never queues it for codegen.
            return error.AnalysisFail;
        } else {
            // An unlowered instruction names itself; a body the failure rolled back has none, so the
            // declaration is the subject instead.
            const unlowered_tag: ?Air.Inst.Tag = if (not_lowered_with_z_inst)
                firstUnloweredTag(sema.air_instructions.items(.tag)) orelse
                    abortCompilation("unlowered z instruction without a tag", .{})
            else
                null;
            return reportFailureAtSource(sema, fn_src, first_failure, unlowered_tag);
        }
    }
}

/// One lowering record per analyzed function: the z instruction counts the pass reads, and
/// whether the body was laid down. A body may carry none of the counted tags (every z construct sat
/// in a branch Sema pruned) and still be lowered.
const FnLoweringRecord = struct {
    is_zfn: bool,
    z_yield_count: u32 = 0,
    z_call_count: u32 = 0,
    z_spawn_count: u32 = 0,
    z_resume_count: u32 = 0,
    z_cancel_count: u32 = 0,
    z_task_count: u32 = 0,
    /// The zfn body was laid down and proved clean: frame registered, no live z instruction
    /// left. The exit check reports a body that is not; plain functions never set it.
    is_lowered: bool = false,
};
