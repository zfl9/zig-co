const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Probe: a case-arm prefix def read after a suspend nested one container deeper (both in-arm
// and past the container). Expect 10.
zfn probe(src: *const [4]u32, tag: u32, flag2: u32) u32 {
    var sum: u32 = 0;
    switch (tag) {
        1 => {
            const x = src[0];
            if (flag2 == 2) {
                _ = @yield();
                sum += x;
            }
            sum += x;
        },
        else => {},
    }
    return sum;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    var src = [_]u32{ 5, 20, 30, 40 };
    const task = try @spawn(gpa.allocator(), probe, .{ &src, @as(u32, 1), @as(u32, 2) });
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 10) {
        std.debug.print("FAIL region-switch-arm: got {d}\n", .{task.state.done});
        return error.Want10;
    }
    std.debug.print("ok region-switch-arm: {d}\n", .{task.state.done});
}
