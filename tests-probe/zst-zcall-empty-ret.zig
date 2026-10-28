// A zero-sized z_call result returned directly by the parent. Expect: .done with a zero-sized
// payload. This is the control for the direct-to-result delivery shape (the single-consumer ret).
const std = @import("std");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = Empty;
    pub const ResumeArg = struct {};
};

z_fn child() Empty {
    _ = @yield();
    return .{};
}

z_fn parent() Empty {
    return z_call child();
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, parent, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult,
        else => return error.NotDone,
    }
}
