//! Parameter passing decisions in the lowering pass.
//!
//! Classifies every declared runtime user parameter of a zfn instance into the three passing paths
//! `Zcu.ParamPassing` names, and publishes the decision beside the frame type. `stack` parameters
//! are packed into the callee's `StackParams` tuple passed through the hidden `params` pointer;
//! `frame` parameters keep a slot in `frame.params`; `none` parameters are single-valued and have
//! no `.arg` at all. The decision reads the emission order's users index and the suspension graph,
//! so a read the graph cannot place fails closed into the frame.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const TypeFacts = @import("./TypeFacts.zig");
const ParamPassing = Zcu.ParamPassing;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;
const log = FailureChannel.log;

/// One multi-valued parameter's decision, parallel to the callee's `.arg` sequence. `stack_field`
/// is the field index inside `StackParams` for a `stack` parameter; `frame_slot` is the slot index
/// inside `frame.params` for a `frame` parameter. The other field is null.
pub const Entry = struct {
    arg_inst: Air.Inst.Index,
    passing: ParamPassing,
    stack_field: ?u32 = null,
    frame_slot: ?u32 = null,
};

/// The decision for one zfn instance. `passing` is owned locally until `markPublished` transfers it
/// to the Zcu table; `entries` always stays local and is released by the body pipeline.
pub const Facts = struct {
    passing: []ParamPassing = &.{},
    entries: []Entry = &.{},
    stack_params_ty: InternPool.Index = .none,
    owns_passing: bool = true,

    pub fn deinit(self: *Facts, gpa: std.mem.Allocator) void {
        if (self.owns_passing) gpa.free(self.passing);
        gpa.free(self.entries);
        self.* = .{};
    }

    /// The record the Zcu table takes on publication. The slice stays owned by `Facts` until
    /// `markPublished` runs after the table insert succeeds.
    pub fn publication(self: *const Facts) Zcu.ZFnParamPassing {
        return .{ .passing = self.passing, .stack_params_ty = self.stack_params_ty };
    }

    /// Hand the `passing` slice to the Zcu table and release only `entries` afterwards.
    pub fn markPublished(self: *Facts) void {
        self.owns_passing = false;
        self.passing = &.{};
    }

    /// The passing mode of one multi-valued parameter's `.arg`, or null when the instruction is not
    /// one of the user's multi-valued parameters (the hidden ABI tail has no entry here).
    pub fn passingOf(self: *const Facts, arg_inst: Air.Inst.Index) ?ParamPassing {
        for (self.entries) |entry| {
            if (entry.arg_inst == arg_inst) return entry.passing;
        }
        return null;
    }

    /// The `frame.params` field index of one `.arg`; null for a `stack` parameter and for the
    /// hidden tail.
    pub fn frameFieldOf(self: *const Facts, arg_inst: Air.Inst.Index) ?u32 {
        for (self.entries) |entry| {
            if (entry.arg_inst != arg_inst) continue;
            if (entry.passing != .frame) return null;
            return FrameLayout.paramSlotFieldAt(requirePresent(entry.frame_slot, "a frame parameter without a slot: inst={d}", .{@intFromEnum(arg_inst)}));
        }
        return null;
    }
};

/// Whether any emitted reader of `arg_inst` is separated from it by a suspension. The reader filter
/// mirrors `SlotLoads.collectEmittedReaders` for `.arg`: debug records emit no instruction and are
/// not readers; a parameter cannot be a store destination the callee filled or a branch target.
/// `crossesSuspend` counts `unknown` as a crossing, so an unmodeled read lands in the frame.
fn argCrossesSuspend(
    sema: *const Sema,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    arg_inst: Air.Inst.Index,
) bool {
    var users = emission_order.users.cursor(arg_inst);
    while (users.next()) |user| {
        if (user == arg_inst) continue;
        if (TagSets.isDebugRecord(AirView.tagOf(sema, user))) continue;
        if (graph.crossesSuspend(&emission_order.pos_of, arg_inst, user)) return true;
    }
    return false;
}

/// Decide every declared runtime user parameter of `func_index`. `user_param_types` is the
/// declaration prefix without the hidden ABI tail; `user_param_insts` is the body's `.arg` sequence
/// for the multi-valued parameters in declaration order.
pub fn decide(
    pt: Zcu.PerThread,
    sema: *Sema,
    func_index: InternPool.Index,
    user_param_types: []const InternPool.Index,
    user_param_insts: []const Air.Inst.Index,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
) Zcu.SemaError!Facts {
    const gpa = pt.zcu.gpa;
    const ip = &pt.zcu.intern_pool;
    var facts: Facts = .{ .passing = try gpa.alloc(ParamPassing, user_param_types.len) };
    errdefer facts.deinit(gpa);
    facts.entries = try gpa.alloc(Entry, user_param_insts.len);
    var stack_types: std.ArrayListUnmanaged(InternPool.Index) = .empty;
    defer stack_types.deinit(gpa);
    var arg_cursor: usize = 0;
    var frame_slot: u32 = 0;
    var stack_field: u32 = 0;
    for (user_param_types, 0..) |param_ty_idx, decl_idx| {
        const param_ty = Type.fromInterned(param_ty_idx);
        if (!try TypeFacts.paramNeedsSlot(sema, param_ty)) {
            facts.passing[decl_idx] = .none;
            continue;
        }
        if (arg_cursor >= user_param_insts.len) {
            alwaysAssert(false, "zfn body {d} has fewer .arg instructions than multi-valued parameters", .{
                @intFromEnum(func_index),
            });
        }
        const arg_inst = user_param_insts[arg_cursor];
        const crossing = argCrossesSuspend(sema, emission_order, graph, arg_inst);
        const passing: ParamPassing = if (crossing) .frame else .stack;
        facts.passing[decl_idx] = passing;
        log.debug("param-crossing: func={d} def={d} crossing={s} passing={s}", .{
            @intFromEnum(func_index),
            @intFromEnum(arg_inst),
            if (crossing) "crossed" else "none",
            if (crossing) "frame" else "stack",
        });
        facts.entries[arg_cursor] = switch (passing) {
            .frame => blk: {
                const slot = frame_slot;
                frame_slot += 1;
                break :blk .{ .arg_inst = arg_inst, .passing = .frame, .frame_slot = slot };
            },
            .stack => blk: {
                const field = stack_field;
                stack_field += 1;
                try stack_types.append(gpa, param_ty_idx);
                break :blk .{ .arg_inst = arg_inst, .passing = .stack, .stack_field = field };
            },
            .none => abortCompilation("a single-valued parameter reached a passing entry", .{}),
        };
        arg_cursor += 1;
    }
    alwaysAssert(arg_cursor == user_param_insts.len, "zfn body {d} has extra .arg instructions beyond its declared parameters", .{
        @intFromEnum(func_index),
    });
    if (stack_types.items.len != 0) {
        const values = try gpa.alloc(InternPool.Index, stack_types.items.len);
        defer gpa.free(values);
        @memset(values, .none);
        facts.stack_params_ty = try ip.getTupleType(gpa, pt.tid, .{
            .types = stack_types.items,
            .values = values,
        });
    }
    return facts;
}
