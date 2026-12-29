// A for loop inside a zfn with a zcall per element: the loop control, accumulator,
// and suspension state survive across segments. Expect PASS, done payload 10.
const std = @import("std");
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
zfn compositor() u32 {
    const arr = [_]u32{ 1, 2, 3 };
    var acc: u32 = 0;
    for (arr) |v| {
        zcall leaf(v);
        acc += g;
    }
    return acc; // g=1,3,6 -> acc=1,4,10
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, compositor, .{});
    defer t.free(alloc);
    var k: u32 = 0;
    while (k < 3) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, {});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 10) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
