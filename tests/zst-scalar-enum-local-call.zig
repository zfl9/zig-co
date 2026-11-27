// A runtime one-variant enum local read by an ordinary call after a suspension. Expect: 1.
// The local has no bytes, but its store and later read are still value operations on a u0 tag.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const One = enum { only };

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn take(_: One) u32 {
    return 1;
}

zfn worker(flag: bool) u32 {
    var e: One = .only;
    if (flag) e = .only;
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
