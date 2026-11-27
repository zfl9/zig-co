// A zfn body must contain a z element, so the z instruction is conditional now --
// the case still covers a spawn that completes without any drive.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};
zfn counter(limit: u32) void {
    // A zfn body must contain a z element; taking the yield conditionally keeps the shape this case
    // is about -- with limit == 0 the first entry returns straight through, so the spawn
    // completes without any drive.
    if (limit == 0) return;
    _ = @yield();
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, counter, .{0});
    defer settle_and_free(task, alloc);
    // No suspend taken: already done, no drive allowed (re-driving done is UB).
    switch (task.state) {
        .done => {},
        else => return error.NotImmediatelyDone,
    }
}
