// A zero-sized z_call result wrapped into an optional. Expect: 1.
// The consumer is wrap_optional, which is neither br/ret/store nor a writer of a call-result slot.
const std = @import("std");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn take(_: ?Empty) u32 {
    return 1;
}

z_fn child() Empty {
    _ = @yield();
    return .{};
}

z_fn parent() u32 {
    const e: ?Empty = z_call child();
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
