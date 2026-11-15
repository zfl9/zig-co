// Discarded zcall result of a zero-sized type in a non-void caller. Expect: the callee runs, its
// result is ignored, and the caller returns 42. A caller with a non-void result has a result location, but a
// discarded child must not treat that location as its delivery destination.
const std = @import("std");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn child() Empty {
    _ = @yield();
    return .{};
}

zfn parent() u32 {
    _ = zcall child();
    return 42;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, parent, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 42) return error.BadResult,
        else => return error.NotDone,
    }
}
