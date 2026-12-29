// A suspend in one `if` arm: `t` is used in the head, the tail, and the passthrough arm, with a
// tail-local relay `u = t + 1`. Expect v = 5 -> 34 and v = 0 -> 1.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leaf(v: u32) u32 {
    const t = v * 2 + 1;
    if (v > 0) {
        g += t;
        @yield();
        const u = t + 1;
        g += u;
    }
    return t + g;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t1 = try @spawn(alloc, leaf, .{5});
    defer settle_and_free(t1, alloc);
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, {});
    switch (t1.state) {
        .done => |x| {
            if (x != 34) return error.BadSuspend;
        },
        else => return error.NotDone1,
    }
    g = 0;
    const t2 = try @spawn(alloc, leaf, .{0});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .done => |x| {
            if (x != 1) return error.BadStraight;
        },
        else => return error.NotStraight,
    }
}
