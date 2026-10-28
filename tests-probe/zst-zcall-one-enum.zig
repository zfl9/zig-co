// A one-variant enum returned by a z_call child and consumed by a plain call. Expect: 1. The tag
// has no bits; the result still has to reach the consumer after the child's drive.
const std = @import("std");

const One = enum { only };

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn take(_: One) u32 {
    return 1;
}

z_fn child() One {
    _ = @yield();
    return .only;
}

z_fn parent() u32 {
    const e = z_call child();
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
