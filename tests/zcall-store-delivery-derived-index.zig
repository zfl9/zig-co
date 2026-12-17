// A `zcall` result whose source store targets an array element. Expect: 42.
//
// The callee writes the caller-side `.stack` result slot; the source store loads it and executes
// `slice_elem_ptr` plus the element store in the caller tail (`stack=1`). Contrast
// `tests/zcall-store-delivery-derived-field.zig` (local field), `...-derived-param-cast.zig`
// (casted pointer parameter), and `...-derived-index-runtime.zig` (runtime index).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn store_through_index(arr: []u32) u32 {
    arr[1] = zcall idx(42);
    return arr[1];
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    var storage = [_]u32{ 0, 0, 0 };
    const t = try @spawn(heap.allocator(), store_through_index, .{storage[0..]});
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
    if (storage[1] != 42) return error.BadStore;
}
