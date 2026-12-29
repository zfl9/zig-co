// A const struct surviving across zcall with fields read across segments: aggregate field access
// does not create a cross-block value edge, and the done payload is 7 (3 + 4).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

const Pt = struct { x: u32, y: u32 };

zfn leaf(v: u32) void {
    g += v;
    @yield();
}
zfn compositor() u32 {
    const p = Pt{ .x = 3, .y = 4 };
    zcall leaf(p.x);
    return p.x + p.y;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, compositor, .{});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 7) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
