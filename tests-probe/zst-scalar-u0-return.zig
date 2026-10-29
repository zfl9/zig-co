// A zero-bit integer result through @spawn. Expect: .done with a zero-sized u0 payload.
// This separates the plain scalar path from the enum-tag path already known to crash.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u0;
    pub const ResumeArg = struct {};
};

zfn worker() u0 {
    _ = @yield();
    return 0;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult;
        },
        else => return error.NotDone,
    }
}
