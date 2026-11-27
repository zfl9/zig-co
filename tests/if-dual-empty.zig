// Boundary 2b+: both arms suspend with an empty head plus a pure suffix (zero demand).
// Status (split frozen, A will finish): REJECT (multi-suspend gate).
// Target (A): PASS, RUN=0 (v=5: yield -> ret=5; v=0: g=10 -> yield -> ret=10).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(v: u32) u32 {
    if (v > 0) {
        _ = @yield();
    } else {
        _ = @yield();
    }
    return g + v;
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
        .done => |rv| {
            if (rv != 5) return error.BadTrue;
        },
        else => return error.NotDone1,
    }
    g = 10;
    const t2 = try @spawn(alloc, leaf, .{0});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .done => |rv| {
            if (rv != 10) return error.BadFalse;
        },
        else => return error.NotDone2,
    }
}
