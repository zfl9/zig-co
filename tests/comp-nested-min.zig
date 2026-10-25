// Nested comp: an outer z_call wrapping an inner one, where the inner contains a suspending z_call leaf.
// Expect: PASS (d0 yield -> d1 done=7; g=1 exactly).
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
z_fn inner(v: u32) u32 {
    z_call leaf(v);
    return 7;
}
z_fn outer(v: u32) u32 {
    const r = z_call inner(v);
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, outer, .{@as(u32, 1)});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.BadG;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 7) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
