// Boundary 2b: a suspend in an if branch inside a leaf (pure control: no cross-suspend value edge,
// no var, no promotion).
// Status (Slice A landed): PASS, RUN=0 (true path: g=1 -> 101 through one yield; false path: g=1000
// straight to done).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(c: bool, v: u32) u32 {
    if (c) {
        g += v;
        _ = @yield();
        g += 100;
    } else {
        g += 1000;
    }
    return g;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, leaf, .{ true, 1 });
    defer settle_and_free(t1, alloc);
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, .{});
    switch (t1.state) {
        .done => |x| {
            if (x != 101) return error.BadTrue;
        },
        else => return error.NotDone1,
    }
    g = 0;
    const t2 = try @spawn(alloc, leaf, .{ false, 1 });
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .done => |x| {
            if (x != 1000) return error.BadFalse;
        },
        else => return error.NotStraight,
    }
}
