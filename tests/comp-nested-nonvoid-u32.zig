// Deeply nested non-void R: outer comp u32 -> z_call inner comp u32 (inner itself contains a z_call).
// inner: returns 7 after z_call leafA(); outer: r=z_call inner() used across one z_call into the
// tail segment.
// g trace: leafA head 1 -> tail 11; leafB(100) head 111 -> tail 1111; done = 7+1111=1118.
// Expect: link succeeds, RUN=0 (done payload == 1118).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}
z_fn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}
z_fn inner() u32 {
    z_call leafA(); // g: 1 -> 11
    return 7;
}
z_fn comp() u32 {
    const r = z_call inner(); // r=7; crosses one z_call into the tail segment (spill)
    z_call leafB(100); // g: 111 -> 1111
    return r + g; // 7+1111=1118
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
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
