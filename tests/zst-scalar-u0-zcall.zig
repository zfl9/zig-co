// A zero-bit integer callee result through zcall. Expect: 1.
// The callee's result has no runtime bits, so it receives a null result pointer and returns no
// store; the discarded value never needs a slot either.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn callee() u0 {
    _ = @yield();
    return 0;
}

zfn caller() u32 {
    const x = zcall callee();
    _ = x;
    return 1;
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
