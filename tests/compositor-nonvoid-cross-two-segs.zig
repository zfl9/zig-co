// A non-void zcall result used across two segments: inner returns 7, and the tail computes
// 7 + 1000 + g = 2118 after the mid-segment zcall.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn inner() u32 {
    g = g + 1;
    @yield();
    g = g + 10;
    return 7;
}
zfn leafB(v: u32) void {
    g = g + v;
    @yield();
    g = g + 1000;
}
zfn compositor() u32 {
    const r = zcall inner(); // seg0 z instruction, r=7; crosses one zcall into the tail segment
    zcall leafB(100); // g: 111 -> 1111
    return r + 1000 + g; // 7+1000+1111=2118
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
            if (v != 2118) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
