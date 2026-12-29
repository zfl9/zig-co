// A conditional yield keeps the zfn body legal while covering a spawn that completes without any
// drive and delivers its value.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn root(n: u32) u32 {
    // With n == 0 the first entry returns 7 straight through, so the spawn completes without any
    // drive and the value is available in the done state.
    if (n == 0) return 7;
    @yield();
    return n;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, root, .{0});
    defer settle_and_free(task, alloc);
    // No suspend taken: already done, no drive allowed (re-driving done is UB).
    switch (task.state) {
        .done => {},
        else => return error.NotImmediatelyDone,
    }
    if (task.state.done != 7) return error.ValueMismatch;
}
