// Boundary survey bnd-while-cond: a z_call result used directly as the while condition (a loop
// condition-bit consumer).
// Expect (flatten status quo): REJECT (loop + cond_br, a double deny, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (g: 0->10->20->30 then stop -> done payload == 30, hand-computed,
// pending run verification).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn more() bool {
    const r = g < 30;
    _ = @yield();
    return r;
}
z_fn bump() void {
    g += 10;
    _ = @yield();
}
z_fn comp() u32 {
    while (z_call more()) {
        z_call bump();
    }
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    var k: u32 = 0;
    while (k < 7) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 30) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
