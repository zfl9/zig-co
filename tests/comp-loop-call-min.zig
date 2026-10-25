// 1b-5a lead case, minimal loop: a single z_call inside a while plus a counter across the suspend
// (var framing already proven; isomorphic to the leaf plant-loop).
// Expect: PASS, RUN=0 (n=2: done(2) after two yields, g==2).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp(n: u32) u32 {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        z_call leaf(1);
    }
    return i;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{2});
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 2) return error.BadRes;
        },
        else => return error.NotDone,
    }
    if (g != 2) return error.BadG;
}
