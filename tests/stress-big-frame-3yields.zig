const std = @import("std");
const Heap = @import("lib/Heap.zig");
// A large frame making three suspend round trips -- verifies that a multi-field struct frame
// persists across segments without loss
pub const ZTaskContext = struct {
    pub const Result = Big;
    pub const ResumeArg = struct {};
};
const Big = struct { a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64 };

zfn worker(v: Big) Big {
    var x: Big = v;
    _ = @yield();
    x.a += 1;
    _ = @yield();
    x.h += 2;
    _ = @yield();
    return x;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const r = try @spawn(a, worker, .{Big{ .a = 1, .b = 2, .c = 3, .d = 4, .e = 5, .f = 6, .g = 7, .h = 8 }});
    defer r.free(a);
    while (r.state == .yielded) @resume(r, .{});
    const got = r.state.done;
    if (got.a != 2 or got.h != 10) @panic("big fail");
}
