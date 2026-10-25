// Boundary survey bnd-while-capture: a while (opt) |v| capture plus in-body mutation of opt plus z_call.
// Expect (flatten status quo): REJECT (loop + capture + var, a threefold deny, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (acc: 5->16->34->60->95->140 -> done payload == 140,
// hand-computed, pending run verification).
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
z_fn comp() u32 {
    var opt: ?u32 = 5;
    var acc: u32 = 0;
    while (opt) |v| {
        z_call leaf(v);
        acc += g;
        if (acc > 100) {
            opt = null;
        } else {
            opt = v + 1;
        }
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    var k: u32 = 0;
    while (k < 6) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 140) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
