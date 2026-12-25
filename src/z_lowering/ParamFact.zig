//! The parameter-fact record for one zfn instance in the lowering pass.
//!
//! `ParamFact` holds what lowering learns about one zfn instance's declared runtime user
//! parameters: their `ZFnParamFact.PassingMode` values (`none`, `stack`, `frame`), the parallel
//! `.arg` entries that map instructions to stack fields and frame slots, and the `StackParams`
//! tuple type for the `stack` parameters. The body pipeline builds the record after emission
//! analysis and publishes it through `Zcu.zfn_param_facts` beside the frame type.
//!
//! Classification consults the emission order's users index and the suspension graph; a read
//! the graph cannot place fails closed into the frame.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const AirView = @import("./AirView.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const ZFnAbi = @import("./ZFnAbi.zig");
const TypeFacts = @import("./TypeFacts.zig");
const ZFnParamFact = Zcu.ZFnParamFact;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;
const log = FailureChannel.log;

/// The parameter facts for one zfn instance. `passing_modes` is owned locally until `publishLocked`
/// transfers it to the Zcu table; `entries` always stays local and is released by the body pipeline.
const ParamFact = @This();

passing_modes: []ZFnParamFact.PassingMode = &.{},
entries: []Entry = &.{},
stack_params_ty: InternPool.Index = .empty_tuple_type,
owns_passing_modes: bool = true,

/// One multi-valued parameter's entry, parallel to the callee's `.arg` sequence. `passing_mode`
/// is the non-`none` mode (`frame` or `stack`); `stack_field` is the field index inside
/// `StackParams` for a `stack` parameter and `frame_slot` is the slot index inside `frame.params`
/// for a `frame` parameter. The other field is null.
const Entry = struct {
    arg_inst: Air.Inst.Index,
    passing_mode: ZFnParamFact.PassingMode,
    stack_field: ?u32 = null,
    frame_slot: ?u32 = null,

    /// The `frame.params` field index of a `frame` entry; only valid when `passing_mode == .frame`.
    fn frameField(self: Entry) u32 {
        return FrameLayout.paramSlotFieldAt(requirePresent(self.frame_slot, "a frame parameter without a slot: inst={d}", .{@intFromEnum(self.arg_inst)}));
    }
};

/// Build the parameter fact record for one zfn instance. The declared runtime user parameter types
/// are read from `func_index`'s function type with the hidden ABI tail removed; `user_param_insts`
/// is the body's `.arg` sequence for the multi-valued parameters in declaration order.
pub fn init(
    pt: Zcu.PerThread,
    sema: *Sema,
    func_index: InternPool.Index,
    user_param_insts: []const Air.Inst.Index,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
) Zcu.SemaError!ParamFact {
    const gpa = pt.zcu.gpa;
    const ip = &pt.zcu.intern_pool;
    const user_param_types = declaredUserParamTypes(pt.zcu, func_index);
    // Register the release before any fallible allocation; every field starts in its empty state.
    var fact: ParamFact = .{};
    errdefer fact.deinit(gpa);
    fact.passing_modes = try gpa.alloc(ZFnParamFact.PassingMode, user_param_types.len);
    fact.entries = try gpa.alloc(Entry, user_param_insts.len);
    var stack_types: std.ArrayListUnmanaged(InternPool.Index) = .empty;
    defer stack_types.deinit(gpa);
    var arg_cursor: usize = 0;
    var frame_slot: u32 = 0;
    var stack_field: u32 = 0;
    for (user_param_types, 0..) |param_ty_idx, decl_idx| {
        const param_ty = Type.fromInterned(param_ty_idx);
        if (!try TypeFacts.paramNeedsSlot(sema, param_ty)) {
            fact.passing_modes[decl_idx] = .none;
            continue;
        }
        alwaysAssert(
            arg_cursor < user_param_insts.len,
            "zfn body {d} has fewer .arg instructions than multi-valued parameters: arg_cursor={d} args={d}",
            .{ @intFromEnum(func_index), arg_cursor, user_param_insts.len },
        );
        const arg_inst = user_param_insts[arg_cursor];
        const crossing = argCrossesSuspend(emission_order, graph, arg_inst);
        log.debug("param-crossing: func={d} def={d} crossing={s} passing={s}", .{
            @intFromEnum(func_index),
            @intFromEnum(arg_inst),
            if (crossing) "crossed" else "none",
            if (crossing) "frame" else "stack",
        });
        const passing_mode: ZFnParamFact.PassingMode = if (crossing) .frame else .stack;
        fact.passing_modes[decl_idx] = passing_mode;
        fact.entries[arg_cursor] = switch (passing_mode) {
            .frame => blk: {
                const slot = frame_slot;
                frame_slot += 1;
                break :blk .{ .arg_inst = arg_inst, .passing_mode = .frame, .frame_slot = slot };
            },
            .stack => blk: {
                const field = stack_field;
                stack_field += 1;
                try stack_types.append(gpa, param_ty_idx);
                break :blk .{ .arg_inst = arg_inst, .passing_mode = .stack, .stack_field = field };
            },
            .none => abortCompilation("a single-valued parameter reached a passing entry", .{}),
        };
        arg_cursor += 1;
    }
    alwaysAssert(arg_cursor == user_param_insts.len, "zfn body {d} has extra .arg instructions beyond its declared parameters", .{
        @intFromEnum(func_index),
    });
    // An empty type/value pair interns as the canonical `.empty_tuple_type`, so every published
    // record names a tuple whether or not the zfn has stack parameters.
    const values = try gpa.alloc(InternPool.Index, stack_types.items.len);
    defer gpa.free(values);
    @memset(values, .none);
    fact.stack_params_ty = try ip.getTupleType(gpa, pt.tid, .{
        .types = stack_types.items,
        .values = values,
    });
    var declared_stack_count: u32 = 0;
    for (fact.passing_modes) |mode| {
        switch (mode) {
            .stack => declared_stack_count += 1,
            .none, .frame => {},
        }
    }
    const tuple_field_count: u32 = switch (ip.indexToKey(fact.stack_params_ty)) {
        .tuple_type => |tuple| tuple.types.len,
        else => abortCompilation("zfn body {d} StackParams type is not a tuple: ty={d}", .{
            @intFromEnum(func_index), @intFromEnum(fact.stack_params_ty),
        }),
    };
    alwaysAssert(
        tuple_field_count == stack_field and
            stack_field == declared_stack_count and
            (fact.stack_params_ty == .empty_tuple_type) == (stack_field == 0),
        "zfn body {d} StackParams tuple disagrees with stack parameters: tuple={d} tuple_fields={d} stack_fields={d} declared_stack={d}",
        .{ @intFromEnum(func_index), @intFromEnum(fact.stack_params_ty), tuple_field_count, stack_field, declared_stack_count },
    );
    return fact;
}

pub fn deinit(self: *ParamFact, gpa: std.mem.Allocator) void {
    if (self.owns_passing_modes) gpa.free(self.passing_modes);
    gpa.free(self.entries);
    self.* = .{};
}

/// Insert this record into `zcu.zfn_param_facts` and transfer ownership of `passing_modes` to
/// the table. The caller holds `zcu.comp.mutex`; on allocation failure the record keeps
/// ownership, so `deinit` still releases the slice.
pub fn publishLocked(self: *ParamFact, zcu: *Zcu, func_index: InternPool.Index) std.mem.Allocator.Error!void {
    try zcu.putZFnParamFactLocked(func_index, .{
        .passing_modes = self.passing_modes,
        .stack_params_ty = self.stack_params_ty,
    });
    self.owns_passing_modes = false;
    self.passing_modes = &.{};
}

/// The `StackParams` tuple type for this record; the canonical empty tuple when it has no
/// `stack` parameter.
pub fn stackParamsType(self: *const ParamFact) Type {
    return Type.fromInterned(self.stack_params_ty);
}

/// One frame-passed parameter's slot request, in declaration order.
const FrameParamRequest = struct {
    arg_inst: Air.Inst.Index,
    frame_slot: u32,
};

/// Iterate the `frame` entries of `entries` in declaration order, exposing only the slot request
/// fields layout needs. `ParamFact.init` already validated that no entry carries `.none`.
const FrameParamRequestIterator = struct {
    fact: *const ParamFact,
    index: usize = 0,

    pub fn next(self: *FrameParamRequestIterator) ?FrameParamRequest {
        while (self.index < self.fact.entries.len) {
            const entry = self.fact.entries[self.index];
            self.index += 1;
            if (entry.passing_mode != .frame) continue;
            return .{
                .arg_inst = entry.arg_inst,
                .frame_slot = requirePresent(entry.frame_slot, "a frame parameter without a slot: inst={d}", .{
                    @intFromEnum(entry.arg_inst),
                }),
            };
        }
        return null;
    }
};

/// Iterate this body's frame-passed parameter slot requests in declaration order.
pub fn frameParamRequests(self: *const ParamFact) FrameParamRequestIterator {
    return .{ .fact = self };
}

/// Prove this body's `.arg` sequence is its declared user parameter list with the single-valued
/// parameters removed, in declaration order and with their types. `Storage` builds the frame's
/// parameter section from the `.arg` sequence, every site addresses it by slot position, and the
/// sites decide which arguments get a slot with `paramNeedsSlot` -- so the sequence and the
/// declaration have to agree. When they do not, the sites and the callee are counting different
/// parameters, and the mismatch surfaces as a wrong slot, a store past the frame, or a garbage
/// parameter -- silently, because each individual write is well-typed. An internal invariant, hence
/// panic instead of refusing: no user shape makes it false.
pub fn assertArgSequence(
    pt: Zcu.PerThread,
    sema: *Sema,
    func_index: InternPool.Index,
    arg_insts: []const Air.Inst.Index,
) Zcu.SemaError!void {
    const user_param_types = declaredUserParamTypes(pt.zcu, func_index);
    var slot_pos: usize = 0;
    for (user_param_types) |param_ty| {
        if (!try TypeFacts.paramNeedsSlot(sema, Type.fromInterned(param_ty))) continue;
        if (slot_pos >= arg_insts.len) {
            abortCompilation("zfn body {d} has no slot for declared parameter {d}", .{
                @intFromEnum(func_index), slot_pos,
            });
        }
        const arg_ty = AirView.typeOfIndex(sema, arg_insts[slot_pos]);
        if (arg_ty.toIntern() != param_ty) {
            abortCompilation("zfn body {d} parameter slot {d} holds type {d}, declared {d}", .{
                @intFromEnum(func_index), slot_pos, @intFromEnum(arg_ty.toIntern()), @intFromEnum(param_ty),
            });
        }
        slot_pos += 1;
    }
    if (slot_pos != arg_insts.len) {
        abortCompilation("zfn body {d} has {d} parameter slots, declared {d}", .{
            @intFromEnum(func_index), arg_insts.len, slot_pos,
        });
    }
}

/// The declared runtime user parameter types of one zfn, with the hidden ABI tail removed.
fn declaredUserParamTypes(zcu: *Zcu, func_index: InternPool.Index) []const InternPool.Index {
    const ip = &zcu.intern_pool;
    const fn_ty = Type.fromInterned(zcu.funcInfo(func_index).ty);
    const fn_info = zcu.typeToFunc(fn_ty) orelse
        abortCompilation("zfn body {d} has no function type", .{@intFromEnum(func_index)});
    const all_params = fn_info.param_types.get(ip);
    if (all_params.len < ZFnAbi.z_hidden_param_count) {
        abortCompilation("zfn body {d} declares fewer parameters than the hidden ABI tail", .{
            @intFromEnum(func_index),
        });
    }
    return all_params[0 .. all_params.len - ZFnAbi.z_hidden_param_count];
}

/// Whether any emitted reader of `arg_inst` is separated from it by a suspension. The reader
/// predicate is `InstView.isEmittedRead`, the same one `SlotLoads.collectEmittedReaders` asks.
/// `crossesSuspend` counts `unknown` as a crossing, so an unmodeled read lands in the frame.
fn argCrossesSuspend(
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    arg_inst: Air.Inst.Index,
) bool {
    var readers = emission_order.readersOf(arg_inst);
    while (readers.next()) |user| {
        if (graph.crossesSuspend(&emission_order.pos_of, arg_inst, user)) return true;
    }
    return false;
}
