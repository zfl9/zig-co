//! Block parameters in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const BodyTree = @import("./BodyTree.zig");
const FailureChannel = @import("./FailureChannel.zig");
const LabelTables = @import("./LabelTables.zig");
const InstView = @import("./InstView.zig");
const InstWriter = @import("./InstWriter.zig");
const Operands = @import("./Operands.zig");
const TagSets = @import("./TagSets.zig");
const TypeFacts = @import("./TypeFacts.zig");
const ZFnAbi = @import("./ZFnAbi.zig");
const abortCompilation = FailureChannel.abortCompilation;

/// What a materialized block-parameter label belongs to.
const EntryKind = enum {
    /// A source `.block` or `.dbg_inline_block` join. Its label is a member node of the parent
    /// body in `EmissionOrder`, and source container readers are re-pointed at it.
    container,
    /// The synthetic head parameter of a runtime-bit `loop_switch_br`. Its label is emitted
    /// inside the switch lowering and is not referenced by source AIR.
    loop_switch,
    /// The synthetic merge parameter of a `z_call` site with non-empty stack parameters. Its
    /// label is emitted inside the call-site lowering, between the setup and resume edges, and
    /// is not referenced by source AIR.
    call_merge,
};

/// One materialized block parameter: the owning instruction, the `z_label(T)` instruction the
/// pass appended, and the origin kind. The owner is a container for `.container`, a
/// `loop_switch_br` for `.loop_switch`, and a `z_call` for `.call_merge`.
const Entry = struct {
    owner: Air.Inst.Index,
    label: Air.Inst.Index,
    kind: EntryKind,
};

/// The block-parameter table of one plan. Every materialized `z_label(T)` -- source
/// container joins, loop-switch heads and stack-parameter merges -- is one entry here, so
/// ownership, id assignment, emission lookup and accounting read the same table. The table
/// survives a spawn rebuild; `materialize` refreshes every id from the rebuilt label tables and leaves
/// instruction indices and mappings intact.
///
/// `label_by_id` is complete for every materialized label. Source container labels take their id
/// from `LabelTables.join_label_of`; synthetic labels take consecutive ids from
/// `LabelTables.localLabelStart`, and `first_free_label` is the first id left for the emitter's
/// site-local labels.
const BlockParams = @This();

entries: std.ArrayListUnmanaged(Entry) = .empty,
label_of_owner: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
kind_of_label: std.AutoHashMapUnmanaged(Air.Inst.Index, EntryKind) = .empty,
label_by_id: std.AutoHashMapUnmanaged(u32, Air.Inst.Index) = .empty,
first_free_label: u32 = 0,

pub fn deinit(self: *BlockParams, gpa: std.mem.Allocator) void {
    self.entries.deinit(gpa);
    self.label_of_owner.deinit(gpa);
    self.kind_of_label.deinit(gpa);
    self.label_by_id.deinit(gpa);
    self.* = .{};
}

/// The materialized block parameter owned by `owner`, or null when that instruction has none.
pub fn labelOf(self: *const BlockParams, owner: Air.Inst.Index) ?Air.Inst.Index {
    return self.label_of_owner.get(owner);
}

pub fn entryCount(self: *const BlockParams) usize {
    return self.entries.items.len;
}

pub fn ownerAt(self: *const BlockParams, index: usize) Air.Inst.Index {
    return self.entries.items[index].owner;
}

pub fn labelAt(self: *const BlockParams, index: usize) Air.Inst.Index {
    return self.entries.items[index].label;
}

fn kindAt(self: *const BlockParams, index: usize) EntryKind {
    return self.entries.items[index].kind;
}

/// Whether `inst` is a materialized block-parameter label instruction.
pub fn isLabel(self: *const BlockParams, inst: Air.Inst.Index) bool {
    return self.kind_of_label.contains(inst);
}

/// Whether a materialized label is a source container join. Join labels are recorded as member
/// nodes of the parent body in `EmissionOrder`, so the emitter opens a run for them; synthetic
/// loop-switch and call-merge labels execute inside their owning instruction's run.
pub fn isJoinLabel(self: *const BlockParams, inst: Air.Inst.Index) bool {
    return self.kind_of_label.get(inst) == .container;
}

/// The first label id not claimed by the label tables, their three reserved labels, or a materialized
/// synthetic block parameter. Site-local blocks the emitter creates start here.
pub fn firstFreeLabel(self: *const BlockParams) u32 {
    return self.first_free_label;
}

/// The branch argument a body supplies when it falls through into a materialized label.
/// `void` writes `.void_value`, a zero-width type writes its one value, and `null` means the
/// target has runtime bits so no fallthrough argument exists. The emitter closes a body with no
/// runtime instruction (the empty exhaustive-switch else arm Sema leaves when safety is off)
/// with `unreach`; a non-empty runtime-bit fallthrough remains an internal invariant violation.
pub fn fallthroughArg(
    self: *const BlockParams,
    sema: *Sema,
    label_id: u32,
) FailureChannel.Error!?Air.Inst.Ref {
    const label_inst = self.label_by_id.get(label_id) orelse abortCompilation(
        "fallthrough targets a label without a materialized block parameter: label={d}",
        .{label_id},
    );
    const ty = AirView.typeOfIndex(sema, label_inst);
    if (ty.toIntern() == .void_type) return .void_value;
    if (ty.hasRuntimeBits(sema.pt.zcu)) return null;
    return (try TypeFacts.singleValueRef(sema, ty)) orelse abortCompilation(
        "zero-width block parameter label {d} has no single value: inst={d}",
        .{ label_id, @intFromEnum(label_inst) },
    );
}

/// Materialize a `z_label(T)` for every eligible source container, runtime-bit loop-switch head
/// and stack-parameter merge site that does not have one yet, re-point container value readers at
/// their labels, refresh every materialized label id from the label tables, and rebuild `label_by_id`.
/// `stack_param_merge_sites` lists the `z_call` sites whose callee takes a non-empty stack tuple;
/// it comes from `CallSites.stack_param_merge_sites` (body-member order) on the initial
/// materialization. A rebuild passes `null`: every `.call_merge` owner already has an entry and
/// spawn expansion creates no new `z_call` sites. `Plan.prepareEmission` calls this before
/// recording the emission order, which must see the materialized labels; this call writes AIR.
pub fn materialize(
    self: *BlockParams,
    sema: *Sema,
    body_tree: *const BodyTree,
    label_tables: *const LabelTables,
    stack_param_merge_sites: ?[]const Air.Inst.Index,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const gpa = sema.gpa;
    const live_count: usize = sema.air_instructions.len;
    var added: std.ArrayListUnmanaged(Entry) = .empty;
    defer added.deinit(gpa);
    var writer: AirWriter = .{ .sema = sema };
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = BodyTree.tabledBodyRef(sema, body_tree, @intCast(body_id));
        var cursor = members.cursor();
        while (cursor.next()) |inst| {
            const tag = AirView.tagOf(sema, inst);
            if (tag == .loop_switch_br) {
                if (self.label_of_owner.contains(inst)) continue;
                const operand = InstView.dataAs(sema, inst, .pl_op).operand;
                const operand_ty = AirView.typeOf(sema, operand);
                if (!operand_ty.hasRuntimeBits(sema.pt.zcu)) continue;
                try self.reserveEntry(gpa);
                const label_inst = try writer.appendZLabel(0, Air.internedToRef(operand_ty.toIntern()));
                self.addEntryAssumeCapacity(.{ .owner = inst, .label = label_inst, .kind = .loop_switch });
            } else if (TagSets.isBlockParamContainer(tag)) {
                if (InstView.containerIsNoreturn(sema, inst)) continue;
                if (self.label_of_owner.contains(inst)) continue;
                const ty_pl = InstView.dataAs(sema, inst, .ty_pl);
                try added.ensureUnusedCapacity(gpa, 1);
                try self.reserveEntry(gpa);
                const label_inst = try writer.appendZLabel(0, ty_pl.ty);
                const entry: Entry = .{ .owner = inst, .label = label_inst, .kind = .container };
                self.addEntryAssumeCapacity(entry);
                added.appendAssumeCapacity(entry);
            }
        }
    }
    // A stack-parameter merge is a synthetic block parameter of the same family: the type is the
    // hidden `params` argument (`?*const anyopaque`), and the label is emitted inside the call
    // site's lowering.
    const merge_ty = try ZFnAbi.hiddenParamType(sema.pt, .params);
    const merge_ty_ref = Air.internedToRef(merge_ty.toIntern());
    if (stack_param_merge_sites) |merge_sites| {
        for (merge_sites) |site| {
            if (AirView.tagOf(sema, site) != .z_call) abortCompilation(
                "a stack-parameter merge site is not a z_call: inst={d}",
                .{@intFromEnum(site)},
            );
            if (self.label_of_owner.contains(site)) continue;
            try self.reserveEntry(gpa);
            const label_inst = try writer.appendZLabel(0, merge_ty_ref);
            self.addEntryAssumeCapacity(.{ .owner = site, .label = label_inst, .kind = .call_merge });
        }
    }
    for (added.items) |entry| {
        try replaceRefs(sema, live_count, entry.owner, entry.label, sink);
    }
    try self.refreshLabelIds(sema, label_tables);
}

fn reserveEntry(self: *BlockParams, gpa: std.mem.Allocator) !void {
    try self.entries.ensureUnusedCapacity(gpa, 1);
    try self.label_of_owner.ensureUnusedCapacity(gpa, 1);
    try self.kind_of_label.ensureUnusedCapacity(gpa, 1);
}

fn addEntryAssumeCapacity(self: *BlockParams, entry: Entry) void {
    self.entries.appendAssumeCapacity(entry);
    self.label_of_owner.putAssumeCapacityNoClobber(entry.owner, entry.label);
    self.kind_of_label.putAssumeCapacityNoClobber(entry.label, entry.kind);
}

fn addEntry(self: *BlockParams, gpa: std.mem.Allocator, entry: Entry) !void {
    try self.reserveEntry(gpa);
    self.addEntryAssumeCapacity(entry);
}

fn refreshLabelIds(self: *BlockParams, sema: *Sema, label_tables: *const LabelTables) FailureChannel.Error!void {
    const gpa = sema.gpa;
    self.label_by_id.clearRetainingCapacity();
    try self.label_by_id.ensureUnusedCapacity(gpa, @intCast(self.entries.items.len));
    var next_local = label_tables.localLabelStart();
    for (self.entries.items) |entry| {
        const id: u32 = switch (entry.kind) {
            .container => label_tables.joinLabel(entry.owner) orelse abortCompilation(
                "a materialized block container has no join label: inst={d}",
                .{@intFromEnum(entry.owner)},
            ),
            .loop_switch, .call_merge => blk: {
                const id = next_local;
                next_local += 1;
                break :blk id;
            },
        };
        InstWriter.setZLabelId(sema, entry.label, id);
        const gop = self.label_by_id.getOrPutAssumeCapacity(id);
        if (gop.found_existing) abortCompilation(
            "duplicate materialized block-parameter label id {d}",
            .{id},
        );
        gop.value_ptr.* = entry.label;
    }
    self.first_free_label = next_local;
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
    try std.testing.expectEqual(@as(u32, 0), params.firstFreeLabel());
}

test "label ids refresh from the label tables and keep synthetic ids unique" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.gpa = gpa;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);
    var writer: AirWriter = .{ .sema = &sema };
    const void_ty = Air.internedToRef(.void_type);

    var params: BlockParams = .{};
    defer params.deinit(gpa);
    const container: Air.Inst.Index = @enumFromInt(0);
    const loop_switch: Air.Inst.Index = @enumFromInt(1);
    const call_site: Air.Inst.Index = @enumFromInt(2);
    const container_label = try writer.appendZLabel(0, void_ty);
    const loop_label = try writer.appendZLabel(0, void_ty);
    const merge_label = try writer.appendZLabel(0, void_ty);
    try params.addEntry(gpa, .{ .owner = container, .label = container_label, .kind = .container });
    try params.addEntry(gpa, .{ .owner = loop_switch, .label = loop_label, .kind = .loop_switch });
    try params.addEntry(gpa, .{ .owner = call_site, .label = merge_label, .kind = .call_merge });

    var label_tables: LabelTables = .{ .label_count = 5 };
    defer label_tables.deinit(gpa);
    try label_tables.join_label_of.put(gpa, container, 3);
    try params.refreshLabelIds(&sema, &label_tables);

    try std.testing.expectEqual(@as(u32, 3), InstView.payloadAs(&sema, container_label, .ty_pl_z_label).id);
    try std.testing.expectEqual(@as(u32, 8), InstView.payloadAs(&sema, loop_label, .ty_pl_z_label).id);
    try std.testing.expectEqual(@as(u32, 9), InstView.payloadAs(&sema, merge_label, .ty_pl_z_label).id);
    try std.testing.expectEqual(@as(u32, 10), params.firstFreeLabel());
    try std.testing.expectEqual(container_label, params.labelOf(container).?);
    try std.testing.expectEqual(.call_merge, params.kindAt(2));
    try std.testing.expect(params.isLabel(merge_label));
    try std.testing.expect(!params.isJoinLabel(merge_label));
    try std.testing.expect(params.isJoinLabel(container_label));

    // A rebuild can renumber the label tables' join labels; refreshing keeps every synthetic id
    // above the new label range and leaves no stale id in `label_by_id`.
    label_tables.label_count = 7;
    try label_tables.join_label_of.put(gpa, container, 6);
    try params.refreshLabelIds(&sema, &label_tables);
    try std.testing.expectEqual(@as(u32, 6), InstView.payloadAs(&sema, container_label, .ty_pl_z_label).id);
    try std.testing.expectEqual(@as(u32, 10), InstView.payloadAs(&sema, loop_label, .ty_pl_z_label).id);
    try std.testing.expectEqual(@as(u32, 11), InstView.payloadAs(&sema, merge_label, .ty_pl_z_label).id);
    try std.testing.expectEqual(@as(u32, 12), params.firstFreeLabel());
    try std.testing.expect(params.label_by_id.get(10) == loop_label);
    try std.testing.expect(params.label_by_id.get(9) == null);
    try std.testing.expect(params.isLabel(loop_label));
    try std.testing.expect(params.isLabel(merge_label));
}
