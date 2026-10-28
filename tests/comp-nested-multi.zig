// Nested comp probe 2: a doubly-suspended outer level (two serial z_call inner plus accumulating results).
// Expect: PASS (d0 yield g=1 -> d1 yield g=11 -> d2 done=17).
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
    return v + 6;
}
z_fn outer(v: u32) u32 {
    const a = z_call inner(v);
    const b = z_call inner(10);
    return a + b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, outer, .{@as(u32, 1)});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded0,
    }
    if (g != 1) return error.BadG0;
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 11) return error.BadG1;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 23) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
