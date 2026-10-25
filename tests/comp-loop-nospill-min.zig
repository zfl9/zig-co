// 1b-5a lead case, minimal spill-free loop: a single z_call inside a while, no var across the
// suspend (global g counts).
// Expect: PASS (n=2: done after two yields, g==2).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp(n: u32) void {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        z_call leaf(1);
    }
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
        .done => {},
        else => return error.NotDone,
    }
    if (g != 2) return error.BadG;
}
