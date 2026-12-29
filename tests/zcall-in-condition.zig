// A zcall result used directly as the `if` condition: leafB(1) returns false, so the else arm
// calls leafA(100) and the done payload is 101.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leafB(v: u32) bool {
    g += v;
    @yield();
    return (g & 1) == 0;
}
zfn leafA(v: u32) void {
    g += v;
    @yield();
}
zfn compositor() u32 {
    if (zcall leafB(1)) {
        zcall leafA(10);
    } else {
        zcall leafA(100);
    }
    return g; // g=1->false->else->g=101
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
            if (v != 101) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
