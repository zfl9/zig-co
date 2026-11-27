// Discarded zcall result of a zero-sized type in a non-void caller. Expect: the callee runs, its
// result is ignored, and the caller returns 42. A caller with a non-void result has a result location, but a
// discarded callee must not treat that location as its delivery destination.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn callee() Empty {
    _ = @yield();
    return .{};
}

zfn caller() u32 {
    _ = zcall callee();
    return 42;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, caller, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 42) return error.BadResult,
        else => return error.NotDone,
    }
}
