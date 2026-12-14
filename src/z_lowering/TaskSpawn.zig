//! Spawn expansion in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirChecks = @import("./AirChecks.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const CallSite = @import("./CallSite.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const InstLoc = @import("./InstLoc.zig");
const InstView = @import("./InstView.zig");
const InstWriter = @import("./InstWriter.zig");
const TaskHead = @import("./TaskHead.zig");
const TypeFacts = @import("./TypeFacts.zig");
const CallArg = CallSite.CallArg;
const DriveStatusIndex = TaskHead.DriveStatusIndex;
const Failure = FailureChannel.Failure;
const TaskHeadLayout = TaskHead.TaskHeadLayout;
const TaskStateIndex = TaskHead.TaskStateIndex;
const abortCompilation = FailureChannel.abortCompilation;
const log = FailureChannel.log;

/// The result of one expansion pass over a body. `count` is the zfn's plan-rebuild trigger; an
/// instruction-count side effect is not the contract. `rewritten_insts` names the original
/// `z_spawn` indices whose tag and payload were replaced in place, so `FrameSignature` can scan
/// their new operands at the old positions as well as the instructions the expansion appended.
/// The caller owns the list and releases it with `deinit`; `expand` resets both fields on entry and
/// leaves them usable on error, because sites before a refusal are already rewritten.
pub const Expansion = struct {
    count: u32 = 0,
    rewritten_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    /// Per-site stack allocas holding the spawn target's `StackParams` tuple. A zfn body registers
    /// them in its flat layout so the emitter lays them down and the frame proof can check their
    /// segment; an ordinary body appends them to its own AIR and needs no record.
    stack_allocs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,

    pub fn deinit(self: *Expansion, gpa: std.mem.Allocator) void {
        self.rewritten_insts.deinit(gpa);
        self.stack_allocs.deinit(gpa);
    }
};

/// Expand the body's z_spawns one by one (alloc adjudication + head init + first call + state
/// branch). Each z instruction is independent: a step that fails leaves that instruction
/// unexpanded, and an unlowered z instruction is then named when the body fails (unlowered tag or
/// failure reason), never handed to the backend's unlowered backstop. The first refusal is the one
/// recorded: a later refusal must not overwrite it.
/// An ordinary body runs this before its plan exists; a zfn body runs it from the emitter, after
/// publishing the frame its sites size themselves from. The output records both how many sites were
/// expanded and which Sema-era indices were rewritten in place: the first drives the plan rebuild,
/// and the second is what keeps the published frame's proof complete. `out` is optional because an
/// ordinary body consumes neither half: `null` discards the record, while the rewrites and the refusal
/// accounting are the same either way.
pub fn expand(
    pt: Zcu.PerThread,
    sema: *Sema,
    sink: *FailureChannel.FailureSink,
    out: ?*Expansion,
) FailureChannel.Error!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    if (out) |record| {
        record.count = 0;
        record.rewritten_insts.clearRetainingCapacity();
        record.stack_allocs.clearRetainingCapacity();
    }
    var failed_expansions: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer failed_expansions.deinit(gpa);
    const expansion_kind: InstLoc.ExpansionKind = .spawn;
    while (true) {
        // The same tripwire the drive loop runs: each round rewrites the AIR and the next round's
        // search reads it, so a rewrite that left a body pointing outside itself is reported
        // instead of being walked.
        AirChecks.assertLowered(sema);
        // Block-nested locating (recursive DFS; first expansion candidate wins). The search hands
        // over where the site sits, so this round does not walk the body a second time.
        const located: InstLoc.LocatedExpansion = InstLoc.locateNextExpansion(sema, expansion_kind, &failed_expansions) orelse break;
        const z_inst = located.target;
        // A refusing site is marked and skipped rather than propagated at once: an ordinary body has no
        // snapshot to roll back, so the sites behind it still have to expand, or the set of z
        // instructions left unlowered -- and the tag `Diagnostics.scanUnlowered` names -- would
        // change with the refusal order. The reason is already sticky in the sink.
        expandSpawnOne(pt, sema, z_inst, located.inst_loc, sink, out) catch |err| switch (err) {
            error.ZLoweringFail => {
                try failed_expansions.put(gpa, z_inst, {});
                continue;
            },
            else => |transport| return transport,
        };
        // The site's `z_spawn` keeps its index while its tag and payload change. Record it so the
        // frame proof scans the new operand at its old position, not only the instructions the
        // expansion appended. A `null` output skips only this bookkeeping.
        if (out) |record| {
            try record.rewritten_insts.append(gpa, z_inst);
            record.count += 1;
        }
    }
    // The remaining sites were still expanded, but this call refused at least one, and the caller
    // may not go on to lay the body down as if the expansion had succeeded. The reason stays in the
    // sink; the error is what carries "a site was refused" back. `failed_expansions` is this call's
    // own set, so a reason an earlier step recorded cannot make an expansion that refused nothing
    // report one.
    if (failed_expansions.count() != 0) return error.ZLoweringFail;
}

/// Refuse a spawn z instruction, naming the origin in the debug log and returning the tag that
/// carries the refusal. The origin is the only record of which step refused, so it stays the log
/// key; the reason itself is recorded in `sink` and reaches the report from there.
///
/// `limit` is the class switch, not just a payload: an allocation that does not fit the task
/// head's size or alignment field is the one kind of refusal a program can avoid, so its presence
/// is what makes the result `shape.spawn`; when it is absent the result is `.decode.spawn`. Every
/// other step here reads parts Sema emitted around the same z instruction -- the allocator join,
/// the inner `.call`, the hidden arguments -- and Sema builds all of them from the same node,
/// checking the callee, its arity and the argument tuple before it emits anything. A miss therefore
/// means the pass misread what it was handed, which no source change can remove. The sink keeps
/// the first failure, so a later refusal cannot overwrite the diagnostic.
inline fn spawnRefusal(
    sink: *FailureChannel.FailureSink,
    comptime origin: []const u8,
    limit: ?Failure.Shape.SpawnLimit,
) FailureChannel.Error {
    log.debug("spawn-refusal: {s}", .{origin});
    if (limit) |info| return sink.refuse(.{ .shape = .{ .spawn = info } });
    return sink.refuse(.{ .internal = .{ .decode = .{ .spawn = origin } } });
}

/// One spawn site, decoded from the z instruction and the two instructions Sema emitted around
/// it: the allocator try-unwrap join and the inner `.call` (the first drive). Sema stores the
/// site's shape as a
/// `ZSpawn{allocator, first_call, allocation, ctx_value, init_fn, init_args_len}` payload followed by the
/// `init` arguments; the expansion replaces the carrier call with the erased entry call at the
/// carrier's body position.
///
/// Decoding only reads. Every field here is either a value the emit half needs (a type, a
/// reference, a position) or an owned copy of a span, because the emit half appends to
/// `air_extra` and
/// an append may reallocate the array a borrowed slice points into. A site that does not fit the
/// expansion refuses before any copy is made, so the refusal path allocates nothing.
const SpawnSite = struct {
    /// The z instruction's own type, `Eu = error{OutOfMemory}!*@Task()`: the rewritten value and the `*Task`
    /// payload pointer are interned from it.
    error_union_ty: Type,
    /// The new task's head type (`@Task()`), the allocation's first region.
    task_ty: Type,
    /// The spawn target's root frame type (the new task's root frame).
    frame_ty: Type,
    /// The spawn target's result type (the callee's UserRet).
    callee_result_ty: Type,
    /// The task's state union and its tag type, as measured by `TaskHead.resolve`.
    state_union_ty: Type,
    state_tag_ty: Type,
    /// The compilation's DriveStatus enum, read during decode so the yielded comparison cannot
    /// refuse after the prologue has already been appended.
    drive_status_ty: Type,
    /// The allocator try-unwrap join's success value (`[]u8`). This is `Air.ZSpawn.allocation`
    /// decoded, and the `alloc_*` prefix is the task head's own word for the shape (`alloc_align` is
    /// a field name `TaskHead.resolve` proves), so the family stays spelled the way the ABI spells
    /// it. It never means the `.alloc` instruction, which no spawn expansion appends.
    alloc_ref: Air.Inst.Ref,
    /// First argument word of the `.call` that produced the allocation: `std.co.spawn_alloc`'s
    /// three arguments are the allocator Sema resolved and the two placeholders (`size = 0`,
    /// `align = 1`) the expansion fills once the frame is measured. Storing the args' start rather
    /// than the payload's keeps the writes off `Air.Call`'s header width.
    alloc_call_args: u32,
    /// The context construction Sema decided on: either a value to store (`.none` function), or the
    /// `init` function to call (its receiver is the head's own ctx field).
    ctx_ref: Air.Inst.Ref,
    init_fn_ref: Air.Inst.Ref,
    /// The carrier `.call`: the callee and user arguments the expansion reads, and the body
    /// position the erased first drive takes. The carrier itself is not emitted.
    inner_call_inst: Air.Inst.Index,
    /// Allocation shape: the task head's size padded up to `alloc_align`, the frame that trails it,
    /// and the alignment both halves need.
    frame_start: u64,
    frame_size: u64,
    alloc_align: u64,
    /// Where the two chunks the pass builds go: the body that owns the z instruction, the position
    /// after everything the prologue reads, and the position of the first lowered zfn call.
    spawn_inst_loc: InstLoc,
    task_init_pos: usize,
    first_call_pos: usize,
    /// The callee's published per-parameter passing modes, copied at decode time so the site does
    /// not depend on the Zcu table's later lifetime. One entry per declared runtime user parameter.
    passing: []Zcu.ParamPassing = &.{},
    /// The callee's `StackParams` tuple type, or `.none` when it has no `stack` parameter.
    stack_params_ty: InternPool.Index = .none,
    /// Owned copies of the init arguments and of the user arguments, each paired with the callee's
    /// declared parameter type and passing mode (see `CallArg`).
    init_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty,
    user_args: std.ArrayListUnmanaged(CallArg) = .empty,

    fn deinit(self: *SpawnSite, gpa: std.mem.Allocator) void {
        self.init_args.deinit(gpa);
        self.user_args.deinit(gpa);
        gpa.free(self.passing);
    }

    /// Decode one `z_spawn` z instruction at the location the search handed over. A refusal means
    /// the shape does not fit a spawn expansion; the refusing origin names itself in the log and
    /// the caller leaves the z instruction unexpanded, for the unlowered report.
    fn decode(
        pt: Zcu.PerThread,
        sema: *Sema,
        z_inst: Air.Inst.Index,
        inst_loc: InstLoc,
        sink: *FailureChannel.FailureSink,
    ) FailureChannel.Error!SpawnSite {
        const zcu = pt.zcu;
        const ip = &zcu.intern_pool;
        // No slice or view of the AIR survives a call below: `resolveRootFrameType` re-enters Sema
        // through `ensureFuncBodyUpToDate`, and the validity of a borrowed operand table must not
        // depend on the callee owning its own tables. Sizes are values; the tables are re-taken at
        // the point they are read.
        const z_inst_ty = InstView.dataAs(sema, z_inst, .ty_pl).ty.toType();
        if (z_inst_ty.zigTypeTag(zcu) != .error_union) return spawnRefusal(sink, "z-inst-not-error-union", null);
        const task_ty = z_inst_ty.errorUnionPayload(zcu).childType(zcu);
        // The decode proves the init-argument window fits; its length is the header's count.
        const spawn = InstView.payloadAs(sema, z_inst, .ty_pl_z_spawn);
        const first_call = spawn.first_call;
        const alloc_ref = spawn.allocation;
        const ctx_ref = spawn.ctx_value;
        const init_fn_ref = spawn.init_fn;
        const init_args_len: usize = spawn.init_args.len;
        if (init_fn_ref == .none and init_args_len != 0) return spawnRefusal(sink, "init-args-without-init", null);
        // The first call's own `ty_pl`: it is the `.call` Sema left in the block flow, not a
        // wrapper z instruction; its callee and user arguments are the site's argument table.
        const inner_call_inst = first_call.toIndexAllowNone() orelse
            return spawnRefusal(sink, "first-call-ref-not-an-index", null);
        // inner .call: callee + user args (trailing hidden slots backfilled later).
        if (AirView.tagOf(sema, inner_call_inst) != .call) return spawnRefusal(sink, "first-call-not-a-call", null);
        const inner_call = InstView.payloadAs(sema, inner_call_inst, .pl_op_call_args);
        const arg_count: usize = inner_call.args.len;
        if (arg_count < TaskHead.z_hidden_param_count) return spawnRefusal(sink, "hidden-args-missing", null);
        const user_arg_len = arg_count - TaskHead.z_hidden_param_count;
        // A failed resolveValue already left its diagnostic; that is a refusal of this read. OOM is
        // transport, never a refusal, so it keeps its own tag. A comptime exit cannot be raised here:
        // this pass runs on the runtime body, and every way into a z body refuses a comptime block
        // before the callee is analyzed (`TypeFacts.singleValueRef` states the same premise), so the
        // message names the broken invariant instead of inventing a refusal.
        const callee_value = (sema.resolveValue(inner_call.operand) catch |err| switch (err) {
            error.AnalysisFail => return spawnRefusal(sink, "callee-unresolved", null),
            error.OutOfMemory => return error.OutOfMemory,
            error.ComptimeReturn, error.ComptimeBreak => abortCompilation(
                "resolveValue reached a comptime frame while decoding a spawn site",
                .{},
            ),
        }) orelse return spawnRefusal(sink, "callee-not-a-value", null);
        // The declared runtime parameter list the arguments fill. The callee is a function instance,
        // whose type holds runtime parameters only, so this length is exactly how many arguments a
        // call to it carries -- the same pairing `decode` makes for `zcall`, and the same list
        // the callee's own body turns into `.arg` instructions.
        const callee_key = ip.indexToKey(callee_value.toIntern());
        if (callee_key != .func) return spawnRefusal(sink, "callee-not-a-function", null);
        const callee_func_ty = Type.fromInterned(callee_key.func.ty);
        const declared_param_count = (zcu.typeToFunc(callee_func_ty) orelse
            return spawnRefusal(sink, "callee-func-type-unavailable", null)).param_types.len;
        if (declared_param_count < TaskHead.z_hidden_param_count) return spawnRefusal(sink, "callee-param-count", null);
        if (declared_param_count - TaskHead.z_hidden_param_count != user_arg_len) return spawnRefusal(sink, "user-arg-count", null);
        var registration = try resolveRootRegistration(pt, callee_value.toIntern(), sink);
        errdefer zcu.gpa.free(registration.passing);
        if (registration.passing.len != user_arg_len) return spawnRefusal(sink, "callee-param-passing-count", null);
        const frame_ty = registration.frame_ty;
        // The callee analysis above is the last re-entry into Sema; both argument tables are read
        // word by word below, each window re-deriving its base, so no slice outlives the calls in
        // between.
        // The callee's user return type is registered by its body analysis, which the frame
        // resolution above has just ensured; read it after that ensure, under the registry's own
        // lock. Sema checked the same value against the spawn Result when it built the site, so a
        // miss here is an internal read failure, not a user shape.
        const callee_result_ty = blk: {
            const user_ret = zcu.zUserRetTypeOf(callee_value.toIntern()) orelse
                return spawnRefusal(sink, "callee-user-ret-unresolved", null);
            break :blk Type.fromInterned(user_ret);
        };
        // Measure the task head (Task + state union). `TaskHead.resolve` owns field resolution
        // and the head proof below; a broken declaration is a systemic error reported loudly.
        const head_size = try TaskHead.abiSizeOrFail(pt, .spawn_head, task_ty);
        const frame_size = try TaskHead.abiSizeOrFail(pt, .spawn_frame, frame_ty);
        // One allocation holds the task head and the frame that trails it, and the head is reached
        // through a `*Task` that claims the task's natural alignment, so the allocation is requested
        // with the alignment both halves need. Neither half dominates: a task head aligns to its
        // `entry` pointer (8) while a vector parameter or a promoted vector local in the frame asks
        // for 16 or more.
        const head_align = task_ty.abiAlignment(zcu).toByteUnits() orelse return spawnRefusal(sink, "head-align-unresolved", null);
        const frame_align = frame_ty.abiAlignment(zcu).toByteUnits() orelse return spawnRefusal(sink, "frame-align-unresolved", null);
        const alloc_align: u64 = @max(head_align, frame_align);
        // The head stores the alignment in u16 bytes; A is a power of two, so 32768 is the last
        // representable value. Refuse above it here, before the frame offset is derived and before
        // the head store would need an @intCast. A larger alignment is a property of the user's
        // frame, not a malformed part, so it is a shape refusal like a too-large allocation.
        if (alloc_align > TaskHeadLayout.max_alloc_align) {
            return spawnRefusal(sink, "alignment-too-large", .{ .alignment_too_large = .{
                .alignment = alloc_align,
                .max_alignment = TaskHeadLayout.max_alloc_align,
            } });
        }
        // Frame start offset: the head is sized for a `*Task` alone, so the frame is padded up
        // to a multiple of the allocation alignment. The drive layer derives this same value
        // from the stored alignment, so the padding is decided once, here, where the frame
        // type is known (and both sides compute `alignForward(S, A)`, never the old
        // frame-align-only form).
        const frame_start: u64 = std.mem.alignForward(u64, head_size, alloc_align);
        // The head stores the allocation size in 32 bits, so a task that does not fit has no
        // representation there: refuse loudly instead of truncating.
        const allocation_size = frame_start + frame_size;
        if (allocation_size > std.math.maxInt(u32)) {
            return spawnRefusal(sink, "frame-too-large", .{ .frame_too_large = .{
                .allocation_size = allocation_size,
                .frame_size = frame_size,
                .max_size = @as(u64, std.math.maxInt(u32)),
            } });
        }
        const head = try TaskHead.resolve(pt, task_ty);
        // The first drive's yielded comparison needs the compilation's DriveStatus enum. Read it
        // here with the other decoded types: a miss is a refusal before the first append, so an
        // ordinary body never keeps a prologue whose state branch was never built. A second read in
        // the emit half could also name a type another function published in between.
        const drive_status_ty = TaskHead.publishedDriveStatusType(zcu) orelse
            return spawnRefusal(sink, "drive-status-type-missing", null);
        // alloc shape: Sema allocator try-unwrap join (unwrap_errunion_payload of a helper .call
        // with exactly 3 args; success value is []u8). The OOM error path lives in Sema's err
        // arm; the pass consumes only the success value.
        const alloc_unwrap_inst = alloc_ref.toIndexAllowNone() orelse return spawnRefusal(sink, "alloc-ref-not-an-index", null);
        if (AirView.tagOf(sema, alloc_unwrap_inst) != .unwrap_errunion_payload) return spawnRefusal(sink, "alloc-not-unwrapped", null);
        const alloc_call_ref = InstView.dataAs(sema, alloc_unwrap_inst, .ty_op).operand;
        const alloc_call_inst = alloc_call_ref.toIndexAllowNone() orelse return spawnRefusal(sink, "alloc-call-ref-not-an-index", null);
        if (AirView.tagOf(sema, alloc_call_inst) != .call) return spawnRefusal(sink, "alloc-call-not-a-call", null);
        const alloc_call = InstView.payloadAs(sema, alloc_call_inst, .pl_op_call_args);
        if (alloc_call.args.len != 3) return spawnRefusal(sink, "alloc-call-arg-count", null);
        // The expansion fills the size and alignment arguments in place below, so the whole
        // header-plus-args window, not just the count word, has to fit; the decode proved it.
        const alloc_call_args: u32 = alloc_call.args.off;
        // try success values must not be error unions (helper signature fixed at EU![]u8,
        // success values always []u8).
        if (AirView.of(sema).typeOf(alloc_ref, ip).zigTypeTag(zcu) == .error_union) return spawnRefusal(sink, "alloc-type-still-error-union", null);
        // Locate (all must hit in the same body with alloc < first call < z instruction;
        // block-nested owners consistent). The z instruction's own location is the one the search
        // handed the caller, so the three parts are compared against one answer this file derived.
        const alloc_loc = InstLoc.locateBody(sema, alloc_unwrap_inst) orelse return spawnRefusal(sink, "alloc-not-located", null);
        const inner_loc = InstLoc.locateBody(sema, inner_call_inst) orelse return spawnRefusal(sink, "inner-not-located", null);
        if (!InstLoc.sameBody(alloc_loc, inner_loc) or !InstLoc.sameBody(inner_loc, inst_loc)) {
            return spawnRefusal(sink, "parts-in-different-bodies", null);
        }
        const alloc_pos = alloc_loc.pos;
        const first_call_pos = inner_loc.pos;
        const z_inst_pos = inst_loc.pos;
        if (!(alloc_pos < first_call_pos and first_call_pos < z_inst_pos)) {
            return spawnRefusal(sink, "parts-out-of-order", null);
        }
        // Splice point for the task prologue. The prologue reads the alloc and every user arg, so
        // it must follow the last of them. Sema emits an argument where its expression sits, and a
        // slice argument materializes (array_to_slice) only just before the call, hence after the
        // alloc: anchoring at the alloc alone puts those stores ahead of the instructions they
        // read, which breaks dominance and leaves air.value returning null for them. Arguments
        // defined in an enclosing body already dominate the prologue, so only same-body ones
        // constrain the position (an operand of the inner call is by construction defined in the
        // same body or an enclosing one).
        var task_init_pos = alloc_pos;
        for (0..user_arg_len) |arg_idx| {
            const user_arg = InstView.windowAt(Air.Inst.Ref, inner_call.args, @intCast(arg_idx));
            const user_arg_inst = user_arg.toIndexAllowNone() orelse continue; // comptime ref: no position
            const user_arg_loc = InstLoc.locateBody(sema, user_arg_inst) orelse return spawnRefusal(sink, "user-arg-not-located", null);
            if (!InstLoc.sameBody(user_arg_loc, inst_loc)) continue;
            if (user_arg_loc.pos > task_init_pos) task_init_pos = user_arg_loc.pos;
        }
        if (task_init_pos >= first_call_pos) return spawnRefusal(sink, "init-call-after-callee", null); // the prologue must stay ahead of the call
        // -- copies: the only allocations below, so every refusal above left nothing behind --
        var site: SpawnSite = .{
            .error_union_ty = z_inst_ty,
            .task_ty = task_ty,
            .frame_ty = frame_ty,
            .passing = registration.passing,
            .stack_params_ty = registration.stack_params_ty,
            .callee_result_ty = callee_result_ty,
            .state_union_ty = head.state_union_ty,
            .state_tag_ty = head.state_tag_ty,
            .drive_status_ty = drive_status_ty,
            .alloc_ref = alloc_ref,
            .alloc_call_args = alloc_call_args,
            .ctx_ref = ctx_ref,
            .init_fn_ref = init_fn_ref,
            .inner_call_inst = inner_call_inst,
            .frame_start = frame_start,
            .frame_size = frame_size,
            .alloc_align = alloc_align,
            .spawn_inst_loc = inst_loc,
            .task_init_pos = task_init_pos,
            .first_call_pos = first_call_pos,
        };
        registration.passing = &.{};
        errdefer site.deinit(zcu.gpa);
        try site.init_args.appendSlice(zcu.gpa, spawn.init_args.get());
        try site.user_args.ensureTotalCapacity(zcu.gpa, @intCast(user_arg_len));
        // The declared parameter slice is fetched here, after the last intern-pool growth above: it
        // points into the pool's extra array, so it must not be held across the calls in between.
        // The same read succeeded before the copies above; a miss now is still a failed read of the
        // callee, so it leaves through the failure channel like the earlier one, and the `errdefer`
        // above releases the copies it would otherwise strand.
        const callee_func = zcu.typeToFunc(callee_func_ty) orelse
            return spawnRefusal(sink, "callee-func-type-unavailable", null);
        const declared_params = callee_func.param_types.get(ip);
        for (declared_params[0..user_arg_len], 0..) |param_ty, arg_idx| {
            const user_arg = InstView.windowAt(Air.Inst.Ref, inner_call.args, @intCast(arg_idx));
            site.user_args.appendAssumeCapacity(.{
                .ref = user_arg,
                .param_ty = Type.fromInterned(param_ty),
                .passing = site.passing[arg_idx],
            });
        }
        return site;
    }
};

/// Resolve the frame type a spawn target published. The table is keyed by function instance only:
/// a frame depends on the instance's parameters (`byLen(N = 0)` and `byLen(N = 4)` differ), so a
/// template-level answer could only hold the last instance that published and would be wrong for
/// every other one. `zfn_user_ret_types_by_nav` keeps the declaration nav key because a declared
/// return type that is already concrete is the same for every instance; the task head is the
/// compilation-wide `z_task_ty`. A miss means the callee has
/// not been lowered yet, so it is analyzed through the normal path and the table is read again.
///
/// `ensureFuncBodyUpToDate`, never `analyzeFnBodyInner`: the latter only sets Sema's `is_analyzed`
/// flag and skips `analyzeFuncBody`'s trailing `queueJob(.codegen_func)`, so the callee never enters
/// codegen (the callee is declared internal with no definition, so libLLVM aborts on the module).
/// The full pipeline registers the frame through the normal body path and queues codegen, and returns
/// idempotently when the callee is already analyzed. A site whose callee is still being lowered
/// further up this thread's stack reads the frame the caller published before expanding, which is
/// what makes a spawn cycle lowerable; a miss after the ensure below therefore means either a ring
/// of call sites (only call sites can ask for a frame that is not published yet, since this site runs
/// after its own is) or a callee whose analysis failed -- both leave the compilation failing before
/// this site matters.
///
/// The wait is why the mutex protocol lives in one place: `ensureFuncBodyUpToDate` re-enters the
/// compilation and returns with the mutex released, so the two read windows are bracketed by explicit
/// unlock/lock while the `defer` covers the function's own reads on every exit path.
const CalleeRegistration = struct {
    frame_ty: Type,
    /// Owned copy of the callee's passing decisions; the caller releases it with `deinit`.
    passing: []Zcu.ParamPassing,
    stack_params_ty: InternPool.Index,
};

fn resolveRootRegistration(pt: Zcu.PerThread, callee: InternPool.Index, sink: *FailureChannel.FailureSink) FailureChannel.Error!CalleeRegistration {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    if (zcu.zfn_frame_types.get(callee)) |frame_ty| {
        return copyRegistration(zcu, callee, Type.fromInterned(frame_ty), sink);
    }
    // Sema refuses a spawn target that is not a function value, and the call-site decoder guards the
    // same unpack; keeping the guard local means a future non-function callee is refused instead of
    // reading the wrong union field.
    const callee_key = ip.indexToKey(callee);
    if (callee_key != .func) return spawnRefusal(sink, "callee-not-a-function", null);
    zcu.comp.mutex.unlock();
    pt.ensureFuncBodyUpToDate(callee) catch |err| {
        // The wait returns with the mutex free on every return path, so this function's `defer`
        // release still has to find it held. Re-lock before choosing an exit; OOM is transport, but
        // it leaves through the same re-locked state as the refusal below.
        zcu.comp.mutex.lock();
        switch (err) {
            // A callee that failed already left its diagnostic; that is a refusal of this read.
            error.AnalysisFail => return spawnRefusal(sink, "callee-body-unavailable", null),
            error.OutOfMemory => return error.OutOfMemory,
        }
    };
    // The wait returns with the mutex free (its own contract), so the tables are read again under the
    // lock.
    zcu.comp.mutex.lock();
    if (zcu.zfn_frame_types.get(callee)) |frame_ty| {
        return copyRegistration(zcu, callee, Type.fromInterned(frame_ty), sink);
    }
    return spawnRefusal(sink, "root-frame-not-registered", null);
}

fn copyRegistration(
    zcu: *Zcu,
    callee: InternPool.Index,
    frame_ty: Type,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!CalleeRegistration {
    const published = zcu.zfn_param_passing.get(callee) orelse
        return spawnRefusal(sink, "root-param-passing-not-registered", null);
    const passing = try zcu.gpa.dupe(Zcu.ParamPassing, published.passing);
    return .{
        .frame_ty = frame_ty,
        .passing = passing,
        .stack_params_ty = published.stack_params_ty,
    };
}

/// Expand a single z_spawn: build the task head, the frame's parameters and the first drive
/// from what `SpawnSite.decode` read, then splice both chunks into the body that owns the
/// z instruction. The caller leaves the z instruction unexpanded, and unlowered z instructions
/// preserve the baseline; the reason travels in `sink`. The split is by data boundary:
/// decode reads and copies, the emit half appends (so its reads re-fetch by index, and its
/// writes go by index). Every refusal is taken during decode, before the first append, so an ordinary
/// body never keeps partial prologue material when its site is skipped.
///
/// `Expansion.count` is the plan-rebuild trigger: a non-zero count tells `BodyEmission.expand`
/// that the AIR it planned has changed. The fact that every successful expansion also appends at
/// least the task head is a separate property of this function, not the contract the caller reads;
/// a rewrite that stopped appending would need a rebuild trigger of its own rather than a
/// redefinition of the count.
fn expandSpawnOne(
    pt: Zcu.PerThread,
    sema: *Sema,
    z_inst: Air.Inst.Index,
    inst_loc: InstLoc,
    sink: *FailureChannel.FailureSink,
    expansion_out: ?*Expansion,
) FailureChannel.Error!void {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    // Decode is read-only; everything the emit half still needs was either copied by
    // `SpawnSite.decode` (the three argument lists) or is re-read by index, because every append
    // below may reallocate `air_extra`.
    var site = try SpawnSite.decode(pt, sema, z_inst, inst_loc, sink);
    defer site.deinit(gpa);
    // -- emit time (appends; re-fetch reads, index writes) --
    var writer: AirWriter = .{ .sema = sema };
    var task_init_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer task_init_insts.deinit(gpa);
    var state_branch_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer state_branch_insts.deinit(gpa);
    // The task head, the ctx field, the frame with its parameters, and the result slot. The alloc
    // is the Sema allocator try-unwrap join's ok-arm unwrap `[]u8`, so nothing here unpacks it; the
    // OOM error path stays in Sema's err arm.
    const head = try emitSpawnHead(&writer, pt, &site, &task_init_insts);
    const ctx_size = try emitSpawnCtx(&writer, pt, &site, head.task_inst, &task_init_insts);
    const frame = try emitSpawnFrame(&writer, pt, &site, head.task_inst, &task_init_insts);
    // Prologue coverage: the head fields, the frame's program counter and every parameter slot the
    // prologue filled are written here, before the first lowered zfn call, and nothing later adds
    // those writes.
    {
        // The ctx field counts as written when the context type declares `init`: the field is then
        // built by `emitSpawnCtx`'s call rather than by a store, and this guard reads stores. That
        // call is unconditional and appends to the same `task_init_insts` list the checks below read,
        // so the coverage of the other fields is not weakened -- only the way this one field gets
        // written is invisible to a store-shaped check. The premise lives in `emitSpawnCtx`: if the
        // call ever moves out of the prologue, or becomes conditional, this line silently starts
        // claiming a field nobody wrote, so that is the function to revisit alongside this one.
        if (ctx_size > 0 and site.init_fn_ref == .none) {
            assertSpawnHeadFieldsWritten(sema, task_init_insts.items, head.task_inst.toRef(), &.{TaskHeadLayout.ctx});
        }
        assertSpawnHeadFieldsWritten(sema, task_init_insts.items, head.task_inst.toRef(), &TaskHeadLayout.required_fields);
        FrameLayout.assertPrologueSlotsWritten(sema, task_init_insts.items, frame.typed_ptr.toRef(), site.frame_ty, frame.param_slot_count, "spawn");
    }
    // The result operand goes after the coverage check, which reads the prologue as the head, the
    // ctx field and the frame leave it.
    const params_arg = try emitSpawnParams(&writer, pt, &site, &task_init_insts, expansion_out);
    const result_ref = try emitSpawnResultOperand(&writer, pt, &site, head.state_ptr_inst, &task_init_insts);
    // Fill `spawn_alloc`'s two placeholder arguments in place. The first argument is the allocator
    // Sema resolved and stays as it is; the other two are field positions in the call's decoded
    // argument window, and the write goes through the writer: an append would move every offset
    // the expansion still holds, so the table is indexed by the window's own start.
    {
        const size_arg = site.alloc_call_args + 1;
        const align_arg = site.alloc_call_args + 2;
        const usize_ty = Type.fromInterned(.usize_type);
        const total_ref = Air.internedToRef((try pt.intValue(
            usize_ty,
            site.frame_start + site.frame_size,
        )).toIntern());
        AirWriter.setExtraWord(sema, size_arg, @intFromEnum(total_ref));
        // The alignment the allocation must satisfy (see `SpawnSite.alloc_align`), backfilled into
        // the Sema placeholder like the total.
        const alloc_align_ref = Air.internedToRef((try pt.intValue(usize_ty, site.alloc_align)).toIntern());
        AirWriter.setExtraWord(sema, align_arg, @intFromEnum(alloc_align_ref));
    }
    // The first drive is the erased entry call, not the carrier Sema left in the block flow: the
    // carrier only supplied the callee and the user arguments the frame stores above consumed. Its
    // body position is reused below, so the call still runs after every argument store and before
    // the state branch; the entry bitcast comes from the head, which keeps the call direct. The
    // argument list is the ABI's quadruple (task, root frame, result, params); this site has no
    // stack tuple yet, so `params` is the typed null. `TaskHead.resolve` proves the cardinality
    // against the entry signature.
    const erased_call_inst = try writer.appendCall(head.entry_val_inst.toRef(), &.{
        head.task_inst.toRef(),
        frame.erased_ptr.toRef(),
        result_ref,
        params_arg,
    });
    // First-call state branch, inserted after the erased first call; the drive result is read in place.
    // Sema native-if isomorphic: outer block + dual-arm br. Arms always end with br
    // (structural requirement: block arms must converge with a terminator, br carrying the block
    // result; writing the task value through `ret` is the counterexample).
    const drive_yielded_ref = try TypeFacts.enumFieldRef(pt, site.drive_status_ty, DriveStatusIndex.yielded);
    const drive_status_ref: Air.Inst.Ref = erased_call_inst.toRef();
    const is_yielded_inst = try writer.appendCmpEq(drive_status_ref, drive_yielded_ref);
    try state_branch_insts.append(gpa, is_yielded_inst);
    const outer_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef(.void_type),
        .payload = 0,
    } } });
    try state_branch_insts.append(gpa, outer_block_inst);
    try TaskHead.emitTerminalSequence(sema, pt, &writer, site.state_tag_ty, .{
        .outer_block_inst = outer_block_inst,
        .is_yielded_inst = is_yielded_inst,
        .state_ptr_inst = head.state_ptr_inst,
        .task_ref = head.task_inst.toRef(),
        .ctx_ty = site.task_ty.fieldType(TaskHeadLayout.ctx, zcu),
        .checks_canceling = false,
    });
    // splice + z instruction eliminated in place (the carrier call is replaced by the erased first
    // drive; z_spawn -> wrap payload, which is the task value). The owning body must be re-fetched:
    // emit-time addExtra may reallocate extra, so decode-time borrowed slices dangle; reading one
    // after the append reads freed memory and writes garbage bodies. The recorded positions are
    // plain integers, immune to reallocation.
    // Block nesting: dual-point insertion inside the home body (main/block bodies/cond
    // arms uniformly through writeBodyAt).
    var new_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer new_body.deinit(gpa);
    // The locators above handed over both positions moments ago and nothing rewrites a body in
    // between, so a position no member matches means that contract broke. The two chunks fail
    // differently: a missing prologue leaves the task head uninitialized and the body reads
    // instructions that belong to no container (the verifier catches that one), while a missing
    // first-call branch loses the outcome of the callee's first drive and nothing refers to it any
    // more, so it would go quiet. Both are checked here so neither path can.
    var inserted_init = false;
    var inserted_branch = false;
    var owner_scan = InstLoc.bodyContaining(sema, site.spawn_inst_loc).cursor();
    while (owner_scan.next()) |inst| {
        const k = owner_scan.pos - 1;
        if (k == site.first_call_pos) {
            // The carrier call is not emitted: the erased first drive takes its position, and the
            // branch reads that call's result. The carrier's own argument table fed the frame
            // stores above; only its callee and user args were read from it.
            if (inst != site.inner_call_inst) {
                abortCompilation("spawn first-call position no longer holds its carrier", .{});
            }
            try new_body.append(gpa, erased_call_inst);
            try new_body.appendSlice(gpa, state_branch_insts.items);
            inserted_branch = true;
            continue;
        }
        try new_body.append(gpa, inst);
        if (k == site.task_init_pos) {
            try new_body.appendSlice(gpa, task_init_insts.items);
            inserted_init = true;
        }
    }
    if (!inserted_init) abortCompilation("spawn prologue position not in its body", .{});
    if (!inserted_branch) abortCompilation("spawn first-call branch position not in its body", .{});
    try InstLoc.writeBodyAt(sema, site.spawn_inst_loc, new_body.items);
    {
        const live_tags = sema.air_instructions.items(.tag);
        live_tags[@intFromEnum(z_inst)] = .wrap_errunion_payload;
        const spawn_eu_ty_ref = Air.internedToRef(site.error_union_ty.toIntern());
        InstWriter.setData(sema, z_inst, .ty_op, .{
            .ty = spawn_eu_ty_ref,
            .operand = head.task_inst.toRef(),
        });
    }
}

/// The task head the spawn expansion builds: the `*Task` every head field hangs off, and its state
/// field pointer, which the first-call branch and the result slot both read back, and the erased
/// entry bitcast stored in the head, which the first drive calls through directly.
const SpawnHead = struct {
    task_inst: Air.Inst.Index,
    state_ptr_inst: Air.Inst.Index,
    entry_val_inst: Air.Inst.Index,
};

/// Lay down one task head: the address the allocator returned, the fields that must hold before the
/// lowered zfn runs, and the allocation shape `Task.free` reads back.
///
/// Every field written here is read later by machinery this file does not own: the cancel flag, the
/// state tag (`.spawning`), the lowered zfn entry the driver calls through, and the two shape fields
/// -- the 16-bit alignment for the drive layer's offset derivation and the 32-bit size for `Task.free`,
/// whose allocator takes a length so a task that outlived its spawn scope can still hand its bytes
/// back. The ctx field is not here: it is built from a value or by a call, so it has a step of its
/// own (`emitSpawnCtx`).
fn emitSpawnHead(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    site: *const SpawnSite,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!SpawnHead {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const sema = writer.sema;
    const u16_ty = Type.fromInterned(.u16_type);
    const u32_ty = Type.fromInterned(.u32_type);
    const u8_ty = Type.fromInterned(.u8_type);
    const u8_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(pt, u8_ty)).toIntern());
    const u16_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(pt, u16_ty)).toIntern());
    const u32_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(pt, u32_ty)).toIntern());
    const state_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(pt, site.state_union_ty)).toIntern());
    const task_ptr_ty_ref = Air.internedToRef(site.error_union_ty.errorUnionPayload(zcu).toIntern());
    const spawning_tag = try TypeFacts.enumFieldRef(pt, site.state_tag_ty, TaskStateIndex.spawning);
    // The slice-head address: the `[]u8` the alloc join produced points at byte zero of the
    // allocation, which is where the head starts.
    const base_inst = try writer.appendSliceElemPtr(
        u8_ptr_ty_ref,
        site.alloc_ref,
        .zero_usize,
    );
    try out.append(gpa, base_inst);
    const task_inst = try writer.appendBitcast(task_ptr_ty_ref, base_inst.toRef());
    try out.append(gpa, task_inst);
    const cancel_ptr_inst = try TaskHead.emitCancelPtr(pt, writer, task_inst.toRef());
    const cancel_store_inst = try writer.appendStore(cancel_ptr_inst.toRef(), .bool_false);
    try out.appendSlice(gpa, &.{ cancel_ptr_inst, cancel_store_inst });
    const state_ptr_inst = try writer.appendStructFieldPtr(state_ptr_ty_ref, task_inst.toRef(), TaskHeadLayout.state);
    const spawning_state_inst = try writer.appendSetUnionTag(state_ptr_inst.toRef(), spawning_tag);
    try out.appendSlice(gpa, &.{ state_ptr_inst, spawning_state_inst });
    // Drive entry: erase the lowered zfn address into the task head. The drive build (`@resume` and
    // `@cancel`) loads it and calls through it, so a driver needs no spawn chain in scope (a task's
    // data pointer does not name its zfn, and the same `@Task()` type is shared by every zfn of
    // the same signature). Type and field offset come from the task type itself, so the layout stays
    // defined in one place.
    const entry_ty = site.task_ty.fieldType(TaskHeadLayout.entry, zcu);
    const entry_ptr_inst = try writer.appendStructFieldPtr(
        Air.internedToRef((try TypeFacts.naturalPtrType(pt, entry_ty)).toIntern()),
        task_inst.toRef(),
        TaskHeadLayout.entry,
    );
    const entry_val_inst = try writer.appendBitcast(
        Air.internedToRef(entry_ty.toIntern()),
        InstView.dataAs(sema, site.inner_call_inst, .pl_op).operand,
    );
    const entry_store_inst = try writer.appendStore(entry_ptr_inst.toRef(), entry_val_inst.toRef());
    try out.appendSlice(gpa, &.{ entry_ptr_inst, entry_val_inst, entry_store_inst });
    const alloc_align_u16_ref = Air.internedToRef((try pt.intValue(
        u16_ty,
        @as(u16, @intCast(site.alloc_align)),
    )).toIntern());
    const alloc_size_u32_ref = Air.internedToRef((try pt.intValue(
        u32_ty,
        @as(u32, @intCast(site.frame_start + site.frame_size)),
    )).toIntern());
    const alloc_align_ptr_inst = try writer.appendStructFieldPtr(
        u16_ptr_ty_ref,
        task_inst.toRef(),
        TaskHeadLayout.alloc_align,
    );
    const alloc_align_store_inst = try writer.appendStore(alloc_align_ptr_inst.toRef(), alloc_align_u16_ref);
    try out.appendSlice(gpa, &.{ alloc_align_ptr_inst, alloc_align_store_inst });
    const alloc_size_ptr_inst = try writer.appendStructFieldPtr(
        u32_ptr_ty_ref,
        task_inst.toRef(),
        TaskHeadLayout.alloc_size,
    );
    const alloc_size_store_inst = try writer.appendStore(alloc_size_ptr_inst.toRef(), alloc_size_u32_ref);
    try out.appendSlice(gpa, &.{ alloc_size_ptr_inst, alloc_size_store_inst });
    return .{ .task_inst = task_inst, .state_ptr_inst = state_ptr_inst, .entry_val_inst = entry_val_inst };
}

/// Build the head's ctx field, the one head field with two shapes: Sema's default value stored into
/// it, or the context type's `init` called on the field's own address -- the latter being the only
/// way a value can come to hold that address (a self-referential node points at itself). The call
/// runs here, after the allocation and before the first lowered zfn call, so the field is fully built
/// before `@spawn` hands the task out. A zero-sized ctx has an address but no bytes: the field
/// pointer and the `init` call are still emitted, while the default-value store is skipped because
/// there is nothing to write.
///
/// Returns the context's size, which decides both whether that store exists and whether the
/// prologue coverage check counts the field as written by one.
fn emitSpawnCtx(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    site: *const SpawnSite,
    task: Air.Inst.Index,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!u64 {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ctx_ty = site.task_ty.fieldType(TaskHeadLayout.ctx, zcu);
    // The head's ctx field is filled from this type, either with Sema's default value or by calling
    // `init` -- whose signature Sema validated against this same type. Assert the identity instead
    // of trusting it, so a second context appearing in a compilation cannot be used silently.
    if (zcu.z_ctx_ty != ctx_ty.toIntern()) {
        abortCompilation("spawn head built from a context type Sema never validated", .{});
    }
    const ctx_size = try TaskHead.abiSizeOrFail(pt, .spawn_ctx, ctx_ty);
    const ctx_ptr_inst = try writer.appendStructFieldPtr(
        Air.internedToRef((try TypeFacts.naturalPtrType(pt, ctx_ty)).toIntern()),
        task.toRef(),
        TaskHeadLayout.ctx,
    );
    try out.append(gpa, ctx_ptr_inst);
    if (site.init_fn_ref == .none) {
        if (ctx_size > 0) {
            const ctx_store_inst = try writer.appendStore(ctx_ptr_inst.toRef(), site.ctx_ref);
            try out.append(gpa, ctx_store_inst);
        }
    } else {
        var init_call_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty;
        defer init_call_args.deinit(gpa);
        try init_call_args.appendSlice(gpa, &.{ctx_ptr_inst.toRef()});
        try init_call_args.appendSlice(gpa, site.init_args.items);
        const init_call_inst = try writer.appendCall(site.init_fn_ref, init_call_args.items);
        try out.append(gpa, init_call_inst);
    }
    return ctx_size;
}

/// The frame address in the two shapes the prologue needs: `*Frame` for the field pointers and
/// parameter stores, and a `*anyopaque`, which is the shape the lowered zfn's hidden frame parameter
/// holds and the one the erased first drive passes.
const SpawnFrame = struct {
    typed_ptr: Air.Inst.Index,
    erased_ptr: Air.Inst.Index,
    /// How many parameter slots the prologue wrote, so the coverage check is asked about exactly the
    /// slots this expansion filled instead of re-deriving them from the argument list.
    param_slot_count: usize,
};

/// Place the frame in the tail of the task allocation: its bytes, the program counter that makes the
/// first drive a resume at label 0, and every user argument.
///
/// The frame is trailing memory of the task allocation. The allocation carries the alignment of both
/// halves, but the frame starts at the task head's size, so a slot's address is only guaranteed
/// alignment when the frame's own alignment divides that offset -- which the decode arranged when it
/// padded the head up to the allocation alignment.
fn emitSpawnFrame(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    site: *const SpawnSite,
    task: Air.Inst.Index,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!SpawnFrame {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const usize_ty = Type.fromInterned(.usize_type);
    // A pointer used for byte arithmetic must be [*]u8 (.many): ptr_add on *u8 (.one) emits a
    // dual-index GEP as if "pointing at an array" (illegal); on .many it emits a single index.
    // slice_elem_ptr results are still *u8 (upstream shape).
    const bytes_ptr_ty_ref = Air.internedToRef((try pt.ptrType(.{
        .child = .u8_type,
        .flags = .{ .size = .many },
    })).toIntern());
    const anyopaque_ptr_ty_ref = Air.internedToRef((try pt.ptrType(.{ .child = .anyopaque_type })).toIntern());
    // The frame start offset: the drive layer derives this same value from the stored alignment, so
    // both agree by computing the same function rather than by sharing a stored offset.
    const frame_start_ref = Air.internedToRef((try pt.intValue(usize_ty, site.frame_start)).toIntern());
    const root_pc_ty = site.frame_ty.fieldType(FrameLayout.pc, zcu);
    const root_pc_zero = Air.internedToRef((try pt.intValue(root_pc_ty, 0)).toIntern());
    const task_bytes_inst = try writer.appendBitcast(bytes_ptr_ty_ref, task.toRef());
    try out.append(gpa, task_bytes_inst);
    const frame_bytes_inst = try writer.appendPtrAdd(
        bytes_ptr_ty_ref,
        task_bytes_inst.toRef(),
        frame_start_ref,
    );
    try out.append(gpa, frame_bytes_inst);
    const frame_erased_ptr_inst = try writer.appendBitcast(anyopaque_ptr_ty_ref, frame_bytes_inst.toRef());
    try out.append(gpa, frame_erased_ptr_inst);
    const frame_typed_ptr_inst = try writer.appendBitcast(
        Air.internedToRef((try TypeFacts.naturalPtrType(pt, site.frame_ty)).toIntern()),
        frame_erased_ptr_inst.toRef(),
    );
    try out.append(gpa, frame_typed_ptr_inst);
    const pc_ptr_inst = try writer.appendStructFieldPtr(
        Air.internedToRef((try TypeFacts.naturalPtrType(pt, root_pc_ty)).toIntern()),
        frame_typed_ptr_inst.toRef(),
        FrameLayout.pc,
    );
    const pc_store_inst = try writer.appendStore(pc_ptr_inst.toRef(), root_pc_zero);
    try out.appendSlice(gpa, &.{ pc_ptr_inst, pc_store_inst });
    const param_slot_count = try CallSite.appendUserParamStores(
        writer,
        pt,
        frame_typed_ptr_inst.toRef(),
        site.user_args.items,
        out,
        null,
    );
    return .{
        .typed_ptr = frame_typed_ptr_inst,
        .erased_ptr = frame_erased_ptr_inst,
        .param_slot_count = param_slot_count,
    };
}

/// Build the spawn's `params` argument: a per-site stack tuple carrying the `stack` parameters, or
/// the typed null when the callee has none. The tuple lives in a fresh ordinary stack `.alloc`
/// owned by this spawn site; it is written in the task prologue before the first drive and never
/// reused by another spawn site or by a host zfn's zcall storage.
fn emitSpawnParams(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    site: *const SpawnSite,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
    expansion_out: ?*Expansion,
) Zcu.SemaError!Air.Inst.Ref {
    if (site.stack_params_ty == .none) return TaskHead.nullParamsRef(pt);
    const gpa = pt.zcu.gpa;
    const tuple_ty = Type.fromInterned(site.stack_params_ty);
    const tuple_ptr_ty = try TypeFacts.naturalPtrType(pt, tuple_ty);
    const alloc_inst = try writer.appendAlloc(tuple_ptr_ty);
    try out.append(gpa, alloc_inst);
    if (expansion_out) |record| try record.stack_allocs.append(gpa, alloc_inst);
    const field_count = try CallSite.appendStackParamStores(
        writer,
        pt,
        alloc_inst.toRef(),
        tuple_ty,
        site.user_args.items,
        out,
        null,
    );
    FrameLayout.assertStackParamFieldsWritten(writer.sema, out.items, alloc_inst.toRef(), tuple_ty, field_count, "spawn");
    const const_anyopaque_ptr_ty = try TypeFacts.naturalConstPtrType(pt, Type.fromInterned(.anyopaque_type));
    const const_anyopaque_ptr_ty_ref = Air.internedToRef(const_anyopaque_ptr_ty.toIntern());
    const erased_ptr = try writer.appendBitcast(const_anyopaque_ptr_ty_ref, alloc_inst.toRef());
    try out.append(gpa, erased_ptr);
    const opt_const_anyopaque_ty = try pt.optionalType(const_anyopaque_ptr_ty.toIntern());
    const opt_const_anyopaque_ty_ref = Air.internedToRef(opt_const_anyopaque_ty.toIntern());
    const wrapped = try writer.appendWrapOptional(opt_const_anyopaque_ty_ref, erased_ptr.toRef());
    try out.append(gpa, wrapped);
    return wrapped.toRef();
}

/// Build the result operand the inner call is handed: the `state.done` payload for a result that
/// occupies bytes (`*UserRet` bitcast to `*anyopaque`, then wrapped optional, matching the hidden
/// parameter's type), or a typed null for a result with no runtime bits (`void` and every zero-width
/// type), which the callee never writes.
///
/// The null is typed rather than an untyped `.null_value`: an untyped null must not enter call
/// arguments directly (the LLVM lowerer's `.null` path explodes on it), while the normal path has
/// Sema coerce to a typed null at the call site.
fn emitSpawnResultOperand(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    site: *const SpawnSite,
    state_ptr_inst: Air.Inst.Index,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!Air.Inst.Ref {
    const gpa = pt.zcu.gpa;
    const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
    const anyopaque_ptr_ty_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern());
    const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
    const opt_anyopaque_ty_ref = Air.internedToRef(opt_anyopaque_ty.toIntern());
    if (!site.callee_result_ty.hasRuntimeBits(pt.zcu)) {
        return Air.internedToRef((try pt.nullValue(opt_anyopaque_ty)).toIntern());
    }
    const result_ptr_inst = try writer.appendStructFieldPtr(
        Air.internedToRef((try TypeFacts.naturalPtrType(pt, site.callee_result_ty)).toIntern()),
        state_ptr_inst.toRef(),
        TaskStateIndex.done,
    );
    try out.append(gpa, result_ptr_inst);
    const result_any_ptr = try writer.appendBitcast(anyopaque_ptr_ty_ref, result_ptr_inst.toRef());
    try out.append(gpa, result_any_ptr);
    const wrapped_optional = try writer.appendWrapOptional(opt_anyopaque_ty_ref, result_any_ptr.toRef());
    try out.append(gpa, wrapped_optional);
    return wrapped_optional.toRef();
}

/// The tags one spawn expansion appends: the task-head stores, the frame material, the first drive
/// and the state branch that reads its outcome, all built by `expandSpawnOne` and
/// `TaskHead.emitTerminalSequence` (including the void blocks and the empty-statement placeholder
/// the terminal sequence uses).
/// `FrameSignature.assertMatches` requires every instruction appended after the capture to be one of these,
/// which is what proves the published frame still fits: the frame is not rebuilt (a caller already
/// sized a task from it), and each tag kept out -- `.alloc` (local slot), a value-carrying
/// `.block`/`.loop`/`.dbg_inline_block` (container slot), `.z_yield` (resume slot), `.loop_switch_br`
/// (operand slot), `.ret_ptr` (result location), `.z_call` (call-site table) -- would ask for storage
/// the frame does not have. Adding a tag here is therefore a promise that it feeds no frame input,
/// and it is a maintenance face rather than a closed list: when a new expansion starts appending a
/// tag, add it here and let the frame-signature case go red first: no gate reads this table, so
/// the red case is the check.
/// Drive expansion runs before the snapshot, so the tags it alone appends (`load`, `intcast`, `add`,
/// `sub`, `bit_or`, `unreach`, `get_union_tag`) cannot land in the scanned range and stay out.
pub fn isExpansionInst(sema: *const Sema, inst: Air.Inst.Index) bool {
    return switch (AirView.tagOf(sema, inst)) {
        .struct_field_ptr,
        .store,
        .bitcast,
        .cmp_eq,
        .call,
        .wrap_optional,
        .set_union_tag,
        .ptr_add,
        .slice_elem_ptr,
        .cond_br,
        .br,
        .dbg_empty_stmt,
        // A spawn site's own stack tuple allocation. It carries no frame input: its lifetime is the
        // first drive and the frame proof checks every use stays in that segment.
        .alloc,
        => true,
        // The expansion's own control-flow containers are void: a value-carrying one would take a
        // frame slot, which is exactly the class this check exists to keep out.
        .block => InstView.dataAs(sema, inst, .ty_pl).ty.toType().toIntern() == .void_type,
        else => false,
    };
}

/// Prove the spawn prologue wrote every `@Task()` head field a reader can reach. The AIR verifier
/// proves operand definedness and dominance, but it sees instructions, not memory: a store's target
/// is opaque to it, so the head's coverage rested on an argument in prose (`entry`, `alloc_align`,
/// `alloc_size`, `state`, `canceling`). The fields are a property of the head layout the expansion
/// itself published, never of the shape of the user code, so a miss means the emitter disagrees with
/// its own layout -- panic rather than refuse, because a refusal would hide the broken prologue
/// behind the fallback lowering.
///
/// A union tag write counts like a store: the head's state field is written as a tag
/// (`set_union_tag`), not as a value.
fn assertSpawnHeadFieldsWritten(
    sema: *const Sema,
    prologue_insts: []const Air.Inst.Index,
    head_ptr: Air.Inst.Ref,
    fields: []const usize,
) void {
    for (fields) |field| {
        if (FrameLayout.findPrologueStoreTarget(sema, prologue_insts, head_ptr, field) == null) {
            abortCompilation("spawn prologue did not write @Task() head field {d}", .{field});
        }
    }
}
