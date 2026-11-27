// A u0 store through a volatile pointer. Expect: 1.
// Volatile keeps the store observable, which pins that the assignment is dropped by Sema (the pointee
// has one possible value) rather than by the backend tolerating a zero-width write.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker() u32 {
    var x: u0 = 0;
    const p: *volatile u0 = @as(*volatile u0, @volatileCast(&x));
    _ = @yield();
    p.* = 0;
    return 1;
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
