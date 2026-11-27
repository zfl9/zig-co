// A `zcall` result whose only consumer is a store through an array element.
//
// The place is `&arr[1]`, and its instruction (`slice_elem_ptr`) bottoms out in a load of the
// temporary the source materialized for `arr`. A loaded value is not a place of its own, but this
// one reads a cell the rule can prove: the temporary has exactly one write, in the main body, so
// after the prologue promotes it into the frame the replay is `field_ptr(slot)` + `load` +
// `slice_elem_ptr(1)` and every drive reads what the source's own read saw. The delivery stays
// `direct`: `direct=1 stack=0`.
//
// The index is the step's other half: only a comptime index can be replayed, because a runtime one
// is a value the first drive computed. Contrast
// `tests/zcall-store-delivery-rewritten-cell.zig`, whose cell has two writes and therefore keeps the
// caller-side slot, `...-derived-field.zig` for a projection whose base needs no load, and
// `tests/zcall-store-delivery-global-target.zig` for the constant-address answer.
// Expect: 42.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn store_through_index(arr: []u32) u32 {
    arr[1] = zcall idx(42);
    return arr[1];
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    var storage = [_]u32{ 0, 0, 0 };
    const t = try @spawn(gpa.allocator(), store_through_index, .{storage[0..]});
    defer t.free(gpa.allocator());
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
    if (storage[1] != 42) return error.BadStore;
}
