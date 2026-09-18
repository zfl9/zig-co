// T3a compositor with a user parameter: comp(x) -> z_call leaf(x); the leaf parameter writes a
// global to verify the chain is complete.
// Observable: after done the global g == 42 (the parameter chain comp frame -> leaf frame is complete).
// Expect: link succeeds, RUN=0.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leaf(a: u32) void {
    g = a + 1;
    _ = @yield();
    g = a + 2;
}

z_fn comp(x: u32) void {
    z_call leaf(x);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{ @as(u32, 41) });
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 42) return error.ParamLost;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 43) return error.ParamLost2;
}
