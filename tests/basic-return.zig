// A zfn body must contain a z element, so the z instruction is conditional now --
// the case still covers a spawn that completes without any drive and delivers the value.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn root(n: u32) u32 {
    // A zfn body must contain a z element; the conditional yield keeps the shape this case is
    // about -- with n == 0 the first entry returns 7 straight through, so the spawn completes
    // without any drive and the value is available in the done state.
    if (n == 0) return 7;
    _ = @yield();
    return n;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, root, .{0});
    defer settle_and_free(task, alloc);
    // No suspend taken: already done, no drive allowed (re-driving done is UB).
    switch (task.state) {
        .done => {},
        else => return error.NotImmediatelyDone,
    }
    if (task.state.done != 7) return error.ValueMismatch;
}
