// A zero-sized z_call result stored into a local. Expect: 1. The store is the single consumer, so
// the child writes its zero-sized value through the destination pointer and no frame slot is made.
const std = @import("std");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn take(_: Empty) u32 {
    return 1;
}

z_fn child() Empty {
    _ = @yield();
    return .{};
}

z_fn parent() u32 {
    var e: Empty = .{};
    e = z_call child();
    return take(e);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, parent, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
