// A conditional yield keeps the zfn body legal while covering a spawn that completes without any
// drive.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = void;
};
zfn counter(limit: u32) void {
    // With limit == 0 the first entry returns straight through, so the spawn completes without
    // any drive.
    if (limit == 0) return;
    @yield();
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, counter, .{0});
    defer settle_and_free(task, alloc);
    // No suspend taken: already done, no drive allowed (re-driving done is UB).
    switch (task.state) {
        .done => {},
        else => return error.NotImmediatelyDone,
    }
}
