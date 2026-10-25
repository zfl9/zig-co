// 1b-5a minimal: one z_call in each arm plus a pure segment after the arms plus a tail ret
// (asserting g; no cross-region values).
// Expect: PASS, RUN=0 (c=true: leaf(1) -> y=2 -> leaf(100) -> g=101 -> 103; c=false: leaf(10) ->
// y=20 -> leaf(100) -> g=110 -> 130).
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
z_fn comp(c: bool) u32 {
    if (c) {
        z_call leaf(1);
    } else {
        z_call leaf(10);
    }
    const y = g * 2;
    z_call leaf(100);
    return y + g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{true});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 103) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
