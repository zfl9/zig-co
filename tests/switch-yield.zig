// One zcall per `switch` arm, with the result used across segments: k = 1 adds 10 then 1000,
// so the done payload is 1010.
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
    g += 1000;
}
zfn compositor(k: u32) u32 {
    switch (k) {
        0 => zcall leaf(1),
        1 => zcall leaf(10),
        else => zcall leaf(100),
    }
    return g; // k=1: g=10->1010
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, compositor, .{1});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 1010) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
