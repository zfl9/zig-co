// A zero-bit integer child result through z_call. Expect: 1.
// The child's result pointer is non-void, so the child's return still reaches a store.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn child() u0 {
    _ = @yield();
    return 0;
}

z_fn parent() u32 {
    const x = z_call child();
    _ = x;
    return 1;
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
