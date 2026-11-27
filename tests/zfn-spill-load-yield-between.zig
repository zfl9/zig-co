// Two reads of one spilled value with a `@yield` between them: the resumed drive enters at the
// continuation, so the first read's load never runs on the second read's path. Each read keeps its
// own load and both see the same parked value.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(g: u32) u32 {
    const v = g + 7;
    @yield();
    const a = v + 1;
    @yield();
    const b = v * 2;
    return a + b;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{5});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    // v = 12, a = 13, b = 24.
    if (t.state.done != 37) return error.ValueMismatch;
}
