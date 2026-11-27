// Boundary survey bnd-while-capture: a while (opt) |v| capture plus in-body mutation of opt plus zcall.
// Expect (flatten status quo): REJECT (loop + capture + var, a threefold deny, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (acc: 5->16->34->60->95->140 -> done payload == 140,
// hand-computed, pending run verification).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
zfn comp() u32 {
    var opt: ?u32 = 5;
    var acc: u32 = 0;
    while (opt) |v| {
        zcall leaf(v);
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
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    defer t.free(alloc);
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
