// locals spill slice 1 control group: no cross-segment def (x is defined in the tail segment), with
// an argument-carrying z_call(1).
// Verifies that an argument-carrying chain works with no spill -- a control against
// comp-spill-pre0-with-arg that isolates the "x crosses segments" variable.
// Numeric: leafA tail g=11; leafB(100) tail g=1111; x=1116; result 1116.
// Expect: link succeeds, RUN=0 (done payload == 1116).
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
z_fn comp() u32 {
    z_call leafA(); // g: 1 -> 11
    z_call leafB(100); // g: 111 -> 1111
    const x = g + 5; // a tail-segment def (does not cross segments)
    return x; // 1116
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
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
            if (v != 1116) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
