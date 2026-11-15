// Discarded zcall result of a zero-sized type in a void caller. Expect: the callee runs and the
// caller completes. A caller with a void result has no result location, so the callee is handed a null result
// pointer; a zero-sized non-void return still has to be accepted there.
const std = @import("std");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

zfn child() Empty {
    _ = @yield();
    return .{};
}

zfn parent() void {
    _ = zcall child();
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
