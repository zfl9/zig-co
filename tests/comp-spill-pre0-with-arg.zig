// locals spill slice 1: a seg0 (pre0) def x across 2 z_calls plus an argument-carrying zcall(1).
// Difference from loc1b: leafB carries a v:u32 parameter (argument 100 constant) -- this once made
// the spawn expansion fail
// (the z_spawn was left unlowered; expandSpawnOne returns false in the decode region).
// Numeric: x=5; leafA tail g=11; leafB(100) head 111 -> tail 1111; 5+22+1111=1138.
// Expect: link succeeds, RUN=0 (done payload == 1138).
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
    const x = g + 5; // seg0 def x=5
    zcall leafA(); // g: 1 -> 11
    zcall leafB(100); // g: 111 -> 1111
    const y = g * 2; // tail-segment def y=2222 (does not cross segments)
    return x + y + g; // x used across segments: 5+2222+1111=3338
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
            if (v != 3338) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
