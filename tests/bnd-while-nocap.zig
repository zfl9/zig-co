// T2 bisection probe bnd-while-nocap: a capture-free while plus a nested if plus two vars,
// isolating the "nested control flow in the arm"
// factor (zero optional). Hand computation: 10 yields, done == 55.
// Expect: PASS (a REJECT would make the nested block the cause).
const std = @import("std");
pub const ztask_traits = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < 10) {
        z_call leaf(1);
        acc += g;
        if (acc > 100) {
            i = 99;
        } else {
            i += 1;
        }
    }
    return acc; // Triangular number T_10 == 55
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    var k: u32 = 0;
    while (k < 10) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 55) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
