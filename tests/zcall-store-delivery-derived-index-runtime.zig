// A `zcall` result whose only consumer is a store through a slice element indexed at runtime: the
// negative control for the `slice_elem_ptr` step's comptime-index rule (`direct=0 stack=1`).
//
// The place is `&arr[i]`, and its instruction bottoms out in a load of the temporary the source
// materialized for `arr` -- the single-written cell `tests/zcall-store-delivery-derived-index.zig`
// pins as `direct`, with `slice_elem_ptr(1)` as the step. The index is the step's other half: a
// runtime index is a value the first drive computed, so replaying it after the continuation would
// name that drive's element. `compileDeliveryPlace` therefore refuses the step, and this site keeps
// the caller-side slot. Without this case a rule that replayed any index would still store 42
// through the caller-side slot on the ordinary path and stay green.
//
// Contrast `...-derived-index.zig` (comptime index, `direct=1`) and `...-rewritten-cell.zig` (the
// other negative control: a cell with two writes). Expect: 42.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn store_through_runtime_index(arr: []u32, i: usize) u32 {
    arr[i] = zcall idx(42);
    return arr[i];
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    var storage = [_]u32{ 0, 0, 0 };
    const t = try @spawn(gpa.allocator(), store_through_runtime_index, .{ storage[0..], 1 });
    defer t.free(gpa.allocator());
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
    if (storage[1] != 42) return error.BadStore;
    if (storage[0] != 0 or storage[2] != 0) return error.WrongElement;
}
