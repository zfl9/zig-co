// A zero-sized z_call result stored through a volatile pointer. Expect: 1.
// Volatile disables direct store delivery, so the result needs a caller-side value path even with no bits.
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
    var value: Empty = .{};
    const p: *volatile Empty = @ptrCast(&value);
    p.* = z_call child();
    return take(value);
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
