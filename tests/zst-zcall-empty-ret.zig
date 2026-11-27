// A zero-sized zcall result returned directly by the caller. Expect: .done with a zero-sized
// payload. The ret delivers nothing: the driver reads no bytes and the caller's reader takes the
// one value.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = Empty;
    pub const ResumeArg = struct {};
};

zfn callee() Empty {
    _ = @yield();
    return .{};
}

zfn caller() Empty {
    return zcall callee();
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, caller, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult,
        else => return error.NotDone,
    }
}
