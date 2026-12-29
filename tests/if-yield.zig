// One zcall in each `if` arm, with the result used across segments: with c = true the done
// payload is 4103.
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
zfn compositor(c: bool) u32 {
    if (c) {
        zcall leaf(1);
    } else {
        zcall leaf(10);
    }
    const y = g * 2;
    zcall leaf(100);
    return y + g; // c=true: 2002+2101=4103
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, compositor, .{true});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, {});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 4103) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
