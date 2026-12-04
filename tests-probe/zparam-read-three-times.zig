// A parameter read several times in one block, behind a suspension so the reads go through the
// frame slot. Same-body readers share one load at the first reader in both `pre` and `opt`
// (`load i32` once): a per-use count would mean the body grouping stopped reaching this shape.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(p: u32) u32 {
    _ = @yield();
    return p + p * 2 + p * 3;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{5});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    // 5 + 10 + 15 = 30.
    if (t.state.done != 30) return error.ValueMismatch;
}
