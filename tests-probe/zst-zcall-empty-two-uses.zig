// A zero-sized z_call result with two consumers. Expect: 2. The delivery ladder has no frame slot
// for a result with no runtime bits, so both plain-call uses must still see a defined value.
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
    const e = z_call child();
    return take(e) + take(e);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, parent, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 2) return error.BadResult,
        else => return error.NotDone,
    }
}
