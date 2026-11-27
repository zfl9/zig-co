const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Cancel propagation interleaved with defer: cancel during the suspend -> after the zcall resumes
// it checks canceled ->
// finishes early (the cancel path is the done tail; the defer runs on the completion path)
zfn leaf() u32 {
    _ = @yield();
    return 7;
}
zfn worker() u32 {
    defer std.debug.print("d1 ", .{});
    const r = zcall leaf();
    defer std.debug.print("d2 ", .{});
    return r + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    @cancel(task, .{});
    // The cancel path converges to done; re-driving done is UB.
    while (task.state == .yielded) @resume(task, .{});
    switch (task.state) {
        .done, .canceled => {},
        else => return error.NotConverged,
    }
}
