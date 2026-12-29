// A zcall inside a labeled block whose break carries a value used across segments, followed by a
// second zcall. Expect r = 2, g = 11 and done payload 13.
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
    const r = blk: {
        zcall leaf(1);
        break :blk g * 2;
    };
    zcall leaf(10);
    return r + g; // r=2, g=11 -> 13
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, compositor, .{});
    defer t.free(alloc);
    var k: u32 = 0;
    while (k < 2) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, {});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 13) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
