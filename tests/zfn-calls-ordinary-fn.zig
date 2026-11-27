const std = @import("std");
const Heap = @import("lib/Heap.zig");
// A zfn internally calling an ordinary function (no suspend): the legal use is for the ordinary
// call result to be used only inside the same segment
// (using it across segments triggers the pitfall check: the value has no frame slot or reload
// mechanism, so replay cannot restore it)
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
fn helper(x: u32) u32 {
    return x * 3;
}
zfn worker() u32 {
    const a0 = helper(4);
    std.debug.print("{d} ", .{a0}); // used inside segment 0
    _ = @yield();
    const a1 = helper(5);
    std.debug.print("{d} ", .{a1}); // used inside segment 1
    _ = @yield();
    return helper(6); // used inside segment 2
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
    }
    std.debug.print("t:{d}\n", .{n}); // spawn consumes suspend 1, n=1
    if (task.state.done != 18) return error.ValueMismatch;
}
