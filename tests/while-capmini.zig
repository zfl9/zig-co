// A capture plus a cross-suspend value (v enters the arm
// tail) plus a tiny nested if.
// Hand computation: 3 yields, done == 3.
// Expect: PASS (a REJECT would mean crossing or "capture x nesting" is the cause; the nocross/nocap
// controls pin the factor).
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
    var opt: ?u32 = 0;
    var acc: u32 = 0;
    while (opt) |v| {
        zcall leaf(v);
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
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    defer t.free(alloc);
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
