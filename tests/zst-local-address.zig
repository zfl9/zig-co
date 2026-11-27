// The address of a zero-sized local must survive a suspension. Expect: 17. The local occupies no
// bytes, but its address is observable and must not move between drives.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker() u32 {
    var e: Empty = .{};
    const before = @intFromPtr(&e);
    _ = @yield();
    if (@intFromPtr(&e) != before) return 0;
    return 17;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 17) return error.BadResult,
        else => return error.NotDone,
    }
}
