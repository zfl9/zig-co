// 1b-5a lead case, minimal while(true): a single z_call directly in the loop body plus an
// iteration-cap early exit (k framing already proven).
// Expect: PASS (k=2: on entry it runs two z_calls straight through (yield x2) then done, g==2).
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
z_fn comp() void {
    var k: u32 = 0;
    while (true) {
        if (k >= 2) break;
        z_call leaf(1);
        k += 1;
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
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
