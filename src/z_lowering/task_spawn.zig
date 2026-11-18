//! Resume, cancel and spawn expansion in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Resume, cancel and spawn expansion
// ==== Resume, cancel and spawn expansion ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirWriter = @import("./AirWriter.zig").AirWriter;
const CallArg = @import("./CallSite.zig").CallArg;
const DriveStatusIndex = @import("./common.zig").DriveStatusIndex;
const Failure = @import("./common.zig").Failure;
const FailureOr = @import("./common.zig").FailureOr;
const FrameLayout = @import("./FrameLayout.zig").FrameLayout;
const InstLoc = @import("./InstLoc.zig").InstLoc;
const TaskHead = @import("./common.zig").TaskHead;
const TaskHeadLayout = @import("./common.zig").TaskHeadLayout;
const TaskStateIndex = @import("./common.zig").TaskStateIndex;
const abiSizeOrFail = @import("./air_view.zig").abiSizeOrFail;
const abortCompilation = @import("./common.zig").abortCompilation;
const airViewOf = @import("./air_view.zig").airViewOf;
const appendUserParamStores = @import("./air_view.zig").appendUserParamStores;
const assertFramePrologueSlotsWritten = @import("./air_view.zig").assertFramePrologueSlotsWritten;
const assertLoweredAir = @import("./FrameLayout.zig").assertLoweredAir;
const assertSpawnHeadFieldsWritten = @import("./air_view.zig").assertSpawnHeadFieldsWritten;
const bodyContaining = @import("./InstLoc.zig").bodyContaining;
const dataOf = @import("./air_view.zig").dataOf;
const decodeDriveInputs = @import("./task_drive.zig").decodeDriveInputs;
const emitDriveSequence = @import("./task_drive.zig").emitDriveSequence;
const emitTerminalSequence = @import("./air_view.zig").emitTerminalSequence;
const enumFieldRef = @import("./air_view.zig").enumFieldRef;
const findNextExpansionInst = @import("./InstLoc.zig").findNextExpansionInst;
const locateInstBody = @import("./InstLoc.zig").locateInstBody;
const log = @import("./common.zig").log;
const naturalPtrType = @import("./EmittedBody.zig").naturalPtrType;
const replaceZInstWithNoOp = @import("./InstLoc.zig").replaceZInstWithNoOp;
const sameBody = @import("./InstLoc.zig").sameBody;
const setBlockBody = @import("./air_view.zig").setBlockBody;
const spliceAtLoc = @import("./InstLoc.zig").spliceAtLoc;
const tagOf = @import("./air_view.zig").tagOf;
const writeBodyAt = @import("./InstLoc.zig").writeBodyAt;
const z_hidden_param_count = @import("./common.zig").z_hidden_param_count;
/// Expand a single z_resume. A failure carries the refusing origin; the caller leaves the z
/// instruction unexpanded and preserves the baseline.
pub fn expandResumeOne(pt: Zcu.PerThread, sema: *Sema, z_inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
    const gpa = pt.zcu.gpa;
    const drive_inputs = switch (try decodeDriveInputs(pt, sema, z_inst)) {
        .ok => |inputs| inputs,
        .failure => |failure| return .{ .failure = failure },
    };
    var sequence = switch (try emitDriveSequence(pt, sema, &drive_inputs)) {
        .ok => |sequence| sequence,
        .failure => |failure| return .{ .failure = failure },
    };
    defer sequence.deinit(gpa);
    try spliceAtLoc(sema, drive_inputs.inst_loc, sequence.items);
    replaceZInstWithNoOp(sema, z_inst);
    return .{ .ok = {} };
}
/// Expand a single z_cancel (canceling set-bit + thin resume wrapper; already-set skips
/// driving). A failure carries the refusing origin; the caller leaves the z instruction unexpanded
/// and preserves the baseline. Outer native if (is_cancel? skip : set-bit + drive); drive all inside
/// the else arm, the main splice takes only [cancel_ptr, is_c, outer] (single home, yield-value
/// discipline). `.canceled` finale translation is left to the terminal sequence (a body returns
/// only yielded/done to its caller).
pub fn expandCancelOne(pt: Zcu.PerThread, sema: *Sema, z_inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
    const gpa = pt.zcu.gpa;
    const drive_inputs = switch (try decodeDriveInputs(pt, sema, z_inst)) {
        .ok => |inputs| inputs,
        .failure => |failure| return .{ .failure = failure },
    };
    // cancel flag bit (Task.canceling: bool).
    const bool_ty = Type.fromInterned(.bool_type);
    var writer = AirWriter{ .sema = sema };
    const cancel_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern()),
        drive_inputs.task_ref,
        TaskHeadLayout.canceling,
    );
    const is_canceling_inst = try writer.appendLoad(Air.internedToRef(bool_ty.toIntern()), cancel_ptr_inst.toRef());
    const store_true_inst = try writer.appendStore(cancel_ptr_inst.toRef(), .bool_true);
    var sequence = switch (try emitDriveSequence(pt, sema, &drive_inputs)) {
        .ok => |sequence| sequence,
        .failure => |failure| return .{ .failure = failure },
    };
    defer sequence.deinit(gpa);
    const outer_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type,
        .payload = 0,
    } } });
    const then_br_inst = try writer.appendBr(outer_block_inst, .void_value);
    // A cond_br arm is a body, so it has to end in a terminator even when the instructions before
    // it already leave in every path. This one belongs to the outer arm, whose last instruction is
    // the gate block; the gate keeps its own.
    const outer_else_br_inst = try writer.appendBr(outer_block_inst, .void_value);
    // Endpoint gate: the two finales are mutually exclusive, and a finished result must not be
    // re-judged, so a cancel that arrives
    // after the task retired leaves the task exactly as it is -- no flag, no drive. A suspended
    // task is driver-visible, so that is the one arm that sets the flag and drives; the transient
    // states are unreachable from a driver (the drive is synchronous, see emitDriveSequence) and
    // fall through to the drive guard, which reports them as the misuse they are.
    const state_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try naturalPtrType(pt, drive_inputs.state_union_ty)).toIntern()),
        drive_inputs.task_ref,
        TaskHeadLayout.state,
    );
    const state_value_inst = try writer.appendLoad(
        Air.internedToRef(drive_inputs.state_union_ty.toIntern()),
        state_ptr_inst.toRef(),
    );
    const state_tag_inst = try writer.appendInst(.{ .tag = .get_union_tag, .data = .{ .ty_op = .{
        .ty = Air.internedToRef(drive_inputs.state_tag_ty.toIntern()),
        .operand = state_value_inst.toRef(),
    } } });
    const is_done_inst = try writer.appendCmpEq(state_tag_inst.toRef(), try enumFieldRef(pt, drive_inputs.state_tag_ty, TaskStateIndex.done));
    const is_canceled_inst = try writer.appendCmpEq(state_tag_inst.toRef(), try enumFieldRef(pt, drive_inputs.state_tag_ty, TaskStateIndex.canceled));
    const is_terminal_inst = try writer.appendBoolOr(is_done_inst.toRef(), is_canceled_inst.toRef());
    const gate_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = .void_type,
        .payload = 0,
    } } });
    // Both gate arms break to the gate block itself, and the fall-through that follows it
    // (`outer_else_br_inst`) leaves the outer arm. A non-noreturn block must be a branch target or
    // liveness sees a block no `br` names.
    const gate_skip_br_inst = try writer.appendBr(gate_block_inst, .void_value);
    var gate_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer gate_arm.deinit(gpa);
    try gate_arm.append(gpa, store_true_inst);
    try gate_arm.appendSlice(gpa, sequence.items);
    try gate_arm.append(gpa, try writer.appendBr(gate_block_inst, .void_value));
    const gate_cond_inst = try writer.appendCondBr(is_terminal_inst.toRef(), &.{gate_skip_br_inst}, gate_arm.items);
    try setBlockBody(sema, gate_block_inst, &.{gate_cond_inst});
    var else_arm: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer else_arm.deinit(gpa);
    try else_arm.appendSlice(gpa, &.{
        state_ptr_inst,   state_value_inst, state_tag_inst,  is_done_inst,
        is_canceled_inst, is_terminal_inst, gate_block_inst, outer_else_br_inst,
    });
    const outer_cond_inst = try writer.appendCondBr(is_canceling_inst.toRef(), &.{then_br_inst}, else_arm.items);
    try setBlockBody(sema, outer_block_inst, &.{outer_cond_inst});
    var cancel_prefix: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer cancel_prefix.deinit(gpa);
    try cancel_prefix.appendSlice(gpa, &.{ cancel_ptr_inst, is_canceling_inst, outer_block_inst });
    try spliceAtLoc(sema, drive_inputs.inst_loc, cancel_prefix.items);
    replaceZInstWithNoOp(sema, z_inst);
    return .{ .ok = {} };
}
/// Expand the body's z_spawns one by one (alloc adjudication + head init + first call + state
/// branch). Each z instruction is independent: a step that fails leaves that instruction
/// unexpanded, and an unlowered z instruction is then named when the body fails (unlowered tag or
/// failure reason), never handed to the backend's unlowered backstop. The first refusal is the one
/// returned: a later refusal must not overwrite it.
/// A plain body runs this before its plan exists; a zfn body runs it from the emitter, after
/// publishing the frame its sites size themselves from.
pub fn expandSpawn(pt: Zcu.PerThread, sema: *Sema) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    var failed_expansions: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty;
    defer failed_expansions.deinit(gpa);
    var first_failure: ?Failure = null;
    while (true) {
        // The same tripwire the drive loop runs: each round rewrites the AIR and the next round's
        // search reads it, so a rewrite that left a body pointing outside itself is reported
        // instead of being walked.
        assertLoweredAir(sema);
        // Block-nested locating (recursive DFS; first expansion candidate wins).
        const target = findNextExpansionInst(sema, .spawn, &failed_expansions);
        const z_inst = target orelse break;
        switch (try expandSpawnOne(pt, sema, z_inst)) {
            .ok => {},
            .failure => |failure| {
                if (first_failure == null) first_failure = failure;
                try failed_expansions.put(gpa, z_inst, {});
            },
        }
    }
    if (first_failure) |failure| return .{ .failure = failure };
    return .{ .ok = {} };
}
/// Refuse a spawn z instruction, naming the origin in the debug log and returning the result type
/// the step owns. The origin is the only record of which step refused, so it stays the log key.
///
/// `limit` is the class switch, not just a payload: an allocation that does not fit the task
/// head's size or alignment field is the one kind of refusal a program can avoid, so its presence
/// is what makes the result `shape.spawn`; when it is absent the result is `.decode.spawn`. Every
/// other step here reads parts Sema emitted around the same z instruction -- the allocator join,
/// the inner `.call`, the hidden arguments -- and Sema builds all of them from the same node,
/// checking the callee, its arity and the argument tuple before it emits anything. A miss therefore
/// means the pass misread what it was handed, which no source change can remove. The caller keeps
/// the first failure, so a later refusal cannot overwrite the diagnostic.
inline fn spawnRefusal(
    comptime T: type,
    origin: []const u8,
    limit: ?Failure.Shape.SpawnLimit,
) FailureOr(T) {
    log.debug("spawn-refusal: {s}", .{origin});
    if (limit) |info| return .{ .failure = .{ .shape = .{ .spawn = info } } };
    return .{ .failure = .{ .internal = .{ .decode = .{ .spawn = origin } } } };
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
/// expansion decodes to `.failure` before any copy is made, so the refusal path allocates nothing.
pub const SpawnSite = struct {
    /// The z instruction's own type, `Eu = !*@Task()`: the rewritten value and the `*Task`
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
    /// The allocator try-unwrap join's success value (`[]u8`) and the payload of the `.call` that
    /// produced it: two of its hidden arguments are backfilled with the allocation shape once the
    /// frame is measured. This is `Air.ZSpawn.allocation` decoded, and the `alloc_*` prefix is the
    /// task head's own word for the shape (`alloc_align` is a field name `TaskHead.resolve` proves),
    /// so the family stays spelled the way the ABI spells it.
    alloc_ref: Air.Inst.Ref,
    alloc_call_payload: u32,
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
    /// Owned copies of the init arguments and of the user arguments, each paired with the callee's
    /// declared parameter type (see `CallArg`).
    init_args: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty,
    user_args: std.ArrayListUnmanaged(CallArg) = .empty,

    pub fn deinit(self: *SpawnSite, gpa: std.mem.Allocator) void {
        self.init_args.deinit(gpa);
        self.user_args.deinit(gpa);
    }

    /// Decode one `z_spawn` z instruction into a `FailureOr(SpawnSite)`. A `.failure` means the
    /// shape does not fit a spawn expansion; the refusing origin names itself in the log and the
    /// caller leaves the z instruction unexpanded, for the unlowered report.
    pub fn decode(pt: Zcu.PerThread, sema: *Sema, z_inst: Air.Inst.Index) Zcu.SemaError!FailureOr(SpawnSite) {
        const zcu = pt.zcu;
        const ip = &zcu.intern_pool;
        const view = airViewOf(sema);
        const z_inst_ty = dataOf(sema, z_inst).ty_pl.ty.toType();
        if (z_inst_ty.zigTypeTag(zcu) != .error_union) return spawnRefusal(SpawnSite, "z-inst-not-error-union", null);
        const task_ty = z_inst_ty.errorUnionPayload(zcu).childType(zcu);
        const spawn_extra = airViewOf(sema).extraData(Air.ZSpawn, dataOf(sema, z_inst).ty_pl.payload);
        const first_call = spawn_extra.data.first_call;
        const alloc_ref = spawn_extra.data.allocation;
        const ctx_ref = spawn_extra.data.ctx_value;
        const init_fn_ref = spawn_extra.data.init_fn;
        const init_args_len: usize = @intCast(spawn_extra.data.init_args_len);
        if (init_fn_ref == .none and init_args_len != 0) return spawnRefusal(SpawnSite, "init-args-without-init", null);
        const init_args: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[spawn_extra.end..][0..init_args_len]);
        // The first call's own `ty_pl`: it is the `.call` Sema left in the block flow, not a
        // wrapper z instruction; its callee and user arguments are the site's argument table.
        const inner_call_inst = first_call.toIndexAllowNone() orelse
            return spawnRefusal(SpawnSite, "first-call-ref-not-an-index", null);
        // inner .call: callee + user args (trailing 3 hidden slots backfilled later).
        if (tagOf(sema, inner_call_inst) != .call) return spawnRefusal(SpawnSite, "first-call-not-a-call", null);
        const inner_call_op = dataOf(sema, inner_call_inst).pl_op;
        const inner_call_payload = inner_call_op.payload;
        const arg_count: usize = @intCast(sema.air_extra.items[inner_call_payload]);
        if (arg_count < z_hidden_param_count) return spawnRefusal(SpawnSite, "hidden-args-missing", null);
        const inner_call_args: []const Air.Inst.Ref = @ptrCast(sema.air_extra.items[inner_call_payload + 1 ..][0..arg_count]);
        const user_arg_refs = inner_call_args[0 .. arg_count - z_hidden_param_count];
        const callee_value = (sema.resolveValue(inner_call_op.operand) catch
            return spawnRefusal(SpawnSite, "callee-unresolved", null)) orelse return spawnRefusal(SpawnSite, "callee-not-a-value", null);
        // The declared runtime parameter list the arguments fill. The callee is a function instance,
        // whose type holds runtime parameters only, so this length is exactly how many arguments a
        // call to it carries -- the same pairing `decodeCallSite` makes for `zcall`, and the same list
        // the callee's own body turns into `.arg` instructions.
        const callee_key = ip.indexToKey(callee_value.toIntern());
        if (callee_key != .func) return spawnRefusal(SpawnSite, "callee-not-a-function", null);
        const callee_func_ty = Type.fromInterned(callee_key.func.ty);
        const declared_param_count = (zcu.typeToFunc(callee_func_ty) orelse
            return spawnRefusal(SpawnSite, "callee-func-type-unavailable", null)).param_types.len;
        if (declared_param_count < z_hidden_param_count) return spawnRefusal(SpawnSite, "callee-param-count", null);
        if (declared_param_count - z_hidden_param_count != user_arg_refs.len) return spawnRefusal(SpawnSite, "user-arg-count", null);
        // A `.failure` here is a refusal the resolver already named in its log.
        const frame_ty = switch (try resolveChildFrameType(pt, callee_value.toIntern())) {
            .ok => |frame_ty| frame_ty,
            .failure => |failure| return .{ .failure = failure },
        };
        // The callee's user return type is registered by its body analysis, which the frame
        // resolution above has just ensured; read it after that ensure, under the registry's own
        // lock. Sema checked the same value against the spawn Result when it built the site, so a
        // miss here is an internal read failure, not a user shape.
        const callee_result_ty = blk: {
            const user_ret = zcu.zUserRetTypeOf(callee_value.toIntern()) orelse
                return spawnRefusal(SpawnSite, "callee-user-ret-unresolved", null);
            break :blk Type.fromInterned(user_ret);
        };
        // Measure the task head (Task + state union; resolveFields failure propagates; a broken
        // head = a systemic error reported loudly).
        try task_ty.resolveFields(pt);
        const head_size = try abiSizeOrFail(pt, .spawn_head, task_ty);
        const frame_size = try abiSizeOrFail(pt, .spawn_frame, frame_ty);
        // One allocation holds the task head and the frame that trails it, and the head is reached
        // through a `*Task` that claims the task's natural alignment, so the allocation is requested
        // with the alignment both halves need. Neither half dominates: a task head aligns to its
        // `entry` pointer (8) while a vector parameter or a promoted vector local in the frame asks
        // for 16 or more.
        const head_align = task_ty.abiAlignment(zcu).toByteUnits() orelse return spawnRefusal(SpawnSite, "head-align-unresolved", null);
        const frame_align = frame_ty.abiAlignment(zcu).toByteUnits() orelse return spawnRefusal(SpawnSite, "frame-align-unresolved", null);
        const alloc_align: u64 = @max(head_align, frame_align);
        // The head stores the alignment in u16 bytes; A is a power of two, so 32768 is the last
        // representable value. Refuse above it here, before the frame offset is derived and before
        // the head store would need an @intCast. A larger alignment is a property of the user's
        // frame, not a malformed part, so it is a shape refusal like a too-large allocation.
        if (alloc_align > TaskHeadLayout.max_alloc_align) {
            return spawnRefusal(SpawnSite, "alignment-too-large", .{ .alignment_too_large = .{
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
            return spawnRefusal(SpawnSite, "frame-too-large", .{ .frame_too_large = .{
                .allocation_size = allocation_size,
                .frame_size = frame_size,
                .max_size = @as(u64, std.math.maxInt(u32)),
            } });
        }
        const head = try TaskHead.resolve(pt, task_ty);
        // alloc shape: Sema allocator try-unwrap join (unwrap_errunion_payload of a helper .call
        // with exactly 3 args; success value is []u8). The OOM error path lives in Sema's err
        // arm; the pass consumes only the success value.
        const alloc_inst = alloc_ref.toIndexAllowNone() orelse return spawnRefusal(SpawnSite, "alloc-ref-not-an-index", null);
        if (tagOf(sema, alloc_inst) != .unwrap_errunion_payload) return spawnRefusal(SpawnSite, "alloc-not-unwrapped", null);
        const alloc_call_ref = dataOf(sema, alloc_inst).ty_op.operand;
        const alloc_call_inst = alloc_call_ref.toIndexAllowNone() orelse return spawnRefusal(SpawnSite, "alloc-call-ref-not-an-index", null);
        if (tagOf(sema, alloc_call_inst) != .call) return spawnRefusal(SpawnSite, "alloc-call-not-a-call", null);
        const alloc_call_payload = dataOf(sema, alloc_call_inst).pl_op.payload;
        if (sema.air_extra.items[alloc_call_payload] != 3) return spawnRefusal(SpawnSite, "alloc-call-arg-count", null);
        // try success values must not be error unions (helper signature fixed at EU![]u8,
        // success values always []u8).
        if (view.typeOf(alloc_ref, ip).zigTypeTag(zcu) == .error_union) return spawnRefusal(SpawnSite, "alloc-type-still-error-union", null);
        // Locate (all must hit in the same body with alloc < first call < z instruction;
        // block-nested owners consistent).
        const alloc_loc = locateInstBody(sema, alloc_inst) orelse return spawnRefusal(SpawnSite, "alloc-not-located", null);
        const inner_loc = locateInstBody(sema, inner_call_inst) orelse return spawnRefusal(SpawnSite, "inner-not-located", null);
        const inst_loc = locateInstBody(sema, z_inst) orelse return spawnRefusal(SpawnSite, "z-inst-not-located", null);
        if (!sameBody(alloc_loc, inner_loc) or !sameBody(inner_loc, inst_loc)) {
            return spawnRefusal(SpawnSite, "parts-in-different-bodies", null);
        }
        const alloc_pos = alloc_loc.pos;
        const first_call_pos = inner_loc.pos;
        const z_inst_pos = inst_loc.pos;
        if (!(alloc_pos < first_call_pos and first_call_pos < z_inst_pos)) {
            return spawnRefusal(SpawnSite, "parts-out-of-order", null);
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
        for (user_arg_refs) |user_arg| {
            const user_arg_inst = user_arg.toIndexAllowNone() orelse continue; // comptime ref: no position
            const user_arg_loc = locateInstBody(sema, user_arg_inst) orelse return spawnRefusal(SpawnSite, "user-arg-not-located", null);
            if (!sameBody(user_arg_loc, inst_loc)) continue;
            if (user_arg_loc.pos > task_init_pos) task_init_pos = user_arg_loc.pos;
        }
        if (task_init_pos >= first_call_pos) return spawnRefusal(SpawnSite, "init-call-after-callee", null); // the prologue must stay ahead of the call
        // -- copies: the only allocations below, so every refusal above left nothing behind --
        var site = SpawnSite{
            .error_union_ty = z_inst_ty,
            .task_ty = task_ty,
            .frame_ty = frame_ty,
            .callee_result_ty = callee_result_ty,
            .state_union_ty = head.state_union_ty,
            .state_tag_ty = head.state_tag_ty,
            .alloc_ref = alloc_ref,
            .alloc_call_payload = alloc_call_payload,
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
        errdefer site.deinit(zcu.gpa);
        try site.init_args.appendSlice(zcu.gpa, init_args);
        try site.user_args.ensureTotalCapacity(zcu.gpa, @intCast(user_arg_refs.len));
        // The declared parameter slice is fetched here, after the last intern-pool growth above: it
        // points into the pool's extra array, so it must not be held across the calls in between.
        // The same read succeeded before the copies above; a miss now is still a failed read of the
        // callee, so it leaves through the failure channel like the earlier one. `.failure` returns
        // do not run `errdefer`, so the site has to be released here before the refusal is built.
        const callee_func = zcu.typeToFunc(callee_func_ty) orelse {
            site.deinit(zcu.gpa);
            return spawnRefusal(SpawnSite, "callee-func-type-unavailable", null);
        };
        const declared_params = callee_func.param_types.get(ip);
        for (user_arg_refs, declared_params[0..user_arg_refs.len]) |user_arg, param_ty| {
            site.user_args.appendAssumeCapacity(.{ .ref = user_arg, .param_ty = Type.fromInterned(param_ty) });
        }
        return .{ .ok = site };
    }
};
/// Resolve the frame type a spawn target published. The table is keyed by function instance only:
/// a frame depends on the instance's parameters (`byLen(N = 0)` and `byLen(N = 4)` differ), so a
/// template-level answer could only hold the last instance that published and would be wrong for
/// every other one. `zfn_user_ret_types` and `zfn_task_types` keep their template key because their
/// answer is the same for every instance. A miss means the callee has not been
/// lowered yet, so it is analyzed through the normal path and the table is read again.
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
pub fn resolveChildFrameType(pt: Zcu.PerThread, callee: InternPool.Index) Zcu.SemaError!FailureOr(Type) {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    if (zcu.zfn_frame_types.get(callee)) |frame_ty| return .{ .ok = Type.fromInterned(frame_ty) };
    // Sema refuses a spawn target that is not a function value, and the call-site decoder guards the
    // same unpack; keeping the guard local means a future non-function callee is refused instead of
    // reading the wrong union field.
    const callee_key = ip.indexToKey(callee);
    if (callee_key != .func) return spawnRefusal(Type, "callee-not-a-function", null);
    zcu.comp.mutex.unlock();
    pt.ensureFuncBodyUpToDate(callee) catch {
        // The wait returns with the mutex free on every return path, so the function's own release still has
        // to find it held.
        zcu.comp.mutex.lock();
        return spawnRefusal(Type, "callee-body-unavailable", null);
    };
    // The wait returns with the mutex free (its own contract), so the tables are read again under the
    // lock.
    zcu.comp.mutex.lock();
    if (zcu.zfn_frame_types.get(callee)) |frame_ty| return .{ .ok = Type.fromInterned(frame_ty) };
    return spawnRefusal(Type, "child-frame-not-registered", null);
}
/// Expand a single z_spawn: build the task head, the frame's parameters and the first drive
/// from what `SpawnSite.decode` read, then splice both chunks into the body that owns the
/// z instruction. `.ok` on success; `.failure` carries the refusing origin and cause (the caller
/// leaves the z instruction unexpanded, and unlowered z instructions preserve the baseline). The
/// split is by data boundary:
/// decode reads and copies, the emit half appends (so its reads re-fetch by index, and its
/// writes go by index).
pub fn expandSpawnOne(pt: Zcu.PerThread, sema: *Sema, z_inst: Air.Inst.Index) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    // Decode is read-only; everything the emit half still needs was either copied by
    // `SpawnSite.decode` (the three argument lists) or is re-read by index, because every append
    // below may reallocate `air_extra`.
    var site = switch (try SpawnSite.decode(pt, sema, z_inst)) {
        .ok => |site| site,
        .failure => |failure| return .{ .failure = failure },
    };
    defer site.deinit(gpa);
    // -- emit time (appends; re-fetch reads, index writes) --
    var writer = AirWriter{ .sema = sema };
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
        assertFramePrologueSlotsWritten(sema, task_init_insts.items, frame.typed_ptr.toRef(), site.frame_ty, frame.param_slot_count, "spawn");
    }
    // The result operand goes after the coverage check, which reads the prologue as the head, the
    // ctx field and the frame leave it.
    const result_ref = try emitSpawnResultOperand(&writer, pt, &site, head.state_ptr_inst, &task_init_insts);
    // Backfill hidden slots (write by index; extra reallocation never affects indices).
    {
        const usize_ty = Type.fromInterned(.usize_type);
        const total_ref = Air.internedToRef((try pt.intValue(
            usize_ty,
            site.frame_start + site.frame_size,
        )).toIntern());
        const extra_items = sema.air_extra.items;
        extra_items[site.alloc_call_payload + 2] = @intFromEnum(total_ref);
        // The alignment the allocation must satisfy (see `SpawnSite.alloc_align`), backfilled into
        // the Sema placeholder like the total.
        const alloc_align_ref = Air.internedToRef((try pt.intValue(usize_ty, site.alloc_align)).toIntern());
        extra_items[site.alloc_call_payload + 3] = @intFromEnum(alloc_align_ref);
    }
    // The first drive is the erased entry call, not the carrier Sema left in the block flow: the
    // carrier only supplied the callee and the user arguments the frame stores above consumed. Its
    // body position is reused below, so the call still runs after every argument store and before
    // the state branch; the entry bitcast comes from the head, which keeps the call direct. The
    // argument list is the ABI's triple (task, child frame, result); `TaskHead.resolve` proves the
    // cardinality against the entry signature.
    const erased_call_inst = try writer.appendCall(head.entry_val_inst.toRef(), &.{
        head.task_inst.toRef(),
        frame.erased_ptr.toRef(),
        result_ref,
    });
    // First-call state branch, inserted after the erased first call; the drive result is read in place.
    // Sema native-if isomorphic: outer block + dual-arm br. Arms always end with br
    // (structural requirement: block arms must converge with a terminator, br carrying the block
    // result; writing the task value through `ret` is the counterexample).
    const drive_status_ty = blk: {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        if (zcu.z_drive_status_ty == .none) return spawnRefusal(void, "drive-status-type-missing", null);
        break :blk Type.fromInterned(zcu.z_drive_status_ty);
    };
    const drive_yielded_ref = try enumFieldRef(pt, drive_status_ty, DriveStatusIndex.yielded);
    const drive_status_ref: Air.Inst.Ref = erased_call_inst.toRef();
    const is_yielded_inst = try writer.appendCmpEq(drive_status_ref, drive_yielded_ref);
    try state_branch_insts.append(gpa, is_yielded_inst);
    const outer_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef(.void_type),
        .payload = 0,
    } } });
    try state_branch_insts.append(gpa, outer_block_inst);
    try emitTerminalSequence(sema, pt, &writer, site.state_tag_ty, .{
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
    var owner_scan = bodyContaining(sema, site.spawn_inst_loc).cursor();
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
    try writeBodyAt(sema, site.spawn_inst_loc, new_body.items);
    {
        const live_tags = sema.air_instructions.items(.tag);
        const live_datas = sema.air_instructions.items(.data);
        live_tags[@intFromEnum(z_inst)] = .wrap_errunion_payload;
        const spawn_eu_ty_ref = Air.internedToRef(site.error_union_ty.toIntern());
        live_datas[@intFromEnum(z_inst)] = .{ .ty_op = .{
            .ty = spawn_eu_ty_ref,
            .operand = head.task_inst.toRef(),
        } };
    }
    return .{ .ok = {} };
}
/// The task head the spawn expansion builds: the `*Task` every head field hangs off, and its state
/// field pointer, which the first-call branch and the result slot both read back, and the erased
/// entry bitcast stored in the head, which the first drive calls through directly.
pub const SpawnHead = struct {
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
pub fn emitSpawnHead(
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
    const bool_ty = Type.fromInterned(.bool_type);
    const u8_ptr_ty_ref = Air.internedToRef((try pt.singleMutPtrType(u8_ty)).toIntern());
    const u16_ptr_ty_ref = Air.internedToRef((try pt.singleMutPtrType(u16_ty)).toIntern());
    const u32_ptr_ty_ref = Air.internedToRef((try pt.singleMutPtrType(u32_ty)).toIntern());
    const bool_ptr_ty_ref = Air.internedToRef((try pt.singleMutPtrType(bool_ty)).toIntern());
    const state_ptr_ty_ref = Air.internedToRef((try pt.singleMutPtrType(site.state_union_ty)).toIntern());
    const task_ptr_ty_ref = Air.internedToRef(site.error_union_ty.errorUnionPayload(zcu).toIntern());
    const spawning_tag = try enumFieldRef(pt, site.state_tag_ty, TaskStateIndex.spawning);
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
    const cancel_ptr_inst = try writer.appendFieldPtr(bool_ptr_ty_ref, task_inst.toRef(), TaskHeadLayout.canceling);
    const cancel_store_inst = try writer.appendStore(cancel_ptr_inst.toRef(), .bool_false);
    try out.appendSlice(gpa, &.{ cancel_ptr_inst, cancel_store_inst });
    const state_ptr_inst = try writer.appendFieldPtr(state_ptr_ty_ref, task_inst.toRef(), TaskHeadLayout.state);
    const spawning_state_inst = try writer.appendSetUnionTag(state_ptr_inst.toRef(), spawning_tag);
    try out.appendSlice(gpa, &.{ state_ptr_inst, spawning_state_inst });
    // Drive entry: erase the lowered zfn address into the task head. The drive build (`@resume` and
    // `@cancel`) loads it and calls through it, so a driver needs no spawn chain in scope (a task's
    // data pointer does not name its zfn, and the same `@Task()` type is shared by every zfn of
    // the same signature). Type and field offset come from the task type itself, so the layout stays
    // defined in one place.
    const entry_ty = site.task_ty.fieldType(TaskHeadLayout.entry, zcu);
    const entry_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(entry_ty)).toIntern()),
        task_inst.toRef(),
        TaskHeadLayout.entry,
    );
    const entry_val_inst = try writer.appendBitcast(
        Air.internedToRef(entry_ty.toIntern()),
        dataOf(sema, site.inner_call_inst).pl_op.operand,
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
    const alloc_align_ptr_inst = try writer.appendFieldPtr(
        u16_ptr_ty_ref,
        task_inst.toRef(),
        TaskHeadLayout.alloc_align,
    );
    const alloc_align_store_inst = try writer.appendStore(alloc_align_ptr_inst.toRef(), alloc_align_u16_ref);
    try out.appendSlice(gpa, &.{ alloc_align_ptr_inst, alloc_align_store_inst });
    const alloc_size_ptr_inst = try writer.appendFieldPtr(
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
pub fn emitSpawnCtx(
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
    if (zcu.z_validated_ctx_ty != ctx_ty.toIntern()) {
        abortCompilation("spawn head built from a context type Sema never validated", .{});
    }
    const ctx_size = try abiSizeOrFail(pt, .spawn_ctx, ctx_ty);
    const ctx_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try naturalPtrType(pt, ctx_ty)).toIntern()),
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
pub const SpawnFrame = struct {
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
pub fn emitSpawnFrame(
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
    const child_pc_ty = site.frame_ty.fieldType(FrameLayout.pc, zcu);
    const child_pc_zero = Air.internedToRef((try pt.intValue(child_pc_ty, 0)).toIntern());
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
        Air.internedToRef((try pt.singleMutPtrType(site.frame_ty)).toIntern()),
        frame_erased_ptr_inst.toRef(),
    );
    try out.append(gpa, frame_typed_ptr_inst);
    const pc_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try naturalPtrType(pt, child_pc_ty)).toIntern()),
        frame_typed_ptr_inst.toRef(),
        FrameLayout.pc,
    );
    const pc_store_inst = try writer.appendStore(pc_ptr_inst.toRef(), child_pc_zero);
    try out.appendSlice(gpa, &.{ pc_ptr_inst, pc_store_inst });
    const param_slot_count = try appendUserParamStores(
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
/// Build the result operand the inner call is handed: the `state.done` payload for a result that
/// occupies bytes (`*UserRet` bitcast to `*anyopaque`, then wrapped optional, matching the hidden
/// parameter's type), or a typed null for a result with no runtime bits (`void` and every zero-width
/// type), which the callee never writes.
///
/// The null is typed rather than an untyped `.null_value`: an untyped null must not enter call
/// arguments directly (the LLVM lowerer's `.null` path explodes on it), while the normal path has
/// Sema coerce to a typed null at the call site.
pub fn emitSpawnResultOperand(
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
    const result_ptr_inst = try writer.appendFieldPtr(
        Air.internedToRef((try pt.singleMutPtrType(site.callee_result_ty)).toIntern()),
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
/// and the state branch that reads its outcome, all built by `expandSpawnOne` and `emitDriveSequence`
/// (including the void blocks and the empty-statement placeholder the terminal sequence uses).
/// `FrameSignature.assertMatches` requires every instruction appended after the capture to be one of these,
/// which is what proves the published frame still fits: the frame is not rebuilt (a caller already
/// sized a task from it), and each tag kept out -- `.alloc` (local slot), a value-carrying
/// `.block`/`.loop`/`.dbg_inline_block` (container slot), `.z_yield` (resume slot), `.loop_switch_br`
/// (operand slot), `.ret_ptr` (result location), `.z_call` (call-site table) -- would ask for storage
/// the frame does not have. Adding a tag here is therefore a promise that it feeds no frame input.
pub fn isSpawnExpansionInst(sema: *const Sema, inst: Air.Inst.Index) bool {
    return switch (tagOf(sema, inst)) {
        .struct_field_ptr, .store, .load, .bitcast, .intcast, .cmp_eq, .call, .wrap_optional, .set_union_tag, .get_union_tag, .ptr_add, .slice_elem_ptr, .add, .sub, .bit_or, .cond_br, .br, .unreach, .dbg_empty_stmt => true,
        // The expansion's own control-flow containers are void: a value-carrying one would take a
        // frame slot, which is exactly the class this check exists to keep out.
        .block => dataOf(sema, inst).ty_pl.ty.toType().toIntern() == .void_type,
        else => false,
    };
}
