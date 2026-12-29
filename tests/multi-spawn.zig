// Two spawns of the same zfn driven interleaved through a shared global g: the first returns 111
// and the second 211 without interfering.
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
    g += 100;
}
zfn compositor(v: u32) u32 {
    zcall leaf(v);
    return g;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t1 = try @spawn(alloc, compositor, .{1});
    defer settle_and_free(t1, alloc);
    const t2 = try @spawn(alloc, compositor, .{10});
    defer settle_and_free(t2, alloc);
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t1, {});
    switch (t1.state) {
        .done => |v| {
            if (v != 111) return error.BadT1; // g=11+100
        },
        else => return error.NotDone1,
    }
    @resume(t2, {});
    switch (t2.state) {
        .done => |v| {
            if (v != 211) return error.BadT2; // g=111+100
        },
        else => return error.NotDone2,
    }
}
