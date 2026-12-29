// Nested compositor with two serial inner zcalls; the outer level suspends twice. Expect g = 1
// after the first yield, 11 after the second, and done 17.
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
}
zfn inner(v: u32) u32 {
    zcall leaf(v);
    return v + 6;
}
zfn outer(v: u32) u32 {
    const a = zcall inner(v);
    const b = zcall inner(10);
    return a + b;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, outer, .{@as(u32, 1)});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded0,
    }
    if (g != 1) return error.BadG0;
    @resume(t, {});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 11) return error.BadG1;
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 23) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
