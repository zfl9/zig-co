// A zero-sized value produced by a runtime if-expression and consumed after a suspension. Expect:
// 1. The block's value container has no bytes, so it takes no slot and its delivery emits no store;
// the consumer names the one value.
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

zfn worker(flag: bool) u32 {
    const e = if (flag) Empty{} else Empty{};
    _ = @yield();
    return take(e);
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{true});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
