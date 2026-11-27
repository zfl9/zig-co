// Deeply nested non-void R: outer comp u32 -> zcall inner comp u32 (inner itself contains a zcall).
// inner: returns 7 after zcall leafA(); outer: r=zcall inner() used across one zcall into the
// tail segment.
// g trace: leafA head 1 -> tail 11; leafB(100) head 111 -> tail 1111; done = 7+1111=1118.
// Expect: link succeeds, RUN=0 (done payload == 1118).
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
zfn inner() u32 {
    zcall leafA(); // g: 1 -> 11
    return 7;
}
zfn comp() u32 {
    const r = zcall inner(); // r=7; crosses one zcall into the tail segment (spill)
    zcall leafB(100); // g: 111 -> 1111
    return r + g; // 7+1111=1118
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
            if (v != 1118) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
