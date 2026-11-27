// A zero-sized @yield value stored in a local, then read after another suspension. Expect: 1.
// Sema drops the store (the pointee has one possible value); the read after the next suspension
// still has to name the one value.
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
    var e: Empty = .{};
    e = @yield();
    _ = @yield();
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
