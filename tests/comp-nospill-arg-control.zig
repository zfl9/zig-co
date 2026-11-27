// locals spill slice 1 control group: no cross-segment def (x is defined in the tail segment), with
// an argument-carrying zcall(1).
// Verifies that an argument-carrying chain works with no spill -- a control against
// comp-spill-pre0-with-arg that isolates the "x crosses segments" variable.
// Numeric: leafA tail g=11; leafB(100) tail g=1111; x=1116; result 1116.
// Expect: link succeeds, RUN=0 (done payload == 1116).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}
zfn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}
zfn comp() u32 {
    zcall leafA(); // g: 1 -> 11
    zcall leafB(100); // g: 111 -> 1111
    const x = g + 5; // a tail-segment def (does not cross segments)
    return x; // 1116
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
    defer settle_and_free(t, gpa.allocator());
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
