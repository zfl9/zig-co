// A zcall result used directly as the `while` condition: the loop bumps g by 10 until g == 30
// and returns 30.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn more() bool {
    const r = g < 30;
    @yield();
    return r;
}
zfn bump() void {
    g += 10;
    @yield();
}
zfn compositor() u32 {
    while (zcall more()) {
        zcall bump();
    }
    return g;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, compositor, .{});
    defer t.free(alloc);
    var k: u32 = 0;
    while (k < 7) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, {});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 30) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
