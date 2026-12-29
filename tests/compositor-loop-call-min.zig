// A single zcall inside a `while` loop plus a counter crossing the suspend: n = 2 yields twice
// and returns 2 with g == 2.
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
zfn compositor(n: u32) u32 {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        zcall leaf(1);
    }
    return i;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, compositor, .{2});
    defer settle_and_free(t, alloc);
    @resume(t, {});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 2) return error.BadRes;
        },
        else => return error.NotDone,
    }
    if (g != 2) return error.BadG;
}
