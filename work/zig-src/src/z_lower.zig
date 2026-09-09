//! z-pass lowering pass.
//!
//! Responsibility: Sema emits only markers (z_call/z_spawn/z_yield/z_resume/z_cancel/z_task);
//! frame layout and AIR rewriting are fully self-closed inside this pass, finally producing
//! AIR that codegen can consume directly.
//!
//! Hook point: end of `PerThread.analyzeFnBodyInner` (Sema alive, AIR finalized, Liveness not started).
//! Ordering contract: the pass runs before Liveness/Legalize/all backends and must
//! unconditionally expand every marker.
const std = @import("std");
const Air = @import("Air.zig");
const InternPool = @import("InternPool.zig");
const Sema = @import("Sema.zig");
const Type = @import("Type.zig");
const Zcu = @import("Zcu.zig");

const assert = std.debug.assert;
const log = std.log.scoped(.z_lower);

/// One lowering record per analyzed function (skeleton: marker census;
/// layout fields accrue as leaf slices land).
pub const FnRecord = struct {
    is_z_fn: bool,
    n_z_call: u32 = 0,
    n_z_spawn: u32 = 0,
    n_z_yield: u32 = 0,
    n_z_resume: u32 = 0,
    n_z_cancel: u32 = 0,
    n_z_task: u32 = 0,
    /// Lowered (leaf dispatch landed; codegen must not see markers again).
    lowered_leaf: bool = false,
    /// Lowered (pure-forwarding compositor dual-block landed).
    lowered_comp: bool = false,
};

/// z-pass hidden parameter count (task/frame/result; keep in sync with the
/// same-named constant in AstGen.zig/Sema.zig, no magic values).
/// Untyped (comptime_int): fits both u32 and usize contexts, avoiding @as/@intCast
/// (pinning :usize would only move conversions to u32 sites, needing heavier @intCast).
const z_hidden_param_count = 3;

/// z-pass layout constants: Task = lib/std/ztask.zig Task{ meta:0, canceling:1, state:2 },
/// frame tuple = { pc:0, params.., spills.. } (param/spill slots always derive as 1+idx,
/// no separate constants). Keep in sync when changing Task field order or frame layout.
const z_task_field_canceling: u32 = 1;
const z_task_field_state: u32 = 2;
const z_frame_field_pc: u32 = 0;

/// ActorRet = enum{ yielded:0, done:1 } (synthesized by Sema z_actor_ret_ty);
/// State union = { running:0, yielded:1, resuming:2, done:3, canceled:4 } (Task.state).
/// enumValueFieldIndex reads tag values by order; keep in sync when reordering the enums.
const z_actor_yielded: u32 = 0;
const z_actor_done: u32 = 1;
const z_state_running: u32 = 0;
const z_state_yielded: u32 = 1;
const z_state_resuming: u32 = 2;
const z_state_done: u32 = 3;
const z_state_canceled: u32 = 4;

/// Census markers and register at the end of analyzeFnBodyInner; straight-line leaf rewrite.
pub fn lowerFnBody(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const func = zcu.funcInfo(func_index);
    const is_z_fn = Type.fromInterned(func.ty).isZFn(zcu);

    var rec: FnRecord = .{ .is_z_fn = is_z_fn };
    const tags = sema.air_instructions.items(.tag);
    for (tags) |tag| {
        switch (tag) {
            .@"z_call" => rec.n_z_call += 1,
            .z_spawn => rec.n_z_spawn += 1,
            .z_yield => rec.n_z_yield += 1,
            .z_resume => rec.n_z_resume += 1,
            .z_cancel => rec.n_z_cancel += 1,
            .z_task => rec.n_z_task += 1,
            else => {},
        }
        // z_yield/z_task may only appear inside z_fn bodies (gated by AstGen;
        // z_fn cannot be inline so inlining cannot carry them along; markers are
        // banned in comptime blocks). Violation = Sema-side bug.
        assert(tag != .z_yield or is_z_fn);
        assert(tag != .z_task or is_z_fn);
    }

    log.debug("func {} is_z_fn={} markers call={} spawn={} yield={} resume={} cancel={} task={}", .{
        func_index,     is_z_fn,
        rec.n_z_call,   rec.n_z_spawn,
        rec.n_z_yield,  rec.n_z_resume,
        rec.n_z_cancel, rec.n_z_task,
    });

    // Pure leaf (has yield, no driver markers; z_task is expanded in place by the pass)
    // -> frame+dispatch rewrite. Skip on any shape mismatch (leftover markers ->
    // codegen reports TODO, baseline behavior unchanged).
    if (is_z_fn and rec.n_z_yield > 0 and rec.n_z_spawn == 0 and rec.n_z_call == 0 and
        rec.n_z_resume == 0 and rec.n_z_cancel == 0)
    {
        // Snapshot + assert + rollback (restore the pre-lowering state on anything
        // but success; leftover markers -> TODO; orphaned mutations never leak -
        // the institutional backstop of the mutate-then-read-only principle).
        var snap = try ZSnap.capture(sema);
        defer snap.release(sema);
        const ok_leaf = try lowerLeaf(pt, func_index, sema);
        if (ok_leaf and try zAssertLowered(sema)) {
            rec.lowered_leaf = true;
        } else {
            if (ok_leaf) log.debug("zassert leaf rollback func={}", .{@intFromEnum(func_index)});
            snap.restore(sema);
            zDropFrameKeys(pt, func_index);
        }
    }

    // Pure-forwarding compositor (has z_call, no yield/spawn/resume/cancel)
    // -> dual-block expansion (skip when the callee is unregistered or the shape
    // mismatches; leftover markers preserve the baseline).
    if (is_z_fn and rec.n_z_call > 0 and rec.n_z_yield == 0 and rec.n_z_spawn == 0 and
        rec.n_z_resume == 0 and rec.n_z_cancel == 0)
    {
        var snap_c = try ZSnap.capture(sema);
        defer snap_c.release(sema);
        const ok_comp = try lowerCompositor(pt, func_index, sema);
        if (ok_comp and try zAssertLowered(sema)) {
            rec.lowered_comp = true;
        } else {
            if (ok_comp) log.debug("zassert comp rollback func={}", .{@intFromEnum(func_index)});
            snap_c.restore(sema);
            zDropFrameKeys(pt, func_index);
        }
    }

    // Expand top-level spawn/resume/cancel in plain fns (spawn inside z_fn belongs to
    // the driver layer; cancel inside z_fn (the compositor drives subtasks) is left
    // for later implementation). Drive runs first: decoding needs the spawn chain
    // intact (marker/zcall/inner); spawn expansion rewrites z_spawn -> wrap payload and
    // z_call -> dbg no-op, destroying drive's decode input by hand; drive synthesis only
    // appends, never clobbers (value/index references stay stable), so running after
    // spawn fits. Termination: each inner loop always consumes one marker per round
    // (success -> tag gone, failure -> skipped), monotonically decreasing so it converges
    // with no round cap.
    if (!is_z_fn and (rec.n_z_spawn > 0 or rec.n_z_resume > 0 or rec.n_z_cancel > 0)) {
        try expandDrive(pt, func_index, sema);
        try expandSpawn(pt, func_index, sema);
    }

    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    try zcu.z_lower_fns.put(gpa, func_index, rec);
}

/// z-pass: segment-number sentinel (TOP passthrough: args/annotations dominate the whole
/// body; same value as the old chunk TOP).
const seg_top: u32 = std.math.maxInt(u32);

/// z-pass: TOP passthrough tag set. The sole source used by segOf and the narrow gate.
fn isSegTop(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => true,
        else => false,
    };
}

/// z-pass segment-number function (used by the edge classifier; plant emission walks the
/// survey body tree instead). A straight-line body segment number = the count of
/// strictly-earlier z_yields. null = off-body member; TOP tag -> seg_top.
fn segOf(tags: []const Air.Inst.Tag, pos_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32), yields: []const u32, inst: Air.Inst.Index) ?u32 {
    const p = pos_of.get(inst) orelse return null;
    if (isSegTop(tags[@intFromEnum(inst)])) return seg_top;
    return segAt(yields, p);
}

/// Segment-number core (yields ascending; count of strictly-earlier suspend points).
fn segAt(yields: []const u32, p: u32) u32 {
    var seg: u32 = 0;
    for (yields) |yp| {
        if (yp < p) seg += 1 else break;
    }
    return seg;
}

/// Nested position projection (outermost top-level container position; a straight-line
/// body always hits directly). Direct lookup at top level; nested positions walk up via
/// body_of (a container shares the chunk with its members, so projection is chunk
/// membership). Missing membership -> null (fail-loud; callers fall back to TODO as before).
fn outerTopPos(survey: *const CfgSurvey, pos_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32), inst: Air.Inst.Index) ?u32 {
    if (pos_of.get(inst)) |p| return p;
    var cur = inst;
    while (true) {
        const b = survey.body_of.get(cur) orelse return null;
        if (b == 0) break; // cur is already a top-level member
        cur = survey.bodies.items[b].owner orelse return null;
    }
    return pos_of.get(cur);
}

/// plant-label: classified TODO lines (explicitly reject before mutating; return false
/// for the caller to return directly). Slice ownership (single mapping point, so call
/// sites need no per-line notes):
/// - `plant-empty/mixed-nyi` = permanently rejected semantics (empty fn / yield+zcall
///   mixing, already rejected by Sema; defense in depth here);
/// - `plant-nested-*/plant-arm-*/plant-orphan/plant-rid/plant-ret-*/plant-slot/plant-load/plant-switch-loop/plant-yield-mismatch`
///   = leaf survey firewall family (unknown shapes explicitly rejected, permanently
///   resident; green probes never trigger, the matrix is the proof);
/// - `plant-nested-spill/yieldval-merge/scalar/void/noret-nyi` = leaf value-flow boundary
///   (new shapes rejected first, admitted later; owned by leaf slices);
/// - the comp side (lowerCompPlant1b1/lowerCompLoop) never uses zTodo; gates always
///   reject with `return false`.
fn zTodo(cond: ?Air.Inst.Index, why: []const u8) bool {
    if (cond) |c| {
        log.debug("cfg split: TODO {s} cond=%{}", .{ why, @intFromEnum(c) });
    } else {
        log.debug("cfg split: TODO {s} (no-cond)", .{why});
    }
    return false;
}

/// leaf value narrow gate (front gate of the final shape). Straight-line body criterion,
/// item-for-item isomorphic with the downstream edge classifier: void across suspend ->
/// admit (void_users rewrite); z_yield value across suspend -> skip noreturn/zero-width,
/// admit the rest (ResumeArg may be any type with bit width); other values across
/// suspend -> skip noreturn, admit scalars, skip non-scalars; Walker unknown shape (!ok)
/// -> abstain (downstream falls back to skip); off-body use points / TOP uses -> skip
/// (same as downstream). Equivalence: this gate SKIP ==> downstream must SKIP the same
/// edge (a strictly-intervening yield implies different chunks); this gate admit =
/// changes no behavior, so the matrix cannot change. Cross-suspend judgment is
/// dominance/CFG-based, not textual order (the value rules are final).
fn leafNarrowGate(pt: Zcu.PerThread, sema: *Sema, survey: *const CfgSurvey, orig_body: []const Air.Inst.Index, pos_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32), yields: []const u32) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    const tags = sema.air_instructions.items(.tag);
    const tmp_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    var walker = RefWalker{ .sema = sema };
    const flat_len: u32 = @intCast(sema.air_instructions.len);
    for (orig_body) |def| {
        const dtag = tags[@intFromEnum(def)];
        if (isSegTop(dtag)) continue;
        // plant var framing: alloc will become a frame slot pointer (no cross-suspend
        // value semantics), so the narrow gate does not apply.
        if (dtag == .alloc) continue;
        // Nested position projection (the old caliber panics/TODOs on missing keys;
        // values are identical for straight-line bodies after projection).
        const dp = outerTopPos(survey, pos_of, def) orelse return true;
        var i: u32 = 0;
        while (i < flat_len) : (i += 1) {
            const user: Air.Inst.Index = @enumFromInt(i);
            if (user == def) continue;
            const r = try walker.visit(user, .{ .find = def });
            if (!r.ok) continue; // Unknown shapes abstain; downstream falls back to skip.
            if (!r.found) continue;
            const up = outerTopPos(survey, pos_of, user) orelse return true;
            if (isSegTop(tags[@intFromEnum(user)])) return true;
            // Cross-suspend: a z_yield strictly between def/user (implies different chunks).
            const lo = @min(dp, up);
            const hi = @max(dp, up);
            var cross = false;
            for (yields) |yp| {
                if (yp > lo and yp < hi) {
                    cross = true;
                    break;
                }
            }
            if (!cross) continue;
            const T = tmp_air.typeOfIndex(def, ip);
            if (T.toIntern() == .void_type) continue;
            if (T.toIntern() == .noreturn_type) return true;
            if (dtag == .z_yield) {
                // Zero-width ResumeArg takes the same road as with-width ones (zero-size
                // frame slots pass through); the narrow gate admits.
                continue;
            }
            // Admit pointers across suspend (plant var framing flat-scans every alloc;
            // at gate time every Sema pointer is permanently frame-stable (alloc -> frame /
            // .arg / constants, no stack residue possible) -> downstream may store directly
            // into generic spill slots).
            switch (T.zigTypeTag(zcu)) {
                .int, .float, .comptime_int, .comptime_float, .bool, .@"enum", .error_set, .pointer => {},
                else => return true,
            }
        }
    }
    return false;
}

/// Rewrite a straight-line leaf (returns void). Move user params into the frame +
/// rewrite uses. Map z_task in place. Spill values across yield (scalars land in frame
/// slots). Return true on success; false on shape mismatch (the caller skips; leftover
/// markers preserve the baseline).
/// plant edge struct (def->user across suspend; uchunk = the use point's true segment
/// number: straight-line number / survey number).
const SpillEdge = struct { def: Air.Inst.Index, user: Air.Inst.Index, uchunk: u32 };
/// plant material pair (slot pointer + value; one each for store/load).
const ZPlantMat = struct { fp: Air.Inst.Index, ld: Air.Inst.Index };
/// plant use-point key ((user,def) -> currently-loaded load; merge / R-head each keep
/// one table; multiple cross-segment edges of the same def stay each exact).
const ZUseKey = struct { user: Air.Inst.Index, def: Air.Inst.Index };
/// plant yield-value materialization input (inside R-head: Task.state.resuming payload ->
/// currently-loaded frame slot; void suspends pass null - R-head takes no extra action,
/// behavior identical word-for-word with the old void path).
/// def = this R's z_yield; task = hidden task_arg;
/// task_ty = the true Task type (registered in z_fn_task_types; the hidden param erases to
/// *anyopaque which is unusable, see the cancelPtr isomorphism).
const ZYieldMat = struct { def: Air.Inst.Index, task: Air.Inst.Ref, task_ty: Type };
/// Loop-suspend core: locating snapshot of the single suspend point inside a loop body
/// (the gate's sole source of truth, produced read-only with zero mutation). Ancestor
/// chain: wrap (top-level block) -> loop body -> cond fork -> marker inside the suspend
/// arm (arm shape); or wrap -> direct marker in the loop body (body shape; whiletrue:
/// leading early-exit block + z_call + tail code + repeat). Assembly touches only the
/// suspend arm body / loop body; the loop skeleton (block/loop/repeat) stays as-is.
/// var frame slots: loop-carried vars (top-level allocs, registered isomorphically with
/// leaf `plant var framing`) ride along with this snapshot (alloc_defs copied owned;
/// consumed by frame layout after the gate, see lowerCompLoop step one). Arm snapshot:
/// the suspend arm body copied owned (arm_owned; assembly reuses it to skip re-locating,
/// isomorphic with leaf znest). Slot types take the pointee (`T` value type, isomorphic
/// with leaf line 1092 `a_ty.toIntern()`; an alloc instruction's Data.ty is the `*T`
/// pointer type while the frame stores value slots - never store the whole pointer
/// directly, it breaks at port time).
const ZLoopSite = struct {
    wrap: Air.Inst.Index,
    loop_body: Air.Inst.Index,
    cond: Air.Inst.Index,
    then_arm: bool, // The arm holding the suspend point (false = else arm; both arms admitted;
    // always true for the body shape)
    body_line: bool, // true = loop-body-direct shape (whiletrue; the suspend body is the
    // loop body, cond is the leading early-exit block)
    arm_len: usize, // Original suspend-arm length (splice position accounting check)
    pos: usize, // Marker position inside the suspend arm (dual-placement split point)
    marker: Air.Inst.Index, // The z_call marker
    inner: Air.Inst.Index, // The marker trailing's inner native call
    callee_ref: Air.Inst.Ref,
    callee_fi: InternPool.Index,
    args: std.ArrayListUnmanaged(Air.Inst.Ref),
    ptypes: std.ArrayListUnmanaged(InternPool.Index),
    child_ty: Type,
    child_r_ty: Type,
    alloc_defs: std.ArrayListUnmanaged(Air.Inst.Index),
    alloc_tys: std.ArrayListUnmanaged(Type),
    arm_owned: std.ArrayListUnmanaged(Air.Inst.Index),
    arm_hints: Air.CondBr.BranchHints,
    // cond-bit consumer station (bnd-while-cond: cond computation contains a suspend
    // station whose value feeds the cond_br condition bit directly).
    // cond_site=false = purely computed cond (untouched); true = exactly one z_call
    // inside the cond block, with the cond_br operand pointing at its marker. Station
    // assembly is isomorphic with body stations (setup + fresh child per round);
    // the done-continuation (CONT_c) takes a bool into cond_br; the loop gate fills in
    // callee/args/child_ty.
    cond_site: bool,
    cond_pos: usize, // Marker position inside bbody (splice split point)
    cond_marker: Air.Inst.Index,
    cond_inner: Air.Inst.Index,
    cond_callee_ref: Air.Inst.Ref,
    cond_callee_fi: InternPool.Index,
    cond_args: std.ArrayListUnmanaged(Air.Inst.Ref),
    cond_ptypes: std.ArrayListUnmanaged(InternPool.Index),
    cond_child_ty: Type,
    cond_child_r_ty: Type,
};
/// Locate the loop suspend point (the gate's sole source of truth, produced read-only
/// with zero mutation; null on failure). Recognized shapes: top level = passthrough
/// (arg/dbg/alloc/store_safe) + single loop container + tail ret; container = single
/// block wrapping a single loop; loop body = single block (cond computation block) +
/// trailing repeat; arm shape: the body block must end with cond_br (the loop condition),
/// the suspend arm = a single z_call in either the then or else arm; body shape
/// (whiletrue): body = [leading early-exit block (single cond inside, both arms br, one
/// arm exits the wrap), single z_call, tail code, repeat]. Assembly touches only the
/// suspend arm body; the loop skeleton (block/loop/repeat) stays as-is.
/// Loop container frame (shared by both shapes: arm / body-direct; read-only, zero
/// mutation). Top level = passthrough + single block wrapping a single loop + tail ret;
/// the loop body must end with repeat. Arm-shape loop body = [single block, repeat];
/// body-shape loop body = [leading block, z_call, tail code, repeat] laid flat.
const ZLoopFrame = struct {
    wrap: Air.Inst.Index,
    loop_inst: Air.Inst.Index,
    lbody: []const Air.Inst.Index, // The loop payload body (borrowed; must not cross append)
};
/// Recognize the container (front section shared by both shapes; null on failure).
fn zLoopFrameOf(
    sema: *Sema,
    main_body: []const Air.Inst.Index,
) ?ZLoopFrame {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const wrap: ?Air.Inst.Index = blk: {
        var w: ?Air.Inst.Index = null;
        for (main_body) |mb| {
            switch (tags[@intFromEnum(mb)]) {
                .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index,
                .alloc, .store, .store_safe,
                .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline,
                .ret, .ret_safe,
                // Admit tail loads (post-loop value return, e.g. return i; the main scan
                // collects pre_code + the dominance gate registers spills with full
                // downstream coverage, so the locator sets no bar).
                .load,
                => {},
                .block => {
                    if (w != null) break :blk null;
                    w = mb;
                },
                else => break :blk null,
            }
        }
        break :blk w;
    };
    const wrap_block = wrap orelse return null;
    // Container = single block wrapping a single loop (the wrap body stays stably
    // borrowed after container normalization; body_len read live).
    const wrap_pay = datas[@intFromEnum(wrap_block)].ty_pl.payload;
    const wbx = tmp.extraData(Air.Block, wrap_pay);
    if (wbx.data.body_len != 1) return null;
    const wbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[wbx.end..][0..wbx.data.body_len]);
    const loop_inst = wbody[0];
    if (tags[@intFromEnum(loop_inst)] != .loop) return null;
    // The loop body must end with repeat (shared by both shapes; the arm shape
    // additionally requires [single block, repeat], see the arm branch).
    const lbx = tmp.extraData(Air.Block, datas[@intFromEnum(loop_inst)].ty_pl.payload);
    if (lbx.data.body_len == 0) return null;
    const lbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[lbx.end..][0..lbx.data.body_len]);
    if (tags[@intFromEnum(lbody[lbody.len - 1])] != .repeat) return null;
    return .{
        .wrap = wrap_block,
        .loop_inst = loop_inst,
        .lbody = lbody,
    };
}
fn zLoopSiteOf(
    sema: *Sema,
    main_body: []const Air.Inst.Index,
) ?ZLoopSite {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const fr = zLoopFrameOf(sema, main_body) orelse return null;
    const wrap_block = fr.wrap;
    const lbody = fr.lbody;
    // Arm shape: loop body = [single block (cond computation block), repeat]; the body
    // block must end with cond_br (Sema cond evaluates + forks; leading dbg/load/cmp
    // all admitted, zero enumeration). Other shapes -> try the body-direct branch.
    if (lbody.len != 2 or tags[@intFromEnum(lbody[0])] != .block) return zLoopBodySiteOf(sema, fr);
    const body_block = lbody[0];
    const bbx = tmp.extraData(Air.Block, datas[@intFromEnum(body_block)].ty_pl.payload);
    if (bbx.data.body_len == 0) return null;
    const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bbx.end..][0..bbx.data.body_len]);
    // The body block must end with cond_br (Sema cond evaluates + forks; leading
    // dbg/load/cmp all admitted, zero enumeration).
    const cond = bbody[bbody.len - 1];
    if (tags[@intFromEnum(cond)] != .cond_br) return null;
    const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_arm_body: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
    const else_arm_body: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
    // While shape: then arm suspends + else arm exits the loop (exclusive: the suspend
    // arm is always then, else is br-out-of-block). The pillar admits only this shape
    // (whiletrue takes the other shape); other shapes -> null.
    // cond-bit consumption: exactly one z_call inside the cond block before cond_br
    // (the cond station), with the cond_br operand pointing at its marker (the bool
    // feeds the condition bit directly); only dbg admitted between marker and cond_br;
    // No cond station -> pure cond computation as-is (cond_site=false).
    var cpos: ?usize = null;
    for (bbody[0 .. bbody.len - 1], 0..) |ai, k| {
        const at = tags[@intFromEnum(ai)];
        if (at == .dbg_stmt or at == .dbg_empty_stmt) continue;
        if (at == .@"z_call") {
            if (cpos != null) return null;
            cpos = k;
            continue;
        }
        if (cpos == null) {
            // Before the cond station: pure cond computation admitted (isomorphic with
            // the pure-cond shape: leading load/cmp).
            if (compPureData(at) or at == .load or at == .store or at == .store_safe) continue;
        }
        // Only dbg admitted in the post-station remainder (assembly lands after CONT_c,
        // before cond_br).
        return null;
    }
    var cond_marker: Air.Inst.Index = undefined;
    var cond_inner: Air.Inst.Index = undefined;
    const cond_site = if (cpos) |cp| blk: {
        cond_marker = bbody[cp];
        // The cond bit points at the cond station marker (the operand lives in
        // data.pl_op; the extra record has no such field).
        if (datas[@intFromEnum(cond)].pl_op.operand.toIndexAllowNone()) |op_i| {
            if (op_i != cond_marker) return null;
        } else return null;
        const cmp2 = datas[@intFromEnum(cond_marker)].ty_pl.payload;
        cond_inner = @enumFromInt(sema.air_extra.items[cmp2 + 1]);
        if (tags[@intFromEnum(cond_inner)] != .call) return null;
        // Post-cond-station remainder (after marker, before cond_br) admits only dbg
        // (assembly lands after CONT_c).
        for (bbody[cp + 1 .. bbody.len - 1]) |ai2| {
            const t2 = tags[@intFromEnum(ai2)];
            if (t2 != .dbg_stmt and t2 != .dbg_empty_stmt) return null;
        }
        break :blk true;
    } else false;
    // Diagnostics (graded locate failures: the only log inside the gate; a failure
    // tells which grade; zero production impact).
    var pos: ?usize = null;
    for (then_arm_body, 0..) |ai, k| {
        if (tags[@intFromEnum(ai)] == .@"z_call") {
            if (pos != null) return null;
            pos = k;
        }
    }
    const at = pos orelse return null;
    for (else_arm_body) |ai| {
        if (tags[@intFromEnum(ai)] == .@"z_call") return null;
    }
    if (tags[@intFromEnum(else_arm_body[else_arm_body.len - 1])] != .br) return null;
    const marker = then_arm_body[at];
    const mp = datas[@intFromEnum(marker)].ty_pl.payload;
    const inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[mp + 1]);
    if (tags[@intFromEnum(inner)] != .call) return null;
    // Arm snapshot copied owned (isomorphic with leaf znest: extra is read-only borrowed
    // and dangles across append-era reallocation; assembly reuses it to skip re-locating,
    // no drift). Hints snapshotted in sync (kept for write-back, isomorphic with
    // writeBodyAt).
    var arm_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer arm_owned.deinit(sema.gpa);
    arm_owned.appendSlice(sema.gpa, then_arm_body) catch return null;
    // var frame slots: register every top-level alloc (isomorphic with leaf `plant var
    // framing`: void slots explicitly rejected, other shapes null). Copied owned
    // (consumed by frame layout after the gate; no append-era borrow-stability, copies
    // guard against later dangling). Slot types = pointee value types (isomorphic with
    // leaf line 1092; the frame stores value slots, rewrites pass through slot pointers).
    var alloc_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer alloc_defs.deinit(sema.gpa);
    var alloc_tys: std.ArrayListUnmanaged(Type) = .empty;
    errdefer alloc_tys.deinit(sema.gpa);
    const a_flat: u32 = @intCast(sema.air_instructions.len);
    var a_i: u32 = 0;
    while (a_i < a_flat) : (a_i += 1) {
        const a_inst: Air.Inst.Index = @enumFromInt(a_i);
        if (tags[@intFromEnum(a_inst)] != .alloc) continue;
        const a_ty: Type = datas[@intFromEnum(a_inst)].ty.childType(sema.pt.zcu);
        if (a_ty.toIntern() == .void_type) return null;
        alloc_defs.append(sema.gpa, a_inst) catch return null;
        alloc_tys.append(sema.gpa, a_ty) catch return null;
    }
    return .{
        .wrap = wrap_block,
        .loop_body = body_block,
        .cond = cond,
        .then_arm = true,
        .arm_len = then_arm_body.len,
        .pos = at,
        .marker = marker,
        .inner = inner,
        .callee_ref = undefined,
        .callee_fi = undefined,
        .args = .empty,
        .ptypes = .empty,
        .child_ty = undefined,
        .child_r_ty = datas[@intFromEnum(marker)].ty_pl.ty.toType(),
        .alloc_defs = alloc_defs,
        .alloc_tys = alloc_tys,
        .arm_owned = arm_owned,
        .arm_hints = cx.data.branch_hints,
        .body_line = false,
        .cond_site = cond_site,
        .cond_pos = if (cond_site) cpos.? else 0,
        .cond_marker = cond_marker,
        .cond_inner = cond_inner,
        .cond_callee_ref = undefined,
        .cond_callee_fi = undefined,
        .cond_args = .empty,
        .cond_ptypes = .empty,
        .cond_child_ty = undefined,
        .cond_child_r_ty = if (cond_site) datas[@intFromEnum(cond_marker)].ty_pl.ty.toType() else undefined,
    };
}
/// Locate the body-direct shape (whiletrue; read-only, zero mutation; null on failure).
/// Body = loop payload laid flat: [leading early-exit block (exactly one block before
/// the marker, single cond inside, single br per arm, one arm exits the wrap = break,
/// the other returns to its own block = continue), single z_call, tail code
/// (load/store/add/pure/dbg), repeat]. The leading cond recomputes every round so it
/// dominates naturally; no value gate needed; break-out-of-wrap lands after the wrap =
/// the DONE road, zero rewriting. Bare while(true) with no leading block (EXIT-idle
/// "yield forever" semantics) is another shape, deferred until admitted.
fn zLoopBodySiteOf(sema: *Sema, fr: ZLoopFrame) ?ZLoopSite {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const lbody = fr.lbody;
    // Direct single z_call in the body (the two shapes are mutually exclusive: an
    // arm-shape loop body starts with a block, so no direct z_call can be mistaken).
    var pos: ?usize = null;
    for (lbody, 0..) |ai, k| {
        if (tags[@intFromEnum(ai)] == .@"z_call") {
            if (pos != null) return null;
            pos = k;
        }
    }
    const at = pos orelse return null;
    // Before the marker: exactly one leading block besides dbg.
    var pre: ?Air.Inst.Index = null;
    for (lbody[0..at]) |ai| {
        const t = tags[@intFromEnum(ai)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (t != .block or pre != null) return null;
        pre = ai;
    }
    const pre_block = pre orelse return null;
    // Leading block = single-cond early exit: body ends with cond_br, single br per
    // arm, one arm exits the wrap, one returns to its own block.
    const pbx = tmp.extraData(Air.Block, datas[@intFromEnum(pre_block)].ty_pl.payload);
    if (pbx.data.body_len == 0) return null;
    const pbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[pbx.end..][0..pbx.data.body_len]);
    const pcond = pbody[pbody.len - 1];
    if (tags[@intFromEnum(pcond)] != .cond_br) return null;
    const pcx = tmp.extraData(Air.CondBr, datas[@intFromEnum(pcond)].pl_op.payload);
    if (pcx.data.then_body_len != 1 or pcx.data.else_body_len != 1) return null;
    const pthen: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[pcx.end..][0..1]);
    const pelse: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[pcx.end + 1 ..][0..1]);
    if (tags[@intFromEnum(pthen[0])] != .br or tags[@intFromEnum(pelse[0])] != .br) return null;
    const bt0 = datas[@intFromEnum(pthen[0])].br.block_inst;
    const bt1 = datas[@intFromEnum(pelse[0])].br.block_inst;
    const breaks_out = (bt0 == fr.wrap and bt1 == pre_block) or (bt1 == fr.wrap and bt0 == pre_block);
    if (!breaks_out) return null;
    // After the marker (before repeat): tail-code discipline (k+=1 class;
    // call/block/br -> other shapes).
    for (lbody[at + 1 .. lbody.len - 1]) |ai| {
        const t = tags[@intFromEnum(ai)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (t == .load or t == .store or t == .store_safe) continue;
        if (compPureData(t)) continue;
        return null;
    }
    const marker = lbody[at];
    const mp = datas[@intFromEnum(marker)].ty_pl.payload;
    const inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[mp + 1]);
    if (tags[@intFromEnum(inner)] != .call) return null;
    // Body snapshot copied owned (reused by assembly, no re-locating; F12).
    var arm_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer arm_owned.deinit(sema.gpa);
    arm_owned.appendSlice(sema.gpa, lbody) catch return null;
    // var frame slot registration (isomorphic copy of the arm-shape tail;
    // TODO: converge the three copies).
    var alloc_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer alloc_defs.deinit(sema.gpa);
    var alloc_tys: std.ArrayListUnmanaged(Type) = .empty;
    errdefer alloc_tys.deinit(sema.gpa);
    const a_flat: u32 = @intCast(sema.air_instructions.len);
    var a_i: u32 = 0;
    while (a_i < a_flat) : (a_i += 1) {
        const a_inst: Air.Inst.Index = @enumFromInt(a_i);
        if (tags[@intFromEnum(a_inst)] != .alloc) continue;
        const a_ty: Type = datas[@intFromEnum(a_inst)].ty.childType(sema.pt.zcu);
        if (a_ty.toIntern() == .void_type) return null;
        alloc_defs.append(sema.gpa, a_inst) catch return null;
        alloc_tys.append(sema.gpa, a_ty) catch return null;
    }
    return .{
        .wrap = fr.wrap,
        .loop_body = fr.loop_inst, // Body shape: the write-back target is the loop payload
        // (loop body laid flat, no body block)
        .cond = pcond, // Leading early-exit cond (for reference; assembly leaves it alone)
        .then_arm = true,
        .arm_len = lbody.len,
        .pos = at,
        .marker = marker,
        .inner = inner,
        .callee_ref = undefined,
        .callee_fi = undefined,
        .args = .empty,
        .ptypes = .empty,
        .child_ty = undefined,
        .child_r_ty = datas[@intFromEnum(marker)].ty_pl.ty.toType(),
        .alloc_defs = alloc_defs,
        .alloc_tys = alloc_tys,
        .arm_owned = arm_owned,
        .arm_hints = pcx.data.branch_hints,
        .body_line = true,
        .cond_site = false,
        .cond_pos = 0,
        .cond_marker = undefined,
        .cond_inner = undefined,
        .cond_callee_ref = undefined,
        .cond_callee_fi = undefined,
        .cond_args = .empty,
        .cond_ptypes = .empty,
        .cond_child_ty = undefined,
        .cond_child_r_ty = undefined,
    };
}
/// comp switch-container arm station (bnd-switch-yield: single z_call per switch arm,
/// cross-segment uses). Shape: top level = exactly one block wrapping a single switch_br;
/// each arm body = [dbg*, exactly one z_call, br (carrying a void value) out of the
/// container]; the operand (routing value) dominates the prologue (params/constants -
/// fixed before the first drive, still steady-state after resume passes over).
const ZSwitchArmSite = struct {
    pos: usize, // In-arm marker position (splice split point)
    marker: Air.Inst.Index,
    inner: Air.Inst.Index,
    callee_ref: Air.Inst.Ref,
    callee_fi: InternPool.Index,
    args: std.ArrayListUnmanaged(Air.Inst.Ref),
    ptypes: std.ArrayListUnmanaged(InternPool.Index),
    child_ty: Type,
    child_r_ty: Type,
    arm_owned: std.ArrayListUnmanaged(Air.Inst.Index), // Arm snapshot (reused by assembly;
    // no re-locating, no drift)
};
const ZSwitchSite = struct {
    wrap: Air.Inst.Index, // The container block
    sw: Air.Inst.Index, // The switch_br
    n_arms: usize,
    arms: std.ArrayListUnmanaged(ZSwitchArmSite),
};
/// Locate the switch container (read-only, zero mutation; null on failure). The top-level
/// block body holds exactly one switch_br (other shapes -> null).
fn zSwitchSiteOf(sema: *Sema, main_body: []const Air.Inst.Index) Zcu.SemaError!?ZSwitchSite {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    var wrap: ?Air.Inst.Index = null;
    for (main_body) |mb| {
        const mt = tags[@intFromEnum(mb)];
        if (wrap == null) {
            // Before the container: only passthrough admitted (arg/dbg/save; zero
            // value-flow risk - resume never returns past the container).
            switch (mt) {
                .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => {},
                .block => {
                    wrap = mb;
                },
                else => return null,
            }
        } else {
            // After the container: tail code (load/ret admitted; other shapes rejected -
            // tail code is linear with zero control flow).
            switch (mt) {
                .load, .ret, .ret_safe, .dbg_stmt, .dbg_empty_stmt => {},
                else => return null,
            }
        }
    }
    const wrap_block = wrap orelse return null;
    const wpay = datas[@intFromEnum(wrap_block)].ty_pl.payload;
    const wex = tmp.extraData(Air.Block, wpay);
    if (wex.data.body_len != 1) return null;
    const wbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[wex.end..][0..wex.data.body_len]);
    const sw = wbody[0];
    if (tags[@intFromEnum(sw)] != .switch_br) return null;
    const usw = tmp.unwrapSwitch(sw);
    var site = ZSwitchSite{ .wrap = wrap_block, .sw = sw, .n_arms = 0, .arms = .empty };
    errdefer {
        for (site.arms.items) |*as2| {
            as2.args.deinit(sema.gpa);
            as2.ptypes.deinit(sema.gpa);
            as2.arm_owned.deinit(sema.gpa);
        }
        site.arms.deinit(sema.gpa);
    }
    const gpa = sema.gpa;
    var it = usw.iterateCases();
    while (it.next()) |c| {
        const arm = c.body;
        var pos: ?usize = null;
        for (arm[0 .. arm.len - 1], 0..) |ai, k| {
            const at = tags[@intFromEnum(ai)];
            if (at == .dbg_stmt or at == .dbg_empty_stmt) continue;
            if (at != .@"z_call") return null;
            if (pos != null) return null;
            pos = k;
        }
        const at2 = pos orelse return null;
        if (tags[@intFromEnum(arm[arm.len - 1])] != .br) return null; // Arms must end with br
        // (carrying a value out of the container)
        // The br target = the container block (exiting the block).
        const brb = sema.air_instructions.items(.data)[@intFromEnum(arm[arm.len - 1])].br.block_inst;
        if (brb != wrap_block) return null;
        const marker = arm[at2];
        const mp = datas[@intFromEnum(marker)].ty_pl.payload;
        const inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[mp + 1]);
        if (tags[@intFromEnum(inner)] != .call) return null;
        var arm_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        arm_owned.appendSlice(gpa, arm) catch return null;
        try site.arms.append(gpa, .{
            .pos = at2,
            .marker = marker,
            .inner = inner,
            .callee_ref = undefined,
            .callee_fi = undefined,
            .args = .empty,
            .ptypes = .empty,
            .child_ty = undefined,
            .child_r_ty = datas[@intFromEnum(marker)].ty_pl.ty.toType(),
            .arm_owned = arm_owned,
        });
    }
    // The else arm is isomorphic (counted after cases; iterateCases' elseBody).
    const ebody = it.elseBody();
    var epos: ?usize = null;
    for (ebody[0 .. ebody.len - 1], 0..) |ai, k| {
        const at = tags[@intFromEnum(ai)];
        if (at == .dbg_stmt or at == .dbg_empty_stmt) continue;
        if (at != .@"z_call") return null;
        if (epos != null) return null;
        epos = k;
    }
    const eat = epos orelse return null;
    if (tags[@intFromEnum(ebody[ebody.len - 1])] != .br) return null;
    const ebrb = sema.air_instructions.items(.data)[@intFromEnum(ebody[ebody.len - 1])].br.block_inst;
    if (ebrb != wrap_block) return null;
    const emarker = ebody[eat];
    const emp = datas[@intFromEnum(emarker)].ty_pl.payload;
    const einner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[emp + 1]);
    if (tags[@intFromEnum(einner)] != .call) return null;
    var earm_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    earm_owned.appendSlice(gpa, ebody) catch return null;
    try site.arms.append(gpa, .{
        .pos = eat,
        .marker = emarker,
        .inner = einner,
        .callee_ref = undefined,
        .callee_fi = undefined,
        .args = .empty,
        .ptypes = .empty,
        .child_ty = undefined,
        .child_r_ty = datas[@intFromEnum(emarker)].ty_pl.ty.toType(),
        .arm_owned = earm_owned,
    });
    site.n_arms = site.arms.items.len;
    if (site.n_arms < 2) return null;
    return site;
}
/// Assemble a ZYieldMat (valid only with a valued yield + known task type; null when
/// either is missing, and R-head takes no action; task-type miss -> null -> R-head
/// materializes nothing -> plant-load-missing explicitly rejects, never silently
/// miscompiles).
fn zYieldMatOf(
    yield_defs: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    task_ty_opt: ?Type,
    def: Air.Inst.Index,
    task: Air.Inst.Ref,
) ?ZYieldMat {
    if (!yield_defs.contains(def)) return null;
    const tt = task_ty_opt orelse return null;
    return .{ .def = def, .task = task, .task_ty = tt };
}
/// Snapshot a switch arm (target fixed by slot+aux: case_body -> the aux-th case body,
/// switch_else -> the else body; fully copied and detached. aux mismatch -> empty table;
/// downstream zypos checking explicitly rejects).
fn zSwitchArm(
    sema: *Sema,
    owner: Air.Inst.Index,
    slot: CfgSurvey.Slot,
    aux: u32,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const usw = tmp.unwrapSwitch(owner);
    if (slot == .switch_else) {
        var it = usw.iterateCases();
        while (it.next()) |_| {}
        try out.appendSlice(gpa, it.elseBody());
        return;
    }
    var it = usw.iterateCases();
    while (it.next()) |c| {
        if (c.idx == aux) {
            try out.appendSlice(gpa, c.body);
            return;
        }
    }
}
/// Write back a switch (rebuild the payload wholesale: operand/hints/each
/// case{items,ranges,body}/else carried over as-is, only the target arm takes new_arm.
/// Snapshot first to detach -> then append -> hang the payload last, guarding against
/// reallocation dangling; reserve full capacity up front (ensure before appendAssume,
/// discipline). aux mismatch -> equivalent rebuild, downstream checking explicitly rejects).
fn zSwitchRewrite(
    sema: *Sema,
    owner: Air.Inst.Index,
    slot: CfgSurvey.Slot,
    aux: u32,
    new_arm: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const usw = tmp.unwrapSwitch(owner);
    const op = usw.operand;
    const ncase = usw.cases_len;
    // Flatten the snapshot (SwitchBr trailing layout: hints bag -> per case
    // {header+items+ranges+body} -> else).
    var flat: std.ArrayListUnmanaged(u32) = .empty;
    defer flat.deinit(gpa);
    const nbag = std.math.divCeil(usize, @as(usize, ncase) + 1, 10) catch unreachable; // Same formula as unwrapSwitch
    try flat.appendSlice(gpa, tmp.extra.items[usw.branch_hints_start..][0..nbag]);
    var it = usw.iterateCases();
    while (it.next()) |c| {
        const body: []const Air.Inst.Index = if (slot == .case_body and c.idx == aux) new_arm else c.body;
        try flat.appendSlice(gpa, &.{
            @as(u32, @intCast(c.items.len)),
            @as(u32, @intCast(c.ranges.len)),
            @as(u32, @intCast(body.len)),
        });
        try flat.appendSlice(gpa, @ptrCast(c.items));
        try flat.appendSlice(gpa, @ptrCast(c.ranges));
        try flat.appendSlice(gpa, @ptrCast(body));
    }
    const else_body: []const Air.Inst.Index = if (slot == .switch_else) new_arm else it.elseBody();
    try flat.appendSlice(gpa, @ptrCast(else_body));
    const new_pay = try sema.addExtra(Air.SwitchBr{
        .cases_len = ncase,
        .else_body_len = @as(u32, @intCast(else_body.len)),
    });
    try sema.air_extra.ensureUnusedCapacity(gpa, flat.items.len);
    sema.air_extra.appendSliceAssumeCapacity(flat.items);
    sema.air_instructions.items(.data)[@intFromEnum(owner)].pl_op = .{ .operand = op, .payload = new_pay };
}
/// Rebuild a switch payload for all arms (comp switch container: every case body + else
/// all replaced; operand/hints/items/ranges carried over as-is. new_arms[c.idx] = the
/// case's new body, new_arms[ncase] = the else's new body. Snapshot first (flat owned
/// flattening), then ensure+append to write back, guarding against reallocation dangling.
fn zSwitchRewriteAll(
    sema: *Sema,
    owner: Air.Inst.Index,
    new_arms: []const std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!bool {
    const gpa = sema.gpa;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const usw = tmp.unwrapSwitch(owner);
    const op = usw.operand;
    const ncase = usw.cases_len;
    var flat: std.ArrayListUnmanaged(u32) = .empty;
    defer flat.deinit(gpa);
    const nbag = std.math.divCeil(usize, @as(usize, ncase) + 1, 10) catch unreachable; // Same formula as unwrapSwitch
    try flat.appendSlice(gpa, tmp.extra.items[usw.branch_hints_start..][0..nbag]);
    var it = usw.iterateCases();
    while (it.next()) |c| {
        const body: []const Air.Inst.Index = new_arms[c.idx].items;
        try flat.appendSlice(gpa, &.{
            @as(u32, @intCast(c.items.len)),
            @as(u32, @intCast(c.ranges.len)),
            @as(u32, @intCast(body.len)),
        });
        try flat.appendSlice(gpa, @ptrCast(c.items));
        try flat.appendSlice(gpa, @ptrCast(c.ranges));
        try flat.appendSlice(gpa, @ptrCast(body));
    }
    const ebody: []const Air.Inst.Index = new_arms[ncase].items; // Last slot = the else's new body
    try flat.appendSlice(gpa, @ptrCast(ebody));
    const new_pay = try sema.addExtra(Air.SwitchBr{
        .cases_len = ncase,
        .else_body_len = @as(u32, @intCast(ebody.len)),
    });
    try sema.air_extra.ensureUnusedCapacity(gpa, flat.items.len);
    sema.air_extra.appendSliceAssumeCapacity(flat.items);
    sema.air_instructions.items(.data)[@intFromEnum(owner)].pl_op = .{ .operand = op, .payload = new_pay };
    return true;
}
/// Emit the plant R-head (after R is labeled: rcasted/rpc re-derived + per-edge loads for
/// this R; walker keys swapped to the fresh loads). Shared by straight-line .z_yield
/// arms and nested splices (out = z_main / fresh arm). Merge-set users skipped (R-head
/// does not dominate off-container use points; they take the currently-loaded value
/// before the use point). false = clean reject (the defence position materializes nothing).
fn plantEmitRHead(
    pt: Zcu.PerThread,
    sema: *Sema,
    lw: *LowerWriter,
    frame_ptr_ref: Air.Inst.Ref,
    frame_ref: Air.Inst.Ref,
    u32_ptr_ref: Air.Inst.Ref,
    pc_field: u32,
    spill_ty_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, Type),
    spill_slot_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    spill_edges: []const SpillEdge,
    z_load_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, ZPlantMat),
    merge_userset: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    rid: u32,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    ymat: ?ZYieldMat,
    yield_defs: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    z_r_ld: *std.AutoHashMapUnmanaged(ZUseKey, Air.Inst.Index),
) Zcu.SemaError!bool {
    const gpa = pt.zcu.gpa;
    const zcu = pt.zcu;
    const z_rcasted = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = frame_ptr_ref, .operand = frame_ref,
    } } });
    const z_rpc = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = z_rcasted.toRef(), .field_index = pc_field }),
    } } });
    try out.appendSlice(gpa, &.{ z_rcasted, z_rpc });
    // Materialize the yield value (resume_mat: this R's z_yield non-void result = the arg
    // drive just stored into the Task.state.resuming payload; drive sets the tag + stores
    // the arg first (need_payload with the same non-zero-width predicate, see
    // driveActorInner). Inside R-head, currently-load -> frame slot (slots reserved by
    // the spill family; other R's yield edges read only the frame, never the Task - the
    // payload differs on every resume). Placement correctness: R-head runs only on the
    // resume path (first entry: dispatch pc=0 falls into the body, suspend exits
    // immediately; resume enters this R straight from dispatch), so state is always
    // .resuming and reading the payload is legal.
    if (ymat) |ym| {
        const YT = spill_ty_of.get(ym.def).?;
        const yfield = spill_slot_of.get(ym.def).?;
        // The true Task type comes from registration (the hidden param erases to
        // *anyopaque with no layout; cancelPtr-isomorphic typed bitcast).
        const state_ty = ym.task_ty.fieldType(@as(usize, z_task_field_state), zcu);
        const y_task = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(ym.task_ty)).toIntern()), .operand = ym.task,
        } } });
        const y_state_p = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(state_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = y_task.toRef(), .field_index = z_task_field_state }),
        } } });
        const y_ptr_ty = try pt.singleMutPtrType(YT);
        const y_pp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr_index_2, .data = .{ .ty_op = .{
            .ty = Air.internedToRef(y_ptr_ty.toIntern()), .operand = y_state_p.toRef(),
        } } });
        const y_ld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
            .ty = Air.internedToRef(YT.toIntern()), .operand = y_pp.toRef(),
        } } });
        const y_fp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef(y_ptr_ty.toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = z_rcasted.toRef(), .field_index = yfield }),
        } } });
        const y_st = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = y_fp.toRef(), .rhs = y_ld.toRef(),
        } } });
        try out.appendSlice(gpa, &.{ y_task, y_state_p, y_pp, y_ld, y_fp, y_st });
    }
    for (spill_edges) |e| {
        if (e.uchunk != rid) continue;
        if (merge_userset.contains(e.user)) continue;
        // Yield edges have no store pre-materialization (no value exists at def time);
        // z_load_of is backfilled by this R's current load, so admit.
        if (!z_load_of.contains(e.def) and !yield_defs.contains(e.def)) return zTodo(null, "plant-load-missing");
        const T = spill_ty_of.get(e.def).?;
        const field = spill_slot_of.get(e.def).?;
        const t_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(T)).toIntern());
        const rfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = t_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = z_rcasted.toRef(), .field_index = field }),
        } } });
        const t_ref = Air.internedToRef(T.toIntern());
        const rld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
            .ty = t_ref, .operand = rfp.toRef(),
        } } });
        try out.appendSlice(gpa, &.{ rfp, rld });
        try z_load_of.put(gpa, e.def, .{ .fp = rfp, .ld = rld });
        try z_r_ld.put(gpa, .{ .user = e.user, .def = e.def }, rld);
    }
    return true;
}
/// Place the plant merge (currently-load before off-container use points: slot pointers
/// derive from the prologue casted - the entry block dominates the whole main body;
/// frame stability is correctness). Synthesize instructions only (the caller lays the
/// body); return the material pair.
fn plantEmitMergeLoad(
    pt: Zcu.PerThread,
    sema: *Sema,
    lw: *LowerWriter,
    casted: Air.Inst.Index,
    spill_ty_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, Type),
    spill_slot_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, u32),
    def: Air.Inst.Index,
) Zcu.SemaError!ZPlantMat {
    const T = spill_ty_of.get(def).?;
    const field = spill_slot_of.get(def).?;
    const t_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(T)).toIntern());
    const mfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = t_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted.toRef(), .field_index = field }),
    } } });
    const t_ref = Air.internedToRef(T.toIntern());
    const mld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = t_ref, .operand = mfp.toRef(),
    } } });
    return .{ .fp = mfp, .ld = mld };
}
fn lowerLeaf(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const func = zcu.funcInfo(func_index);

    // The user's return R: non-void (needs result-store).
    const user_ret = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_user_ret_types.get(func_index)) |r| break :blk r;
        if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |r| break :blk r;
        // Third level: a generic instance falls back to the generic_owner (template)'s
        // owner_nav (same chain as the PerThread body hook; the template registers only
        // when R is non-poison, so a hit means the instance R agrees, and a miss safely
        // skips to preserve the baseline).
        if (func.generic_owner != .none) {
            const go_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(go_nav)))) |r| break :blk r;
        }
        break :blk null;
    };
    const r_ty = user_ret orelse return false;
    // The true Task type (the hidden task param erases to *anyopaque, layout unusable;
    // yield-value materialization must fetch the resuming payload via Task.state, so
    // consult the registry on the same chain as user_ret. miss -> null (ymat assembly
    // falls back to null -> plant-load-missing explicitly rejects, theoretically
    // unreachable: user_ret ahead already guarantees registration).
    const task_ty_opt: ?Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_task_types.get(func_index)) |t| break :blk Type.fromInterned(t);
        if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |t| break :blk Type.fromInterned(t);
        if (func.generic_owner != .none) {
            const go_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(go_nav)))) |t| break :blk Type.fromInterned(t);
        }
        break :blk null;
    };
    // Non-void R: open the void-only gate. When the leaf terminates, store the user's
    // return value into the caller-provided result pointer (result_arg, ?*anyopaque),
    // then ret.done; if R is non-void but has no result argument (shape anomaly), the
    // chunk builder rejects.

    // user params = leading .arg of the main body (the trailing 3 are always
    // task/frame/result). (Collection moved down past orig_body decoding; placeholder here.)
    var user_args: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer user_args.deinit(gpa);
    var task_arg: Air.Inst.Index = undefined;
    var frame_arg: Air.Inst.Index = undefined;
    var result_arg: Air.Inst.Index = undefined; // store target at termination for non-void R (?*anyopaque)
    // Spill plan (produced by the cross-block check; consumed by frame layout + build time).
    var spill_edges: std.ArrayListUnmanaged(SpillEdge) = .empty;
    defer spill_edges.deinit(gpa);
    var void_users: std.ArrayListUnmanaged(SpillEdge) = .empty;
    defer void_users.deinit(gpa);
    var spill_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer spill_defs.deinit(gpa);
    var spill_ty_of: std.AutoHashMapUnmanaged(Air.Inst.Index, Type) = .empty;
    defer spill_ty_of.deinit(gpa);
    var spill_slot_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer spill_slot_of.deinit(gpa);
    // Registry (z_yield non-void results used across suspend: slots go through the spill
    // family (frame slots reserved); materialization loads Task.state.resuming -> frame
    // inside R-head (see plantEmitRHead + ZYieldMat; the old resume_mat single-point
    // pre-materialization is gone: the Task payload differs on every resume, so each R
    // must currently-load).
    var yield_defs: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer yield_defs.deinit(gpa);

    // Decode the main body (note: later appends reallocate the items slice, so copy
    // inst indices owned first).
    const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len: u32 = sema.air_extra.items[main_idx];
    const main_body: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]);
    var orig_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer orig_body.deinit(gpa);
    try orig_body.appendSlice(gpa, main_body);
    // tags slice: appends reallocate items and dangle - re-fetch after every append in
    // this function (borrowing stays stable through the zero-append narrow-gate/survey/
    // split phases; after the gate always fetch live via sema.air_instructions.items(.tag),
    // see the notes in each section). (This tags line serves only the params-collection
    // section, which performs zero appends.)
    const tags = sema.air_instructions.items(.tag);
    // CFG survey (observes only, never decides; runs before gates and synthesis;
    // covers REJECT bodies too).
    var survey = CfgSurvey{};
    defer survey.deinit(gpa);
    try survey.run(sema, func_index, main_body);
    // Collect user params: leading .arg (the trailing 3 are always task/frame/result);
    // zero-width/comptime params have no .arg, so the leading count may fall short of
    // the declared count - no def means no uses, directly compatible.
    {
        var n_args: u32 = 0;
        for (orig_body.items) |inst| {
            if (tags[@intFromEnum(inst)] == .arg) n_args += 1;
        }
        if (n_args < z_hidden_param_count) return false;
        const n_users: u32 = n_args - z_hidden_param_count;
        var seen: u32 = 0;
        for (orig_body.items) |inst| {
            if (tags[@intFromEnum(inst)] != .arg) continue;
            seen += 1;
            if (seen <= n_users) try user_args.append(gpa, inst) else if (seen == n_users + 1) task_arg = inst else if (seen == n_users + 2) frame_arg = inst else if (seen == n_users + 3) result_arg = inst;
        }
    }
    const frame_ref = frame_arg.toRef();

    // Rewrite z_task in place as bitcast(task_arg). The Sema-side z_task type is already
    // the true *@Task() (zirZTask instantiated via getZTaskInfo); the rewrite is the
    // mapping itself: same ty_op shape with only the tag swapped, use points untouched;
    // leftover markers zeroed, LLVM takes the native bitcast (an ordinary value, no
    // special handling).
    {
        const task_ref = task_arg.toRef();
        const mut_tags = sema.air_instructions.items(.tag);
        const mut_datas = sema.air_instructions.items(.data);
        for (orig_body.items) |inst| {
            if (mut_tags[@intFromEnum(inst)] != .z_task) continue;
            const ty = mut_datas[@intFromEnum(inst)].ty_op.ty;
            mut_tags[@intFromEnum(inst)] = .bitcast;
            mut_datas[@intFromEnum(inst)] = .{ .ty_op = .{ .ty = ty, .operand = task_ref } };
        }
    }

    // Shape gate (structure gate. Admits nesting without loops - if/switch/block/try/
    // dbg_inline containing suspends go to the splitter (including suspends in loop
    // bodies; the plant-loop family is green); survey incomplete -> TODO to stay loud.
    // Divergent always skipped (kept defensively). Termination is ret or a control tail
    // (plant: top-level ret converges to DONE at assembly, in-arm ret converges to DONE
    // via ret-splice; falling off the end is done, see the tail argument).
    // Fetch tags live (zero appends before splitting, borrowing still stable; fetch live
    // uniformly to guard against later append-dangling).
    if (orig_body.items.len == 0) return false;
    const gate_tags = sema.air_instructions.items(.tag);
    const last_tag = gate_tags[@intFromEnum(orig_body.items[orig_body.items.len - 1])];
    if (last_tag != .ret_safe and last_tag != .ret and last_tag != .cond_br and last_tag != .switch_br) return false;
    if (!survey.complete) return false;
    for (orig_body.items) |inst| {
        switch (gate_tags[@intFromEnum(inst)]) {
            // Back edges (top-level .loop always rejected: the splitter only recognizes
            // nested bodies; a top-level back edge has no segment meaning).
            .loop,
            // Divergent: always skipped (kept defensively; unreachable in
            // straight-line-body AIR anyway).
            .unreach, .trap,
            => return false,
            else => {},
        }
    }
    // plant-label: suspend-point table (survey.yields fully covers top-level/nested;
    // pos_of/yields straight-line numbers serve only the old edge classifier; plant
    // emission locates via the survey body tree, not this table).
    // Fetch tags live (zero appends before the narrow gate; the gate section already
    // fetches live; uniform caliber).
    var pos_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer pos_of.deinit(gpa);
    var yields: std.ArrayListUnmanaged(u32) = .empty;
    defer yields.deinit(gpa);
    const py_tags = sema.air_instructions.items(.tag);
    for (orig_body.items, 0..) |inst, i| {
        try pos_of.put(gpa, inst, @intCast(i));
        if (py_tags[@intFromEnum(inst)] == .z_yield) try yields.append(gpa, @intCast(i));
    }
    // Value narrow gate (front gate of the final shape): criterion in leafNarrowGate
    // (isomorphic with the spill edge classifier, empty difference); cross-suspend
    // judgment upgraded to dominance/CFG (value rules unchanged).
    if (try leafNarrowGate(pt, sema, &survey, orig_body.items, &pos_of, yields.items)) return false;

    // plant var framing (zero-mutation gate): every alloc (var slots, top-level + nested)
    // -> frame slots (resume re-entry is a fresh call on a fresh stack, so a true stack
    // alloc loses its old value; frame memory is persistent and survives suspends).
    // Body-independent: slot pointers derived at entry dominate the whole function
    // (reading an uninitialized slot on a conditionally unexecuted path = the user's own
    // undefined semantics); void slots explicitly rejected. The walker's alloc Refs all
    // swap to entry-derived slot pointers; original in-arm .alloc instructions are skipped
    // when splicing/ret-copying (the top level skips at assembly; leftovers are dead
    // allocas, skipping keeps clean; position accounting unaffected - zypos follows
    // original arm order).
    var alloc_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer alloc_defs.deinit(gpa);
    {
        const a_flat: u32 = @intCast(sema.air_instructions.len);
        var a_i: u32 = 0;
        while (a_i < a_flat) : (a_i += 1) {
            const a_inst: Air.Inst.Index = @enumFromInt(a_i);
            if (sema.air_instructions.items(.tag)[@intFromEnum(a_inst)] != .alloc) continue;
            const at = sema.air_instructions.items(.data)[@intFromEnum(a_inst)].ty.childType(zcu);
            if (at.toIntern() == .void_type) return zTodo(null, "plant-alloc-void-nyi");
            try alloc_defs.append(gpa, a_inst);
        }
    }

    // Type preparation.
    const u32_ty = Type.fromInterned(.u32_type);
    const usize_ty = Type.fromInterned(.usize_type);
    const u32_ref = Air.internedToRef(u32_ty.toIntern());
    const usize_ref = Air.internedToRef(usize_ty.toIntern());
    const anyopaque_ptr_ref = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern());
    const actor_ty: Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return false;
        break :blk .fromInterned(zcu.z_actor_ret_ty);
    };
    const yielded_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_yielded)).toIntern());
    const done_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_done)).toIntern());

    // (Frame type construction moved past spill planning, see before the prologue:
    // spill slots must be fixed first.)

    // The chunk_of map is gone (segment numbers go through segOf; cross-segment edges
    // are the spill/skip basis; the old else->TOP miss is on record: a seg0 add used by
    // seg1 fails loudly instead of silently miscompiling).
    {
        // Edge classification: TOP defs (args/loads/passthrough) dominate the whole
        // block -> skip; same chunk -> skip; cross-block edges: void -> void_value rewrite
        // (no slot); scalars (int/float/bool/enum/error_set: no pointer possible, store
        // captures the value, source irrelevant) -> spill; everything else (z_yield resume
        // values await the driver layer, alloc stack slots never cross suspends,
        // pointers/aggregates/zero-width) -> skip the function (strict). No need to check
        // the operand side: same-chunk/TOP operands always execute first; the only
        // illegal pattern is a use point crossing a suspend (i.e. this edge).
        const tmp_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        var walker = RefWalker{ .sema = sema };
        // Fetch tags live (material synthesis keeps appending; re-fetch the slice per
        // section; same live-fetch caliber as segOf).
        const lb_tags = sema.air_instructions.items(.tag);
        for (orig_body.items) |def| {
            const dc = segOf(lb_tags, &pos_of, yields.items, def) orelse return false;
            if (dc == seg_top) continue;
            const dtag = lb_tags[@intFromEnum(def)];
            // plant var framing: alloc will become a frame slot pointer, not an SSA def;
            // edge classification does not apply.
            if (dtag == .alloc) continue;
            var i: u32 = 0;
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            while (i < flat_len) : (i += 1) {
                const user: Air.Inst.Index = @enumFromInt(i);
                if (user == def) continue;
                const r = try walker.visit(user, .{ .find = def });
                if (!r.ok) return false; // Unknown shape; skip conservatively.
                if (!r.found) continue;
                // Nested users segment by container projection (same chunk is always the
                // same segment; missing -> TODO as before).
                const uc = segOf(lb_tags, &pos_of, yields.items, user) orelse blk: {
                    const op = outerTopPos(&survey, &pos_of, user) orelse return false;
                    break :blk segAt(yields.items, op);
                };
                if (uc == dc) continue;
                if (uc == seg_top) return false; // A TOP use takes a chunk value (passthrough
                // has no operands, unreachable anyway; defensive).
                // z_yield values across blocks (the caller already stored the arg into the
                // state.resuming payload).
                // void->void rewrite; zero-width left for later implementation; the rest
                // register slots + edges (materialization in resume_mat, bypassing the
                // scalar gate - ResumeArg may be any type with bit width).
                if (dtag == .z_yield) {
                    const YT = tmp_air.typeOfIndex(def, ip);
                    if (YT.toIntern() == .void_type) {
                        try void_users.append(gpa, .{ .def = def, .user = user, .uchunk = uc });
                        continue;
                    }
                    if (YT.toIntern() == .noreturn_type) return false;
                    // Zero-width ResumeArg (struct{}/u0 etc.): zero-bit values, zero-size slots,
                    // loads/stores pass through;
                    // Upstream AIR/LLVM has no special case for zero-size slots (empty fields
                    // in the frame tuple are legal); same road as with-width.
                    try spill_edges.append(gpa, .{ .def = def, .user = user, .uchunk = uc });
                    const ygop = try spill_ty_of.getOrPut(gpa, def);
                    if (!ygop.found_existing) {
                        ygop.value_ptr.* = YT;
                        try spill_defs.append(gpa, def);
                        try yield_defs.put(gpa, def, {});
                    }
                    continue;
                }
                const T = tmp_air.typeOfIndex(def, ip);
                if (T.toIntern() == .void_type) {
                    try void_users.append(gpa, .{ .def = def, .user = user, .uchunk = uc });
                    continue;
                }
                if (T.toIntern() == .noreturn_type) return false;
                // Register pointers across suspend for spill (same invariant as the narrow
                // gate: pointers are permanently frame-stable at gate time; slots store
                // pointer values, R-head loads them back; load/store materialization is
                // generic, type-independent).
                switch (T.zigTypeTag(zcu)) {
                    .int, .float, .comptime_int, .comptime_float, .bool, .@"enum", .error_set, .pointer => {},
                    else => return false,
                }
                try spill_edges.append(gpa, .{ .def = def, .user = user, .uchunk = uc });
                const gop = try spill_ty_of.getOrPut(gpa, def);
                if (!gop.found_existing) {
                    gop.value_ptr.* = T;
                    try spill_defs.append(gpa, def);
                }
            }
        }
    }

    // plant scope gate (reject before zero mutation: must precede any append/rewrite,
    // otherwise orphaned material lingers past rollback and the rollback rejects).
    // multi gate: empty suspends rejected; mixed shapes (top-level + nested coexisting)
    // go to the next step; fully-straight / fully-nested supported here. Per-point id =
    // survey order + 1 (R1..RN), same source as spill segment numbers (straight-line
    // number = count of strictly-earlier suspend points).
    if (survey.yields.items.len == 0) return zTodo(null, "plant-empty-nyi");
    {
        var ztop = false;
        var znest = false;
        for (survey.yields.items) |zy| {
            if (zy.body == 0) ztop = true else znest = true;
        }
        if (ztop and znest) return zTodo(null, "plant-mixed-nyi");
    }
    // Nested structure gate (reject before zero mutation; splicing happens once materials
    // are ready): each point admits only then/else/block/case/else/loop arms (ancestors
    // may contain loops - in-arm suspends are taken over by the existing splice;
    // recomputing cond after the R segment keeps back-jump semantics correct;
    // loop-direct bodies are taken over by the block-isomorphic path - payloads are all
    // ty_pl+Block, repeat stays in place, re-entry enters only R segments; scalar spill
    // is empty (survey segment numbers come in the next step; spill's top-level numbers
    // misjudge under nested shapes, so pin with an empty assert first - a misjudgment
    // explicitly rejects instead of miscompiling).
    for (survey.yields.items) |zy| {
        if (zy.body == 0) continue;
        const zbi = survey.bodies.items[zy.body];
        switch (zbi.slot) {
            .then_body, .else_body, .block_body, .case_body, .switch_else, .loop_body => {},
            else => return zTodo(null, "plant-slot-nyi"),
        }
        if (spill_edges.items.len != 0) return zTodo(null, "plant-nested-spill-nyi");
    }
    // plant id table (0 = first entry; R1..RN in per-point survey order; EXIT/DONE
    // uniformly trailing as the twin tails). Defined here for shared use by nested-edge
    // synthesis and emission (the straight-line ids list is still assembled in the
    // material section). Placement-domain note: uchunk is always the true segment number
    // (same number for the R region / after merge); placement differences (pre-insert at
    // R-head vs load-before-use-point) are distinguished by z_merge_userset, with no
    // extra pseudo numbers.
    const zpoint_n: u32 = @intCast(survey.yields.items.len);
    const z_exit_id: u32 = zpoint_n + 1;
    const z_done_id: u32 = zpoint_n + 2;
    // Suspend-point -> R-number map (survey order + 1; straight-line arms / splices take
    // numbers by inst).
    var z_rid_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer z_rid_of.deinit(gpa);
    for (survey.yields.items, 0..) |zy, zk| try z_rid_of.put(gpa, zy.inst, @intCast(zk + 1));
    // Yield-value materialization gate (clarified: surface scope forbids dangling direct
    // references outside arms; merge-garbage is phantom; straight-prefix with value +
    // R-region use points inside nested arms are all admitted (R-head currently-loads
    // per point); direct off-container use points of nested z_yields (theoretically
    // unreachable) are caught at synthesis time per edge with
    // plant-nested-yieldval-merge-nyi explicitly rejecting. Merge user set (segment 1
    // but off-container: R-head does not dominate, currently-load before the use point;
    // walker keys in the emission section). Nested ret users join the set too (ret-splice
    // currently-loads the triple; R-head skips their edges).
    var z_merge_userset: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer z_merge_userset.deinit(gpa);
    // Nested ret pre-gate (zero mutation; splicing runs after yield splicing): top-level
    // ret converges at assembly; non-main then/else/block/try/case/else/loop arms are
    // taken over by ret-splice (depth-independent: first entry executes ret -> store +
    // DONE, resume enters only R and never replays, indirectbr out of loops is
    // LLVM-legal); other slots explicitly rejected.
    {
        const zrtags = sema.air_instructions.items(.tag);
        const zrflat: u32 = @intCast(sema.air_instructions.len);
        var zri: u32 = 0;
        while (zri < zrflat) : (zri += 1) {
            const zrinst: Air.Inst.Index = @enumFromInt(zri);
            const zrtag = zrtags[@intFromEnum(zrinst)];
            if (zrtag != .ret and zrtag != .ret_safe) continue;
            if (pos_of.get(zrinst) != null) continue;
            const zrb = survey.body_of.get(zrinst) orelse return zTodo(null, "plant-ret-orphan-nyi");
            const zrbi = survey.bodies.items[zrb];
            switch (zrbi.slot) {
                .then_body, .else_body, .block_body, .try_body, .case_body, .switch_else, .loop_body => {},
                else => return zTodo(null, "plant-ret-slot-nyi"),
            }
            try z_merge_userset.put(gpa, zrinst, {});
        }
    }
    // Nested-edge synthesis (per suspend point; survey segment numbers: before-container /
    // before-in-arm-suspend = segment 0, after-in-arm-suspend / after-container =
    // segment 1; spill's top-level numbers always misjudge as 0 under nested shapes,
    // re-judged here by body tree. Runs before frame slot allocation, slot numbers
    // contiguous. First-point recognition per (def,user) pair (dedupe: merge use points
    // take the same triple over multiple paths). Placement: post-in-arm-suspend use
    // points go through R-head (dominance holds); post-container use points join the
    // merge set (currently-load before the use point).
    for (survey.yields.items) |zyn| {
        if (zyn.body == 0) continue;
        const zrid = z_rid_of.get(zyn.inst) orelse return zTodo(null, "plant-rid-missing");
        const zbi = survey.bodies.items[zyn.body];
        const zowner = zbi.owner orelse return zTodo(null, "plant-orphan-nyi");
        const zcpos = pos_of.get(zowner) orelse outerTopPos(&survey, &pos_of, zowner) orelse return zTodo(null, "plant-orphan-nyi");
        const zypos: u32 = zyn.pos;
        const zsyn_datas = sema.air_instructions.items(.data);
        const zsyn_tags = sema.air_instructions.items(.tag);
        const zcond = zbi.slot == .then_body or zbi.slot == .else_body;
        // Copy the suspend arm (later appends leave old contents alone, but borrowing
        // dangles across appends - copy first to detach).
        var zarm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zarm.deinit(gpa);
        if (zcond) {
            const zp = zsyn_datas[@intFromEnum(zowner)].pl_op.payload;
            const ztmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zcx = ztmp.extraData(Air.CondBr, zp);
            const zsrc: []const Air.Inst.Index = if (zbi.slot == .then_body)
                @ptrCast(sema.air_extra.items[zcx.end..][0..zcx.data.then_body_len])
            else
                @ptrCast(sema.air_extra.items[zcx.end + zcx.data.then_body_len ..][0..zcx.data.else_body_len]);
            try zarm.appendSlice(gpa, zsrc);
        } else if (zbi.slot == .case_body or zbi.slot == .switch_else) {
            // Switch arm (helper snapshot; loop_switch_br goes to the next step,
            // explicitly rejected first).
            if (zsyn_tags[@intFromEnum(zowner)] != .switch_br) return zTodo(null, "plant-switch-loop-nyi");
            try zSwitchArm(sema, zowner, zbi.slot, zbi.aux, &zarm);
        } else {
            const zp = zsyn_datas[@intFromEnum(zowner)].ty_pl.payload;
            const ztmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zbx = ztmp.extraData(Air.Block, zp);
            const zsrc: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[zbx.end..][0..zbx.data.body_len]);
            try zarm.appendSlice(gpa, zsrc);
        }
        var zarm_idx: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
        defer zarm_idx.deinit(gpa);
        for (zarm.items, 0..) |ainst, k| try zarm_idx.put(gpa, ainst, @intCast(k));
        // Candidate defs: non-TOP before the top-level container + non-TOP before the
        // in-arm suspend (the suspend point itself excluded).
        var zdefs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zdefs.deinit(gpa);
        for (orig_body.items) |dinst| {
            const dp = pos_of.get(dinst) orelse continue;
            if (dp >= zcpos) continue;
            if (isSegTop(zsyn_tags[@intFromEnum(dinst)])) continue;
            if (zsyn_tags[@intFromEnum(dinst)] == .alloc) continue; // var framing, not an SSA def
            try zdefs.append(gpa, dinst);
        }
        for (zarm.items, 0..) |dinst, k| {
            if (k >= zypos) break;
            if (isSegTop(zsyn_tags[@intFromEnum(dinst)])) continue;
            if (zsyn_tags[@intFromEnum(dinst)] == .alloc) continue; // var framing, not an SSA def
            try zdefs.append(gpa, dinst);
        }
        var zsyn_walker = RefWalker{ .sema = sema };
        const zsyn_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const zflat_len: u32 = @intCast(sema.air_instructions.len);
        for (zdefs.items) |def| {
            var zui: u32 = 0;
            while (zui < zflat_len) : (zui += 1) {
                const zuser: Air.Inst.Index = @enumFromInt(zui);
                if (zuser == def) continue;
                const zr = try zsyn_walker.visit(zuser, .{ .find = def });
                if (!zr.ok) return zTodo(null, "plant-nested-walk-nyi");
                if (!zr.found) continue;
                // Segment use points: after-in-arm-suspend = R region; after-top-level-container
                // = merge; everything else (before-in-arm-suspend / before-top-level-container /
                // the container itself / elsewhere in the same container) is first-item order,
                // no cross-suspend.
                var zcross = false;
                var zmerge = false;
                if (zarm_idx.get(zuser)) |zap| {
                    if (zap > zypos) zcross = true;
                } else if (pos_of.get(zuser)) |zup| {
                    if (zup > zcpos) {
                        zcross = true;
                        zmerge = true;
                    }
                } else if (outerTopPos(&survey, &pos_of, zuser)) |zop| {
                    if (zop != zcpos) return zTodo(null, "plant-nested-use-nyi");
                } else return zTodo(null, "plant-nested-use-nyi");
                if (!zcross) continue;
                // Same predicate (void / noreturn / non-scalars strictly rejected; pointers
                // and aggregates go to the next step).
                const zT = zsyn_air.typeOfIndex(def, ip);
                if (zT.toIntern() == .void_type) return zTodo(null, "plant-nested-void-nyi");
                if (zT.toIntern() == .noreturn_type) return zTodo(null, "plant-nested-noret-nyi");
                switch (zT.zigTypeTag(zcu)) {
                    .int, .float, .comptime_int, .comptime_float, .bool, .@"enum", .error_set => {},
                    else => {
                        log.debug("leaf {} nested scalar-nyi: def=%{} tag={s} user=%{} tag={s}", .{ func_index, @intFromEnum(def), @tagName(zsyn_tags[@intFromEnum(def)]), @intFromEnum(zuser), @tagName(zsyn_tags[@intFromEnum(zuser)]) });
                        return zTodo(null, "plant-nested-scalar-nyi");
                    },
                }
                // Dedupe: first-point recognition per (def,user) pair (merge use points take
                // the same triple over multiple paths; R-region use points are naturally
                // single-homed, other points necessarily classify as first-item order and skip).
                var zdup = false;
                for (spill_edges.items) |ze| {
                    if (ze.def == def and ze.user == zuser) {
                        zdup = true;
                        break;
                    }
                }
                if (zdup) continue;
                // Backstop for dangling direct off-arm use points (surface scope forbids direct
                // references; rare in well-formed AIR): a nested z_yield's value referenced
                // directly by an off-container use point -> the unsuspended path reads an
                // unmaterialized slot = silent garbage, explicitly rejected. straight-prefix
                // yields (positioned in pos_of) are unrestricted: straight lines suspend
                // unconditionally first, first entry always passes through their R-head
                // materialization, merge-load always valid.
                if (zmerge and zsyn_tags[@intFromEnum(def)] == .z_yield and pos_of.get(def) == null)
                    return zTodo(null, "plant-nested-yieldval-merge-nyi");
                try spill_edges.append(gpa, .{ .def = def, .user = zuser, .uchunk = zrid });
                if (zmerge) try z_merge_userset.put(gpa, zuser, {});
                const zgop = try spill_ty_of.getOrPut(gpa, def);
                if (!zgop.found_existing) {
                    zgop.value_ptr.* = zT;
                    try spill_defs.append(gpa, def);
                }
            }
        }
        // Value users of the suspend point itself (spill sees only top-level defs; nobody
        // classifies nested yields themselves, filled in here - if-expr br-operands / var
        // stores are all of this kind; without the fill, dangling consumption of markers
        // (P2 assertion fires, rollback)). void -> void_users rewrite; noreturn /
        // zero-width explicitly rejected (same predicate as spill); the rest register slots
        // + edges (bypassing the scalar gate - ResumeArg may be any type with bit width,
        // spill treats it the same); after-in-arm-suspend = R region (R-head
        // currently-loads + ymat materializes); after-top-level-container = merge (nested
        // yields directly referenced outside the container are theoretically unreachable,
        // explicitly rejected); everything else (before-suspend / before-container /
        // elsewhere) is first-item order, skip.
        {
            const zYT = zsyn_air.typeOfIndex(zyn.inst, ip);
            var zyui: u32 = 0;
            while (zyui < zflat_len) : (zyui += 1) {
                const zyuser: Air.Inst.Index = @enumFromInt(zyui);
                if (zyuser == zyn.inst) continue;
                const zyr = try zsyn_walker.visit(zyuser, .{ .find = zyn.inst });
                if (!zyr.ok) return zTodo(null, "plant-nested-walk-nyi");
                if (!zyr.found) continue;
                var zycross = false;
                var zymerge = false;
                if (zarm_idx.get(zyuser)) |zyap| {
                    if (zyap > zypos) zycross = true;
                } else if (pos_of.get(zyuser)) |zyup| {
                    if (zyup > zcpos) {
                        zycross = true;
                        zymerge = true;
                    }
                } else if (outerTopPos(&survey, &pos_of, zyuser)) |zyop| {
                    if (zyop != zcpos) return zTodo(null, "plant-nested-use-nyi");
                } else return zTodo(null, "plant-nested-use-nyi");
                if (!zycross) continue;
                if (zYT.toIntern() == .void_type) {
                    try void_users.append(gpa, .{ .def = zyn.inst, .user = zyuser, .uchunk = zrid });
                    continue;
                }
                if (zYT.toIntern() == .noreturn_type) return zTodo(null, "plant-nested-noret-nyi");
                // Zero-width same as above (same road as spill; currently-loaded R-region
                // values inside nested arms pass through too).
                if (zymerge) return zTodo(null, "plant-nested-yieldval-merge-nyi");
                var zy_dup = false;
                for (spill_edges.items) |ze| {
                    if (ze.def == zyn.inst and ze.user == zyuser) {
                        zy_dup = true;
                        break;
                    }
                }
                if (zy_dup) continue;
                try spill_edges.append(gpa, .{ .def = zyn.inst, .user = zyuser, .uchunk = zrid });
                const zygop = try spill_ty_of.getOrPut(gpa, zyn.inst);
                if (!zygop.found_existing) {
                    zygop.value_ptr.* = zYT;
                    try spill_defs.append(gpa, zyn.inst);
                    try yield_defs.put(gpa, zyn.inst, {});
                }
            }
        }
        log.debug("leaf {} nested spill: defs={} edges={} merge={}", .{ func_index, zdefs.items.len, spill_edges.items.len, z_merge_userset.count() });
    }
    // Resume semantics (clarified, no gate): every re-entry (first call / resume) executes
    // from the function head; the prologue (casted/pc_ptr/base/param-loads/result) always
    // recomputes + dispatches to R again - so prologue values are valid on all paths
    // (params used across suspends, result stores of non-void R all legal; l2b-r-done
    // proves it: the resume item re-runs the prologue and the result write lands
    // correctly). Only in-segment defs (e.g. a seg0 arithmetic value) used across
    // segments are garbage and must go through the frame (i.e. the spill gate). R-head's
    // rcasted/rpc/rfp re-derivation is redundant (prologue values are already valid;
    // TODO: reuse the prologue values).

    // Frame type: tuple {pc: u32, p0.., s0..} (param types come from .arg
    // self-description; spill slots appended at the tail (field = 1 + n_users + k); the
    // store side closes the loop with the same predicate in the same order.
    var frame_types: std.ArrayListUnmanaged(InternPool.Index) = .empty;
    defer frame_types.deinit(gpa);
    var frame_values: std.ArrayListUnmanaged(InternPool.Index) = .empty;
    defer frame_values.deinit(gpa);
    try frame_types.append(gpa, .u32_type);
    try frame_values.append(gpa, .none);
    {
        const datas_now = sema.air_instructions.items(.data);
        for (user_args.items) |ainst| {
            try frame_types.append(gpa, datas_now[@intFromEnum(ainst)].arg.ty.toType().toIntern());
            try frame_values.append(gpa, .none);
        }
    }
    // plant var framing: alloc slots (fixed frame zone, before spill slots; slot pointers
    // derived at entry).
    var alloc_slot_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty;
    defer alloc_slot_of.deinit(gpa);
    for (alloc_defs.items) |ad| {
        const a_ty = sema.air_instructions.items(.data)[@intFromEnum(ad)].ty.childType(zcu);
        try frame_types.append(gpa, a_ty.toIntern());
        try frame_values.append(gpa, .none);
        try alloc_slot_of.put(gpa, ad, @intCast(frame_types.items.len - 1));
    }
    for (spill_defs.items) |d| {
        try frame_types.append(gpa, spill_ty_of.get(d).?.toIntern());
        try frame_values.append(gpa, .none);
        try spill_slot_of.put(gpa, d, @intCast(frame_types.items.len - 1));
    }
    const frame_ty: Type = .fromInterned(try ip.getTupleType(gpa, pt.tid, .{
        .types = frame_types.items,
        .values = frame_values.items,
    }));
    const frame_ptr_ty = try pt.singleMutPtrType(frame_ty);
    const frame_ptr_ref = Air.internedToRef(frame_ptr_ty.toIntern());
    const u32_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern());

    var lw = LowerWriter{ .sema = sema };

    // Synthesize the prologue: address-class instructions (bitcast/field_ptr/base)
    // hoisted to the top level (LLVM dominance load-bearing: entry defs dominate the
    // whole function, cross-block references legal); the per-pass dispatch
    // (load/intcast/add/indirectbr) stays inside the entry block.
    const casted_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = frame_ptr_ref, .operand = frame_ref,
    } } });
    const pc_ptr_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
    } } });
    const base_idx = try lw.appendZLabelAddr(0, usize_ref);
    // param loads (once at top level; params are immutable, reloading on resume harmless;
    // synthesized unconditionally after deliveness - dead loads are LLVM-DCE's backstop,
    // saving a whole-AIR find scan per round; the comp side was unconditional all along,
    // isomorphic).
    var param_loads: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer param_loads.deinit(gpa);
    {
        var walker = RefWalker{ .sema = sema };
        for (user_args.items, 0..) |ainst, pi| {
            const field: u32 = @intCast(pi + 1);
            const a_ty = sema.air_instructions.items(.data)[@intFromEnum(ainst)].arg.ty.toType();
            const a_ref = Air.internedToRef(a_ty.toIntern());
            const a_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(a_ty)).toIntern());
            const fp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = a_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = field }),
            } } });
            const ld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = a_ref, .operand = fp.toRef(),
            } } });
            try param_loads.append(gpa, fp);
            try param_loads.append(gpa, ld);
            // Rewrite uses arg->load (full flat scan; no appends inside the walker, slices
            // stable).
            var j: u32 = 0;
            const flat_len2: u32 = @intCast(sema.air_instructions.len);
            while (j < flat_len2) : (j += 1) {
                const user: Air.Inst.Index = @enumFromInt(j);
                if (user == ainst) continue;
                const r = try walker.visit(user, .{ .replace = .{ .old = ainst, .new = ld.toRef() } });
                if (!r.ok) return false;
            }
        }
    }
    // Non-void R: pre-synthesize the result pointer (main body top level; ABI
    // load-bearing: resume re-calls leave parameter slots undef, cross-suspend values
    // must travel the frame, result_ptr derived once at entry stays valid).
    // Unwrap result_arg(?*anyopaque) -> *anyopaque -> bitcast *R.
    var result_ptr_ref: ?Air.Inst.Ref = null;
    var result_ptr_insts: [2]Air.Inst.Index = undefined;
    if (r_ty != .void_type) {
        const opt_any = try lw.appendInstIndex(.{ .tag = .optional_payload, .data = .{ .ty_op = .{
            .ty = anyopaque_ptr_ref, .operand = result_arg.toRef(),
        } } });
        const res_cast = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(Type.fromInterned(r_ty))).toIntern()),
            .operand = opt_any.toRef(),
        } } });
        result_ptr_ref = res_cast.toRef();
        result_ptr_insts = .{ opt_any, res_cast };
    }
    // Materialization (resume_mat): R-head currently-loads inside plantEmitRHead (see
    // ZYieldMat). Dispatch material (pc load/intcast/add): rebuilt inside the entry
    // block further below (see assembly next).

    // plant-label emission: expand suspend points in place. Layout (main body top-level
    // sequence, original order): [passthrough kept] prologue(casted/pc_ptr/base/
    // param_loads/result) entry: [pc load, intcast, add, z_indirectbr(target,[0,R1..]),
    // z_label(0)] orig_body as-is (z_yield expanded in place into suspend sequences; ret
    // expanded in place into completion sequences) tail: [z_label(EXIT) unified suspend
    // exit, ret.yielded]. Suspend sequence (at z_yield, replacing 1 instruction with N
    // in place; three-stage shape: suspend-store -> indirect_jump(exit) -> label l_k):
    // [z_labeladdr(R) address-take, sub(R-base), trunc u32, store pc, z_br(exit)] +
    // following [z_label(R) label] (the R body = following original instructions untouched
    // + loads pre-inserted). Design rationale: a suspend action must never end with ret -
    // ret terminates the function, leaving the following R bodies / unified tail nowhere
    // to land; it must return through the EXIT unified tail. Reloading the yield tail is
    // redundant; resume re-enters through the entry dispatch. R labeling (z_label(R)):
    // immediately after the suspend z_br (LLVM continue rule enters R's BB). Completion
    // sequence (at ret, expanded in place): [result store?, ret.done] (single tail ret,
    // true termination). Unified exit tail: [z_label(EXIT), ret.yielded] (suspends jump
    // here to return). spill: store immediately after def; R use points rewritten to
    // R-head loads (walker rewrite, after all appends finish). Main sequence assembly:
    // R id allocation (0 = first entry, suspend points numbered one by one) + prologue +
    // entry + orig as-is + z_yield/ret in-place expansion + walker rewrite. (The plant
    // scope gate moved before the post-spill zero-mutation zone, see above. Per-point
    // suspend numbers in z_rid_of.) R/EXIT/DONE ids are defined after the structure gate
    // (shared with nested synthesis); assemble the jump target table here:
    // [0, R1..RN, EXIT, DONE] (per-point numbers share the survey-order+1 source with
    // z_rid_of).
    var ids: std.ArrayListUnmanaged(u32) = .empty;
    defer ids.deinit(gpa);
    try ids.append(gpa, 0);
    for (survey.yields.items, 0..) |_, zk| try ids.append(gpa, @intCast(zk + 1));
    try ids.appendSlice(gpa, &.{ z_exit_id, z_done_id });
    // spill materials (plant version: store immediately after def, loads pre-inserted
    // after R labeling; key=(def,rid)). z_yield values across suspend: no value exists to
    // store at def time (resume values arrive at resume time), so skip store
    // pre-materialization; Task->frame loading happens inside R-head (see plantEmitRHead),
    // z_load_of backfilled by R-head's current load (the guard admits yield_defs).
    var z_store_mat: std.AutoHashMapUnmanaged(Air.Inst.Index, ZPlantMat) = .empty;
    defer z_store_mat.deinit(gpa);
    var z_load_of: std.AutoHashMapUnmanaged(Air.Inst.Index, ZPlantMat) = .empty;
    defer z_load_of.deinit(gpa);
    // Merge placement keys ((user,def) -> currently-load load before the use point;
    // multiple defs of the same user each get one key, each one triple).
    var z_merge_ld: std.AutoHashMapUnmanaged(ZUseKey, Air.Inst.Index) = .empty;
    defer z_merge_ld.deinit(gpa);
    // R-head placement keys ((user,def) -> this R's currently-loaded load; multiple
    // cross-segment edges of the same def each stay exact - z_load_of overwritten by the
    // last write per def would mischain an early-segment use point to a later-segment
    // load (use-before-def), see the yieldval-multi case).
    var z_r_ld: std.AutoHashMapUnmanaged(ZUseKey, Air.Inst.Index) = .empty;
    defer z_r_ld.deinit(gpa);
    for (spill_defs.items) |d| {
        if (yield_defs.contains(d)) continue; // Yield edges have no value at def time;
        // store pre-materialization skipped (R-head currently-loads).
        const T = spill_ty_of.get(d).?;
        const field = spill_slot_of.get(d).?;
        const t_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(T)).toIntern());
        const sfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = t_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = field }),
        } } });
        const sst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = sfp.toRef(), .rhs = d.toRef(),
        } } });
        try z_store_mat.put(gpa, d, .{ .fp = sfp, .ld = sst });
        const t_ref = Air.internedToRef(T.toIntern());
        const lfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = t_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = field }),
        } } });
        const lld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
            .ty = t_ref, .operand = lfp.toRef(),
        } } });
        try z_load_of.put(gpa, d, .{ .fp = lfp, .ld = lld });
    }
    // Entry material: pc load/intcast/add (inside the entry zone, the linear section at
    // the main body head; first entry executes by fall-through, indirectbr jumps away
    // after dispatch - later sections enter only through dispatch).
    const z_pc_idx = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = u32_ref, .operand = pc_ptr_idx.toRef(),
    } } });
    const z_pc_wide_idx = try lw.appendInstIndex(.{ .tag = .intcast, .data = .{ .ty_op = .{
        .ty = usize_ref, .operand = z_pc_idx.toRef(),
    } } });
    const z_target_idx = try lw.appendInstIndex(.{ .tag = .add, .data = .{ .bin_op = .{
        .lhs = base_idx.toRef(), .rhs = z_pc_wide_idx.toRef(),
    } } });
    const z_disp_idx = try lw.appendZIndirectBr(z_target_idx.toRef(), ids.items);
    // base address-taking (entry dispatch addend; labeled by the first z_label(0), see
    // assembly).
    const z_base_addr = try lw.appendZLabelAddr(0, usize_ref);
    // Assemble the main sequence: prologue pieces + entry zone + orig in-place expansion.
    // Suspend-sequence materials synthesized live per station (R address-take sub/trunc/
    // store one set per point: R numbers differ; label z_label(R) lands after the suspend
    // sequence - address-take/label separation: forward references legal, BBs built
    // lazily).
    // base bootstrapping: the address-taken z_labeladdr(0) always equals the first label's
    // address - the first label z_label(0) lands in the same BB right after
    // (bootstrapped, no pre-building needed; isomorphic with master label_addr forward
    // references).
    // Splice nested suspend points (per point; multiple points in one arm go in descending
    // pos order - expand the later point first so earlier indices don't move; different
    // arms never interfere; re-read the owner payload every round. Expand in place inside
    // the arm; container structure untouched. dual first shape: then/else arms each
    // [.., z_yield, ..] -> [.., seq, z_label(Rk), ..]. Copy old arms first to detach
    // (extra is read-only borrowed; later appends may reallocate); new payloads point back
    // at the owner (re-fetch data slices after appends, guarding against tags/extra
    // reallocation dangling).
    var znest: std.ArrayListUnmanaged(CfgSurvey.YieldSite) = .empty;
    defer znest.deinit(gpa);
    for (survey.yields.items) |zyn| {
        if (zyn.body == 0) continue;
        try znest.append(gpa, zyn);
    }
    std.mem.sort(CfgSurvey.YieldSite, znest.items, {}, struct {
        fn lt(_: void, a: CfgSurvey.YieldSite, b: CfgSurvey.YieldSite) bool {
            return a.pos > b.pos;
        }
    }.lt);
    for (znest.items) |zny| {
        const zrid = z_rid_of.get(zny.inst) orelse return zTodo(null, "plant-rid-missing");
        const zbi = survey.bodies.items[zny.body];
        const zowner = zbi.owner orelse return zTodo(null, "plant-orphan-nyi");
        const zotag = sema.air_instructions.items(.tag)[@intFromEnum(zowner)];
        const zcond = zbi.slot == .then_body or zbi.slot == .else_body;
        const zsw = zbi.slot == .case_body or zbi.slot == .switch_else;
        if (zcond and zotag != .cond_br) return zTodo(null, "plant-arm-mismatch");
        if (zbi.slot == .block_body and zotag != .block) return zTodo(null, "plant-arm-mismatch");
        if (zbi.slot == .loop_body and zotag != .loop) return zTodo(null, "plant-arm-mismatch");
        if (zsw and zotag != .switch_br) return zTodo(null, "plant-switch-loop-nyi");
        if (!zcond and zbi.slot != .block_body and zbi.slot != .loop_body and !zsw) return zTodo(null, "plant-arm-mismatch");
        var zold_then: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zold_then.deinit(gpa);
        var zold_else: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zold_else.deinit(gpa);
        var zold_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zold_body.deinit(gpa);
        var zold_sw: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zold_sw.deinit(gpa);
        var zhints: Air.CondBr.BranchHints = .{};
        if (zcond) {
            const zp = sema.air_instructions.items(.data)[@intFromEnum(zowner)].pl_op.payload;
            const ztmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zcx = ztmp.extraData(Air.CondBr, zp);
            zhints = zcx.data.branch_hints;
            const zthen: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[zcx.end..][0..zcx.data.then_body_len]);
            const zelse: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[zcx.end + zcx.data.then_body_len ..][0..zcx.data.else_body_len]);
            try zold_then.appendSlice(gpa, zthen);
            try zold_else.appendSlice(gpa, zelse);
        } else if (zsw) {
            try zSwitchArm(sema, zowner, zbi.slot, zbi.aux, &zold_sw);
        } else {
            const zp = sema.air_instructions.items(.data)[@intFromEnum(zowner)].ty_pl.payload;
            const ztmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zbx = ztmp.extraData(Air.Block, zp);
            const zmar: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[zbx.end..][0..zbx.data.body_len]);
            try zold_body.appendSlice(gpa, zmar);
        }
        // Synthesize the suspend sequence now (one set per point: R numbers differ;
        // definition points land inside the arm, before use points).
        const z_raddr = try lw.appendZLabelAddr(zrid, usize_ref);
        const z_off = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
            .lhs = z_raddr.toRef(), .rhs = base_idx.toRef(),
        } } });
        const z_off32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
            .ty = u32_ref, .operand = z_off.toRef(),
        } } });
        const z_st = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = pc_ptr_idx.toRef(), .rhs = z_off32.toRef(),
        } } });
        // R arm exits converge with a static direct jump (exit always labeled;
        // labeladdr+indirectbr retired).
        const z_exit = try lw.appendZBr(z_exit_id);
        const z_rmark = try lw.appendZLabel(zrid);
        const zypos: usize = zny.pos;
        var znew_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer znew_arm.deinit(gpa);
        // Arm source selection (three slots share the middle section): cond takes one side;
        // block/loop are singletons (loop payloads share the block shape); switch goes
        // through the helper snapshot.
        const ztgt = if (zcond) (if (zbi.slot == .then_body) &zold_then else &zold_else) else if (zbi.slot == .block_body or zbi.slot == .loop_body) &zold_body else &zold_sw;
        if (zypos >= ztgt.items.len or ztgt.items[zypos] != zny.inst) return zTodo(null, "plant-arm-mismatch");
        // Stores of pre-suspend defs inside the arm follow in place (top-level defs are
        // handled by the assembly's else arm); skip .alloc (framing leftover dead
        // instructions, isomorphic with top-level assembly; position accounting follows
        // original arm order, unaffected).
        for (ztgt.items[0..zypos]) |zainst| {
            if (sema.air_instructions.items(.tag)[@intFromEnum(zainst)] == .alloc) continue;
            try znew_arm.append(gpa, zainst);
            if (z_store_mat.get(zainst)) |zm| try znew_arm.appendSlice(gpa, &.{ zm.fp, zm.ld });
        }
        try znew_arm.appendSlice(gpa, &.{ z_raddr, z_off, z_off32, z_st, z_exit, z_rmark });
        // R-head loads emitted once for shared use (R-region use points; merge-set users
        // skipped, taking currently-load before the use point).
        const zymat: ?ZYieldMat = zYieldMatOf(&yield_defs, task_ty_opt, zny.inst, task_arg.toRef());
        if (!try plantEmitRHead(pt, sema, &lw, frame_ptr_ref, frame_ref, u32_ptr_ref, z_frame_field_pc, &spill_ty_of, &spill_slot_of, spill_edges.items, &z_load_of, &z_merge_userset, zrid, &znew_arm, zymat, &yield_defs, &z_r_ld)) return false;
        for (ztgt.items[zypos + 1 ..]) |zainst| {
            if (sema.air_instructions.items(.tag)[@intFromEnum(zainst)] == .alloc) continue;
            try znew_arm.append(gpa, zainst);
        }
        // Write back (three slots): cond reassembles both arms; block is a singleton;
        // switch rebuilds wholesale (helper).
        if (zcond) {
            const zin_then = zbi.slot == .then_body;
            const znew_pay = try sema.addExtra(Air.CondBr{
                .then_body_len = @intCast(if (zin_then) znew_arm.items.len else zold_then.items.len),
                .else_body_len = @intCast(if (zin_then) zold_else.items.len else znew_arm.items.len),
                .branch_hints = zhints,
            });
            const zother = if (zin_then) zold_else.items else zold_then.items;
            try sema.air_extra.ensureUnusedCapacity(gpa, znew_arm.items.len + zother.len);
            if (zin_then) {
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(znew_arm.items));
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zother));
            } else {
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zother));
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(znew_arm.items));
            }
            sema.air_instructions.items(.data)[@intFromEnum(zowner)].pl_op.payload = znew_pay;
        } else if (zbi.slot == .block_body or zbi.slot == .loop_body) {
            const znew_pay = try sema.addExtra(Air.Block{ .body_len = @intCast(znew_arm.items.len) });
            try sema.air_extra.ensureUnusedCapacity(gpa, znew_arm.items.len);
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(znew_arm.items));
            sema.air_instructions.items(.data)[@intFromEnum(zowner)].ty_pl.payload = znew_pay;
        } else {
            try zSwitchRewrite(sema, zowner, zbi.slot, zbi.aux, znew_arm.items);
        }
        log.debug("leaf {} nested splice: body{} slot={s} pos={} rid={}", .{ func_index, zny.body, @tagName(zbi.slot), zny.pos, zrid });
    }
    // Converge nested rets (direct rets in all non-main then/else/block/try/case/else/loop
    // arms -> [store?, jump DONE]; ret = valued completion, same for first-item/resume -
    // resume enters only R segments and never replays other arms. Operands across suspends
    // currently-load the triple (merge keys reused, dominance always holds); re-read arm
    // bodies after yield splicing, ord irrelevant).
    for (survey.bodies.items, 0..) |zrb, zrbi| {
        if (zrbi == 0) continue;
        const zrcond = zrb.slot == .then_body or zrb.slot == .else_body;
        if (!zrcond and zrb.slot != .block_body and zrb.slot != .loop_body and zrb.slot != .try_body and zrb.slot != .case_body and zrb.slot != .switch_else) continue; // Other slots already rejected by the pre-gate; nothing to do without ret
        const zrowner = zrb.owner orelse return zTodo(null, "plant-ret-orphan-nyi");
        var zrarm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zrarm.deinit(gpa);
        if (zrcond) {
            const zrp = sema.air_instructions.items(.data)[@intFromEnum(zrowner)].pl_op.payload;
            const zrtmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zrcx = zrtmp.extraData(Air.CondBr, zrp);
            const zrsrc: []const Air.Inst.Index = if (zrb.slot == .then_body)
                @ptrCast(sema.air_extra.items[zrcx.end..][0..zrcx.data.then_body_len])
            else
                @ptrCast(sema.air_extra.items[zrcx.end + zrcx.data.then_body_len ..][0..zrcx.data.else_body_len]);
            try zrarm.appendSlice(gpa, zrsrc);
        } else if (zrb.slot == .try_body) {
            // try arm (Sema error path: try_body is always the error-return section; user
            // suspends never land here - the ret operand is the in-arm error value,
            // linearly dominated within the arm, stored as-is; payload must keep the operand).
            const zrp = sema.air_instructions.items(.data)[@intFromEnum(zrowner)].pl_op;
            const zrtmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zrbx = zrtmp.extraData(Air.Try, zrp.payload);
            const zrsrc: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[zrbx.end..][0..zrbx.data.body_len]);
            try zrarm.appendSlice(gpa, zrsrc);
        } else if (zrb.slot == .case_body or zrb.slot == .switch_else) {
            // Switch arm (helper snapshot; loop_switch_br goes to the next step,
            // explicitly rejected first).
            const zrtag = sema.air_instructions.items(.tag)[@intFromEnum(zrowner)];
            if (zrtag != .switch_br) return zTodo(null, "plant-switch-loop-nyi");
            try zSwitchArm(sema, zrowner, zrb.slot, zrb.aux, &zrarm);
        } else {
            const zrp = sema.air_instructions.items(.data)[@intFromEnum(zrowner)].ty_pl.payload;
            const zrtmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zrbx = zrtmp.extraData(Air.Block, zrp);
            const zrsrc: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[zrbx.end..][0..zrbx.data.body_len]);
            try zrarm.appendSlice(gpa, zrsrc);
        }
        var zrhas = false;
        for (zrarm.items) |zrainst| {
            const zrt = sema.air_instructions.items(.tag)[@intFromEnum(zrainst)];
            if (zrt == .ret or zrt == .ret_safe) {
                zrhas = true;
                break;
            }
        }
        if (!zrhas) continue;
        var zrnew: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer zrnew.deinit(gpa);
        for (zrarm.items) |zrainst| {
            const zrt = sema.air_instructions.items(.tag)[@intFromEnum(zrainst)];
            if (zrt == .alloc) continue; // Framing leftover dead instruction, skipped
            // (isomorphic with top-level assembly).
            if (zrt != .ret and zrt != .ret_safe) {
                try zrnew.append(gpa, zrainst);
                continue;
            }
            // Resolve operands: cross-suspend edges currently-load the triple (merge keys;
            // walker reused), otherwise as-is (linearly dominated within the arm /
            // first-item order - resume never replays non-R segments).
            var zrref: Air.Inst.Ref = sema.air_instructions.items(.data)[@intFromEnum(zrainst)].un_op;
            for (spill_edges.items) |zre| {
                if (zre.user != zrainst) continue;
                const zrmm = try plantEmitMergeLoad(pt, sema, &lw, casted_idx, &spill_ty_of, &spill_slot_of, zre.def);
                try zrnew.appendSlice(gpa, &.{ zrmm.fp, zrmm.ld });
                try z_merge_ld.put(gpa, .{ .user = zre.user, .def = zre.def }, zrmm.ld);
                zrref = zrmm.ld.toRef();
            }
            if (result_ptr_ref) |zrrp| {
                const zrstore = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = zrrp, .rhs = zrref,
                } } });
                try zrnew.append(gpa, zrstore);
            }
            // R-done converges with a static direct jump to DONE (labeladdr+indirectbr
            // retired).
            const zrdone_jump = try lw.appendZBr(z_done_id);
            try zrnew.append(gpa, zrdone_jump);
        }
        if (zrcond) {
            const zrin_then = zrb.slot == .then_body;
            // Re-read the peer arm (yield splicing may have rewritten the same owner's
            // other arm; fetch contents live).
            const zrp2 = sema.air_instructions.items(.data)[@intFromEnum(zrowner)].pl_op.payload;
            const zrtmp2: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const zrcx2 = zrtmp2.extraData(Air.CondBr, zrp2);
            var zrother: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer zrother.deinit(gpa);
            const zrosrc: []const Air.Inst.Index = if (zrin_then)
                @ptrCast(sema.air_extra.items[zrcx2.end + zrcx2.data.then_body_len ..][0..zrcx2.data.else_body_len])
            else
                @ptrCast(sema.air_extra.items[zrcx2.end..][0..zrcx2.data.then_body_len]);
            try zrother.appendSlice(gpa, zrosrc);
            const zrnew_pay = try sema.addExtra(Air.CondBr{
                .then_body_len = @intCast(if (zrin_then) zrnew.items.len else zrother.items.len),
                .else_body_len = @intCast(if (zrin_then) zrother.items.len else zrnew.items.len),
                .branch_hints = zrcx2.data.branch_hints,
            });
            try sema.air_extra.ensureUnusedCapacity(gpa, zrnew.items.len + zrother.items.len);
            if (zrin_then) {
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zrnew.items));
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zrother.items));
            } else {
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zrother.items));
                sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zrnew.items));
            }
            sema.air_instructions.items(.data)[@intFromEnum(zrowner)].pl_op.payload = zrnew_pay;
        } else if (zrb.slot == .try_body) {
            // Write back try (operand kept as-is; body takes the converged sequence).
            const zrp3 = sema.air_instructions.items(.data)[@intFromEnum(zrowner)].pl_op;
            const zrnew_pay = try sema.addExtra(Air.Try{ .body_len = @intCast(zrnew.items.len) });
            try sema.air_extra.ensureUnusedCapacity(gpa, zrnew.items.len);
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zrnew.items));
            sema.air_instructions.items(.data)[@intFromEnum(zrowner)].pl_op = .{ .operand = zrp3.operand, .payload = zrnew_pay };
        } else if (zrb.slot == .case_body or zrb.slot == .switch_else) {
            // Write back switch (helper rebuilds wholesale; yield splicing may have
            // rewritten the same owner's other arms, the rebuild reads the current payload).
            try zSwitchRewrite(sema, zrowner, zrb.slot, zrb.aux, zrnew.items);
        } else {
            const zrnew_pay = try sema.addExtra(Air.Block{ .body_len = @intCast(zrnew.items.len) });
            try sema.air_extra.ensureUnusedCapacity(gpa, zrnew.items.len);
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(zrnew.items));
            sema.air_instructions.items(.data)[@intFromEnum(zrowner)].ty_pl.payload = zrnew_pay;
        }
        log.debug("leaf {} nested ret: body{} slot={s}", .{ func_index, zrbi, @tagName(zrb.slot) });
    }
    // Assemble the main body (orig in original order; z_yield expanded in place into
    // suspend sequences; ret expanded in place into completion sequences; spill stores
    // immediately after defs; R-head loads pre-inserted after R labeling).
    var z_main: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer z_main.deinit(gpa);
    // Keep passthrough (args/dbg/err_trace stay in the main body; isomorphic with comp's
    // top_kept discipline).
    for (orig_body.items) |inst| {
        const atag = sema.air_instructions.items(.tag)[@intFromEnum(inst)];
        switch (atag) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => try z_main.append(gpa, inst),
            else => {},
        }
    }
    // Land the prologue first (the dispatch addend base=labeladdr(0) is a forward
    // reference, labeled after dispatch lands. Entry dispatch jumps [l0,R..]; l0 is the
    // first section label after dispatch - dispatch is a terminator, so a label must
    // follow (otherwise straight-line bodies land in an already-terminated block, LLVM
    // no-BB). First entry jumps to l0 via dispatch (pc=0), resume jumps to R; no
    // fall-through.)
    const z_entry_lbl = try lw.appendZLabel(0);
    try z_main.appendSlice(gpa, &.{ casted_idx, pc_ptr_idx, base_idx });
    try z_main.appendSlice(gpa, param_loads.items);
    if (result_ptr_ref != null) try z_main.appendSlice(gpa, &result_ptr_insts);
    // plant var framing: alloc slot pointers (derived at entry - casted dominates the
    // whole function; frame memory is persistent, surviving across resumes; assembly
    // skips the original alloc instructions, the walker swaps everything to these pointers).
    var alloc_ptr_of: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty;
    defer alloc_ptr_of.deinit(gpa);
    for (alloc_defs.items) |ad| {
        const a_ty = sema.air_instructions.items(.data)[@intFromEnum(ad)].ty;
        const a_ref = Air.internedToRef(a_ty.toIntern());
        const field = alloc_slot_of.get(ad).?;
        const ap = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = a_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = field }),
        } } });
        try z_main.append(gpa, ap);
        try alloc_ptr_of.put(gpa, ad, ap);
    }
    // Entry zone: [pc load, intcast, add, indirectbr] (dispatch; immediately followed by
    // the first label l0).
    _ = z_base_addr;
    try z_main.appendSlice(gpa, &.{ z_pc_idx, z_pc_wide_idx, z_target_idx, z_disp_idx });
    try z_main.append(gpa, z_entry_lbl);
    // Expand orig in place (straight-line suspend points one by one: numbers from
    // z_rid_of, chains synthesized live).
    for (orig_body.items) |inst| {
        const atag = sema.air_instructions.items(.tag)[@intFromEnum(inst)];
        switch (atag) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => continue, // Already passed through
            .alloc => continue, // plant var framing: original instructions deleted, users
            // redirected to entry-derived slot pointers
            .z_yield => {
                const zrid = z_rid_of.get(inst) orelse return zTodo(null, "plant-yield-mismatch");
                // Synthesize the suspend chain live (one set per point: R numbers differ;
                // definition points land in the main body before use points).
                const z_raddr = try lw.appendZLabelAddr(zrid, usize_ref);
                const z_off = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
                    .lhs = z_raddr.toRef(), .rhs = base_idx.toRef(),
                } } });
                const z_off32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
                    .ty = u32_ref, .operand = z_off.toRef(),
                } } });
                const z_st = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = pc_ptr_idx.toRef(), .rhs = z_off32.toRef(),
                } } });
                // Unified suspend exit (suspends store pc then jump to the unified tail to
                // return). Straight-line R exits take the static direct jump (same as above).
                const z_exit = try lw.appendZBr(z_exit_id);
                try z_main.appendSlice(gpa, &.{ z_raddr, z_off, z_off32, z_st, z_exit });
                // Land the R label (following z_br in the same body; LLVM continue rule
                // enters R's BB).
                const z_rmark = try lw.appendZLabel(zrid);
                try z_main.append(gpa, z_rmark);
                // R-head loads emitted once for shared use (see plantEmitRHead; the merge set
                // is always empty for straight-line shapes).
                const zymat: ?ZYieldMat = zYieldMatOf(&yield_defs, task_ty_opt, inst, task_arg.toRef());
                if (!try plantEmitRHead(pt, sema, &lw, frame_ptr_ref, frame_ref, u32_ptr_ref, z_frame_field_pc, &spill_ty_of, &spill_slot_of, spill_edges.items, &z_load_of, &z_merge_userset, zrid, &z_main, zymat, &yield_defs, &z_r_ld)) return false;
            },
            .ret, .ret_safe => {
                // Completion sequence: result store (non-void R) + indirect jump to
                // completion (ret keeps only the single tail instruction of the main body:
                // before ret, indirect_jump to ldone first, then land the labeled ret).
                // ret directly referencing a spill def (`return x` shape): merge triple first,
                // the store takes the fresh ref (the walker rewrites only ret's own operands;
                // the copied-out res_store must sync the fresh key, otherwise it dangles on
                // the old def).
                var zret_ref: Air.Inst.Ref = sema.air_instructions.items(.data)[@intFromEnum(inst)].un_op;
                for (spill_edges.items) |zme| {
                    if (zme.user != inst) continue;
                    if (z_merge_userset.contains(zme.user)) {
                        const zmm = try plantEmitMergeLoad(pt, sema, &lw, casted_idx, &spill_ty_of, &spill_slot_of, zme.def);
                        try z_main.appendSlice(gpa, &.{ zmm.fp, zmm.ld });
                        try z_merge_ld.put(gpa, .{ .user = zme.user, .def = zme.def }, zmm.ld);
                        zret_ref = zmm.ld.toRef();
                    } else if (z_r_ld.get(.{ .user = inst, .def = zme.def })) |zrld| {
                        // R-region edge (`return x` directly referencing a cross-suspend value):
                        // R-head's current load already landed in the main body (yield assembles
                        // before ret, plantEmitRHead ran first), so sync the fresh key directly;
                        // a miss means a same-segment operand, as-is is legal.
                        zret_ref = zrld.toRef();
                    }
                }
                if (result_ptr_ref) |rp| {
                    const res_store = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                        .lhs = rp, .rhs = zret_ref,
                    } } });
                    try z_main.append(gpa, res_store);
                }
                // Static direct jump to done (definition point precedes use points; ldone
                // labeled at the tail).
                const z_done_jump = try lw.appendZBr(z_done_id);
                try z_main.append(gpa, z_done_jump);
            },
            else => {
                // Merge placement (merge-set use points: currently-load before the use point;
                // multiple defs of the same user each get one triple).
                for (spill_edges.items) |zme| {
                    if (zme.user != inst) continue;
                    if (!z_merge_userset.contains(zme.user)) continue;
                    const zmm = try plantEmitMergeLoad(pt, sema, &lw, casted_idx, &spill_ty_of, &spill_slot_of, zme.def);
                    try z_main.appendSlice(gpa, &.{ zmm.fp, zmm.ld });
                    try z_merge_ld.put(gpa, .{ .user = zme.user, .def = zme.def }, zmm.ld);
                }
                // The unified-exit tail always sits at the end (no line break after top-level
                // cond/switch/loop - LLVM genBody already relaxed the truncator criterion;
                // the cursor always rests at terminated arm ends).
                try z_main.append(gpa, inst);
                // spill stores immediately after defs.
                if (z_store_mat.get(inst)) |m| try z_main.appendSlice(gpa, &.{ m.fp, m.ld });
            },
        }
    }
    // Unified exit tail (main body tail; true termination): DONE first - fall-off
    // (completing without suspending; void implicit return / control tails passing
    // through) is done, semantics always right; non-void missing return is
    // upstream-illegal and never reaches here. [z_label(DONE), ret.done] is the sole
    // completion return point; [z_label(EXIT), ret.yielded] is the sole suspend return
    // point (order swap does not affect jumps).
    const z_done_lbl = try lw.appendZLabel(z_done_id);
    const z_dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
    const z_exit_lbl = try lw.appendZLabel(z_exit_id);
    const z_yret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = yielded_ref } });
    try z_main.appendSlice(gpa, &.{ z_done_lbl, z_dret, z_exit_lbl, z_yret });
    try lw.setMainBody(z_main.items);
    // walker rewrite (all appends finished, slices stable): void edges -> void_value;
    // spill edges -> R-head loads; param rewriting done before the narrow gate (arg->load).
    {
        var walker2 = RefWalker{ .sema = sema };
        for (void_users.items) |e| {
            const r = try walker2.visit(e.user, .{ .replace = .{ .old = e.def, .new = .void_value } });
            if (!r.ok) return false;
        }
        for (spill_edges.items) |e| {
            // Merge keys first (currently-load triple before the use point; multiple defs
            // of the same user each get their own key and value).
            if (z_merge_ld.get(.{ .user = e.user, .def = e.def })) |zmld| {
                const r = try walker2.visit(e.user, .{ .replace = .{ .old = e.def, .new = zmld.toRef() } });
                if (!r.ok) return false;
                continue;
            }
            // R-head keys second (multiple cross-segment edges of the same def each stay
            // exact; z_load_of's last-write-wins is unusable, see above).
            if (z_r_ld.get(.{ .user = e.user, .def = e.def })) |zrld| {
                const r = try walker2.visit(e.user, .{ .replace = .{ .old = e.def, .new = zrld.toRef() } });
                if (!r.ok) return false;
                continue;
            }
            return false; // R-region edges must pass through R-head currently-loading;
            // reaching here means missed assembly, clean reject (theoretically unreachable).
        }
        // plant var framing: swap all alloc users to entry-derived slot pointers (alloc
        // instructions are in no body anymore).
        for (alloc_defs.items) |ad| {
            const ap = alloc_ptr_of.get(ad).?;
            const a_flat: u32 = @intCast(sema.air_instructions.len);
            var a_i: u32 = 0;
            while (a_i < a_flat) : (a_i += 1) {
                const au: Air.Inst.Index = @enumFromInt(a_i);
                if (au == ad) continue;
                const ar = try walker2.visit(au, .{ .find = ad });
                if (!ar.ok) {
                    log.debug("leaf {} alloc-walk-nyi: alloc=%{} user=%{} tag={s}", .{ func_index, @intFromEnum(ad), @intFromEnum(au), @tagName(sema.air_instructions.items(.tag)[@intFromEnum(au)]) });
                    return false;
                }
                if (!ar.found) continue;
                const rr = try walker2.visit(au, .{ .replace = .{ .old = ad, .new = ap.toRef() } });
                if (!rr.ok) return false;
            }
        }
    }

    // Register the frame type (used by spawn / compositor inlined child frames; callers
    // skip unregistered callees). func + owner_nav dual keys (same as z_fn_user_ret_types;
    // body time may look up from either path).
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const on = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(on)), frame_ty.toIntern()) catch {};
    }

    log.debug("leaf {} lowered: plant-ok", .{func_index});
    return true;
}

/// Synthesize a compositor child call (callee + owned user args + the hidden triple;
/// params share the source with inner).
fn compChildCall(
    pt: Zcu.PerThread,
    sema: *Sema,
    lw: *LowerWriter,
    callee: Air.Inst.Ref,
    users: []const Air.Inst.Ref,
    task_r: Air.Inst.Ref,
    child_r: Air.Inst.Ref,
    null_r: Air.Inst.Ref,
) Zcu.SemaError!Air.Inst.Index {
    const gpa = pt.zcu.gpa;
    const n_new: usize = users.len + z_hidden_param_count;
    const call_pay = try sema.addExtra(Air.Call{ .args_len = @intCast(n_new) });
    try sema.air_extra.ensureUnusedCapacity(gpa, n_new);
    for (users) |a| sema.air_extra.appendAssumeCapacity(@intFromEnum(a));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(task_r));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(child_r));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(null_r));
    return lw.appendInstIndex(.{ .tag = .call, .data = .{ .pl_op = .{
        .operand = callee, .payload = call_pay,
    } } });
}


/// Cross-segment reference check: an in-segment inst's data refs may point only at (1)
/// same-segment defs (map remap), (2) main-body passthrough insts (arg/dbg etc.), (3)
/// interned constants/globals (no inst index). Pointing at another segment's def
/// (= surviving across 1+ z_calls) -> true (reject). T7a gates body shapes on data
/// inlining; refs live only in data.

/// Expand the pure-forwarding compositor. Body shape = [3 hidden args, dbg passthrough,
/// z_callxK, ret]; comp R and callee R are always void; user params / ordinary code /
/// ordinary calls / multi-segment other shapes rejected. Each z_call takes dual blocks
/// (drive = child-frame reset + param stores + first call / resume = re-call, ids 2i /
/// 2i+1); done chains via br to the next drive, ending with final ret.done. Dispatch /
/// address deltas use the same machine as leaf. true on success; false on shape mismatch
/// (caller skips, leftover markers preserve the baseline). union slots take max sizing
/// (children/zres single-slot sharing rule: largest size wins, ties broken by larger
/// alignment).
    // D: post-segment store targets must be the Sema result chain
    // (bitcast<-optional_payload<-result_arg; cloning always swaps in a fresh dest,
    // semantics conserved; other shapes -> 5c). Read-only, zero mutation; may return
    // false at gate time.
    fn destIsResultChain(sema: *Sema, dest: Air.Inst.Ref, result_arg: ?Air.Inst.Index) bool {
        const ra = result_arg orelse return false;
        const di = dest.toIndexAllowNone() orelse return false;
        const dtags = sema.air_instructions.items(.tag);
        const ddatas = sema.air_instructions.items(.data);
        if (dtags[@intFromEnum(di)] != .bitcast) return false;
        const mid = ddatas[@intFromEnum(di)].ty_op.operand.toIndexAllowNone() orelse return false;
        if (dtags[@intFromEnum(mid)] != .optional_payload) return false;
        const src = ddatas[@intFromEnum(mid)].ty_op.operand.toIndexAllowNone() orelse return false;
        return src == ra;
    }
fn zMaxUnionTy(cur: ?Type, cand: Type, zcu: *const Zcu) Type {
    const c = cur orelse return cand;
    const cs = cand.abiSize(zcu);
    const ms = c.abiSize(zcu);
    if (cs == ms) {
        const ca = cand.abiAlignment(zcu).toByteUnits() orelse 0;
        const ma = c.abiAlignment(zcu).toByteUnits() orelse 0;
        if (ca > ma) return cand;
        return c;
    }
    if (cs > ms) return cand;
    return c;
}

/// plant-comp pure-data instruction predicate (no side effects + no control + non-call;
/// store/calls/control flow all excluded). Pre/post segment placement differs
/// semantically (pre segments run once on first entry, post segments recompute on every
/// completion - pure hence idempotent); the predicate is shared. Pure-decoration
/// dbg_stmt/empty always included (Sema emits per statement, present in both straight
/// segments and arms; same set as isSegTop).
fn compPureData(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .load,
        .add, .add_safe, .add_optimized, .add_wrap, .add_sat,
        .sub, .sub_safe, .sub_optimized, .sub_wrap, .sub_sat,
        .mul, .mul_safe, .mul_optimized, .mul_wrap, .mul_sat,
        .div_trunc, .div_trunc_optimized, .div_floor, .div_floor_optimized,
        .div_exact, .div_exact_optimized, .rem, .rem_optimized, .mod, .mod_optimized,
        .shl, .shl_exact, .shr, .shr_exact, .min, .max,
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq,
        .cmp_lt_optimized, .cmp_lte_optimized, .cmp_eq_optimized,
        .cmp_gte_optimized, .cmp_gt_optimized, .cmp_neq_optimized,
        .bool_and, .bool_or, .bit_and, .bit_or, .xor, .not,
        .neg, .neg_optimized, .trunc, .intcast, .intcast_safe, .bitcast,
        // Pure decoration (no value semantics; plant re-runs identically, zero liveness
        // impact):
        .dbg_stmt, .dbg_empty_stmt,
        => true,
        else => false,
    };
}

/// early-exit: recognize the single early block before the first station (read-only,
/// zero mutation; other shapes -> null, the gate rejects as-is). Shape: void block
/// [not? + cond], cond = not(arg)/arg (a user param), then = ret constant (+dbg, other
/// shapes rejected), else = br out of the block (+dbg).
const ZEarlyExit = struct {
    blk: Air.Inst.Index,
    arg_pi: u32, // param ordinal (field=pi, pc takes 0; isomorphic with prologue)
    arg_ty: Type,
    is_not: bool,
    ret_payload: Air.Inst.Ref, // ret constant; .void_value on void early exit
};
fn zEarlyExitOf(sema: *Sema, blk: Air.Inst.Index, main_body: []const Air.Inst.Index, n_users: u32) ?ZEarlyExit {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const bex = tmp.extraData(Air.Block, datas[@intFromEnum(blk)].ty_pl.payload);
    const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
    var eff: [2]Air.Inst.Index = undefined;
    var n: usize = 0;
    for (bbody) |bi| {
        const t = tags[@intFromEnum(bi)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (n >= 2) {
            return null;
        }
        eff[n] = bi;
        n += 1;
    }
    if (n == 0) {
        return null;
    }
    const co = eff[n - 1];
    if (tags[@intFromEnum(co)] != .cond_br) {
        return null;
    }
    const cond_op = datas[@intFromEnum(co)].pl_op.operand;
    var is_not = false;
    var arg_idx: Air.Inst.Index = undefined;
    if (n == 2) {
        const pre = eff[0];
        if (tags[@intFromEnum(pre)] != .not) {
            return null;
        }
        if ((cond_op.toIndexAllowNone() orelse return null) != pre) {
            return null;
        }
        arg_idx = datas[@intFromEnum(pre)].ty_op.operand.toIndexAllowNone() orelse return null;
        is_not = true;
    } else {
        arg_idx = cond_op.toIndexAllowNone() orelse return null;
    }
    if (tags[@intFromEnum(arg_idx)] != .arg) {
        return null;
    }
    var pi: u32 = 0;
    for (main_body) |mb| {
        if (tags[@intFromEnum(mb)] != .arg) continue;
        pi += 1;
        if (mb == arg_idx) break;
    } else return null;
    if (pi > n_users) {
        return null;
    } // Non-user param (hidden param) -> reject
    const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(co)].pl_op.payload);
    const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
    const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
    var ret_op: ?Air.Inst.Ref = null;
    for (then_b) |ti| {
        const t = tags[@intFromEnum(ti)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (ret_op != null) {
            return null;
        }
        if (t != .ret and t != .ret_safe) {
            return null;
        }
        ret_op = datas[@intFromEnum(ti)].un_op;
    }
    const rp = ret_op orelse {
        return null;
    };
    if (rp != .void_value) {
        if ((sema.resolveValue(rp) catch return null) == null) {
            return null;
        }
    }
    var br_ok = false;
    for (else_b) |ei| {
        const t = tags[@intFromEnum(ei)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (br_ok) {
            return null;
        }
        if (t != .br) {
            return null;
        }
        if (datas[@intFromEnum(ei)].br.block_inst != blk) {
            return null;
        }
        br_ok = true;
    }
    if (!br_ok) {
        return null;
    }
    return .{ .blk = blk, .arg_pi = pi, .arg_ty = datas[@intFromEnum(arg_idx)].arg.ty.toType(), .is_not = is_not, .ret_payload = rp };
}

/// Build the reachable-body-member set (main_body + container kids DFS; lets comp gates
/// filter orphan references when scanning). Orphans (Sema inlining leftovers like br:
/// after `break :blk value` inlines the value, the br instruction stays in flat but in no
/// body list) are not true use points - full flat scans would wrongly reject
/// cross-segment defs referenced by orphans (bnd-nested-block proves it: an orphan br
/// operand = a segment mul). zAssertKids covers blocks/cond/loop/try/dbg_inline; switch
/// arms under-covered (comp admits switch-less containers; later shapes cover).
fn zReachableSet(
    sema: *Sema,
    main_body: []const Air.Inst.Index,
    set: *std.AutoHashMapUnmanaged(Air.Inst.Index, void),
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var bodies: std.ArrayListUnmanaged([]const Air.Inst.Index) = .empty;
    defer bodies.deinit(gpa);
    try bodies.append(gpa, main_body);
    var bi: usize = 0;
    while (bi < bodies.items.len) : (bi += 1) {
        const tags = sema.air_instructions.items(.tag);
        for (bodies.items[bi]) |inst| {
            try set.put(gpa, inst, {});
            // Expand switch arms (comp switch container; zAssertKids fixed slots cannot
            // hold multiple arms).
            const itag = tags[@intFromEnum(inst)];
            if (itag == .switch_br or itag == .loop_switch_br) {
                const tmp_s: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                const usw = tmp_s.unwrapSwitch(inst);
                var it = usw.iterateCases();
                while (it.next()) |c| try bodies.append(gpa, c.body);
                try bodies.append(gpa, it.elseBody());
                continue;
            }
            const kids = zAssertKids(sema, inst) orelse continue;
            if (kids.n >= 1) try bodies.append(gpa, kids.b[0]);
            if (kids.n >= 2) try bodies.append(gpa, kids.b[1]);
        }
    }
}

/// Expand early-exit containers (an `if (pred) return C;` straight-through container
/// inside comp flat segments; foundation of the container family). Shape: block body
/// minus dbg = [predicate chain..., cond_br]; cond_br then arm = [dbg*, ret constant],
/// else arm = [dbg*, br to own block]. Predicate chain = allowlisted pure-read
/// instructions (compPureData + sfp field-take family); operand source constraints are
/// not self-checked: segment-def references are auto-rejected by the segment-dominance
/// gate (chain members outside the segment -> outside), .arg remaps through
/// params-take-frame (entry frame loads dominate the whole function), z_task derives
/// from the emission chain head. Expansion (LLVM native computed-goto isomorphic):
/// chain + cond land in the segment flow (the container skeleton goes
/// orphan-unreachable); cond payload rebuilt as then=[res_store?(C) + z_br(DONE)]
/// else=[z_br(CONT)], z_label(CONT) continues the line - multi-container chaining,
/// values travel result_ptr, static jumps, zero select. ret payload must be constant
/// (resolveValue non-null) or void (runtime-delivered values are other shapes).
const ZEarlyRet = struct {
    blk: Air.Inst.Index,
    /// then delivered value (ret operand; .void_value for void R).
    ret_payload: Air.Inst.Ref,
    /// z_task defs referenced by the predicate chain (the emission chain head derives
    /// bitcast(task_arg) per def).
    tasks: std.ArrayListUnmanaged(Air.Inst.Index),
};

/// Recognize safety-assertion blocks (guard blocks) (read-only, zero mutation; other
/// shapes -> false). Shape: a block wrapping a single cond, one arm a single br, the
/// other arm ending with unreach (cold-path divergence); both arms flat (no nested
/// control / no ret / no z control markers; ordinary calls allowed - outOfBounds is an
/// instance). Semantics: assertion-style guards (Sema bounds-checks take this shape;
/// user `if (x) unreachable` is isomorphic). Emitting the straight-line segment flow
/// verbatim is correct (both arms of the in-block cond form their own LLVM BBs,
/// isomorphic with catch containers; verbatim emission preserves the inner CFG; operands
/// are always Sema-adjacent (check hugs access), in-order emission keeps dominance
/// valid, with emission-order cross-checking as backstop). Mutually exclusive with
/// expansion (expansion then = ret delivery, guard arms = unreach divergence, naturally
/// disjoint).
fn zGuardOf(sema: *Sema, blk: Air.Inst.Index) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(blk)] != .block) return false;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const bex = tmp.extraData(Air.Block, datas[@intFromEnum(blk)].ty_pl.payload);
    if (bex.data.body_len != 1) return false;
    const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
    const cond = bbody[0];
    if (tags[@intFromEnum(cond)] != .cond_br) return false;
    const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
    const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
    const isBrArm = struct {
        fn f(tg: []const Air.Inst.Tag, arm: []const Air.Inst.Index) bool {
            if (arm.len != 1) return false;
            return tg[@intFromEnum(arm[0])] == .br;
        }
    }.f;
    const isColdArm = struct {
        fn f(tg: []const Air.Inst.Tag, arm: []const Air.Inst.Index) bool {
            if (arm.len == 0) return false;
            const lt = tg[@intFromEnum(arm[arm.len - 1])];
            if (lt != .unreach) return false;
            for (arm) |m| {
                switch (tg[@intFromEnum(m)]) {
                    .@"z_call", .@"z_yield", .@"z_spawn", .@"z_resume", .@"z_cancel",
                    .ret, .ret_safe, .block, .cond_br, .loop, .switch_br, .loop_switch_br => return false,
                    else => {},
                }
            }
            return true;
        }
    }.f;
    const t_br = isBrArm(tags, then_b);
    const e_br = isBrArm(tags, else_b);
    if (t_br == e_br) return false; // Must have exactly one br arm (dual br / zero br ->
    // other shapes)
    if (t_br) return isColdArm(tags, else_b);
    return isColdArm(tags, then_b);
}

/// Decide guard-block membership (read-only): user lands in some guard body tree (block
/// body / cond / both-arm members; two flat guard levels are complete, nesting is never
/// guard). Used to skip in-segment-gate edges.
fn zInGuard(sema: *Sema, guards: []const Air.Inst.Index, user: Air.Inst.Index) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    for (guards) |g| {
        const bex = tmp.extraData(Air.Block, datas[@intFromEnum(g)].ty_pl.payload);
        const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
        for (bbody) |m| {
            if (m == user) return true;
            if (tags[@intFromEnum(m)] != .cond_br) continue;
            const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(m)].pl_op.payload);
            const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
            for (then_b) |a| if (a == user) return true;
            const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
            for (else_b) |a| if (a == user) return true;
        }
    }
    return false;
}

/// Fork predicate for single-cond wrapper blocks (read-only): true when the then arm holds
/// real code (non-dbg / non-ret). The old single-layer skip carries only bare-ret arms;
/// arms carrying real code (errdefer inline bodies) must go through expansion; the fork's
/// mutual exclusion keeps bare shapes behavior-identical.
fn zThenHasBody(sema: *Sema, cond: Air.Inst.Index) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(cond)] != .cond_br) return false;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
    for (then_b) |ti| {
        const t = tags[@intFromEnum(ti)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt or t == .ret or t == .ret_safe) continue;
        return true;
    }
    return false;
}

/// Early-exit container predicate-chain allowlist (read-only; RefWalker already covers
/// operand visits, remap safe).
fn zEarlyRetPure(tag: Air.Inst.Tag) bool {
    return compPureData(tag) or switch (tag) {
        .struct_field_ptr_index_0,
        .struct_field_ptr_index_1,
        .struct_field_ptr_index_2,
        .struct_field_ptr_index_3,
        => true,
        else => false,
    };
}

/// Validate an early-exit container (read-only, zero mutation; non-shapes -> null, the
/// caller rejects as-is). bbody borrows stay inside this function, stable with zero
/// appends. tasks collection: defs in the chain referencing z_tasks (deduped; copied
/// owned, caller deinits).
fn zEarlyRetOf(sema: *Sema, blk: Air.Inst.Index, z_tasks: []const Air.Inst.Index) Zcu.SemaError!?ZEarlyRet {
    const gpa = sema.gpa;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    if (tags[@intFromEnum(blk)] != .block) return null;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const bex = tmp.extraData(Air.Block, datas[@intFromEnum(blk)].ty_pl.payload);
    const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
    if (bbody.len == 0) return null;
    const cond = bbody[bbody.len - 1];
    if (tags[@intFromEnum(cond)] != .cond_br) return null;
    // Validate both arms first (before tasks collection; zero allocation, zero leak;
    // then = ret constant / else = br to own block).
    const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
    const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
    var ret_op: ?Air.Inst.Ref = null;
    var then_nret: usize = 0; // then real-code count (errdefer inline bodies; always 0 for
    // bare-ret shapes)
    for (then_b) |ti| {
        const t = tags[@intFromEnum(ti)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (t == .ret or t == .ret_safe) {
            if (ret_op != null) return null;
            ret_op = datas[@intFromEnum(ti)].un_op;
            continue;
        }
        if (ret_op != null) return null; // Delivery must end the arm (no real code after ret)
        // then real-code allowlist (errdefer inline bodies / err trace write chains):
        // pure data + store(_safe) + the ordinary call family; markers (suspends) banned
        // from arms - the expansion zone is an R-road re-run section with no dispatch
        // load-bearing.
        if (t == .@"z_call" or t == .z_yield or t == .z_spawn or t == .z_resume or t == .z_cancel) return null;
        if (!zEarlyRetPure(t) and t != .store and t != .store_safe and
            t != .call and t != .call_never_tail and t != .call_always_tail and t != .call_never_inline) return null;
        then_nret += 1;
    }
    const rp = ret_op orelse return null;
    if (rp != .void_value) {
        if ((sema.resolveValue(rp) catch return null) == null) return null;
    }
    var br_ok = false;
    for (else_b) |ei| {
        const t = tags[@intFromEnum(ei)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (br_ok) return null;
        if (t != .br) return null;
        if (datas[@intFromEnum(ei)].br.block_inst != blk) return null;
        br_ok = true;
    }
    if (!br_ok) return null;
    // Predicate-chain allowlist + z_task reference collection (the allowlist is the only
    // failure point; deinit then null, zero leak).
    var tasks: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer tasks.deinit(gpa);
    for (bbody[0 .. bbody.len - 1]) |bi| {
        const t = tags[@intFromEnum(bi)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt) continue;
        if (!zEarlyRetPure(t)) {
            tasks.deinit(gpa);
            return null;
        }
        // Collect in-chain z_task references (derivation source for the emission chain
        // head; RefWalker find fetches live, stable with zero appends).
        var walker = RefWalker{ .sema = sema };
        for (z_tasks) |zd| {
            const rr = try walker.visit(bi, .{ .find = zd });
            if (!rr.ok) return null;
            if (!rr.found) continue;
            var dup = false;
            for (tasks.items) |t2| if (t2 == zd) {
                dup = true;
                break;
            };
            if (!dup) try tasks.append(gpa, zd);
        }
    }
    // Collect in-chain z_task references from then real code the same way (they take
    // replace together at emission; the allowlist already verified data mutation safe).
    for (then_b) |ti| {
        const t = tags[@intFromEnum(ti)];
        if (t == .dbg_stmt or t == .dbg_empty_stmt or t == .ret or t == .ret_safe) continue;
        var walker = RefWalker{ .sema = sema };
        for (z_tasks) |zd| {
            const rr = try walker.visit(ti, .{ .find = zd });
            if (!rr.ok) return null;
            if (!rr.found) continue;
            var dup = false;
            for (tasks.items) |t2| if (t2 == zd) {
                dup = true;
                break;
            };
            if (!dup) try tasks.append(gpa, zd);
        }
    }
    // Keep then real code from escaping (isomorphic with segment-gate (1)): after
    // expansion the real code lands inside the R-road then arm; its SSA defs must not
    // leave the arm (store/call effects travel memory/globals; dbg use points exempted,
    // same as the segment gate). RefWalker never enters container bodies - off-body
    // top-level use points fully covered (!ok explicitly rejects); nested-region use
    // points belong to their container gates / P2 assertions. False rejects (orphan
    // references) acceptable, false admits never.
    if (then_nret > 0) {
        for (then_b) |ti| {
            const t = tags[@intFromEnum(ti)];
            if (t == .dbg_stmt or t == .dbg_empty_stmt or t == .ret or t == .ret_safe) continue;
            var walker = RefWalker{ .sema = sema };
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var ui: u32 = 0;
            while (ui < flat_len) : (ui += 1) {
                const user: Air.Inst.Index = @enumFromInt(ui);
                if (user == ti) continue;
                var in_arm = false;
                for (then_b) |aj| if (aj == user) {
                    in_arm = true;
                    break;
                };
                if (in_arm) continue;
                const rr = try walker.visit(user, .{ .find = ti });
                if (!rr.ok) return null;
                if (!rr.found) continue;
                switch (tags[@intFromEnum(user)]) {
                    .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                    else => return null,
                }
            }
        }
    }
    return .{ .blk = blk, .ret_payload = rp, .tasks = tasks };
}

/// Recognize catch containers (bnd-try-yield: try/catch expressions flattened into a
/// container - body = ordinary fallible call + is_non_err + cond_br two-road convergence
/// (then takes the payload, else writes err trace then the catch default), both arms br
/// valued out of the container; no suspends, no z_call. After recognition the container
/// emits as-is (R0 zone); the container result (block value) frames across suspends (4b/4d
/// registration reused, zero new machinery). Other shapes -> false, zero mutation.
fn zCatchOf(sema: *Sema, blk: Air.Inst.Index) bool {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const pay = datas[@intFromEnum(blk)].ty_pl.payload;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const ex = tmp.extraData(Air.Block, pay);
    if (ex.data.body_len < 3) return false;
    const nbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[ex.end..][0..ex.data.body_len]);
    // The body must end with cond_br; body scan allowlists + exactly one ordinary
    // call / is_non_err.
    const cond = nbody[nbody.len - 1];
    if (tags[@intFromEnum(cond)] != .cond_br) return false;
    var n_call: usize = 0;
    var n_err: usize = 0;
    var fcall: Air.Inst.Index = undefined;
    for (nbody) |nb| {
        switch (tags[@intFromEnum(nb)]) {
            .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                n_call += 1;
                fcall = nb;
            },
            .is_non_err => n_err += 1,
            .dbg_stmt, .dbg_empty_stmt, .cond_br, .save_err_return_trace_index => {},
            else => return false,
        }
    }
    if (n_call != 1 or n_err != 1) return false;
    // is_non_err judges the call directly; the cond_br operand judges is_non_err directly.
    const eno = datas[@intFromEnum(cond)].pl_op.operand.toIndex() orelse return false;
    if (tags[@intFromEnum(eno)] != .is_non_err) return false;
    if (datas[@intFromEnum(eno)].un_op.toIndex() != fcall) return false;
    // Read both arms (then/else body index tables).
    const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
    const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
    const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len..][0..cx.data.else_body_len]);
    if (then_b.len == 0 or else_b.len == 0) return false;
    // then arm: at most unwrap_errunion_payload + tail br (valued, target = blk).
    const t_tail = then_b[then_b.len - 1];
    if (tags[@intFromEnum(t_tail)] != .br) return false;
    if (datas[@intFromEnum(t_tail)].br.block_inst != blk) return false;
    if (datas[@intFromEnum(t_tail)].br.operand == .none) return false;
    for (then_b[0 .. then_b.len - 1]) |ai| {
        const t2 = tags[@intFromEnum(ai)];
        if (t2 == .dbg_stmt or t2 == .dbg_empty_stmt) continue;
        if (t2 == .unwrap_errunion_payload) {
            if (datas[@intFromEnum(ai)].ty_op.operand.toIndex() != fcall) return false;
            continue;
        }
        return false;
    }
    // else arm: err-path write chain (unwrap_errunion_err / err trace family) + tail br
    // (valued, target = blk).
    const e_tail = else_b[else_b.len - 1];
    if (tags[@intFromEnum(e_tail)] != .br) return false;
    if (datas[@intFromEnum(e_tail)].br.block_inst != blk) return false;
    if (datas[@intFromEnum(e_tail)].br.operand == .none) return false;
    var saw_erru = false;
    for (else_b[0 .. else_b.len - 1]) |ai| {
        const t2 = tags[@intFromEnum(ai)];
        if (t2 == .dbg_stmt or t2 == .dbg_empty_stmt) continue;
        if (t2 == .unwrap_errunion_err) {
            if (datas[@intFromEnum(ai)].ty_op.operand.toIndex() != fcall) return false;
            saw_erru = true;
            continue;
        }
        if (t2 == .save_err_return_trace_index or t2 == .err_return_trace or
            t2 == .struct_field_ptr_index_0 or t2 == .struct_field_ptr_index_1 or
            t2 == .store or t2 == .store_safe or t2 == .bitcast)
        {
            continue;
        }
        return false;
    }
    if (!saw_erru) return false;
    return true;
}

/// Emit the segment flow: append each member as-is; on an early-exit container
/// placeholder (erets hit) -> expand: chain-head z_task derivation (bitcast(task_arg);
/// the task_arg entry parameter dominates everything) + predicate chain as-is (in-chain
/// z_task references already remapped) + cond payload rebuilt as then=[res_store?(C) +
/// z_br(DONE)] else=[z_br(CONT)] + z_label(CONT) continuing the line (native cond_br
/// arms each form their own LLVM BB; multi-container chained CONT). Container skeletons
/// (block/br/ret as-is) go orphan-unreachable with zero residue. Values travel
/// result_ptr (store inside the then arm, dominance always holds), static jumps, zero
/// select - computed-goto isomorphic. F12: bbody/ocx borrows are used right after
/// reading; all addExtra/append come after (reallocation-safe).
fn emitSegFlow(
    pt: Zcu.PerThread,
    sema: *Sema,
    lw: *LowerWriter,
    z_main: *std.ArrayListUnmanaged(Air.Inst.Index),
    erets: []const ZEarlyRet,
    r_ty: Type,
    result_ptr_ref: ?Air.Inst.Ref,
    done_id: u32,
    task_ref: Air.Inst.Ref,
    list: []const Air.Inst.Index,
    cont: *u32,
) Zcu.SemaError!void {
    const gpa = pt.zcu.gpa;
    for (list) |inst| {
        var er: ?*const ZEarlyRet = null;
        for (erets) |*e| {
            if (e.blk == inst) {
                er = e;
                break;
            }
        }
        const e = er orelse {
            try z_main.append(gpa, inst);
            continue;
        };
        const cid = cont.*;
        cont.* += 1;
        const datas = sema.air_instructions.items(.data);
        const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const bex = tmp.extraData(Air.Block, datas[@intFromEnum(e.blk)].ty_pl.payload);
        const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
        const cond = bbody[bbody.len - 1];
        // Borrow then real code (F12: derive before addExtra, exhaust before addExtra;
        // extra is only interleaved by appendInstIndex (instructions zone), never moved).
        const ocx0 = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
        const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[ocx0.end..][0..ocx0.data.then_body_len]);
        // Derive chain-head z_tasks (per def; remap in-chain references - chain members
        // are reachable only at expansion points, mutating data is safe).
        for (e.tasks.items) |td| {
            const tty = sema.air_instructions.items(.data)[@intFromEnum(td)].ty_op.ty;
            const bc = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = tty, .operand = task_ref,
            } } });
            try z_main.append(gpa, bc);
            var walker = RefWalker{ .sema = sema };
            for (bbody[0 .. bbody.len - 1]) |m| {
                const rr = try walker.visit(m, .{ .replace = .{ .old = td, .new = bc.toRef() } });
                if (!rr.ok) unreachable; // Same input already verified at the gate section
                // (allowlist); deterministic re-runs must be ok
            }
            // Take replace together for then real code too (landing in the same R-road then
            // arm after expansion; ret becomes res_store, nothing else changes).
            for (then_b) |m| {
                const mt = sema.air_instructions.items(.tag)[@intFromEnum(m)];
                if (mt == .dbg_stmt or mt == .dbg_empty_stmt or mt == .ret or mt == .ret_safe) continue;
                const rr = try walker.visit(m, .{ .replace = .{ .old = td, .new = bc.toRef() } });
                if (!rr.ok) unreachable; // Same input already verified at the gate section
                // (allowlist); deterministic re-runs must be ok
            }
        }
        // Predicate chain (with dbg) lands in the segment flow as-is.
        try z_main.appendSlice(gpa, bbody[0 .. bbody.len - 1]);
        // Rebuild the cond payload (hints kept as-is; both arms terminate with static-jump
        // z_br).
        const ocx = tmp.extraData(Air.CondBr, datas[@intFromEnum(cond)].pl_op.payload);
        var then_l: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer then_l.deinit(gpa);
        var else_l: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer else_l.deinit(gpa);
        // then real code (errdefer inline bodies) lands in the then arm as-is (gate section
        // verified: allowlist + no-escape; the skeleton goes orphan so the original body
        // never emits, effects happen once; ret becomes res_store + z_br (below), dbg kept).
        for (then_b) |tbi| {
            const tt = sema.air_instructions.items(.tag)[@intFromEnum(tbi)];
            if (tt == .ret or tt == .ret_safe) continue;
            try then_l.append(gpa, tbi);
        }
        if (r_ty.toIntern() != .void_type and e.ret_payload != .void_value) {
            const rp = result_ptr_ref orelse unreachable; // The non-void gate guarantees the
            // prologue already synthesized
            const rst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = rp, .rhs = e.ret_payload,
            } } });
            try then_l.append(gpa, rst);
        }
        try then_l.append(gpa, try lw.appendZBr(done_id));
        try else_l.append(gpa, try lw.appendZBr(cid));
        const hints = ocx.data.branch_hints;
        const new_pay = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(then_l.items.len),
            .else_body_len = @intCast(else_l.items.len),
            .branch_hints = hints,
        });
        try sema.air_extra.ensureUnusedCapacity(gpa, then_l.items.len + else_l.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_l.items));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_l.items));
        sema.air_instructions.items(.data)[@intFromEnum(cond)].pl_op.payload = new_pay;
        try z_main.append(gpa, cond);
        try z_main.append(gpa, try lw.appendZLabel(cid));
    }
}

/// Assemble the loop: the loop skeleton stays in place, the suspend arm splices a
/// re-drive. Arm-shape layout (main body top-level sequence, original order):
/// [passthrough] prologue (upstream already landed in z_main:
/// casted/base/param/result/dispatch/label0/pre) wrap container as-is (block/loop/repeat/
/// cond all untouched) suspend arm = [arm-head original code, setup (child pc=0 + args),
/// R1 label + re-derive + call + cmp + store pc + z_condbr(cmp->EXIT,CONT), CONT label +
/// arm-tail original code (i+=1 + br back to the body block to recompute cond)] tail ret
/// rerouted to DONE + twin tails (isomorphic with leaf). Invariants: R1 lands inside the
/// arm (first entry must pass the arm-head setup, child frame persistent; re-entry
/// dispatches straight to R1 past setup); CONT lands inside the arm (done continues with
/// a body-tail back-jump, no dispatch); the loop condition recomputes every round
/// (natural semantics). Body-shape layout (whiletrue; the loop body laid flat is the
/// suspend body, leading early-exit block untouched): suspend body = [leading block
/// as-is, setup, R1...z_condbr(cmp->EXIT,CONT), CONT label + tail code as-is, repeat].
/// Invariants: break-out-of-wrap lands on the post-wrap main road (a jump to DONE
/// immediately follows the wrap, guaranteed by the main structure); bare while(true) with
/// no leading block (EXIT-idle "yield forever") already rejected by the locator, nothing
/// to handle.
fn lowerCompLoop(
    pt: Zcu.PerThread,
    sema: *Sema,
    lw: *LowerWriter,
    func_index: InternPool.Index,
    r_ty: Type,
    task_ty: Type,
    n_users: u32,
    ls: *ZLoopSite,
    z_main: *std.ArrayListUnmanaged(Air.Inst.Index),
    oc_body: []const Air.Inst.Index,
    pre_code: []const Air.Inst.Index,
    t_arg: Air.Inst.Index,
    result_arg: ?Air.Inst.Index,
    frame_arg: Air.Inst.Index,
    zret: Air.Inst.Index,
    casted_idx: Air.Inst.Index,
    pc_ptr_idx: Air.Inst.Index,
    base_idx: Air.Inst.Index,
    frame_ptr_ref: Air.Inst.Ref,
    u32_ptr_ref: Air.Inst.Ref,
    u32_ref: Air.Inst.Ref,
    usize_ref: Air.Inst.Ref,
    zero_u32: Air.Inst.Ref,
    yielded_ref: Air.Inst.Ref,
    done_ref: Air.Inst.Ref,
    anyopaque_ptr_ref: Air.Inst.Ref,
    opt_anyopaque_ref: Air.Inst.Ref,
    null_opt: Air.Inst.Ref,
    result_ptr: ?Air.Inst.Ref,
    child_slot: u32,
    max_child_ty: Type,
    spill_base: u32,
    ids: *std.ArrayListUnmanaged(u32),
    frame_ty: Type,
) Zcu.SemaError!bool {
    // First-increment pillar gate (other shapes explicitly rejected, zero mutation; the
    // gate section already guarantees void children + arm discipline + arg dominance).
    // Body shape vs arm shape: different write-back targets (loop payload laid flat vs
    // cond arm); assembly forks downstream, material synthesis shared.
    if (!ls.then_arm) return false; // else-arm suspends are another round
    // Second increment: non-void R tail convergence (single-var load-shape reload /
    // constant direct-store; other shapes explicitly rejected). Load-reload soundness:
    // tail linearity (load->dbg->ret, no interleaved stores) + type match; values travel
    // result_ptr. Generalization: tail load ptrs split in two - inst ptr (var frame slot
    // sfp, remapped at rewrite time) -> single var slot reload (vfp derived); interned ptr
    // (global constant address, no inst dependency) -> DONE arm recomputes load with the
    // same ptr (executes once after the loop, always dominates). Other shapes (inst ptr
    // with alloc_defs!=1) -> explicitly rejected.
    var tail_const: ?Air.Inst.Ref = null;
    var tail_slot_load = false;
    var tail_glob_load = false;
    var tail_glob_ptr: Air.Inst.Ref = undefined;
    if (r_ty.toIntern() != .void_type) {
        _ = result_ptr orelse return false;
        const zop = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
        if (zop.toIndexAllowNone()) |zoi| {
            if (sema.air_instructions.items(.tag)[@intFromEnum(zoi)] != .load) return false;
            const ldty = sema.air_instructions.items(.data)[@intFromEnum(zoi)].ty_op.ty.toType();
            if (ldty.toIntern() != r_ty.toIntern()) return false;
            const ldp = sema.air_instructions.items(.data)[@intFromEnum(zoi)].ty_op.operand;
            if (ldp.toIndexAllowNone() != null) {
                if (ls.alloc_defs.items.len != 1) return false;
                tail_slot_load = true;
            } else {
                tail_glob_load = true;
                tail_glob_ptr = ldp;
            }
        } else tail_const = zop;
    }
    if (ls.pos >= ls.arm_owned.items.len) return false; // Position accounting (consistent
    // with the gate snapshot, belt and suspenders)
    _ = task_ty;
    _ = oc_body;
    _ = pre_code;
    _ = result_arg;
    _ = frame_arg;
    _ = pc_ptr_idx;
    _ = frame_ptr_ref;
    _ = anyopaque_ptr_ref;
    const gpa = sema.gpa;
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    // Slice hygiene (F12): never cache tags/datas/extra across appends; fetch live
    // uniformly below (items() returns the newest head each time). Numbering (the gate
    // guarantees sites/arms... loop station count N = 1 or 2 (cond-bit consumption takes
    // two stations); R_k = 1..N (cond station = 1, body station = 2), EXIT/DONE = N+1/N+2,
    // CONT_b/CONT_c = N+3/N+4; static jumps never enter the dispatch table (pc never takes
    // them), ids only need uniqueness).
    const has_cond = ls.cond_site;
    const z_ns: u32 = if (has_cond) 2 else 1;
    const z_r_cond_id: u32 = 1;
    const z_r1_id: u32 = if (has_cond) 2 else 1;
    const z_exit_id: u32 = z_ns + 1;
    const z_done_id: u32 = z_ns + 2;
    const z_cont_id: u32 = z_ns + 3; // Body-station CONT (done continues arm-tail code)
    const z_cont_c_id: u32 = z_ns + 4; // cond-station CONT (done continues bool decision)
    try ids.appendSlice(gpa, &.{ z_cont_id, z_cont_c_id });
    // New suspend arm = [arm-head original code, setup, R1...CONT, arm-tail original code]
    // (marker + inner filtered by identity + alloc skipped; owned snapshot reused, no
    // re-locating drift; positional values + owned copies, append-reallocation safe per
    // F12).
    var new_then: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer new_then.deinit(gpa);
    for (ls.arm_owned.items[0..ls.pos]) |ai| {
        if (ai == ls.marker or ai == ls.inner) continue;
        if (sema.air_instructions.items(.tag)[@intFromEnum(ai)] == .alloc) continue;
        try new_then.append(gpa, ai);
    }
    // setup (child pc=0 + args stored into the child frame; first entry executes in
    // order, re-entry dispatches past; re-running every round = a fresh child call).
    const sctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
    } } });
    const sctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(ls.child_ty)).toIntern()),
        .operand = sctp.toRef(),
    } } });
    const scpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = sctp_k.toRef(), .field_index = 0 }),
    } } });
    const scps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = scpp.toRef(), .rhs = zero_u32,
    } } });
    try new_then.appendSlice(gpa, &.{ sctp, sctp_k, scpp, scps });
    for (ls.args.items, 0..) |aref, aj| {
        const apj = Type.fromInterned(ls.ptypes.items[aj]);
        const app = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(apj)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = sctp_k.toRef(), .field_index = @intCast(1 + aj) }),
        } } });
        const apst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = app.toRef(), .rhs = aref,
        } } });
        try new_then.appendSlice(gpa, &.{ app, apst });
    }
    // R1 (re-entry section; setup values don't dominate on re-entry - child slots + args
    // all freshly derived / directly referenced). Args used directly (the gate guarantees
    // prologue dominance: .arg already synced to frame loads / constants; flat 4a
    // load-back is always a no-op here, so skipped).
    try new_then.append(gpa, try lw.appendZLabel(z_r1_id));
    const ctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
    } } });
    const ctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(ls.child_ty)).toIntern()),
        .operand = ctp_r.toRef(),
    } } });
    try new_then.appendSlice(gpa, &.{ ctp_r, ctp_rk });
    const rcany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
        .operand = ctp_rk.toRef(),
    } } });
    try new_then.append(gpa, rcany);
    const call = try compChildCall(pt, sema, lw, ls.callee_ref, ls.args.items, t_arg.toRef(), rcany.toRef(), null_opt);
    try new_then.append(gpa, call);
    const cmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
        .lhs = call.toRef(), .rhs = yielded_ref,
    } } });
    try new_then.append(gpa, cmp);
    // Suspend stores pc (main-frame casted field0 freshly derived inside the arm; J1 root
    // rule: child-frame ctp_rk banned).
    const pcf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
    } } });
    const r1addr = try lw.appendZLabelAddr(z_r1_id, usize_ref);
    const pcoff = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
        .lhs = r1addr.toRef(), .rhs = base_idx.toRef(),
    } } });
    const pcoff32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
        .ty = u32_ref, .operand = pcoff.toRef(),
    } } });
    const pcst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = pcf.toRef(), .rhs = pcoff32.toRef(),
    } } });
    // yielded staticized (yielded -> EXIT suspend-return, else -> CONT lands in arm; the
    // select + dual-address-take + indirectbr four-piece set retired; airZCondBr's first
    // enabled test).
    const jmp = try lw.appendZCondBr(cmp.toRef(), z_exit_id, z_cont_id);
    try new_then.appendSlice(gpa, &.{ pcf, r1addr, pcoff, pcoff32, pcst, jmp });
    // CONT label + arm-tail original code (i+=1 + br back to the body block to recompute
    // cond; same identity filtering).
    try new_then.append(gpa, try lw.appendZLabel(z_cont_id));
    for (ls.arm_owned.items[ls.pos + 1 ..]) |ai| {
        if (ai == ls.marker or ai == ls.inner) continue;
        if (sema.air_instructions.items(.tag)[@intFromEnum(ai)] == .alloc) continue;
        try new_then.append(gpa, ai);
    }
    // cond-bit consumption: rebuild the cond block payload (bbody = [pre-station original
    // code, cond station assembly, cond_br]). Cond station assembly (isomorphic with body
    // stations): setup (child slot pc=0 + args; every round wraps back falling in from
    // the block head = a fresh child) -> R_cond label (re-entry goes straight) ->
    // re-derive + res slot (spill_base fixed position, frame already holds the slot) ->
    // call -> cmp -> store pc (R_cond offset) -> z_condbr(cmp->EXIT,CONT_c); CONT_c label ->
    // bool load (res slot) -> cond_br operand rewritten = load ref (the original marker
    // orphaned). cond_br arms rebuilt with independent extras (next section: then = bump
    // station assembly new_then, else as-is).
    if (ls.cond_site) {
        const fresh_cb: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const cbx = fresh_cb.extraData(Air.Block, sema.air_instructions.items(.data)[@intFromEnum(ls.loop_body)].ty_pl.payload);
        const bbody_old: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cbx.end..][0..cbx.data.body_len]);
        var new_bbody: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer new_bbody.deinit(gpa);
        // Pre-station original code (dbg etc.; the locator gate guarantees only dbg before
        // the marker, carried over as-is).
        try new_bbody.appendSlice(gpa, bbody_old[0..ls.cond_pos]);
        // setup: child pc=0 + args stored into the child frame (isomorphic with body
        // stations; same-type gate guarantees child_ty = ls.child_ty).
        const cctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
        } } });
        const cctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(ls.cond_child_ty)).toIntern()),
            .operand = cctp.toRef(),
        } } });
        const ccpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = u32_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = cctp_k.toRef(), .field_index = 0 }),
        } } });
        const ccps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = ccpp.toRef(), .rhs = zero_u32,
        } } });
        try new_bbody.appendSlice(gpa, &.{ cctp, cctp_k, ccpp, ccps });
        for (ls.cond_args.items, 0..) |caref, caj| {
            const capj = Type.fromInterned(ls.cond_ptypes.items[caj]);
            const capp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(capj)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = cctp_k.toRef(), .field_index = @intCast(1 + caj) }),
            } } });
            const capst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = capp.toRef(), .rhs = caref,
            } } });
            try new_bbody.appendSlice(gpa, &.{ capp, capst });
        }
        // R_cond (re-entry label; resume pc = R_cond offset goes straight, past setup).
        try new_bbody.append(gpa, try lw.appendZLabel(z_r_cond_id));
        // Re-derive + res slot (child results written to the main-frame spill_base slot;
        // passed in via opt ptr at call time).
        const crtp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
        } } });
        const crtp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(ls.cond_child_ty)).toIntern()),
            .operand = crtp.toRef(),
        } } });
        const crcany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
            .operand = crtp_k.toRef(),
        } } });
        const crsp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(ls.cond_child_r_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base }),
        } } });
        const crsany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
            .operand = crsp.toRef(),
        } } });
        const crswo = try lw.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
            .ty = opt_anyopaque_ref, .operand = crsany.toRef(),
        } } });
        try new_bbody.appendSlice(gpa, &.{ crtp, crtp_k, crcany, crsp, crsany, crswo });
        const ccall = try compChildCall(pt, sema, lw, ls.cond_callee_ref, ls.cond_args.items, t_arg.toRef(), crcany.toRef(), crswo.toRef());
        const ccmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
            .lhs = ccall.toRef(), .rhs = yielded_ref,
        } } });
        try new_bbody.appendSlice(gpa, &.{ ccall, ccmp });
        // Suspend stores pc (R_cond offset; main-frame root, done-road residue read by
        // nobody).
        const cpcf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = u32_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
        } } });
        const cr1addr = try lw.appendZLabelAddr(z_r_cond_id, usize_ref);
        const cpoff = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
            .lhs = cr1addr.toRef(), .rhs = base_idx.toRef(),
        } } });
        const cpoff32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
            .ty = u32_ref, .operand = cpoff.toRef(),
        } } });
        const cpcst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = cpcf.toRef(), .rhs = cpoff32.toRef(),
        } } });
        const cjmp = try lw.appendZCondBr(ccmp.toRef(), z_exit_id, z_cont_c_id);
        try new_bbody.appendSlice(gpa, &.{ cpcf, cr1addr, cpoff, cpoff32, cpcst, cjmp });
        // CONT_c label + bool load (res slot; the cond value feeds the cond_br condition
        // bit).
        try new_bbody.append(gpa, try lw.appendZLabel(z_cont_c_id));
        const ccld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
            .ty = Air.internedToRef(ls.cond_child_r_ty.toIntern()), .operand = crsp.toRef(),
        } } });
        try new_bbody.append(gpa, ccld);
        // Post-marker remainder (the gate admits only dbg) + cond_br in place.
        for (bbody_old[ls.cond_pos + 1 .. bbody_old.len - 1]) |ai| try new_bbody.append(gpa, ai);
        try new_bbody.append(gpa, ls.cond);
        // Write back the cond block payload (Block payload; members include
        // assembly-fresh insts + the original cond_br).
        const new_cb_pay = try sema.addExtra(Air.Block{ .body_len = @intCast(new_bbody.items.len) });
        try sema.air_extra.ensureUnusedCapacity(gpa, new_bbody.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_bbody.items));
        sema.air_instructions.items(.data)[@intFromEnum(ls.loop_body)].ty_pl.payload = new_cb_pay;
        // cond_br operand rewritten = bool load ref (the original marker orphaned,
        // unreachable).
        sema.air_instructions.items(.data)[@intFromEnum(ls.cond)].pl_op.operand = ccld.toRef();
    }
    // Rebuild the cond payload (arm shape; fresh then + old else as-is + hints snapshot
    // kept; old then orphaned). Slice hygiene: copy the keep side owned first (addExtra
    // reallocation dangles, F12); extraData uses a live-fetched Air.
    if (!ls.body_line) {
        const fresh_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const cx = fresh_air.extraData(Air.CondBr, sema.air_instructions.items(.data)[@intFromEnum(ls.cond)].pl_op.payload);
        const old_then: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len]);
        const old_else: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
        const keep_other: []const Air.Inst.Index = if (ls.then_arm) old_else else old_then;
        var keep_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer keep_owned.deinit(gpa);
        try keep_owned.appendSlice(gpa, keep_other);
        const hints = ls.arm_hints;
        const new_pay = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(if (ls.then_arm) new_then.items.len else keep_owned.items.len),
            .else_body_len = @intCast(if (ls.then_arm) keep_owned.items.len else new_then.items.len),
            .branch_hints = hints,
        });
        try sema.air_extra.ensureUnusedCapacity(gpa, new_then.items.len + keep_owned.items.len);
        if (ls.then_arm) {
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_then.items));
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(keep_owned.items));
        } else {
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(keep_owned.items));
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_then.items));
        }
        sema.air_instructions.items(.data)[@intFromEnum(ls.cond)].pl_op.payload = new_pay;
    } else {
        // Rebuild the loop payload (body shape; leading block as-is + fresh body + repeat;
        // the loop instruction payload points back, skeleton member indices unchanged).
        // Slice hygiene: land the fresh body in an ArrayList first (extra
        // reallocation-safe during appends), then write back the whole payload.
        const fresh_loop: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const lbx = fresh_loop.extraData(Air.Block, sema.air_instructions.items(.data)[@intFromEnum(ls.loop_body)].ty_pl.payload);
        const old_lbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[lbx.end..][0..lbx.data.body_len]);
        var new_lbody: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer new_lbody.deinit(gpa);
        try new_lbody.appendSlice(gpa, old_lbody[0..ls.pos]);
        try new_lbody.appendSlice(gpa, new_then.items);
        try new_lbody.appendSlice(gpa, old_lbody[ls.pos + 1 ..]);
        const new_loop_pay = try sema.addExtra(Air.Block{ .body_len = @intCast(new_lbody.items.len) });
        try sema.air_extra.ensureUnusedCapacity(gpa, new_lbody.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_lbody.items));
        sema.air_instructions.items(.data)[@intFromEnum(ls.loop_body)].ty_pl.payload = new_loop_pay;
    }
    // Main road: append the wrap container as-is (skeleton untouched; loop/body-block
    // payload member indices unchanged, zero touching).
    try z_main.append(gpa, ls.wrap);
    // Tail (loop exit -> jump DONE + twin tails; isomorphic with leaf twin tails). The
    // loop tail statically jumps straight to DONE (labeladdr+indirectbr retired).
    const tail_j = try lw.appendZBr(z_done_id);
    const done_lbl = try lw.appendZLabel(z_done_id);
    try z_main.appendSlice(gpa, &.{ tail_j, done_lbl });
    // DONE arm: void returns done directly; non-void stores result_ptr then returns done
    // (isomorphic with flat non-void).
    if (r_ty.toIntern() == .void_type) {
        const dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
        try z_main.append(gpa, dret);
    } else {
        const rp = result_ptr.?;
        var rval: Air.Inst.Ref = undefined;
        if (tail_slot_load) {
            // Single var slot reload (entry-derivation isomorphic: var_base = 1+n_users,
            // slot0; dominance always holds).
            const var_base: u32 = 1 + n_users;
            const vfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(ls.alloc_tys.items[0])).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = @intCast(var_base) }),
            } } });
            const vld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(ls.alloc_tys.items[0].toIntern()), .operand = vfp.toRef(),
            } } });
            try z_main.appendSlice(gpa, &.{ vfp, vld });
            rval = vld.toRef();
        } else if (tail_glob_load) {
            // Recompute the global constant address (interned ptr has no inst dependency;
            // executes once after the loop, always dominates).
            const gld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(r_ty.toIntern()), .operand = tail_glob_ptr,
            } } });
            try z_main.append(gpa, gld);
            rval = gld.toRef();
        } else rval = tail_const.?;
        const rst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = rp, .rhs = rval,
        } } });
        const dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
        try z_main.appendSlice(gpa, &.{ rst, dret });
    }
    const exit_lbl = try lw.appendZLabel(z_exit_id);
    const yret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = yielded_ref } });
    try z_main.appendSlice(gpa, &.{ exit_lbl, yret });
    try lw.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const on = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(on)), frame_ty.toIntern()) catch {};
    }
    log.debug("comp {} lowered: plant-1b-loop", .{func_index});
    return true;
}

/// Assemble the comp switch container: skeleton in place (wrap block + switch_br routing
/// kept), arm bodies spliced into station-assembly sections. Shape: each arm = [pre-arm
/// code (dbg), single z_call (station), arm-tail code (br out of the container)]. Layout:
/// prologue (upstream already landed in z_main: casted/base/dispatch/label0) wrap
/// container as-is (block body = switch_br payload rebuilt: arm bodies -> station
/// sections) post-block tail code as-is (loads etc.; ret remapped = [store?] + z_br DONE)
/// DONE/EXIT twin tails. Arm station section = [pre-arm code, setup (child pc=0 + args),
/// R_arm label (re-entry goes straight), re-derive + res slot (non-void children)
/// ...call...cmp...store pc (R_arm offset)...z_condbr(cmp->EXIT,CONT_arm), CONT_arm label,
/// arm-tail code (br out of container)]. Routing runs at runtime (native switch_br);
/// resume pc lands in the actually-executed arm. Invariants: R_arm lands inside the arm
/// (first entry must pass the arm-head setup; re-entry dispatches straight past);
/// CONT_arm lands inside the arm (done continues with arm-tail out-of-block); EXIT/DONE
/// sit at the z_main tail.
fn lowerCompSwitch(
    pt: Zcu.PerThread,
    sema: *Sema,
    lw: *LowerWriter,
    func_index: InternPool.Index,
    r_ty: Type,
    sws: *ZSwitchSite,
    z_main: *std.ArrayListUnmanaged(Air.Inst.Index),
    zret: Air.Inst.Index,
    casted_idx: Air.Inst.Index,
    base_idx: Air.Inst.Index,
    u32_ptr_ref: Air.Inst.Ref,
    u32_ref: Air.Inst.Ref,
    usize_ref: Air.Inst.Ref,
    zero_u32: Air.Inst.Ref,
    yielded_ref: Air.Inst.Ref,
    done_ref: Air.Inst.Ref,
    null_opt: Air.Inst.Ref,
    result_ptr: ?Air.Inst.Ref,
    t_arg: Air.Inst.Index,
    child_slot: u32,
    max_child_ty: Type,
    frame_ty: Type,
) Zcu.SemaError!bool {
    const gpa = sema.gpa;
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    // Numbering: N = arm count; R_arm = arm order + 1 (1..N); EXIT/DONE = N+1/N+2;
    // CONT_arm = N+3+i (static jumps).
    const z_ns: u32 = @intCast(sws.n_arms);
    const z_exit_id: u32 = z_ns + 1;
    const z_done_id: u32 = z_ns + 2;
    // Generate per-arm station sections (splice: pre-arm code + setup + R label +
    // re-derive + call + cmp + store pc + jump + CONT label + arm-tail code.
    // marker/inner filtered by identity; alloc absent (locator gate).
    var new_arms: std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)) = .empty;
    defer {
        for (new_arms.items) |*na| na.deinit(gpa);
        new_arms.deinit(gpa);
    }
    for (sws.arms.items, 0..) |*as2, ai| {
        var buf: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        errdefer buf.deinit(gpa);
        const rid: u32 = @intCast(ai + 1);
        const cont_id: u32 = z_ns + 3 + @as(u32, @intCast(ai));
        // Pre-arm code (dbg etc.).
        for (as2.arm_owned.items[0..as2.pos]) |ai2| {
            if (ai2 == as2.marker or ai2 == as2.inner) continue;
            try buf.append(gpa, ai2);
        }
        // setup (child pc=0 + args stored into the child frame; first entry executes in
        // order, re-entry dispatches past the R label).
        const sctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
        } } });
        const sctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(as2.child_ty)).toIntern()),
            .operand = sctp.toRef(),
        } } });
        const scpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = u32_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = sctp_k.toRef(), .field_index = 0 }),
        } } });
        const scps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = scpp.toRef(), .rhs = zero_u32,
        } } });
        try buf.appendSlice(gpa, &.{ sctp, sctp_k, scpp, scps });
        for (as2.args.items, 0..) |aref, aj| {
            const apj = Type.fromInterned(as2.ptypes.items[aj]);
            const app = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(apj)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = sctp_k.toRef(), .field_index = @intCast(1 + aj) }),
            } } });
            const apst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = app.toRef(), .rhs = aref,
            } } });
            try buf.appendSlice(gpa, &.{ app, apst });
        }
        // R label (re-entry point; resume pc = R offset goes straight, past setup).
        try buf.append(gpa, try lw.appendZLabel(rid));
        // Re-derive (child slot fresh; void children have no res slot).
        const ctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
        } } });
        const ctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(as2.child_ty)).toIntern()),
            .operand = ctp_r.toRef(),
        } } });
        const cany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
            .operand = ctp_rk.toRef(),
        } } });
        try buf.appendSlice(gpa, &.{ ctp_r, ctp_rk, cany });
        const call = try compChildCall(pt, sema, lw, as2.callee_ref, as2.args.items, t_arg.toRef(), cany.toRef(), null_opt);
        const cmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
            .lhs = call.toRef(), .rhs = yielded_ref,
        } } });
        try buf.appendSlice(gpa, &.{ call, cmp });
        // Suspend stores pc (R_arm offset; main-frame root, done-road residue read by
        // nobody).
        const pcf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = u32_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
        } } });
        const raddr = try lw.appendZLabelAddr(rid, usize_ref);
        const pcoff = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
            .lhs = raddr.toRef(), .rhs = base_idx.toRef(),
        } } });
        const pcoff32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
            .ty = u32_ref, .operand = pcoff.toRef(),
        } } });
        const pcst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = pcf.toRef(), .rhs = pcoff32.toRef(),
        } } });
        const jmp = try lw.appendZCondBr(cmp.toRef(), z_exit_id, cont_id);
        try buf.appendSlice(gpa, &.{ pcf, raddr, pcoff, pcoff32, pcst, jmp });
        // CONT label + arm-tail code (br out of container; as-is). The arm-tail br's
        // operand rewritten: was = marker void value (marker filtered, never emitted ->
        // dangling, zassert proves it) -> .void_value equivalent.
        try buf.append(gpa, try lw.appendZLabel(cont_id));
        for (as2.arm_owned.items[as2.pos + 1 ..]) |ai2| {
            if (ai2 == as2.marker or ai2 == as2.inner) continue;
            const at3 = sema.air_instructions.items(.tag)[@intFromEnum(ai2)];
            if (at3 == .br) {
                sema.air_instructions.items(.data)[@intFromEnum(ai2)].br.operand = .void_value;
            }
            try buf.append(gpa, ai2);
        }
        try new_arms.append(gpa, buf);
    }
    // Rebuild the switch payload for all arms (arm bodies -> station sections; skeleton
    // in place).
    if (!(try zSwitchRewriteAll(sema, sws.sw, new_arms.items))) return false;
    // Main road: append the wrap container (skeleton untouched).
    try z_main.append(gpa, sws.wrap);
    // Post-block tail code as-is (linear past the container; done is the only path out of
    // the block) + ret remap: ret -> [store result_ptr? (op value chained directly -
    // tail-zone defs emit before it)] + z_br DONE.
    const main_idx2 = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len2: u32 = sema.air_extra.items[main_idx2];
    const main_body2: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx2 + 1 ..][0..main_len2]);
    var past_wrap = false;
    for (main_body2) |mb2| {
        if (!past_wrap) {
            if (mb2 == sws.wrap) past_wrap = true;
            continue;
        }
        if (mb2 == zret) continue; // ret replaced in place (below)
        try z_main.append(gpa, mb2);
    }
    // Non-void R: res_store chained directly (the zret op value already emitted in the
    // tail zone / constant).
    if (r_ty.toIntern() != .void_type) {
        const rpr = result_ptr orelse return false;
        const zop = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
        const rst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = rpr, .rhs = zop,
        } } });
        try z_main.append(gpa, rst);
    }
    const tail_j = try lw.appendZBr(z_done_id);
    const done_lbl = try lw.appendZLabel(z_done_id);
    const dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
    const exit_lbl = try lw.appendZLabel(z_exit_id);
    const yret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = yielded_ref } });
    try z_main.appendSlice(gpa, &.{ tail_j, done_lbl, dret, exit_lbl, yret });
    try lw.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const on = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(on)), frame_ty.toIntern()) catch {};
    }
    log.debug("comp {} lowered: plant-1b-switch", .{func_index});
    return true;
}

/// Body-shape fast path (whiletrue; the gate section short-circuits straight here; main
/// road untouched, independent implementation). Shape: top level = passthrough + single
/// wrap + tail ret; loop body = [leading early-exit block, single z_call, tail code,
/// repeat]; vars (top-level allocs) framed, fully self-contained prologue
/// (casted/vfp/base/dispatch/label0) + top-level init store replay (once on first entry
/// after label0) + wrap container splice (new loop payload = [leading block, dbg, setup,
/// R1 label, re-derive, call, cmp, cond_br{then:[store pc + jump EXIT], else:[tail code,
/// repeat]}] - R1 sits after setup, resume goes straight past the leading block/setup) +
/// tail DONE/EXIT twin tails. Frame layout = {pc, params.., var slot, child, carriersx3}.
/// Key laws: (1) values used inside the loop like vfp must be defined in the entry zone
/// (before dispatch) - definitions after dispatch don't dominate R1 which resume jumps
/// to directly (same level as indirectbr targets); (2) native cond_br arms each form
/// their own LLVM BB, so tail code/repeat landing in the else arm has no no-BB problem
/// (flat z_condbr would break); (3) init stores banned from entry (resume re-runs would
/// zero them) and from the loop payload (every round would zero them); only once on
/// first entry after label0.
fn lowerCompLoopBodyFast(
    pt: Zcu.PerThread,
    sema: *Sema,
    func_index: InternPool.Index,
    r_ty: Type,
    n_users: u32,
    ls: *ZLoopSite,
) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const func = zcu.funcInfo(func_index);
    var lw = LowerWriter{ .sema = sema };
    // Requirements (the gate section already guarantees most; defensive re-check here,
    // still rollbackable before rewriting): body shape / single var / void child
    // (non-void are other shapes) / args dominate the prologue / tail-code discipline.
    if (!ls.body_line) return false;
    if (ls.alloc_defs.items.len != 1) return false;
    if (ls.child_r_ty.toIntern() != .void_type) return false;
    if (r_ty.toIntern() != .void_type) return false;
    const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len: u32 = sema.air_extra.items[main_idx];
    const main_body: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]);
    var zret_f: ?Air.Inst.Index = null;
    var t_arg_f: ?Air.Inst.Index = null;
    var seen: u32 = 0;
    for (main_body) |mb| {
        const mtg = sema.air_instructions.items(.tag)[@intFromEnum(mb)];
        if (mtg == .arg) {
            seen += 1;
            if (seen == n_users + 1) t_arg_f = mb;
        }
        if (mtg == .ret or mtg == .ret_safe) {
            if (zret_f != null) return false;
            zret_f = mb;
        }
    }
    if (zret_f == null) return false;
    const t_arg = t_arg_f orelse return false;
    for (ls.args.items) |su| {
        const oi = su.toIndexAllowNone() orelse continue;
        if (sema.air_instructions.items(.tag)[@intFromEnum(oi)] == .arg) continue;
        return false;
    }
    // Decode the marker (isomorphic with gate-section sites; split inner into native
    // call / callee / hidden).
    const mp = sema.air_instructions.items(.data)[@intFromEnum(ls.marker)].ty_pl.payload;
    const inner: Air.Inst.Index = @enumFromInt(sema.air_extra.items[mp + 1]);
    if (sema.air_instructions.items(.tag)[@intFromEnum(inner)] != .call) return false;
    const icp = sema.air_instructions.items(.data)[@intFromEnum(inner)].pl_op;
    const icp_pay = icp.payload;
    const na: usize = @intCast(sema.air_extra.items[icp_pay]);
    if (na < z_hidden_param_count) return false;
    const ica: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[icp_pay + 1 ..][0..na]);
    const s_users: []const Air.Inst.Ref = ica[0 .. na - z_hidden_param_count];
    if (s_users.len != ls.args.items.len) return false;
    var si: usize = 0;
    while (si < s_users.len) : (si += 1) {
        if (@intFromEnum(s_users[si]) != @intFromEnum(ls.args.items[si])) return false;
    }
    const cref = icp.operand;
    const cval = (sema.resolveValue(cref) catch return false) orelse return false;
    const cfi = cval.toIntern();
    if (ip.indexToKey(cfi) != .func) return false;
    const cfty = Type.fromInterned(ip.indexToKey(cfi).func.ty);
    const cfinfo = zcu.typeToFunc(cfty) orelse return false;
    if (cfinfo.comptime_bits != 0) return false;
    if (cfinfo.param_types.len < z_hidden_param_count) return false;
    if (s_users.len != cfinfo.param_types.len - z_hidden_param_count) return false;
    const callee_ptypes: []const InternPool.Index = cfinfo.param_types.get(ip)[0..cfinfo.param_types.len];
    if (callee_ptypes.len != ls.ptypes.items.len) return false;
    for (callee_ptypes, 0..) |cpt, cj| {
        if (cpt != ls.ptypes.items[cj]) return false;
    }
    ls.callee_ref = cref;
    ls.callee_fi = cfi;
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_expand_active.contains(cfi)) return false;
        zcu.z_expand_active.put(gpa, cfi, {}) catch return false;
        zcu.comp.mutex.unlock();
        defer zcu.comp.mutex.lock();
        pt.ensureFuncBodyUpToDate(cfi) catch return false;
        _ = zcu.z_expand_active.swapRemove(cfi);
    }
    ls.child_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const on = ip.indexToKey(cfi).func.owner_nav;
        if (zcu.frame_ty_of.get(cfi)) |ft| break :blk Type.fromInterned(ft);
        if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(on)))) |ft| break :blk Type.fromInterned(ft);
        return false;
    };
    const max_child_ty = ls.child_ty;
    // Gate-check the true Task type (three-level lookup; miss -> false, still rollbackable
    // before rewriting). task referenced directly via t_arg (linearly dominated inside
    // the arm).
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const has_task = zcu.z_fn_task_types.get(func_index) != null or zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(func.owner_nav))) != null;
        if (!has_task and func.generic_owner != .none) {
            const go_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(go_nav))) == null) return false;
        } else if (!has_task) return false;
    }
    const u32_ty = Type.fromInterned(.u32_type);
    const usize_ty = Type.fromInterned(.usize_type);
    const u32_ref = Air.internedToRef(u32_ty.toIntern());
    const usize_ref = Air.internedToRef(usize_ty.toIntern());
    const zero_u32 = Air.internedToRef((try pt.intValue(u32_ty, 0)).toIntern());
    const actor_ty: Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return false;
        break :blk .fromInterned(zcu.z_actor_ret_ty);
    };
    const yielded_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_yielded)).toIntern());
    const done_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_done)).toIntern());
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    // carriers always registered as three slots in frame_ty (bitcasts synthesized on
    // site, no need to pre-store refs).
    const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
    const null_opt = Air.internedToRef((try pt.nullValue(opt_anyopaque_ty)).toIntern());
    // Frame type {pc:u32, params.., var slot, child, carriersx3} (fixed for the body
    // shape; spill always empty).
    const frame_ty: Type = blk: {
        var ftypes: std.ArrayListUnmanaged(InternPool.Index) = .empty;
        defer ftypes.deinit(gpa);
        var fvals: std.ArrayListUnmanaged(InternPool.Index) = .empty;
        defer fvals.deinit(gpa);
        try ftypes.append(gpa, .u32_type);
        try fvals.append(gpa, .none);
        const datas_now = sema.air_instructions.items(.data);
        var pi: u32 = 0;
        for (main_body) |inst| {
            if (sema.air_instructions.items(.tag)[@intFromEnum(inst)] != .arg) continue;
            pi += 1;
            if (pi > n_users) break;
            try ftypes.append(gpa, datas_now[@intFromEnum(inst)].arg.ty.toType().toIntern());
            try fvals.append(gpa, .none);
        }
        for (ls.alloc_tys.items) |a_ty| {
            try ftypes.append(gpa, a_ty.toIntern());
            try fvals.append(gpa, .none);
        }
        try ftypes.append(gpa, max_child_ty.toIntern());
        try fvals.append(gpa, .none);
        try ftypes.append(gpa, anyopaque_ptr_ty.toIntern());
        try fvals.append(gpa, .none);
        try ftypes.append(gpa, anyopaque_ptr_ty.toIntern());
        try fvals.append(gpa, .none);
        try ftypes.append(gpa, opt_anyopaque_ty.toIntern());
        try fvals.append(gpa, .none);
        break :blk .fromInterned(try ip.getTupleType(gpa, pt.tid, .{ .types = ftypes.items, .values = fvals.items }));
    };
    const frame_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(frame_ty)).toIntern());
    const u32_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern());
    const var_base: u32 = 1 + n_users;
    const child_slot: u32 = var_base + @as(u32, @intCast(ls.alloc_tys.items.len));
    // Numbering (loop takes 1; R1 = 1, EXIT/DONE = 2/3).
    const z_ns: u32 = 1;
    const z_r1_id: u32 = 1;
    const z_exit_id: u32 = z_ns + 1;
    const z_done_id: u32 = z_ns + 2;
    var ids: std.ArrayListUnmanaged(u32) = .empty;
    defer ids.deinit(gpa);
    {
        var i: u32 = 0;
        while (i <= z_ns + 2) : (i += 1) try ids.append(gpa, i);
    }
    var z_main: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer z_main.deinit(gpa);
    var frame_arg: Air.Inst.Index = undefined;
    {
        var s2: u32 = 0;
        for (main_body) |inst| {
            if (sema.air_instructions.items(.tag)[@intFromEnum(inst)] != .arg) continue;
            s2 += 1;
            if (s2 == n_users + 2) frame_arg = inst;
        }
    }
    const frame_aref = frame_arg.toRef();
    for (main_body) |inst| {
        switch (sema.air_instructions.items(.tag)[@intFromEnum(inst)]) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => try z_main.append(gpa, inst),
            // dbg attachments follow the rewrite: var-ptr operands are old allocs, the
            // walker swaps them to slot pointers after rewriting; drop here first (old
            // alloc references must not enter the reachable body, otherwise zassert kills
            // them as dangling by mistake).
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {},
            else => {},
        }
    }
    // Collect top-level var init replay (body-shape leading materialization; the
    // body_pre_ok gate already guarantees the top level holds only alloc / store
    // (var-alloc sourced) / dbg-var (alloc sourced) / wrap / ret besides passthrough):
    // drop old alloc bodies (no runtime semantics after framing); stores (k=0 class) must
    // replay once on first entry after label0 - banned from entry (every driven resume
    // re-run would zero them) and from the loop payload (every round would zero them).
    // The walker already swapped all operands/dests to vfp (defined at entry, dominating
    // the label0 first-entry path).
    var init_replay: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer init_replay.deinit(gpa);
    for (main_body) |inst| {
        const itg = sema.air_instructions.items(.tag)[@intFromEnum(inst)];
        if (itg == .store or itg == .store_safe) {
            const sbin = sema.air_instructions.items(.data)[@intFromEnum(inst)].bin_op;
            const dest = sbin.lhs.toIndex() orelse return false;
            var is_valloc = false;
            for (ls.alloc_defs.items) |ad| if (ad == dest) {
                is_valloc = true;
                break;
            };
            if (!is_valloc) return false;
            try init_replay.append(gpa, inst);
            continue;
        }
        if (itg == .dbg_var_ptr or itg == .dbg_var_val) {
            const dop = sema.air_instructions.items(.data)[@intFromEnum(inst)].pl_op.operand;
            const doi = dop.toIndexAllowNone() orelse return false;
            var is_valloc = false;
            for (ls.alloc_defs.items) |ad| if (ad == doi) {
                is_valloc = true;
                break;
            };
            if (!is_valloc) return false;
            try init_replay.append(gpa, inst);
            continue;
        }
    }
    // prologue (isomorphic with the main road): casted/pc_ptr/base + dispatch + label0.
    const casted_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = frame_ptr_ref, .operand = frame_aref,
    } } });
    const pc_ptr_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
    } } });
    const base_idx = try lw.appendZLabelAddr(0, usize_ref);
    try z_main.appendSlice(gpa, &.{ casted_idx, pc_ptr_idx, base_idx });
    const z_pc_idx = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = u32_ref, .operand = pc_ptr_idx.toRef(),
    } } });
    const z_pc_wide_idx = try lw.appendInstIndex(.{ .tag = .intcast, .data = .{ .ty_op = .{
        .ty = usize_ref, .operand = z_pc_idx.toRef(),
    } } });
    const z_target_idx = try lw.appendInstIndex(.{ .tag = .add, .data = .{ .bin_op = .{
        .lhs = base_idx.toRef(), .rhs = z_pc_wide_idx.toRef(),
    } } });
    const z_disp_idx = try lw.appendZIndirectBr(z_target_idx.toRef(), ids.items);
    // var framing rewrite (isomorphic with main-road params-take-frame: old alloc ->
    // entry slot pointer, full flat replacement). vfp must land before dispatch (entry
    // zone): definitions after dispatch don't dominate R1 which resume jumps to directly
    // (sibling BBs at the same level as indirectbr targets); the LLVM verifier judges no
    // dominance. casted/base already sit before dispatch, no obstacle.
    {
        var walker = RefWalker{ .sema = sema };
        for (ls.alloc_defs.items, 0..) |ad, vi| {
            const vfield: u32 = var_base + @as(u32, @intCast(vi));
            const v_ty = ls.alloc_tys.items[vi];
            const v_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(v_ty)).toIntern());
            const vfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = v_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = vfield }),
            } } });
            try z_main.append(gpa, vfp);
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var ui: u32 = 0;
            while (ui < flat_len) : (ui += 1) {
                const user: Air.Inst.Index = @enumFromInt(ui);
                if (user == ad) continue;
                const rr = try walker.visit(user, .{ .replace = .{ .old = ad, .new = vfp.toRef() } });
                if (!rr.ok) return false;
            }
        }
    }
    try z_main.appendSlice(gpa, &.{ z_pc_idx, z_pc_wide_idx, z_target_idx, z_disp_idx });
    try z_main.append(gpa, try lw.appendZLabel(0));
    // Replay var init (once on first entry after label0; resume pc>=1 jumps straight to
    // R1 past this, semantics conserved).
    try z_main.appendSlice(gpa, init_replay.items);
    // New loop body (body-shape fast path, final form): = [leading block, dbg*, setup,
    // R1 label, re-derive, call, cmp, cond_br{then:[store pc + jump EXIT] divergent,
    // else:[tail code, repeat]} continuing]. Semantics: first entry / every done-round
    // continues in order from the loop head - the leading early-exit block recomputes
    // (break out of wrap); setup re-runs every round (fresh child call); R1 labeled after
    // setup - resume dispatches straight to R1, skipping the leading block and setup
    // (re-calling the child, not re-running), isomorphic with arm-shape loop
    // lowerCompLoop. Tail code (k+=1) + repeat land in the cond_br else arm (done
    // continues; native cond_br arms each form their own LLVM BB, no no-BB/dominance
    // problem); the then arm diverges (store pc + jump EXIT). Slice hygiene: arm_owned is
    // an owned snapshot; fetch tags/datas live per item during appends (F12).
    var new_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer new_body.deinit(gpa);
    // (1) leading block + arm-head dbg (arm_owned[0..pos]; the gate already guarantees
    // only block/dbg) -> new_body.
    for (ls.arm_owned.items[0..ls.pos]) |ai| {
        const at = sema.air_instructions.items(.tag)[@intFromEnum(ai)];
        if (at == .block or at == .dbg_stmt or at == .dbg_empty_stmt) {
            try new_body.append(gpa, ai);
            continue;
        }
        return false; // Front-segment other shapes -> explicitly rejected (no silent resurrection)
    }
    // setup (child pc=0 + args stored into the child frame; first entry executes in
    // order, re-entry dispatches past; re-running every round = a fresh child call).
    const sctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
    } } });
    const sctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(ls.child_ty)).toIntern()),
        .operand = sctp.toRef(),
    } } });
    const scpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = sctp_k.toRef(), .field_index = 0 }),
    } } });
    const scps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = scpp.toRef(), .rhs = zero_u32,
    } } });
    try new_body.appendSlice(gpa, &.{ sctp, sctp_k, scpp, scps });
    for (ls.args.items, 0..) |aref, aj| {
        const apj = Type.fromInterned(ls.ptypes.items[aj]);
        const app = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(apj)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = sctp_k.toRef(), .field_index = @intCast(1 + aj) }),
        } } });
        const apst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = app.toRef(), .rhs = aref,
        } } });
        try new_body.appendSlice(gpa, &.{ app, apst });
    }
    // R1 (re-entry section; setup values don't dominate on re-entry - child slots + task
    // all freshly derived).
    try new_body.append(gpa, try lw.appendZLabel(z_r1_id));
    const ctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
    } } });
    const ctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(ls.child_ty)).toIntern()),
        .operand = ctp_r.toRef(),
    } } });
    try new_body.appendSlice(gpa, &.{ ctp_r, ctp_rk });
    const rcany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern()),
        .operand = ctp_rk.toRef(),
    } } });
    try new_body.append(gpa, rcany);
    const call = try compChildCall(pt, sema, &lw, ls.callee_ref, ls.args.items, t_arg.toRef(), rcany.toRef(), null_opt);
    try new_body.append(gpa, call);
    const cmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
        .lhs = call.toRef(), .rhs = yielded_ref,
    } } });
    try new_body.append(gpa, cmp);
    const pcf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
    } } });
    const r1addr = try lw.appendZLabelAddr(z_r1_id, usize_ref);
    const pcoff = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
        .lhs = r1addr.toRef(), .rhs = base_idx.toRef(),
    } } });
    const pcoff32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
        .ty = u32_ref, .operand = pcoff.toRef(),
    } } });
    const pcst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = pcf.toRef(), .rhs = pcoff32.toRef(),
    } } });
    // (4) routing: native cond_br (then diverges / else continues; arms each form their
    // own LLVM BB, tail code/repeat landing in the else arm has no no-BB problem; cmp
    // defined before both arms so dominance holds). then = [store pc + jump EXIT];
    // else = arm-tail original code (post-marker tail code: k+=1 class load/add/store +
    // dbg + repeat; call/block/br other shapes -> explicitly rejected, no silent
    // resurrection).
    const then_exit = try lw.appendZBr(z_exit_id);
    var else_go: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer else_go.deinit(gpa);
    for (ls.arm_owned.items[ls.pos + 1 ..]) |ai| {
        const at = sema.air_instructions.items(.tag)[@intFromEnum(ai)];
        if (ai == ls.marker or ai == inner) continue;
        if (at == .repeat or at == .dbg_stmt or at == .dbg_empty_stmt or at == .load or at == .store or at == .store_safe or compPureData(at)) {
            try else_go.append(gpa, ai);
            continue;
        }
        return false; // Tail-code other shapes (call/block/br...) -> explicitly rejected
        // (no silent resurrection)
    }
    const susp_br = try lw.appendCondBr(cmp.toRef(), &.{ pcf, r1addr, pcoff, pcoff32, pcst, then_exit }, else_go.items);
    try new_body.append(gpa, susp_br);
    // Write back the loop payload: replace the whole fresh body (skeleton member indices
    // rebuilt; the loop instruction payload points back).
    {
        const fresh_loop: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const lbx = fresh_loop.extraData(Air.Block, sema.air_instructions.items(.data)[@intFromEnum(ls.loop_body)].ty_pl.payload);
        const old_lbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[lbx.end..][0..lbx.data.body_len]);
        if (old_lbody.len != ls.arm_len) return false;
        if (old_lbody[ls.pos] != ls.marker) return false;
        const new_loop_pay = try sema.addExtra(Air.Block{ .body_len = @intCast(new_body.items.len) });
        try sema.air_extra.ensureUnusedCapacity(gpa, new_body.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_body.items));
        sema.air_instructions.items(.data)[@intFromEnum(ls.loop_body)].ty_pl.payload = new_loop_pay;
    }
    // Main road: append the wrap container as-is (skeleton untouched).
    try z_main.append(gpa, ls.wrap);
    // Tail (loop exit -> jump DONE + twin tails; isomorphic with arm-shape loop).
    const tail_j = try lw.appendZBr(z_done_id);
    const done_lbl = try lw.appendZLabel(z_done_id);
    try z_main.appendSlice(gpa, &.{ tail_j, done_lbl });
    const dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
    try z_main.append(gpa, dret);
    const exit_lbl = try lw.appendZLabel(z_exit_id);
    const yret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = yielded_ref } });
    try z_main.appendSlice(gpa, &.{ exit_lbl, yret });
    try lw.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const on = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(on)), frame_ty.toIntern()) catch {};
    }
    log.debug("comp {} lowered: plant-1b-loopbody", .{func_index});
    return true;
}
/// plant-comp: straight-line multi-z_call (void children) re-drive emission. void R single
/// station; non-void R (result tail store) + pure data segments around stations; ordinary
/// `.call` inside segments. Post-deliveness, post-segment code emits physically once per
/// segment (segs[k] lands in the else_k arm as-is), single definition single kill;
/// cross-segment uses/args travel 4b frame-slot spill, LLVM true dominance holds
/// naturally, no per-chain cloning needed. Shape gate (zero mutation; other shapes ->
/// false explicitly rejected, no rollback after old-machine deletion, zero matrix risk):
/// top level N>=1 z_call + single tail ret + everything else only arg/save/dbg/
/// pure-segments/store; void children; markers have no non-dbg use points; no alloc; no
/// control-flow containers; walker all-ok pre-verified (rewrite section fail-fast, see
/// below). Emission (flat main body, no wrap): [passthrough]
/// prologue(casted/pc_ptr/base/param loads) dispatch [label 0] pre setup_1 [label R_1]
/// call_1 + cmp + cond{then:[store pc + jump EXIT] else:[segs_1 setup_2 [label R_2] call_2
/// + cmp + cond{then:.. else:[.. last-station post + store? + jump DONE]}]} [label DONE,
/// ret done] [label EXIT, ret yielded]. Re-drive: resume dispatch -> R_k re-calls child k
/// (child frame persistent + child-internal dispatch, idempotent); first entry does
/// setup_1 via 0.
fn lowerCompPlant1b1(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const func = zcu.funcInfo(func_index);
    // comp user return R (three-level lookup isomorphic with leaf; Sema zRecordUserRetTy
    // dual-key registration, see Sema.zig). miss -> false (zero mutation; diagnostics: a
    // missing r_ty line at the gate head means this cause, see the note above).
    const r_ty: Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_user_ret_types.get(func_index)) |r| break :blk .fromInterned(r);
        if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |r| break :blk .fromInterned(r);
        if (func.generic_owner != .none) {
            const go_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_user_ret_types.get(@enumFromInt(@intFromEnum(go_nav)))) |r| break :blk .fromInterned(r);
        }
        return false;
    };
    // This function admits both void and non-void r_ty (non-void takes the result tail
    // store, see assembly). Decode the main body + shape gate (read-only).
    const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len: u32 = sema.air_extra.items[main_idx];
    var main_body: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]); // var-ified (re-pointed after container normalization)
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    var n_args: u32 = 0;
    for (main_body) |inst| {
        if (tags[@intFromEnum(inst)] == .arg) n_args += 1;
    }
    if (n_args < z_hidden_param_count) return false;
    const n_users: u32 = n_args - z_hidden_param_count;
    var task_arg: ?Air.Inst.Index = null;
    var result_arg: ?Air.Inst.Index = null;
    var ret_inst: ?Air.Inst.Index = null;
    var seen: u32 = 0;
    // Multi-station + segmentation (pre = before the first station; segs[k] = pure/stores
    // after station k; segs[N-1] is post). In-arm stations (arm_sites: z_call directly
    // inside cond arms; R = in-arm in-place re-drive, done continues naturally).
    const ZArmSite = struct {
        owner: Air.Inst.Index, // cond_br container (top-level direct)
        then_arm: bool, // true = then arm, false = else arm
        pos: usize, // In-arm position (suspend point, splice split point)
        marker: Air.Inst.Index,
        inner: Air.Inst.Index,
        callee_ref: Air.Inst.Ref,
        callee_fi: InternPool.Index,
        args: std.ArrayListUnmanaged(Air.Inst.Ref),
        ptypes: std.ArrayListUnmanaged(InternPool.Index),
        child_ty: Type,
        child_r_ty: Type,
    };
    const ZSite = struct {
        marker: Air.Inst.Index,
        /// inner native call (arg census source; the segment-source arg gate uses it to
        /// tell inner call sites apart).
        inner: Air.Inst.Index,
        callee_ref: Air.Inst.Ref,
        callee_fi: InternPool.Index,
        args: std.ArrayListUnmanaged(Air.Inst.Ref),
        ptypes: std.ArrayListUnmanaged(InternPool.Index),
        child_ty: Type,
        /// Child user R (marker expression type; void = void child). Non-void stations
        /// alloc stack slots (below).
        child_r_ty: Type,
        /// This station's result stack alloc (prologue exact R; required for non-void
        /// stations, null for void stations).
        alloc: ?Air.Inst.Index = null,
    };
    var sites: std.ArrayListUnmanaged(ZSite) = .empty;
    defer {
        for (sites.items) |*st| {
            st.args.deinit(gpa);
            st.ptypes.deinit(gpa);
        }
        sites.deinit(gpa);
    }
    var pre_code: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer pre_code.deinit(gpa);
    // Early-exit container expansion table (collect-time read-only validation,
    // placeholders into pre/segs; expanded inside the segment flow at emission).
    var erets: std.ArrayListUnmanaged(ZEarlyRet) = .empty;
    defer {
        for (erets.items) |*e| e.tasks.deinit(gpa);
        erets.deinit(gpa);
    }
    // z_task defs (comp side: never enter the segment flow; users must be absorbed by the
    // early-exit container chain, uniformly verified after the gate; the emission chain
    // head derives bitcast(task_arg) per container - the task_arg entry parameter
    // dominates everything).
    var z_task_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer z_task_defs.deinit(gpa);
    // Normalization buffer (container inlining owned resident; main_body re-points at its
    // items).
    var norm_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer norm_body.deinit(gpa);
    var segs: std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)) = .empty;
    defer {
        for (segs.items) |*sg| sg.deinit(gpa);
        segs.deinit(gpa);
    }
    // 4b spill registration (owned): segment values of cross-segment use points (deduped)
    // + per-use (user, val). Slots = registration order; allocation in spill_base
    // (after child/zres).
    var spill_vals: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer spill_vals.deinit(gpa);
    const ZSpillUse = struct { user: Air.Inst.Index, val: Air.Inst.Index };
    var spill_uses: std.ArrayListUnmanaged(ZSpillUse) = .empty;
    defer spill_uses.deinit(gpa);
    // 4c marker cross-segment registration: every use point of non-void markers registers
    // (including inside this station's segment; emission picks by cross-segment-or-not).
    const ZSpillMark = struct { marker: Air.Inst.Index, si: usize };
    var zspill_marks: std.ArrayListUnmanaged(ZSpillMark) = .empty;
    defer zspill_marks.deinit(gpa);
    // In-arm station table (single z_call directly inside cond arms; other shapes rejected
    // at the gate section).
    var arm_sites: std.ArrayListUnmanaged(ZArmSite) = .empty;
    defer {
        for (arm_sites.items) |*as| {
            as.args.deinit(gpa);
            as.ptypes.deinit(gpa);
        }
        arm_sites.deinit(gpa);
    }
    // Straight-line fast path (pure straight: top-level N>=1 z_call + tail ret; arm shapes
    // (including mixed) must not enter - arm stations converge on the 5a arm path below;
    // a top-level z_call hit means not purely straight -> false (other shapes -> false
    // explicitly rejected, old machine gone). Zero mutation: every try/append in this
    // switch happens after the arm-path decision; straight-line decode failure means
    // false. Gate-head diagnostics (locating silent-false from r_ty three-level-lookup
    // miss; always runs, zero production impact).
    log.debug("comp {} 5a-gate: r_ty={}", .{ func_index, @intFromEnum(r_ty.toIntern()) });
    // Container normalization (zero-mutation continued): Sema wraps ifs of condition-bit
    // calls into multi-statement blocks (block{..., z_call B, cond}; bnd-zcall-in-cond
    // proves blk5=[dbg,z_call,cond]); the main scan only recognizes top-level markers, so
    // inline-expand here containers of "last-item cond + remaining straight code"
    // (single-cond blocks keep the old single-layer skip, untouched). Expansion gate: the
    // block must directly contain a z_call (pre-station necessity; expanding marker-less
    // pure ifs (like early-ret's if(!c)return) would break the downstream 5a container
    // single-layer skip, forbidden) + remaining items in dbg / pure data / store / z_call;
    // other shapes (nested control flow) keep the container -> false (old machine gone).
    // Arm-tail br targets are the container itself, so dropping whole arm bodies is safe.
    {
        for (main_body) |mb| {
            if (tags[@intFromEnum(mb)] != .block) {
                try norm_body.append(gpa, mb);
                continue;
            }
            const npay = datas[@intFromEnum(mb)].ty_pl.payload;
            const ntmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const nex = ntmp.extraData(Air.Block, npay);
            const nbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[nex.end..][0..nex.data.body_len]);
            // Pre-station necessity: inlining means something only with a directly-contained
            // z_call; otherwise follow the old single-layer skip (early-ret case).
            var has_zcall = false;
            for (nbody) |nb| {
                if (tags[@intFromEnum(nb)] == .@"z_call") {
                    has_zcall = true;
                    break;
                }
            }
            var ok = has_zcall and nbody.len >= 2 and tags[@intFromEnum(nbody[nbody.len - 1])] == .cond_br;
            if (ok) {
                for (nbody) |nb| {
                    const nt = tags[@intFromEnum(nb)];
                    const is_last_cond = nt == .cond_br and nb == nbody[nbody.len - 1];
                    // Only the last-item cond allowed; remaining items ban all control flow
                    // (including nested blocks).
                    if ((nt == .cond_br or nt == .br or nt == .ret or nt == .ret_safe or nt == .loop or nt == .switch_br or nt == .block) and !is_last_cond) {
                        ok = false;
                        break;
                    }
                    if (!compPureData(nt) and nt != .store and nt != .store_safe and nt != .@"z_call" and nt != .cond_br and nt != .dbg_stmt and nt != .dbg_empty_stmt) {
                        ok = false;
                        break;
                    }
                }
            }
            if (!ok) {
                try norm_body.append(gpa, mb);
                continue;
            }
            try norm_body.appendSlice(gpa, nbody);
        }
        main_body = norm_body.items;
    }
    // Loop gate: top level = passthrough + single loop container + tail ret goes to loop
    // locating (read-only, zero mutation; other shapes -> null fall to the old road, zero
    // matrix risk). The gate precedes the main scan: loop-body markers are not at top
    // level, and the old scan rejects on sight (impure block -> false), so it must fork
    // first.
    var loop_site: ?ZLoopSite = null;
    var loop_owned = false;
    defer if (loop_owned) {
        if (loop_site) |*ls| {
            ls.args.deinit(gpa);
            ls.ptypes.deinit(gpa);
            ls.alloc_defs.deinit(gpa);
            ls.alloc_tys.deinit(gpa);
            ls.arm_owned.deinit(gpa);
        }
    };
    // Loop pre-locating (read-only, zero AIR mutation; on hit the main scan skips
    // re-locating + admits top-level allocs. The old road is always null (non-loop shapes
    // fail locating), untouched.) Diagnostics (graded locate success/failure: the gate
    // chain's only absence means this cause; always runs after 5a-gate, zero production
    // impact).
    if (zLoopSiteOf(sema, main_body)) |pre_ls| {
        loop_site = pre_ls;
        loop_owned = true;
        log.debug("comp {} loop-site: hit body_line={}", .{ func_index, pre_ls.body_line });
    } else {
        log.debug("comp {} loop-site: miss", .{func_index});
    }
    // Switch container pre-locating (same mode as loop: read-only; on hit the main scan
    // skips the container. Naturally mutually exclusive with loop: wrap body = switch_br
    // not loop (loop locating nulls) / = loop not switch_br (switch locating nulls).
    var switch_site: ?ZSwitchSite = null;
    var switch_owned = false;
    defer if (switch_owned) {
        if (switch_site) |*sws| {
            for (sws.arms.items) |*as2| {
                as2.args.deinit(gpa);
                as2.ptypes.deinit(gpa);
                as2.arm_owned.deinit(gpa);
            }
            sws.arms.deinit(gpa);
        }
    };
    if (try zSwitchSiteOf(sema, main_body)) |pre_sws| {
        switch_site = pre_sws;
        switch_owned = true;
        log.debug("comp {} switch-site: hit arms={}", .{ func_index, pre_sws.n_arms });
    }
    // Straight-line var promotion collection: register every top-level alloc (isomorphic
    // with leaf/loop `plant var framing`: frame value slots + entry-derived slot pointers
    // + walker rewrites everything; void slots explicitly rejected). allocs enter only
    // the set, never segment members (the segment gate sees the post-rewrite world;
    // emission unchanged). Pure collection, zero mutation; the old road always rejects
    // top-level allocs (data gate), the set stays empty, untouched. The mutual-exclusion
    // gate comes later (at the expansion exclusion gate).
    var straight_allocs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer straight_allocs.deinit(gpa);
    var straight_tys: std.ArrayListUnmanaged(Type) = .empty;
    defer straight_tys.deinit(gpa);
    // Register guard blocks (admitted on recognition; cond-collection exempted + consumed
    // by skipping in-segment-gate edges; emitted as-is with the segment flow).
    var guard_blks: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer guard_blks.deinit(gpa);
    for (main_body) |mb| {
        if (tags[@intFromEnum(mb)] != .alloc) continue;
        // Ownership partition: loop-path vars belong to loop (the locator already
        // registered them; the straight-line set excludes them - otherwise the exclusion
        // gate would wrongly kill loop shapes). Remaining top-level allocs are
        // straight-line candidates (other containers coexisting with straight lines are
        // rejected by the exclusion gate).
        if (loop_site) |*pls| {
            var owned = false;
            for (pls.alloc_defs.items) |lad| if (lad == mb) {
                owned = true;
                break;
            };
            if (owned) continue;
        }
        const a_ty: Type = datas[@intFromEnum(mb)].ty.childType(sema.pt.zcu);
        if (a_ty.toIntern() == .void_type) return false;
        try straight_allocs.append(gpa, mb);
        try straight_tys.append(gpa, a_ty);
    }
    for (main_body) |inst| {
        switch (tags[@intFromEnum(inst)]) {
            .arg => {
                seen += 1;
                if (seen == n_users + 1) task_arg = inst;
                if (seen == n_users + 3) result_arg = inst;
            },
            .save_err_return_trace_index, .dbg_stmt, .dbg_empty_stmt => {},
            // var/ptr/inline left for pass2 (attached with values, see below; skipped here
            // first).
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {},
            .@"z_task" => {
                // z_task = runtime-constant pointer derivation source (bitcast(task_arg)),
                // never enters the segment flow; users must be absorbed by the early-exit
                // container chain (derived at the emission chain head), uniformly verified
                // after the gate. Record defs.
                try z_task_defs.append(gpa, inst);
            },
            .@"z_call" => {
                // Decode single stations immediately (copy owned first, then ensure, F12;
                // failure -> false, zero mutation).
                const child_r_ty: Type = datas[@intFromEnum(inst)].ty_pl.ty.toType();
                const mp = datas[@intFromEnum(inst)].ty_pl.payload;
                const iidx: Air.Inst.Index = @enumFromInt(sema.air_extra.items[mp + 1]);
                if (tags[@intFromEnum(iidx)] != .call) return false;
                const icp = datas[@intFromEnum(iidx)].pl_op;
                const icp_pay = icp.payload;
                const na: usize = @intCast(sema.air_extra.items[icp_pay]);
                if (na < z_hidden_param_count) return false;
                const ica: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[icp_pay + 1 ..][0..na]);
                const s_users: []const Air.Inst.Ref = ica[0 .. na - z_hidden_param_count];
                const cref = icp.operand;
                const cval = (sema.resolveValue(cref) catch return false) orelse return false;
                const cfi = cval.toIntern();
                if (ip.indexToKey(cfi) != .func) return false;
                const cfty = Type.fromInterned(ip.indexToKey(cfi).func.ty);
                const cfinfo = zcu.typeToFunc(cfty) orelse return false;
                if (cfinfo.comptime_bits != 0) return false;
                if (cfinfo.param_types.len < z_hidden_param_count) return false;
                if (s_users.len != cfinfo.param_types.len - z_hidden_param_count) return false;
                var st = ZSite{ .marker = inst, .inner = iidx, .callee_ref = cref, .callee_fi = cfi, .args = .empty, .ptypes = .empty, .child_ty = undefined, .child_r_ty = child_r_ty };
                errdefer {
                    st.args.deinit(gpa);
                    st.ptypes.deinit(gpa);
                }
                try st.args.appendSlice(gpa, s_users);
                try st.ptypes.appendSlice(gpa, cfinfo.param_types.get(ip)[0..cfinfo.param_types.len]);
                {
                    zcu.comp.mutex.lock();
                    defer zcu.comp.mutex.unlock();
                    if (zcu.z_expand_active.contains(cfi)) return false;
                    zcu.z_expand_active.put(gpa, cfi, {}) catch return false;
                    zcu.comp.mutex.unlock();
                    defer zcu.comp.mutex.lock();
                    pt.ensureFuncBodyUpToDate(cfi) catch return false;
                    _ = zcu.z_expand_active.swapRemove(cfi);
                }
                st.child_ty = blk: {
                    zcu.comp.mutex.lock();
                    defer zcu.comp.mutex.unlock();
                    const on = ip.indexToKey(cfi).func.owner_nav;
                    if (zcu.frame_ty_of.get(cfi)) |ft| break :blk Type.fromInterned(ft);
                    if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(on)))) |ft| break :blk Type.fromInterned(ft);
                    return false;
                };
                try sites.append(gpa, st);
                try segs.append(gpa, .empty);
            },
            .ret, .ret_safe => {
                if (ret_inst != null) return false;
                ret_inst = inst;
            },
            else => {
                const tg = tags[@intFromEnum(inst)];
                // Loop gate: locate top-level loop containers (single block wrapping a single
                // loop) first. The old scan always rejects here (impure block), so loop shapes
                // always arrive here; locate failure -> rejected downstream (loop other shapes:
                // whiletrue / multi-station / nested). Zero mutation: locating is read-only;
                // on success skip the container (markers live in arms, never enter sites).
                if (tg == .block) {
                    // guard blocks (safety assertions: single cond + br-out arm + unreach cold
                    // arm; straight-line segment flow emits as-is, never entering cond
                    // collection - armless gates always reject, the old road always dies here).
                    // Pure recognition, zero mutation; non-guards fall to the old road below,
                    // untouched.
                    if (zGuardOf(sema, inst)) {
                        try guard_blks.append(gpa, inst);
                        if (sites.items.len == 0) try pre_code.append(gpa, inst) else try segs.items[segs.items.len - 1].append(gpa, inst);
                        log.debug("comp {} guard blk={}", .{ func_index, @intFromEnum(inst) });
                        continue;
                    }
                    if (loop_site) |*ls| {
                        if (inst == ls.wrap) continue;
                    } else if (zLoopSiteOf(sema, main_body)) |ls| {
                        if (inst == ls.wrap) {
                            loop_site = ls;
                            loop_owned = true;
                            continue;
                        }
                    }
                    // switch containers (skip on pre-locate hit; in-arm stations never enter
                    // sites).
                    if (switch_site) |*sws2| {
                        if (inst == sws2.wrap) continue;
                    }
                }
                if (tg == .cond_br) continue;
                // Skip single-cond wrapper blocks (same predicate as the cond_owner
                // single-layer skip below: body holds exactly one cond_br; other-shape blocks
                // (multi-statement / non-cond) still rejected downstream. Zero mutation: skip
                // only, collect nothing.)
                if (tg == .block) {
                    const wpay = datas[@intFromEnum(inst)].ty_pl.payload;
                    const wtmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                    const wex = wtmp.extraData(Air.Block, wpay);
                    if (wex.data.body_len == 1) {
                        const wbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[wex.end..][0..wex.data.body_len]);
                        if (tags[@intFromEnum(wbody[0])] == .cond_br) {
                            // Early-exit body blocks carrying then real code go through expansion
                            // recognition first (the old single-layer skip cannot carry divergent
                            // real-code arms, always rejected downstream; bare-ret shapes follow the
                            // old single-layer skip, untouched). Failed recognition still falls to
                            // the old single-layer skip (other shapes -> the existing downstream
                            // path).
                            if (zThenHasBody(sema, wbody[0])) {
                                if (try zEarlyRetOf(sema, inst, z_task_defs.items)) |er| {
                                    try erets.append(gpa, er);
                                    if (sites.items.len == 0) try pre_code.append(gpa, inst) else try segs.items[segs.items.len - 1].append(gpa, inst);
                                    log.debug("comp {} early-ret expand blk={} (single-cond divert)", .{ func_index, @intFromEnum(inst) });
                                    continue;
                                }
                            }
                            continue;
                        }
                    }
                    // early-exit: skip the single early block before the first station
                    // (post-gate single-layer skip cross-checks recognition; other shapes
                    // (post-station / multi-block / non-early) rejected downstream, zero
                    // mutation).
                    if (sites.items.len == 0) {
                        if (zEarlyExitOf(sema, inst, main_body, n_users) != null) {
                            log.debug("comp {} early-exit prescan hit", .{func_index});
                            continue;
                        }
                    }
                    // Early-exit container expansion recognition (any segment: pre /
                    // post-station; old early-exit shapes (predicate arg-sourced) already
                    // recognized by the upstream prescan - this collects only what old
                    // recognition misses: chain length > 1 / non-arg predicate sources.
                    // Placeholders into the segment flow, expanded at emission (emitSegFlow).
                    if (try zEarlyRetOf(sema, inst, z_task_defs.items)) |er| {
                        try erets.append(gpa, er);
                        if (sites.items.len == 0) try pre_code.append(gpa, inst) else try segs.items[segs.items.len - 1].append(gpa, inst);
                        log.debug("comp {} early-ret expand blk={}", .{ func_index, @intFromEnum(inst) });
                        continue;
                    }
                    // catch container recognition (bnd-try-yield: fallible call two-road
                    // convergence, no suspends, no stations). Placeholders into pre_code
                    // (pre-container station order kept; R0 emits as-is - both arms of the
                    // in-block cond_br form their own LLVM BBs); container results across
                    // suspends reuse 4b/4d registration (block values like ordinary pre values:
                    // frame-slot access). Other shapes (handler bodies / nesting) rejected
                    // downstream, zero mutation.
                    if (zCatchOf(sema, inst)) {
                        if (sites.items.len == 0) try pre_code.append(gpa, inst) else try segs.items[segs.items.len - 1].append(gpa, inst);
                        log.debug("comp {} catch container blk={}", .{ func_index, @intFromEnum(inst) });
                        continue;
                    }
                }
                // Segmented pure instructions + segmented local stores (except atomic stores)
                // + ordinary in-segment calls. 4e once rejected `.call` (the old re-run model:
                // the same def killed on both the first-entry road and the R road). Post-
                // deliveness, post-segment code emits physically once per segment (segs[k]
                // lands in the else_k arm as-is; pre lands in the R0 first-entry zone), call
                // defs single-defined single-killed; cross-segment uses / args are taken over
                // by 4b frame-slot spill (RefWalker already covers call extra), LLVM true
                // dominance holds naturally - isomorphic with C/C++ computed goto, no
                // per-chain cloning needed. Control flow / alloc etc. -> other shapes.
                // Top-level direct cond_br containers (single cond + dual-arm termination +
                // single in-arm z_call, other shapes -> 5b/c) handled by the arm collector;
                // skipped here (post-gate survey cross-checks, zero mutation). Loop containers
                // already recognized upstream (success means continue); blocks reaching here
                // are all other shapes. Loop-shape top-level alloc/store enter pre_code (dead
                // replay after var-framing rewrite; stores are always var-alloc sourced (the
                // leading gate already guarantees it), the rewrite walker swaps all operands
                // fresh with no orphans; dbg_var_ptr attachments unbroken, pass2 gate). The
                // old road's loop_site is always null (pre-locating failed); alloc/store still
                // rejected downstream, untouched.
                if (loop_site != null and (tg == .alloc or tg == .store or tg == .store_safe)) {
                    if (tg != .alloc) {
                        const sbin = datas[@intFromEnum(inst)].bin_op;
                        const dest = sbin.lhs.toIndex() orelse return false;
                        var dest_is_valloc = false;
                        if (loop_site) |*vls| for (vls.alloc_defs.items) |ad| if (ad == dest) {
                            dest_is_valloc = true;
                            break;
                        };
                        if (!dest_is_valloc) return false;
                    }
                    try pre_code.append(gpa, inst);
                    continue;
                }
                // Straight-line var promotion admit (isomorphic with loop arms,
                // loop_site-independent: allocs only register (into the upper set, never
                // segments); store(_safe) requires dest in the set (post-rewrite dest = slot
                // pointer, emitted inside the segment); non-set stores fall to the old road
                // below (store exemption lives in the data gate); dbg family always skipped by
                // the main scan (above), pass2 attaches by the set. The old road still rejects
                // top-level allocs / outward stores downstream, untouched).
                if (tg == .alloc) {
                    var known = false;
                    for (straight_allocs.items) |sa| if (sa == inst) {
                        known = true;
                        break;
                    };
                    if (known) continue;
                }
                if (tg == .store or tg == .store_safe) {
                    const sbin = datas[@intFromEnum(inst)].bin_op;
                    var is_vstore = false;
                    if (sbin.lhs.toIndexAllowNone()) |dest| {
                        for (straight_allocs.items) |sa| if (sa == dest) {
                            is_vstore = true;
                            break;
                        };
                    }
                    if (is_vstore) {
                        if (sites.items.len == 0) try pre_code.append(gpa, inst) else try segs.items[segs.items.len - 1].append(gpa, inst);
                        continue;
                    }
                }
                // Pure projection family (slice/aggregate derivation: no side effects, no
                // control, same class as bitcast). surgical: open only the main-scan gate
                // (in-segment direct links), compPureData untouched (D pure-shape clone gate
                // untouched).
                if (!compPureData(tg) and tg != .store and tg != .store_safe and tg != .call and
                    tg != .wrap_errunion_payload and tg != .wrap_errunion_err and tg != .wrap_optional and
                    tg != .ptr_add and tg != .array_elem_val) return false;
                // switch: post-container tail code (dbg/load) not collected - lowerCompSwitch
                // emits tail code uniformly (post-block semantics); collecting would mis-emit
                // 4b pre spill stores (use-before-def, zassert proves it).
                if (switch_site == null) {
                    if (sites.items.len == 0) try pre_code.append(gpa, inst) else try segs.items[segs.items.len - 1].append(gpa, inst);
                }
            },
        }
    }
    // Collect in-arm stations (survey body-tree locating; top-level direct single cond +
    // dual-arm termination + single in-arm z_call; other shapes -> false, zero mutation.
    // Post-gate survey cross-check + emission, see below.)
    var survey5 = CfgSurvey{};
    defer survey5.deinit(gpa);
    try survey5.run(sema, func_index, main_body);
    // Top-level cond containers unique (blocking criterion: dual cond / cond + top-level
    // station -> other shapes). Single-layer skip: Sema often wraps ifs as
    // block{cond_br{...}}; the cond is not top-level-direct but a direct child of the
    // block. The gate skips through single-layer blocks to find the unique cond: pure
    // skip (top-level-direct cond vs single-block-wrapped cond, pick one; dual cond /
    // dual block / multi-statement inside block -> other shapes). Emission still splices
    // cond in place (container untouched, values travel the frame).
    var cond_owner: ?Air.Inst.Index = null;
    var cond_wrap: ?Air.Inst.Index = null; // Outer block when seen through a single layer
    // (null for the direct shape)
    var early_exit: ?ZEarlyExit = null; // First-station single early block (R0 evaluates,
    // assembly recognizes)
    var seen_top_site = false; // early must precede the first top-level z_call (scan-order
    // position criterion)
    for (main_body) |inst| {
        const tg = tags[@intFromEnum(inst)];
        if (tg == .@"z_call") seen_top_site = true;
        if (tg == .cond_br) {
            if (cond_owner != null) return false;
            cond_owner = inst;
            continue;
        }
        if (tg != .block) continue;
        // guard blocks stay out of cond_owner (cond emits as-is with the segment flow;
        // single/multi-statement branches equally exempted, guards always hold a single
        // cond, skip recognition directly).
        if (zGuardOf(sema, inst)) continue;
        // Loop containers skipped (skeleton kept in place, survey doesn't recognize; the
        // old road's loop_site always null, untouched).
        if (loop_site) |*sls| if (inst == sls.wrap) continue;
        // Switch containers skipped (skeleton kept in place; arm stations stay out of
        // cond/arm collection).
        if (switch_site) |*sws4| if (inst == sws4.wrap) continue;
        // Single-layer skip: the block body must hold exactly one cond_br; multi-statement
        // blocks try early-exit first (single pre-first-station block; post-station /
        // multi-block / non-early -> false as before, zero mutation).
        const bpay = datas[@intFromEnum(inst)].ty_pl.payload;
        const btmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const bex = btmp.extraData(Air.Block, bpay);
        if (bex.data.body_len != 1) {
            // Early-exit containers (expansion-table hits) stay out of cond_owner (cond emits
            // with the segment-flow expansion).
            var is_er = false;
            for (erets.items) |*e| if (e.blk == inst) {
                is_er = true;
                break;
            };
            if (is_er) continue;
            // catch containers (fallible two-road convergence, recognized as in the main
            // scan) stay out of cond collection (cond emits as-is with the skeleton inside
            // the container; post-station positions admitted too - no early after catch
            // stations).
            if (zCatchOf(sema, inst)) continue;
            if (seen_top_site or early_exit != null) return false;
            early_exit = zEarlyExitOf(sema, inst, main_body, n_users) orelse return false;
            log.debug("comp {} early-exit gate hit", .{func_index});
            continue;
        }
        const bbody: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
        // Expansion-recognized single-cond blocks stay out of cond_owner (cond expands with
        // the segment flow; multi-statement blocks exempted in the upper branch (is_er),
        // single-statement blocks filled in here - otherwise the exclusion gate would
        // wrongly kill).
        var is_er = false;
        for (erets.items) |*e| if (e.blk == inst) {
            is_er = true;
            break;
        };
        if (is_er) continue;
        if (tags[@intFromEnum(bbody[0])] != .cond_br) return false;
        if (cond_owner != null) return false;
        cond_owner = bbody[0];
        cond_wrap = inst;
    }
    // Reachable-body-member set (gate scans filter orphan references; shared by all
    // full-flat gates after building).
    var reach_set: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer reach_set.deinit(gpa);
    try zReachableSet(sema, main_body, &reach_set);
    // Expansion exclusion gate (zero mutation): early-exit containers take only flat
    // straight-line shapes (expanded inside the emission segment flow); arm shapes
    // (cond_owner) / loop shapes (loop_site) coexisting -> other shapes explicitly
    // rejected.
    if (erets.items.len > 0 and cond_owner != null) return false;
    // Straight-line var promotion exclusion gate (zero mutation): only flat straight-line
    // assembly knows straight slots; arm shapes (cond_owner/arm) / loop shapes (loop_site)
    // / switch shapes coexisting -> other shapes explicitly rejected (those assemblies
    // don't know straight slots; missing rewrites mean dangling).
    if (straight_allocs.items.len > 0 and (cond_owner != null or arm_sites.items.len != 0 or loop_site != null or switch_site != null)) return false;
    // z_task user gate (zero mutation): users subset of the early-exit container chain
    // + dbg (chain-head derivation covers; in-segment direct use / off-container -> other
    // shapes - z_task is the task-param derivation source with no in-segment
    // re-derivation ability).
    for (z_task_defs.items) |zd| {
        var walker = RefWalker{ .sema = sema };
        const flat_len: u32 = @intCast(sema.air_instructions.len);
        var ui: u32 = 0;
        while (ui < flat_len) : (ui += 1) {
            const user: Air.Inst.Index = @enumFromInt(ui);
            if (user == zd) continue;
            if (!reach_set.contains(user)) continue;
            const rr = try walker.visit(user, .{ .find = zd });
            if (!rr.ok) return false;
            if (!rr.found) continue;
            switch (tags[@intFromEnum(user)]) {
                .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                else => {
                    var in_chain = false;
                    for (erets.items) |*e| {
                        const tmp2: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                        const bx = tmp2.extraData(Air.Block, datas[@intFromEnum(e.blk)].ty_pl.payload);
                        const bd: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bx.end..][0..bx.data.body_len]);
                        for (bd[0 .. bd.len - 1]) |m| if (m == user) {
                            in_chain = true;
                            break;
                        };
                        if (in_chain) break;
                    }
                    if (!in_chain) return false;
                },
            }
        }
    }
    if (cond_owner) |co| {
        // J1-5c (arm stations + tail station): top-level stations = tail stations, coexisting
        // with cond admitted (cross-check gate after; zero mutation). Arm snapshots
        // (zero appends at survey time, borrowing stable; read-only then/else arms).
        const cx5 = blk: {
            const tmp5: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            break :blk tmp5.extraData(Air.CondBr, datas[@intFromEnum(co)].pl_op.payload);
        };
        const then5: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx5.end..][0..cx5.data.then_body_len]);
        const else5: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx5.end + cx5.data.then_body_len ..][0..cx5.data.else_body_len]);
        // Both arms must terminate explicitly (terminator closure: br/ret family; fall-off
        // arms -> other shapes).
        for ([2][]const Air.Inst.Index{ then5, else5 }) |arm| {
            if (arm.len == 0) return false;
            const lt = tags[@intFromEnum(arm[arm.len - 1])];
            if (lt != .br and lt != .ret and lt != .ret_safe) return false;
        }
        // Collect single z_call per arm (in-arm other shapes: multi marker / control flow /
        // call / alloc -> other shapes).
        var arm_i: u32 = 0;
        for ([2][]const Air.Inst.Index{ then5, else5 }) |arm| {
            var found: ?usize = null;
            for (arm, 0..) |ai, k| {
                if (tags[@intFromEnum(ai)] == .@"z_call") {
                    if (found != null) return false;
                    found = k;
                }
            }
            const pos = found orelse return false; // Arms without stations -> other shapes
            // (single-arm / pure-control)
            const marker = arm[pos];
            // Decode markers immediately (owned copied first, isomorphic with top-level
            // stations; failure -> false, zero mutation).
            const child_r_ty: Type = datas[@intFromEnum(marker)].ty_pl.ty.toType();
            const mp = datas[@intFromEnum(marker)].ty_pl.payload;
            const iidx: Air.Inst.Index = @enumFromInt(sema.air_extra.items[mp + 1]);
            if (tags[@intFromEnum(iidx)] != .call) return false;
            const icp = datas[@intFromEnum(iidx)].pl_op;
            const icp_pay = icp.payload;
            const na: usize = @intCast(sema.air_extra.items[icp_pay]);
            if (na < z_hidden_param_count) return false;
            const ica: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[icp_pay + 1 ..][0..na]);
            const s_users: []const Air.Inst.Ref = ica[0 .. na - z_hidden_param_count];
            const cref = icp.operand;
            const cval = (sema.resolveValue(cref) catch return false) orelse return false;
            const cfi = cval.toIntern();
            if (ip.indexToKey(cfi) != .func) return false;
            const cfty = Type.fromInterned(ip.indexToKey(cfi).func.ty);
            const cfinfo = zcu.typeToFunc(cfty) orelse return false;
            if (cfinfo.comptime_bits != 0) return false;
            if (cfinfo.param_types.len < z_hidden_param_count) return false;
            if (s_users.len != cfinfo.param_types.len - z_hidden_param_count) return false;
            var ast = ZArmSite{ .owner = co, .then_arm = arm_i == 0, .pos = pos, .marker = marker, .inner = iidx, .callee_ref = cref, .callee_fi = cfi, .args = .empty, .ptypes = .empty, .child_ty = undefined, .child_r_ty = child_r_ty };
            errdefer {
                ast.args.deinit(gpa);
                ast.ptypes.deinit(gpa);
            }
            try ast.args.appendSlice(gpa, s_users);
            try ast.ptypes.appendSlice(gpa, cfinfo.param_types.get(ip)[0..cfinfo.param_types.len]);
            {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                if (zcu.z_expand_active.contains(cfi)) return false;
                zcu.z_expand_active.put(gpa, cfi, {}) catch return false;
                zcu.comp.mutex.unlock();
                defer zcu.comp.mutex.lock();
                pt.ensureFuncBodyUpToDate(cfi) catch return false;
                _ = zcu.z_expand_active.swapRemove(cfi);
            }
            ast.child_ty = blk: {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                const on = ip.indexToKey(cfi).func.owner_nav;
                if (zcu.frame_ty_of.get(cfi)) |ft| break :blk Type.fromInterned(ft);
                if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(on)))) |ft| break :blk Type.fromInterned(ft);
                return false;
            };
            // D pure shape: void children (non-void -> 5b/c; 5a pure arms void-only).
            if (child_r_ty.toIntern() != .void_type) return false;
            // D pure-shape arms: pre-segments hold only line-number decoration (R_sel routing
            // arms run once on first entry, re-drives pass over, invisible downstream);
            // markers sit right before the terminating br (no post-segment inside arms;
            // post-segments -> 5c); remaining shapes -> other shapes, zero mutation.
            for (arm, 0..) |ai, k| {
                if (k == pos) continue;
                const at = tags[@intFromEnum(ai)];
                if (at == .br) {
                    if (k != pos + 1) return false;
                    continue;
                }
                if (k > pos) return false;
                if (at != .dbg_stmt and at != .dbg_empty_stmt) return false;
            }
            // Station args must be prologue-dominated (.arg / constants used directly;
            // segment values / non-void markers -> 5b/c). Constants = toIndex null (literals
            // inlined into extra, no inst); .arg = prologue-dominated. void markers carry no
            // value (dropped at emission); non-void marker values across suspends -> 5b/c.
            for (ast.args.items) |su| {
                const oi = su.toIndexAllowNone() orelse continue;
                if (tags[@intFromEnum(oi)] == .arg) continue;
                var is_m = false;
                for (arm_sites.items) |prev| {
                    if (prev.marker == oi) {
                        is_m = true;
                        break;
                    }
                }
                if (is_m) return false;
                for (sites.items) |pst| {
                    if (pst.marker == oi) return false;
                }
                // Segment values that are neither .arg nor markers (pre / in-arm defs) -> 5b/c
                // (in-arm re-drives don't dominate).
                return false;
            }
            try arm_sites.append(gpa, ast);
            arm_i += 1;
        }
        if (arm_sites.items.len != 2) return false;
        log.debug("comp {} 5a-arms: n={}", .{ func_index, arm_sites.items.len });
    }
    // Loop gate (top-level sites/arms both empty + loop_site hits take the loop branch;
    // other shapes already rejected upstream). Mutual exclusion: either of sites/arms
    // non-empty -> loop_site always null (the locator nulls on top-level z_call/cond;
    // structurally mutually exclusive; asserted explicitly here again, belt and
    // suspenders). Decode loop markers (owned copied first, isomorphic with sites;
    // failure -> false, zero mutation).
    if (loop_site) |*ls| {
        if (sites.items.len != 0 or arm_sites.items.len != 0) return false;
        // Early-exit containers and loop shapes are mutually exclusive (the loop emission
        // path has no expansion; other shapes).
        if (erets.items.len > 0) return false;
        const icp = datas[@intFromEnum(ls.inner)].pl_op;
        const icp_pay = icp.payload;
        const na: usize = @intCast(sema.air_extra.items[icp_pay]);
        if (na < z_hidden_param_count) return false;
        const ica: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[icp_pay + 1 ..][0..na]);
        const s_users: []const Air.Inst.Ref = ica[0 .. na - z_hidden_param_count];
        const cref = icp.operand;
        const cval = (sema.resolveValue(cref) catch return false) orelse return false;
        const cfi = cval.toIntern();
        if (ip.indexToKey(cfi) != .func) return false;
        const cfty = Type.fromInterned(ip.indexToKey(cfi).func.ty);
        const cfinfo = zcu.typeToFunc(cfty) orelse return false;
        if (cfinfo.comptime_bits != 0) return false;
        if (cfinfo.param_types.len < z_hidden_param_count) return false;
        if (s_users.len != cfinfo.param_types.len - z_hidden_param_count) return false;
        try ls.args.appendSlice(gpa, s_users);
        try ls.ptypes.appendSlice(gpa, cfinfo.param_types.get(ip)[0..cfinfo.param_types.len]);
        ls.callee_ref = cref;
        ls.callee_fi = cfi;
        {
            zcu.comp.mutex.lock();
            defer zcu.comp.mutex.unlock();
            if (zcu.z_expand_active.contains(cfi)) return false;
            zcu.z_expand_active.put(gpa, cfi, {}) catch return false;
            zcu.comp.mutex.unlock();
            defer zcu.comp.mutex.lock();
            pt.ensureFuncBodyUpToDate(cfi) catch return false;
            _ = zcu.z_expand_active.swapRemove(cfi);
        }
        ls.child_ty = blk: {
            zcu.comp.mutex.lock();
            defer zcu.comp.mutex.unlock();
            const on = ip.indexToKey(cfi).func.owner_nav;
            if (zcu.frame_ty_of.get(cfi)) |ft| break :blk Type.fromInterned(ft);
            if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(on)))) |ft| break :blk Type.fromInterned(ft);
            return false;
        };
        // Pillar: void children (non-void child value flows are other shapes, zero
        // mutation).
        if (ls.child_r_ty.toIntern() != .void_type) return false;
        // Fill in the cond-bit consumer station (cond_site: inner decodes callee/args/
        // child_ty live, isomorphic with body stations; value flow = bool feeds the cond
        // bit directly - cond_child_r_ty non-void (assembly loads back to read); child
        // frames tolerate hetero-types (child slot max union, alignment checked in the
        // assembly zone); args prologue-dominated).
        if (ls.cond_site) {
            if (ls.cond_child_r_ty.toIntern() == .void_type) return false;
            const cicp = datas[@intFromEnum(ls.cond_inner)].pl_op;
            const cicp_pay = cicp.payload;
            const c_na: usize = @intCast(sema.air_extra.items[cicp_pay]);
            if (c_na < z_hidden_param_count) return false;
            const c_ica: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[cicp_pay + 1 ..][0..c_na]);
            const cs_users: []const Air.Inst.Ref = c_ica[0 .. c_na - z_hidden_param_count];
            const ccref = cicp.operand;
            const ccval = (sema.resolveValue(ccref) catch return false) orelse return false;
            const ccfi = ccval.toIntern();
            if (ip.indexToKey(ccfi) != .func) return false;
            const ccfty = Type.fromInterned(ip.indexToKey(ccfi).func.ty);
            const ccfinfo = zcu.typeToFunc(ccfty) orelse return false;
            if (ccfinfo.comptime_bits != 0) return false;
            if (ccfinfo.param_types.len < z_hidden_param_count) return false;
            if (cs_users.len != ccfinfo.param_types.len - z_hidden_param_count) return false;
            try ls.cond_args.appendSlice(gpa, cs_users);
            try ls.cond_ptypes.appendSlice(gpa, ccfinfo.param_types.get(ip)[0..ccfinfo.param_types.len]);
            ls.cond_callee_ref = ccref;
            ls.cond_callee_fi = ccfi;
            {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                if (zcu.z_expand_active.contains(ccfi)) return false;
                zcu.z_expand_active.put(gpa, ccfi, {}) catch return false;
                zcu.comp.mutex.unlock();
                defer zcu.comp.mutex.lock();
                pt.ensureFuncBodyUpToDate(ccfi) catch return false;
                _ = zcu.z_expand_active.swapRemove(ccfi);
            }
            ls.cond_child_ty = blk: {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                const con = ip.indexToKey(ccfi).func.owner_nav;
                if (zcu.frame_ty_of.get(ccfi)) |ft| break :blk Type.fromInterned(ft);
                if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(con)))) |ft| break :blk Type.fromInterned(ft);
                return false;
            };
            for (ls.cond_args.items) |su| {
                const oi = su.toIndexAllowNone() orelse continue;
                if (tags[@intFromEnum(oi)] == .arg) continue;
                return false;
            }
        }
        // Pillar: suspend-arm-body discipline (front-loaded version isomorphic with leaf
        // nested splice - the gate section cross-checks read-only, zero mutation; assembly
        // reuses the same snapshot, no re-locating drift). Remaining in-arm items in dbg /
        // pure data / load / store / br (outside cond evaluation + i+=1 tail + back-jump;
        // call -> another round). Markers sit right before the terminating br (no
        // post-segment beyond post-segments - post-segments are arm-tail code, splice
        // dual-placement split). Args must be prologue-dominated (.arg / constants used
        // directly; segment values / markers -> another round, in-arm re-drives don't
        // dominate). The body shape (body_line) takes the body gate (branch below); both
        // shapes share the arg-dominance gate (at the end).
        if (ls.body_line) {
            // Body snapshot consistency (write-back target loop payload fetched live; F12)
            // + body discipline belt-and-suspenders re-check (the locator already verified
            // everything; this only guards against append-era drift: structural positions +
            // banned items).
            const tmp_b: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const lbx_b = tmp_b.extraData(Air.Block, datas[@intFromEnum(ls.loop_body)].ty_pl.payload);
            const lbody_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[lbx_b.end..][0..lbx_b.data.body_len]);
            if (lbody_b.len != ls.arm_len) return false;
            if (lbody_b[ls.pos] != ls.marker) return false;
            if (tags[@intFromEnum(lbody_b[lbody_b.len - 1])] != .repeat) return false;
            for (lbody_b, 0..) |ai, k| {
                if (k == ls.pos) continue;
                const at = tags[@intFromEnum(ai)];
                if (k < ls.pos) {
                    if (at == .dbg_stmt or at == .dbg_empty_stmt) continue;
                    if (at == .block) continue; // Leading early-exit block (the locator
                    // already verified single-cond early exit)
                    return false;
                }
                if (k == lbody_b.len - 1) {
                    if (at != .repeat) return false;
                    continue;
                }
                if (at == .call or at == .br or at == .cond_br or at == .block or at == .loop) return false;
            }
        } else {
            const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const cx = tmp.extraData(Air.CondBr, datas[@intFromEnum(ls.cond)].pl_op.payload);
            const arm: []const Air.Inst.Index = if (ls.then_arm)
                @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len])
            else
                @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
            if (arm.len != ls.arm_len) return false;
            if (arm[ls.pos] != ls.marker) return false;
            for (arm, 0..) |ai, k| {
                if (k == ls.pos) continue;
                const at = tags[@intFromEnum(ai)];
                if (at == .br) {
                    if (k != ls.pos + 1 and k != arm.len - 1) return false;
                    continue;
                }
                if (k > ls.pos and k != arm.len - 1 and k != arm.len - 2) {
                    if (!compPureData(at) and at != .store and at != .store_safe and at != .load and at != .dbg_stmt and at != .dbg_empty_stmt) return false;
                } else if (k < ls.pos) {
                    if (at != .dbg_stmt and at != .dbg_empty_stmt) return false;
                }
            }
        }
        // Shared by both shapes: args must be prologue-dominated (.arg / constants used
        // directly; segment values / markers -> another round).
        for (ls.args.items) |su| {
            const oi = su.toIndexAllowNone() orelse continue;
            if (tags[@intFromEnum(oi)] == .arg) continue;
            return false;
        }
    }
    // Switch container gate (arm-station decode + discipline; isomorphic with the loop
    // gate. Mutual exclusion: sites/arm/loop/erets all empty (the read-only locator
    // already guarantees structural exclusion; asserted explicitly here, belt and
    // suspenders). Routing values (switch operand) prologue-dominated (.arg / constants -
    // fixed before the first drive, steady-state after resume goes straight past into arm
    // R). Arm discipline: the locator already verified (dbg + single z_call + tail br out
    // of container); decode + arg gate here.
    if (switch_site) |*sws| {
        if (sites.items.len != 0 or arm_sites.items.len != 0 or loop_site != null) return false;
        if (erets.items.len > 0) return false;
        if (ret_inst == null) return false;
        const sw_op = sema.air_instructions.items(.data)[@intFromEnum(sws.sw)].pl_op.operand;
        if (sw_op.toIndexAllowNone()) |soi| {
            if (tags[@intFromEnum(soi)] != .arg) return false;
        }
        for (sws.arms.items) |*as2| {
            // Pillar: void children (non-void arm value flows are other shapes, zero
            // mutation).
            if (as2.child_r_ty.toIntern() != .void_type) return false;
            const sicp = datas[@intFromEnum(as2.inner)].pl_op;
            const sicp_pay = sicp.payload;
            const s_na: usize = @intCast(sema.air_extra.items[sicp_pay]);
            if (s_na < z_hidden_param_count) return false;
            const s_ica: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[sicp_pay + 1 ..][0..s_na]);
            const ss_users: []const Air.Inst.Ref = s_ica[0 .. s_na - z_hidden_param_count];
            const scref = sicp.operand;
            const scval = (sema.resolveValue(scref) catch return false) orelse return false;
            const scfi = scval.toIntern();
            if (ip.indexToKey(scfi) != .func) return false;
            const scfty = Type.fromInterned(ip.indexToKey(scfi).func.ty);
            const scfinfo = zcu.typeToFunc(scfty) orelse return false;
            if (scfinfo.comptime_bits != 0) return false;
            if (scfinfo.param_types.len < z_hidden_param_count) return false;
            if (ss_users.len != scfinfo.param_types.len - z_hidden_param_count) return false;
            try as2.args.appendSlice(gpa, ss_users);
            try as2.ptypes.appendSlice(gpa, scfinfo.param_types.get(ip)[0..scfinfo.param_types.len]);
            as2.callee_ref = scref;
            as2.callee_fi = scfi;
            {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                if (zcu.z_expand_active.contains(scfi)) return false;
                zcu.z_expand_active.put(gpa, scfi, {}) catch return false;
                zcu.comp.mutex.unlock();
                defer zcu.comp.mutex.lock();
                pt.ensureFuncBodyUpToDate(scfi) catch return false;
                _ = zcu.z_expand_active.swapRemove(scfi);
            }
            as2.child_ty = blk: {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                const son = ip.indexToKey(scfi).func.owner_nav;
                if (zcu.frame_ty_of.get(scfi)) |ft| break :blk Type.fromInterned(ft);
                if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(son)))) |ft| break :blk Type.fromInterned(ft);
                return false;
            };
            // Args prologue-dominated (.arg / constants).
            for (as2.args.items) |su| {
                const oi = su.toIndexAllowNone() orelse continue;
                if (tags[@intFromEnum(oi)] == .arg) continue;
                return false;
            }
        }
    }
    if (sites.items.len == 0 and arm_sites.items.len == 0 and loop_site == null and switch_site == null) return false;
    // J1-5c shape (arm stations + tail station; 5a = sites empty; straight = arms empty).
    // pre-driver partition (sites main order = main order, pre always prefix; npre =
    // marker count before the anchor; step-1 single driver + zero tail stations, co_cond
    // must point at that marker).
    var npre: usize = 0;
    if (cond_owner != null and arm_sites.items.len == 2) {
        const anchor5 = cond_wrap orelse cond_owner.?;
        var seen_anchor = false;
        for (main_body) |mb| {
            if (mb == anchor5) {
                seen_anchor = true;
                continue;
            }
            if (seen_anchor) continue;
            for (sites.items) |st| {
                if (st.marker == mb) npre += 1;
            }
        }
    }
    const is_5c: bool = arm_sites.items.len == 2 and sites.items.len > 0 and npre == 0;
    const is_5b: bool = blk: {
        if (arm_sites.items.len != 2 or npre != 1 or sites.items.len != 1) break :blk false;
        const co5 = cond_owner orelse break :blk false;
        const cc: Air.Inst.Ref = datas[@intFromEnum(co5)].pl_op.operand;
        const cci = cc.toIndexAllowNone() orelse break :blk false;
        break :blk cci == sites.items[0].marker;
    };
    const zret = ret_inst orelse return false;
    // Tail ret must sit at the tail (first-entry fallthrough is done; isomorphic with the
    // leaf unified tail).
    if (main_body[main_body.len - 1] != zret) return false;
    // D arm-shape non-void: ret operands must be constant (5a res_store referenced
    // directly; 5c tail-station res_store takes over, this gate skips).
    var zret_val: ?Air.Inst.Ref = null;
    if (arm_sites.items.len == 2 and sites.items.len == 0 and r_ty.toIntern() != .void_type) {
        const zop: Air.Inst.Ref = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
        if (zop.toIndexAllowNone() != null) return false;
        zret_val = zop;
    }
    log.debug("comp {} 5a-ret: ok sites={} arms={}", .{ func_index, sites.items.len, arm_sites.items.len });
    // Loop fast path (loop_site hits take assembly directly; downstream straight/arm
    // gates all assume those shapes - loop shapes falling in would mutate (var-alloc
    // rewrite / dbg attach) then hit assembly-gate rejection -> residue leaks, so
    // short-circuit here). Downstream loop handling (params-take-frame / spill / dbg
    // pass2 / arg-source gate...) all assumes straight/arm shapes - for loop shapes
    // (sites/arm always empty in comparison) always rejects or always vacuous: spill
    // registration (segment-value scan) always empty, arg-source gate (sites traversal)
    // always empty. Only dbg pass2 (segment-attach lookup) always misses -> false
    // friendly-fire, so loop shapes must short-circuit first (rewrite + assembly take
    // directly, see params-take-frame / var framing in the rewrite zone + lowerCompLoop
    // in the assembly zone; reuse the same snapshot, no re-locating). Body-shape
    // (body_line) leading short-circuit criterion: top-level passthrough admits only wrap
    // + ret besides alloc / store (var-alloc sourced) / var-ptr (alloc sourced) / line
    // numbers / tail loads; other things -> the old road below (zero mutation). Arm shapes
    // always go the old road below (the old road's loop_site always null, untouched;
    // rewrite-zone var framing always in effect).
    if (loop_site) |*pre_ls| if (pre_ls.body_line) {
        var body_pre_ok = true;
        for (main_body) |mb| {
            const mtg = tags[@intFromEnum(mb)];
            if (mtg == .block or mtg == .ret or mtg == .ret_safe) continue;
            if (mtg == .arg or mtg == .save_err_return_trace_index) continue;
            if (mtg == .dbg_stmt or mtg == .dbg_empty_stmt) continue;
            if (mtg == .alloc) continue;
            if (mtg == .store or mtg == .store_safe) {
                const sbin = datas[@intFromEnum(mb)].bin_op;
                const dest = sbin.lhs.toIndex() orelse {
                    body_pre_ok = false;
                    break;
                };
                var dest_is_valloc = false;
                for (pre_ls.alloc_defs.items) |ad| if (ad == dest) {
                    dest_is_valloc = true;
                    break;
                };
                if (!dest_is_valloc) {
                    body_pre_ok = false;
                    break;
                }
                continue;
            }
            if (mtg == .dbg_var_ptr or mtg == .dbg_var_val or mtg == .dbg_arg_inline) {
                const dop = datas[@intFromEnum(mb)].pl_op.operand;
                const doi = dop.toIndexAllowNone() orelse {
                    body_pre_ok = false;
                    break;
                };
                if (tags[@intFromEnum(doi)] != .alloc) {
                    body_pre_ok = false;
                    break;
                }
                continue;
            }
            if (mtg == .load) continue; // Second-increment tail load (return i; downstream
            // tail convergence recognizes)
            body_pre_ok = false;
            break;
        }
        if (body_pre_ok) {
            // Non-void R tail-convergence re-check (second-increment gate moved up, zero
            // mutation; same check inside assembly as defensive re-check).
            if (r_ty.toIntern() != .void_type) {
                const zop = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
                if (zop.toIndexAllowNone()) |zoi| {
                    if (pre_ls.alloc_defs.items.len != 1) return false;
                    if (sema.air_instructions.items(.tag)[@intFromEnum(zoi)] != .load) return false;
                    const ldty = sema.air_instructions.items(.data)[@intFromEnum(zoi)].ty_op.ty.toType();
                    if (ldty.toIntern() != r_ty.toIntern()) return false;
                }
            }
            log.debug("comp {} bodyfast: enter", .{func_index});
            return try lowerCompLoopBodyFast(pt, sema, func_index, r_ty, n_users, pre_ls);
        }
    };
    // D partition (zero mutation after the gate: pure list append, OOM means false):
    // pre_code splits by cond container position into the true pre-segment (R0) and
    // post-segment (Ra). Sema order kept: pre_code keeps main_body order, unique split
    // point.
    var pre_pre: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer pre_pre.deinit(gpa);
    var pre_post: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer pre_post.deinit(gpa);
    if (cond_owner != null and arm_sites.items.len == 2) {
        const anchor = cond_wrap orelse cond_owner.?;
        var past_anchor = false;
        for (main_body) |mb| {
            if (mb == anchor) {
                past_anchor = true;
                continue;
            }
            for (pre_code.items) |m| if (m == mb) {
                try (if (past_anchor) &pre_post else &pre_pre).append(gpa, m);
            };
        }
        // D partition (zero mutation after the gate): pre_code splits by cond container
        // position (always empty for pure shapes, the gate already guarantees).
    }
    // D pure-shape partition gate (zero mutation continued): the true pre-segment holds
    // only line numbers (R0 runs once on first entry); post-segments hold only clonable
    // pure shapes (store [const value + result-chain dest] / line numbers; Ra-dup freshly
    // clones per arm, generalized later for 5c). Other shapes -> false (5c: relaxed when
    // pre/post split + carriers generalize).
    if (cond_owner != null and sites.items.len == 0 and arm_sites.items.len == 2) {
        for (pre_pre.items) |ppi| {
            const ptg = sema.air_instructions.items(.tag)[@intFromEnum(ppi)];
            if (ptg != .dbg_stmt and ptg != .dbg_empty_stmt) return false;
        }
        for (pre_post.items) |ppi| {
            const ptg = sema.air_instructions.items(.tag)[@intFromEnum(ppi)];
            switch (ptg) {
                .dbg_stmt, .dbg_empty_stmt => {},
                .store, .store_safe => {
                    const pbin = sema.air_instructions.items(.data)[@intFromEnum(ppi)].bin_op;
                    if (pbin.rhs.toIndexAllowNone() != null) return false; // Values must be
                    // constant (SSA never crosses segments)
                    if (!destIsResultChain(sema, pbin.lhs, result_arg)) return false;
                },
                else => return false,
            }
        }
    }
    // J1-5c gate (zero mutation continued): the true pre-segment holds only line numbers;
    // pure pre-tail segments hold only pure data (JOIN executes once; cross-suspend values
    // go through spill registration; calls / control flow / alloc -> other shapes). The 5a
    // pure-shape gate above (takes effect when sites is empty).
    if (is_5c) {
        for (pre_pre.items) |ppi| {
            const ptg = sema.air_instructions.items(.tag)[@intFromEnum(ppi)];
            if (ptg != .dbg_stmt and ptg != .dbg_empty_stmt) return false;
        }
        for (pre_post.items) |ppi| {
            if (!compPureData(tags[@intFromEnum(ppi)])) return false;
        }
    }
    // zret gate: for non-void R, ret operands must be constant or defined inside post code
    // (SINK evaluates once; .arg / cross-segment SSA doesn't dominate SINK, banned).
    // Post code lands in segs[0] (B decodes first making sites non-empty, later code enters
    // segments); judged merged, emitted merged into pre_post (SINK emits exactly once).
    if (is_5b and r_ty.toIntern() != .void_type) {
        const zop5 = datas[@intFromEnum(zret)].un_op;
        if (zop5.toIndexAllowNone()) |zoi| {
            var in_post = false;
            for (pre_post.items) |m| if (m == zoi) {
                in_post = true;
                break;
            };
            if (!in_post) for (segs.items[0].items) |m| if (m == zoi) {
                in_post = true;
                break;
            };
            if (!in_post) return false;
        }
    }
    // Post code (segs[0], same as above) merged into pre_post (SINK executes once;
    // zero-mutation owned copy).
    if (is_5b) try pre_post.appendSlice(gpa, segs.items[0].items);
    // dbg follows values in pass2 (curing use-point dangling: var/ptr/inline pl_op
    // operands landing on segment values -> attach at the source segment tail;
    // constant/.arg sources dominate the whole function -> pin at top; marker/ret sources
    // -> other shapes explicitly rejected, no dangling).
    for (main_body) |inst| {
        switch (tags[@intFromEnum(inst)]) {
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {
                const dop = datas[@intFromEnum(inst)].pl_op.operand;
                const oi = dop.toIndexAllowNone() orelse continue;
                if (tags[@intFromEnum(oi)] == .arg) continue;
                // Drop z_task-sourced dbg (z_task never enters the segment flow;
                // emission-chain-head derivation has no fixed attach point; pure decoration
                // has no value semantics, accepted as-is).
                {
                    var is_ztask = false;
                    for (z_task_defs.items) |zd| if (zd == oi) {
                        is_ztask = true;
                        break;
                    };
                    if (is_ztask) continue;
                }
                // marker sources: void children (dropped at emission, no substitute) ->
                // explicitly rejected; non-void children -> attach to this station's
                // post-segment, covered by load remap at rewrite time (loads sit at else heads
                // dominating segment tails).
                var is_marker = false;
                for (sites.items, 0..) |st, si| {
                    if (st.marker != oi) continue;
                    is_marker = true;
                    if (st.child_r_ty.toIntern() == .void_type) return false;
                    try segs.items[si].append(gpa, inst);
                    break;
                }
                if (is_marker) continue;
                if (oi == zret) return false;
                var done = false;
                for (pre_code.items) |m| if (m == oi) {
                    try pre_code.append(gpa, inst);
                    done = true;
                    break;
                };
                if (!done) {
                    for (segs.items) |*sg| {
                        for (sg.items) |m| if (m == oi) {
                            try sg.append(gpa, inst);
                            done = true;
                            break;
                        };
                        if (done) break;
                    }
                }
                if (!done) {
                    // Straight-line var-sourced dbg attach (operand = set alloc; attach to
                    // pre_code once on first entry, dominating all uses - post-rewrite
                    // operands are slot pointers, one attach never resurrects).
                    for (straight_allocs.items) |sa| if (sa == oi) {
                        try pre_code.append(gpa, inst);
                        done = true;
                        break;
                    };
                }
                if (!done) return false;
            },
            else => {},
        }
    }
    // F12 owned copy (main top body; station args/ptypes already owned per station, see
    // the gate section). 5a diagnostics (always runs after survey; locating silent-false
    // inside gates, zero production impact).
    log.debug("comp {} 5a-survey: sites={} segs={} cond={}", .{ func_index, sites.items.len, segs.items.len, cond_owner != null });
    var oc_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer oc_body.deinit(gpa);
    try oc_body.appendSlice(gpa, main_body);
    // Station arg-source gate (prologue .arg / constants used directly; pre sources reach
    // all stations through the frame (R0->S via indirectbr, LLVM true dominance cut off,
    // station 1's direct link cut the same - the t7b2b case; 4d setup-spill registration,
    // S segments fetch); segs immediate-predecessor sources (def in segs[sk-1], computed
    // right after segs code inside this station's S segment) -> late mechanism (S-segment
    // segs code directly referenced then stored into the child frame; R-segment
    // child-frame loads pass back - first drive stores the value, resume reuses; probe
    // comp-arg-from-prev-seg is the spec). Limits: flat straight-line shapes only (arm
    // 5b/5c pre-chain setups sit before cond; crashing on uncomputed predecessor
    // sources); the source def's user set stays inside this station's inner call + this
    // segment (4b zero registration -> S-segment 4d never misreads frame slots); other
    // segs sources (multi-segment spans) / late segments / markers -> rejected
    // (frame-slot-grade promotion when needed). Other shapes -> false, zero mutation.)
    // Arg derivation chains member-ized (zero AIR mutation, list only): non-top-level-
    // member args (Sema-synthesized coercions like array_to_slice) must chain purely into
    // segments - chain links enter pre (once on first entry, dominating setup; R always
    // 4a child-frame load-back, never pre values). Chain = ty_op pure-derivation family
    // (bitcast / array_to_slice) + depth <= 2; roots in {straight set, pre members, .arg}
    // + constants (seg-member roots fail dominance -> other shapes). Zero regression: the
    // old road always rejects non-member args (in_pre miss -> sk gate); this pass only adds
    // recognition.
    for (sites.items) |st| {
        for (st.args.items) |su| {
            const oi = su.toIndexAllowNone() orelse continue;
            if (tags[@intFromEnum(oi)] == .arg) continue;
            var is_mem = false;
            for (pre_code.items) |m| if (m == oi) {
                is_mem = true;
                break;
            };
            if (!is_mem) for (segs.items) |*sg| {
                for (sg.items) |m| if (m == oi) {
                    is_mem = true;
                    break;
                };
                if (is_mem) break;
            };
            if (is_mem) continue;
            var chain: [3]Air.Inst.Index = undefined;
            var nchain: usize = 0;
            var cur = oi;
            var depth: u32 = 0;
            var ok = false;
            while (depth < 2) : (depth += 1) {
                const ct = tags[@intFromEnum(cur)];
                if (ct != .bitcast and ct != .array_to_slice) break;
                if (nchain >= chain.len) break;
                chain[nchain] = cur;
                nchain += 1;
                const op = datas[@intFromEnum(cur)].ty_op.operand;
                if (op.toIndexAllowNone() == null) {
                    ok = true;
                    break;
                } // Constant root
                const ro = op.toIndexAllowNone().?;
                if (tags[@intFromEnum(ro)] == .arg) {
                    ok = true;
                    break;
                }
                var rooted = false;
                for (straight_allocs.items) |sa| if (sa == ro) {
                    rooted = true;
                    break;
                };
                if (!rooted) {
                    for (pre_code.items) |m| {
                        if (m == ro) {
                            rooted = true;
                            break;
                        }
                    }
                }
                if (rooted) {
                    ok = true;
                    break;
                }
                // Non-root: seg members -> dominance fails, reject; non-members -> keep
                // climbing (next round checks purity).
                var rmem = false;
                for (segs.items) |*sg| {
                    for (sg.items) |m| if (m == ro) {
                        rmem = true;
                        break;
                    };
                    if (rmem) break;
                }
                if (rmem) break;
                cur = ro;
            }
            if (!ok) continue; // Other shapes -> rejected by the old road below
            var ci: usize = 0;
            while (ci < nchain) : (ci += 1) {
                var dup = false;
                for (pre_code.items) |m| if (m == chain[ci]) {
                    dup = true;
                    break;
                };
                if (!dup) try pre_code.append(gpa, chain[ci]);
            }
            log.debug("comp {} argderiv oi=%{} n={}", .{ func_index, @intFromEnum(oi), nchain });
        }
    }
    for (sites.items, 0..) |st, sk| {
        for (st.args.items) |su| {
            const oi = su.toIndexAllowNone() orelse continue;
            if (tags[@intFromEnum(oi)] == .arg) continue;
            // Straight-line var args (&var) pass straight through (post-rewrite they are
            // entry-derived slot pointers dominating the whole function, same class as .arg
            // / constants; spill registration banned - slot pointers are not storable
            // values, registering means dangling).
            var is_varg = false;
            for (straight_allocs.items) |sa| if (sa == oi) {
                is_varg = true;
                break;
            };
            if (is_varg) continue;
            var in_pre = false;
            for (pre_code.items) |m| if (m == oi) {
                in_pre = true;
                break;
            };
            if (in_pre) {
                var known = false;
                for (spill_vals.items) |v| if (v == oi) {
                    known = true;
                    break;
                };
                if (!known) try spill_vals.append(gpa, oi);
                continue;
            }
            if (arm_sites.items.len != 0 or sk == 0) return false;
            var in_prev_seg = false;
            for (segs.items[sk - 1].items) |m| if (m == oi) {
                in_prev_seg = true;
                break;
            };
            if (!in_prev_seg) return false;
            // Immediate-predecessor-source user-set limit (4b zero registration; keeps other
            // post-segment users from causing 4d misreads).
            var walker = RefWalker{ .sema = sema };
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var ui: u32 = 0;
            while (ui < flat_len) : (ui += 1) {
                const user: Air.Inst.Index = @enumFromInt(ui);
                if (user == oi) continue;
                const rr = try walker.visit(user, .{ .find = oi });
                if (!rr.ok) return false;
                if (!rr.found) continue;
                switch (tags[@intFromEnum(user)]) {
                    .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                    .call => {
                        if (user == st.inner) continue;
                        return false;
                    },
                    else => {
                        var inside = false;
                        for (segs.items[sk - 1].items) |m2| if (m2 == user) {
                            inside = true;
                            break;
                        };
                        if (!inside) return false;
                    },
                }
            }
            continue;
        }
    }
    // Segment dominance gate (LLVM true dominance: resume may skip pre and any segment
    // head; segment values serve only their own segment + dbg; the last segment (post)
    // additionally admits tail ret operands; cross-segment value flows -> frame. Other
    // shapes -> false, zero mutation.)
    {
        const n_seg: usize = segs.items.len; // segs[0..N-1]; pre takes the sentinel slot
        // n_seg
        var li: usize = 0;
        while (li <= n_seg) : (li += 1) {
            const sg: []const Air.Inst.Index = if (li == n_seg) pre_code.items else segs.items[li].items;
            const is_post = li + 1 == n_seg;
            for (sg) |src| {
                // Skip loop var-framing sources (at rewrite time the walker
                // wholesale-replaces with frame slots + !ok fail-fast; the old road's
                // loop_site always null, untouched).
                if (loop_site) |*dls| {
                    var is_valloc = false;
                    for (dls.alloc_defs.items) |ad| if (ad == src) {
                        is_valloc = true;
                        break;
                    };
                    if (is_valloc) continue;
                }
                var walker = RefWalker{ .sema = sema };
                const flat_len: u32 = @intCast(sema.air_instructions.len);
                var ui: u32 = 0;
                while (ui < flat_len) : (ui += 1) {
                    const user: Air.Inst.Index = @enumFromInt(ui);
                    if (user == src) continue;
                    if (!reach_set.contains(user)) continue;
                    const rr = try walker.visit(user, .{ .find = src });
                    if (!rr.ok) return false;
                    if (!rr.found) continue;
                    // Skip in-guard use points (guards emit in place with the segment flow;
                    // in-block edges adjacent in order keep dominance valid, with P2
                    // emission-order cross-checking as backstop; block bodies opaque to the
                    // segment gate would friendly-fire - RefWalker never enters bodies, so this
                    // is the only explicit skip).
                    if (zInGuard(sema, guard_blks.items, user)) continue;
                    switch (tags[@intFromEnum(user)]) {
                        .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => continue,
                        .ret, .ret_safe => {
                            if (user == zret and is_post) continue; // Same-segment (post)
                            // source used directly
                            // Cross-segment source + tail ret use point -> spill registration
                            // (loads sit at last-station else heads, dominating res_store).
                            if (user == zret) {
                                var known = false;
                                for (spill_vals.items) |v| if (v == src) {
                                    known = true;
                                    break;
                                };
                                if (!known) try spill_vals.append(gpa, src);
                                try spill_uses.append(gpa, .{ .user = user, .val = src });
                                continue;
                            }
                            return false;
                        },
                        else => {
                            // Station inner call args: pre sources serve any station (4d setup-spill
                            // links); segs[j] sources require station number > j; the rest must be
                            // same-segment. Ordinary calls (non-station inner) share the mechanism
                            // with other instructions - in-segment def-use directly linked (LLVM
                            // in-segment SSA); cross-segment args take 4b frame-slot fetch remap.
                            if (tags[@intFromEnum(user)] == .call) {
                                var is_site_inner = false;
                                for (sites.items, 0..) |stu, sj| {
                                    if (stu.inner != user) continue;
                                    is_site_inner = true;
                                    // li==n_seg is the pre sentinel (station gate 4d registration);
                                    // other li means segs[li].
                                    if (li != n_seg and sj <= li) return false;
                                    break;
                                }
                                if (is_site_inner) continue;
                                // Ordinary calls: fall to the generic segment check (same-segment
                                // inside / post-segment 4b registration).
                            }
                            var inside = false;
                            for (sg) |m| if (m == user) {
                                inside = true;
                                break;
                            };
                            if (inside) continue;
                            // 4b: post-segment use points -> frame spill registration (use points
                            // inside late segments; early segments / elsewhere -> rejected; inner
                            // other-stations handled in the upper branch, non-segment-member markers
                            // never reach here).
                            var later = false;
                            var lj: usize = if (li == n_seg) 0 else li + 1;
                            while (lj < segs.items.len) : (lj += 1) {
                                for (segs.items[lj].items) |m| if (m == user) {
                                    later = true;
                                    break;
                                };
                                if (later) break;
                            }
                            if (!later) return false;
                            var known = false;
                            for (spill_vals.items) |v| if (v == src) {
                                known = true;
                                break;
                            };
                            if (!known) try spill_vals.append(gpa, src);
                            try spill_uses.append(gpa, .{ .user = user, .val = src });
                        },
                    }
                }
            }
        }
    }
    // Marker use-point gate (per station; runs on owned bodies, borrows detached):
    // non-dbg use points -> other shapes (`_ =` drops have zero use points, no rewrite in
    // this increment). Walker all-ok pre-verified (the rewrite section deterministically
    // re-runs the same input; post-gate !ok means a gate bug -> fail-fast, no silent
    // miscompiles; rolling back (return false) allowed only in gate sections (zero
    // mutation), never after rewriting starts.) Marker use-point gate (per station): void
    // children -> non-dbg use points mean other shapes; non-void children -> use points
    // register spill (4c: in-station-segment direct uses take else-head load global remap;
    // any cross-segment (post-segment/zret) makes all use points fetch per segment; early
    // segments (use-before-def) / elsewhere -> rejected).
    for (sites.items, 0..) |st, si| {
        const zm = st.marker;
        const nonvoid_m = st.child_r_ty.toIntern() != .void_type;
        var walker = RefWalker{ .sema = sema };
        const flat_len: u32 = @intCast(sema.air_instructions.len);
        var ui: u32 = 0;
        while (ui < flat_len) : (ui += 1) {
            const user: Air.Inst.Index = @enumFromInt(ui);
            if (user == zm) continue;
            if (!reach_set.contains(user)) continue;
            const rr = try walker.visit(user, .{ .find = zm });
            if (!rr.ok) return false;
            if (!rr.found) continue;
            switch (tags[@intFromEnum(user)]) {
                .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {
                    if (!nonvoid_m) continue;
                    // Non-void marker dbg: register (pass2 already attached to the station
                    // segment, covered by either emission choice).
                    var known = false;
                    for (zspill_marks.items) |z| if (z.marker == zm) {
                        known = true;
                        break;
                    };
                    if (!known) try zspill_marks.append(gpa, .{ .marker = zm, .si = si });
                    // P1: markers enter spill_vals to take frame slots (exact slot types =
                    // child R).
                    {
                        var has = false;
                        for (spill_vals.items) |v| if (v == zm) {
                            has = true;
                            break;
                        };
                        if (!has) try spill_vals.append(gpa, zm);
                    }
                    try spill_uses.append(gpa, .{ .user = user, .val = zm });
                    continue;
                },
                else => {
                    // pre-driver cond condition-bit consumption (values travel frame spill
                    // slots, R_sel routes via frame load; the original cond orphaned; emission
                    // in pre-chain + SINK. Non-pre follows below).
                    if (si < npre and cond_owner != null and user == cond_owner.?) {
                        if (!nonvoid_m) return false; // void values cannot serve as conditions
                        // (fail-fast)
                        // pre args must use .arg / constants directly (setup runs once on first
                        // entry, entry dominates; segment values -> later).
                        for (st.args.items) |sa| {
                            const sai = sa.toIndexAllowNone() orelse continue;
                            if (tags[@intFromEnum(sai)] == .arg) continue;
                            return false;
                        }
                        var known = false;
                        for (zspill_marks.items) |z| if (z.marker == zm) {
                            known = true;
                            break;
                        };
                        if (!known) try zspill_marks.append(gpa, .{ .marker = zm, .si = si });
                        {
                            var has = false;
                            for (spill_vals.items) |v| if (v == zm) {
                                has = true;
                                break;
                            };
                            if (!has) try spill_vals.append(gpa, zm);
                        }
                        try spill_uses.append(gpa, .{ .user = user, .val = zm });
                        continue;
                    }
                    if (!nonvoid_m) return false;
                    // Register (dedupe markers; record all use points, emission picks either).
                    var known = false;
                    for (zspill_marks.items) |z| if (z.marker == zm) {
                        known = true;
                        break;
                    };
                    if (!known) try zspill_marks.append(gpa, .{ .marker = zm, .si = si });
                    // P1: markers enter spill_vals to take frame slots (exact slot types =
                    // child R).
                    {
                        var has = false;
                        for (spill_vals.items) |v| if (v == zm) {
                            has = true;
                            break;
                        };
                        if (!has) try spill_vals.append(gpa, zm);
                    }
                    try spill_uses.append(gpa, .{ .user = user, .val = zm });
                    // Early segments / elsewhere -> rejected (post-segments + tail ret admitted
                    // after registration).
                    if (user == zret) continue;
                    var in_later = false;
                    var j: usize = si;
                    while (j < segs.items.len) : (j += 1) {
                        for (segs.items[j].items) |m| if (m == user) {
                            in_later = true;
                            break;
                        };
                        if (in_later) break;
                    }
                    if (!in_later) return false;
                },
            }
        }
    }
    // comp param use-point pre-verification (owned bodies; the rewrite section
    // deterministically re-runs the same input; post-gate !ok means a gate bug ->
    // fail-fast; admitted shapes: station inner call args / segmented pure stores / dbg /
    // tail ret; other shapes -> false explicitly rejected).
    for (oc_body.items) |ainst| {
        if (tags[@intFromEnum(ainst)] != .arg) continue;
        var walker = RefWalker{ .sema = sema };
        const flat_len: u32 = @intCast(sema.air_instructions.len);
        var ui: u32 = 0;
        while (ui < flat_len) : (ui += 1) {
            const user: Air.Inst.Index = @enumFromInt(ui);
            if (user == ainst) continue;
            if (!reach_set.contains(user)) continue;
            const rr = try walker.visit(user, .{ .find = ainst });
            if (!rr.ok) return false;
            if (!rr.found) continue;
            switch (tags[@intFromEnum(user)]) {
                // 5a: cond condition-bit consumption of prologue args legal (cond kept in
                // place; at rewrite time arg -> frame load remap, prologue dominates the whole
                // function; straight shapes have no cond, this branch reachable only for arm
                // shapes).
                .call, .cond_br, .switch_br, .loop_switch_br, .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline, .ret, .ret_safe, .store, .store_safe => continue,
                else => {
                    if (!compPureData(tags[@intFromEnum(user)])) return false;
                },
            }
        }
    }
    // Child-frame max sizing (logical union single slot: zMaxUnionTy; any child alignment
    // exceeding the slot -> false. Probe frames all u32 tuples, always passing; hetero
    // big-alignment -> true union. Other shapes -> false, zero mutation.) Straight-line
    // sites / in-arm arm_sites pick one (mutually exclusive, the gate section already
    // guarantees). Loop single station (loop_site sole source; sites/arm both empty, the
    // gate section already guarantees).
    var max_child_ty: Type = if (sites.items.len > 0) sites.items[0].child_ty else if (arm_sites.items.len > 0) arm_sites.items[0].child_ty else if (loop_site) |*lsp| lsp.child_ty else if (switch_site) |*swsp| swsp.arms.items[0].child_ty else unreachable;
    if (sites.items.len > 0) {
        for (sites.items[1..]) |st| max_child_ty = zMaxUnionTy(max_child_ty, st.child_ty, zcu);
        for (sites.items) |st| {
            const ca = st.child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            const ma = max_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            if (ca > ma) return false;
        }
    } else if (arm_sites.items.len > 0) {
        for (arm_sites.items[1..]) |as| max_child_ty = zMaxUnionTy(max_child_ty, as.child_ty, zcu);
        for (arm_sites.items) |as| {
            const ca = as.child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            const ma = max_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            if (ca > ma) return false;
        }
    } else if (loop_site) |*lsp| {
        // cond-bit consumption twin stations: cond/body station frames may hetero-type -
        // child slots take max union (same mechanism as straight multi-station), alignment
        // checked isomorphically.
        if (lsp.cond_site) {
            max_child_ty = zMaxUnionTy(max_child_ty, lsp.cond_child_ty, zcu);
            const ca = lsp.cond_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            const ma = max_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            if (ca > ma) return false;
        }
    } else if (switch_site) |*swsp| {
        // switch containers: arm frames may hetero-type (child slot max union, alignment
        // checked isomorphically).
        for (swsp.arms.items[1..]) |as2| max_child_ty = zMaxUnionTy(max_child_ty, as2.child_ty, zcu);
        for (swsp.arms.items) |as2| {
            const ca = as2.child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            const ma = max_child_ty.abiAlignment(zcu).toByteUnits() orelse 0;
            if (ca > ma) return false;
        }
    }
    // P1: zres max-union gone (child results travel stack allocs + spill frame slots).
    // Gate-check the true Task type (rolling back the canceling bit needs typed bitcast,
    // cancelPtr-isomorphic three-level lookup; miss -> false. Other shapes -> false, zero
    // mutation.)
    const task_ty: Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_fn_task_types.get(func_index)) |t| break :blk Type.fromInterned(t);
        if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(func.owner_nav)))) |t| break :blk Type.fromInterned(t);
        if (func.generic_owner != .none) {
            const go_nav = zcu.funcInfo(func.generic_owner).owner_nav;
            if (zcu.z_fn_task_types.get(@enumFromInt(@intFromEnum(go_nav)))) |t| break :blk Type.fromInterned(t);
        }
        return false;
    };
    // ===== Rewrite point (no rollback after the gate; walker !ok -> unreachable fail-fast)
    // =====
    const u32_ty = Type.fromInterned(.u32_type);
    const usize_ty = Type.fromInterned(.usize_type);
    const u32_ref = Air.internedToRef(u32_ty.toIntern());
    const usize_ref = Air.internedToRef(usize_ty.toIntern());
    const zero_u32 = Air.internedToRef((try pt.intValue(u32_ty, 0)).toIntern());
    const actor_ty: Type = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return false; // Before appends, rollbackable
        break :blk .fromInterned(zcu.z_actor_ret_ty);
    };
    const yielded_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_yielded)).toIntern());
    const done_ref = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_done)).toIntern());
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const anyopaque_ptr_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern());
    const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
    const null_opt = Air.internedToRef((try pt.nullValue(opt_anyopaque_ty)).toIntern());
    const opt_anyopaque_ref = Air.internedToRef(opt_anyopaque_ty.toIntern());
    // Frame type {pc:u32, params.., child} (single-station union-of-one is the slot itself;
    // plus max + bitcast) + registration. Loop var frame slots (fixed frame zone, before
    // child slots; moved forward isomorphically with leaf `plant var framing` - the comp
    // old road has no var framing, the loop branch registers first here; slot pointers
    // derived at entry, see the prologue section).
    const frame_ty: Type = blk: {
        var ftypes: std.ArrayListUnmanaged(InternPool.Index) = .empty;
        defer ftypes.deinit(gpa);
        var fvals: std.ArrayListUnmanaged(InternPool.Index) = .empty;
        defer fvals.deinit(gpa);
        try ftypes.append(gpa, .u32_type);
        try fvals.append(gpa, .none);
        const datas_now = sema.air_instructions.items(.data);
        var pi: u32 = 0;
        for (oc_body.items) |inst| {
            // Slice hygiene: fetch tags live per item at rewrite time (appends may
            // reallocate, entry slices dangle, see below).
            if (sema.air_instructions.items(.tag)[@intFromEnum(inst)] != .arg) continue;
            pi += 1;
            if (pi > n_users) break;
            try ftypes.append(gpa, datas_now[@intFromEnum(inst)].arg.ty.toType().toIntern());
            try fvals.append(gpa, .none);
        }
        if (loop_site) |*frame_ls| {
            for (frame_ls.alloc_tys.items) |a_ty| {
                try ftypes.append(gpa, a_ty.toIntern());
                try fvals.append(gpa, .none);
            }
        }
        // Straight-line var slots (starting at var_base + loop slot count, pointee value
        // types; child / carriers / spill derived after, shifted back).
        for (straight_tys.items) |a_ty| {
            try ftypes.append(gpa, a_ty.toIntern());
            try fvals.append(gpa, .none);
        }
        try ftypes.append(gpa, max_child_ty.toIntern());
        try fvals.append(gpa, .none);
        // D carriers (cross-segment values stored in the frame, SSA never crosses cond:
        // one slot each for frame/task/result, three fixed slots; straight shapes share the
        // layout ignoring it (24B constant overhead, the spawn side auto-aligns via
        // frame_ty_of).
        try ftypes.append(gpa, anyopaque_ptr_ty.toIntern());
        try fvals.append(gpa, .none);
        try ftypes.append(gpa, anyopaque_ptr_ty.toIntern());
        try fvals.append(gpa, .none);
        try ftypes.append(gpa, opt_anyopaque_ty.toIntern());
        try fvals.append(gpa, .none);
        // P1: zres slot gone (child results travel stack allocs + spill frame slots,
        // layout fixed).
        // loop cond-station res slot (non-void cond child results read back; position =
        // spill_base fixed - loop shapes always have empty spill_vals (no 4b registration,
        // sites=0), no slot-order conflict, assembly references the same).
        if (loop_site) |*fls| if (fls.cond_site) {
            try ftypes.append(gpa, fls.cond_child_r_ty.toIntern());
            try fvals.append(gpa, .none);
        };
        // spill slots (4b: one slot per cross-segment value, registration order, exact
        // types; empty registration means zero slots).
        for (spill_vals.items) |sv| {
            const tmp_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            try ftypes.append(gpa, tmp_air.typeOf(sv.toRef(), ip).toIntern());
            try fvals.append(gpa, .none);
        }
        break :blk .fromInterned(try ip.getTupleType(gpa, pt.tid, .{ .types = ftypes.items, .values = fvals.items }));
    };
    const frame_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(frame_ty)).toIntern());
    const u32_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern());
    // var frame slot base (fixed zone after params; child/carriers/spill shift back in
    // turn, all derived, no magic values).
    const var_base: u32 = 1 + n_users;
    const var_slots: u32 = (if (loop_site) |*slot_ls| @as(u32, @intCast(slot_ls.alloc_tys.items.len)) else 0) +
        @as(u32, @intCast(straight_tys.items.len));
    const child_slot: u32 = var_base + var_slots;
    // D carrier slots (frame/task/result; derivation rules above, no magic values in
    // indices).
    const carrier_frame: u32 = child_slot + 1;
    const carrier_task: u32 = child_slot + 2;
    const carrier_result: u32 = child_slot + 3;
    // P1: zres slot gone; spill slot base = after carriers (marker frame slots take the
    // generic spill registration order).
    const spill_base: u32 = carrier_result + 1;
    var lw = LowerWriter{ .sema = sema };
    var z_main: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer z_main.deinit(gpa);
    const t_arg = task_arg orelse return false; // The gate count guarantees the task slot
    // exists, belt and suspenders (before appends, rollbackable)
    // Take frame/result arg positions (hidden param order task/frame/result; the gate
    // count guarantees n_args>=3).
    var frame_arg: Air.Inst.Index = undefined;
    {
        var s2: u32 = 0;
        for (oc_body.items) |inst| {
            if (sema.air_instructions.items(.tag)[@intFromEnum(inst)] != .arg) continue;
            s2 += 1;
            if (s2 == n_users + 2) frame_arg = inst;
        }
    }
    const frame_aref = frame_arg.toRef();
    // Keep passthrough (args/dbg stay in the main body).
    for (oc_body.items) |inst| {
        switch (sema.air_instructions.items(.tag)[@intFromEnum(inst)]) {
            .arg, .dbg_stmt, .dbg_empty_stmt, .save_err_return_trace_index => try z_main.append(gpa, inst),
            // Already-attached segment values travel with their segments (gate-section
            // pass2 attached); constant/.arg sources pinned at top (dominating the whole
            // function); z_task sources dropped (same as pass2, no fixed attach point).
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline => {
                var attached = false;
                {
                    const dop = datas[@intFromEnum(inst)].pl_op.operand;
                    if (dop.toIndexAllowNone()) |doi| {
                        for (z_task_defs.items) |zd| if (zd == doi) {
                            attached = true;
                            break;
                        };
                    }
                }
                if (!attached) for (pre_code.items) |m| if (m == inst) {
                    attached = true;
                    break;
                };
                if (!attached) {
                    for (segs.items) |sg| {
                        for (sg.items) |m| if (m == inst) {
                            attached = true;
                            break;
                        };
                        if (attached) break;
                    }
                }
                if (!attached) try z_main.append(gpa, inst);
            },
            else => {},
        }
    }
    // prologue (isomorphic with leaf): casted/pc_ptr/base + param stores/loads + dispatch
    // + label0.
    const casted_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = frame_ptr_ref, .operand = frame_aref,
    } } });
    const pc_ptr_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
    } } });
    const base_idx = try lw.appendZLabelAddr(0, usize_ref);
    try z_main.appendSlice(gpa, &.{ casted_idx, base_idx }); // Missing piece filled back,
    // isomorphic with leaf
    // D arm shape: pc freshly derived inside the suspend arm instead; pc_ptr never enters
    // the body (flat orphan, invisible, zero overhead).
    if (arm_sites.items.len == 0) try z_main.append(gpa, pc_ptr_idx);
    // Non-void R: pre-synthesize the result pointer (isomorphic with leaf: unwrap
    // result_arg -> bitcast *R; chunks must not reference .arg directly, otherwise Liveness
    // treats args as dead after main-body use).
    var result_ptr_ref: ?Air.Inst.Ref = null;
    // D arm shape: result freshly derived inside Ra-dup instead (no cross-segment SSA);
    // 5c tail-station res_store needs prologue pre-synthesis.
    if (r_ty.toIntern() != .void_type and (arm_sites.items.len == 0 or sites.items.len > 0)) {
        const r_arg = result_arg orelse return false; // Before appends, rollbackable
        const opt_any = try lw.appendInstIndex(.{ .tag = .optional_payload, .data = .{ .ty_op = .{
            .ty = anyopaque_ptr_ref, .operand = r_arg.toRef(),
        } } });
        const res_cast = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(r_ty)).toIntern()),
            .operand = opt_any.toRef(),
        } } });
        result_ptr_ref = res_cast.toRef();
        try z_main.appendSlice(gpa, &.{ opt_any, res_cast });
    }
    // P1: non-void station result stack allocs (prologue top level dominates the whole
    // function; exact R). pre-drivers skipped (slot-direct, children write frame slots,
    // zero alloc).
    for (sites.items, 0..) |*st, sti| {
        if (sti < npre) continue;
        if (st.child_r_ty.toIntern() == .void_type) continue;
        const a = try lw.appendInstIndex(.{ .tag = .alloc, .data = .{ .ty = try pt.singleMutPtrType(st.child_r_ty) } });
        st.alloc = a;
        try z_main.append(gpa, a);
    }
    // params take frame (arg->load rewrite; stores belong to the drive/spawn side, actors
    // only load - isomorphic with leaf L1a).
    {
        var walker = RefWalker{ .sema = sema };
        var pi: u32 = 0;
        for (oc_body.items) |ainst| {
            // Slice hygiene: appends inside loops may reallocate; fetch live per item (file
            // discipline).
            if (sema.air_instructions.items(.tag)[@intFromEnum(ainst)] != .arg) continue;
            pi += 1;
            if (pi > n_users) break;
            const field: u32 = pi; // param slot = ordinal (pc takes 0)
            const a_ty = sema.air_instructions.items(.data)[@intFromEnum(ainst)].arg.ty.toType();
            const a_ref = Air.internedToRef(a_ty.toIntern());
            const a_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(a_ty)).toIntern());
            const fp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = a_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = field }),
            } } });
            const ld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = a_ref, .operand = fp.toRef(),
            } } });
            try z_main.appendSlice(gpa, &.{ fp, ld });
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var j: u32 = 0;
            while (j < flat_len) : (j += 1) {
                const user: Air.Inst.Index = @enumFromInt(j);
                if (user == ainst) continue;
                const rr = try walker.visit(user, .{ .replace = .{ .old = ainst, .new = ld.toRef() } });
                if (!rr.ok) unreachable; // Same input fully verified ok at the gate section;
                // deterministic re-runs must be ok
            }
            // Sync station args (each station's census copied the old .arg, now swapped to
            // load; same for in-arm stations; same for loop stations).
            for (sites.items) |*st| {
                for (st.args.items) |*sr| {
                    if (sr.toIndexAllowNone()) |oi| {
                        if (oi == ainst) sr.* = ld.toRef();
                    }
                }
            }
            for (arm_sites.items) |*as| {
                for (as.args.items) |*sr| {
                    if (sr.toIndexAllowNone()) |oi| {
                        if (oi == ainst) sr.* = ld.toRef();
                    }
                }
            }
            if (loop_site) |*ls| {
                for (ls.args.items) |*sr| {
                    if (sr.toIndexAllowNone()) |oi| {
                        if (oi == ainst) sr.* = ld.toRef();
                    }
                }
            }
        }
    }
    // Loop var-framing rewrite (isomorphic with leaf `plant var framing`: swap all alloc
    // users to entry-derived slot pointers; walker full flat scan; same input verified at
    // the gate section, rewrite-time !ok means a gate bug -> fail-fast, no silent
    // miscompiles). Position: after params-take-frame (rewrite-time appends don't
    // interfere; slice hygiene fetches live per item, see above). The old road's
    // loop_site==null always means zero rewriting, zero mutation.
    if (loop_site) |*var_ls| {
        var walker = RefWalker{ .sema = sema };
        for (var_ls.alloc_defs.items, 0..) |ad, vi| {
            const vfield: u32 = var_base + @as(u32, @intCast(vi));
            // Slot pointer types = `*T` (pointee synthesized via singleMutPtr; isomorphic
            // with leaf line 1132, never use Data.ty directly).
            const v_ty = var_ls.alloc_tys.items[vi];
            const v_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(v_ty)).toIntern());
            const vfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = v_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = vfield }),
            } } });
            try z_main.append(gpa, vfp);
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var ui: u32 = 0;
            while (ui < flat_len) : (ui += 1) {
                const user: Air.Inst.Index = @enumFromInt(ui);
                if (user == ad) continue;
                const rr = try walker.visit(user, .{ .replace = .{ .old = ad, .new = vfp.toRef() } });
                if (!rr.ok) return false;
            }
        }
    }
    // Straight-line var promotion rewrite (isomorphic with loop blocks: swap all alloc
    // users to entry-derived slot pointers; walker full flat scan; rewrite-time !ok means
    // a gate bug -> fail-fast; straight slots = var_base + loop slot count + vi). The old
    // road's set always empty, zero rewriting. Sync station args (census old allocs now
    // swapped to slot pointers; same for arm/loop stations - the exclusion gate already
    // guarantees those stay empty, syncing defensively). Position: after
    // params-take-frame (appends don't interfere, fetch live per item).
    if (straight_allocs.items.len > 0) {
        var walker = RefWalker{ .sema = sema };
        const loop_n: u32 = if (loop_site) |*vls2| @as(u32, @intCast(vls2.alloc_tys.items.len)) else 0;
        for (straight_allocs.items, 0..) |ad, vi| {
            const vfield: u32 = var_base + loop_n + @as(u32, @intCast(vi));
            // Slot pointer types = `*T` (pointee synthesized via singleMutPtr; isomorphic
            // with loop blocks).
            const v_ty = straight_tys.items[vi];
            const v_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(v_ty)).toIntern());
            const vfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = v_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = vfield }),
            } } });
            try z_main.append(gpa, vfp);
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var ui: u32 = 0;
            while (ui < flat_len) : (ui += 1) {
                const user: Air.Inst.Index = @enumFromInt(ui);
                if (user == ad) continue;
                const rr = try walker.visit(user, .{ .replace = .{ .old = ad, .new = vfp.toRef() } });
                if (!rr.ok) return false;
            }
            for (sites.items) |*st| {
                for (st.args.items) |*sr| {
                    if (sr.toIndexAllowNone()) |sri| {
                        if (sri == ad) sr.* = vfp.toRef();
                    }
                }
            }
            for (arm_sites.items) |*as| {
                for (as.args.items) |*sr| {
                    if (sr.toIndexAllowNone()) |sri| {
                        if (sri == ad) sr.* = vfp.toRef();
                    }
                }
            }
            if (loop_site) |*lls| {
                for (lls.args.items) |*sr| {
                    if (sr.toIndexAllowNone()) |sri| {
                        if (sri == ad) sr.* = vfp.toRef();
                    }
                }
            }
        }
    }
    // dispatch (ids=[0,R1=1,EXIT=2,DONE=3], numbering isomorphic with leaf) + first
    // label. D arm shape: dispatch uses a fresh derivation (pc_ptr orphaned, invisible;
    // first entry / re-drives all read the frame's true value).
    const disp_pc_ptr: Air.Inst.Ref = if (arm_sites.items.len == 0) pc_ptr_idx.toRef() else blk: {
        const dpf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = u32_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
        } } });
        try z_main.append(gpa, dpf);
        break :blk dpf.toRef();
    };
    const z_pc_idx = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = u32_ref, .operand = disp_pc_ptr,
    } } });
    const z_pc_wide_idx = try lw.appendInstIndex(.{ .tag = .intcast, .data = .{ .ty_op = .{
        .ty = usize_ref, .operand = z_pc_idx.toRef(),
    } } });
    const z_target_idx = try lw.appendInstIndex(.{ .tag = .add, .data = .{ .bin_op = .{
        .lhs = base_idx.toRef(), .rhs = z_pc_wide_idx.toRef(),
    } } });
    var ids: std.ArrayListUnmanaged(u32) = .empty;
    defer ids.deinit(gpa);
    // dispatch table = [0, R_1..R_N, EXIT, DONE] (R_k = k; numbering isomorphic with
    // leaf, degenerating to a straight single station when N = 1). In-arm shape N = arm
    // station count (2), R_k = arm order + 1 (then = 1, else = 2). J1: unified R numbering
    // (arm R = 1..2 first, tail station R = 3.. after; 5a / straight degenerate
    // identically). Loop single station (N = 1 fixed; R_1 lands inside the suspend arm,
    // see assembly). cond-bit consumption loop twin stations (cond station R_cond = 1 +
    // body station R_body = 2, each storing pc). switch containers N = arm count (each arm
    // R_arm = arm order + 1, resume pc lands in the actually-executed arm).
    const loop_ns: usize = if (loop_site) |*lsp| (if (lsp.cond_site) 2 else 1) else 0;
    const sw_ns: usize = if (switch_site) |*swsp| swsp.n_arms else 0;
    const z_ns: u32 = @intCast(sites.items.len + arm_sites.items.len + loop_ns + sw_ns);
    {
        var i: u32 = 0;
        while (i <= z_ns + 2) : (i += 1) try ids.append(gpa, i);
        // D arm shape: setup entries enter the table (direct-jump targets must be listed;
        // pc never takes setup entries; J1 JOIN (5c arms -> tail join point) enters the table
        // too - emission-time snapshot, subset coverage is legal, see appendZIndirectBr).
        if (arm_sites.items.len > 0) try ids.appendSlice(gpa, &.{ z_ns + 3, z_ns + 4 });
        // flat straight: S_k = N+3+k enters the table (arm-number range free for reuse
        // when arms==0; pc never takes S, direct-jump targets must be listed,
        // appendZIndirectBr snapshot coverage is legal).
        if (arm_sites.items.len == 0 and !is_5b and sites.items.len > 0) {
            var sk: u32 = 0;
            while (sk < @as(u32, @intCast(sites.items.len))) : (sk += 1)
                try ids.append(gpa, z_ns + 3 + sk);
            // F plan: S_END (=N+3+N) enters the table (last-station segs + res_store
            // segment, direct-jump target).
            try ids.append(gpa, z_ns + 3 + @as(u32, @intCast(sites.items.len)));
        }
        if (is_5c) try ids.append(gpa, z_ns + 5);
        // Jump labels enter the table (S_pre_j = N+5+j, RSEL = N+5+npre, SINK = N+6+npre;
        // 5b and 5c disjoint, N+5 reuse conflict-free; all three are direct-jump targets,
        // pc never takes them).
        if (is_5b) {
            var pjj: u32 = 0;
            while (pjj < @as(u32, @intCast(npre))) : (pjj += 1) try ids.append(gpa, z_ns + 5 + pjj);
            try ids.appendSlice(gpa, &.{ z_ns + 5 + @as(u32, @intCast(npre)), z_ns + 6 + @as(u32, @intCast(npre)) });
        }
    }
    const z_exit_id: u32 = z_ns + 1;
    const z_done_id: u32 = z_ns + 2;
    // J1 JOIN id (5c arms -> tail join point; direct-jump target, pc never takes it;
    // derived from N+5, no magic values).
    const z_join_id: u32 = z_ns + 5;
    // ids (5b jump labels; statically referenced means used, see runtime branches below;
    // pc never takes them).
    const z_rsel_id: u32 = z_ns + 5 + @as(u32, @intCast(npre)); // R_sel entry
    const z_sink_id: u32 = z_ns + 6 + @as(u32, @intCast(npre)); // arm-done join point
    const z_disp_idx = try lw.appendZIndirectBr(z_target_idx.toRef(), ids.items);
    const z_base_addr = try lw.appendZLabelAddr(0, usize_ref);
    _ = z_base_addr;
    try z_main.appendSlice(gpa, &.{ z_pc_idx, z_pc_wide_idx, z_target_idx, z_disp_idx });
    try z_main.append(gpa, try lw.appendZLabel(0));
    // Expansion CONT label base (starts after S_END; static jumps never enter the dispatch
    // ids table; arm shapes zero-use zero-overhead).
    const z_cont_base: u32 = z_ns + 3 + @as(u32, @intCast(sites.items.len)) + 1;
    var z_cont_id: u32 = z_cont_base;
    // D: arm-shape true pre-segments land in R0 (pre-tail pure segments go to JOIN, 5c;
    // straight-shape pre_code is the true pre-segment, reused). Straight-shape pre_code
    // expands per expansion point in the segment flow (emitSegFlow); arm-shape pre_pre has
    // no expansion (gate). switch: pre_code = post-container tail code (with load/ret),
    // never entering the prologue - lowerCompSwitch emits tail-code handling uniformly
    // (post-block semantics: linear execution after done exits the block; resume goes
    // straight to in-arm R, never passing here).
    if (arm_sites.items.len > 0) {
        try z_main.appendSlice(gpa, pre_pre.items);
    } else if (switch_site == null) {
        try emitSegFlow(pt, sema, &lw, &z_main, erets.items, r_ty, result_ptr_ref, z_done_id, t_arg.toRef(), pre_code.items, &z_cont_id);
    } // Pre-segments run once on first entry (pure; resume skips via dispatch)
    // 4b: pre-segment spill stores (once on first entry, frame persistent; slot =
    // spill_base + registration order). J1: 5c naturally no-op (pre_seg = pre_pre holds
    // only line numbers, spill vals never hit; pre-tail pure-segment stores go to JOIN).
    // D: arm shapes follow the pre-segment partition (5c pre-tail pure-segment stores go
    // to JOIN; pure-shape registration always empty).
    const pre_seg: []const Air.Inst.Index = if (arm_sites.items.len > 0) pre_pre.items else pre_code.items;
    for (spill_vals.items, 0..) |sv, si| {
        var in_pre = false;
        for (pre_seg) |m| if (m == sv) {
            in_pre = true;
            break;
        };
        if (!in_pre) continue;
        const tmp_air_pre: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        const sv_ty = tmp_air_pre.typeOf(sv.toRef(), ip);
        const sfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(sv_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(si)) }),
        } } });
        const sst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = sfp.toRef(), .rhs = sv.toRef(),
        } } });
        try z_main.appendSlice(gpa, &.{ sfp, sst });
    }
    // D unified model (frame-carrier): Sema cond only routes (R_sel: both arms first write
    // carriers then jump straight to this station's setup entry; both arms divergent,
    // self-closed, zero mirror death; no stations, no br, no block); both-arm stations
    // land in main-road straight segments (Sk labeled + setup on first entry + R labeled +
    // re-derive + call + cmp + cond {then:[store pc jump EXIT] else:[Ra-dup jump DONE]});
    // post-segments copied per arm into Ra-dup. Invariants: SSA never crosses cond -
    // cross-segment values (frame/task/result) travel frame slots, everything freshly
    // derived inside segments; the else arm transitively consumes all post-live (%18 via
    // the Ra-dup result chain). R_k = arm order + 1 (then = 1, else = 2); setup entries =
    // N+3/N+4 (first-entry direct jump); EXIT/DONE sit at N+1/N+2. R_sel unlabeled (first
    // entry arrives by fallthrough, re-drives pass over). J1 JOIN = N+5 (5c arms -> tail
    // join point, direct-jump target, enters the ids table, pc never takes it); EXIT/DONE
    // sit at N+1/N+2. Gate section already guarantees void children. Diagnostics (always
    // runs before the rewrite point; a missing premit means task/actor/result/param
    // sections silently false).
    log.debug("comp {} 5a-premit: sites={} arms={}", .{ func_index, sites.items.len, arm_sites.items.len });
    if (arm_sites.items.len > 0) {
        const z_yret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = yielded_ref } });
        const co = arm_sites.items[0].owner;
        const cx5e = blk: {
            const tmp5e: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            break :blk tmp5e.extraData(Air.CondBr, sema.air_instructions.items(.data)[@intFromEnum(co)].pl_op.payload);
        };
        const then5e: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx5e.end..][0..cx5e.data.then_body_len]);
        const else5e: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cx5e.end + cx5e.data.then_body_len ..][0..cx5e.data.else_body_len]);
        // Detach owned (addExtra inside the loop below may reallocate extra, borrowed
        // slices dangle; F12).
        var then_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer then_owned.deinit(gpa);
        var else_owned: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer else_owned.deinit(gpa);
        try then_owned.appendSlice(gpa, then5e);
        try else_owned.appendSlice(gpa, else5e);
        // D flat: R_sel new_arms deleted (condbr reaches directly, no arms). D: R_sel
        // deletes both arms + main-road section buffers (emitted in ai order; zero cond,
        // free order).
        var seg_bufs: [2]std.ArrayListUnmanaged(Air.Inst.Index) = .{ .empty, .empty };
        defer {
            for (seg_bufs[0..]) |*sb| sb.deinit(gpa);
        }
        const z_s1_id: u32 = z_ns + 3;
        const z_s2_id: u32 = z_ns + 4;
        for (arm_sites.items, 0..) |as, ai| {
            const rid: u32 = @intCast(ai + 1);
            // D flat: R_sel arms deleted (condbr reaches directly; Sema arm-prefix line
            // numbers orphaned, zero semantics).
            const sk_id: u32 = if (as.then_arm) z_s1_id else z_s2_id;
            // Rk main-road section (isomorphic with the straight main trunk; Sk labeled +
            // setup once on first entry, re-derived after the R label).
            var sg = &seg_bufs[ai];
            try sg.append(gpa, try lw.appendZLabel(sk_id));
            // D: fresh in-segment frame pointer (slot-loaded; SSA never crosses segments. R
            // passes over setup, re-derived below. D flat: in-segment frame chain hangs %18
            // directly (zero cond, flat sharing legal, isomorphic with leaf).
            const seg_cff = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(anyopaque_ptr_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = carrier_frame }),
            } } });
            const seg_f_any = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = anyopaque_ptr_ref, .operand = seg_cff.toRef(),
            } } });
            const seg_f = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = frame_ptr_ref, .operand = seg_f_any.toRef(),
            } } });
            try sg.appendSlice(gpa, &.{ seg_cff, seg_f_any, seg_f });
            // setup (once on first entry; R re-entry passes over setup, child frame
            // persistent - isomorphic with straight R-head). D: child-frame derivation hangs
            // on the in-segment fresh f (no prologue sharing, SSA never crosses segments).
            const ctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = seg_f.toRef(), .field_index = child_slot }),
            } } });
            const ctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(as.child_ty)).toIntern()),
                .operand = ctp.toRef(),
            } } });
            const cpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = u32_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = ctp_k.toRef(), .field_index = 0 }),
            } } });
            const cps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = cpp.toRef(), .rhs = zero_u32,
            } } });
            try sg.appendSlice(gpa, &.{ ctp, ctp_k, cpp, cps });
            for (as.args.items, 0..) |aref, j| {
                const pj = Type.fromInterned(as.ptypes.items[j]);
                // D: .arg args freshly loaded inside the segment (params frame slots
                // resident, caller already stored; constants used directly; SSA never crosses
                // segments).
                const aop: Air.Inst.Ref = blk: {
                    const aoi = aref.toIndexAllowNone() orelse break :blk aref;
                    if (sema.air_instructions.items(.tag)[@intFromEnum(aoi)] != .arg) break :blk aref;
                    const apf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(pj)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = seg_f.toRef(), .field_index = @intCast(1 + j) }),
                    } } });
                    const ald = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                        .ty = Air.internedToRef(pj.toIntern()), .operand = apf.toRef(),
                    } } });
                    try sg.appendSlice(gpa, &.{ apf, ald });
                    break :blk ald.toRef();
                };
                const pp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(pj)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = ctp_k.toRef(), .field_index = @intCast(1 + j) }),
                } } });
                const pst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = pp.toRef(), .rhs = aop,
                } } });
                try sg.appendSlice(gpa, &.{ pp, pst });
            }
            // R labeled + re-derived + call + cmp + cond (isomorphic with straight; the gate
            // section guarantees void children, res always null). D: R passes over setup;
            // frame/task all freshly re-derived (slot-loaded; SSA never crosses segments).
            try sg.append(gpa, try lw.appendZLabel(rid));
            // D flat: hangs %18 directly (zero cond, flat sharing legal).
            const seg_cff2 = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(anyopaque_ptr_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = carrier_frame }),
            } } });
            const seg_f2_any = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = anyopaque_ptr_ref, .operand = seg_cff2.toRef(),
            } } });
            const seg_f2 = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = frame_ptr_ref, .operand = seg_f2_any.toRef(),
            } } });
            try sg.appendSlice(gpa, &.{ seg_cff2, seg_f2_any, seg_f2 });
            const ctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = seg_f2.toRef(), .field_index = child_slot }),
            } } });
            const ctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(as.child_ty)).toIntern()),
                .operand = ctp_r.toRef(),
            } } });
            try sg.appendSlice(gpa, &.{ ctp_r, ctp_rk });
            const cany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = anyopaque_ptr_ref, .operand = ctp_rk.toRef(),
            } } });
            try sg.append(gpa, cany);
            // D: task fresh inside the segment (slot-loaded; first-entry values read old
            // values through carriers, drive-invariant). D flat: hangs %18 directly (zero
            // cond, flat sharing legal).
            const seg_ctf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(anyopaque_ptr_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = carrier_task }),
            } } });
            const seg_t_any = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = anyopaque_ptr_ref, .operand = seg_ctf.toRef(),
            } } });
            const seg_t = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(task_ty)).toIntern()),
                .operand = seg_t_any.toRef(),
            } } });
            try sg.appendSlice(gpa, &.{ seg_ctf, seg_t_any, seg_t });
            // D: the gate section guarantees void children, res always null (see P1 for the
            // zres move-back; deleted in the block above).
            var r_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
            defer r_args.deinit(gpa);
            try r_args.appendSlice(gpa, as.args.items);
            const call = try compChildCall(pt, sema, &lw, as.callee_ref, r_args.items, seg_t.toRef(), cany.toRef(), null_opt);
            try sg.append(gpa, call);
            const cmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
                .lhs = call.toRef(), .rhs = yielded_ref,
            } } });
            try sg.append(gpa, cmp);
            // D: suspends store pc into the main frame (root = casted main frame;
            // child-frame ctp_rk banned - a child frame's field0 is the child pc; writing
            // the wrong frame pins the main pc at 0 and every drive re-runs setup; freshly
            // derived per suspend point.
            const z_pc_f = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = u32_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
            } } });
            const z_raddr = try lw.appendZLabelAddr(rid, usize_ref);
            const z_base_f = try lw.appendZLabelAddr(0, usize_ref);
            const z_off = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
                .lhs = z_raddr.toRef(), .rhs = z_base_f.toRef(),
            } } });
            const z_off32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
                .ty = u32_ref, .operand = z_off.toRef(),
            } } });
            const z_st = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = z_pc_f.toRef(), .rhs = z_off32.toRef(),
            } } });
            // D flat: suspends store pc (unconditionally; done-road pc residue read by
            // nobody). exit address-taking is dead (no consumers after condbr-ization),
            // never synthesized.
            try sg.appendSlice(gpa, &.{ z_pc_f, z_raddr, z_base_f, z_off, z_off32, z_st });
            // D flat dup: result-chain derivation (hangs seg_f2 directly; zero cond, flat
            // sharing legal; void has no rchain).
            var dup_rc: ?Air.Inst.Ref = null;
            if (r_ty.toIntern() != .void_type) {
                // D flat: hangs seg_f2 directly (in-segment flat sharing legal).
                const drf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(opt_anyopaque_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = seg_f2.toRef(), .field_index = carrier_result }),
                } } });
                const drl = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = opt_anyopaque_ref, .operand = drf.toRef(),
                } } });
                const dop = try lw.appendInstIndex(.{ .tag = .optional_payload, .data = .{ .ty_op = .{
                    .ty = anyopaque_ptr_ref, .operand = drl.toRef(),
                } } });
                const drc = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(r_ty)).toIntern()),
                    .operand = dop.toRef(),
                } } });
                try sg.appendSlice(gpa, &.{ drf, drl, dop, drc });
                dup_rc = drc.toRef();
            }
            // D flat: pre_post cloning deleted (Sema has no tail stores; results delivered
            // flat via res_store; the partition gate keeps checking). D result delivery
            // (flat unconditional; nobody reads on the yield road; void has none; the gate
            // guarantees constant zret).
            if (zret_val) |zv| {
                const rst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = dup_rc orelse unreachable, // The gate guarantees non-void
                    // (non-null zret_val means non-void)
                    .rhs = zv,
                } } });
                try sg.append(gpa, rst);
            }
            // D inner staticized (cmp -> EXIT/END; END = JOIN/SINK/DONE statically known;
            // select + address-take + indirectbr retired).
            const z_end_id: u32 = if (is_5c) z_join_id else if (is_5b) z_sink_id else z_done_id;
            const z_rj = try lw.appendZCondBr(cmp.toRef(), z_exit_id, z_end_id);
            try sg.appendSlice(gpa, &.{z_rj});
        }
        // D assembly: prologue + dispatch + carriers (stored once flat) + R_sel condbr
        // direct -> R1/R2 main-road sections -> twin tails. Sema cond/wrap referenced no
        // more (line-number orphans; arm-tail br dropped too). Zero cond: static direct
        // jumps + entry dynamic dispatch.
        const co_cond: Air.Inst.Ref = sema.air_instructions.items(.data)[@intFromEnum(co)].pl_op.operand;
        // D carriers stored once (flat first entry must pass; re-drives pass over, reaching
        // R straight via dispatch, reading old values).
        const car_fr = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = frame_ptr_ref, .operand = frame_aref,
        } } });
        const car_ff = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(anyopaque_ptr_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = car_fr.toRef(), .field_index = carrier_frame }),
        } } });
        const car_fs = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = car_ff.toRef(), .rhs = frame_aref,
        } } });
        const car_tf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(anyopaque_ptr_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = car_fr.toRef(), .field_index = carrier_task }),
        } } });
        const car_ts = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = car_tf.toRef(), .rhs = t_arg.toRef(),
        } } });
        try z_main.appendSlice(gpa, &.{ car_fr, car_ff, car_fs, car_tf, car_ts });
        if (r_ty.toIntern() != .void_type) {
            const car_rf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(opt_anyopaque_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = car_fr.toRef(), .field_index = carrier_result }),
            } } });
            const car_rs = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = car_rf.toRef(), .rhs = (result_arg orelse unreachable).toRef(),
            } } });
            try z_main.appendSlice(gpa, &.{ car_rf, car_rs });
        }
        // pre-chain (R0-zone flat straight chain: cond-drivers evaluate first, results
        // written straight into frame spill slots; setup once on first entry (resume passes
        // over via R_pre); done falls straight into the next setup / RSEL; zero cond, all
        // flat).
        if (is_5b) {
            // Locate the slot (the gate already registered; absence means a gate bug ->
            // fail-fast, no silent miscompiles).
            var psi: usize = 0;
            while (psi < spill_vals.items.len) : (psi += 1) if (spill_vals.items[psi] == sites.items[0].marker) break;
            if (psi >= spill_vals.items.len) unreachable;
            const ntail5: usize = sites.items.len - npre;
            for (sites.items[0..npre], 0..) |pst, pj| {
                const pre_rid: u32 = @as(u32, @intCast(arm_sites.items.len)) + @as(u32, @intCast(ntail5)) + @as(u32, @intCast(pj)) + 1;
                const spre_id: u32 = z_ns + 5 + @as(u32, @intCast(pj));
                try z_main.append(gpa, try lw.appendZLabel(spre_id));
                // setup (once on first entry; child pc=0 + args; .arg / constants
                // guaranteed by the gate, entry dominates).
                const pctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
                } } });
                const pctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(pst.child_ty)).toIntern()),
                    .operand = pctp.toRef(),
                } } });
                const pcpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = u32_ptr_ref,
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = pctp_k.toRef(), .field_index = z_frame_field_pc }),
                } } });
                const pcps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = pcpp.toRef(), .rhs = zero_u32,
                } } });
                try z_main.appendSlice(gpa, &.{ pctp, pctp_k, pcpp, pcps });
                for (pst.args.items, 0..) |paref, j| {
                    const ppj = Type.fromInterned(pst.ptypes.items[j]);
                    const ppp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(ppj)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = pctp_k.toRef(), .field_index = @intCast(1 + j) }),
                    } } });
                    const ppst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                        .lhs = ppp.toRef(), .rhs = paref,
                    } } });
                    try z_main.appendSlice(gpa, &.{ ppp, ppst });
                }
                // R_pre head (label + child pointer re-derived: setup values don't dominate
                // R).
                try z_main.append(gpa, try lw.appendZLabel(pre_rid));
                const pctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
                } } });
                const pctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(pst.child_ty)).toIntern()),
                    .operand = pctp_r.toRef(),
                } } });
                const pcany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = anyopaque_ptr_ref, .operand = pctp_rk.toRef(),
                } } });
                // site_res slot-direct (*R -> *anyopaque -> wrap; child results written
                // straight into frame slots, zero alloc).
                const psrp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(pst.child_r_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(psi)) }),
                } } });
                const psany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = anyopaque_ptr_ref, .operand = psrp.toRef(),
                } } });
                const pswo = try lw.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
                    .ty = opt_anyopaque_ref, .operand = psany.toRef(),
                } } });
                try z_main.appendSlice(gpa, &.{ pctp_r, pctp_rk, pcany, psrp, psany, pswo });
                const pcall = try compChildCall(pt, sema, &lw, pst.callee_ref, pst.args.items, t_arg.toRef(), pcany.toRef(), pswo.toRef());
                const pcmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
                    .lhs = pcall.toRef(), .rhs = yielded_ref,
                } } });
                try z_main.appendSlice(gpa, &.{ pcall, pcmp });
                // Suspends store pc (unconditional flat; fresh field, main-frame root;
                // done-road residue read by nobody).
                const ppcf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = u32_ptr_ref,
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
                } } });
                const prad = try lw.appendZLabelAddr(pre_rid, usize_ref);
                const pbas = try lw.appendZLabelAddr(0, usize_ref);
                const poff = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
                    .lhs = prad.toRef(), .rhs = pbas.toRef(),
                } } });
                const poff32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
                    .ty = u32_ref, .operand = poff.toRef(),
                } } });
                const pstx = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = ppcf.toRef(), .rhs = poff32.toRef(),
                } } });
                // pre-chain staticized (cmp -> EXIT / NEXT; NEXT = next setup / RSEL).
                const pnext_id: u32 = if (pj + 1 < npre) z_ns + 5 + @as(u32, @intCast(pj + 1)) else z_rsel_id;
                const pjmp = try lw.appendZCondBr(pcmp.toRef(), z_exit_id, pnext_id);
                try z_main.appendSlice(gpa, &.{ ppcf, prad, pbas, poff, poff32, pstx, pjmp });
            }
        }
        // RSEL entry (pre-chain done jump label; 5a/5c have no such label, untouched).
        if (is_5b) try z_main.append(gpa, try lw.appendZLabel(z_rsel_id));
        // D R_sel condbr direct (flat zero-mirror zero-tomb). Routing values become frame
        // loads (the cond's original operand = pre marker orphaned; the gate already
        // guarantees co_cond points at the marker).
        const co_use: Air.Inst.Ref = if (is_5b) blk: {
            var qsi: usize = 0;
            while (qsi < spill_vals.items.len) : (qsi += 1) if (spill_vals.items[qsi] == sites.items[0].marker) break;
            if (qsi >= spill_vals.items.len) unreachable; // The gate already registered
            // (same source as the pre-chain above)
            const qsf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(sites.items[0].child_r_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(qsi)) }),
            } } });
            const qld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(sites.items[0].child_r_ty.toIntern()), .operand = qsf.toRef(),
            } } });
            try z_main.appendSlice(gpa, &.{ qsf, qld });
            break :blk qld.toRef();
        } else co_cond;
        // RSEL routing staticized (cond -> setup entries).
        const rs_jump = try lw.appendZCondBr(co_use, z_s1_id, z_s2_id);
        try z_main.appendSlice(gpa, &.{rs_jump});
        try z_main.appendSlice(gpa, seg_bufs[0].items);
        try z_main.appendSlice(gpa, seg_bufs[1].items);
        // J1: 5c skips the 5a tail (DONE/EXIT twin tails + sealing back to the tail main
        // trunk; falls straight into the sites loop here). 5b skips the same (twin tails +
        // sealing back to the shared tail; SINK + sites loop (zero tail stations idle
        // naturally) after).
        if (!is_5c and !is_5b) {
            // D: no shared Ra (done roads each carry Ra-dup jumping DONE; the Sema tail ret
            // orphaned, invisible; Sema already stored results (store42 clone), res_store
            // redundantly deleted). 5a tail jumps deleted: each station's select already
            // reaches DONE directly; station sections always end with indirectbr - a kept
            // tail jump would land after a terminator (twin terminators in one BB), and LLVM
            // reports Invalid instruction with no BB.
            const z_done_lbl = try lw.appendZLabel(z_done_id);
            const z_dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
            const z_exit_lbl = try lw.appendZLabel(z_exit_id);
            try z_main.appendSlice(gpa, &.{ z_done_lbl, z_dret, z_exit_lbl, z_yret });
            try lw.setMainBody(z_main.items);
            {
                zcu.comp.mutex.lock();
                defer zcu.comp.mutex.unlock();
                zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
                const on = ip.indexToKey(func_index).func.owner_nav;
                zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(on)), frame_ty.toIntern()) catch {};
            }
            log.debug("comp {} lowered: plant-1b5a", .{func_index});
            return true;
        }
    }
    // Emit the main trunk (assembled inside-out; isomorphic with leaf nested splice
    // right-nested cond, no join labels). prefix[k] = [setup_k, R_k head]; k=0 prefixes
    // land in the main body (first-entry fallthrough), k>0 nest in else[k-1]. else_k =
    // segs[k] + (last station: [res_store?] + jump DONE; non-last: prefix[k+1] +
    // cond[k+1]).
    const z_yret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = yielded_ref } });
    // Read tail ret operands live (rewrite-time marker remap may have rewritten ret
    // operands; live reads keep res_store on the same key).
    var prefix: std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)) = .empty;
    defer {
        for (prefix.items) |*pf| pf.deinit(gpa);
        prefix.deinit(gpa);
    }
    // J1 JOIN (5c): arm-done join point + pre-tail pure segments execute once (first entry
    // arrives via arms; resume goes straight to tail R, past).
    if (is_5c) {
        try z_main.append(gpa, try lw.appendZLabel(z_join_id));
        try z_main.appendSlice(gpa, pre_post.items);
        // Pre-tail pure-segment spill stores (JOIN stores once, frame persistent).
        for (spill_vals.items, 0..) |sv, si| {
            var in_post = false;
            for (pre_post.items) |m| if (m == sv) {
                in_post = true;
                break;
            };
            if (!in_post) continue;
            const tmp_air_jn: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const sv_ty = tmp_air_jn.typeOf(sv.toRef(), ip);
            const sfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(sv_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(si)) }),
            } } });
            const sst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = sfp.toRef(), .rhs = sv.toRef(),
            } } });
            try z_main.appendSlice(gpa, &.{ sfp, sst });
        }
    }
    // SINK (5b): arm-done join point + post code executes once (arrives via arms; resume
    // goes straight to arm R, past) + res_store (non-void R; operands guaranteed constant
    // / defined inside post by the gate, dominance holds).
    if (is_5b) {
        try z_main.append(gpa, try lw.appendZLabel(z_sink_id));
        try z_main.appendSlice(gpa, pre_post.items);
        if (r_ty.toIntern() != .void_type) {
            const zop = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
            const rpr = result_ptr_ref orelse unreachable; // The gate guarantees sites
            // non-empty, already synthesized
            const zrst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = rpr, .rhs = zop,
            } } });
            try z_main.append(gpa, zrst);
        }
        // Static direct jump to DONE.
        const zdone_j = try lw.appendZBr(z_done_id);
        try z_main.appendSlice(gpa, &.{zdone_j});
    }
    // flat straight (arms==0 and not 5b; 5b/5c sites take the main trunk, untouched):
    // outer right-nesting reordered flat. Small in-station conds kept (then divergent /
    // else continuing symmetric shapes, verified); S_k = first-entry setup sections (first
    // station falls in from the prologue, later stations jumped in from else tails;
    // dispatch excludes S, first-entry-once guaranteed by invariant structure); R_k =
    // re-entry sections (label + re-derive + call + in-station cond; done jumps via else
    // tails to S_{k+1} / DONE).
    const is_flat_line: bool = arm_sites.items.len == 0 and !is_5b and sites.items.len > 0;
    // early-exit taken only by flat straight lines (5a/5b/5c + early -> false explicitly
    // rejected, old machine gone, zero mutation). Loop branches and the old road are
    // mutually exclusive (loop_site hit means the old road fully rejects, see the gate
    // section).
    if (early_exit != null and !is_flat_line) return false;
    // Loop assembly (loop skeleton kept in place + suspend-arm splice; old road untouched,
    // parallel branch). Body-shape (body_line) leading materialization: only var
    // frame-slot stores (alloc sourced, once on first entry, frame persistent).
    // dbg_var_ptr rewrite-zone walker already swapped slots (old operands always fresh, no
    // resurrection); fast-path passthrough bans all old references (zassert emission
    // order: old insts not landed in z_main mean dangling, see passthrough above).
    // Non-alloc / non-var-ptr all banned. If dbg attachments must be kept, other shapes
    // stand separately (always dropped now). Switch container assembly (skeleton in place
    // + arm-body station-section splice; mutually exclusive with loop/old road, parallel
    // branch).
    if (switch_site) |*swsp| {
        return try lowerCompSwitch(pt, sema, &lw, func_index, r_ty, swsp, &z_main, zret, casted_idx, base_idx, u32_ptr_ref, u32_ref, usize_ref, zero_u32, yielded_ref, done_ref, null_opt, result_ptr_ref, t_arg, child_slot, max_child_ty, frame_ty);
    }
    if (loop_site) |*ls| {
        if (ls.body_line) {
            for (pre_code.items) |pi| {
                const ptg = sema.air_instructions.items(.tag)[@intFromEnum(pi)];
                if (ptg == .alloc) {
                    try z_main.append(gpa, pi);
                    continue;
                }
                // dbg attachments always skipped (old operand references must not enter the
                // reachable body; rewriting already swapped fresh, no replay needed).
                if (ptg == .dbg_var_ptr or ptg == .dbg_var_val or ptg == .dbg_arg_inline) continue;
                if (ptg == .dbg_stmt or ptg == .dbg_empty_stmt) continue;
                return false; // Front-segment other shapes -> explicitly rejected (no silent
                // resurrection)
            }
        }
        return try lowerCompLoop(pt, sema, &lw, func_index, r_ty, task_ty, n_users, ls, &z_main, oc_body.items, pre_code.items, t_arg, result_arg, frame_arg, zret, casted_idx, pc_ptr_idx, base_idx, frame_ptr_ref, u32_ptr_ref, u32_ref, usize_ref, zero_u32, yielded_ref, done_ref, anyopaque_ptr_ref, opt_anyopaque_ref, null_opt, result_ptr_ref, child_slot, max_child_ty, spill_base, &ids, frame_ty);
    }
    if (is_flat_line) {
        const z_sbase: u32 = z_ns + 3;
        // early-exit (R0 evaluates on first entry: select(cond,DONE,S_1)+jump; on trigger
        // result-store then jump straight to DONE (cond-replay ban redline); re-entry never
        // reaches R0 (dispatch pc>=1), first-entry-once natural. Stores unconditional
        // (untriggered roads covered by tail segments, accepted as-is).
        if (early_exit) |ee| {
            log.debug("comp {} early-exit emit", .{func_index});
            const ef = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = frame_ptr_ref, .operand = frame_aref,
            } } });
            const epp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(ee.arg_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = ef.toRef(), .field_index = ee.arg_pi }),
            } } });
            const eld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(ee.arg_ty.toIntern()), .operand = epp.toRef(),
            } } });
            const econd = if (ee.is_not) blk: {
                const ebool_ty = Type.fromInterned(.bool_type);
                break :blk try lw.appendInstIndex(.{ .tag = .not, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(ebool_ty.toIntern()), .operand = eld.toRef(),
                } } });
            } else eld;
            try z_main.appendSlice(gpa, &.{ ef, epp, eld });
            if (ee.is_not) try z_main.append(gpa, econd);
            if (result_ptr_ref) |erp| {
                if (ee.ret_payload != .void_value) {
                    const ers = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                        .lhs = erp, .rhs = ee.ret_payload,
                    } } });
                    try z_main.append(gpa, ers);
                }
            }
            // Station-tail staticized (econd -> DONE / S_base).
            const ert_jump = try lw.appendZCondBr(econd.toRef(), z_done_id, z_sbase);
            try z_main.appendSlice(gpa, &.{ert_jump});
        }
        for (sites.items, 0..) |fst, fk| {
            const frid: u32 = @intCast(fk + 1);
            const fsk: u32 = z_sbase + @as(u32, @intCast(fk));
            // S segment: labeled + setup (child pc=0 + args stored; first entry executes in
            // order, re-entry never arrives). S-segment frame freshly derived (prologue
            // values killed by mirror across pre-station conds; in-segment def isolation).
            try z_main.append(gpa, try lw.appendZLabel(fsk));
            const fs12 = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = frame_ptr_ref, .operand = frame_aref,
            } } });
            try z_main.append(gpa, fs12);
            // F plan 4d moved forward: spill-registered values serving as this station's
            // args -> fetch from S-segment frame slots (fs12), rewriting args; setup stores
            // into the child frame + R calls use frame values throughout, zero R0 direct
            // links (LLVM true dominance; main-trunk 4d naturally dominates inside
            // else-arm chains; after flat S/R separation the fetch must move forward -
            // curing the argspill-across-suspend case).
            {
                const sargs = &sites.items[fk].args;
                for (sargs.items) |*far| {
                    const foi = far.*.toIndexAllowNone() orelse continue;
                    var fsi: usize = 0;
                    while (fsi < spill_vals.items.len) : (fsi += 1) if (spill_vals.items[fsi] == foi) break;
                    if (fsi >= spill_vals.items.len) continue;
                    const tmp_air_fsu: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                    const fv_ty = tmp_air_fsu.typeOf(far.*, ip);
                    const fsfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fv_ty)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = fs12.toRef(), .field_index = spill_base + @as(u32, @intCast(fsi)) }),
                    } } });
                    const fsld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                        .ty = Air.internedToRef(fv_ty.toIntern()), .operand = fsfp.toRef(),
                    } } });
                    try z_main.appendSlice(gpa, &.{ fsfp, fsld });
                    far.* = fsld.toRef();
                }
            }
            const fctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = fs12.toRef(), .field_index = child_slot }),
            } } });
            const fctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(fst.child_ty)).toIntern()),
                .operand = fctp.toRef(),
            } } });
            const fcpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = u32_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = fctp_k.toRef(), .field_index = 0 }),
            } } });
            const fcps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = fcpp.toRef(), .rhs = zero_u32,
            } } });
            try z_main.appendSlice(gpa, &.{ fctp, fctp_k, fcpp, fcps });
            for (fst.args.items, 0..) |faref, fj| {
                // Immediate-predecessor sources (def in segs[fk-1]) are not stored at setup
                // - their values compute after segs code inside the S segment; referencing
                // here means use-before-def; late stores come after segs code (same slot).
                if (fk > 0) {
                    if (faref.toIndexAllowNone()) |foi| {
                        var is_prev_seg = false;
                        for (segs.items[fk - 1].items) |m| if (m == foi) {
                            is_prev_seg = true;
                            break;
                        };
                        if (is_prev_seg) continue;
                    }
                }
                const fpj = Type.fromInterned(fst.ptypes.items[fj]);
                const fpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(fpj)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = fctp_k.toRef(), .field_index = @intCast(1 + fj) }),
                } } });
                const fpst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = fpp.toRef(), .rhs = faref,
                } } });
                try z_main.appendSlice(gpa, &.{ fpp, fpst });
            }
            // S segment head (F plan: segs[fk-1] moved exclusively into the done road; the
            // first station fk==0 has none. 4b fetch/store + 4c fetch subscripts sync to
            // fk-1; cancel checks stand independently per station after segs.)
            if (fk > 0) {
                const fpk: usize = fk - 1;
                for (spill_vals.items, 0..) |fsv, fsi| {
                    {
                        var fis_mark = false;
                        for (zspill_marks.items) |fz| if (fz.marker == fsv) {
                            fis_mark = true;
                            break;
                        };
                        if (fis_mark) continue;
                    }
                    var fulist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
                    defer fulist.deinit(gpa);
                    for (spill_uses.items) |fsu| {
                        if (fsu.val != fsv or fsu.user == zret) continue;
                        for (segs.items[fpk].items) |fm| if (fm == fsu.user) {
                            try fulist.append(gpa, fsu.user);
                            break;
                        };
                    }
                    if (fulist.items.len == 0) continue;
                    const tmp_air_fld: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                    const fv_ty = tmp_air_fld.typeOf(fsv.toRef(), ip);
                    const flfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fv_ty)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = fs12.toRef(), .field_index = spill_base + @as(u32, @intCast(fsi)) }),
                    } } });
                    const flld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                        .ty = Air.internedToRef(fv_ty.toIntern()), .operand = flfp.toRef(),
                    } } });
                    try z_main.appendSlice(gpa, &.{ flfp, flld });
                    var fwalker2 = RefWalker{ .sema = sema };
                    for (fulist.items) |fu| {
                        const frr2 = try fwalker2.visit(fu, .{ .replace = .{ .old = fsv, .new = flld.toRef() } });
                        if (!frr2.ok) unreachable;
                    }
                }
                for (zspill_marks.items) |fzmr| {
                    var fulist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
                    defer fulist.deinit(gpa);
                    for (spill_uses.items) |fsu| {
                        if (fsu.val != fzmr.marker) continue;
                        if (fsu.user == zret) continue;
                        for (segs.items[fpk].items) |fm| if (fm == fsu.user) {
                            try fulist.append(gpa, fsu.user);
                            break;
                        };
                    }
                    if (fulist.items.len == 0) continue;
                    const fmr_ty = sites.items[fzmr.si].child_r_ty;
                    var fmr_si: u32 = 0;
                    while (fmr_si < spill_vals.items.len) : (fmr_si += 1) if (spill_vals.items[fmr_si] == fzmr.marker) break;
                    if (fmr_si >= spill_vals.items.len) unreachable;
                    const fmlfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fmr_ty)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = fs12.toRef(), .field_index = spill_base + fmr_si }),
                    } } });
                    const fmlld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                        .ty = Air.internedToRef(fmr_ty.toIntern()), .operand = fmlfp.toRef(),
                    } } });
                    try z_main.appendSlice(gpa, &.{ fmlfp, fmlld });
                    var fwalker3 = RefWalker{ .sema = sema };
                    for (fulist.items) |fu| {
                        const frr3 = try fwalker3.visit(fu, .{ .replace = .{ .old = fzmr.marker, .new = fmlld.toRef() } });
                        if (!frr3.ok) unreachable;
                    }
                }
                // Expand segs segment flows per expansion point (emitSegFlow, CONT cursor
                // shared sequence).
                try emitSegFlow(pt, sema, &lw, &z_main, erets.items, r_ty, result_ptr_ref, z_done_id, t_arg.toRef(), segs.items[fpk].items, &z_cont_id);
                for (spill_vals.items, 0..) |fsv, fsi| {
                    var fdefined = false;
                    for (segs.items[fpk].items) |fm| if (fm == fsv) {
                        fdefined = true;
                        break;
                    };
                    if (!fdefined) continue;
                    const tmp_air_fst: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                    const fv_ty = tmp_air_fst.typeOf(fsv.toRef(), ip);
                    const fsfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fv_ty)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = fs12.toRef(), .field_index = spill_base + @as(u32, @intCast(fsi)) }),
                    } } });
                    const fsst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                        .lhs = fsfp.toRef(), .rhs = fsv.toRef(),
                    } } });
                    try z_main.appendSlice(gpa, &.{ fsfp, fsst });
                }
                // Late-store immediate-predecessor-source args (segs[fpk] code already
                // executed, values ready; referenced directly into child-frame param slots;
                // R-segment call args loaded from the child frame - the first drive stores
                // the value, resume jumps straight to R past this section yet still reads
                // the child-frame passed-back value).
                for (fst.args.items, 0..) |faref2, fj2| {
                    const foi2 = faref2.toIndexAllowNone() orelse continue;
                    var is_prev_seg = false;
                    for (segs.items[fpk].items) |m| if (m == foi2) {
                        is_prev_seg = true;
                        break;
                    };
                    if (!is_prev_seg) continue;
                    const fpj2 = Type.fromInterned(fst.ptypes.items[fj2]);
                    const fpp2 = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fpj2)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = fctp_k.toRef(), .field_index = @intCast(1 + fj2) }),
                    } } });
                    const fpst2 = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                        .lhs = fpp2.toRef(), .rhs = faref2,
                    } } });
                    try z_main.appendSlice(gpa, &.{ fpp2, fpst2 });
                }
            }
            // cancel checks (F-plan select version, zero cond, uniform per station including
            // the first: empty else arms kill all post-S live - pure-data select has no
            // mirror. select jumps DONE / R (the !cancel road jumps straight to the R head;
            // the R label sits before head derivations, complete for first entry and re-entry
            // alike); the first station's setup already executed at the segment head, so
            // cancel jumping DONE past R is harmless (cancel-on-first-entry ends the game
            // directly).
            {
                const fbool_ty = Type.fromInterned(.bool_type);
                const fbool_ref = Air.internedToRef(fbool_ty.toIntern());
                const ftc = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(task_ty)).toIntern()),
                    .operand = t_arg.toRef(),
                } } });
                const fcp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(fbool_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = ftc.toRef(), .field_index = z_task_field_canceling }),
                } } });
                const fcld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = fbool_ref, .operand = fcp.toRef(),
                } } });
                // cancel staticized (canceling -> DONE, else -> R).
                const fcjump = try lw.appendZCondBr(fcld.toRef(), z_done_id, frid);
                try z_main.appendSlice(gpa, &.{ ftc, fcp, fcld, fcjump });
            }
            // R segment buffer (4d fetch + R label + re-derive + 4a + site_res + call + cmp;
            // same logic as the old body).
            var fhead: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer fhead.deinit(gpa);
            // R-segment frame/base freshly derived (same S-segment mirror isolation;
            // in-segment defs, per-station self-closure; placed before 4d, fetched for
            // immediate 4d use).
            const ffcasted = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = frame_ptr_ref, .operand = frame_aref,
            } } });
            const ffbase = try lw.appendZLabelAddr(0, usize_ref);
            // R label heads the header (cancel select's !cancel road jumps straight to the R
            // head; header derivations complete for first entry and re-entry alike; the old
            // body's R label sat after 4d with S_setup taking space - deleted; placing the
            // head here terminates the S_k BB partition).
            try fhead.appendSlice(gpa, &.{ try lw.appendZLabel(frid), ffcasted, ffbase });
            {
                const sargs = &sites.items[fk].args;
                for (sargs.items) |*far| {
                    const foi = far.*.toIndexAllowNone() orelse continue;
                    var fsi: usize = 0;
                    while (fsi < spill_vals.items.len) : (fsi += 1) if (spill_vals.items[fsi] == foi) break;
                    if (fsi >= spill_vals.items.len) continue;
                    const tmp_air_fsu: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                    const fv_ty = tmp_air_fsu.typeOf(far.*, ip);
                    const fsfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fv_ty)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = ffcasted.toRef(), .field_index = spill_base + @as(u32, @intCast(fsi)) }),
                    } } });
                    const fsld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                        .ty = Air.internedToRef(fv_ty.toIntern()), .operand = fsfp.toRef(),
                    } } });
                    try fhead.appendSlice(gpa, &.{ fsfp, fsld });
                    far.* = fsld.toRef();
                }
            }
            const fctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = ffcasted.toRef(), .field_index = child_slot }),
            } } });
            const fctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(fst.child_ty)).toIntern()),
                .operand = fctp_r.toRef(),
            } } });
            try fhead.appendSlice(gpa, &.{ fctp_r, fctp_rk });
            const fcany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = anyopaque_ptr_ref, .operand = fctp_rk.toRef(),
            } } });
            try fhead.append(gpa, fcany);
            var fr_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
            defer fr_args.deinit(gpa);
            try fr_args.appendSlice(gpa, fst.args.items);
            for (fr_args.items, 0..) |*far2, fj2| {
                const foi2 = far2.*.toIndexAllowNone() orelse continue;
                if (sema.air_instructions.items(.tag)[@intFromEnum(foi2)] == .arg) continue;
                const fpj2 = Type.fromInterned(fst.ptypes.items[fj2]);
                const ffp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(fpj2)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = fctp_rk.toRef(), .field_index = @intCast(1 + fj2) }),
                } } });
                const fld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(fpj2.toIntern()), .operand = ffp.toRef(),
                } } });
                try fhead.appendSlice(gpa, &.{ ffp, fld });
                far2.* = fld.toRef();
            }
            const fsite_res: Air.Inst.Ref = blk: {
                if (fst.child_r_ty.toIntern() == .void_type) break :blk null_opt;
                const fap = fst.alloc orelse unreachable;
                const fzany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                    .ty = anyopaque_ptr_ref, .operand = fap.toRef(),
                } } });
                const fzwo = try lw.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
                    .ty = opt_anyopaque_ref, .operand = fzany.toRef(),
                } } });
                try fhead.appendSlice(gpa, &.{ fzany, fzwo });
                break :blk fzwo.toRef();
            };
            const fcall = try compChildCall(pt, sema, &lw, fst.callee_ref, fr_args.items, t_arg.toRef(), fcany.toRef(), fsite_res);
            try fhead.append(gpa, fcall);
            const fcmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
                .lhs = fcall.toRef(), .rhs = yielded_ref,
            } } });
            try fhead.append(gpa, fcmp);
            try z_main.appendSlice(gpa, fhead.items);
            // R segment tail (F-plan zero cond: zld first + unconditional pc store + select
            // routing + jump; NEXT = next station's S (last station S_END); done-road segs
            // live in S segments, yield never executes). R-segment zld (same-drive done
            // values fetched directly; always xseg stored to frame slots, fetched in S
            // segments; pure-read idempotent placed before jump - placing after jump leaves
            // LLVM with no BB (Invalid instruction with no BB), never post-place. No
            // registration means no use points (discard shapes): skip everything (no fetch,
            // no store; zero action is correct).
            const fz_raddr = try lw.appendZLabelAddr(frid, usize_ref);
            const fz_off = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
                .lhs = fz_raddr.toRef(), .rhs = ffbase.toRef(),
            } } });
            const fz_off32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
                .ty = u32_ref, .operand = fz_off.toRef(),
            } } });
            const fz_pcf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = u32_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = ffcasted.toRef(), .field_index = z_frame_field_pc }),
            } } });
            const fz_st = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = fz_pcf.toRef(), .rhs = fz_off32.toRef(),
            } } });
            // R staticized (fcmp -> EXIT / NEXT).
            const fnx_id: u32 = if (fk + 1 == sites.items.len) z_sbase + @as(u32, @intCast(sites.items.len)) else z_sbase + @as(u32, @intCast(fk)) + 1;
            const frt_jump = try lw.appendZCondBr(fcmp.toRef(), z_exit_id, fnx_id);
            if (fst.child_r_ty.toIntern() != .void_type) {
                var fmsi: u32 = 0;
                while (fmsi < spill_vals.items.len) : (fmsi += 1) if (spill_vals.items[fmsi] == fst.marker) break;
                if (fmsi < spill_vals.items.len) {
                    const fap2 = fst.alloc orelse unreachable;
                const fzld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(fst.child_r_ty.toIntern()), .operand = fap2.toRef(),
                } } });
                try z_main.append(gpa, fzld);
                {
                    // Reuse the outer fmsi subscript (this block is inside the gate, must hit;
                    // no second lookup).
                    const fmfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                        .ty = Air.internedToRef((try pt.singleMutPtrType(fst.child_r_ty)).toIntern()),
                        .payload = try sema.addExtra(Air.StructField{ .struct_operand = ffcasted.toRef(), .field_index = spill_base + fmsi }),
                    } } });
                    const fmst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                        .lhs = fmfp.toRef(), .rhs = fzld.toRef(),
                    } } });
                    try z_main.appendSlice(gpa, &.{ fmfp, fmst });
                    }
                }
            }
            try z_main.appendSlice(gpa, &.{ fz_raddr, fz_off, fz_off32, fz_pcf, fz_st, frt_jump });
            // S segments already emitted (with segs / cancel / tail logic; R segments route
            // only).
        }
        // S_END segment (F plan: last-station segs + res_store + jump DONE; cancel rollback
        // never passes here, straight ret.done).
        {
            const fsend_id: u32 = z_sbase + @as(u32, @intCast(sites.items.len));
            const fsegs_last: usize = sites.items.len - 1;
            // S_END frame freshly derived (in-segment def isolation).
            const fse12 = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = frame_ptr_ref, .operand = frame_aref,
            } } });
            try z_main.appendSlice(gpa, &.{ try lw.appendZLabel(fsend_id), fse12 });
            for (spill_vals.items, 0..) |fsv, fsi| {
                {
                    var fis_mark = false;
                    for (zspill_marks.items) |fz| if (fz.marker == fsv) {
                        fis_mark = true;
                        break;
                    };
                    if (fis_mark) continue;
                }
                var fulist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
                defer fulist.deinit(gpa);
                for (spill_uses.items) |fsu| {
                    if (fsu.val != fsv) continue;
                    if (fsu.user == zret) {
                        try fulist.append(gpa, fsu.user);
                        continue;
                    }
                    for (segs.items[fsegs_last].items) |fm| if (fm == fsu.user) {
                        try fulist.append(gpa, fsu.user);
                        break;
                    };
                }
                if (fulist.items.len == 0) continue;
                const tmp_air_fld: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                const fv_ty = tmp_air_fld.typeOf(fsv.toRef(), ip);
                const flfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(fv_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = fse12.toRef(), .field_index = spill_base + @as(u32, @intCast(fsi)) }),
                } } });
                const flld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(fv_ty.toIntern()), .operand = flfp.toRef(),
                } } });
                try z_main.appendSlice(gpa, &.{ flfp, flld });
                var fwalker2 = RefWalker{ .sema = sema };
                for (fulist.items) |fu| {
                    const frr2 = try fwalker2.visit(fu, .{ .replace = .{ .old = fsv, .new = flld.toRef() } });
                    if (!frr2.ok) unreachable;
                }
            }
            for (zspill_marks.items) |fzmr| {
                var fulist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
                defer fulist.deinit(gpa);
                for (spill_uses.items) |fsu| {
                    if (fsu.val != fzmr.marker) continue;
                    if (fsu.user == zret) {
                        try fulist.append(gpa, fsu.user);
                        continue;
                    }
                    for (segs.items[fsegs_last].items) |fm| if (fm == fsu.user) {
                        try fulist.append(gpa, fsu.user);
                        break;
                    };
                }
                if (fulist.items.len == 0) continue;
                const fmr_ty = sites.items[fzmr.si].child_r_ty;
                var fmr_si: u32 = 0;
                while (fmr_si < spill_vals.items.len) : (fmr_si += 1) if (spill_vals.items[fmr_si] == fzmr.marker) break;
                if (fmr_si >= spill_vals.items.len) unreachable;
                const fmlfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(fmr_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = fse12.toRef(), .field_index = spill_base + fmr_si }),
                } } });
                const fmlld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(fmr_ty.toIntern()), .operand = fmlfp.toRef(),
                } } });
                try z_main.appendSlice(gpa, &.{ fmlfp, fmlld });
                var fwalker3 = RefWalker{ .sema = sema };
                for (fulist.items) |fu| {
                    const frr3 = try fwalker3.visit(fu, .{ .replace = .{ .old = fzmr.marker, .new = fmlld.toRef() } });
                    if (!frr3.ok) unreachable;
                }
            }
            // Expand the last segment flow per expansion point (emitSegFlow).
            try emitSegFlow(pt, sema, &lw, &z_main, erets.items, r_ty, result_ptr_ref, z_done_id, t_arg.toRef(), segs.items[fsegs_last].items, &z_cont_id);
            for (spill_vals.items, 0..) |fsv, fsi| {
                var fdefined = false;
                for (segs.items[fsegs_last].items) |fm| if (fm == fsv) {
                    fdefined = true;
                    break;
                };
                if (!fdefined) continue;
                const tmp_air_fst: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                const fv_ty = tmp_air_fst.typeOf(fsv.toRef(), ip);
                const fsfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(fv_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = fse12.toRef(), .field_index = spill_base + @as(u32, @intCast(fsi)) }),
                } } });
                const fsst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = fsfp.toRef(), .rhs = fsv.toRef(),
                } } });
                try z_main.appendSlice(gpa, &.{ fsfp, fsst });
            }
            const fzret_ref: Air.Inst.Ref = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
            if (result_ptr_ref) |frp| {
                const fres_store = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = frp, .rhs = fzret_ref,
                } } });
                try z_main.append(gpa, fres_store);
            }
            // Static direct jump to DONE.
            const fz_done_jump = try lw.appendZBr(z_done_id);
            try z_main.appendSlice(gpa, &.{fz_done_jump});
        }
        // Unified twin tails (isomorphic with leaf; the old road replicates the same shape).
        const fz_done_lbl = try lw.appendZLabel(z_done_id);
        const fz_dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
        const fz_exit_lbl = try lw.appendZLabel(z_exit_id);
        try z_main.appendSlice(gpa, &.{ fz_done_lbl, fz_dret, fz_exit_lbl, z_yret });
        try lw.setMainBody(z_main.items);
        {
            zcu.comp.mutex.lock();
            defer zcu.comp.mutex.unlock();
            zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
            const fon = ip.indexToKey(func_index).func.owner_nav;
            zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(fon)), frame_ty.toIntern()) catch {};
        }
        log.debug("comp {} lowered: plant-1b-flat", .{func_index});
        return true;
    }
    for (sites.items) |_| try prefix.append(gpa, .empty);
    var inner: ?Air.Inst.Index = null; // cond[k+1] (nested at else_k tails)
    var k: usize = sites.items.len;
    while (k > npre) {
        k -= 1;
        const st = sites.items[k];
        const rid: u32 = @as(u32, @intCast(k - npre + 1)) + @as(u32, @intCast(arm_sites.items.len)); // J1: arm R first, tail-station R continuing in order (pre-prefix deducted;
        // straight degeneration unchanged)
        var head: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer head.deinit(gpa);
        // 4d: setup use-point spill fetch (spill-registered values serving as this
        // station's args: frame-slot fetch -> stored into child-frame params + call params;
        // later R links back via 4a reads, closing the chain loop. Constants/.arg
        // naturally skipped, absent from registration.)
        {
            const sargs = &sites.items[k].args;
            for (sargs.items) |*ar| {
                const oi = ar.*.toIndexAllowNone() orelse continue;
                var si: usize = 0;
                while (si < spill_vals.items.len) : (si += 1) if (spill_vals.items[si] == oi) break;
                if (si >= spill_vals.items.len) continue;
                const tmp_air_su: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                const sv_ty = tmp_air_su.typeOf(ar.*, ip);
                const sfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(sv_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(si)) }),
                } } });
                const sld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(sv_ty.toIntern()), .operand = sfp.toRef(),
                } } });
                try head.appendSlice(gpa, &.{ sfp, sld });
                ar.* = sld.toRef();
            }
        }
        // setup_k (once on first entry: child pc=0 + arg stores; single slot bitcast per
        // child frame type, zero LLVM instructions).
        const ctp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
        } } });
        const ctp_k = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(st.child_ty)).toIntern()),
            .operand = ctp.toRef(),
        } } });
        const cpp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = u32_ptr_ref,
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = ctp_k.toRef(), .field_index = 0 }),
        } } });
        const cps = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = cpp.toRef(), .rhs = zero_u32,
        } } });
        try head.appendSlice(gpa, &.{ ctp, ctp_k, cpp, cps });
        for (st.args.items, 0..) |aref, j| {
            const pj = Type.fromInterned(st.ptypes.items[j]);
            const pp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(pj)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = ctp_k.toRef(), .field_index = @intCast(1 + j) }),
            } } });
            const pst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = pp.toRef(), .rhs = aref,
            } } });
            try head.appendSlice(gpa, &.{ pp, pst });
        }
        // R_k head (label + child pointer re-derived: setup values don't dominate R,
        // isomorphic with leaf R-head).
        try head.append(gpa, try lw.appendZLabel(rid));
        const ctp_r = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(max_child_ty)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = child_slot }),
        } } });
        const ctp_rk = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(st.child_ty)).toIntern()),
            .operand = ctp_r.toRef(),
        } } });
        try head.appendSlice(gpa, &.{ ctp_r, ctp_rk });
        const cany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = anyopaque_ptr_ref, .operand = ctp_rk.toRef(),
        } } });
        try head.append(gpa, cany);
        // 4a: segment-source arg load-back (R entering directly skips definition segments;
        // values = what setup stored into child-frame params, frame persistent;
        // prologue/constants used directly, dominating the whole function. The gate section
        // already guarantees early segment sources.)
        var r_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
        defer r_args.deinit(gpa);
        try r_args.appendSlice(gpa, st.args.items);
        for (r_args.items, 0..) |*ar, j| {
            const oi = ar.*.toIndexAllowNone() orelse continue;
            // Slice hygiene: rewrite-time tags borrows already dangle (append reallocation);
            // fetch live per item (file discipline).
            if (sema.air_instructions.items(.tag)[@intFromEnum(oi)] == .arg) continue;
            const pj = Type.fromInterned(st.ptypes.items[j]);
            const fp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(pj)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = ctp_rk.toRef(), .field_index = @intCast(1 + j) }),
            } } });
            const ld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(pj.toIntern()), .operand = fp.toRef(),
            } } });
            try head.appendSlice(gpa, &.{ fp, ld });
            ar.* = ld.toRef();
        }
        // P1: non-void child result pointer = this station's stack alloc (prologue exact R;
        // *R -> *anyopaque -> wrap).
        const site_res: Air.Inst.Ref = blk: {
            if (st.child_r_ty.toIntern() == .void_type) break :blk null_opt;
            const ap = st.alloc orelse unreachable; // Required by the prologue (non-void
            // stations)
            const zany = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = anyopaque_ptr_ref, .operand = ap.toRef(),
            } } });
            const zwo = try lw.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
                .ty = opt_anyopaque_ref, .operand = zany.toRef(),
            } } });
            try head.appendSlice(gpa, &.{ zany, zwo });
            break :blk zwo.toRef();
        };
        const call = try compChildCall(pt, sema, &lw, st.callee_ref, r_args.items, t_arg.toRef(), cany.toRef(), site_res);
        try head.append(gpa, call);
        const cmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
            .lhs = call.toRef(), .rhs = yielded_ref,
        } } });
        try head.append(gpa, cmp);
        // then_k (suspend arm; each arm takes addresses on its own, def closure).
        const z_raddr = try lw.appendZLabelAddr(rid, usize_ref);
        // J1: for arm shapes the pc field freshly derives inside the arm (under 5c the
        // prologue pc_ptr orphaned, invisible; in-arm self-closure, zero sharing).
        // Straight shapes keep the prologue sharing (nested-arm reconcile already exists,
        // untouched).
        const z_pc_ptr: Air.Inst.Ref = if (arm_sites.items.len > 0) blk: {
            const zpf = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = u32_ptr_ref,
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = z_frame_field_pc }),
            } } });
            break :blk zpf.toRef();
        } else pc_ptr_idx.toRef();
        const z_off = try lw.appendInstIndex(.{ .tag = .sub, .data = .{ .bin_op = .{
            .lhs = z_raddr.toRef(), .rhs = base_idx.toRef(),
        } } });
        const z_off32 = try lw.appendInstIndex(.{ .tag = .trunc, .data = .{ .ty_op = .{
            .ty = u32_ref, .operand = z_off.toRef(),
        } } });
        const z_st = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = z_pc_ptr, .rhs = z_off32.toRef(),
        } } });
        // Static direct jump to EXIT.
        const z_exit = try lw.appendZBr(z_exit_id);
        const z_then_pre: ?Air.Inst.Index = if (arm_sites.items.len > 0) z_pc_ptr.toIndexAllowNone() else null;
        const then_base = [_]Air.Inst.Index{ z_raddr, z_off, z_off32, z_st, z_exit };
        const then_arm: []const Air.Inst.Index = if (z_then_pre) |zp| &[_]Air.Inst.Index{ z_raddr, zp, z_off, z_off32, z_st, z_exit } else &then_base;
        // Assemble else_k.
        var else_arm_l: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer else_arm_l.deinit(gpa);
        // Assemble else_k (non-void children fetch the value first + marker remap: loads
        // sit at else heads dominating post-segments; the gate section already verified use
        // points stay inside post-segments + dbg/zret, rewrite-time deterministic re-runs
        // !ok -> unreachable). 4c: any cross-segment use point -> spill per-segment fetch
        // (below); no global remap here (resume skips else-head loads).
        var has_xseg = false;
        if (st.child_r_ty.toIntern() != .void_type) {
            for (spill_uses.items) |su| {
                if (su.val != st.marker) continue;
                if (su.user == zret and k + 1 == sites.items.len) continue; // Last-station
                // tail ret = in-segment
                var in_own = false;
                for (segs.items[k].items) |m| if (m == su.user) {
                    in_own = true;
                    break;
                };
                if (!in_own) {
                    has_xseg = true;
                    break;
                }
            }
        }
        // P1: else heads first load the stack alloc (same-drive done value; xseg -> stored
        // into frame slots, the rest -> global remap directly linked in-segment).
        if (st.child_r_ty.toIntern() != .void_type) {
            const ap2 = st.alloc orelse unreachable; // Required by the prologue (non-void
            // stations)
            const zld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(st.child_r_ty.toIntern()), .operand = ap2.toRef(),
            } } });
            try else_arm_l.append(gpa, zld);
            if (has_xseg) {
                // Cross-segment: done arms store into frame slots (the "zres no-store"
                // optimization gone; now multi-store; 4b/4c fetch per segment).
                var msi: u32 = 0;
                while (msi < spill_vals.items.len) : (msi += 1) if (spill_vals.items[msi] == st.marker) break;
                if (msi >= spill_vals.items.len) unreachable; // survey already registered
                const mfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(st.child_r_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + msi }),
                } } });
                const mst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = mfp.toRef(), .rhs = zld.toRef(),
                } } });
                try else_arm_l.appendSlice(gpa, &.{ mfp, mst });
            } else {
            var walker = RefWalker{ .sema = sema };
            const flat_len: u32 = @intCast(sema.air_instructions.len);
            var j: u32 = 0;
            while (j < flat_len) : (j += 1) {
                const user: Air.Inst.Index = @enumFromInt(j);
                if (user == st.marker) continue;
                const rr = try walker.visit(user, .{ .replace = .{ .old = st.marker, .new = zld.toRef() } });
                if (!rr.ok) unreachable; // Same input verified at the gate section;
                // deterministic re-runs must be ok
            }
            }
        }
        // 4b: in-segment use-point spill fetch (segment-head loads dominate segment
        // bodies; single users remapped per point, multiple segments fetch without
        // crosstalk).
        for (spill_vals.items, 0..) |sv, si| {
            // P1: marker frame slots take 4c (the 4b generic loop skips them, no double
            // fetch).
            {
                var is_mark = false;
                for (zspill_marks.items) |z| if (z.marker == sv) {
                    is_mark = true;
                    break;
                };
                if (is_mark) continue;
            }
            var ulist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer ulist.deinit(gpa);
            for (spill_uses.items) |su| {
                if (su.val != sv or su.user == zret) continue;
                for (segs.items[k].items) |m| if (m == su.user) {
                    try ulist.append(gpa, su.user);
                    break;
                };
            }
            if (ulist.items.len == 0) continue;
            const tmp_air_ld: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const sv_ty = tmp_air_ld.typeOf(sv.toRef(), ip);
            const lfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(sv_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(si)) }),
            } } });
            const lld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(sv_ty.toIntern()), .operand = lfp.toRef(),
            } } });
            try else_arm_l.appendSlice(gpa, &.{ lfp, lld });
            var walker = RefWalker{ .sema = sema };
            for (ulist.items) |u| {
                const rr = try walker.visit(u, .{ .replace = .{ .old = sv, .new = lld.toRef() } });
                if (!rr.ok) unreachable; // Registered at the gate section; deterministic
                // re-runs must be ok
            }
        }
        // 4c: marker cross-segment use-point fetch (zres slots need no store; child R
        // types; this-station segments + last-station tail ret use points each fetch).
        for (zspill_marks.items) |zmr| {
            var ulist: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer ulist.deinit(gpa);
            for (spill_uses.items) |su| {
                if (su.val != zmr.marker) continue;
                if (su.user == zret) {
                    if (k + 1 == sites.items.len) try ulist.append(gpa, su.user);
                    continue;
                }
                for (segs.items[k].items) |m| if (m == su.user) {
                    try ulist.append(gpa, su.user);
                    break;
                };
            }
            if (ulist.items.len == 0) continue;
            const mr_ty = sites.items[zmr.si].child_r_ty;
            // P1: source = marker spill frame slots (done arms already stored; "zres
            // no-store" gone, the 4c shape kept with only the source swapped).
            var mr_si: u32 = 0;
            while (mr_si < spill_vals.items.len) : (mr_si += 1) if (spill_vals.items[mr_si] == zmr.marker) break;
            if (mr_si >= spill_vals.items.len) unreachable; // survey already registered
            const mlfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(mr_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + mr_si }),
            } } });
            const mlld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = Air.internedToRef(mr_ty.toIntern()), .operand = mlfp.toRef(),
            } } });
            try else_arm_l.appendSlice(gpa, &.{ mlfp, mlld });
            var walker = RefWalker{ .sema = sema };
            for (ulist.items) |u| {
                const rr = try walker.visit(u, .{ .replace = .{ .old = zmr.marker, .new = mlld.toRef() } });
                if (!rr.ok) unreachable; // Registered at the gate section; deterministic
                // re-runs must be ok
            }
        }
        try else_arm_l.appendSlice(gpa, segs.items[k].items);
        // 4b: in-segment definitions spilled at stores (segment tails; post-segment/tail
        // use points live on through the frame, first entry ahead + main-trunk order
        // iron rule).
        for (spill_vals.items, 0..) |sv, si| {
            var defined = false;
            for (segs.items[k].items) |m| if (m == sv) {
                defined = true;
                break;
            };
            if (!defined) continue;
            const tmp_air_st: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const sv_ty = tmp_air_st.typeOf(sv.toRef(), ip);
            const sfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(sv_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(si)) }),
            } } });
            const sst = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                .lhs = sfp.toRef(), .rhs = sv.toRef(),
            } } });
            try else_arm_l.appendSlice(gpa, &.{ sfp, sst });
        }
        if (k + 1 == sites.items.len) {
            // 4b: tail ret cross-segment use-point spill fetch (last-station else head,
            // dominating res_store; single-point remap).
            // P1: marker tail rets take 4c (skipped here, no double fetch).
            for (spill_vals.items, 0..) |sv, si| {
                {
                    var is_mark = false;
                    for (zspill_marks.items) |z| if (z.marker == sv) {
                        is_mark = true;
                        break;
                    };
                    if (is_mark) continue;
                }
                var need = false;
                for (spill_uses.items) |su| if (su.val == sv and su.user == zret) {
                    need = true;
                    break;
                };
                if (!need) continue;
                const tmp_air_tl: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                const sv_ty = tmp_air_tl.typeOf(sv.toRef(), ip);
                const lfp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                    .ty = Air.internedToRef((try pt.singleMutPtrType(sv_ty)).toIntern()),
                    .payload = try sema.addExtra(Air.StructField{ .struct_operand = casted_idx.toRef(), .field_index = spill_base + @as(u32, @intCast(si)) }),
                } } });
                const lld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                    .ty = Air.internedToRef(sv_ty.toIntern()), .operand = lfp.toRef(),
                } } });
                try else_arm_l.appendSlice(gpa, &.{ lfp, lld });
                var walker = RefWalker{ .sema = sema };
                const rr = try walker.visit(zret, .{ .replace = .{ .old = sv, .new = lld.toRef() } });
                if (!rr.ok) unreachable; // Registered at the gate section; deterministic
                // re-runs must be ok
            }
            // Read tail ret operands live (fresh values after marker remap; spill sync
            // overwrites this key).
            const zret_ref: Air.Inst.Ref = sema.air_instructions.items(.data)[@intFromEnum(zret)].un_op;
            if (result_ptr_ref) |rp| {
                const res_store = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
                    .lhs = rp, .rhs = zret_ref,
                } } });
                try else_arm_l.append(gpa, res_store);
            }
            // else arm statically jumps straight to DONE.
            const z_done_jump = try lw.appendZBr(z_done_id);
            try else_arm_l.appendSlice(gpa, &.{z_done_jump});
        } else {
            // Force rollback (spec section 5.2/R2; the old cancelPtr native-if isomorphic
            // shape): after done check canceling -> then returns ret.done directly (cutting
            // later stations; defer triggers naturally, result unwritten matches
            // semantics), else continues the main trunk.
            const bool_ty = Type.fromInterned(.bool_type);
            const bool_ref = Air.internedToRef(bool_ty.toIntern());
            const tc = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(task_ty)).toIntern()),
                .operand = t_arg.toRef(),
            } } });
            const cp = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
                .ty = Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
                .payload = try sema.addExtra(Air.StructField{ .struct_operand = tc.toRef(), .field_index = z_task_field_canceling }),
            } } });
            const cld = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
                .ty = bool_ref, .operand = cp.toRef(),
            } } });
            const cret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
            // cret lives only in the then arm (linear flow bans ret, otherwise later code
            // cut off; def closure: then self-sufficient).
            try else_arm_l.appendSlice(gpa, &.{ tc, cp, cld });
            var ccont: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
            defer ccont.deinit(gpa);
            try ccont.appendSlice(gpa, prefix.items[k + 1].items);
            try ccont.append(gpa, inner.?);
            const cpay = try sema.addExtra(Air.CondBr{
                .then_body_len = 1,
                .else_body_len = @intCast(ccont.items.len),
                .branch_hints = .{},
            });
            try sema.air_extra.ensureUnusedCapacity(gpa, 1 + ccont.items.len);
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{cret}));
            sema.air_extra.appendSliceAssumeCapacity(@ptrCast(ccont.items));
            const ccond = try lw.appendInstIndex(.{ .tag = .cond_br, .data = .{ .pl_op = .{
                .operand = cld.toRef(), .payload = cpay,
            } } });
            try else_arm_l.append(gpa, ccond);
        }
        const cond_pay = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(then_arm.len),
            .else_body_len = @intCast(else_arm_l.items.len),
            .branch_hints = .{},
        });
        try sema.air_extra.ensureUnusedCapacity(gpa, then_arm.len + else_arm_l.items.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_arm));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_arm_l.items));
        const cond = try lw.appendInstIndex(.{ .tag = .cond_br, .data = .{ .pl_op = .{
            .operand = cmp.toRef(), .payload = cond_pay,
        } } });
        if (k == npre) try z_main.appendSlice(gpa, head.items);
        if (k > npre) try prefix.items[k].appendSlice(gpa, head.items);
        if (k == npre) try z_main.append(gpa, cond);
        inner = cond;
    }
    // Unified twin tails (isomorphic with leaf): DONE the sole completion return point,
    // EXIT the sole suspend return point.
    const z_done_lbl = try lw.appendZLabel(z_done_id);
    const z_dret = try lw.appendInstIndex(.{ .tag = .ret, .data = .{ .un_op = done_ref } });
    const z_exit_lbl = try lw.appendZLabel(z_exit_id);
    try z_main.appendSlice(gpa, &.{ z_done_lbl, z_dret, z_exit_lbl, z_yret });
    try lw.setMainBody(z_main.items);
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        zcu.frame_ty_of.put(gpa, func_index, frame_ty.toIntern()) catch {};
        const on = ip.indexToKey(func_index).func.owner_nav;
        zcu.frame_ty_of.put(gpa, @enumFromInt(@intFromEnum(on)), frame_ty.toIntern()) catch {};
    }
    log.debug("comp {} lowered: plant-1b{s}", .{ func_index, if (sites.items.len > 1) "3" else "1" });
    return true;
}

fn lowerCompositor(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!bool {
    // Delete the old machine: plant takes everything over (other shapes explicitly
    // rejected, leftover markers -> codegen TODO with old semantics). Old machine
    // (CompCtx/chain/seg/clone + isDataInline/isCallTag) deleted, see git history.
    return try lowerCompPlant1b1(pt, func_index, sema);
}

/// AIR omniscient Ref visitor (param uses rewriting + cross-block checks).
/// Design: layer-1 generically handles Data variants (all tags auto-covered); layer-2
/// handles per-tag extras containing Refs; anything unknown returns ok=false (callers skip
/// the function, preserving the baseline).
/// Constraints: no appends inside visit (slice-stability assumption); Ref comparison
/// always passes the toIndex guard (interned refs of types/consts auto-excluded,
/// preventing crosstalk).
const RefWalker = struct {
    sema: *Sema,

    const Ctx = union(enum) {
        find: Air.Inst.Index,
        replace: struct { old: Air.Inst.Index, new: Air.Inst.Ref },
        // P2 home-grown assertion: verify operand reference integrity (defined-set miss =
        // dangling -> ok=false; infallible: contains is read-only, diagnostics go to log).
        verify: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    };
    const Res = struct { ok: bool, found: bool };

    fn slot(_: *RefWalker, ref_ptr: *Air.Inst.Ref, ctx: Ctx) Res {
        const t = ref_ptr.*.toIndex() orelse return .{ .ok = true, .found = false };
        switch (ctx) {
            .find => |f| return .{ .ok = true, .found = t == f },
            .verify => |set| {
                if (set.contains(t)) return .{ .ok = true, .found = false };
                log.debug("zassert: dangling operand ref %{}", .{@intFromEnum(t)});
                return .{ .ok = false, .found = false };
            },
            .replace => |r| {
                if (t != r.old) return .{ .ok = true, .found = false };
                ref_ptr.* = r.new;
                return .{ .ok = true, .found = true };
            },
        }
    }

    fn extra(w: *RefWalker, tag: Air.Inst.Tag, payload: u32, ctx: Ctx) Res {
        const items = w.sema.air_extra.items;
        const bin2 = struct {
            fn f(w2: *RefWalker, p: u32, ctx2: Ctx) Res {
                const r1 = w2.slot(@ptrCast(&w2.sema.air_extra.items[p]), ctx2);
                const r2 = w2.slot(@ptrCast(&w2.sema.air_extra.items[p + 1]), ctx2);
                return .{ .ok = r1.ok and r2.ok, .found = r1.found or r2.found };
            }
        }.f;
        switch (tag) {
            // Bin shape {lhs, rhs} (ty_pl family is the TyPlBin group; pl_op family is
            // select/mul_add).
            .slice, .slice_elem_ptr, .ptr_elem_ptr, .ptr_add, .ptr_sub,
            .add_with_overflow, .sub_with_overflow, .mul_with_overflow, .shl_with_overflow,
            .select, .mul_add, .cmp_vector, .cmp_vector_optimized,
            .z_resume, .z_cancel,
            => return bin2(w, payload, ctx),
            // vector_store_elem payload same as Bin (vector_ptr handled at the variant
            // layer).
            .vector_store_elem => return bin2(w, payload, ctx),
            .struct_field_ptr, .struct_field_val => {
                return w.slot(@ptrCast(&items[payload]), ctx);
            },
            .union_init => return w.slot(@ptrCast(&items[payload + 1]), ctx),
            .field_parent_ptr => return w.slot(@ptrCast(&items[payload]), ctx),
            .cmpxchg_weak, .cmpxchg_strong => {
                const r1 = w.slot(@ptrCast(&items[payload]), ctx);
                const r2 = w.slot(@ptrCast(&items[payload + 1]), ctx);
                const r3 = w.slot(@ptrCast(&items[payload + 2]), ctx);
                return .{ .ok = r1.ok and r2.ok and r3.ok, .found = r1.found or r2.found or r3.found };
            },
            .atomic_rmw => return w.slot(@ptrCast(&items[payload]), ctx),
            .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                const n: usize = @intCast(items[payload]);
                var ok = true;
                var found = false;
                var k: usize = 0;
                while (k < n) : (k += 1) {
                    const r = w.slot(@ptrCast(&items[payload + 1 + k]), ctx);
                    ok = ok and r.ok;
                    found = found or r.found;
                }
                return .{ .ok = ok, .found = found };
            },
            // No Ref extra (bodies are index lists/u32/strings/types, safely ignored).
            .block, .dbg_inline_block, .loop, .cond_br,
            .@"try", .try_cold, .try_ptr, .try_ptr_cold,
            .z_labeladdr, .z_indirectbr,
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline,
            => return .{ .ok = true, .found = false },
            // Uncovered (with Ref extra or unknown): conservatively skip the function.
            else => return .{ .ok = false, .found = false },
        }
    }

    fn visit(w: *RefWalker, idx: Air.Inst.Index, ctx: Ctx) Zcu.SemaError!Res {
        const sema = w.sema;
        const tags = sema.air_instructions.items(.tag);
        const datas = sema.air_instructions.items(.data);
        const tag = tags[@intFromEnum(idx)];
        // tag switch: variant membership follows print.zig grouping (miscategorization =
        // bad decoding; better to leak into else and skip).
        switch (tag) {
            // un_op (print writeUnOp group): single value operand.
            .is_null, .is_non_null, .is_null_ptr, .is_non_null_ptr, .is_err, .is_non_err,
            .is_err_ptr, .is_non_err_ptr, .ret, .ret_safe, .ret_load, .is_named_enum_value,
            .tag_name, .error_name, .sqrt, .sin, .cos, .tan, .exp, .exp2, .log, .log2,
            .log10, .floor, .ceil, .round, .trunc_float, .neg, .neg_optimized,
            .cmp_lt_errors_len, .set_err_return_trace, .c_va_end,
            => return w.slot(&datas[@intFromEnum(idx)].un_op, ctx),
            // bin_op (print writeBinOp group): dual value operands.
            .add, .add_optimized, .add_safe, .add_wrap, .add_sat, .sub, .sub_optimized,
            .sub_safe, .sub_wrap, .sub_sat, .mul, .mul_optimized, .mul_safe, .mul_wrap,
            .mul_sat, .div_float, .div_trunc, .div_floor, .div_exact, .rem, .mod,
            .bit_and, .bit_or, .xor, .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt,
            .cmp_neq, .bool_and, .bool_or, .store, .store_safe, .array_elem_val,
            .slice_elem_val, .ptr_elem_val, .shl, .shl_exact, .shl_sat, .shr, .shr_exact,
            .set_union_tag, .min, .max, .div_float_optimized, .div_trunc_optimized,
            .div_floor_optimized, .div_exact_optimized, .rem_optimized, .mod_optimized,
            .cmp_lt_optimized, .cmp_lte_optimized, .cmp_eq_optimized, .cmp_gte_optimized,
            .cmp_gt_optimized, .cmp_neq_optimized, .memcpy, .memmove, .memset, .memset_safe,
            => {
                const r1 = w.slot(&datas[@intFromEnum(idx)].bin_op.lhs, ctx);
                const r2 = w.slot(&datas[@intFromEnum(idx)].bin_op.rhs, ctx);
                return .{ .ok = r1.ok and r2.ok, .found = r1.found or r2.found };
            },
            // ty_op (print writeTyOp group + z_yield family): swap only the operand (type
            // crosstalk on ty handled by the toIndex guard).
            .not, .bitcast, .load, .fptrunc, .fpext, .intcast, .intcast_safe, .trunc,
            .optional_payload, .optional_payload_ptr, .optional_payload_ptr_set,
            .errunion_payload_ptr_set, .wrap_optional, .unwrap_errunion_payload,
            .unwrap_errunion_err, .unwrap_errunion_payload_ptr, .unwrap_errunion_err_ptr,
            .wrap_errunion_payload, .wrap_errunion_err, .slice_ptr, .slice_len,
            .ptr_slice_len_ptr, .ptr_slice_ptr_ptr, .struct_field_ptr_index_0,
            .struct_field_ptr_index_1, .struct_field_ptr_index_2, .struct_field_ptr_index_3,
            .array_to_slice, .float_from_int, .splat, .int_from_float,
            .int_from_float_optimized, .int_from_float_safe, .int_from_float_optimized_safe,
            .get_union_tag, .clz, .ctz, .popcount, .byte_swap, .bit_reverse, .abs,
            .error_set_has_value, .addrspace_cast, .c_va_arg, .c_va_copy,
            .z_yield, .z_task, .z_task_ty,
            => return w.slot(&datas[@intFromEnum(idx)].ty_op.operand, ctx),
            // Value-less Refs (no_op/.ty/.arg/dbg/repeat/inferred/ty_nav family): safely
            // ignored.
            .trap, .breakpoint, .dbg_empty_stmt, .unreach, .ret_addr, .frame_addr,
            .save_err_return_trace_index, .alloc, .ret_ptr, .err_return_trace, .c_va_start,
            .arg, .dbg_stmt, .repeat, .inferred_alloc, .inferred_alloc_comptime,
            .runtime_nav_ptr,
            .z_label,
            // z-pass P3: z_br payload is a pure id (ZLabel alias), no value references.
            .z_br,
            => return .{ .ok = true, .found = false },
            // br: swap only the operand (block_inst is an index). switch_dispatch takes
            // the SKIP road.
            .br => return w.slot(&datas[@intFromEnum(idx)].br.operand, ctx),
            // pl_op + no Ref extra: swapping the operand suffices.
            .cond_br, .@"try", .try_cold, .try_ptr, .try_ptr_cold,
            .dbg_var_ptr, .dbg_var_val, .dbg_arg_inline, .wasm_memory_grow,
            .z_indirectbr,
            // z-pass P3: z_condbr payload is a pure id pair (ZCondBr); only the operand is
            // a true reference.
            .z_condbr,
            => return w.slot(&datas[@intFromEnum(idx)].pl_op.operand, ctx),
            // pl_op + switch extra: swap only the operand (the tested value is the true
            // reference); skip all of extra - hints are u32 bags, items/ranges are
            // comptime constants (toIndex always null, swapping harmless but pointless),
            // bodies are index tables (flat scan covers each). Swapping the match table by
            // mistake = silent miscompile, so explicitly skipped.
            .switch_br, .loop_switch_br => return w.slot(&datas[@intFromEnum(idx)].pl_op.operand, ctx),
            // pl_op+Bin extra:operand+lhs/rhs.
            .select, .mul_add => {
                const r1 = w.slot(&datas[@intFromEnum(idx)].pl_op.operand, ctx);
                const r2 = w.extra(tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                return .{ .ok = r1.ok and r2.ok, .found = r1.found or r2.found };
            },
            // pl_op+AtomicRmw extra:operand+extra.operand.
            .atomic_rmw => {
                const r1 = w.slot(&datas[@intFromEnum(idx)].pl_op.operand, ctx);
                const r2 = w.extra(tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                return .{ .ok = r1.ok and r2.ok, .found = r1.found or r2.found };
            },
            // pl_op + Call extra: func (operand) + args table.
            .call, .call_always_tail, .call_never_tail, .call_never_inline => {
                const r1 = w.slot(&datas[@intFromEnum(idx)].pl_op.operand, ctx);
                const r2 = w.extra(tag, datas[@intFromEnum(idx)].pl_op.payload, ctx);
                return .{ .ok = r1.ok and r2.ok, .found = r1.found or r2.found };
            },
            // ty_pl + no Ref extra (index bodies/u32): safely ignored.
            .block, .dbg_inline_block, .loop, .z_labeladdr,
            => return .{ .ok = true, .found = false },
            // ty_pl + z marker (with Ref extra): z_call trailing's unique inner `.call` ref
            // (args_len counts only; user args belong to inner, no double ownership);
            // z_spawn = ZSpawn{allocator, call, alloc}, visit all three slots.
            .@"z_call" => {
                const pay = datas[@intFromEnum(idx)].ty_pl.payload;
                return w.slot(@ptrCast(&w.sema.air_extra.items[pay + 1]), ctx);
            },
            .z_spawn => {
                const pay = datas[@intFromEnum(idx)].ty_pl.payload;
                const items = w.sema.air_extra.items;
                const r1 = w.slot(@ptrCast(&items[pay]), ctx);
                const r2 = w.slot(@ptrCast(&items[pay + 1]), ctx);
                const r3 = w.slot(@ptrCast(&items[pay + 2]), ctx);
                return .{ .ok = r1.ok and r2.ok and r3.ok, .found = r1.found or r2.found or r3.found };
            },
            // ty_pl + Bin extra (TyPlBin group + z dual channel): lhs/rhs.
            .slice, .slice_elem_ptr, .ptr_elem_ptr, .ptr_add, .ptr_sub,
            .add_with_overflow, .sub_with_overflow, .mul_with_overflow, .shl_with_overflow,
            .z_resume, .z_cancel,
            => return w.extra(tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
            // ty_pl + misc Ref extra (1-3 slots each, see extra()): handle per tag.
            .struct_field_ptr, .struct_field_val, .union_init, .field_parent_ptr,
            .cmpxchg_weak, .cmpxchg_strong, .cmp_vector, .cmp_vector_optimized,
            => return w.extra(tag, datas[@intFromEnum(idx)].ty_pl.payload, ctx),
            // Independent variants: atomic_load/prefetch/reduce/vector_store_elem.
            .atomic_load => return w.slot(&datas[@intFromEnum(idx)].atomic_load.ptr, ctx),
            .prefetch => return w.slot(&datas[@intFromEnum(idx)].prefetch.ptr, ctx),
            .reduce, .reduce_optimized => return w.slot(&datas[@intFromEnum(idx)].reduce.operand, ctx),
            .vector_store_elem => {
                const r1 = w.slot(&datas[@intFromEnum(idx)].vector_store_elem.vector_ptr, ctx);
                const r2 = w.extra(tag, datas[@intFromEnum(idx)].vector_store_elem.payload, ctx);
                return .{ .ok = r1.ok and r2.ok, .found = r1.found or r2.found };
            },
            // Uncovered (with Ref extra or unknown: switch/asm/shuffle/aggregate/z_driver
            // etc.): conservatively skip the function (baseline-safe; coverage grows with
            // probes).
            else => return .{ .ok = false, .found = false },
        }
    }
};

/// P2 home-grown assertion kit: AIR snapshot + rollback (lowerLeaf/lowerCompositor
/// restore the pre-lowering state on anything but success, leftover markers -> codegen
/// TODO with old semantics; orphaned mutations never leak - the institutional backstop
/// of the mutate-then-read-only principle).
/// extra fully copied (including hidden-slot backfills and other in-place overwrite
/// slots; the main_block slot listed, restored together).
const ZSnap = struct {
    tags: []Air.Inst.Tag = &.{},
    datas: []Air.Inst.Data = &.{},
    extra: []u32 = &.{},

    fn capture(sema: *Sema) Zcu.SemaError!ZSnap {
        const gpa = sema.gpa;
        return .{
            .tags = try gpa.dupe(Air.Inst.Tag, sema.air_instructions.items(.tag)),
            .datas = try gpa.dupe(Air.Inst.Data, sema.air_instructions.items(.data)),
            .extra = try gpa.dupe(u32, sema.air_extra.items),
        };
    }
    fn restore(s: *const ZSnap, sema: *Sema) void {
        @memcpy(sema.air_instructions.items(.tag)[0..s.tags.len], s.tags);
        @memcpy(sema.air_instructions.items(.data)[0..s.datas.len], s.datas);
        sema.air_instructions.len = s.tags.len;
        @memcpy(sema.air_extra.items[0..s.extra.len], s.extra);
        sema.air_extra.shrinkRetainingCapacity(s.extra.len);
    }
    fn release(s: *ZSnap, sema: *Sema) void {
        const gpa = sema.gpa;
        gpa.free(s.tags);
        gpa.free(s.datas);
        gpa.free(s.extra);
        s.* = .{};
    }
};

/// P2 home-grown assertion (success-path-only check): (1) reference integrity (every
/// operand ref of reachable bodies lands on constants/args/body definitions - orphan
/// references caught on the spot); (2) zero marker residue in reachable bodies.
/// Dominance/SSA fine checks belong to the LLVM verifier. false = rollback + explicit
/// rejection (executed by the caller). switch arms v1 skipped (under-coverage
/// documented).
fn zAssertLowered(sema: *Sema) Zcu.SemaError!bool {
    const gpa = sema.gpa;
    const tags = sema.air_instructions.items(.tag);
    const xitems = sema.air_extra.items;
    const main_idx = xitems[@intFromEnum(Air.ExtraIndex.main_block)];
    if (main_idx + 1 >= xitems.len) return false;
    const main_len: u32 = xitems[main_idx];
    if (main_idx + 1 + main_len > xitems.len) return false;
    const main_body: []const Air.Inst.Index = @ptrCast(xitems[main_idx + 1 ..][0..main_len]);
    var bodies: std.ArrayListUnmanaged([]const Air.Inst.Index) = .empty;
    defer bodies.deinit(gpa);
    try bodies.append(gpa, main_body);
    var bi: usize = 0;
    while (bi < bodies.items.len) : (bi += 1) {
        if (bodies.items.len > 1024) {
            log.debug("zassert: body tree too big", .{});
            return false;
        }
        for (bodies.items[bi]) |inst| {
            if (@intFromEnum(inst) >= tags.len) {
                log.debug("zassert: body lists unknown inst %{}", .{@intFromEnum(inst)});
                return false;
            }
            // Expand switch arms (comp switch container; zAssertKids fixed slots cannot
            // hold multiple arms).
            const itag = tags[@intFromEnum(inst)];
            if (itag == .switch_br or itag == .loop_switch_br) {
                const tmp_s: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
                const usw = tmp_s.unwrapSwitch(inst);
                var it = usw.iterateCases();
                while (it.next()) |c| {
                    if (bodies.items.len > 1024) return false;
                    try bodies.append(gpa, c.body);
                }
                if (bodies.items.len > 1024) return false;
                try bodies.append(gpa, it.elseBody());
                continue;
            }
            const kids = zAssertKids(sema, inst) orelse return false;
            if (kids.n >= 1) try bodies.append(gpa, kids.b[0]);
            if (kids.n >= 2) try bodies.append(gpa, kids.b[1]);
        }
    }
    var defined: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer defined.deinit(gpa);
    for (bodies.items) |bd| { for (bd) |inst| try defined.put(gpa, inst, {}); }
    // Emission-order DFS (order check: use-before-def in flat zones never reaches the
    // verifier, dying straight in codegen; legal AIR always defines first, violations
    // mean orphan/misordered emission. Structural references (br/repeat) check membership
    // only.
    var seen: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer seen.deinit(gpa);
    var walker = RefWalker{ .sema = sema };
    if (!(try zAssertEmitOrder(sema, main_body, &defined, &seen, &walker, 0))) return false;
    return true;
}

/// P2: nested-body decoding (read-only, zero mutation; null = out-of-bounds / bad shape;
/// switch arms v1 skipped, under-coverage documented).
const ZKids = struct { n: usize, b: [2][]const Air.Inst.Index };
fn zAssertKids(sema: *Sema, inst: Air.Inst.Index) ?ZKids {
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const xitems = sema.air_extra.items;
    const xl = xitems.len;
    const ii = @intFromEnum(inst);
    var r: ZKids = .{ .n = 0, .b = undefined };
    switch (tags[ii]) {
        .block, .loop => {
            const pay = datas[ii].ty_pl.payload;
            if (pay >= xl) return null;
            const bl: u32 = xitems[pay];
            if (pay + 1 + bl > xl) return null;
            r.b[0] = @ptrCast(xitems[pay + 1 ..][0..bl]);
            r.n = 1;
        },
        .dbg_inline_block => {
            const pay = datas[ii].ty_pl.payload;
            if (pay + 1 >= xl) return null;
            const bl: u32 = xitems[pay + 1]; // {func, body_len}
            if (pay + 2 + bl > xl) return null;
            r.b[0] = @ptrCast(xitems[pay + 2 ..][0..bl]);
            r.n = 1;
        },
        .cond_br => {
            const pay = datas[ii].pl_op.payload;
            const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const cex = tmp.extraData(Air.CondBr, pay);
            if (cex.end + cex.data.then_body_len + cex.data.else_body_len > xl) return null;
            r.b[0] = @ptrCast(xitems[cex.end..][0..cex.data.then_body_len]);
            r.b[1] = @ptrCast(xitems[cex.end + cex.data.then_body_len ..][0..cex.data.else_body_len]);
            r.n = 2;
        },
        .@"try", .try_cold => {
            const pay = datas[ii].pl_op.payload;
            if (pay >= xl) return null;
            const bl: u32 = xitems[pay]; // Try{body_len}
            if (pay + 1 + bl > xl) return null;
            r.b[0] = @ptrCast(xitems[pay + 1 ..][0..bl]);
            r.n = 1;
        },
        .try_ptr, .try_ptr_cold => {
            const pay = datas[ii].pl_op.payload;
            if (pay + 1 >= xl) return null;
            const bl: u32 = xitems[pay + 1]; // TryPtr{ptr, body_len}
            if (pay + 2 + bl > xl) return null;
            r.b[0] = @ptrCast(xitems[pay + 2 ..][0..bl]);
            r.n = 1;
        },
        else => {},
    }
    return r;
}

/// P2: true emission-order DFS (codegen translates in order straight through, defs must
/// come first; always holds for legal AIR).
/// seen monotonically never cleared (terminators/labels don't clear: emitting needs only
/// computed values to not crash; true dominance violations go to the verifier).
/// Structural references (br/repeat) check only full-set members (non-values, no null
/// risk).
fn zAssertEmitOrder(
    sema: *Sema,
    body: []const Air.Inst.Index,
    full: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    seen: *std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    walker: *RefWalker,
    depth: u32,
) Zcu.SemaError!bool {
    if (depth > 32) return false;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    for (body) |inst| {
        const ii = @intFromEnum(inst);
        if (ii >= tags.len) return false;
        const t = tags[ii];
        switch (t) {
            .z_yield, .z_task, .z_task_ty, .z_spawn, .z_resume, .z_cancel, .@"z_call" => {
                log.debug("zassert: residual marker {s} %{}", .{ @tagName(t), ii });
                return false;
            },
            else => {},
        }
        if (t == .br) {
            const blk = datas[ii].br.block_inst;
            if (!full.contains(blk)) {
                log.debug("zassert: br to unknown block %{}", .{@intFromEnum(blk)});
                return false;
            }
        } else if (t == .repeat) {
            const lp = datas[ii].repeat.loop_inst;
            if (!full.contains(lp)) {
                log.debug("zassert: repeat of unknown loop %{}", .{@intFromEnum(lp)});
                return false;
            }
        }
        const rr = try walker.visit(inst, .{ .verify = seen });
        if (!rr.ok) {
            log.debug("zassert: dangling/out-of-order use at {s} %{}", .{ @tagName(t), ii });
            return false;
        }
        try seen.put(sema.gpa, inst, {});
        // Expand switch arms (comp switch container; zAssertKids fixed slots cannot hold
        // multiple arms).
        if (t == .switch_br or t == .loop_switch_br) {
            const tmp_s: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const usw = tmp_s.unwrapSwitch(inst);
            var it = usw.iterateCases();
            while (it.next()) |c| {
                if (!(try zAssertEmitOrder(sema, c.body, full, seen, walker, depth + 1))) return false;
            }
            if (!(try zAssertEmitOrder(sema, it.elseBody(), full, seen, walker, depth + 1))) return false;
            continue;
        }
        const kids = zAssertKids(sema, inst) orelse return false;
        var k: usize = 0;
        while (k < kids.n) : (k += 1) {
            if (!(try zAssertEmitOrder(sema, kids.b[k], full, seen, walker, depth + 1))) return false;
        }
    }
    return true;
}

/// P2 rollback hygiene: drop this function's frame registration (template keys go too;
/// layouts belong to rejected bodies, never reused downstream).
fn zDropFrameKeys(pt: Zcu.PerThread, func_index: InternPool.Index) void {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    _ = zcu.frame_ty_of.swapRemove(func_index);
    const on = ip.indexToKey(func_index).func.owner_nav;
    _ = zcu.frame_ty_of.swapRemove(@enumFromInt(@intFromEnum(on)));
}

/// z-pass 2b-1: CFG survey - recursive body-tree walk (observes only, never decides;
/// emission changes zero behavior). Runs before all gates and synthesis (REJECT bodies
/// covered too), taking Sema's original bodies as input (zero appends at survey time,
/// extra slice borrows stable; every record is an index, naturally immune to
/// reallocation). Outputs body membership + suspend point table (inputs to the 2b-2
/// split / 2c structure gate; `suspendInLoop` = the 2c criterion). Unknown shapes always
/// yield complete=false (loud, never skipping functions); OOM propagates upward. Trust
/// layering: body-level slices hand-guarded (fits); switch internals reuse upstream
/// battle-tested iterators (unwrapSwitch/CaseIterator, isomorphic with print+Liveness);
/// cond trailing confirmed via Sema emission as an Index table (zirCondBr appends
/// instructions.items []Index; Air.zig's Ref note is loose wording), read directly as
/// Index; flat self-audit at the end (any z_yield slipping the net means incomplete,
/// guarding against walker blind spots).
///
/// z-pass 2b-2: nested split emission (split-in-place; spec sections 2 and 3, emission
/// shapes in the step1 file). Input = the survey tree (body membership + suspend points,
/// position-immune); never re-scans AIR. Splits only directly-containing bodies: head
/// ends in place with `store pc=R + ret.yielded`, tail (with the original arm-tail ret)
/// moves to a top-level R; a kept original ret at the R tail is a merge (self-terminating
/// inside the arm - forced by the cond-noreturn dual-arm inline shape, no M, no
/// redistribution, no merge blocks). Multiple suspends split iteratively (an R containing
/// later points still ends store+ret). Invariant: splitting only adds dispatch-table
/// rows + reorders body indices, never changing any value's def/use membership
/// semantics - whatever spills still spills (only the segment numbers become suspend
/// ordinals, see segOf); so 2b-2 decouples from spill: spill logic untouched line by
/// line, only the segment-number source changes (pos/yields -> survey suspend
/// ordinals).
const CfgSurvey = struct {
    const Slot = enum { main, block_body, loop_body, then_body, else_body, try_body, case_body, switch_else, inline_body };
    const BodyInfo = struct { owner: ?Air.Inst.Index, slot: Slot, aux: u32, loop_depth: u32, len: u32 };
    const YieldSite = struct { inst: Air.Inst.Index, body: u32, pos: u32 };

    bodies: std.ArrayListUnmanaged(BodyInfo) = .empty,
    body_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
    yields: std.ArrayListUnmanaged(YieldSite) = .empty,
    complete: bool = true,
    /// First downgrade reason (sticky; resident for forensics).
    why: Why = .none,
    const Why = enum { none, nest, fits_block, fits_cond, fits_try, fits_tryptr, fits_inline, audit };

    fn deinit(s: *CfgSurvey, gpa: std.mem.Allocator) void {
        s.bodies.deinit(gpa);
        s.body_of.deinit(gpa);
        s.yields.deinit(gpa);
    }

    /// Downgrade (first-cause sticky + loud).
    fn mark(s: *CfgSurvey, w: Why) void {
        if (s.why == .none) s.why = w;
        s.complete = false;
    }

    /// Body-level bounds guard (start+len stays inside total).
    fn fits(total: usize, start: usize, len: u32) bool {
        const l: usize = len;
        return start <= total and l <= total - start;
    }

    /// Any suspend landing directly inside a loop body (2c structure-gate input; in-arm
    // suspends - then/else/block - taken over by the existing splice, loops merely
    /// their ancestors, never constituting direct-hang rejection; 2b only records, never
    /// decides).
    fn suspendInLoopBody(s: *const CfgSurvey) bool {
        for (s.yields.items) |y| {
            if (s.bodies.items[y.body].slot == .loop_body) return true;
        }
        return false;
    }

    fn run(s: *CfgSurvey, sema: *Sema, func_index: InternPool.Index, main_body: []const Air.Inst.Index) Zcu.SemaError!void {
        const gpa = sema.gpa;
        try s.bodies.append(gpa, .{ .owner = null, .slot = .main, .aux = 0, .loop_depth = 0, .len = @intCast(main_body.len) });
        try s.walkBody(sema, 0, main_body, 0, 0);
        // Self-audit: every flat z_yield must be tabled (slipping the net = walker blind
        // spot).
        const tags = sema.air_instructions.items(.tag);
        for (tags, 0..) |tag, i| {
            if (tag != .z_yield) continue;
            const yi: Air.Inst.Index = @enumFromInt(i);
            var seen = false;
            for (s.yields.items) |y| {
                if (y.inst == yi) { seen = true; break; }
            }
            if (!seen) s.mark(.audit);
        }
        log.debug("cfg survey: func={} bodies={} yields={} in_loopbody={} complete={} why={s}", .{ func_index, s.bodies.items.len, s.yields.items.len, s.suspendInLoopBody(), s.complete, @tagName(s.why) });
        for (s.bodies.items, 0..) |b, i| {
            log.debug("cfg body{}: owner={} slot={s} loopdepth={} len={}", .{ i, if (b.owner) |o| @intFromEnum(o) else @as(u32, std.math.maxInt(u32)), @tagName(b.slot), b.loop_depth, b.len });
        }
        for (s.yields.items) |y| {
            log.debug("cfg yield %{}: body{} pos={}", .{ @intFromEnum(y.inst), y.body, y.pos });
        }
        // In-arm tag forensics (2b-2b emission input: whether tail has ret / inner call
        // pending; resident, zero behavior).
        // Take bodies: body_of reverse-looks-up each top-level membership? No - survey
        // records only owner/payload; arm bodies re-read extra (zero appends at survey
        // time, borrowing stable; reads only then/else arms, fits verified).
        for (s.yields.items) |y| {
            const b = s.bodies.items[y.body];
            const owner = b.owner orelse continue;
            if (tags[@intFromEnum(owner)] != .cond_br) continue;
            const datas = sema.air_instructions.items(.data);
            const cpay = datas[@intFromEnum(owner)].pl_op.payload;
            const tmp2: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const cx = tmp2.extraData(Air.CondBr, cpay);
            const arm: []const Air.Inst.Index = if (b.slot == .then_body)
                @ptrCast(sema.air_extra.items[cx.end..][0..cx.data.then_body_len])
            else
                @ptrCast(sema.air_extra.items[cx.end + cx.data.then_body_len ..][0..cx.data.else_body_len]);
            log.debug("cfg arm yield=%{} slot={s} cut={} arm_len={}", .{ @intFromEnum(y.inst), @tagName(b.slot), y.pos, arm.len });
            for (arm, 0..) |ainst, k| {
                if (tags[@intFromEnum(ainst)] == .br) {
                    const bb = datas[@intFromEnum(ainst)].br.block_inst;
                    log.debug("cfg arm Tag[{}]=%{} br->block %{}", .{ k, @intFromEnum(ainst), @intFromEnum(bb) });
                } else {
                    log.debug("cfg arm Tag[{}]=%{} {s}", .{ k, @intFromEnum(ainst), @tagName(tags[@intFromEnum(ainst)]) });
                }
            }
        }
        // Container forensics (2b-2c input: cond direct-container membership + top-level
        // main layout; outputs only when suspends exist).
        for (main_body, 0..) |minst, k| {
            log.debug("cfg main Tag[{}]=%{} {s}", .{ k, @intFromEnum(minst), @tagName(tags[@intFromEnum(minst)]) });
        }
        for (s.yields.items) |y| {
            const b = s.bodies.items[y.body];
            const owner = b.owner orelse continue;
            if (tags[@intFromEnum(owner)] != .cond_br) continue;
            const cbody = s.body_of.get(owner) orelse continue;
            const cb = s.bodies.items[cbody];
            log.debug("cfg container cond=%{} cbody{} slot={s} len={}", .{ @intFromEnum(owner), cbody, @tagName(cb.slot), cb.len });
            if (cbody == 0) continue; // main already dumped
            const cowner = cb.owner orelse continue;
            const cdatas = sema.air_instructions.items(.data);
            if (tags[@intFromEnum(cowner)] != .block) {
                log.debug("cfg container owner-kind {s} (non-block, pending)", .{@tagName(tags[@intFromEnum(cowner)])});
                continue;
            }
            const cpay = cdatas[@intFromEnum(cowner)].ty_pl.payload;
            const tmp3: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
            const bx = tmp3.extraData(Air.Block, cpay);
            const members: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bx.end..][0..bx.data.body_len]);
            for (members, 0..) |minst, k| {
                log.debug("cfg container Tag[{}]=%{} {s}", .{ k, @intFromEnum(minst), @tagName(tags[@intFromEnum(minst)]) });
            }
        }
    }

    fn addBody(s: *CfgSurvey, sema: *Sema, owner: Air.Inst.Index, slot: Slot, aux: u32, loop_depth: u32, child: []const Air.Inst.Index, nest: u32) Zcu.SemaError!void {
        const gpa = sema.gpa;
        const id: u32 = @intCast(s.bodies.items.len);
        try s.bodies.append(gpa, .{ .owner = owner, .slot = slot, .aux = aux, .loop_depth = loop_depth, .len = @intCast(child.len) });
        try s.walkBody(sema, id, child, loop_depth, nest + 1);
    }

    fn walkBody(s: *CfgSurvey, sema: *Sema, body_id: u32, body: []const Air.Inst.Index, loop_depth: u32, nest: u32) Zcu.SemaError!void {
        if (nest > 64) { s.mark(.nest); return; }
        const gpa = sema.gpa;
        const tags = sema.air_instructions.items(.tag);
        const datas = sema.air_instructions.items(.data);
        const extra = sema.air_extra.items;
        const tmp_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
        for (body, 0..) |inst, pos| {
            try s.body_of.put(gpa, inst, body_id);
            const tag = tags[@intFromEnum(inst)];
            if (tag == .z_yield) try s.yields.append(gpa, .{ .inst = inst, .body = body_id, .pos = @intCast(pos) });
            switch (tag) {
                .block, .loop => {
                    const pay = datas[@intFromEnum(inst)].ty_pl.payload;
                    const bex = tmp_air.extraData(Air.Block, pay);
                    if (!fits(extra.len, bex.end, bex.data.body_len)) { s.mark(.fits_block); continue; }
                    const idxs: []const Air.Inst.Index = @ptrCast(extra[bex.end..][0..bex.data.body_len]);
                    const child_depth = if (tag == .loop) loop_depth + 1 else loop_depth;
                    const slot: Slot = if (tag == .loop) .loop_body else .block_body;
                    try s.addBody(sema, inst, slot, 0, child_depth, idxs, nest);
                },
                .cond_br => {
                    const pay = datas[@intFromEnum(inst)].pl_op.payload;
                    const cex = tmp_air.extraData(Air.CondBr, pay);
                    const tl = cex.data.then_body_len;
                    const el = cex.data.else_body_len;
                    if (!fits(extra.len, cex.end, tl) or !fits(extra.len, @as(usize, cex.end) + tl, el)) { s.mark(.fits_cond); continue; }
                    // trailing confirmed via emission as an Index table (not Ref); read
                    // directly.
                    const then_idxs: []const Air.Inst.Index = @ptrCast(extra[cex.end..][0..tl]);
                    const else_idxs: []const Air.Inst.Index = @ptrCast(extra[cex.end + tl ..][0..el]);
                    try s.addBody(sema, inst, .then_body, 0, loop_depth, then_idxs, nest);
                    try s.addBody(sema, inst, .else_body, 0, loop_depth, else_idxs, nest);
                },
                .@"try", .try_cold => {
                    const pay = datas[@intFromEnum(inst)].pl_op.payload;
                    const tex = tmp_air.extraData(Air.Try, pay);
                    if (!fits(extra.len, tex.end, tex.data.body_len)) { s.mark(.fits_try); continue; }
                    const idxs: []const Air.Inst.Index = @ptrCast(extra[tex.end..][0..tex.data.body_len]);
                    try s.addBody(sema, inst, .try_body, 0, loop_depth, idxs, nest);
                },
                .try_ptr, .try_ptr_cold => {
                    const pay = datas[@intFromEnum(inst)].pl_op.payload;
                    const tex = tmp_air.extraData(Air.TryPtr, pay);
                    if (!fits(extra.len, tex.end, tex.data.body_len)) { s.mark(.fits_tryptr); continue; }
                    const idxs: []const Air.Inst.Index = @ptrCast(extra[tex.end..][0..tex.data.body_len]);
                    try s.addBody(sema, inst, .try_body, 0, loop_depth, idxs, nest);
                },
                .switch_br, .loop_switch_br => {
                    const usw = tmp_air.unwrapSwitch(inst);
                    var it = usw.iterateCases();
                    while (it.next()) |c| {
                        try s.addBody(sema, inst, .case_body, c.idx, loop_depth, c.body, nest);
                    }
                    try s.addBody(sema, inst, .switch_else, 0, loop_depth, it.elseBody(), nest);
                },
                .dbg_inline_block => {
                    const pay = datas[@intFromEnum(inst)].ty_pl.payload;
                    const dex = tmp_air.extraData(Air.DbgInlineBlock, pay);
                    if (!fits(extra.len, dex.end, dex.data.body_len)) { s.mark(.fits_inline); continue; }
                    const idxs: []const Air.Inst.Index = @ptrCast(extra[dex.end..][0..dex.data.body_len]);
                    try s.addBody(sema, inst, .inline_body, 0, loop_depth, idxs, nest);
                },
                else => {},
            }
        }
    }
};

/// Expand top-level z_resume/z_cancel one by one in plain fns (caller-side drive shared;
/// cancel sets canceling + skips already-set branches, spec section 5.5). Yield-value
/// materialization on the callee side left for later implementation, so leaves with
/// cross-block uses of z_yield are still skipped by lowerLeaf - deny reuse).
/// Links: lhs must be a try-success value of a same-body spawn (passing tasks across
/// functions left for later implementation); actor is the spawn's inner callee (Task
/// heads store no function pointer, same-body reverse lookup with zero structural
/// changes; cross-function plans wait for true demand).
/// Per-marker independent; any ill-fitting step skips that marker (residue -> codegen
/// TODO, baseline behavior).
fn expandDrive(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!void {
    log.debug("expandDrive func={}", .{@intFromEnum(func_index)});
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    var skipped: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer skipped.deinit(gpa);
    while (true) {
        const tags = sema.air_instructions.items(.tag);
        // Block-nested locating (main + block/loop bodies + cond both-arm recursive DFS;
        // first unskipped wins; decodeDriveChain locates membership + position, this only
        // finds the target).
        const target = findUnskipped(sema, .drive, &skipped);
        const marker = target orelse return;
        const is_cancel = tags[@intFromEnum(marker)] == .z_cancel;
        const ok = if (is_cancel) try expandCancelOne(pt, sema, marker) else try expandResumeOne(pt, sema, marker);
        if (!ok) {
            try skipped.put(gpa, marker, {});
        } else if (is_cancel) {
            log.debug("cancel expanded", .{});
        } else {
            log.debug("resume expanded", .{});
        }
    }
}

/// resume/cancel share drive decode results (all owned/value copies; caller frees
/// user_args_owned).
const DriveDecode = struct {
    t_ref: Air.Inst.Ref,
    arg_ref: Air.Inst.Ref,
    StateU: Type,
    tag_ty: Type,
    R: Type,
    sizeT: u64,
    callee_ref: Air.Inst.Ref,
    user_args_owned: std.ArrayListUnmanaged(Air.Inst.Ref),
    loc: MarkerLoc, // L2-driver block nesting: marker membership (body/cond arm) +
    // position
};

/// Decode the drive chain (shared by resume/cancel; marker void + Bin{t,arg}, t must be a
/// same-body spawn try value). true on success (out valid); false on shape mismatch
/// (caller skips, leftover markers preserve the baseline). Convention: decode time
/// read-only (appends may reallocate); Ref values copied owned, user args copied into an
/// owned array (F12).
fn decodeDriveChain(pt: Zcu.PerThread, sema: *Sema, marker: Air.Inst.Index, out: *DriveDecode) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);

    // -- decode time (read-only, no appends) --
    // marker: void; Bin{t, arg} (Sema already coerced arg to ResumeArg).
    const m_pay = datas[@intFromEnum(marker)].ty_pl.payload;
    const t_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[m_pay]);
    const arg_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[m_pay + 1]);
    // t must be a try-success value of a same-body spawn (the `const t = try @spawn(...)`
    // shape; everything else left for later implementation).
    // Invariant: when drive runs first the spawn chain stays complete
    // (marker/zcall/inner untouched), so try matching always reaches; z_resume/z_cancel
    // are void (Sema forces t:*@Task()), can never serve as t, no chained backtracking
    // needed.
    const t_idx = t_ref.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(t_idx)] != .@"try") return false;
    const spawn_marker = datas[@intFromEnum(t_idx)].pl_op.operand.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(spawn_marker)] != .z_spawn) return false;
    // Decode the spawn-chain subset (alloc/try shapes independent of resume, untouched).
    const sm_ty = datas[@intFromEnum(spawn_marker)].ty_pl.ty.toType();
    if (sm_ty.zigTypeTag(zcu) != .error_union) return false;
    const Eu = sm_ty;
    const Task = Eu.errorUnionPayload(zcu).childType(zcu);
    const sm_pay = datas[@intFromEnum(spawn_marker)].ty_pl.payload;
    const zcall_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[sm_pay + 1]);
    const zcall_idx = zcall_ref.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(zcall_idx)] != .@"z_call") return false;
    const zc_ty_pl = datas[@intFromEnum(zcall_idx)].ty_pl;
    const R = zc_ty_pl.ty.toType();
    const inner_idx: Air.Inst.Index = @enumFromInt(sema.air_extra.items[zc_ty_pl.payload + 1]);
    if (tags[@intFromEnum(inner_idx)] != .call) return false;
    const ic_pl_op = datas[@intFromEnum(inner_idx)].pl_op;
    const ic_pay = ic_pl_op.payload;
    const nargs: usize = @intCast(sema.air_extra.items[ic_pay]);
    if (nargs < z_hidden_param_count) return false;
    const ic_args: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[ic_pay + 1 ..][0..nargs]);
    const user_args = ic_args[0 .. nargs - z_hidden_param_count];
    var user_args_owned: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
    try user_args_owned.appendSlice(gpa, user_args);
    const callee_ref = ic_pl_op.operand;
    const callee_val = (sema.resolveValue(callee_ref) catch return false) orelse return false;
    // Bring callee into codegen (idempotent; running after spawn re-guarantees. cycle
    // means skip, F7 reused).
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const fi = callee_val.toIntern();
        if (zcu.z_expand_active.contains(fi)) return false;
        zcu.z_expand_active.put(gpa, fi, {}) catch return false;
        zcu.comp.mutex.unlock();
        defer zcu.comp.mutex.lock();
        pt.ensureFuncBodyUpToDate(fi) catch return false;
        _ = zcu.z_expand_active.swapRemove(fi);
    }
    // Measure Task (state union field 2; tag order running0/yielded1/resuming2/done3,
    // same as ztask.zig).
    try Task.resolveFields(pt);
    const sizeT = Task.abiSizeSema(pt) catch return false;
    const st = zcu.typeToStruct(Task) orelse return false;
    if (st.field_types.len <= 2) return false;
    const StateU = Type.fromInterned(st.field_types.get(ip)[2]);
    if (StateU.zigTypeTag(zcu) != .@"union") return false;
    const tag_ty = StateU.unionTagType(zcu) orelse return false;
    // Locate marker membership (main top level + block/loop nesting; decode-time
    // read-only, positions authoritative).
    const loc = locateMarkerBody(sema, marker) orelse return false;
    out.* = .{
        .t_ref = t_ref,
        .arg_ref = arg_ref,
        .StateU = StateU,
        .tag_ty = tag_ty,
        .R = R,
        .sizeT = sizeT,
        .callee_ref = callee_ref,
        .user_args_owned = user_args_owned,
        .loc = loc,
    };
    return true;
}

/// Synthesize drive (shared by resume/cancel): state set to .resuming + arg into slot +
/// frame/result derivation + actor re-call + yielded/done native if. Return exp (the
/// caller handles splice + marker). All inputs value-copied through DriveDecode;
/// user_args slices read-only (the caller's ArrayList never appends during synthesis).
/// Shape failures (theoretically unreachable, decode already verified) return null.
fn driveActorInner(pt: Zcu.PerThread, sema: *Sema, d: *const DriveDecode) Zcu.SemaError!?std.ArrayListUnmanaged(Air.Inst.Index) {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const t_ref = d.t_ref;
    const arg_ref = d.arg_ref;
    const StateU = d.StateU;
    const tag_ty = d.tag_ty;
    const R = d.R;
    const sizeT = d.sizeT;
    const callee_ref = d.callee_ref;
    const user_args = d.user_args_owned.items;
    const tmp_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };

    // -- synthesis time (appends; re-fetch reads, index writes) --
    const usize_ty = Type.fromInterned(.usize_type);
    const u8_many_ref = Air.internedToRef((try pt.ptrType(.{ .child = .u8_type, .flags = .{ .size = .many } })).toIntern());
    const state_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(StateU)).toIntern());
    const r_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(R)).toIntern());
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const anyopaque_ptr_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern());
    const opt_anyopaque_null_ref = Air.internedToRef((try pt.nullValue(try pt.optionalType(anyopaque_ptr_ty.toIntern()))).toIntern());
    const frame_off_ref = Air.internedToRef((try pt.intValue(usize_ty, sizeT)).toIntern());
    const resuming_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_resuming)).toIntern());
    const yielded_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_yielded)).toIntern());
    const done_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_done)).toIntern());
    const canceled_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_canceled)).toIntern());
    const actor_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return null;
        break :blk Type.fromInterned(zcu.z_actor_ret_ty);
    };
    const ar_yielded = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_yielded)).toIntern());
    // Zero-width ResumeArg (void/struct{}) has no payload to store; set only the tag
    // (LLVM has nothing to move).
    const arg_ty = tmp_air.typeOf(arg_ref, ip);
    const need_payload = (arg_ty.abiSizeSema(pt) catch return null) != 0;

    var lw = LowerWriter{ .sema = sema };
    var exp: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    // drive guard (spec sections 4/6.1 pairing invariant, fail-fast): resume admits only
    // .yielded states; cancel admits only .yielded states (already-set skip branches live
    // outside, see expandCancelOne). Everything else
    // (.running/.resuming/.done/.canceled) -> safety panic (.reached_unreachable).
    // Synthesize a safetyPanic call, not a bare .unreach: bare .unreach is only an
    // `unreachable` instruction at the LLVM layer (llvm.zig airUnreach) with no panic
    // call - LLVM keeps the panic path only on seeing `call panic; unreachable`; pure
    // unreach blocks may be pruned as unreachable (guard probes prove by passing:
    // terminal re-drives landing in pure unreach blocks get silently skipped).
    // Isomorphic with Sema.zirUnreachable: safetyPanic(.reached_unreachable) when
    // wantSafety. Official semantics: Debug/ReleaseSafe -> panic; ReleaseFast/ReleaseSmall
    // -> bare .unreach (zero cost, UB). The pass layer has no Block (no want_safety
    // override); decide by function-level optimizeMode (@setRuntimeSafety fine-grained
    // override not yet supported, see Sema.wantSafety). t is *Task: state_p taken straight
    // through field 2 (the drive side knows the Task type, no side table needed).
    log.debug("drive guard synth (t=*Task, field 2)", .{});
    // Official-semantics gate: synthesize panic calls only in safety mode (isomorphic
    // with Sema.analyzeUnreachable conditions).
    const want_safety = switch (zcu.optimizeMode()) {
        .Debug, .ReleaseSafe => true,
        .ReleaseFast, .ReleaseSmall => false,
    };
    const g_state_p = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = state_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = t_ref, .field_index = z_task_field_state }),
    } } });
    try exp.append(gpa, g_state_p);
    const g_state_v = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(StateU.toIntern()), .operand = g_state_p.toRef(),
    } } });
    try exp.append(gpa, g_state_v);
    const g_tag = try lw.appendInstIndex(.{ .tag = .get_union_tag, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(tag_ty.toIntern()), .operand = g_state_v.toRef(),
    } } });
    try exp.append(gpa, g_tag);
    const g_cmp = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
        .lhs = g_tag.toRef(), .rhs = yielded_c,
    } } });
    try exp.append(gpa, g_cmp);
    const g_ob = try lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type, .payload = 0,
    } } });
    // Bad arm: safety panic call (reached_unreachable) + unreach sealing the tail -
    // isomorphic with Sema.zirUnreachable (safetyPanic when wantSafety; llvm.zig
    // airUnreach confirms a bare .unreach is only an `unreachable` instruction with no
    // panic call, prunable by LLVM). panic_fn taken from builtin
    // (ensureMemoizedStateUpToDate called straight from the pass layer, equivalent to
    // Sema.getPanicIdFunc's inner half; declareDependency is a no-op off-incremental, so
    // skipped); .call hand-synthesized (0 args, actor re-call isomorphic appendInstIndex
    // written directly, no Block needed).
    const g_panic: ?Air.Inst.Index = blk: {
        if (!want_safety) break :blk null;
        if (!zcu.backendSupportsFeature(.panic_fn)) break :blk null;
        try pt.ensureMemoizedStateUpToDate(.panic);
        const panic_fn_idx = zcu.builtin_decl_values.get(.@"panic.reachedUnreachable");
        if (panic_fn_idx == .none) break :blk null;
        switch (sema.owner.unwrap()) {
            .func => |owner_func| ip.funcSetHasErrorTrace(owner_func, true),
            else => {},
        }
        try zcu.ensureFuncBodyAnalysisQueued(ip.unwrapCoercedFunc(panic_fn_idx));
        const call_pay = try sema.addExtra(Air.Call{ .args_len = 0 });
        break :blk try lw.appendInstIndex(.{ .tag = .call, .data = .{ .pl_op = .{
            .operand = Air.internedToRef(panic_fn_idx), .payload = call_pay,
        } } });
    };
    const g_bad = try lw.appendInstIndex(.{ .tag = .unreach, .data = .{ .no_op = {} } });
    const g_join = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = g_ob, .operand = .void_value,
    } } });
    const g_cond = if (g_panic) |pc| try lw.appendCondBr(g_cmp.toRef(), &.{g_join}, &.{ pc, g_bad }) else try lw.appendCondBr(g_cmp.toRef(), &.{g_join}, &.{g_bad});
    {
        const g_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{g_cond}));
        sema.air_instructions.items(.data)[@intFromEnum(g_ob)].ty_pl.payload = g_pay;
    }
    try exp.append(gpa, g_ob);
    // Set state to .resuming (transient; rewritten to yielded/done by ActorRet after the
    // re-call returns).
    const state_p_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = state_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = t_ref, .field_index = z_task_field_state }),
    } } });
    try exp.append(gpa, state_p_idx);
    const resum_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = resuming_c,
    } } });
    try exp.append(gpa, resum_st_idx);
    if (need_payload) {
        const pp_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr_index_2, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(arg_ty)).toIntern()),
            .operand = state_p_idx.toRef(),
        } } });
        const st_idx = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = pp_idx.toRef(), .rhs = arg_ref,
        } } });
        try exp.appendSlice(gpa, &.{ pp_idx, st_idx });
    }
    // Derive frame (task base + sizeT; frame_ty irrelevant, Task size self-sufficient).
    const task_u8_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = u8_many_ref, .operand = t_ref,
    } } });
    try exp.append(gpa, task_u8_idx);
    const frame_u8_idx = try lw.appendInstIndex(.{ .tag = .ptr_add, .data = .{ .ty_pl = .{
        .ty = u8_many_ref,
        .payload = try sema.addExtra(Air.Bin{ .lhs = task_u8_idx.toRef(), .rhs = frame_off_ref }),
    } } });
    try exp.append(gpa, frame_u8_idx);
    const frame_any_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = anyopaque_ptr_ref, .operand = frame_u8_idx.toRef(),
    } } });
    try exp.append(gpa, frame_any_idx);
    // result slot (same shape as spawn: void passes typed null; non-void takes the
    // state.done payload).
    const res_ref: Air.Inst.Ref = if (R.toIntern() == .void_type) opt_anyopaque_null_ref else blk: {
        const rp_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr_index_3, .data = .{ .ty_op = .{
            .ty = r_ptr_ref, .operand = state_p_idx.toRef(),
        } } });
        try exp.append(gpa, rp_idx);
        const cast_any = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = anyopaque_ptr_ref, .operand = rp_idx.toRef(),
        } } });
        try exp.append(gpa, cast_any);
        const wrap_opt = try lw.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.optionalType(anyopaque_ptr_ty.toIntern())).toIntern()),
            .operand = cast_any.toRef(),
        } } });
        try exp.append(gpa, wrap_opt);
        break :blk wrap_opt.toRef();
    };
    // Re-call the actor (fresh .call: callee + original user args + the hidden triple;
    // params share the source with inner, types naturally aligned).
    const n_new: usize = user_args.len + 3;
    const call_pay = try sema.addExtra(Air.Call{ .args_len = @intCast(n_new) });
    try sema.air_extra.ensureUnusedCapacity(gpa, n_new);
    for (user_args) |a| sema.air_extra.appendAssumeCapacity(@intFromEnum(a));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(t_ref));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(frame_any_idx.toRef()));
    sema.air_extra.appendAssumeCapacity(@intFromEnum(res_ref));
    const rcall_idx = try lw.appendInstIndex(.{ .tag = .call, .data = .{ .pl_op = .{
        .operand = callee_ref, .payload = call_pay,
    } } });
    try exp.append(gpa, rcall_idx);
    // State branch (Sema native-if isomorphic: outer + dual-arm br, EXP-B spawn0 case
    // discipline).
    const is_y_idx = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
        .lhs = rcall_idx.toRef(), .rhs = ar_yielded,
    } } });
    try exp.append(gpa, is_y_idx);
    const ob_idx = try lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type, .payload = 0,
    } } });
    try exp.append(gpa, ob_idx);
    const y_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = yielded_c,
    } } });
    const y_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = ob_idx, .operand = .void_value,
    } } });
    // Translate the done finale (spec section 5.5: @cancel = set-bit + @resume, all state
    // switching inside @resume - when the actor returns .done check task.canceling:
    // true = driven by a cancel request (rollback or cooperative finale) -> .canceled;
    // false = natural completion -> .done). canceling bit = Task field 1 (bool;
    // meta0/state2, same order as ztask.zig, isomorphic with expandCancelOne).
    const bool_ty = Type.fromInterned(.bool_type);
    const cancel_p_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = t_ref, .field_index = z_task_field_canceling }),
    } } });
    const is_c_idx = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(bool_ty.toIntern()), .operand = cancel_p_idx.toRef(),
    } } });
    const d_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = canceled_c,
    } } });
    const d2_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = done_c,
    } } });
    // Nested native if: actor done -> (canceling ? canceled : done). Both then/else br to
    // join.
    const d_ob_idx = try lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type, .payload = 0,
    } } });
    const d_then_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = d_ob_idx, .operand = .void_value,
    } } });
    const d_else_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = d_ob_idx, .operand = .void_value,
    } } });
    const d_cond_idx = try lw.appendCondBr(is_c_idx.toRef(), &.{ d_st_idx, d_then_br_idx }, &.{ d2_st_idx, d_else_br_idx });
    {
        const d_ob_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{d_cond_idx}));
        sema.air_instructions.items(.data)[@intFromEnum(d_ob_idx)].ty_pl.payload = d_ob_pay;
    }
    const d_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = ob_idx, .operand = .void_value,
    } } });
    const cond_idx = try lw.appendCondBr(is_y_idx.toRef(), &.{ y_st_idx, y_br_idx }, &.{ cancel_p_idx, is_c_idx, d_ob_idx, d_br_idx });
    {
        const ob_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{cond_idx}));
        sema.air_instructions.items(.data)[@intFromEnum(ob_idx)].ty_pl.payload = ob_pay;
    }
    // Hand drive synthesis products to the caller (exp ownership transfers, never deinit).
    return exp;
}

/// Splice at a fixed main-body point (insert items at pos; main body must be re-fetched
/// after synthesis-time extra reallocation, F12).
fn spliceAtMain(sema: *Sema, pos: usize, items: []const Air.Inst.Index) Zcu.SemaError!void {
    try spliceAtOwner(sema, null, pos, items);
}

/// Owner-body locate result (owner null = main; arm = body membership: whole body or some
/// cond arm).
const Arm = enum { body, then_b, else_b };
const MarkerLoc = struct { owner: ?Air.Inst.Index, arm: Arm, pos: usize };

const WantMark = enum { drive, spawn };
fn wantMarkTag(w: WantMark, tg: Air.Inst.Tag) bool {
    return switch (w) {
        .drive => tg == .z_resume or tg == .z_cancel,
        .spawn => tg == .z_spawn,
    };
}

/// Recursively DFS for the first unskipped marker (main + block/loop bodies + cond both
/// arms; switch-arm payload multi-branches stay out for now (residue preserves the
/// baseline); depth capped at 8, conservatively stopping past the cap. Read-only, no
/// appends, borrowing safe.
fn findUnskipped(sema: *Sema, w: WantMark, skipped: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void)) ?Air.Inst.Index {
    const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len: u32 = sema.air_extra.items[main_idx];
    const cur: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]);
    return findUnskippedRec(sema, cur, w, skipped, 0);
}

fn findUnskippedRec(sema: *Sema, body: []const Air.Inst.Index, w: WantMark, skipped: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void), depth: usize) ?Air.Inst.Index {
    if (depth > 8) return null;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    for (body) |inst| {
        const tg = tags[@intFromEnum(inst)];
        if (wantMarkTag(w, tg) and !skipped.contains(inst)) return inst;
        if (tg == .block or tg == .loop) {
            const bex = tmp.extraData(Air.Block, datas[@intFromEnum(inst)].ty_pl.payload);
            const sub: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
            if (findUnskippedRec(sema, sub, w, skipped, depth + 1)) |f| return f;
        } else if (tg == .cond_br) {
            const cex = tmp.extraData(Air.CondBr, datas[@intFromEnum(inst)].pl_op.payload);
            const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cex.end..][0..cex.data.then_body_len]);
            if (findUnskippedRec(sema, then_b, w, skipped, depth + 1)) |f| return f;
            const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cex.end + cex.data.then_body_len ..][0..cex.data.else_body_len]);
            if (findUnskippedRec(sema, else_b, w, skipped, depth + 1)) |f| return f;
        }
    }
    return null;
}

fn locateMarkerBody(sema: *Sema, target: Air.Inst.Index) ?MarkerLoc {
    const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
    const main_len: u32 = sema.air_extra.items[main_idx];
    const cur: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]);
    for (cur, 0..) |inst, k| {
        if (inst == target) return .{ .owner = null, .arm = .body, .pos = k };
    }
    return locateMarkerRec(sema, cur, target, 0);
}

fn locateMarkerRec(sema: *Sema, body: []const Air.Inst.Index, target: Air.Inst.Index, depth: usize) ?MarkerLoc {
    if (depth > 8) return null;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    for (body) |inst| {
        const tg = tags[@intFromEnum(inst)];
        if (tg != .block and tg != .loop and tg != .cond_br) continue;
        if (tg == .cond_br) {
            const cex = tmp.extraData(Air.CondBr, datas[@intFromEnum(inst)].pl_op.payload);
            const then_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cex.end..][0..cex.data.then_body_len]);
            for (then_b, 0..) |si, k| {
                if (si == target) return .{ .owner = inst, .arm = .then_b, .pos = k };
            }
            if (locateMarkerRec(sema, then_b, target, depth + 1)) |f| return f;
            const else_b: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[cex.end + cex.data.then_body_len ..][0..cex.data.else_body_len]);
            for (else_b, 0..) |si, k| {
                if (si == target) return .{ .owner = inst, .arm = .else_b, .pos = k };
            }
            if (locateMarkerRec(sema, else_b, target, depth + 1)) |f| return f;
            continue;
        }
        const bex = tmp.extraData(Air.Block, datas[@intFromEnum(inst)].ty_pl.payload);
        const sub: []const Air.Inst.Index = @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
        for (sub, 0..) |si, k| {
            if (si == target) return .{ .owner = inst, .arm = .body, .pos = k };
        }
        if (locateMarkerRec(sema, sub, target, depth + 1)) |f| return f;
    }
    return null;
}

/// cond arm read/write (symmetric: read arm slices / write back the whole cond payload;
/// hints kept).
fn condArmOf(sema: *Sema, owner: Air.Inst.Index, arm: Arm) []const Air.Inst.Index {
    const pay = sema.air_instructions.items(.data)[@intFromEnum(owner)].pl_op.payload;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const cex = tmp.extraData(Air.CondBr, pay);
    if (arm == .then_b) return @ptrCast(sema.air_extra.items[cex.end..][0..cex.data.then_body_len]);
    return @ptrCast(sema.air_extra.items[cex.end + cex.data.then_body_len ..][0..cex.data.else_body_len]);
}

/// Re-fetch the owner body (called after synthesis; borrows valid immediately, never
/// across appends).
fn ownerBodyOf(sema: *Sema, loc: MarkerLoc) []const Air.Inst.Index {
    if (loc.arm != .body) return condArmOf(sema, loc.owner.?, loc.arm);
    const owner = loc.owner;
    if (owner == null) {
        const main_idx = sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)];
        const main_len: u32 = sema.air_extra.items[main_idx];
        return @ptrCast(sema.air_extra.items[main_idx + 1 ..][0..main_len]);
    }
    const pay = sema.air_instructions.items(.data)[@intFromEnum(owner.?)].ty_pl.payload;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const bex = tmp.extraData(Air.Block, pay);
    return @ptrCast(sema.air_extra.items[bex.end..][0..bex.data.body_len]);
}

/// Write back the owner body (new payload re-pointed, old body orphaned; cond arms
/// rebuild the whole payload, body order then->else unchanged).
fn writeBodyAt(sema: *Sema, loc: MarkerLoc, new_body: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var lw = LowerWriter{ .sema = sema };
    if (loc.arm == .body) {
        if (loc.owner == null) {
            try lw.setMainBody(new_body);
            return;
        }
        const pay = try sema.addExtra(Air.Block{ .body_len = @intCast(new_body.len) });
        try sema.air_extra.ensureUnusedCapacity(gpa, new_body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_body));
        sema.air_instructions.items(.data)[@intFromEnum(loc.owner.?)].ty_pl.payload = pay;
        return;
    }
    const owner = loc.owner.?;
    const cpay = sema.air_instructions.items(.data)[@intFromEnum(owner)].pl_op.payload;
    const tmp: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };
    const cex = tmp.extraData(Air.CondBr, cpay);
    const other: []const Air.Inst.Index = if (loc.arm == .then_b)
        @ptrCast(sema.air_extra.items[cex.end + cex.data.then_body_len ..][0..cex.data.else_body_len])
    else
        @ptrCast(sema.air_extra.items[cex.end..][0..cex.data.then_body_len]);
    const new_then = if (loc.arm == .then_b) new_body else other;
    const new_else = if (loc.arm == .then_b) other else new_body;
    // Snapshot hints before rebuilding (addExtra reallocation never affects value copies).
    const hints = cex.data.branch_hints;
    const npay = try sema.addExtra(Air.CondBr{
        .then_body_len = @intCast(new_then.len),
        .else_body_len = @intCast(new_else.len),
        .branch_hints = hints,
    });
    try sema.air_extra.ensureUnusedCapacity(gpa, new_then.len + new_else.len);
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_then));
    sema.air_extra.appendSliceAssumeCapacity(@ptrCast(new_else));
    sema.air_instructions.items(.data)[@intFromEnum(owner)].pl_op.payload = npay;
}

/// Splice the owner body (insert items at pos; via readBody/writeBody, main/block/cond
/// arms unified).
fn spliceAtLoc(sema: *Sema, loc: MarkerLoc, items: []const Air.Inst.Index) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var new_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer new_body.deinit(gpa);
    const obody = ownerBodyOf(sema, loc);
    for (obody, 0..) |inst, k| {
        try new_body.append(gpa, inst);
        if (k == loc.pos) try new_body.appendSlice(gpa, items);
    }
    try writeBodyAt(sema, loc, new_body.items);
}

fn spliceAtOwner(sema: *Sema, owner: ?Air.Inst.Index, pos: usize, items: []const Air.Inst.Index) Zcu.SemaError!void {
    try spliceAtLoc(sema, .{ .owner = owner, .arm = .body, .pos = pos }, items);
}

/// Clean up marker residue (unused void -> dbg no-op).
fn clobberMarker(sema: *Sema, marker: Air.Inst.Index) void {
    const tags3 = sema.air_instructions.items(.tag);
    const datas3 = sema.air_instructions.items(.data);
    tags3[@intFromEnum(marker)] = .dbg_empty_stmt;
    datas3[@intFromEnum(marker)] = .{ .no_op = {} };
}

/// Expand a single z_resume. true on success; false on shape mismatch (caller skips,
/// leftover markers preserve the baseline).
fn expandResumeOne(pt: Zcu.PerThread, sema: *Sema, marker: Air.Inst.Index) Zcu.SemaError!bool {
    const gpa = pt.zcu.gpa;
    var d: DriveDecode = undefined;
    if (!try decodeDriveChain(pt, sema, marker, &d)) {
        log.debug("resume decode-fail marker=%{}", .{@intFromEnum(marker)});
        return false;
    }
    defer d.user_args_owned.deinit(gpa);
    var exp = (try driveActorInner(pt, sema, &d)) orelse {
        log.debug("resume inner-fail marker=%{} t=%{}", .{ @intFromEnum(marker), @intFromEnum(d.t_ref) });
        return false;
    };
    defer exp.deinit(gpa);
    try spliceAtLoc(sema, d.loc, exp.items);
    clobberMarker(sema, marker);
    return true;
}

/// Expand a single z_cancel (spec section 5.5: canceling set-bit + thin resume wrapper;
/// already-set skips driving). true on success; false on shape mismatch (caller skips,
/// leftover markers preserve the baseline). Outer native if (is_cancel? skip : set-bit +
/// drive); drive all inside the else arm, the main splice takes only [cancel_ptr, is_c,
/// outer] (single home, yield-value discipline). .canceled finale translation left to the
/// compositor/root boundary (actors return only yielded/done).
fn expandCancelOne(pt: Zcu.PerThread, sema: *Sema, marker: Air.Inst.Index) Zcu.SemaError!bool {
    const gpa = pt.zcu.gpa;
    var d: DriveDecode = undefined;
    if (!try decodeDriveChain(pt, sema, marker, &d)) return false;
    defer d.user_args_owned.deinit(gpa);
    // canceling bit (Task field 1: bool; meta0/state2, same order as ztask.zig).
    const bool_ty = Type.fromInterned(.bool_type);
    var lw = LowerWriter{ .sema = sema };
    const cancel_ptr_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = d.t_ref, .field_index = z_task_field_canceling }),
    } } });
    const is_c_idx = try lw.appendInstIndex(.{ .tag = .load, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(bool_ty.toIntern()), .operand = cancel_ptr_idx.toRef(),
    } } });
    const store_true_idx = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = cancel_ptr_idx.toRef(), .rhs = .bool_true,
    } } });
    var exp = (try driveActorInner(pt, sema, &d)) orelse return false;
    defer exp.deinit(gpa);
    const ob_idx = try lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type, .payload = 0,
    } } });
    const then_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = ob_idx, .operand = .void_value,
    } } });
    const else_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = ob_idx, .operand = .void_value,
    } } });
    var else_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer else_arm.deinit(gpa);
    try else_arm.append(gpa, store_true_idx);
    try else_arm.appendSlice(gpa, exp.items);
    try else_arm.append(gpa, else_br_idx);
    const cond_idx = try lw.appendCondBr(is_c_idx.toRef(), &.{then_br_idx}, else_arm.items);
    {
        const ob_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{cond_idx}));
        sema.air_instructions.items(.data)[@intFromEnum(ob_idx)].ty_pl.payload = ob_pay;
    }
    var top: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer top.deinit(gpa);
    try top.appendSlice(gpa, &.{ cancel_ptr_idx, is_c_idx, ob_idx });
    try spliceAtLoc(sema, d.loc, top.items);
    clobberMarker(sema, marker);
    return true;
}

/// Expand top-level z_spawns one by one in plain fns (alloc adjudication + head init +
/// first call + state branch). Per-marker independent; any ill-fitting step skips that
/// marker (residue -> codegen TODO, baseline behavior).
fn expandSpawn(pt: Zcu.PerThread, func_index: InternPool.Index, sema: *Sema) Zcu.SemaError!void {
    _ = func_index;
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    var skipped: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer skipped.deinit(gpa);
    while (true) {
        // Block-nested locating (recursive DFS; first unskipped z_spawn wins).
        const target = findUnskipped(sema, .spawn, &skipped);
        const marker = target orelse return;
        if (!try expandSpawnOne(pt, sema, marker)) {
            try skipped.put(gpa, marker, {});
        } else {
            log.debug("spawn expanded", .{});
        }
    }
}

/// Expand a single z_spawn. true on success; false on shape mismatch (caller skips,
/// leftover markers preserve the baseline). Convention: decode time (reads) strictly
/// separated from synthesis time (appends) - appends may reallocate arrays,
/// invalidating items slices held by decode; synthesis-time reads always re-fetch,
/// writes always by index.
fn expandSpawnOne(pt: Zcu.PerThread, sema: *Sema, marker: Air.Inst.Index) Zcu.SemaError!bool {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    const tags = sema.air_instructions.items(.tag);
    const datas = sema.air_instructions.items(.data);
    const tmp_air: Air = .{ .instructions = sema.air_instructions.slice(), .extra = sema.air_extra };

    // -- decode time (read-only, no appends) --
    // marker: Eu = !*@Task(); ZSpawn{allocator, zcall, alloc}.
    const m_ty = datas[@intFromEnum(marker)].ty_pl.ty.toType();
    if (m_ty.zigTypeTag(zcu) != .error_union) return false;
    const Eu = m_ty;
    const Task = Eu.errorUnionPayload(zcu).childType(zcu);
    const m_pay = datas[@intFromEnum(marker)].ty_pl.payload;
    const zcall_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[m_pay + 1]);
    const alloc_ref: Air.Inst.Ref = @enumFromInt(sema.air_extra.items[m_pay + 2]);
    // zcall: R + inner .call ref (trailing).
    const zcall_idx = zcall_ref.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(zcall_idx)] != .@"z_call") return false;
    const zc_ty_pl = datas[@intFromEnum(zcall_idx)].ty_pl;
    const R = zc_ty_pl.ty.toType();
    const inner_idx: Air.Inst.Index = @enumFromInt(sema.air_extra.items[zc_ty_pl.payload + 1]);
    // inner .call: callee + user args (trailing 3 hidden slots backfilled later).
    if (tags[@intFromEnum(inner_idx)] != .call) return false;
    const ic_pl_op = datas[@intFromEnum(inner_idx)].pl_op;
    const ic_pay = ic_pl_op.payload;
    const nargs: usize = @intCast(sema.air_extra.items[ic_pay]);
    if (nargs < z_hidden_param_count) return false;
    const ic_args: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[ic_pay + 1 ..][0..nargs]);
    // Call extra holds no callee (callee lives in pl_op.operand): [user args.., hidden
    // x3]. Copy user args into an owned array: synthesis-time addExtra may reallocate
    // extra, dangling borrowed slices (the v6 case: splice reading freed memory writes
    // garbage bodies). Refs are value types; copying guards against reallocation.
    const user_args = ic_args[0 .. nargs - z_hidden_param_count];
    var user_args_owned: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
    defer user_args_owned.deinit(gpa);
    try user_args_owned.appendSlice(gpa, user_args);
    const callee_val = (sema.resolveValue(ic_pl_op.operand) catch return false) orelse return false;
    // Look up frame in the table (key order: func instance -> owner_nav template, same as
    // z_fn_user_ret_types). On miss synchronously analyze callee through the normal path
    // (queue async, the caller hook always runs first; generic nesting sets precedent).
    // Must use ensureFuncBodyUpToDate, never analyzeFnBodyInner: the latter only sets
    // Sema's is_analyzed flag yet skips analyzeFuncBody's trailing
    // queueJob(.codegen_func), so callee never enters codegen (declare internal with no
    // definition, libLLVM parse abort; the spawn0 case). ensure runs the full pipeline
    // (leaf hook registers frame + queues codegen), returning idempotently when already
    // analyzed. cycle-guard: recursive z_call re-entry means skip (infinite frames
    // illegal anyway, the outer layer rejects harder).
    const frame_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const fi = callee_val.toIntern();
        if (zcu.frame_ty_of.get(fi)) |ft| break :blk Type.fromInterned(ft);
        const on = ip.indexToKey(fi).func.owner_nav;
        if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(on)))) |ft| break :blk Type.fromInterned(ft);
        if (zcu.z_expand_active.contains(fi)) return false;
        zcu.z_expand_active.put(gpa, fi, {}) catch return false;
        zcu.comp.mutex.unlock();
        defer zcu.comp.mutex.lock();
        pt.ensureFuncBodyUpToDate(fi) catch return false;
        _ = zcu.z_expand_active.swapRemove(fi);
        if (zcu.frame_ty_of.get(fi)) |ft| break :blk Type.fromInterned(ft);
        if (zcu.frame_ty_of.get(@enumFromInt(@intFromEnum(on)))) |ft| break :blk Type.fromInterned(ft);
        return false;
    };
    // Measure Task + state union (resolveFields failure propagates; a broken task head =
    // a systemic error reported loudly).
    try Task.resolveFields(pt);
    const sizeT = Task.abiSizeSema(pt) catch return false;
    const sizeF = frame_ty.abiSizeSema(pt) catch return false;
    const st = zcu.typeToStruct(Task) orelse return false;
    if (st.field_types.len <= 2) return false;
    const StateU = Type.fromInterned(st.field_types.get(ip)[2]);
    if (StateU.zigTypeTag(zcu) != .@"union") return false;
    const tag_ty = StateU.unionTagType(zcu) orelse return false;
    // User arg types (fetched all at once before synthesis-time appends).
    var arg_tys: std.ArrayListUnmanaged(Type) = .empty;
    defer arg_tys.deinit(gpa);
    for (user_args_owned.items) |a| try arg_tys.append(gpa, tmp_air.typeOf(a, ip));
    // alloc shape: Sema native try (operand is a helper .call with exactly 2 args; success
    // value is []u8). Plan A: Sema owns the error road (unwrap -> analyzeRet); the pass
    // consumes only success values.
    const alloc_idx = alloc_ref.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(alloc_idx)] != .@"try") return false;
    const sa_call_ref = datas[@intFromEnum(alloc_idx)].pl_op.operand;
    const sa_call_idx = sa_call_ref.toIndexAllowNone() orelse return false;
    if (tags[@intFromEnum(sa_call_idx)] != .call) return false;
    const a_pay = datas[@intFromEnum(sa_call_idx)].pl_op.payload;
    if (sema.air_extra.items[a_pay] != 2) return false;
    // try success values must not be error unions (helper signature fixed at EU![]u8,
    // success values always []u8).
    if (tmp_air.typeOf(alloc_ref, ip).zigTypeTag(zcu) == .error_union) return false;
    // Locate (all must hit in the same body with alloc < inner < zcall < marker;
    // block-nested owners consistent).
    const loc_a = locateMarkerBody(sema, alloc_idx) orelse return false;
    const loc_i = locateMarkerBody(sema, inner_idx) orelse return false;
    const loc_z = locateMarkerBody(sema, zcall_idx) orelse return false;
    const loc_m = locateMarkerBody(sema, marker) orelse return false;
    if (loc_a.owner != loc_i.owner or loc_i.owner != loc_z.owner or loc_z.owner != loc_m.owner) return false;
    if (loc_a.arm != loc_i.arm or loc_i.arm != loc_z.arm or loc_z.arm != loc_m.arm) return false;
    const bloc = loc_m;
    const pa = loc_a.pos;
    const pi = loc_i.pos;
    const pz = loc_z.pos;
    const pm = loc_m.pos;
    if (!(pa < pi and pi < pz and pz < pm)) return false;

    // -- synthesis time (appends; re-fetch reads, index writes) --
    const usize_ty = Type.fromInterned(.usize_type);
    const u32_ty = Type.fromInterned(.u32_type);
    const u8_ty = Type.fromInterned(.u8_type);
    const bool_ty = Type.fromInterned(.bool_type);
    const void_ty = Type.fromInterned(.void_type);
    const void_ref = Air.internedToRef(void_ty.toIntern());
    const Eu_ref = Air.internedToRef(Eu.toIntern());
    const task_ptr_ref = Air.internedToRef(Eu.errorUnionPayload(zcu).toIntern());
    const u8_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u8_ty)).toIntern());
    // Byte-arithmetic carriers must be [*]u8 (.many): ptr_add on *u8 (.one) emits a
    // dual-index GEP as if "pointing at an array" (illegal); on .many it emits a single
    // index. slice_elem_ptr results are still *u8 (upstream shape).
    const u8_many_ref = Air.internedToRef((try pt.ptrType(.{ .child = .u8_type, .flags = .{ .size = .many } })).toIntern());
    const u32_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern());
    const bool_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern());
    const state_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(StateU)).toIntern());
    const r_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(R)).toIntern());
    const frame_ptr_ref = Air.internedToRef((try pt.singleMutPtrType(frame_ty)).toIntern());
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const anyopaque_ptr_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern());
    // void-R result slot's typed null: untyped .null_value must not enter call args
    // directly (LLVM lowerValue .null explodes; the normal road has Sema coerce to typed
    // null at call sites).
    const opt_anyopaque_null_ref = Air.internedToRef((try pt.nullValue(try pt.optionalType(anyopaque_ptr_ty.toIntern()))).toIntern());
    const total_ref = Air.internedToRef((try pt.intValue(usize_ty, sizeT + sizeF)).toIntern());
    // Frame start offset = sizeT (after the task head; the sizeT+sizeF total only sizes
    // the allocation).
    const frame_off_ref = Air.internedToRef((try pt.intValue(usize_ty, sizeT)).toIntern());
    const zero_u32 = Air.internedToRef((try pt.intValue(u32_ty, 0)).toIntern());
    const running_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_running)).toIntern());
    const yielded_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_yielded)).toIntern());
    const done_c = Air.internedToRef((try pt.enumValueFieldIndex(tag_ty, z_state_done)).toIntern());
    const actor_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_actor_ret_ty == .none) return false;
        break :blk Type.fromInterned(zcu.z_actor_ret_ty);
    };
    const ar_yielded = Air.internedToRef((try pt.enumValueFieldIndex(actor_ty, z_actor_yielded)).toIntern());

    var lw = LowerWriter{ .sema = sema };
    var exp_a: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer exp_a.deinit(gpa);
    var exp_b: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer exp_b.deinit(gpa);
    // EXP-A: slice-head init + frame placement + params + result slot (alloc is already
    // the Sema try success value []u8, no unpacking; the OOM error road owned by Sema's
    // native try, plan A).
    const base_idx = try lw.appendInstIndex(.{ .tag = .slice_elem_ptr, .data = .{ .ty_pl = .{
        .ty = u8_ptr_ref,
        .payload = try sema.addExtra(Air.Bin{ .lhs = alloc_ref, .rhs = .zero_usize }),
    } } });
    try exp_a.append(gpa, base_idx);
    const task_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = task_ptr_ref, .operand = base_idx.toRef(),
    } } });
    try exp_a.append(gpa, task_idx);
    const cancel_p_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = bool_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = task_idx.toRef(), .field_index = z_task_field_canceling }),
    } } });
    const cancel_st_idx = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = cancel_p_idx.toRef(), .rhs = .bool_false,
    } } });
    try exp_a.appendSlice(gpa, &.{ cancel_p_idx, cancel_st_idx });
    const state_p_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = state_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = task_idx.toRef(), .field_index = z_task_field_state }),
    } } });
    const running_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = running_c,
    } } });
    try exp_a.appendSlice(gpa, &.{ state_p_idx, running_st_idx });
    // meta defaults: allocator memory uninitialized means default, skip the store.
    const task_u8_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = u8_many_ref, .operand = task_idx.toRef(),
    } } });
    try exp_a.append(gpa, task_u8_idx);
    const frame_u8_idx = try lw.appendInstIndex(.{ .tag = .ptr_add, .data = .{ .ty_pl = .{
        .ty = u8_many_ref,
        .payload = try sema.addExtra(Air.Bin{ .lhs = task_u8_idx.toRef(), .rhs = frame_off_ref }),
    } } });
    try exp_a.append(gpa, frame_u8_idx);
    const frame_any_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = anyopaque_ptr_ref, .operand = frame_u8_idx.toRef(),
    } } });
    try exp_a.append(gpa, frame_any_idx);
    const frame_idx = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
        .ty = frame_ptr_ref, .operand = frame_any_idx.toRef(),
    } } });
    try exp_a.append(gpa, frame_idx);
    const pc_p_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
        .ty = u32_ptr_ref,
        .payload = try sema.addExtra(Air.StructField{ .struct_operand = frame_idx.toRef(), .field_index = z_frame_field_pc }),
    } } });
    const pc_st_idx = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
        .lhs = pc_p_idx.toRef(), .rhs = zero_u32,
    } } });
    try exp_a.appendSlice(gpa, &.{ pc_p_idx, pc_st_idx });
    for (user_args_owned.items, 0..) |a, ui| {
        const T = arg_tys.items[ui];
        const fp_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = Air.internedToRef((try pt.singleMutPtrType(T)).toIntern()),
            .payload = try sema.addExtra(Air.StructField{ .struct_operand = frame_idx.toRef(), .field_index = @intCast(1 + ui) }),
        } } });
        const st_idx = try lw.appendInstIndex(.{ .tag = .store, .data = .{ .bin_op = .{
            .lhs = fp_idx.toRef(), .rhs = a,
        } } });
        try exp_a.appendSlice(gpa, &.{ fp_idx, st_idx });
    }
    // result slot: void R passes typed null (callee ignores); non-void takes the
    // state.done payload. Arg types must match callee params (?*anyopaque): *R -> bitcast
    // *anyopaque -> wrap_optional.
    const res_ref: Air.Inst.Ref = if (R.toIntern() == .void_type) opt_anyopaque_null_ref else blk: {
        const rp_idx = try lw.appendInstIndex(.{ .tag = .struct_field_ptr_index_3, .data = .{ .ty_op = .{
            .ty = r_ptr_ref, .operand = state_p_idx.toRef(),
        } } });
        try exp_a.append(gpa, rp_idx);
        const cast_any = try lw.appendInstIndex(.{ .tag = .bitcast, .data = .{ .ty_op = .{
            .ty = anyopaque_ptr_ref, .operand = rp_idx.toRef(),
        } } });
        try exp_a.append(gpa, cast_any);
        const wrap_opt = try lw.appendInstIndex(.{ .tag = .wrap_optional, .data = .{ .ty_op = .{
            .ty = Air.internedToRef((try pt.optionalType(anyopaque_ptr_ty.toIntern())).toIntern()),
            .operand = cast_any.toRef(),
        } } });
        try exp_a.append(gpa, wrap_opt);
        break :blk wrap_opt.toRef();
    };
    // Backfill hidden slots (write by index; extra reallocation never affects indices).
    {
        const ex = sema.air_extra.items;
        ex[a_pay + 2] = @intFromEnum(total_ref);
    }
    {
        const datas2 = sema.air_instructions.items(.data);
        const ex = sema.air_extra.items;
        const ic_pay2 = datas2[@intFromEnum(inner_idx)].pl_op.payload;
        const n2: usize = @intCast(ex[ic_pay2]);
        ex[ic_pay2 + n2 - 2] = @intFromEnum(task_idx.toRef());
        ex[ic_pay2 + n2 - 1] = @intFromEnum(frame_any_idx.toRef());
        ex[ic_pay2 + n2] = @intFromEnum(res_ref);
    }
    // EXP-B: first-call state branch (inserted after inner; ar value read in place). Sema
    // native-if isomorphic: outer block + dual-arm br. Arms always end with br
    // (structural requirement: block arms must converge with a terminator, br carrying
    // the block result; the spawn0 case is the counterexample).
    const ar_ref: Air.Inst.Ref = inner_idx.toRef();
    const is_y_idx = try lw.appendInstIndex(.{ .tag = .cmp_eq, .data = .{ .bin_op = .{
        .lhs = ar_ref, .rhs = ar_yielded,
    } } });
    try exp_b.append(gpa, is_y_idx);
    const ob2_idx = try lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = void_ref, .payload = 0,
    } } });
    try exp_b.append(gpa, ob2_idx);
    const y_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = yielded_c,
    } } });
    const y_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = ob2_idx, .operand = .void_value,
    } } });
    const d_st_idx = try lw.appendInstIndex(.{ .tag = .set_union_tag, .data = .{ .bin_op = .{
        .lhs = state_p_idx.toRef(), .rhs = done_c,
    } } });
    const d_br_idx = try lw.appendInstIndex(.{ .tag = .br, .data = .{ .br = .{
        .block_inst = ob2_idx, .operand = .void_value,
    } } });
    const cond2_idx = try lw.appendCondBr(is_y_idx.toRef(), &.{ y_st_idx, y_br_idx }, &.{ d_st_idx, d_br_idx });
    // cond2 lives only inside the ob2 body (extra exclusive; entering the main body means
    // walked twice, see section 6.8).
    {
        const ob2_pay = try sema.addExtra(Air.Block{ .body_len = 1 });
        try sema.air_extra.ensureUnusedCapacity(gpa, 1);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(&[_]Air.Inst.Index{cond2_idx}));
        sema.air_instructions.items(.data)[@intFromEnum(ob2_idx)].ty_pl.payload = ob2_pay;
    }
    // splice + marker eliminated in place (unused zcall -> dbg no-op; zspawn -> wrap payload
    // which is the task value). cur_body must be re-fetched: synthesis-time addExtra may
    // reallocate extra, dangling decode-time borrowed slices (the v6 case: reading freed
    // memory writes garbage bodies). pa/pi are position values, immune to reallocation.
    // Block nesting: dual-point insertion inside the home body (main/block bodies/cond
    // arms uniformly through writeBodyAt).
    var new_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer new_body.deinit(gpa);
    const obody = ownerBodyOf(sema, bloc);
    for (obody, 0..) |inst, k| {
        try new_body.append(gpa, inst);
        if (k == pa) try new_body.appendSlice(gpa, exp_a.items);
        if (k == pi) try new_body.appendSlice(gpa, exp_b.items);
    }
    try writeBodyAt(sema, bloc, new_body.items);
    {
        const tags3 = sema.air_instructions.items(.tag);
        const datas3 = sema.air_instructions.items(.data);
        tags3[@intFromEnum(zcall_idx)] = .dbg_empty_stmt;
        datas3[@intFromEnum(zcall_idx)] = .{ .no_op = {} };
        tags3[@intFromEnum(marker)] = .wrap_errunion_payload;
        datas3[@intFromEnum(marker)] = .{ .ty_op = .{ .ty = Eu_ref, .operand = task_idx.toRef() } };
    }
    return true;
}

/// AIR append writer (hook points have no Block context; operate on sema arrays
/// directly).
const LowerWriter = struct {
    sema: *Sema,

    fn append(lw: *LowerWriter, inst: Air.Inst) Zcu.SemaError!Air.Inst.Ref {
        return (try lw.appendInstIndex(inst)).toRef();
    }

    fn appendInstIndex(lw: *LowerWriter, inst: Air.Inst) Zcu.SemaError!Air.Inst.Index {
        const sema = lw.sema;
        try sema.air_instructions.ensureUnusedCapacity(sema.gpa, 1);
        const idx: Air.Inst.Index = @enumFromInt(sema.air_instructions.len);
        sema.air_instructions.appendAssumeCapacity(inst);
        return idx;
    }

    fn lastRef(lw: *LowerWriter) Zcu.SemaError!Air.Inst.Ref {
        const sema = lw.sema;
        if (sema.air_instructions.len == 0) return error.OutOfMemory;
        return @as(Air.Inst.Index, @enumFromInt(sema.air_instructions.len - 1)).toRef();
    }

    fn appendTyPl(lw: *LowerWriter, extra: anytype, ty: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Ref {
        const payload = try lw.sema.addExtra(extra);
        return lw.append(.{ .tag = .struct_field_ptr, .data = .{ .ty_pl = .{
            .ty = ty, .payload = payload,
        } } });
    }

    // z-pass plant-label: z_label pure labeling (void result; id carried by the ZLabel
    // payload).
    fn appendZLabel(lw: *LowerWriter, id: u32) Zcu.SemaError!Air.Inst.Index {
        const payload = try lw.sema.addExtra(Air.ZLabel{ .id = id });
        return lw.appendInstIndex(.{ .tag = .z_label, .data = .{ .ty_pl = .{
            .ty = .void_type, .payload = payload,
        } } });
    }

    fn appendZLabelAddr(lw: *LowerWriter, id: u32, usize_ref: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        const payload = try lw.sema.addExtra(Air.ZLabelAddr{ .id = id });
        return lw.appendInstIndex(.{ .tag = .z_labeladdr, .data = .{ .ty_pl = .{
            .ty = usize_ref, .payload = payload,
        } } });
    }

    // z-pass: synthesize z_br (static direct jump; void result; id carried by the ZBr
    // payload).
    fn appendZBr(lw: *LowerWriter, id: u32) Zcu.SemaError!Air.Inst.Index {
        const payload = try lw.sema.addExtra(Air.ZBr{ .id = id });
        return lw.appendInstIndex(.{ .tag = .z_br, .data = .{ .ty_pl = .{
            .ty = .void_type, .payload = payload,
        } } });
    }

    // z-pass: synthesize z_condbr (static conditional direct jump; operand = cond;
    // targets carried by the ZCondBr payload).
    fn appendZCondBr(lw: *LowerWriter, cond: Air.Inst.Ref, t_id: u32, f_id: u32) Zcu.SemaError!Air.Inst.Index {
        const payload = try lw.sema.addExtra(Air.ZCondBr{ .t_id = t_id, .f_id = f_id });
        return lw.appendInstIndex(.{ .tag = .z_condbr, .data = .{ .pl_op = .{
            .operand = cond, .payload = payload,
        } } });
    }

    // z-pass: only entry dynamic dispatch uses this (target = base+pc computed at
    // runtime; target table = all dynamic pcs). Iron rule: every statically-known target
    // takes z_br / z_condbr; passing singleton ids here is banned.
    fn appendZIndirectBr(lw: *LowerWriter, target: Air.Inst.Ref, ids: []const u32) Zcu.SemaError!Air.Inst.Index {
        const sema = lw.sema;
        const payload = try sema.addExtra(Air.ZIndirectBr{ .ids_len = @intCast(ids.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, ids.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(ids));
        return lw.appendInstIndex(.{ .tag = .z_indirectbr, .data = .{ .pl_op = .{
            .operand = target, .payload = payload,
        } } });
    }

    /// Synthesize cond_br (branch bodies need exclusive extra; re-entry arms always end
    /// with br to converge, a structural requirement).
    fn appendCondBr(lw: *LowerWriter, cond: Air.Inst.Ref, then_body: []const Air.Inst.Index, else_body: []const Air.Inst.Index) Zcu.SemaError!Air.Inst.Index {
        const sema = lw.sema;
        const payload = try sema.addExtra(Air.CondBr{
            .then_body_len = @intCast(then_body.len),
            .else_body_len = @intCast(else_body.len),
            .branch_hints = .{},
        });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, then_body.len + else_body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(then_body));
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(else_body));
        return lw.appendInstIndex(.{ .tag = .cond_br, .data = .{ .pl_op = .{
            .operand = cond, .payload = payload,
        } } });
    }

    fn appendBlock(lw: *LowerWriter, body: []const Air.Inst.Index, ty: Air.Inst.Ref) Zcu.SemaError!Air.Inst.Index {
        const sema = lw.sema;
        const payload = try sema.addExtra(Air.Block{ .body_len = @intCast(body.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(body));
        return lw.appendInstIndex(.{ .tag = .block, .data = .{ .ty_pl = .{
            .ty = ty, .payload = payload,
        } } });
    }

    fn setMainBody(lw: *LowerWriter, body: []const Air.Inst.Index) Zcu.SemaError!void {
        const sema = lw.sema;
        const payload = try sema.addExtra(Air.Block{ .body_len = @intCast(body.len) });
        try sema.air_extra.ensureUnusedCapacity(sema.gpa, body.len);
        sema.air_extra.appendSliceAssumeCapacity(@ptrCast(body));
        sema.air_extra.items[@intFromEnum(Air.ExtraIndex.main_block)] = payload;
    }
};
