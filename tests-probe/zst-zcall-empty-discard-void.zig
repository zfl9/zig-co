// Discarded z_call result of a zero-sized type in a void parent. Expect: the child runs and the
// parent completes. A void parent has no result location, so the child is handed a null result
// pointer; a zero-sized non-void return still has to be accepted there.
const std = @import("std");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

z_fn child() Empty {
    _ = @yield();
    return .{};
}

z_fn parent() void {
    _ = z_call child();
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, parent, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
