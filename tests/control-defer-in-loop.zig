const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @yield in a loop interleaved with defer: the suspend (jumping to lyield) bypasses the defer; each
// iteration runs its
// defer normally on completion (after resume), and the loop exits when done
zfn worker() u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        defer std.debug.print("d{d} ", .{i});
        _ = @yield();
    }
    return i;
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
    std.debug.print("n={d}\n", .{n});
    if (task.state.done != 3) return error.ValueMismatch;
}
