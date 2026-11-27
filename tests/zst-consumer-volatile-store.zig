// A zero-sized zcall result stored through a volatile pointer. Expect: 1.
// Volatile disables direct store delivery, so the result needs a caller-side value path even with no bits.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn take(_: Empty) u32 {
    return 1;
}

zfn callee() Empty {
    _ = @yield();
    return .{};
}

zfn caller() u32 {
    var value: Empty = .{};
    const p: *volatile Empty = @ptrCast(&value);
    p.* = zcall callee();
    return take(value);
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, caller, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
