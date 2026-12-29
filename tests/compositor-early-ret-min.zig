// An early-return arm before the suspend point plus a single zcall on the main path and a
// tail-segment return: c = false returns 999; c = true yields then returns 1.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    g += v;
    @yield();
}
zfn compositor(c: bool) u32 {
    if (!c) return 999;
    zcall leaf(1);
    return g;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t1 = try @spawn(alloc, compositor, .{false});
    defer settle_and_free(t1, alloc);
    switch (t1.state) {
        .done => |v| {
            if (v != 999) return error.BadEarly;
        },
        else => return error.NotDoneEarly,
    }
    const t2 = try @spawn(alloc, compositor, .{true});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t2, {});
    switch (t2.state) {
        .done => |v| {
            if (v != 1) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
