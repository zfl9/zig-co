// A one-variant enum ResumeArg consumed by an ordinary call. Expect: 1.
// A switch on the same value is folded by Sema, so this keeps the value on a genuinely runtime path.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const One = enum { only };

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = One;
};

fn take(_: One) u32 {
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
    while (t.state == .yielded) @resume(t, .only);
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
