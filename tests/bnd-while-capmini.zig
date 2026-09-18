// T2 bisection probe bnd-while-capmini: a capture plus a cross-suspend value (v enters the arm
// tail) plus a tiny nested if.
// Hand computation: 3 yields, done == 3.
// Expect: PASS (a REJECT would mean crossing or "capture x nesting" is the cause; the nocross/nocap
// controls pin the factor).
const std = @import("std");
pub const ztask_traits = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    var opt: ?u32 = 0;
    var acc: u32 = 0;
    while (opt) |v| {
        z_call leaf(v);
        acc += v;
        if (v >= 2) {
            opt = null;
        } else {
            opt = v + 1;
        }
    }
    return acc; // acc=0,1,3 -> 3
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    var k: u32 = 0;
    while (k < 3) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 3) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
