// Boundary 2b+: then/else arms each suspend once plus a cross-suspend spill.
// Status (split frozen, A will finish): REJECT (multi-suspend gate).
// Target (A): PASS, RUN=0 (v=5: x=6, g=6 -> yield -> g=106, ret=112; v=0: x=1, g=2 -> yield ->
// g=202, ret=203).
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
        g += x;
        _ = @yield();
        g += 100;
    } else {
        g += x * 2;
        _ = @yield();
        g += 200;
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
        .done => |rv| {
            if (rv != 112) return error.BadTrue;
        },
        else => return error.NotDone1,
    }
    g = 0;
    const t2 = try @spawn(alloc, leaf, .{0});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .done => |rv| {
            if (rv != 203) return error.BadFalse;
        },
        else => return error.NotDone2,
    }
}
