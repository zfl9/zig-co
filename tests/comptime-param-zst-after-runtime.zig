// A runtime parameter, then a comptime zero-sized value, then another runtime parameter. Expect:
// 30. The comptime value takes no frame slot; the two runtime values must keep their order.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn f(x: u32, comptime e: Empty, y: u32) u32 {
    _ = @yield();
    _ = e;
    return x + y;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, f, .{ 10, Empty{}, 20 });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 30) return error.BadResult,
        else => return error.NotDone,
    }
}
