// A `zcall` result whose source store targets a runtime-indexed slice element. Expect: 42.
//
// Store destinations are ordinary source readers: the callee writes the caller-side slot and the
// caller loads it before executing `slice_elem_ptr` and the source store in its tail (`stack=1`).
// The runtime index never moves the call result; the placement line is the pin.
//
// Contrast `...-derived-index.zig` (comptime index) and `...-rewritten-cell.zig` (pointer local
// rewritten between two stores).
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

zfn store_through_runtime_index(arr: []u32, i: usize) u32 {
    arr[i] = zcall idx(42);
    return arr[i];
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    var storage = [_]u32{ 0, 0, 0 };
    const t = try @spawn(heap.allocator(), store_through_runtime_index, .{ storage[0..], 1 });
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
    if (storage[1] != 42) return error.BadStore;
    if (storage[0] != 0 or storage[2] != 0) return error.WrongElement;
}
