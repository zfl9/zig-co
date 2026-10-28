// A z_fn with only comptime parameters. Expect: 42 and a frame with params = 0 (the debug log
// reports the frame census). This is the pure-comptime control for the position cases above.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn f(comptime T: type, comptime n: u32) u32 {
    _ = @yield();
    _ = T;
    return n;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, f, .{ u32, 42 });
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 42) return error.BadResult,
        else => return error.NotDone,
    }
}
