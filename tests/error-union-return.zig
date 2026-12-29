// A zfn returning an error union with a zcall before both the success and error returns; the
// error return goes through the result rewrite done path.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    g += v;
    @yield();
}
zfn compositor(v: u32) anyerror!u32 {
    zcall leaf(v);
    if (v == 0) return error.Zero;
    return g;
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
            const x = v catch 999;
            if (x != 5) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
