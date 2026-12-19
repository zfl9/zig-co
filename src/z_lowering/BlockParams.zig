//! Block parameters in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const BodyTree = @import("./BodyTree.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FlatPlan = @import("./FlatPlan.zig");
const InstView = @import("./InstView.zig");
const InstWriter = @import("./InstWriter.zig");
const Operands = @import("./Operands.zig");
const TypeFacts = @import("./TypeFacts.zig");
const abortCompilation = FailureChannel.abortCompilation;

/// What a materialized block-parameter label belongs to. A container entry's label is its join
/// value and container readers are re-pointed at it; a loop-switch entry is the synthetic head
/// block parameter whose label is emitted inside the switch lowering. The mapping survives a
/// spawn rebuild; only container label ids are refreshed from the plan.
const EntryKind = enum {
    container,
    loop_switch,
};

/// One materialized block parameter: its owning container or loop-switch instruction and the
/// `z_label(T)` instruction the pass appended. `container` is the owner for both kinds; loop-switch
/// labels are never referenced by source AIR, while container labels replace their container refs.
const Entry = struct {
    container: Air.Inst.Index,
    label: Air.Inst.Index,
    kind: EntryKind = .container,
};

/// The block-parameter table of one planning session. It owns the container-to-label map, the
/// loop-switch-to-head-label map, and the reverse lookup the emitter uses to find the branch
/// argument type when a body falls through into a materialized join. `started` records that the
/// initial materialization ran after the lowered tries were laid down; a rebuild then materializes
/// only containers and loop-switch heads the spawn expansion added and refreshes container label
/// ids from the rebuilt plan.
const BlockParams = @This();

entries: std.ArrayListUnmanaged(Entry) = .empty,
label_of_container: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
label_of_loop_switch: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Every materialized block-parameter label maps back to its owner (container or loop-switch).
container_of_label: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Container join ids refresh from the plan; loop-switch head ids are assigned by the emitter and
/// never enter this map.
label_by_id: std.AutoHashMapUnmanaged(u32, Air.Inst.Index) = .empty,
started: bool = false,

pub fn deinit(self: *BlockParams, gpa: std.mem.Allocator) void {
    self.entries.deinit(gpa);
    self.label_of_container.deinit(gpa);
    self.label_of_loop_switch.deinit(gpa);
    self.container_of_label.deinit(gpa);
    self.label_by_id.deinit(gpa);
    self.* = .{};
}

fn isContainerTag(tag: Air.Inst.Tag) bool {
    return switch (tag) {
        .block, .loop, .dbg_inline_block => true,
        else => false,
    };
}

pub fn labelOfContainer(self: *const BlockParams, container: Air.Inst.Index) ?Air.Inst.Index {
    return self.label_of_container.get(container);
}

pub fn labelOfLoopSwitch(self: *const BlockParams, loop_switch: Air.Inst.Index) ?Air.Inst.Index {
    return self.label_of_loop_switch.get(loop_switch);
}

pub fn entryCount(self: *const BlockParams) usize {
    return self.entries.items.len;
}

pub fn containerAt(self: *const BlockParams, index: usize) Air.Inst.Index {
    return self.entries.items[index].container;
}

pub fn isContainer(self: *const BlockParams, index: usize) bool {
    return self.entries.items[index].kind == .container;
}

pub fn isLoopSwitch(self: *const BlockParams, index: usize) bool {
    return self.entries.items[index].kind == .loop_switch;
}

pub fn labelAt(self: *const BlockParams, index: usize) Air.Inst.Index {
    return self.entries.items[index].label;
}

pub fn isLabel(self: *const BlockParams, inst: Air.Inst.Index) bool {
    return self.container_of_label.contains(inst);
}

/// The branch argument a fallthrough takes when it enters `label_id`. Synthetic labels are void
/// labels; a materialized join uses its declared type: `void` writes `.void_value`, a zero-width
/// type writes its one value, and a runtime-bit block parameter cannot be entered by fallthrough
/// because no branch argument exists for it.
pub fn fallthroughArg(
    self: *const BlockParams,
    sema: *Sema,
    label_id: u32,
) FailureChannel.Error!Air.Inst.Ref {
    const label_inst = self.label_by_id.get(label_id) orelse return .void_value;
    const ty = InstView.dataAs(sema, label_inst, .ty_pl).ty.toType();
    if (ty.toIntern() == .void_type) return .void_value;
    if (ty.hasRuntimeBits(sema.pt.zcu)) abortCompilation(
        "fallthrough into runtime-bit block parameter label {d}: inst={d}",
        .{ label_id, @intFromEnum(label_inst) },
    );
    return (try TypeFacts.singleValueRef(sema, ty)) orelse abortCompilation(
        "zero-width block parameter label {d} has no single value: inst={d}",
        .{ label_id, @intFromEnum(label_inst) },
    );
}

/// Materialize a `z_label(T)` instruction for every eligible source container and runtime-bit
/// loop-switch head that does not have one yet, re-point container value references at their labels,
/// and refresh container label ids from the plan. Runs after `LoweredTry.lower` on the first planning
/// pass and from `PlanSession.build` on a rebuild; the added instructions sit past the caller's
/// snapshot of the live AIR range, so only the original instructions are rewritten.
pub fn materialize(
    self: *BlockParams,
    sema: *Sema,
    body_tree: *const BodyTree,
    plan: *const FlatPlan,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const gpa = sema.gpa;
    const live_count: usize = sema.air_instructions.len;
    var added: std.ArrayListUnmanaged(Entry) = .empty;
    defer added.deinit(gpa);
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = BodyTree.tabledBodyRef(sema, body_tree, @intCast(body_id));
        var cursor = members.cursor();
        while (cursor.next()) |inst| {
            const tag = AirView.tagOf(sema, inst);
            if (tag == .loop_switch_br) {
                if (self.label_of_loop_switch.contains(inst)) continue;
                const operand = InstView.dataAs(sema, inst, .pl_op).operand;
                const operand_ty = AirView.of(sema).typeOf(operand, &sema.pt.zcu.intern_pool);
                if (!operand_ty.hasRuntimeBits(sema.pt.zcu)) continue;
                var writer: AirWriter = .{ .sema = sema };
                // The emitter assigns the label id when it lays the head down; source AIR has no
                // use of the head parameter, so materialization only owns its type and identity.
                const label_inst = try writer.appendZLabel(0, Air.internedToRef(operand_ty.toIntern()));
                const entry: Entry = .{ .container = inst, .label = label_inst, .kind = .loop_switch };
                try self.entries.append(gpa, entry);
                try self.label_of_loop_switch.put(gpa, inst, label_inst);
                try self.container_of_label.put(gpa, label_inst, inst);
                continue;
            }
            if (!isContainerTag(tag)) continue;
            const ty_pl = InstView.dataAs(sema, inst, .ty_pl);
            const ty = ty_pl.ty.toType();
            if (ty.toIntern() == .noreturn_type) continue;
            if (self.label_of_container.contains(inst)) continue;
            const join_id = plan.join_label_of.get(inst) orelse abortCompilation(
                "a block container has no join label: inst={d}",
                .{@intFromEnum(inst)},
            );
            var writer: AirWriter = .{ .sema = sema };
            const label_inst = try writer.appendZLabel(join_id, ty_pl.ty);
            const entry: Entry = .{ .container = inst, .label = label_inst, .kind = .container };
            try self.entries.append(gpa, entry);
            try self.label_of_container.put(gpa, inst, label_inst);
            try self.container_of_label.put(gpa, label_inst, inst);
            try added.append(gpa, entry);
        }
    }
    for (added.items) |entry| {
        try replaceRefs(sema, live_count, entry.container, entry.label, sink);
    }
    self.label_by_id.clearRetainingCapacity();
    for (self.entries.items) |entry| {
        if (entry.kind != .container) continue;
        const join_id = plan.join_label_of.get(entry.container) orelse abortCompilation(
            "a materialized block container has no join label: inst={d}",
            .{@intFromEnum(entry.container)},
        );
        InstWriter.setZLabelId(sema, entry.label, join_id);
        try self.label_by_id.put(gpa, join_id, entry.label);
    }
    self.started = true;
}

fn replaceRefs(
    sema: *Sema,
    live_count: usize,
    old: Air.Inst.Index,
    label_inst: Air.Inst.Index,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    var walker: Operands.WritableWalker = .{ .sema = sema };
    const replacement = label_inst.toRef();
    for (0..live_count) |idx| {
        const user: Air.Inst.Index = @enumFromInt(idx);
        if (user == old) continue;
        const outcome = try Operands.walk(&walker, user, .{ .replace = .{ .old = old, .new = replacement } });
        if (!outcome.ok) return sink.fail(.operandWalk("operand-walk", AirView.tagOf(sema, user)));
    }
}

test "a fresh block-parameter table has no entries" {
    var params: BlockParams = .{};
    defer params.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), params.entryCount());
}
