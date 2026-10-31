// A [1]u0 local crossing a suspension. Expect: 1.
// The array has no bytes, but its element type is a zero-bit integer and its address is observable.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker() u32 {
    var a: [1]u0 = .{0};
    const before = @intFromPtr(&a);
    _ = @yield();
    a[0] = 0;
    if (@intFromPtr(&a) != before) return 0xdead;
    return 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
