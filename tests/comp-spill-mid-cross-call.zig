// locals spill slice 1: a mid-segment (seg1) def y survives across one zcall -> used in the tail segment.
// y=g*2 is defined after leafA is done (g=11 -> y=22); leafB(100) yields once more with an argument;
// return y+g reads the old cross-segment value: 22+1111=1133.
// Expect: link succeeds, RUN=0 (done payload == 1133).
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
    zcall leafA(); // g: 1 -> 11
    const y = g * 2; // seg1 def y=22 (used in the tail segment)
    zcall leafB(100); // g: 111 -> 1111
    return y + g; // 22+1111=1133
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
            if (v != 1133) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
