// ZST return through @spawn: Result is a one-variant tagged union. Expect: .done with the only
// tag and a zero-sized payload. A non-void result normally takes the state.done address even when
// that address has no bytes behind it.
const std = @import("std");

const One = union(enum) { only: void };

pub const ZTaskContext = struct {
    pub const Result = One;
    pub const ResumeArg = struct {};
};

zfn worker() One {
    _ = @yield();
    return .{ .only = {} };
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| switch (v) {
            .only => if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult,
        },
        else => return error.NotDone,
    }
}
