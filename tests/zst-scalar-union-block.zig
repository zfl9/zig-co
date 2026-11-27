// A runtime one-variant union produced by an if-expression and consumed after a suspension. Expect: 1.
// The value-carrying block asks for a zero-width container slot; its br still names a union value.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const One = union(enum) { only: void };

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn take(_: One) u32 {
    return 1;
}

zfn worker(flag: bool) u32 {
    var u: One = .only;
    if (flag) u = .only;
    const b = if (flag) u else u;
    _ = @yield();
    return take(b);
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
