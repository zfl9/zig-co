// A zero-sized z_call result delivered to two block branches. Expect: 2.
// This is a multi-use shape whose uses are brs, not ordinary call arguments.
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

z_fn parent(flag: bool) u32 {
    const e = z_call child();
    const b = if (flag) blk: {
        break :blk e;
    } else blk: {
        break :blk e;
    };
    return take(b) + take(b);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, parent, .{true});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 2) return error.BadResult,
        else => return error.NotDone,
    }
}
