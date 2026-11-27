// A tagged-union local that is switched on after a suspend: the tag and the payload live across
// the resume edge, and the payload of the struct arm is wider than a word, so the frame slot has
// to carry the whole union. Expect 11 + 12 = 23.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
const St = union(enum) {
    num: u32,
    pair: struct { a: u32, b: u32 },
};
zfn worker() u32 {
    var s = St{ .num = 7 };
    _ = zcall leaf(1);
    s = St{ .pair = .{ .a = 2, .b = 3 } };
    switch (s) {
        .pair => |pp| return pp.a * 10 + pp.b,
        else => return 0,
    }
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 23) return error.Want23;
}
