// A non-void zcall result discarded with `_ =`: the suspend still drives the callee and runs its
// side effect, so g == 21 and the done payload is 21.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn callee(v: u32) u32 {
    g += v;
    @yield();
    return v * 2;
}
zfn compositor() u32 {
    _ = zcall callee(21);
    return g;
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
            if (v != 21) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
