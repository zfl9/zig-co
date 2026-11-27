// A runtime struct with a u0 field before a u32 field. Expect: 7.
// The struct has runtime bits because of v; storing and reading z must not lower a zero-bit integer.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct {
    z: u0 = 0,
    v: u32,
};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker() u32 {
    var p: Pair = .{ .v = 7 };
    _ = @yield();
    p.z = 0;
    return p.v + @as(u32, @intCast(p.z));
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 7) return error.BadResult,
        else => return error.NotDone,
    }
}
