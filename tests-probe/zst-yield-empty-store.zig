// A zero-sized @yield value stored in a local, then read after another suspension. Expect: 1.
// The value has no bytes, but the store still has to define what the later read observes.
const std = @import("std");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = Empty;
};

fn take(_: Empty) u32 {
    return 1;
}

zfn worker() u32 {
    var e: Empty = .{};
    e = @yield();
    _ = @yield();
    return take(e);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
