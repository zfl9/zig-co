// A cross-segment ret value is admitted: a seg0 def x used as comp's return value (survives across
// 2 z_calls -> frame load at the chain tail).
// x=g+5=5; leafA tail g=11; leafB(100) tail g=1111; return x -> done payload=5.
// Expect: link succeeds, RUN=0.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}
zfn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}
zfn comp() u32 {
    const x = g + 5; // seg0 def x=5, used across segments by return
    zcall leafA(); // g: 1 -> 11
    zcall leafB(100); // g: 111 -> 1111
    return x; // 5 (frame slot load at the chain tail)
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
    defer settle_and_free(t, gpa.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    if (g != 111) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 5) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
