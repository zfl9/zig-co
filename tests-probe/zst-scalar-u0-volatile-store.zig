// A u0 store through a volatile pointer. Expect: 1.
// Volatile keeps the store observable, so this checks whether the earlier u0 local pass was masking by
// Sema eliminating the no-op assignment rather than by the backend handling the store.
const std = @import("std");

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
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
