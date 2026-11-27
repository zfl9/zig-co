// A zfn with only comptime parameters. Expect: 42 and a frame with params = 0 (the debug log
// reports the frame counts). This is the pure-comptime control for the position cases above.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn f(comptime T: type, comptime n: u32) u32 {
    _ = @yield();
    _ = T;
    return n;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, f, .{ u32, 42 });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 42) return error.BadResult,
        else => return error.NotDone,
    }
}
