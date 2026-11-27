// Boundary survey bnd-multi-spawn: two spawns of the same fn driven interleaved (a shared global g
// interleaves).
// Conclusion (2026-09-05 run): PASS (t1==111, t2==211, hand-computed values confirmed; two tasks
// from the same fn interleave without interference).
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
    g += 100;
}
zfn comp(v: u32) u32 {
    zcall leaf(v);
    return g;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, comp, .{1});
    defer settle_and_free(t1, alloc);
    const t2 = try @spawn(alloc, comp, .{10});
    defer settle_and_free(t2, alloc);
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t1, .{});
    switch (t1.state) {
        .done => |v| {
            if (v != 111) return error.BadT1; // g=11+100
        },
        else => return error.NotDone1,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .done => |v| {
            if (v != 211) return error.BadT2; // g=111+100
        },
        else => return error.NotDone2,
    }
}
