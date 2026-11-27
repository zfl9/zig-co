// Zero-sized ResumeArg used as a value: const e = @yield(); return take(e). Expect: 1. The resume
// payload has no bytes, but the value still has to be available to its consumers.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = Empty;
};

fn take(_: Empty) u32 {
    return 1;
}

zfn worker() u32 {
    const e = @yield();
    return take(e);
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
