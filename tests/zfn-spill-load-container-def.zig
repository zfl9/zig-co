// A spilled value defined inside a loop body and read there after a nested `if` that may suspend.
// Its load must stay behind its own store: hanging it on the loop's preheader would read the first
// iteration's bytes on every later one.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32, g: u32, flag: bool) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const v = g +% i;
        if (flag) {
            @yield();
        }
        acc +%= v;
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ 3, 5, true });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    // v = 5, 6, 7 across the three iterations.
    if (t.state.done != 18) return error.ValueMismatch;
    const quiet = try @spawn(alloc, worker, .{ 3, 5, false });
    defer quiet.free(alloc);
    while (quiet.state == .yielded) @resume(quiet, {});
    if (quiet.state.done != 18) return error.QuietValueMismatch;
}
