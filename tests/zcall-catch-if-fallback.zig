// A `zcall ... catch` whose fallback is a general expression (`catch |err| if (...) a else b`):
// worker(77) gets error.TooBig from maybe(77), so the arm sets v = 111 and the result is 112.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const E = error{ TooBig, TooSmall };

zfn maybe(v: u32) E!u32 {
    @yield();
    if (v > 10) return error.TooBig;
    return v;
}

zfn yield_leaf() void {
    @yield();
}

zfn worker(n: u32) u32 {
    const v = zcall maybe(n) catch |err| (if (err == error.TooBig) @as(u32, 111) else 0);
    _ = zcall yield_leaf();
    return v + 1;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{@as(u32, 77)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    // worker(77): maybe(77) = error.TooBig -> v = 111 -> 112
    if (task.state.done != 112) return error.Want112;
}
