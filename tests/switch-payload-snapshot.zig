const std = @import("std");
const Heap = @import("lib/Heap.zig");
// switch payload capture across a suspend: v captures .a=5, u rewrites .a=9, and after the suspend
// v*1000 + a fresh switch read = 5009 (mixed snapshot and fresh-read semantics).
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const U = union(enum) { a: u32, b: u32 };

zfn job() u32 {
    var u = U{ .a = 5 };
    var v: u32 = 0;
    switch (u) {
        .a => |val| {
            v = val;
        },
        .b => |val| {
            v = val + 100;
        },
    }
    u = .{ .a = 9 };
    _ = @yield();
    const fresh: u32 = switch (u) {
        .a => |x| x,
        .b => |x| x,
    };
    const result = v * 1000 + fresh;
    if (result != 5009) @panic("switch payload snapshot violated");
    return result;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 5009) return error.WrongResult;
}
