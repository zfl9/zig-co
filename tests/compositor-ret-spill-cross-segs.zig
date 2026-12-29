// A value defined before the first zcall used as the compositor's return value across two zcalls:
// the frame slot at the chain tail returns 5.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leafA() void {
    g = g + 1;
    @yield();
    g = g + 10;
}
zfn leafB(v: u32) void {
    g = g + v;
    @yield();
    g = g + 1000;
}
zfn compositor() u32 {
    const x = g + 5; // seg0 def x=5, used across segments by return
    zcall leafA(); // g: 1 -> 11
    zcall leafB(100); // g: 111 -> 1111
    return x; // 5 (frame slot load at the chain tail)
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    g = 0;
    const t = try @spawn(heap.allocator(), compositor, .{});
    defer settle_and_free(t, heap.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, {});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    if (g != 111) return error.WrongSeg2;
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 5) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
