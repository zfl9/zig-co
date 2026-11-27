// A comptime parameter after a runtime parameter. Expect: 30. Instance param_types contains only
// the runtime half in source order; the argument table must still pair x with 10 and y with 20.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn f(x: u32, comptime T: type, y: T) u32 {
    _ = @yield();
    return x + @as(u32, y);
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, f, .{ 10, u32, 20 });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 30) return error.BadResult,
        else => return error.NotDone,
    }
}
