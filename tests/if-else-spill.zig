// Boundary 2b+: the suspend is only in the else arm (a passthrough then arm plus a suspending else
// arm plus a cross-suspend spill in the suffix).
// Status (Slice C landed): PASS, RUN=0 (v=5: then passthrough, ret=1006; v=0: else suspends, ret=12).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(v: u32) u32 {
    const x = v + 1;
    if (v > 0) {
        g += 1000;
    } else {
        g += x;
        _ = @yield();
        g += 10;
    }
    return x + g;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, leaf, .{5});
    defer settle_and_free(t1, alloc);
    switch (t1.state) {
        .done => |rv| {
            if (rv != 1006) return error.BadStraight;
        },
        else => return error.NotStraight,
    }
    g = 0;
    const t2 = try @spawn(alloc, leaf, .{0});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .done => |rv| {
            if (rv != 12) return error.BadSuspend;
        },
        else => return error.NotDone1,
    }
}
