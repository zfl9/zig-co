// A `zcall` result stored through a parameter inside a loop that does not yield. Expect: 2.
//
// The callee writes the caller-side result slot (`stack=1`), and the caller tail loads it and
// executes the source store through the pointer parameter on every iteration. The trip count is a
// runtime parameter so the loop cannot be unrolled away.
//
// Contrast `tests/zcall-store-delivery-param-target.zig`, the same store outside a loop; both use
// the caller-side slot.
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

zfn store_loop(p: *u32, n: u32) u32 {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        p.* = zcall idx(i);
    }
    return p.*;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    var x: u32 = 0;
    const t = try @spawn(heap.allocator(), store_loop, .{ &x, 3 });
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    // The last iteration writes 2 and the loop exits on `i == 3`.
    if (t.state.done != 2) return error.BadResult;
    if (x != 2) return error.BadStore;
}
