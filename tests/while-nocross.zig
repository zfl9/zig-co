// A while (opt) |v| capture plus a nested if, but v only
// enters the zcall argument
// (no cross-suspend value at the arm head), isolating the "nested block" factor. Hand computation:
// 6 yields, done == 135.
// Expect: PASS (a REJECT would make the nested block the cause, unrelated to crossing).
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
    var opt: ?u32 = 5;
    var acc: u32 = 0;
    while (opt) |v| {
        zcall leaf(v);
        acc += g;
        if (acc > 100) {
            opt = null;
        } else {
            opt = 7;
        }
    }
    return acc; // acc=5,17,36,62,95,135 -> 135
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, compositor, .{});
    defer t.free(alloc);
    var k: u32 = 0;
    while (k < 6) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, {});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 135) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
