// zres unified (the z instruction goes through locals spill): a non-void zcall(0) result used
// across 2 segments.
// inner returns u32=7; after the mid-segment zcall leafB the tail uses r+1000+g.
// Numeric: inner R=7; leafB tail g=1111; 7+1000+1111=2118.
// Expect: link succeeds, RUN=0 (done payload == 2118).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn inner() u32 {
    g = g + 1;
    _ = @yield();
    g = g + 10;
    return 7;
}
zfn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}
zfn comp() u32 {
    const r = zcall inner(); // seg0 z instruction, r=7; crosses one zcall into the tail segment
    zcall leafB(100); // g: 111 -> 1111
    return r + 1000 + g; // 7+1000+1111=2118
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
            if (v != 2118) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
