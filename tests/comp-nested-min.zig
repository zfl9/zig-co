// Nested comp: an outer zcall wrapping an inner one, where the inner contains a suspending zcall leaf.
// Expect: PASS (d0 yield -> d1 done=7; g=1 exactly).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
zfn inner(v: u32) u32 {
    zcall leaf(v);
    return 7;
}
zfn outer(v: u32) u32 {
    const r = zcall inner(v);
    return r;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, outer, .{@as(u32, 1)});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.BadG;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 7) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
