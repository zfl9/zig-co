// One reader of a spilled value inside a loop body: the preheader rule does not need a second reader,
// so the load should stand at the loop's preheader and run once per entry, not once per iteration.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    const v: u32 = @yield();
    _ = @yield();
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 4) : (i += 1) {
        acc += v;
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 7);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 7);
    // 4 * 7 = 28.
    if (t.state.done != 28) return error.ValueMismatch;
}
