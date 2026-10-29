// ZST return through @spawn: Result is a one-variant enum whose tag is u0. Expect: .done with
// the only tag, and no payload bytes.
const std = @import("std");

const One = enum { only };

pub const ZTaskContext = struct {
    pub const Result = One;
    pub const ResumeArg = struct {};
};

zfn worker() One {
    _ = @yield();
    return .only;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != .only or @sizeOf(@TypeOf(v)) != 0) return error.BadResult;
        },
        else => return error.NotDone,
    }
}
