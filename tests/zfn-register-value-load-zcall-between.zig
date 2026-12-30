// Two reads of one spilled value with a `zcall` between them. The callee's continuation is a drive
// entry of its own, so a load hung on the first read would be skipped when the resumed drive enters
// there; each read keeps its own load.
//
// The compiler forbids mixing `zcall` and `@yield` in one body, so the caller never parks itself: the
// `zcall` is the suspension the value crosses.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g: u32 = 0;

zfn bump(v: u32) void {
    g +%= v;
    @yield();
}

zfn worker(g0: u32) u32 {
    const v = g0 + 7;
    zcall bump(v);
    const a = v + 1;
    zcall bump(a);
    const b = v * 2;
    return a + b;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    g = 0;
    const t = try @spawn(heap.allocator(), worker, .{5});
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    // v = 12, a = 13, b = 24; the calls only touch the global.
    if (t.state.done != 37) return error.ValueMismatch;
    if (g != 25) return error.GlobalMismatch;
}
