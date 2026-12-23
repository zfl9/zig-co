//! Body-derived placement requests in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const BodyTree = @import("./BodyTree.zig");
const FailureChannel = @import("./FailureChannel.zig");
const Plan = @import("./Plan.zig");
const TaskAbi = @import("./TaskAbi.zig");

/// The body-derived placement subjects collected once before layout: source `.alloc` locals, the
/// function's `.ret_ptr` placeholders, valued yield resume requests, and the zero-width yield
/// classification. `build` scans the planned body members before the first AIR growth; the
/// collection is not re-run on a spawn rebuild because expansion-added allocs belong to
/// `Storage.spawn_stack_allocs`, not to the source-alloc partition.
///
/// The storage placement consumes and partitions these lists: `Storage.alloc_frame` plus
/// `Storage.alloc_stack` partitions `alloc_insts`, `Storage.resume_value_frame` plus
/// `Storage.resume_value_direct` partitions `resume_value_requests`, and the ret-location decision
/// covers `ret_ptr_insts`.
const ValueRequests = @This();

/// Yield sites whose resume value has no runtime bits; no payload load, save slot, or state
/// access is emitted and every reader names the type's one value.
zero_width_yields: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Yield sites whose resume value has runtime bits and therefore needs either the direct payload
/// read or a frame slot.
resume_value_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// The `.alloc` instructions the body tree holds, i.e. the ones Sema wrote inside a body: this
/// list is collected from the body member tables before the frame is laid out. Two kinds of
/// `.alloc` are never here, both because they belong to no body.
///
/// The first is the one this pass appends (`AirWriter.appendAlloc`). It is issued after the body
/// scan runs, and two of those appends are recorded under `Storage`'s per-path stack maps, keyed
/// by the instruction that asked for them: a call-result slot under `call_result_stack`.
/// Loop-switch heads and stack-params merges use synthetic block parameters and own no slot. The
/// `ret_ptr` scratch the prologue issues when the result has no runtime bits is recorded in no map
/// at all: its only reference is the redirect that sends the `ret_ptr`'s uses at the scratch
/// (`BodyPrologue.rewriteStorage`).
///
/// The second is Sema's placeholder for a generic call's runtime argument
/// (`instantiateGenericCall`): when a parameter is neither comptime nor inlined, Sema appends a
/// `.alloc` carrying the argument's type so that later parameters can refer to it, and that
/// instruction sits in no block at all. A body's members are a slice borrowed from its owner's
/// `air_extra` range, so neither kind is reached by the tables walked here. `Storage.promoteAllocs`
/// through `PointerFlow.Flow.init` asserts as much: an instruction outside the emission order aborts
/// rather than being framed.
///
/// The argument is a runtime one. A comptime-only argument (a `type`, say) takes the other
/// branch: `param_is_comptime` covers it and it goes into the generic instantiation map directly,
/// so no placeholder is appended and this case does not arise.
///
/// The `alloc_*` spelling in `TaskSpawn` is a different subject and is not this family: there it
/// names the task's own heap allocation (`alloc_ref`, `alloc_align`, `alloc_size`), which the ABI
/// spells that way. A spawn with a non-empty stack tuple appends a per-site `.alloc` for that
/// tuple, but it is registered in `Storage.spawn_stack_allocs` rather than this list, so the
/// source-alloc promotion and placement audit still partition exactly the source allocs.
///
/// The promotion decision partitions exactly this list: `Storage.alloc_stack` keeps the ones that stay on
/// the stack, `Storage.alloc_frame` the ones promoted into the frame. A `contains` answering false here
/// therefore means "this decision does not cover it" rather than "it stayed on the stack".
alloc_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// The `.ret_ptr` AIR placeholders whose uses belong to this zfn's own `ret_ptr`/`ret_load`
/// return-result mechanism; `Storage.init` analyzes them through `decideRetLocation` before
/// `rewriteStorage` redirects their uses.
ret_ptr_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,

pub fn deinit(self: *ValueRequests, gpa: std.mem.Allocator) void {
    self.zero_width_yields.deinit(gpa);
    self.resume_value_requests.deinit(gpa);
    self.alloc_insts.deinit(gpa);
    self.ret_ptr_insts.deinit(gpa);
}

/// The `.alloc` instructions the body tree held before the first AIR growth.
pub fn allocInsts(self: *const ValueRequests) []const Air.Inst.Index {
    return self.alloc_insts.items;
}

/// The `.ret_ptr` placeholders the source body carried.
pub fn retPtrInsts(self: *const ValueRequests) []const Air.Inst.Index {
    return self.ret_ptr_insts.items;
}

/// Valued yield sites whose resume value has runtime bits and needs a direct or frame placement.
pub fn resumeValueRequests(self: *const ValueRequests) []const Air.Inst.Index {
    return self.resume_value_requests.items;
}

/// Yield sites whose resume value has no runtime bits.
pub fn isZeroWidthYield(self: *const ValueRequests, inst: Air.Inst.Index) bool {
    return self.zero_width_yields.contains(inst);
}

/// Every zero-width yield site; the map is a set and owns no values.
pub fn zeroWidthYieldKeys(self: *const ValueRequests) std.AutoHashMapUnmanaged(Air.Inst.Index, void).KeyIterator {
    return self.zero_width_yields.keyIterator();
}

/// What the prologue has to rewire: locals and the return pointer are function-level storage,
/// so every `alloc` takes a frame slot and `ret_ptr` becomes the caller's result location. A
/// yield whose resume value has runtime bits is a value like any other, and its body needs the
/// same task layout the cancel guard reads.
fn collect(
    self: *ValueRequests,
    pt: Zcu.PerThread,
    sema: *Sema,
    body_tree: *const BodyTree,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = BodyTree.tabledBodyRef(sema, body_tree, @intCast(body_id));
        var member_cursor = members.cursor();
        while (member_cursor.next()) |inst| {
            switch (AirView.tagOf(sema, inst)) {
                .alloc => try self.alloc_insts.append(gpa, inst),
                .ret_ptr => try self.ret_ptr_insts.append(gpa, inst),
                .z_yield => {
                    if (AirView.typeOfIndex(sema, inst).hasRuntimeBits(zcu)) {
                        try self.resume_value_requests.append(gpa, inst);
                    } else {
                        try self.zero_width_yields.put(gpa, inst, {});
                    }
                },
                else => {},
            }
        }
    }
    // A valued yield reads the `.resuming` payload out of the task state, so its body needs the
    // same real Task layout the cancel guard reads; without the published head there is no field
    // to read. Query the compilation-wide type from its owner instead of caching it in a phase
    // object.
    if (self.resume_value_requests.items.len != 0 and TaskAbi.publishedType(pt.zcu) == null) {
        return sink.fail(.decodeAir("yield-task-ty"));
    }
}

/// Build the body-derived request lists from the planned bodies. A refusing collector records in
/// the plan's sink and returns `error.ZLoweringFail`, so the `errdefer` below releases the partial
/// tables on that path as well as on an allocation error.
pub fn build(plan: *Plan) FailureChannel.Error!ValueRequests {
    const pt = plan.pt;
    const sema = plan.sema;
    const body_tree = &plan.body_tree;
    const gpa = sema.gpa;
    var requests: ValueRequests = .{};
    errdefer requests.deinit(gpa);
    try requests.collect(pt, sema, body_tree, plan.failure_sink);
    return requests;
}
