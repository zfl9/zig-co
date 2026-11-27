// Discarded zcall result of a zero-sized type in a void caller. Expect: the callee runs and the
// caller completes. A caller with a void result has no result location, so the callee is handed a null result
// pointer; a zero-sized non-void return still has to be accepted there.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

zfn callee() Empty {
    _ = @yield();
    return .{};
}

zfn caller() void {
    _ = zcall callee();
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, caller, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
