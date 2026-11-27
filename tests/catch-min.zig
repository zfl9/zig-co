// catch shape: catch tolerance plus a straight-line suspend after it (catch degrades to
// cond/block, no try_body).
// Expect: PASS, RUN=0 (v=5 -> a=10 -> 11; v=0 -> a=0 -> 1).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};
var g: u32 = 0;

fn fallible(v: u32) !u32 {
    if (v == 0) return error.Zero;
    return v * 2;
}
zfn leaf(v: u32) u32 {
    const a = fallible(v) catch 0;
    _ = @yield();
    g = a;
    return a + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{5});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 11) return error.BadVal;
        },
        else => return error.NotDone,
    }
    if (g != 10) return error.BadG;
    const t2 = try @spawn(alloc, leaf, .{0});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t2, 0);
    switch (t2.state) {
        .done => |rv| {
            if (rv != 1) return error.BadVal2;
        },
        else => return error.NotDone2,
    }
    if (g != 0) return error.ValueMismatch;
}
