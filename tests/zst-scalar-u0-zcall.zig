// A zero-bit integer child result through zcall. Expect: 1.
// The callee's result has no runtime bits, so it receives a null result pointer and returns no
// store; the discarded value never needs a slot either.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn child() u0 {
    _ = @yield();
    return 0;
}

zfn parent() u32 {
    const x = zcall child();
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
