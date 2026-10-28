// A z_call to a generic z_fn whose comptime type parameter follows a runtime parameter. Expect:
// 30. The call site's runtime argument table contains only the two runtime values; the comptime
// position must not shift either one.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn f(x: u32, comptime T: type, y: T) u32 {
    _ = @yield();
    return x + @as(u32, y);
}

z_fn root() u32 {
    return z_call f(10, u32, 20);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, root, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 30) return error.BadResult,
        else => return error.NotDone,
    }
}
