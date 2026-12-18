// A zero-sized value produced by a runtime if-expression and consumed after a suspension. Expect:
// 1. The block parameter type `Empty` has no bytes, so the materialized label defines the one
// value without a frame slot and the consumer names that value directly.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

fn take(_: Empty) u32 {
    return 1;
}

zfn worker(flag: bool) u32 {
    const e = if (flag) Empty{} else Empty{};
    @yield();
    return take(e);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, worker, .{true});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
