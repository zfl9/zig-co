// A `while (opt) |v|` capture with in-body mutation of `opt` plus zcall: acc accumulates
// 5 + 11 + 18 + 26 + 35 + 45 = 140 before `opt` becomes null.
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
            opt = v + 1;
        }
    }
    return acc;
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
            if (v != 140) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
