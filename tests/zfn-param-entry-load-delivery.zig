// A parameter read inside a loop that contains a `zcall` forces the entry load, and the same
// parameter is the destination of a store whose value is another `zcall` result. The delivery
// must reuse that entry load; re-deriving the parameter slot at the continuation would read the
// same frame field twice per drive. Expect: 2.
//
// The loop reader is `@intFromPtr(p)`: it crosses the `zcall`'s continuation, so the preheader
// proof fails (`anchor-crosses-suspend`) and the parameter falls back to one entry load. The
// store destination is not a reader (`store_filled`), so without this pin the delivery's own
// re-read is invisible to the placement counts and only the pre-opt IR shows the duplicate.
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

zfn worker(p: *u32, n: u32) u32 {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        if (@intFromPtr(p) == 0) return 99;
        p.* = zcall idx(i);
    }
    return p.*;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var x: u32 = 0;
    const t = try @spawn(alloc, worker, .{ &x, 3 });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 2) return error.BadResult;
    if (x != 2) return error.BadStore;
}
