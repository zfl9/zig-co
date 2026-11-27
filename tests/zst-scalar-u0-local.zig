// A zero-bit integer local whose address and value cross a suspension. Expect: 1.
// The local has no bytes, but its address is observable and the assignment still names a u0 value.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker() u32 {
    var x: u0 = 0;
    const before = @intFromPtr(&x);
    _ = @yield();
    x = 0;
    if (@intFromPtr(&x) != before) return 0xdead;
    return 1;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
