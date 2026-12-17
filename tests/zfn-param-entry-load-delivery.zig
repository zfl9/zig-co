// A parameter read inside a loop that contains a `zcall` forces the entry load; the same
// parameter is the destination of a store whose value is another `zcall` result. The store
// destination is an ordinary source reader of the parameter, so it reuses the entry load rather
// than re-deriving the parameter slot at the continuation. Expect: 2.
//
// The loop reader is `@intFromPtr(p)`: it crosses the `zcall`'s continuation, so the preheader
// proof fails (`anchor-crosses-suspend`) and the parameter falls back to one entry load. With
// direct store delivery removed the store destination is a real reader too, so the parameter has
// three readers served by that one entry load; the pre-opt IR pins the single field load.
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
