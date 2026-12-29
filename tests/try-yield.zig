// An ordinary fallible call (`catch`) coexisting with zcall: with v = 5, a = 50 and leaf adds 50,
// so the done payload is 100.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

fn fallible(v: u32) !u32 {
    if (v == 0) return error.Zero;
    return v * 10;
}
zfn leaf(v: u32) void {
    g += v;
    @yield();
}
zfn compositor(v: u32) u32 {
    const a = fallible(v) catch 0;
    zcall leaf(a);
    return a + g; // v=5: a=50, g=50 -> 100
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, compositor, .{5});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 100) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
