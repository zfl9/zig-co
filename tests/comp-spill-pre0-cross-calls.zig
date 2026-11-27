// locals spill with a pre-suspend definition: a seg0 (pre0) def x survives across 2 z_calls -> used in the tail segment.
// x=g+5 is defined before the zcall; leafA/leafB each yield once; return x+g reads the old
// cross-segment value.
// Numeric: x=5 (computed when g=0); leafA tail g=11; leafB tail g=1111; result 1116.
// Expect: link succeeds, RUN=0 (done payload == 1116).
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
zfn leafB() void {
    g = g + 100;
    _ = @yield();
    g = g + 1000;
}
zfn comp() u32 {
    const x = g + 5; // seg0 def x=5
    zcall leafA(); // g: 1 -> 11
    zcall leafB(); // g: 111 -> 1111
    return x + g; // the tail uses x (surviving across 2 z_calls): 5+1111=1116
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
            if (v != 1116) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
