// A capture-free while plus a nested if plus two vars,
// isolating the "nested control flow in the arm"
// factor (zero optional). Hand computation: 10 yields, done == 55.
// Expect: PASS (a REJECT would make the nested block the cause).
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
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < 10) {
        zcall leaf(1);
        acc += g;
        if (acc > 100) {
            i = 99;
        } else {
            i += 1;
        }
    }
    return acc; // Triangular number T_10 == 55
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, compositor, .{});
    defer t.free(alloc);
    var k: u32 = 0;
    while (k < 10) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, {});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 55) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
