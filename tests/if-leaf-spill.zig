// Boundary 2b: a suspend in an if branch inside a leaf plus a pure SSA value across the suspend
// (the store@D shape: D dominates S before the if).
// Status (Slice B landed): PASS, RUN=0 (v=5: x=6, g=6 -> yield -> 12; v=0: no suspend, passthrough
// 2, empty-else arm).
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
    g += x;
    if (v > 0) {
        _ = @yield();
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
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, .{});
    switch (t1.state) {
        .done => |x| {
            if (x != 12) return error.BadSuspend;
        },
        else => return error.NotDone1,
    }
    g = 0;
    const t2 = try @spawn(alloc, leaf, .{0});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .done => |x| {
            if (x != 2) return error.BadStraight;
        },
        else => return error.NotStraight,
    }
}
